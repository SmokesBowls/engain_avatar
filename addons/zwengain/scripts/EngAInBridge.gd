# EngAInBridge.gd - Real AI Co-Director Integration
extends Node

signal ai_decision_received(decision_data)
signal state_sync_complete()

const MAILBOX_ROOT = "/mnt/data-drive/engain-runtime-mailboxes/dragon2d"
var engain_request_file = MAILBOX_ROOT + "/request.json"
var engain_response_file = MAILBOX_ROOT + "/response.json"
const CALL_LIFETIME_SECONDS = 185.0
const LISTENER_ABSENT = "LISTENER_ABSENT"
const MAILBOX_BUSY = "MAILBOX_BUSY"
const MAILBOX_STALE = "MAILBOX_STALE"
var file_watcher_timer: Timer
var last_response_time = 0.0
var pending_request_id = ""
var pending_call_id = ""
var pending_client_request_id = ""
var pending_capture_id = ""
var pending_requested_state = ""
var pending_captured_at = 0.0
var pending_metadata_sha256: Variant = null
var pending_image_sha256: Variant = null
const HARD_REJECTION_CODES = [
    "SCHEMA_INVALID", "COMPANION_REF_INVALID", "CLIENT_REQUEST_ID_MISMATCH",
    "CAPTURE_ID_MISMATCH", "CAPTURE_EVENT_INVALID", "CAPTURE_PHASE_INVALID",
    "PROJECT_ID_MISMATCH", "SCENE_IDENTITY_MISMATCH", "CAPTURE_STALE",
    "METADATA_PATH_REJECTED", "METADATA_HASH_MISMATCH",
    "METADATA_CONTENT_MISMATCH", "IMAGE_PATH_REJECTED", "IMAGE_HASH_MISMATCH",
    "UNSUPPORTED_IMAGE_TYPE", "IMAGE_DIMENSION_MISMATCH",
    "UNSUPPORTED_NATIVE_IMAGE_ROUTE"
]
const PROVIDER_FAILURE_CODES = [
    "PROVIDER_TIMEOUT", "PROVIDER_FAILURE", "SESSION_IDENTITY_MISSING",
    "SESSION_IDENTITY_MISMATCH"
]

# Game state tracking
var current_game_state = {
    "characters": {},
    "world_state": {},
    "player_stats": {"level": 1, "entropy_mastery": 0.0},
    "narrative_threads": [],
    "entropy_level": 50.0,
    "current_scene": "cosmic_interface",
    "pending_decisions": [],
    "recent_actions": []
}

func _ready():
    # Set up file watcher for EngAIn responses
    file_watcher_timer = Timer.new()
    file_watcher_timer.wait_time = 0.1
    file_watcher_timer.timeout.connect(_check_for_ai_response)
    add_child(file_watcher_timer)
    file_watcher_timer.start()
    
    # Initialize game state
    initialize_game_state()
    
    print("🧠 EngAIn Bridge: Ready for AI co-direction")
    print("📡 Communication channel: JSON file exchange")

func initialize_game_state():
    """Initialize the game state with current scene data"""
    current_game_state["characters"] = {
        "player": {
            "name": "Consciousness",
            "role": "reality_manipulator", 
            "loyalty": 1.0,
            "abilities": ["entropy_sight", "dimensional_awareness"]
        },
        "dragon_council": {
            "count": 9,
            "aspects": ["Time", "Space", "Memory", "Dream", "Paradox", "Entropy", "Anchor", "Echo", "Transformation"],
            "collective_wisdom": 0.8,
            "cooperation_level": 0.9
        }
    }
    
    current_game_state["world_state"] = {
        "location": "Cosmic Command Center",
        "environment": "Ancient temple with energy streams and crowds",
        "akashic_flows_discovered": false,
        "reality_stability": 0.75,
        "dimensional_anchors": ["TimelineAnchor", "MandelaLock"],
        "active_phenomena": ["dragon_flight_patterns", "energy_currents", "crowd_movement"]
    }
    
    sync_with_snapshot_manager()

func sync_with_snapshot_manager():
    """Sync state with SnapshotManager if available"""
    var snapshot_manager = get_node_or_null("../SnapshotManager")
    if snapshot_manager:
        print("🔄 Syncing state with SnapshotManager")

func send_to_engain(player_input: String, additional_context: Dictionary = {}) -> String:
    """Send player input and game state to EngAIn for AI decision"""
    
    # Update recent actions
    current_game_state["recent_actions"].append(extract_action_type(player_input))
    if current_game_state["recent_actions"].size() > 5:
        # Keep only the last 5 actions
        var keep_count = 5
        var total_count = current_game_state["recent_actions"].size()
        var new_actions = []
        for i in range(total_count - keep_count, total_count):
            new_actions.append(current_game_state["recent_actions"][i])
        current_game_state["recent_actions"] = new_actions
    
    # Build comprehensive request
    var request_id = generate_request_id()
    var request_timestamp = Time.get_unix_time_from_system()
    var engain_request = {
        "call_id": request_id,
        "expires_at": request_timestamp + CALL_LIFETIME_SECONDS,
        "player_input": player_input,
        "game_state": current_game_state.duplicate(true),
        "additional_context": additional_context,
        "timestamp": request_timestamp,
        "request_id": request_id
    }
    
    # Write request file for EngAIn
    var full_path = ProjectSettings.globalize_path("res://") + engain_request_file
    print("🔍 DEBUG: Trying to write to: ", full_path)
    
    if FileAccess.file_exists(engain_request_file):
        push_warning("EngAIn Bridge: An unclaimed request is already pending")
        return ""
    var json_content = JSON.stringify(engain_request, "\t")
    var wire_request = JSON.parse_string(json_content)
    if not wire_request is Dictionary:
        push_error("EngAIn Bridge: Failed request wire serialization")
        return ""
    var wire_context = wire_request.get("additional_context", {})
    # Bind the exact expected response provenance before publication makes the
    # request visible to the adapter. Values come from the serialized wire form
    # so floating-point timestamps match what the adapter actually receives.
    pending_request_id = request_id
    pending_call_id = request_id
    pending_client_request_id = str(wire_context.get("client_request_id", ""))
    var perception = wire_context.get("perception", {})
    pending_capture_id = str(perception.get("capture_id", "")) if perception is Dictionary else ""
    pending_requested_state = str(perception.get("perception_state", "")) if perception is Dictionary else ""
    var captured_at = perception.get("captured_at", 0.0) if perception is Dictionary else 0.0
    pending_captured_at = float(captured_at) if captured_at is float or captured_at is int else 0.0
    var snapshot = perception.get("snapshot") if perception is Dictionary else null
    pending_metadata_sha256 = snapshot.get("metadata_sha256") if snapshot is Dictionary else null
    var viewport = perception.get("viewport") if perception is Dictionary else null
    pending_image_sha256 = viewport.get("image_sha256") if viewport is Dictionary else null
    var temporary_path = ".engain_request.%s.tmp" % request_id
    var file = FileAccess.open(temporary_path, FileAccess.WRITE)
    if file:
        file.store_string(json_content)
        file.close()
        if not _publish_request_file(temporary_path):
            DirAccess.remove_absolute(ProjectSettings.globalize_path("res://" + temporary_path))
            _clear_pending_response_expectation()
            push_error("EngAIn Bridge: Failed atomic request publication")
            return ""
        print("🎯 Sent to EngAIn: ", player_input)
        print("📁 Request file written to: ", full_path)
        print("📝 File size: ", FileAccess.get_file_as_bytes(engain_request_file).size(), " bytes")
        print("📊 Game State - Entropy: %.1f, Tension: %.1f" % [
            current_game_state["entropy_level"],
            calculate_current_tension()
        ])
        
        # Verify file exists immediately after writing
        if FileAccess.file_exists(engain_request_file):
            print("✅ File exists after write")
        else:
            print("❌ File does NOT exist after write")
        return request_id
    else:
        _clear_pending_response_expectation()
        print("❌ Failed to open file for writing: ", engain_request_file)
        print("❌ Error: ", FileAccess.get_open_error())
        return ""

func _publish_request_file(temporary_path: String) -> bool:
    var output: Array = []
    var result = OS.execute("/usr/bin/python3", [
        ProjectSettings.globalize_path("res://hermes_session_adapter.py"),
        "--publish-request",
        ProjectSettings.globalize_path("res://" + temporary_path)
    ], output, true)
    var detail = "\n".join(output)
    if result != 0:
        if detail.contains(LISTENER_ABSENT):
            push_warning(LISTENER_ABSENT + ": no live mailbox worker")
        elif detail.contains(MAILBOX_STALE):
            push_warning(MAILBOX_STALE + ": expired abandoned call cleared")
        else:
            push_warning(MAILBOX_BUSY + ": live call is already pending")
        return false
    return detail.contains("ENGAIN_REQUEST_PUBLISHED=1")

func extract_action_type(input_text: String) -> String:
    """Extract action type for recent actions tracking"""
    var text_lower = input_text.to_lower()
    
    if "activate" in text_lower or "use" in text_lower:
        return "ACTION_TAKEN"
    elif "look" in text_lower or "see" in text_lower or "observe" in text_lower:
        return "EXPLORATION"
    elif "talk" in text_lower or "ask" in text_lower or "say" in text_lower:
        return "COMMUNICATION"
    elif "where" in text_lower or "how" in text_lower or "what" in text_lower:
        return "INQUIRY"
    else:
        return "GENERAL_INPUT"

func calculate_current_tension() -> float:
    """Calculate current narrative tension for context"""
    var tension = 0.0
    tension += current_game_state["entropy_level"] * 0.4
    tension += current_game_state["pending_decisions"].size() * 8.0
    tension += current_game_state["narrative_threads"].size() * 5.0
    return min(100.0, tension)

func generate_request_id() -> String:
    """Generate unique request ID"""
    return "req_%s" % Crypto.new().generate_random_bytes(16).hex_encode()

func _check_for_ai_response():
    """Check for EngAIn's response"""
    if FileAccess.file_exists(engain_response_file):
        print("📥 Found AI response file!")
        var response_path = engain_response_file if engain_response_file.is_absolute_path() else ProjectSettings.globalize_path("res://" + engain_response_file)
        var helper_output: Array = []
        var helper_status = OS.execute("/usr/bin/python3", [
            ProjectSettings.globalize_path("res://hermes_session_adapter.py"),
            "--claim-response",
            response_path
        ], helper_output, true)
        if helper_status != 0:
            push_warning("EngAIn Bridge: Failed descriptor-bound response claim")
            return
        var encoded_response = ""
        for output_line in "\n".join(helper_output).split("\n"):
            if output_line.begins_with("ENGAIN_RESPONSE_JSON_BASE64="):
                encoded_response = output_line.trim_prefix("ENGAIN_RESPONSE_JSON_BASE64=").strip_edges()
                break
        if encoded_response.is_empty():
            push_warning("EngAIn Bridge: Response claim returned no strict JSON")
            return
        var response_bytes = Marshalls.base64_to_raw(encoded_response)
        if response_bytes.size() > 65536:
            push_warning("EngAIn Bridge: Rejected oversized response")
            return
        var json = JSON.new()
        var parse_result = json.parse(response_bytes.get_string_from_utf8())
        if parse_result != OK:
            push_warning("EngAIn Bridge: Rejected malformed claimed response")
            return
        var ai_decision = json.data
        if not ai_decision is Dictionary:
            push_warning("EngAIn Bridge: Rejected non-object response")
            return
        var response_time = ai_decision.get("timestamp", 0.0)
        if not (response_time is float or response_time is int) or not is_finite(float(response_time)):
            push_warning("EngAIn Bridge: Rejected invalid response timestamp")
            return
        if not _validate_workload_3_response(ai_decision):
            push_warning("EngAIn Bridge: Rejected untrusted or uncorrelated response")
            return
        # Active request identity and exact frozen provenance govern acceptance.
        # Wall-clock timestamps are non-monotonic and cannot safely order replies.
        last_response_time = float(response_time)
        # Validate before any state processing or signal emission.
        process_ai_decision(ai_decision)
        _clear_pending_response_expectation()
        print("🧠 EngAIn Decision: ", ai_decision.get("action_type", "unknown"))
        print("💭 Reasoning: ", ai_decision.get("reasoning", "").substr(0, 100), "...")

func _clear_pending_response_expectation():
    pending_request_id = ""
    pending_call_id = ""
    pending_client_request_id = ""
    pending_capture_id = ""
    pending_requested_state = ""
    pending_captured_at = 0.0
    pending_metadata_sha256 = null
    pending_image_sha256 = null

func _validate_workload_3_response(ai_decision: Variant) -> bool:
    var response_keys = [
        "call_id", "request_id", "client_request_id", "narrative_response", "action_type",
        "state_changes", "director_analysis", "reasoning", "entropy_impact",
        "timestamp", "provider_session_ref", "perception_result"
    ]
    if pending_call_id.is_empty():
        response_keys.erase("call_id")
    if not _has_exact_keys(ai_decision, response_keys):
        return false
    var response_call_id = ai_decision.get("call_id")
    if not pending_call_id.is_empty() and response_call_id != pending_call_id:
        return false
    if pending_request_id.is_empty() or ai_decision.get("request_id") != pending_request_id:
        return false
    if pending_client_request_id.is_empty() or ai_decision.get("client_request_id") != pending_client_request_id:
        return false
    if ai_decision.get("action_type") != "OBSERVATION":
        return false
    var state_changes = ai_decision.get("state_changes")
    if not state_changes is Dictionary or not state_changes.is_empty():
        return false
    var entropy_impact = ai_decision.get("entropy_impact")
    if not (entropy_impact is float or entropy_impact is int) or not is_finite(float(entropy_impact)) or float(entropy_impact) != 0.0:
        return false
    if not ai_decision.get("narrative_response") is String or ai_decision.get("narrative_response").is_empty():
        return false
    if not ai_decision.get("director_analysis") is String or not ai_decision.get("reasoning") is String:
        return false
    var provider_ref = ai_decision.get("provider_session_ref")
    if not _has_exact_keys(provider_ref, [
        "companion_ref", "provider", "model", "session_id"
    ]) or (
        provider_ref.get("companion_ref") != "hermes_b"
        or provider_ref.get("provider") != "openai-codex"
        or provider_ref.get("model") != "gpt-5.6-sol"
        or provider_ref.get("session_id") != "20260731_065008_63a62d"
    ):
        return false
    var perception_result = ai_decision.get("perception_result")
    if not _has_exact_keys(perception_result, [
        "schema", "requested_state", "effective_state", "capture_id",
        "capture_event", "capture_phase", "captured_at", "metadata_sha256",
        "image_sha256", "structured_snapshot_supplied", "viewport_image_attached",
        "failure_code"
    ]) or perception_result.get("schema") != "engain.runtime_perception_result.v1":
        return false
    if perception_result.get("effective_state") not in ["full", "structured_only", "unavailable", "rejected"]:
        return false
    var effective_state = perception_result.get("effective_state")
    if effective_state == "full" and perception_result.get("viewport_image_attached") != true:
        return false
    if effective_state != "full" and perception_result.get("viewport_image_attached") != false:
        return false
    var response_capture_id = perception_result.get("capture_id")
    if response_capture_id != null and response_capture_id != pending_capture_id:
        return false
    if effective_state != "rejected" and (
        perception_result.get("requested_state") != pending_requested_state
        or response_capture_id != pending_capture_id
        or perception_result.get("capture_event") != "message_received"
        or perception_result.get("capture_phase") != "pre_dispatch_player_view.v1"
        or perception_result.get("captured_at") != pending_captured_at
    ):
        return false
    if effective_state == "full":
        if (
            pending_requested_state != "full"
            or perception_result.get("structured_snapshot_supplied") != true
            or perception_result.get("metadata_sha256") != pending_metadata_sha256
            or perception_result.get("image_sha256") != pending_image_sha256
            or perception_result.get("failure_code") != null
        ):
            return false
    elif effective_state == "structured_only":
        if (
            pending_requested_state not in ["full", "structured_only"]
            or perception_result.get("structured_snapshot_supplied") != true
            or perception_result.get("metadata_sha256") != pending_metadata_sha256
        ):
            return false
        if pending_requested_state == "full" and (
            perception_result.get("image_sha256") != pending_image_sha256
            or perception_result.get("failure_code") not in [null, "IMAGE_MISSING"]
        ):
            return false
        if pending_requested_state == "structured_only" and (
            perception_result.get("image_sha256") != null
            or perception_result.get("failure_code") != null
        ):
            return false
    elif effective_state == "unavailable":
        if perception_result.get("structured_snapshot_supplied") != false:
            return false
        if pending_requested_state == "unavailable" and (
            perception_result.get("metadata_sha256") != null
            or perception_result.get("image_sha256") != null
            or perception_result.get("failure_code") != null
        ):
            return false
        if pending_requested_state in ["full", "structured_only"] and (
            perception_result.get("metadata_sha256") != pending_metadata_sha256
            or perception_result.get("image_sha256") != null
            or perception_result.get("failure_code") != "METADATA_MISSING"
        ):
            return false
    else:
        var failure_code = perception_result.get("failure_code")
        if perception_result.get("structured_snapshot_supplied") != false:
            return false
        if failure_code in HARD_REJECTION_CODES:
            if (
                perception_result.get("requested_state") != "unavailable"
                or response_capture_id != null
                or perception_result.get("capture_event") != null
                or perception_result.get("capture_phase") != null
                or perception_result.get("captured_at") != null
                or perception_result.get("metadata_sha256") != null
                or perception_result.get("image_sha256") != null
            ):
                return false
        elif failure_code in PROVIDER_FAILURE_CODES:
            if (
                perception_result.get("requested_state") != pending_requested_state
                or response_capture_id != pending_capture_id
                or perception_result.get("capture_event") != "message_received"
                or perception_result.get("capture_phase") != "pre_dispatch_player_view.v1"
                or perception_result.get("captured_at") != pending_captured_at
                or perception_result.get("metadata_sha256") != pending_metadata_sha256
                or perception_result.get("image_sha256") != pending_image_sha256
            ):
                return false
        else:
            return false
    return true

func _has_exact_keys(value: Variant, expected_keys: Array) -> bool:
    if not value is Dictionary or value.size() != expected_keys.size():
        return false
    for key in expected_keys:
        if not value.has(key):
            return false
    return true

func _is_sha256(value: Variant) -> bool:
    return value is String and value.length() == 64 and value.is_valid_hex_number()

func process_ai_decision(ai_decision: Dictionary):
    """Process and apply EngAIn's decision"""
    
    # Apply state changes from AI
    var state_changes = ai_decision.get("state_changes", {})
    apply_state_changes(state_changes)
    
    # Update entropy based on AI decision
    var entropy_impact = ai_decision.get("entropy_impact", 0.0)
    if entropy_impact != 0.0:
        current_game_state["entropy_level"] += entropy_impact
        current_game_state["entropy_level"] = clampf(current_game_state["entropy_level"], 0.0, 100.0)
        print("⚡ Entropy changed by %.1f to %.1f" % [entropy_impact, current_game_state["entropy_level"]])
    
    # Add to narrative threads if this creates new story elements
    var action_type = ai_decision.get("action_type", "")
    if action_type in ["NARRATIVE_BRANCH", "MYSTERY_REVEAL", "CHARACTER_DEVELOPMENT"]:
        add_narrative_thread(ai_decision)
    
    # Emit signal with AI decision data
    ai_decision_received.emit(ai_decision)

func apply_state_changes(changes: Dictionary):
    """Apply state changes from EngAIn"""
    
    # Update world state
    if changes.has("world_state"):
        for key in changes["world_state"]:
            current_game_state["world_state"][key] = changes["world_state"][key]
            print("🌍 World updated: ", key, " = ", changes["world_state"][key])
    
    # Update characters
    if changes.has("characters"):
        for char_name in changes["characters"]:
            if not current_game_state["characters"].has(char_name):
                current_game_state["characters"][char_name] = {}
            
            for prop in changes["characters"][char_name]:
                current_game_state["characters"][char_name][prop] = changes["characters"][char_name][prop]
            print("👤 Character updated: ", char_name)
    
    # Update player stats
    if changes.has("player_stats"):
        for stat in changes["player_stats"]:
            current_game_state["player_stats"][stat] = changes["player_stats"][stat]
            print("📊 Player stat updated: ", stat, " = ", changes["player_stats"][stat])

func add_narrative_thread(ai_decision: Dictionary):
    """Add new narrative thread based on AI decision"""
    var thread = {
        "id": generate_request_id(),
        "type": ai_decision.get("action_type", "unknown"),
        "description": ai_decision.get("director_analysis", "AI-generated narrative thread"),
        "urgency": calculate_thread_urgency(ai_decision),
        "created_time": Time.get_unix_time_from_system()
    }
    
    current_game_state["narrative_threads"].append(thread)
    print("📖 New narrative thread: ", thread["type"])

func calculate_thread_urgency(ai_decision: Dictionary) -> float:
    """Calculate urgency of narrative thread"""
    var action_type = ai_decision.get("action_type", "")
    var urgency_map = {
        "TENSION_ESCALATION": 0.9,
        "CONSEQUENCE_TRIGGER": 0.8,
        "ENTROPY_SHIFT": 0.7,
        "PLAYER_CHOICE": 0.6,
        "NARRATIVE_BRANCH": 0.5,
        "CHARACTER_DEVELOPMENT": 0.4,
        "MYSTERY_REVEAL": 0.3,
        "WORLD_BUILDING": 0.2
    }
    return urgency_map.get(action_type, 0.5)

# Public API functions
func get_current_entropy() -> float:
    return current_game_state["entropy_level"]

func get_narrative_tension() -> float:
    return calculate_current_tension()

func add_pending_decision(decision_description: String):
    current_game_state["pending_decisions"].append({
        "description": decision_description,
        "timestamp": Time.get_unix_time_from_system()
    })
    print("⚠️ Pending decision added: ", decision_description)

func resolve_pending_decision(index: int):
    if index < current_game_state["pending_decisions"].size():
        var resolved = current_game_state["pending_decisions"][index]
        current_game_state["pending_decisions"].remove_at(index)
        print("✅ Decision resolved: ", resolved["description"])

func update_character_relationship(char_name: String, property: String, value):
    if not current_game_state["characters"].has(char_name):
        current_game_state["characters"][char_name] = {}
    
    current_game_state["characters"][char_name][property] = value
    print("💫 Character relationship updated: ", char_name, ".", property, " = ", value)

func trigger_world_event(event_name: String, event_data: Dictionary = {}):
    current_game_state["world_state"][event_name + "_triggered"] = true
    current_game_state["world_state"][event_name + "_data"] = event_data
    print("🌟 World event triggered: ", event_name)

# Debug functions
func print_current_state():
    print("=== CURRENT GAME STATE ===")
    print("Entropy: ", current_game_state["entropy_level"])
    print("Scene: ", current_game_state["current_scene"])
    print("Characters: ", current_game_state["characters"].keys())
    print("Narrative Threads: ", current_game_state["narrative_threads"].size())
    print("Pending Decisions: ", current_game_state["pending_decisions"].size())
    print("Recent Actions: ", current_game_state["recent_actions"])
    print("=========================")
