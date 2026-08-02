extends CharacterBody2D

@onready var sprite = $AnimatedSprite2D
@onready var speech_label = $Label
@onready var input_box = $"../LineEdit"
@onready var snapshot_manager = $"../SnapshotManager"

# Don't use @onready for engain_bridge - find it manually
var engain_bridge

# Flying variables
const SPEED = 100.0
var flight_time = 0.0
var center_position = Vector2()

# AI Director integration
const AI_TIMEOUT_SECONDS = 180.0
const MAX_TYPED_INPUT_BYTES = 4096
var waiting_for_ai = false
var ai_timeout_timer: Timer
var active_request_id = ""
var active_client_request_id = ""
var active_submitted_text = ""
var request_sequence = 0
var speech_generation = 0
var fallback_responses = {
    "greeting": "Ancient draconic consciousness acknowledges your presence at this cosmic nexus.",
    "location": "We exist within the Cosmic Command Center, where reality bends to focused will.",
    "dragons": "Nine aspects of cosmic control manifest here - each dragon embodies fundamental forces.",
    "default": "The interface processes your intent through layers of draconic wisdom and cosmic understanding."
}

func _on_line_edit_text_submitted(text: String):
    var submitted_text = text.strip_edges()
    if submitted_text.is_empty():
        return
    if submitted_text.to_utf8_buffer().size() > MAX_TYPED_INPUT_BYTES:
        input_box.clear()
        speech_label.text = "Input is too long for the text-only EngAIn channel."
        return
    if waiting_for_ai:
        print("⏳ EngAIn is already processing a request")
        return

    print("🎮 Player input: ", submitted_text)

    if not engain_bridge:
        print("❌ ERROR: EngAIn bridge is null!")
        waiting_for_ai = false
        dragon_speak("EngAIn bridge not connected - using fallback.")
        return

    # Correlation exists before capture; capture completes before any visible UI mutation.
    var client_request_id = _new_client_request_id()
    active_client_request_id = client_request_id
    active_submitted_text = submitted_text
    var perception: Dictionary
    if snapshot_manager:
        perception = snapshot_manager.capture_request_perception(client_request_id)
    else:
        perception = _unavailable_request_perception(client_request_id)
    var additional_context = {
        "client_request_id": client_request_id,
        "companion_ref": "hermes_b",
        "perception": perception
    }

    var request_id = engain_bridge.send_to_engain(submitted_text, additional_context)
    if request_id.is_empty():
        active_client_request_id = ""
        active_submitted_text = ""
        dragon_speak("EngAIn request channel is busy. Please try again.")
        return
    active_request_id = request_id
    waiting_for_ai = true
    input_box.editable = false
    input_box.clear()
    input_box.placeholder_text = "EngAIn is thinking..."
    setup_ai_timeout()

func _new_client_request_id() -> String:
    request_sequence += 1
    return "dragon_%s_%d" % [Crypto.new().generate_random_bytes(16).hex_encode(), request_sequence]

func _unavailable_request_perception(_client_request_id: String) -> Dictionary:
    var captured_at = Time.get_unix_time_from_system()
    var capture_id = "cap_%s_unavailable" % Crypto.new().generate_random_bytes(16).hex_encode()
    return {
        "schema": "engain.runtime_perception.v1",
        "perception_state": "unavailable",
        "capture_id": capture_id,
        "capture_event": "message_received",
        "capture_phase": "pre_dispatch_player_view.v1",
        "captured_at": captured_at,
        "project_id": "engain_avatar",
        "scene_path": "res://addons/zwengain/scenes/EngAInDragon.tscn",
        "snapshot": null,
        "viewport": {
            "availability": "unavailable",
            "image_path": null,
            "image_sha256": null,
            "media_type": null,
            "width": null,
            "height": null,
            "reason": "viewport_unavailable"
        },
        "unavailable_reason": "viewport_unavailable"
    }

func setup_ai_timeout():
    """Setup timeout for AI response"""
    if not ai_timeout_timer:
        ai_timeout_timer = Timer.new()
        ai_timeout_timer.one_shot = true
        ai_timeout_timer.timeout.connect(_on_ai_timeout)
        add_child(ai_timeout_timer)
    ai_timeout_timer.stop()
    ai_timeout_timer.start(AI_TIMEOUT_SECONDS)

func _on_ai_timeout():
    """Handle AI timeout with fallback"""
    if waiting_for_ai:
        waiting_for_ai = false
        active_request_id = ""
        active_client_request_id = ""
        var fallback = get_fallback_response(active_submitted_text)
        active_submitted_text = ""
        dragon_speak(fallback)
        input_box.placeholder_text = "send command here"
        input_box.editable = true
        print("⏰ AI timeout - used fallback response")

func get_fallback_response(input_text: String) -> String:
    """Get fallback response when AI is unavailable"""
    var text_lower = input_text.to_lower()
    
    if "hi" in text_lower or "hello" in text_lower:
        return fallback_responses["greeting"]
    elif "where" in text_lower:
        return fallback_responses["location"]
    elif "dragon" in text_lower and "many" in text_lower:
        return fallback_responses["dragons"]
    else:
        return fallback_responses["default"]

func _ready():
    sprite.play("idle_flap")
    speech_label.text = "EngAIn consciousness initializing..."
    center_position = global_position
    
    print("🔍 DEBUG: Dragon _ready() called")
    print("🔍 DEBUG: Looking for EngAInBridge...")
    
    # Try multiple possible paths for the EngAIn bridge
    var possible_paths = [
        "EngAInBridge",           # Child of dragon
        "../EngAInBridge",        # Sibling of dragon  
        "/root/Node2D/EngAInBridge",  # Full path
        "/root/EngAInBridge"      # Root level
    ]
    
    for path in possible_paths:
        print("🔍 Trying path: ", path)
        engain_bridge = get_node_or_null(path)
        if engain_bridge:
            print("✅ Found EngAIn bridge at: ", path)
            break
    
    # Connect to EngAIn AI Director
    if engain_bridge:
        print("✅ EngAIn bridge connected!")
        engain_bridge.ai_decision_received.connect(_on_ai_decision)
        print("🧠 Connected to EngAIn AI Co-Director")
    else:
        print("❌ ERROR: EngAInBridge not found at any path!")
        print("🔍 Available children of dragon: ", get_children())
        print("🔍 Available siblings: ", get_parent().get_children() if get_parent() else "No parent")
        push_error("EngAInBridge not found - AI director will not work!")
    
    if snapshot_manager:
        print("📸 SnapshotManager connected for visual context")
        snapshot_manager.capture_event("scene_loaded", {"scene": "EngAInDragon", "ai_director": true})
    
    # Initial state setup
    setup_initial_state()
    
    print("🐉 EngAIn Dragon: AI Co-Director integration ready!")

func setup_initial_state():
    """Setup initial game state for AI director"""
    if engain_bridge:
        # Set initial scene context
        engain_bridge.current_game_state["current_scene"] = "cosmic_interface_with_dragons"
        engain_bridge.current_game_state["entropy_level"] = 45.0  # Stable but dynamic
        
        # Add environmental context
        engain_bridge.trigger_world_event("session_started", {
            "environment": "ancient_temple_with_energy_streams",
            "dragon_count": 9,
            "crowd_present": true,
            "energy_flows_active": true
        })

func _physics_process(delta):
    # Dragon flight pattern
    flight_time += delta
    var radius = 100.0
    var circle_speed = 1.0
    
    var target_x = center_position.x + cos(flight_time * circle_speed) * radius
    var target_y = center_position.y + sin(flight_time * circle_speed) * radius
    var target_position = Vector2(target_x, target_y)
    
    var direction = (target_position - global_position).normalized()
    velocity = direction * SPEED
    move_and_slide()

func _on_ai_decision(ai_decision_data: Dictionary):
    """Handle decision from EngAIn AI Director"""
    var response_request_id = str(ai_decision_data.get("request_id", ""))
    var response_client_request_id = str(ai_decision_data.get("client_request_id", ""))
    if (
        not waiting_for_ai
        or response_request_id != active_request_id
        or response_client_request_id != active_client_request_id
    ):
        print("⚠️ Ignored stale or mismatched EngAIn response")
        return

    var narrative_response = ai_decision_data.get("narrative_response", "")
    var action_type = ai_decision_data.get("action_type", "")
    var state_changes = ai_decision_data.get("state_changes", null)
    var entropy_impact = ai_decision_data.get("entropy_impact", null)
    if not narrative_response is String or narrative_response.strip_edges().is_empty():
        print("⚠️ Ignored non-text EngAIn response")
        return
    if action_type != "OBSERVATION":
        print("⚠️ Ignored non-observational EngAIn response")
        return
    if not state_changes is Dictionary or not state_changes.is_empty():
        print("⚠️ Ignored state-mutating EngAIn response")
        return
    if not (entropy_impact is int or entropy_impact is float) or float(entropy_impact) != 0.0:
        print("⚠️ Ignored entropy-mutating EngAIn response")
        return

    waiting_for_ai = false
    active_request_id = ""
    active_client_request_id = ""
    active_submitted_text = ""
    if ai_timeout_timer:
        ai_timeout_timer.stop()
    var director_analysis = ai_decision_data.get("director_analysis", "")

    # Speak the AI-generated response
    dragon_speak(narrative_response)
    
    # Reset input placeholder
    input_box.placeholder_text = "send command here"
    input_box.editable = true
    
    print("🎭 AI Director Action: ", action_type)
    if director_analysis:
        print("🧠 Analysis: ", director_analysis.substr(0, 100), "...")

func apply_ai_decision_effects(action_type: String, decision_data: Dictionary):
    """Apply visual/mechanical effects based on AI decision"""
    
    match action_type:
        "ENTROPY_SHIFT":
            # Visual effect for entropy changes
            var entropy_impact = decision_data.get("entropy_impact", 0.0)
            if abs(entropy_impact) > 3.0:
                create_entropy_effect(entropy_impact)
        
        "TENSION_ESCALATION":
            # Dramatic visual effect
            create_tension_effect()
        
        "MYSTERY_REVEAL":
            # Revelation effect
            create_revelation_effect()
        
        "CHARACTER_DEVELOPMENT":
            # Character growth effect
            create_character_effect()

func create_entropy_effect(impact: float):
    """Visual effect for entropy changes"""
    var color = Color.RED if impact > 0 else Color.BLUE
    sprite.modulate = color
    var tween = create_tween()
    tween.tween_property(sprite, "modulate", Color.WHITE, 1.0)
    print("⚡ Entropy effect: ", impact)

func create_tension_effect():
    """Visual effect for tension escalation"""
    sprite.modulate = Color.ORANGE
    var tween = create_tween()
    tween.tween_property(sprite, "modulate", Color.WHITE, 0.8)
    print("🔥 Tension escalation effect")

func create_revelation_effect():
    """Visual effect for mystery reveals"""
    sprite.modulate = Color.CYAN
    var tween = create_tween()
    tween.tween_property(sprite, "modulate", Color.WHITE, 1.2)
    print("💡 Mystery revelation effect")

func create_character_effect():
    """Visual effect for character development"""
    sprite.modulate = Color.YELLOW
    var tween = create_tween()
    tween.tween_property(sprite, "modulate", Color.WHITE, 1.0)
    print("✨ Character development effect")

func dragon_speak(text: String):
    speech_generation += 1
    var generation = speech_generation
    print("🐉 Dragon (EngAIn): ", text)
    
    # Capture AI-generated speech
    if snapshot_manager:
        snapshot_manager.capture_event("ai_dragon_spoke", {
            "text": text,
            "ai_generated": true,
            "director_active": true
        })
    
    # Display text
    speech_label.text = text
    
    # Speaking effect
    sprite.modulate = Color.YELLOW
    var tween = create_tween()
    tween.tween_property(sprite, "modulate", Color.WHITE, 0.5)
    
    # Auto-clear based on text length
    var display_time = max(3.0, min(10.0, text.length() * 0.05))
    await get_tree().create_timer(display_time).timeout
    if generation == speech_generation:
        speech_label.text = "EngAIn Dragon awaits your input..."

func _input(event):
    if event is InputEventKey and event.pressed:
        match event.keycode:
            KEY_F12:
                # Manual snapshot
                if snapshot_manager:
                    snapshot_manager.manual_snapshot("Manual snapshot with AI director active")
                    print("📸 Manual snapshot captured")
            
            KEY_F11:
                # Show AI director stats
                if engain_bridge:
                    engain_bridge.print_current_state()
                    print("🧠 Current Entropy: ", engain_bridge.get_current_entropy())
                    print("📈 Narrative Tension: ", engain_bridge.get_narrative_tension())
            
            KEY_F10:
                print("🔒 Manual AI event trigger disabled in the serialized text-only lane")

# Public API for other systems to interact with AI director
func request_ai_decision(context: String, additional_data: Dictionary = {}):
    """Legacy API disabled while the single text-only request lane is active"""
    push_warning("request_ai_decision is disabled; use the serialized LineEdit lane")

func get_ai_director_state() -> Dictionary:
    """Get current AI director state"""
    if engain_bridge:
        return {
            "entropy": engain_bridge.get_current_entropy(),
            "tension": engain_bridge.get_narrative_tension(),
            "waiting_for_ai": waiting_for_ai
        }
    return {}

func trigger_ai_event(event_name: String, event_data: Dictionary = {}):
    """Trigger an event that the AI director should respond to"""
    if engain_bridge:
        engain_bridge.trigger_world_event(event_name, event_data)
