# ENGAV-0002 — Hermes Embodiment Session Lock

Status: **ACCEPTED / LOCKED**

Closure recorded: 2026-08-02 (operator-local time, UTC-07:00)

## Accepted result

The human operator accepted the live, manually driven session as successful:

- the Dragon listened to manually entered messages;
- the Dragon spoke provider responses in the running scene;
- the Dragon carried conversational context across separate messages;
- the Dragon received a correlated viewport image and described current visible details;
- the Dragon honored the later instruction to end the session.

The operator, not automation, entered the live-window messages. No automated window interaction or live-window screenshot is part of this closure record.

## Persisted Hermes agent/session identity

The accepted run used Hermes profile `default` and persisted session ID:

`20260731_065008_63a62d`

That identity manifests at these boundaries:

1. `hermes_session_adapter.py`: `PERSISTED_HERMES_B_SESSION_ID` freezes the expected ID; adapter preparation, provider receipts, persisted state, and response construction reject substitution.
2. `hermes_session_adapter.py`: every resumed provider invocation emits `--resume 20260731_065008_63a62d`.
3. `addons/zwengain/scripts/EngAInBridge.gd`: the response validator requires `provider_ref.session_id` to equal the same ID.
4. `.godot/engain_hermes_session.json`: ignored runtime state records the provider/model/session tuple and processed request IDs. This file is runtime state, not a committed source artifact.
5. Hermes profile `default` session storage: the transcript is addressable as `@session:default/20260731_065008_63a62d`.
6. The observed provider process argv for the accepted closing request contained the same resumed session ID and a correlated `--image` argument.

Provider identity for the locked run was `openai-codex` / `gpt-5.6-sol`, companion reference `hermes_b`.

## Sight proof

The accepted visual request used:

- Hermes transcript user message ID: `26785`
- Hermes transcript assistant message ID: `26786`
- capture ID: `cap_e57b3176ceb751f06c5db19ea449ac6a_1`
- client request ID: `dragon_3e0fff675525e0870362fdfcfbdf47ba_1`
- capture phase: `pre_dispatch_player_view.v1`
- image: `snapshots/perception_cap_e57b3176ceb751f06c5db19ea449ac6a_1.png`
- dimensions: `1152x648`
- sidecar SHA-256: `301f57841ebebef07a4a42af78753ab52e1e4f018ce2bf839a384987602d6533`
- independently measured PNG SHA-256: `301f57841ebebef07a4a42af78753ab52e1e4f018ce2bf839a384987602d6533`

The provider's exact accepted visual narrative was:

> The supplied runtime identifies this place as the Cosmic Command Center. The viewport shows an enormous isometric hall excavated from dark rock and covered in glowing orange-gold circuitry. At the upper center, a sealed ornate doorway marked by a jagged blue symbol stands on a raised platform between two luminous glasslike columns. Wide staircases climb along the left and right walls.
>
> A bright cyan conduit enters from the bottom, branches across the floor, and converges on a pyramidal holographic apparatus to the upper right. Above it rises a tall cylindrical projection containing a suspended humanoid outline. Near the left-center of the hall, a large red-and-gold dragon hovers over an octagonal floor diagram while the message "EngAIn consciousness initializing..." hangs nearby.
>
> The chamber is crowded with dozens of small humanoid figures and several dark quadrupedal animals. People stand alone or in clusters among benches, tables, rugs, crates, stone slabs, and scattered debris; some furnishings are upright while others are overturned. Golden geometric markings connect the gathering areas, machinery, stairs, and central floor patterns. An active text-entry field overlays the bottom of the viewport and contains: "describe the scene".

The transcript records `viewport_image_available: true`. The description identifies details not supplied by the structured runtime payload, including visible colors, objects, spatial relationships, and text in the image.

## Context and closing proof

The next manually entered message told the Dragon that the test succeeded and to end the session. It was handled in the same persisted Hermes session:

- Hermes transcript user message ID: `26791`
- Hermes transcript assistant message ID: `26794`
- request ID: `req_8c72cacf00290c5fdafa9ae24677137d`
- client request ID: `dragon_215d28a4c1f52ba24ea5d2263b130bcb_2`
- capture ID: `cap_3d235c2321515087e26aef69703c4da7_2`
- image: `snapshots/perception_cap_3d235c2321515087e26aef69703c4da7_2.png`
- image SHA-256, sidecar/response/independent measurement: `038fdc5f976a5ac3aac32db3ae099e955635d3320d9b31b92db6cda9042e254b`

The exact spoken closing narrative was:

> The dragon folds its wings and lowers its head.
>
> "Success acknowledged. The Cosmic Command Center will preserve what mattered and release the rest. Until the next awakening."
>
> The interface seals in a final line of cyan light.
>
> SESSION ENDED

The captured adapter response remained read-only despite the provider's narrative framing:

- `effective_state: "full"`
- `viewport_image_attached: true`
- `action_type: "OBSERVATION"`
- `state_changes: {}`
- `entropy_impact: 0.0`

This proves the context-bearing response crossed the same image-bearing path without weakening the observation-only safety boundary.

## Locked boundary

This acceptance locks the demonstrated path as evidence. It does not authorize broader action semantics, state mutation, schema expansion, correlation relaxation, hash relaxation, capture-phase changes, or replacement of the persisted Hermes session identity.

The accepted runtime images and `.godot/engain_hermes_session.json` remain ignored operational artifacts. Their identifiers and measured hashes are recorded here so the successful state can be audited without committing mutable runtime state or image captures.
