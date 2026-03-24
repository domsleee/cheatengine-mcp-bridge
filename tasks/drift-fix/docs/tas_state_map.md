# TAS State Map

## Purpose

This file is the operational map for the drift system control surface.

It exists to answer:

1. Which `tasState` fields actually matter?
2. Who writes them?
3. Who reads them?
4. Which branch or subsystem depends on them?

This is not meant to duplicate every offset comment in `TAS-caves.asm`.
It groups the offsets that matter most for the current investigation workflow.

## Primary Sources

- `tasks/TAS-caves.asm`
- `tasks/drift-fix/_full_drift_test.lua`
- `tasks/TAS-ui.lua`

## Main Allocations

### `tasState`

- owner: CE Lua alloc + cave contract
- purpose: central control/state block for REC, PLAY, restart, and diagnostics

### `tasInputLog`

- owner: Cave 2 during REC, harness/cache loader during replay experiments
- purpose: per-tick input mask log

### `tasCoords`

- owner: Cave 2 during REC
- purpose: recorded player coords

### `tasPlayCoords`

- owner: Cave 2 during PLAY
- purpose: playback coords used for drift comparison

### `replayCapture`

- owner: Cave 1 capture path
- purpose: shared replay-object pointer cache

### Event/log buffers

- owner: mixed
- purpose: ordered REC event stream and REC/PLAY diagnostics

Important examples:

- `tasRecEventRetLog`
- `tasRecEventArg10Log`
- `tasRecEventArg14Log`
- `tasRecEventLoopSeqLog`
- `tasPlayEventOffLog`
- `tasPlayEventDispLog`
- `tasPlayEventGate*`

## Group 1: Bootstrap And Runtime Handles

These are seeded from Lua and then consumed by caves.

| Offset | Name | Primary writer | Primary reader | Why it matters |
|---|---|---|---|---|
| `+0x10` | `hwnd` | `TAS-ui.lua`, `_full_drift_test.lua` | Cave playback paths | Needed for WM replay routes |
| `+0x14` | `PostMessageA ptr` | `TAS-ui.lua` | mode 8 / related paths | Queue-based replay |
| `+0x514` | `SetForegroundWindow_addr` | `TAS-ui.lua` | Cave 2 focus helper | Focus recovery |
| `+0x518` | `SendMessageA ptr` | `TAS-ui.lua` | mode 10 | Synchronous WM replay |
| `+0x534` | `GetAsyncKeyState_addr` | `TAS-ui.lua`, harness | REC observer path | Real-key sampling |
| `+0x5F0` | `PeekMessageA ptr` | `TAS-ui.lua` | mode 8 / pump work | Pump-assisted replay |
| `+0x5F4` | `TranslateMessage ptr` | `TAS-ui.lua` | mode 8 / pump work | Pump-assisted replay |
| `+0x5F8` | `DispatchMessageA ptr` | `TAS-ui.lua` | mode 8 / pump work | Pump-assisted replay |

## Group 2: Replay / Player / Frame Latches

These are the fields that tell the harness and caves where the run is in replay/tick space.

| Offset | Name | Primary writer | Primary reader | Why it matters |
|---|---|---|---|---|
| `+0x1C` | `current_player_ptr` | Cave side | UI/harness | Player object and coords |
| `+0x2C` | `current_replay_ptr` | Cave side | UI/harness | Replay frame source |
| `+0x04` | `record_start_frame` | Harness primes, cave latches | Harness | REC anchor |
| `+0x34` | `last_replay_frame` | Cave side | Harness | PLAY latch validation |
| `+0x38` | `play_start_frame` | Harness primes, cave latches | Harness | PLAY start gating |
| `+0x3C` | `play_coords_index` | Cave side | UI/harness | Published PLAY coord index |
| `+0x44` | `last_play_index` | Cave side | Harness/UI | Final compared PLAY index |
| `+0x48` | `anchor_z_bits` / self-capture mode | Harness | Cave side | Fixed start vs movement-anchor |
| `+0x4C` | `rec_first_move` / self-capture index | Harness | Cave side | Movement-anchored PLAY |

## Group 3: Top-Level Mode And Branch Selection

These are the highest-level branch selectors.

| Offset | Name | Primary writer | Primary reader | Why it matters |
|---|---|---|---|---|
| `+0x00` | `mode` | Harness/UI | All caves | `0=off`, `1=REC`, `2=PLAY` |
| `+0x30` | `inject_mode` | Harness/UI | Cave playback router | Mode 10 vs 12 etc |
| `+0x5C` | `rec_input_source` / playback source selector | Harness/UI | Cave REC/PLAY logic | Source1 vs source2 etc |
| `+0x500` | `postmsg_lookahead` | Harness | mode 8 family | Queue timing tuning |
| `+0x520` | `force_fixed_tick` | Harness/UI | Cave 5 / tick logic | Diagnostic only for drift task |

## Group 4: REC And Event Capture

These fields are the backbone of REC evidence.

| Offset | Name | Primary writer | Primary reader | Why it matters |
|---|---|---|---|---|
| `+0x08` | `recorded_count` | Cave 2 | Harness | REC tick count |
| `+0x40` | `last_rec_offset` | Harness primes, cave updates | Cave | REC dedup guard |
| `+0x60` | `rec_wm_live_mask` | Cave 1B | Cave/harness | WM-side live mask |
| `+0x64` | `rec_event_count` | Cave 1B / rebuild path | Harness / PLAY | Event stream length |
| `+0x6C` | `rec_dispatch_seq` | Cave side | Event capture | Same-offset event ordering |
| `+0x70` | `rec_last_frame_seen` | Cave side | Event capture | Frame-scoped ordering |
| `+0x74` | `rec_event_overflow_count` | Cave side | Harness | Evidence integrity |
| `+0x5E0` | `rec_event_stage` | Cave side | Event capture / diagnostics | Where event was observed |
| `+0x5E4` | `loop_seq_last_replay_frame` | Cave side | Loop ordinal capture | Wrapper-slot tracking |
| `+0x5E8` | `loop_seq_current` | Cave side | Loop ordinal capture | Wrapper-slot tracking |

### Event stream

The ordered event stream starts at `tasState + 0xA000`.

Each event row includes:

- offset
- dispatch sequence
- cycle sequence
- phase flags
- bit
- down/up
- VK
- message kind
- lParam

That stream is central for `source2`.

## Group 5: PLAY And Source2 Event Replay

These are the fields that matter most for the current `source2` work.

| Offset | Name | Primary writer | Primary reader | Why it matters |
|---|---|---|---|---|
| `+0x0C` | `playback_pos` | Cave 2 | Harness | PLAY progress |
| `+0x18` | `prev_mask` | Harness primes, cave updates | Cave | Transition logic |
| `+0x68` | `play_event_pos` | Harness resets, cave advances | Harness / diagnostics | Current event cursor |
| `+0x78` | `play_event_miss_count` | Harness resets, cave updates | Harness | Missed event evidence |
| `+0x80` | `cave2_injecting` | Cave side | Cave 1B / 1C | Prevent synthetic self-blocking |
| `+0x5D4` | `play_event_last_dispatched` | Cave side | source2 internals | Dispatch bookkeeping |
| `+0x5D8` | `play_ev_use_rec_msg_args` | Harness/UI | mode 11/12 family | Recorded wrapper args |
| `+0x5EC` | `play_ev_apply_mask_di_only` | Harness | source2 apply-mask path | DI-only assist |
| `+0x600` | `mode12_carrier_posts` | Harness resets, cave updates | Diagnostics | Loop-site carrier scheduling |
| `+0x604` | `mode12_carrier_last_frame` | Harness resets, cave updates | Diagnostics | Carrier dedup |
| `+0x608` | `mode12_carrier_last_count` | Harness resets, cave updates | Diagnostics | Carrier count |
| `+0x60C` | `mode12_last_wrapper_ctx` | Harness resets, cave updates | mode 12 | Saved wrapper context |

### Source2 timing/tuning controls

These are branch-specific tuning knobs and should be treated carefully.

| Offset | Name | Why it matters |
|---|---|---|
| `+0x580..+0x58C` | per-edge delays | left/right down/up delay controls |
| `+0x590` | alt left-down delay mode | special-case family control |
| `+0x598` | seq split mode | equal-offset dispatch behavior |
| `+0x5A0` | dup-up delay | same-offset up-after-down handling |
| `+0x5A4` | seq offset mode | offset + seq behavior |
| `+0x5A8` | state mask | source2 repeat filtering state |
| `+0x5AC` | ignore redundant | skip no-op repeats |
| `+0x5B0` | force direct | bypass WM path |
| `+0x5B4` | apply mask state | per-tick state assist |
| `+0x5B8` | half-shift mode | alternating delay |
| `+0x5C0` | apply rec state | replay REC state assist |
| `+0x5C4` | apply rec ctl state | replay REC helper fields |
| `+0x5C8` | apply rec raw LR state | raw left/right override |

## Group 6: Segment Fields (Milestone 4)

These fields support segment-based TAS recording and playback.

| Offset | Name | Primary writer | Primary reader | Why it matters |
|---|---|---|---|---|
| `+0x700` | `segment_index` | Harness/UI | Cave 2 / harness | Current segment number (0-based) |
| `+0x704` | `segment_start_frame` | Harness/UI | Cave 2 | Frame offset where current segment begins |
| `+0x708` | `continue_from_frame` | Harness/UI (CONT button) | Cave 2 | Command to continue recording from this frame; 0=disabled |
| `+0x70C` | `segment_count` | Cave 2 / harness | Harness/UI | Total segments in current run |
| `+0x710` | `snapshot_size` | Cave 2 (boundary capture) | Harness (restore) | Size of last captured boundary snapshot |
| `+0x714` | `snapshot_flags` | Cave 2 / harness | Harness | Bitmask: bit0=player, bit1=physics, bit2=fpu, bit3=rand_seed |
| `+0x718` | `snapshot_buffer_ptr` | Harness (alloc) | Cave 2 (capture/restore) | Pointer to external snapshot allocation |
| `+0x71C` | `snapshot_buffer_capacity` | Harness (alloc) | Cave 2 | Total bytes allocated for snapshot buffer |
| `+0x720` | `segment_boundaries[32]` | Cave 2 / harness | Harness/UI | Array of (frame, input_log_offset) pairs, 8 bytes each |

Backward compatibility: all segment fields default to 0. Existing single-segment recordings work unchanged (segment_count=0 means legacy single-segment mode).

## Group 7: Restart-Sensitive Fields

These are the fields that determine whether a run is trustworthy after F5.

| Field | Primary risk | Why it matters |
|---|---|---|
| `replayCapture` | stale replay pointer | Can poison frame source and player capture |
| `tasState+0x1C` | stale player pointer | Can poison coord capture |
| `tasState+0x2C` | stale replay pointer copy | Can poison replay-frame gating |
| `tasState+0x520` | forced ticks left on | Can invalidate natural-tick runs |

Operational rule:

- if restart/replayCapture state is not clean, do not interpret drift metrics

## Group 8: Diagnostics That Matter Most

The cave exposes many diagnostics. These are the ones most useful for current branch work.

| Offset / Log | Why it matters |
|---|---|
| `+0x84` / `+0x88` | last buffer vs WM masks |
| `+0x8C` / `+0x90` | PLAY buffer readback and mismatch count |
| `+0xB8` / `+0xBC` | REC WM key hits / eats |
| `+0xC0` / `+0xC4` | direct handler hit counts |
| `+0xD0` | REC WM inject bypass hits |
| `+0xD8` | post-pump injected flag |
| `+0xDC` / `+0xE0` | REC direct totals |
| `+0xE4` / `+0xE8` | pre-pump / post-pump REC masks |
| `+0xEC` / `+0xF0` | REC buffer changes during/after pump |
| `+0xF8` / `+0xFC` | PLAY direct route entries/calls |
| `+0x558..+0x57C` | PLAY transition/fullwm route and prev-mask sanity |
| `tasRecEventRetLog` | upstream caller provenance |
| `tasRecEventArg10Log` / `Arg14Log` | recorded wrapper args |
| `tasRecEventLoopSeqLog` | recorded wrapper-call ordinal |
| `tasPlayEventOffLog` | where PLAY consumed each event |
| `tasPlayEventDispLog` | dispatched vs state-only |
| `tasPlayEventGate*` | mode12 loop-gate behavior |

## Highest-Value Fields For The Current Main Branch

If the active branch is `source2 + mode12 + useRecArgs=1`, the most important fields are:

1. `+0x30` `inject_mode`
2. `+0x5C` source selector
3. `+0x38/+0x48/+0x4C` start/self-capture controls
4. `+0x64/+0x68/+0x74/+0x78` event stream and replay cursor
5. `+0x5D8` recorded wrapper args toggle
6. `+0x5E4/+0x5E8` loop ordinal state
7. `+0x600/+0x604/+0x608/+0x60C` mode12 wrapper/carrier state
8. `tasRecEventLoopSeqLog`
9. `tasPlayEventDispLog`
10. `tasPlayEventGateNeedLoopLog` / `HaveLoopLog` / `SeenLog` / `SkipLog`

## Operational Reading Order

When diagnosing a run:

1. Check restart trust:
   - replay pointer sane
   - player pointer sane
   - natural tick restored

2. Check branch selection:
   - `mode`
   - `inject_mode`
   - source selector
   - start/self-capture controls

3. Check REC integrity:
   - `recorded_count`
   - event count
   - overflow

4. Check PLAY integrity:
   - playback pos
   - event pos
   - miss count

5. Check branch-specific evidence:
   - dispatch logs
   - loop-gate logs
   - drift diagnostics

## What This File Is Not

This file is not:

- a full historical log
- a tuning cookbook
- a replacement for `TAS-caves.asm`

It is the field guide for the current control surface.
