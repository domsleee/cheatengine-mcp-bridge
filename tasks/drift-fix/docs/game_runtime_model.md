# Supreme Runtime Model

## Purpose

This file is the deep dive for how Supreme Snowboarding appears to run at the game/runtime level.

It answers a different question from `system_map.md`.

- `system_map.md` explains the TAS investigation stack.
- This file explains the game loop, the input pipeline, the key runtime objects, and where the caves sit inside that flow.

This is based on:

- `tasks/TAS-caves.asm`
- `tasks/TAS-ui.lua`
- `full_drift_test_plan.md`
- reverse-engineering notes in `tasks/archive/`

Some sections are high-confidence from repo code/comments.
Some sections are now CE-backed from live disassembly.
Some sections are still hypotheses that need further runtime confirmation.

## Live CE Confirmations

These points are now backed by live Cheat Engine disassembly on the current process, not just note history.

### Confirmed message / wrapper chain

The live input path is:

1. `Supreme.exe+0x55920`
2. `Supreme.exe+0x55980`
3. `HMG_Cetsup_Win32.dll+0x1B40`
4. `HMG_Cetsup_Win32.dll+0x1830`
5. `HMG_Cetsup_Win32.dll+0x3940 / +0x3980`

Key live observations:

- `Supreme.exe+0x55920` is an active message-loop region.
- `Supreme.exe+0x55980` is the `call ebx` wrapper-call site inside that loop.
- `ebx` points to `HMG_Cetsup_Win32.dll+0x1B40`.
- `+0x1B40` expands a `MSG`-like struct and forwards two extra caller-supplied args into `+0x1830`.
- after the wrapper call, the loop only falls through to `TranslateMessage` / `DispatchMessageA` if the wrapper returns `al == 0`.

That means the wrapper call is upstream of normal `TranslateMessage` / `DispatchMessageA`, and the wrapper path can consume key messages before the ordinary user32 path runs.

### Confirmed gameplay input-state helpers

The gameplay-side helpers described in older notes are also real in the live binary:

| Address | Role | Live-confirmed behavior |
|---|---|---|
| `Supreme_Game.dll+0xD0BA0` | edge/just-pressed helper | calls keyboard vtable `+0x14`, then uses the byte cache at `self + key + 0x430` |
| `Supreme_Game.dll+0xD0BE0` | remap/override writer | writes the dword state table at `self + key*4 + 0x30` |
| `Supreme_Game.dll+0xD0C00` | key-state wrapper | reads keyboard subobject at `self + 0x530`, calls vtable `+0x14`, then consults `self + key*4 + 0x30` |

These helpers are important because they confirm that gameplay reads more than a raw DI-buffer byte.

## High-Level Game Execution

The current working model is:

1. Supreme's main thread runs a normal Win32 message loop.
2. Window messages are translated and dispatched through Housemarque's Win32 wrapper.
3. DirectInput polling refreshes keyboard state.
4. The game runs one or more physics/update ticks in `Supreme::Cycle`.
5. Replay / player state advances with those ticks.

For TAS work, the important fact is that message handling and controller polling happen at frame-level timing, while `Supreme::Cycle` happens at tick-level timing.

That timing split is the source of most REC->PLAY parity problems.

## Main Loop Model

### Message Loop

This section is now CE-backed.

Live disassembly shows:

- `Supreme.exe+0x55920` calls `PeekMessageA`
- later calls `GetMessageA`
- then calls `HMG_Kernel::Time::Current`
- then executes `call ebx` at `Supreme.exe+0x55980`
- only if the wrapper returns `al == 0` does it call `TranslateMessage` and `DispatchMessageA`

The TAS notes were correct to treat `Supreme.exe+0x55980` as the live wrapper-call site inside that loop.

`ebx` is loaded from a global that currently resolves to `HMG_Cetsup_Win32.dll+0x1B40`.

That matters because natural input is not just "call +1830 somehow".
It is:

1. Supreme message loop
2. time/context packaging
3. wrapper at `+1B40`
4. Win32 handler at `+1830`

Any replay path that skips one of those layers risks semantic drift even if the visible key edges look aligned.

### Wrapper Contract

This section is also CE-backed.

`HMG_Cetsup_Win32.dll+0x1B40` is a thin wrapper over `+0x1830`, but it is not trivial glue.

Live behavior:

- it reads a `MSG`-like struct from `edx`
- pushes fields derived from `[edx]`, `[edx+4]`, `[edx+8]`, `[edx+0xC]`
- forwards two extra arguments from its own caller stack
- then calls `HMG_Cetsup_Win32.dll+0x1830`

So natural input is not just `hwnd/msg/wParam/lParam`.
The live wrapper call carries extra caller context that Cave-2-side replay routes may not reproduce.

### Tick / Physics Loop

`Supreme::Cycle` is the per-tick update hook used by Cave 2.

The current model in the spec is:

- the game computes a tick count from elapsed time
- one render frame may execute multiple `Supreme::Cycle` ticks
- each tick advances physics by `0.01s`

This means:

- one WM edge can affect many later ticks
- REC and PLAY can agree on event offsets but still diverge if the event lands on a different side of an internal frame/tick boundary

### Fixed Tick Cave

`TAS-caves.asm` also hooks the tick-count computation with Cave 5.

For drift investigation:

- fixed tick is useful as a diagnostic
- fixed tick is banned as the final solution for the full drift spec

So the real target remains parity under the natural variable tick schedule.

## Key Runtime Objects

### Replay Object

The caves treat `replayCapture` as the authoritative place to recover the current replay object pointer.

Important observed fields:

- replay frame appears to be at `replay + 0x14`

This object matters because most playback gating is keyed to replay frame, not just wall clock or CE timer state.

### Player Object

The caves and notes consistently use:

- `player + 0xF8`  -> X
- `player + 0xFC`  -> Y
- `player + 0x100` -> Z

Archive notes also map:

- `player + 0x104` onward -> 3x3 rotation matrix

That rotation matrix is useful because "did the player steer?" is not always best measured by X drift alone.
On slopes or curved terrain, orientation can be a cleaner steering signal than position.

### Input Context

The main gameplay input context appears to hang off:

- `[Supreme_Game.dll + 0x1D5450]`

Important sub-objects/regions called out in the docs:

- keyboard object at `+0x530`
- per-key dword state/remap area around `+0x30 + key*4`
- edge / one-shot cache around `+0x430`
- action-state dwords at `+0xC4 / +0xC8 / +0xCC / +0xD0`

This is one of the most important game structures for the drift task.

## Input Pipeline Model

The game appears to have more than one input layer.

### Layer 1: Win32 Message Path

Natural keyboard events go through:

1. Windows message delivery
2. Supreme loop wrapper site `Supreme.exe+0x55980`
3. wrapper `HMG_Cetsup_Win32.dll+0x1B40`
4. Win32 handler `HMG_Cetsup_Win32.dll+0x1830`
5. key handlers `+0x3940 / +0x3980`

The notes repeatedly say this path triggers downstream observer behavior that is important for steering.

That is why naive buffer writes often fail to reproduce real steering behavior.

### Layer 2: DirectInput Buffer

The spec and cave comments identify the keyboard buffer as:

- `[[Supreme_Game.dll+1D5450] + 0x530] + 0x30`

This is a 256-byte key-state buffer.

DirectInput polling updates it from real hardware.
Some playback modes also write into it directly.

### Layer 3: Higher-Level State / Remap / Action Logic

Archive notes strongly suggest the game does not rely on the DI buffer alone.

Important functions called out in the notes, now confirmed live:

- `Supreme_Game.dll+0xD0BA0` just-pressed / edge helper
- `Supreme_Game.dll+0xD0BE0` remap/override writer
- `Supreme_Game.dll+0xD0C00` key-state wrapper over the keyboard subobject

Important state areas, also confirmed live:

- previous-state byte cache at `this + 0x430`
- remap/override dword table at `this + 0x30 + key*4`
- keyboard subobject at `this + 0x530`

Working interpretation:

- the game reads a higher-level state model built on top of the raw keyboard object
- the WM path likely updates or influences state that pure DI-buffer writes do not fully reproduce
- gameplay wrappers at `0xD0BA0 / 0xD0C00 / 0xD0BE0` are strong evidence that the semantic layer lives above the raw DI buffer

That matches the long-running result that "buffer only" playback is structurally weaker than full WM path playback.

## Why Buffer Writes Alone Often Fail

The CE-backed picture now supports the old conclusion more strongly:

1. `+3940 / +3980` are real leaf handlers that write byte state and notify downstream logic
2. `+1830` does extra work around those calls, including object/flag checks and calls to `0x10004DC0`
3. gameplay later reads through wrappers that combine keyboard vtable state with edge/remap tables
4. full WM path through `+1B40 -> +1830` is therefore closer to what natural input does than direct handler replay or DI-only replay

Even if some of the archive details are old, the conclusion has held up across later work:

- direct state forcing can be deterministic
- but deterministic is not enough if it is the wrong semantic layer
- the structural replay problem is to reproduce the same in-engine meaning as REC, not merely the same visible key mask

## Where the TAS Hooks Sit

### Cave 1

Hook site:

- `Supreme_Game.dll + 0x9E8F0`

Role:

- capture the replay object pointer into `replayCapture`

Why it matters:

- almost all frame/tick alignment work depends on having the correct replay pointer
- stale replay pointers are a major restart hazard

### Cave 1B

Hook site:

- `HMG_Cetsup_Win32.dll + 0x1830`

Role:

- capture live WM context
- log REC WM edges
- optionally eat/suppress WM input during playback

Why it matters:

- this is the best current capture point for "what natural WM input looked like"
- it also tells us whether playback is accidentally fighting the real input pipeline

### Cave 1C

Hook sites:

- `HMG_Cetsup_Win32.dll + 0x3940`
- `HMG_Cetsup_Win32.dll + 0x3980`

Role:

- diagnostics on direct key-handler calls
- block external handler calls during playback when required

Why it matters:

- these handlers are part of the key semantic chain
- but direct-calling them is not necessarily equivalent to coming through the full message-loop wrapper path

### Cave 2

Hook site:

- `Supreme_Game.dll + 0x13FE40`

Role:

- REC input capture
- PLAY injection
- coord capture
- most drift diagnostics

Why it matters:

- this is the per-tick heart of the harness
- but it is also one semantic layer later than natural WM delivery

### Cave 3

Hook site:

- `HMG_Kernel.dll + 0x497B`

Role:

- playback pump hook around `Handle_OS_Messages`
- experimentation with pre-pump/post-pump timing

Why it matters:

- this cave exists because the team has repeatedly found that timing relative to the message pump is critical

### Cave 3B

Hook site:

- `Supreme.exe + 0x55980`

Role:

- hook the real wrapper-call site in the Supreme message loop
- enable mode12 loop-site replay
- expose wrapper-call ordinal within a replay frame

Why it matters:

- this is the closest replay site to the natural REC message path discovered so far

### Cave 5

Hook site:

- tick-count computation

Role:

- force or log ticks-per-frame

Why it matters:

- useful for diagnostics
- not acceptable as the final answer for the full drift spec

## What the Game Seems To Consider "Real Input"

The strongest working interpretation today is:

1. Real input is observed first through the Supreme message loop and Win32 wrapper path.
2. DirectInput buffer state is necessary but not sufficient.
3. Higher-level gameplay state is influenced by the WM handler chain and related state transitions.
4. Steering parity depends on reproducing the semantic path, not just the bitmask.

This explains a lot of past results:

- queue-based replay can be close but jittery
- direct handler calls can steer but still drift
- synchronous `SendMessage` can remove queue jitter but still miss wrapper semantics
- loop-site replay changes behavior again because it is closer to the real upstream context

## Critical Timing Boundaries

There are at least four timing boundaries that matter:

1. message-loop iteration
2. wrapper-call ordinal within a frame
3. DirectInput poll timing
4. `Supreme::Cycle` tick timing

Much of the later investigation history can be re-read as attempts to discover which of those four boundaries is still mismatched between REC and PLAY.

## What Is High Confidence

These points are now well-supported by live CE plus repo code:

1. The game has a real Supreme-side message-loop wrapper site at `Supreme.exe+0x55980`.
2. `HMG_Cetsup_Win32.dll+0x1B40` is a real wrapper above `+0x1830`, not just a note artifact.
3. `HMG_Cetsup_Win32.dll+0x1830` is a message-processing node with extra state logic around key handling.
4. `+3940 / +3980` are important leaf key handlers, but not the whole story.
5. `Supreme::Cycle` is the per-tick update site used by Cave 2.
6. `Supreme_Game.dll+0xD0BA0 / +0xD0BE0 / +0xD0C00` confirm the higher-level gameplay input-state layer.
7. Replay frame and wrapper-call ordinal are both meaningful for parity work.

## What Still Needs Live Confirmation

These still need more runtime confirmation:

1. the full semantic meaning of the two extra wrapper arguments forwarded by `+0x1B40`
2. the exact relationship between DI buffer, action-state dwords, and the higher-level remap/edge tables during live steering
3. whether all meaningful REC WM edges are captured at the current hook stage
4. whether the live branch of interest is really mode10 or mode12 right now
5. which specific internal state transitions happen in the wrapper path but not in Cave-2 dispatch variants

## Why This Matters For Planning

The drift task is not just "make playback press the same keys".

It is:

1. capture input at the same semantic layer the game actually uses
2. replay it at the same semantic layer
3. do that at the same timing boundary
4. prove parity with coords and response diagnostics

That is why a game-runtime deep dive is necessary.

Without it, drift work degenerates into blind knob tuning.

## Recommended Next Live Deep Dives

The first live pass has already covered the message/wrapper chain and the core gameplay helpers.

The next useful runtime checks are:

1. trace one real REC key edge end-to-end:
   - loop site
   - wrapper
   - `+1830`
   - `+3940/+3980`
   - gameplay wrapper state at `0xD0BA0 / 0xD0C00`
2. trace one PLAY event on mode 10 and one on mode 12 against that same chain
3. verify which REC state mutations are still missing from Cave-side replay
4. verify restart / replayCapture health before trusting any drift metrics gathered from those traces

## Relationship To Other Docs

- `system_map.md` should answer "where is the TAS logic?"
- this file should answer "what is the game doing underneath that logic?"
- the next file after these two should probably be a strict `tasState` offset table with cross-references to both harness and cave code
