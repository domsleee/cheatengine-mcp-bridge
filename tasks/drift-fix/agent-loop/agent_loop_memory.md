# Agent Loop Memory

Use this file as the compact handoff between autonomous runs. Keep it short and current.

## Objective
- Achieve zero REC→PLAY coordinate drift deterministically without banned workarounds.

## Current Best Known State
- **Cave version**: 0x26030703
- **Best drift**: driftX=0.107849 (between sessions) / 0.142456 (within session)
- **Root cause IDENTIFIED**: REC/PLAY timing asymmetry (see below)
- **Architecturally correct fix IDENTIFIED**: source=9 + inject_mode=8 (NOT YET TESTED)
- **Menu navigation SOLVED**: keybd_event + AttachThreadInput (PostMessage fails)
- **Game pause blocker**: game freezes when CE steals focus; partially mitigated
- **Game crash blocker**: caves installation sometimes causes "Unknown exception" crash
- Test recording: 99_lrlrl_loopseq.txt (422 ticks, 17 events)
- sg pointer: `Supreme_Game.dll+1D5450` (NOT Supreme.exe+9E8F0)

## Root Cause: REC/PLAY Timing Asymmetry
- **REC** (mode=1): physical key → WM_KEYDOWN → Handle_OS_Messages → +3940 → callbacks → game state updated **BEFORE** Supreme::Cycle
- **PLAY** (mode=2, source=2): Handle_OS_Messages runs (empty) → Supreme::Cycle → Cave 2 dispatches events via `call +1830` → game state updated **AT** Cycle entry
- Input reaches the game at different frame-relative timings → first onset PLAY leads by 2 ticks (play_on=137 vs rec_on=139)
- This timing delta is the fundamental cause of drift

## DI Buffer is INERT — Only WM Path Matters
- Game has TWO input paths: DirectInput (DI) polling and Windows Messages (WM)
- **WM path is PRIMARY** for physics: WM_KEYDOWN → +1830 → +3940/+3980 → callbacks → listeners update game state
- **DI buffer is SET BY +3940/+3980 handlers**: `mov byte [ecx+eax], 01/00` — it reflects WM processing
- **Direct DI buffer writes have ZERO effect on steering** (tested mask-only: catastrophic drift 4.37)
- **clearGameInputState has zero effect** on drift — all variants produce identical results
- applyMask (DI buffer write during PLAY) is completely inert; mask-based injection is a dead end

## Source=9 + inject_mode=8: The Architecturally Correct Fix
- Already implemented in Cave 3 ASM (tasPumpCave at HMG_Kernel.dll+497B)
- Cave 3 hooks the call site for Handle_OS_Messages in the game's main loop
- Source=9 dispatches events via PostMessage BEFORE Handle_OS_Messages runs
- Handle_OS_Messages then processes the PostMessage'd events naturally → same path as REC
- **NOT YET TESTED** — game crashes/freezes during test setup
- Test config: `FT_PLAY_INPUT_SOURCE=9, FT_PLAY_INJECT_MODE=8, FT_PLAY_EVENT_SHIFT_AUTO=false, FT_PLAY_EVENT_APPLY_MASK=0`

## Test Results (all using cached 99_lrlrl_loopseq.txt, 422 ticks, 17 events)
| Config | driftX | driftZ | firstDrift | Notes |
|--------|--------|--------|------------|-------|
| events-only pre-clearFix | 0.107849 | 0.041550 | 273 | Different game session |
| events+fullMask | 0.142456 | 0.033432 | 132 | applyMask makes no diff |
| mask-only (noEvDispatch) | 4.371582 | 1.420372 | 134 | DI writes ignored |
| events+diOnlyMask | 0.142456 | 0.033432 | 132 | DI writes inert |
| events-only post-clearFix | 0.141235 | 0.033432 | 132 | ~same |
| events-only DI-clear only | 0.142456 | 0.033432 | 132 | clearGIS zero effect |
| **source=9 inject_mode=8** | **NOT YET TESTED** | | | **HIGHEST PRIORITY** |

## Menu Navigation — SOLVED
- **PostMessage, SendMessage, doKeyPress, SendKeys ALL FAIL** for menu navigation
- **Root cause**: game menus use DirectInput keyboard polling, invisible to posted WM msgs
- **SOLUTION**: `AttachThreadInput(callerThread, gameThread, true)` → `BringWindowToTop` → `SetForegroundWindow` → `AttachThreadInput(false)` → then `keybd_event(vk, scan, flags, 0)`
- Sequence: Up×10 → Enter → Up×4 → Down×1 → Enter → Down×7 → Right×7 → Enter×4
- **supreme.ps1 NEEDS REWRITE** to use this approach (currently uses PostMessage)
- **keybd_event F5 works for race restart** but PostMessage F5 does NOT (with caves)

## Game Pause/Crash Issues
- Game pauses when not foreground window — WaitForSingleObject(event, 0) in main loop at HMG_Kernel.dll+4BB0
- Event handle at [kernel_loop_obj+0x1C] controls frame timing; not signaled when unfocused
- CE Lua execution steals focus → game freezes → test can't run
- Patching should_run to always return true didn't fix it (deeper pause mechanism exists)
- Game crashes with "Unknown exception" (HMG_Kernel Error.cpp:16) sometimes after cave install
- `-P` command-line flag skips menu but CRASHES (instant_play not fully initialized)

## Hex/Decimal Mode Mismatch (fixed iter 1)
- CE auto-assembler treats bare numbers as hex; all mode comparisons now use `#10`, `#11`, `#12`
- Version bumped 0x26030701 → 0x26030702 → 0x26030703

## Cave 3B DEAD During Gameplay
- Cave 3B hooks Supreme.exe+55980 — menu/init message loop, NEVER fires during racing
- Mode 12 cannot work via Cave 3B

## Files Modified (iter 1+2)
- `tasks/TAS-caves.asm`: hex/decimal fix, DI-only mask gate (+5EC), version 0x26030703
- `tasks/TAS-ui.lua`: version 0x26030703
- `tasks/drift-fix/_full_drift_test.lua`: clearGameInputState fix, applyMaskDiOnly config

## Key Architecture Notes
- Cave 1B: WndProc hook (HMG_Cetsup_Win32.dll+1830) — always fires, eats tracked keys during PLAY mode=2
- Cave 1C: Direct key handlers (+3940/+3980) — blocks external keys during PLAY
- Cave 2: Supreme::Cycle hook (SG+13FE40) — main per-frame PLAY injection; source=9 skips to tr_done
- Cave 3: Pre-pump hook (HMG_Kernel+497B) — source=9 dispatches events before Handle_OS_Messages
- Cave 3B: DEAD during gameplay
- WndProc jump table at Supreme.exe+1060+jump table at 0x401100/0x401114

## Key Offsets (tasState)
- +0x00: mode; +0x10: HWND; +0x14: PostMessageA; +0x30: inject_mode
- +0x5C: rec_input_source; +0x64: event count; +0x9C: Cave3 dedup frame
- +0xA0: diag_pump_hits; +0x5D4: version stored separately at tasCaveVersion
- +0xA000: event table (16 bytes/event)

## Next Best Step
1. **Fix supreme.ps1** to use keybd_event + AttachThreadInput for menu navigation
2. **Fix sendF5() in _full_drift_test.lua** to use keybd_event (PostMessage F5 fails with caves)
3. **Run source=9 inject_mode=8 test** — the architecturally correct fix
4. **Investigate game crash** after cave installation (may need to add error handling)
5. **Investigate game pause** — deeper mechanism beyond WaitForSingleObject

## Banned Workarounds
POSLOCK, fixed tick rate, synthetic input, Pico during PLAY, coord correction/smoothing
