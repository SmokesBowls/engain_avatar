#!/usr/bin/env python3
"""Hermes provider worker for the existing EngAIn JSON file bridge.

This process deliberately owns no Godot behavior. It consumes the request file
written by EngAInBridge.gd, runs the existing Python EngAIn director with a
Hermes-backed chat client, and writes a text-only response for Godot.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import selectors
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unicodedata
from typing import Any, cast, Sequence


SESSION_ID_PATTERN = re.compile(r"(?m)^session_id:\s*([^\s]+)\s*$")
MAX_PROCESSED_REQUEST_IDS = 256
MAX_REQUEST_BYTES = 1_048_576
MAX_STATE_BYTES = 262_144
MAX_PLAYER_INPUT_CHARS = 16_384
MAX_NARRATIVE_CHARS = 16_384
MAX_HERMES_RESPONSE_CHARS = 262_144
MAX_HERMES_CAPTURE_BYTES = 1_100_000
MAX_HERMES_PROMPT_CHARS = 262_144
MAX_JSON_DEPTH = 64
MAX_HERMES_TIMEOUT_SECONDS = 30.0
SQLITE_BUSY_TIMEOUT_MS = 1000
HERMES_EMPTY_TOOLSET = "__engain_text_only_no_tools_v1__"
SAFE_IDENTIFIER_PATTERN = re.compile(r"^[A-Za-z0-9_.:-]{1,128}$")


class HermesAdapterError(RuntimeError):
    """Base error for bounded adapter failures."""


class HermesTimeoutError(HermesAdapterError):
    """Raised when the Hermes subprocess exceeds its configured timeout."""


def _reject_json_constant(value: str) -> None:
    raise ValueError(f"nonstandard JSON constant: {value}")


def _reject_duplicate_keys(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key: {key}")
        result[key] = value
    return result


def _strict_json_loads(text: str) -> Any:
    value = json.loads(
        text,
        parse_constant=_reject_json_constant,
        object_pairs_hook=_reject_duplicate_keys,
    )
    stack: list[tuple[Any, int]] = [(value, 1)]
    while stack:
        item, depth = stack.pop()
        if depth > MAX_JSON_DEPTH:
            raise ValueError("JSON nesting exceeds the safe limit")
        if isinstance(item, dict):
            stack.extend((child, depth + 1) for child in item.values())
        elif isinstance(item, list):
            stack.extend((child, depth + 1) for child in item)
    return value


def _has_disallowed_control(value: str) -> bool:
    return any(
        unicodedata.category(character) == "Cc" and character not in "\n\t"
        for character in value
    )


def _clean_visible_text(value: str, limit: int) -> str:
    cleaned = "".join(
        character
        for character in value
        if unicodedata.category(character) != "Cc" or character in "\n\t"
    )
    return cleaned.strip()[:limit]


@dataclass(frozen=True)
class AdapterConfig:
    project_dir: Path
    hermes_executable: str = "hermes"
    provider: str = "openai-codex"
    model: str = "gpt-5.6-sol"
    timeout_seconds: float = MAX_HERMES_TIMEOUT_SECONDS
    poll_seconds: float = 0.1
    state_file: Path | None = None
    pid_file: Path | None = None

    def __post_init__(self) -> None:
        project_dir = Path(self.project_dir).resolve()
        object.__setattr__(self, "project_dir", project_dir)
        if self.state_file is None:
            object.__setattr__(
                self,
                "state_file",
                project_dir / ".godot" / "engain_hermes_session.json",
            )
        else:
            object.__setattr__(self, "state_file", Path(self.state_file).resolve())
        if self.pid_file is None:
            object.__setattr__(
                self,
                "pid_file",
                project_dir / ".godot" / "engain_hermes_adapter.pid",
            )
        else:
            object.__setattr__(self, "pid_file", Path(self.pid_file).resolve())
        if self.timeout_seconds <= 0:
            raise ValueError("timeout_seconds must be positive")
        if self.timeout_seconds > MAX_HERMES_TIMEOUT_SECONDS:
            raise ValueError(
                f"timeout_seconds cannot exceed {MAX_HERMES_TIMEOUT_SECONDS:g}"
            )
        if self.poll_seconds <= 0:
            raise ValueError("poll_seconds must be positive")

    @property
    def request_file(self) -> Path:
        return self.project_dir / "engain_request.json"

    @property
    def response_file(self) -> Path:
        return self.project_dir / "engain_response.json"


class HermesCLIClient:
    """OllamaClient-compatible wrapper around Hermes' supported quiet CLI."""

    def __init__(
        self,
        executable: str,
        provider: str,
        model: str,
        timeout_seconds: float,
        session_id: str | None = None,
    ) -> None:
        self.executable = executable
        self.provider = provider
        self.model = model
        self.timeout_seconds = timeout_seconds
        self.session_id = session_id

    def chat(self, messages: Sequence[dict[str, str]], stream: bool = False) -> str:
        if stream:
            raise HermesAdapterError("streaming responses are not supported")
        prompt = self._format_messages(messages)
        command = [
            self.executable,
            "chat",
            "-Q",
            "--source",
            "tool",
            "--pass-session-id",
            "--ignore-rules",
            # Hermes has no named empty built-in toolset. An unknown explicit
            # allowlist resolves to zero tools and, unlike context_engine,
            # cannot receive runtime-injected context-engine tools.
            "-t",
            HERMES_EMPTY_TOOLSET,
        ]
        if self.provider:
            command.extend(["--provider", self.provider])
        if self.model:
            command.extend(["-m", self.model])
        if self.session_id:
            command.extend(["--resume", self.session_id])
        command.extend(["-q", prompt])

        completed = self._run_bounded(command)

        if completed.returncode != 0:
            detail = completed.stderr.strip() or completed.stdout.strip()
            if len(detail) > 300:
                detail = detail[:300] + "..."
            raise HermesAdapterError(
                f"Hermes exited with status {completed.returncode}: {detail}"
            )

        empty_toolset_confirmation = (
            f"Warning: Unknown toolsets: {HERMES_EMPTY_TOOLSET}"
        )
        output_lines = completed.stdout.splitlines()
        if not output_lines or output_lines[0].strip() != empty_toolset_confirmation:
            raise HermesAdapterError(
                "Hermes did not confirm the enforced empty tool allowlist"
            )
        response_text = "\n".join(output_lines[1:]).strip()
        if not response_text:
            raise HermesAdapterError("Hermes returned an empty response")
        if len(response_text) > MAX_HERMES_RESPONSE_CHARS:
            raise HermesAdapterError("Hermes response exceeds the safe size limit")

        match = SESSION_ID_PATTERN.search(completed.stderr)
        if not match:
            raise HermesAdapterError("Hermes did not report a session identifier")
        returned_session_id = match.group(1)
        if self.session_id and returned_session_id != self.session_id:
            raise HermesAdapterError(
                "Hermes resumed a different session than the configured session"
            )
        self.session_id = returned_session_id
        return response_text

    def _run_bounded(self, command: list[str]) -> subprocess.CompletedProcess[str]:
        try:
            process = subprocess.Popen(
                command,
                cwd=None,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                start_new_session=True,
            )
        except OSError as exc:
            raise HermesAdapterError(f"Hermes could not be started: {exc}") from exc

        if process.stdout is None or process.stderr is None:
            self._terminate_process(process)
            raise HermesAdapterError("Hermes output pipes were not created")

        streams = selectors.DefaultSelector()
        streams.register(process.stdout, selectors.EVENT_READ, "stdout")
        streams.register(process.stderr, selectors.EVENT_READ, "stderr")
        captured: dict[str, list[bytes]] = {"stdout": [], "stderr": []}
        captured_bytes = 0
        deadline = time.monotonic() + self.timeout_seconds
        try:
            while streams.get_map():
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    self._terminate_process(process)
                    raise HermesTimeoutError(
                        f"Hermes timed out after {self.timeout_seconds:g} seconds"
                    )
                events = streams.select(min(remaining, 0.1))
                for key, _ in events:
                    chunk = os.read(key.fd, 65536)
                    if not chunk:
                        streams.unregister(key.fileobj)
                        continue
                    captured_bytes += len(chunk)
                    if captured_bytes > MAX_HERMES_CAPTURE_BYTES:
                        self._terminate_process(process)
                        raise HermesAdapterError("Hermes output exceeds the safe size limit")
                    captured[cast(str, key.data)].append(chunk)
            return_code = process.wait(timeout=max(0.1, deadline - time.monotonic()))
        except subprocess.TimeoutExpired as exc:
            self._terminate_process(process)
            raise HermesTimeoutError(
                f"Hermes timed out after {self.timeout_seconds:g} seconds"
            ) from exc
        except BaseException:
            self._terminate_process(process)
            raise
        finally:
            streams.close()
            process.stdout.close()
            process.stderr.close()

        try:
            stdout = b"".join(captured["stdout"]).decode("utf-8")
            stderr = b"".join(captured["stderr"]).decode("utf-8")
        except UnicodeDecodeError as exc:
            raise HermesAdapterError("Hermes returned invalid UTF-8 output") from exc
        return subprocess.CompletedProcess(command, return_code, stdout, stderr)

    @staticmethod
    def _terminate_process(process: subprocess.Popen[bytes]) -> None:
        if process.poll() is None:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                process.kill()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()

    @staticmethod
    def _format_messages(messages: Sequence[dict[str, str]]) -> str:
        sections = [
            "Act only as the text reasoning provider for the EngAIn director.",
            "Do not call tools. Return only the response requested below, with no commentary.",
        ]
        for message in messages:
            role = str(message.get("role", "user")).upper()
            content = str(message.get("content", ""))
            sections.append(f"<{role}>\n{content}\n</{role}>")
        prompt = "\n\n".join(sections)
        if len(prompt) > MAX_HERMES_PROMPT_CHARS:
            raise HermesAdapterError("Hermes prompt exceeds the safe size limit")
        return prompt


class HermesSessionAdapter:
    def __init__(self, config: AdapterConfig, director_bridge: Any | None = None) -> None:
        self.config = config
        self.client = HermesCLIClient(
            executable=config.hermes_executable,
            provider=config.provider,
            model=config.model,
            timeout_seconds=config.timeout_seconds,
        )
        self.director_bridge = director_bridge
        self.processed_request_ids: list[str] = []

    def prepare(self) -> None:
        self.config.project_dir.mkdir(parents=True, exist_ok=True)
        self._load_state()
        if self.config.response_file.exists():
            self.config.response_file.unlink()
            print("Removed stale EngAIn response file", flush=True)
        if self.director_bridge is None:
            self.director_bridge = self._build_director_bridge()

    def _build_director_bridge(self) -> Any:
        from engain_dolphin import EngAInBridge

        bridge = EngAInBridge()
        bridge.director.memory.db.execute(
            f"PRAGMA busy_timeout = {SQLITE_BUSY_TIMEOUT_MS}"
        )
        setattr(bridge.director, "ollama", self.client)
        return bridge

    def process_once(self) -> bool:
        request_path = self.config.request_file
        if not request_path.exists():
            return False

        if request_path.is_symlink():
            request_path.unlink(missing_ok=True)
            self._write_response(self._error_response("I could not read that request safely."))
            print("Rejected symlinked EngAIn request", flush=True)
            return True

        try:
            original_bytes = self._read_request_bytes()
        except OSError:
            return False

        # EngAInBridge writes directly, so require two identical bounded reads
        # before parsing rather than rejecting a transient partial write.
        time.sleep(min(self.config.poll_seconds, 0.02))
        try:
            if self._read_request_bytes() != original_bytes:
                return False
        except OSError:
            return False

        request_id = ""
        client_request_id = ""
        try:
            if len(original_bytes) > MAX_REQUEST_BYTES:
                raise ValueError("request exceeds the safe size limit")
            payload = _strict_json_loads(original_bytes.decode("utf-8"))
            request_id, client_request_id, player_input, game_state = self._validate_request(
                payload
            )
        except (
            UnicodeDecodeError,
            json.JSONDecodeError,
            RecursionError,
            ValueError,
            TypeError,
        ) as exc:
            self._write_response(self._error_response("I could not read that request safely."))
            self._remove_request_if_unchanged(original_bytes)
            print(f"Rejected malformed EngAIn request: {exc}", flush=True)
            return True

        if request_id in self.processed_request_ids:
            self._remove_request_if_unchanged(original_bytes)
            print(f"Ignored duplicate EngAIn request: {request_id}", flush=True)
            return True

        director_bridge = self.director_bridge
        if director_bridge is None:
            raise HermesAdapterError("EngAIn director bridge is not initialized")

        try:
            response = director_bridge.process_player_input(player_input, game_state)
            safe_response = self._sanitize_response(
                response,
                request_id,
                client_request_id,
            )
        except HermesTimeoutError as exc:
            safe_response = self._error_response(
                "Hermes timed out. The dragon is still here; please try again.",
                request_id,
                client_request_id,
            )
            print(f"Hermes timeout for {request_id}: {exc}", file=sys.stderr, flush=True)
        except Exception as exc:
            safe_response = self._error_response(
                "Hermes could not answer safely. Please try again.",
                request_id,
                client_request_id,
            )
            detail = str(exc).replace("\n", " ")[:300]
            print(f"Hermes failure for {request_id}: {detail}", file=sys.stderr, flush=True)

        self._write_response(safe_response)
        self.processed_request_ids.append(request_id)
        self.processed_request_ids = self.processed_request_ids[-MAX_PROCESSED_REQUEST_IDS:]
        self._save_state()
        self._remove_request_if_unchanged(original_bytes)
        print(f"Processed EngAIn request: {request_id}", flush=True)
        return True

    @staticmethod
    def _validate_request(
        payload: Any,
    ) -> tuple[str, str, str, dict[str, Any]]:
        if not isinstance(payload, dict):
            raise ValueError("request must be a JSON object")
        request_id = payload.get("request_id")
        player_input = payload.get("player_input")
        game_state = payload.get("game_state", {})
        additional_context = payload.get("additional_context", {})
        if not isinstance(request_id, str) or not request_id.strip():
            raise ValueError("request_id must be a non-empty string")
        if not isinstance(player_input, str):
            raise ValueError("player_input must be a string")
        if _has_disallowed_control(player_input):
            raise ValueError("player_input contains control characters")
        if not player_input.strip():
            raise ValueError("player_input must be a non-empty string")
        if not isinstance(game_state, dict):
            raise ValueError("game_state must be a JSON object")
        if not isinstance(additional_context, dict):
            raise ValueError("additional_context must be a JSON object")
        client_request_id = additional_context.get("client_request_id", "")
        if not isinstance(client_request_id, str):
            raise ValueError("client_request_id must be a string")
        request_id = request_id.strip()
        player_input = player_input.strip()
        if not SAFE_IDENTIFIER_PATTERN.fullmatch(request_id):
            raise ValueError("request_id contains unsafe characters or is too long")
        if len(player_input) > MAX_PLAYER_INPUT_CHARS:
            raise ValueError("player_input exceeds the safe size limit")
        client_request_id = client_request_id.strip()
        if client_request_id and not SAFE_IDENTIFIER_PATTERN.fullmatch(client_request_id):
            raise ValueError("client_request_id contains unsafe characters or is too long")
        return request_id, client_request_id, player_input, game_state

    @staticmethod
    def _sanitize_response(
        response: Any,
        request_id: str,
        client_request_id: str,
    ) -> dict[str, Any]:
        if not isinstance(response, dict):
            raise HermesAdapterError("EngAIn director returned a non-object response")
        narrative = response.get("narrative_response")
        if not isinstance(narrative, str):
            raise HermesAdapterError("EngAIn director returned no narrative response")
        narrative = _clean_visible_text(narrative, MAX_NARRATIVE_CHARS)
        if not narrative:
            raise HermesAdapterError("EngAIn director returned no narrative response")
        return {
            "request_id": request_id,
            "client_request_id": client_request_id,
            "narrative_response": narrative,
            "action_type": "OBSERVATION",
            "state_changes": {},
            "director_analysis": "Hermes conversational response",
            "reasoning": "Text-only restoration lane",
            "entropy_impact": 0.0,
            "timestamp": time.time(),
        }

    @staticmethod
    def _error_response(
        narrative: str,
        request_id: str = "malformed_request",
        client_request_id: str = "",
    ) -> dict[str, Any]:
        return {
            "request_id": request_id,
            "client_request_id": client_request_id,
            "narrative_response": narrative,
            "action_type": "OBSERVATION",
            "state_changes": {},
            "director_analysis": "Hermes adapter error",
            "reasoning": "Text-only adapter failure",
            "entropy_impact": 0.0,
            "timestamp": time.time(),
        }

    def _load_state(self) -> None:
        state_path = cast(Path, self.config.state_file)
        if not state_path.exists():
            return
        try:
            if state_path.is_symlink() or state_path.stat().st_size > MAX_STATE_BYTES:
                raise ValueError("unsafe Hermes session state file")
            state = _strict_json_loads(state_path.read_text(encoding="utf-8"))
            if not isinstance(state, dict):
                raise ValueError("Hermes session state must be an object")
        except (OSError, json.JSONDecodeError, RecursionError, ValueError):
            print("Ignoring unreadable Hermes session state", flush=True)
            return
        session_id = state.get("session_id")
        if isinstance(session_id, str) and SAFE_IDENTIFIER_PATTERN.fullmatch(session_id):
            self.client.session_id = session_id.strip()
        processed = state.get("processed_request_ids", [])
        if isinstance(processed, list):
            self.processed_request_ids = [
                item
                for item in processed
                if isinstance(item, str) and SAFE_IDENTIFIER_PATTERN.fullmatch(item)
            ][-MAX_PROCESSED_REQUEST_IDS:]

    def _save_state(self) -> None:
        state_path = cast(Path, self.config.state_file)
        state_path.parent.mkdir(parents=True, exist_ok=True)
        state = {
            "session_id": self.client.session_id,
            "processed_request_ids": self.processed_request_ids,
        }
        self._atomic_write(state_path, json.dumps(state, indent=2) + "\n")

    def _write_response(self, response: dict[str, Any]) -> None:
        self._atomic_write(
            self.config.response_file,
            json.dumps(response, indent=2, ensure_ascii=False) + "\n",
        )

    @staticmethod
    def _atomic_write(path: Path, content: str) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        descriptor, temporary_name = tempfile.mkstemp(
            prefix=f".{path.name}.",
            suffix=".tmp",
            dir=path.parent,
            text=True,
        )
        temporary = Path(temporary_name)
        try:
            with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
                handle.write(content)
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temporary, path)
            try:
                directory_descriptor = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
            except (AttributeError, OSError):
                return
            try:
                os.fsync(directory_descriptor)
            finally:
                os.close(directory_descriptor)
        finally:
            temporary.unlink(missing_ok=True)

    def _read_request_bytes(self) -> bytes:
        flags = os.O_RDONLY
        if hasattr(os, "O_CLOEXEC"):
            flags |= os.O_CLOEXEC
        if hasattr(os, "O_NOFOLLOW"):
            flags |= os.O_NOFOLLOW
        descriptor = os.open(self.config.request_file, flags)
        try:
            file_status = os.fstat(descriptor)
            if not stat.S_ISREG(file_status.st_mode):
                raise OSError("request path is not a regular file")
            chunks: list[bytes] = []
            remaining = MAX_REQUEST_BYTES + 1
            while remaining > 0:
                chunk = os.read(descriptor, min(65536, remaining))
                if not chunk:
                    break
                chunks.append(chunk)
                remaining -= len(chunk)
            return b"".join(chunks)
        finally:
            os.close(descriptor)

    def _remove_request_if_unchanged(self, original_bytes: bytes) -> None:
        try:
            if self._read_request_bytes() == original_bytes:
                self.config.request_file.unlink()
        except FileNotFoundError:
            pass
        except OSError as exc:
            print(f"Could not remove EngAIn request file: {exc}", flush=True)

    def run(self) -> None:
        self.prepare()
        print(
            f"Hermes session adapter watching {self.config.request_file}",
            flush=True,
        )
        while True:
            self.process_once()
            time.sleep(self.config.poll_seconds)


class PidFileLock:
    def __init__(self, path: Path) -> None:
        self.path = path
        self.acquired = False

    def acquire(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        for _ in range(2):
            try:
                descriptor = os.open(
                    self.path,
                    os.O_CREAT | os.O_EXCL | os.O_WRONLY,
                    0o600,
                )
            except FileExistsError:
                if self._existing_process_is_alive():
                    raise HermesAdapterError(
                        f"another Hermes adapter is already running: {self.path}"
                    )
                self.path.unlink(missing_ok=True)
                continue
            with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
                handle.write(f"{os.getpid()}\n")
            self.acquired = True
            return
        raise HermesAdapterError(f"could not acquire adapter PID file: {self.path}")

    def _existing_process_is_alive(self) -> bool:
        try:
            pid = int(self.path.read_text(encoding="utf-8").strip())
            os.kill(pid, 0)
        except (OSError, ValueError):
            return False
        return True

    def release(self) -> None:
        if self.acquired:
            self.path.unlink(missing_ok=True)
            self.acquired = False


def parse_args(argv: Sequence[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Hermes provider worker for the existing EngAIn file bridge"
    )
    parser.add_argument(
        "--project-dir",
        type=Path,
        default=Path(__file__).resolve().parent,
    )
    parser.add_argument(
        "--hermes-executable",
        default=os.environ.get("ENGAIN_HERMES_EXECUTABLE", "hermes"),
    )
    parser.add_argument(
        "--provider",
        default=os.environ.get("ENGAIN_HERMES_PROVIDER", "openai-codex"),
    )
    parser.add_argument(
        "--model",
        default=os.environ.get("ENGAIN_HERMES_MODEL", "gpt-5.6-sol"),
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=float(os.environ.get("ENGAIN_HERMES_TIMEOUT", "30")),
    )
    parser.add_argument("--poll", type=float, default=0.1)
    parser.add_argument("--state-file", type=Path)
    parser.add_argument("--pid-file", type=Path)
    parser.add_argument(
        "--once",
        action="store_true",
        help="process at most one currently available request and exit",
    )
    return parser.parse_args(argv)


def main(argv: Sequence[str] | None = None) -> int:
    args = parse_args(argv)
    config = AdapterConfig(
        project_dir=args.project_dir,
        hermes_executable=args.hermes_executable,
        provider=args.provider,
        model=args.model,
        timeout_seconds=args.timeout,
        poll_seconds=args.poll,
        state_file=args.state_file,
        pid_file=args.pid_file,
    )
    os.chdir(config.project_dir)
    adapter = HermesSessionAdapter(config)
    lock = PidFileLock(cast(Path, config.pid_file))
    try:
        lock.acquire()
        adapter.prepare()
        if args.once:
            adapter.process_once()
        else:
            print(
                f"Hermes session adapter watching {config.request_file}",
                flush=True,
            )
            while True:
                adapter.process_once()
                time.sleep(config.poll_seconds)
    except KeyboardInterrupt:
        print("Hermes session adapter stopped", flush=True)
    except HermesAdapterError as exc:
        print(f"Hermes session adapter error: {exc}", file=sys.stderr, flush=True)
        return 1
    finally:
        lock.release()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
