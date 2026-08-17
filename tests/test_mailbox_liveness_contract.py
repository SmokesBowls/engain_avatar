from __future__ import annotations

import json
from pathlib import Path

import pytest

from hermes_session_adapter import AdapterConfig, HermesAdapterError, HermesSessionAdapter


CALL_ID = "req_0123456789abcdef0123456789abcdef"


def _adapter(tmp_path: Path) -> HermesSessionAdapter:
    config = AdapterConfig(project_dir=tmp_path, mailbox_root=tmp_path / "runtime-mailboxes")
    return HermesSessionAdapter(config, director_bridge=object())


def _request(now: float) -> dict[str, object]:
    return {
        "call_id": CALL_ID,
        "expires_at": now + 185.0,
        "player_input": "hello",
        "game_state": {},
        "additional_context": {
            "client_request_id": "dragon_0123456789abcdef0123456789abcdef_1",
            "companion_ref": "hermes_b",
            "perception": {
                "schema": "engain.runtime_perception.v1",
                "perception_state": "unavailable",
                "capture_id": "cap_0123456789abcdef0123456789abcdef_1",
                "capture_event": "message_received",
                "capture_phase": "pre_dispatch_player_view.v1",
                "captured_at": now,
                "project_id": "engain_avatar",
                "scene_path": "res://addons/zwengain/scenes/EngAInDragon.tscn",
                "snapshot": None,
                "viewport": {"availability": "unavailable", "image_path": None, "image_sha256": None, "media_type": None, "width": None, "height": None, "reason": "viewport_unavailable"},
                "unavailable_reason": "viewport_unavailable",
            },
        },
        "timestamp": now,
        "request_id": CALL_ID,
    }


def test_2d_mailbox_is_caller_scoped_and_outside_project(tmp_path: Path) -> None:
    adapter = _adapter(tmp_path)
    assert adapter.config.request_file == tmp_path / "runtime-mailboxes/dragon2d/request.json"
    assert adapter.config.response_file == tmp_path / "runtime-mailboxes/dragon2d/response.json"
    assert tmp_path not in adapter.config.request_file.parents[len(tmp_path.parents):]


def test_publication_rejects_immediately_without_live_listener(tmp_path: Path) -> None:
    adapter = _adapter(tmp_path)
    temporary = tmp_path / "request.tmp"
    temporary.write_text(json.dumps(_request(1000.0)))
    with pytest.raises(HermesAdapterError, match="LISTENER_ABSENT"):
        adapter.publish_request(temporary, now=1000.0)
    assert temporary.exists()
    assert not adapter.config.request_file.exists()


def test_live_request_is_busy_but_expired_request_is_cleared_as_stale(tmp_path: Path) -> None:
    adapter = _adapter(tmp_path)
    adapter.mark_listener_ready(now=1000.0)
    adapter.config.request_file.parent.mkdir(parents=True, exist_ok=True)
    adapter.config.request_file.write_text(json.dumps(_request(1000.0)))
    second = tmp_path / "second.tmp"
    second.write_text(json.dumps(_request(1001.0)))
    with pytest.raises(HermesAdapterError, match="MAILBOX_BUSY"):
        adapter.publish_request(second, now=1001.0)
    assert adapter.config.request_file.exists()

    with pytest.raises(HermesAdapterError, match="MAILBOX_STALE"):
        adapter.publish_request(second, now=1200.0)
    assert not adapter.config.request_file.exists()
    assert second.exists()


def test_request_requires_matching_call_id_and_future_expiry(tmp_path: Path) -> None:
    adapter = _adapter(tmp_path)
    payload = _request(1000.0)
    payload["call_id"] = "req_ffffffffffffffffffffffffffffffff"
    with pytest.raises(Exception, match="call_id"):
        adapter._validate_request(payload, validation_time=1000.0)
    payload = _request(1000.0)
    payload["expires_at"] = 999.0
    with pytest.raises(Exception, match="expired"):
        adapter._validate_request(payload, validation_time=1000.0)


def test_response_echoes_call_id(tmp_path: Path) -> None:
    adapter = _adapter(tmp_path)
    payload = _request(1000.0)

    validated = adapter._validate_request(payload, validation_time=1000.0)
    response = adapter._error_response("safe", validated.request_id, validated.client_request_id, call_id=validated.call_id)
    assert response["call_id"] == CALL_ID
