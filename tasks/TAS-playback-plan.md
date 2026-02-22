# TAS Playback Plan — Supreme Snowboarding v1.035

## Problem Statement

We have a working TAS **recording** system but **playback does not control the game**. This document explains why, what we tried, and the plan to fix it.

## Architecture Summary

- **Engine tick rate**: Fixed 100Hz (game logic). Rendering at display refresh (e.g. 165Hz).
- **Game loop order**: `Handle_OS_Messages()` → `Supreme::Cycle()` → `Paint()`
- **Supreme::Cycle** at `Supreme_Game.dll+0x13FE40` — main game update, called every tick (thiscall, ECX=Supreme*)
- **Replay frame counter** at `replay_object+0x14` — per-race DWORD, increments at 100Hz
- **Global tick counter** at `Supreme_Game.dll+0x1D5334` — WORD, wraps at 65535

## Input System — Why Playback Failed

### The Keyboard Object Chain
```
Supreme_Game.dll+0x1D5450  → Global Input Object
  [inputObj+0x530]          → Win32_Keyboard*  (HMG_Cetsup_Win32.dll object)
    +0x00: vtable (= HMG_Cetsup_Win32.dll+0x625C)
    +0x18: secondary object (event dispatch hub)
    +0x30: → key_state_buffer[256] (indexed by GAME KEY CODES, not VK codes)
```

### Game Key Codes (NOT VK codes!)
The buffer at `[keyboard+0x30]` is indexed by the engine's own key codes:

| Action      | Game Code | VK Code | Scancode |
|-------------|-----------|---------|----------|
| Up Arrow    | 0x38      | 0x26    | 0x48     |
| Down Arrow  | 0x39      | 0x28    | 0x50     |
| Left Arrow  | 0x3A      | 0x25    | 0x4B     |
| Right Arrow | 0x3B      | 0x27    | 0x4D     |
| L-Shift     | 0x24      | 0x10    | 0x2A     |
| L-Ctrl/Jump | 0x28      | 0xA2    | 0x1D     |

Translation table: `HMG_Cetsup_Win32.dll+0x9AD8` (DWORD array, VK→game_code)
Reverse table: `HMG_Cetsup_Win32.dll+0x98D4` (WORD array, game_code→VK)

### What WM_KEYDOWN Handler Does (Win32+0x3940)
Disassembled calling convention: **thiscall** (ECX=keyboard object), **ret 0x0C** (cleans 3 DWORD params from stack: VK_code, scancode, lParam).

```
KeyDown(keyboard, VK_code, scancode, lParam):
  1. game_code = translate(VK_code)      // call Win32+0x17B0, lookup [VK*4 + Win32+0x9AD8]
  2. if game_code == -1: return           // unknown key, skip
  3. buffer = [keyboard+0x30]
  4. buffer[game_code] = 1               // write key state
  5. call EventDispatch(keyboard+0x18, game_code, 0, VK_code, lParam)  // call Win32+0x3B10
```

### What WM_KEYUP Handler Does (Win32+0x3980)
Same convention: thiscall, ret 0x0C.

```
KeyUp(keyboard, VK_code, scancode, lParam):
  1. game_code = translate(VK_code)
  2. if game_code == -1: return
  3. buffer = [keyboard+0x30]
  4. buffer[game_code] = 0               // clear key state
  5. call EventDispatch(keyboard+0x18, game_code, 0, VK_code, lParam)  // same dispatch
```

### The Event Dispatch (Win32+0x3B10)
- ECX = keyboard+0x18 (secondary object / event hub)
- Stack params: game_code, key_state (0 or 1), VK_code, lParam
- Sets up SEH frame, acquires lock, iterates a linked list of listener objects
- For each listener: calls a virtual function passing the key event
- This is what actually drives steering/jumping during gameplay

### WHY Buffer Writes Alone Don't Work
- `Supreme_Keyboard::State()` (which reads the buffer) is called **only ~1 time per 2 seconds** during gameplay
- The game's steering/jump logic is driven by **event dispatch callbacks** from `keyboard+0x18`, NOT by polling the buffer
- Writing `buffer[0x3A] = 1` sets the value, but no listener ever notices because the dispatch never fires
- **PostMessage works** because it goes through the full WndProc → WM_KEYDOWN handler → buffer write + event dispatch path

### What Crashed (Previous Attempt)
We tried calling the WM_KEYDOWN/KEYUP handler functions directly from a code cave on Supreme::Cycle. This crashed because:
1. **`ret 0x0C`** — handlers clean 12 bytes from stack; the code cave's stack setup was likely wrong
2. **Event dispatch complexity** — the dispatch function sets up SEH, acquires locks, iterates listeners — calling it from mid-Cycle may cause reentrancy issues
3. **Module rebase risk** — handler addresses were stored as values but DLL can rebase

---

## The Plan: 3 Approaches (in order of safety)

### Approach A: PostMessage from Code Cave (SAFEST)

**Idea**: The code cave on Supreme::Cycle doesn't call game functions at all. Instead, it calls `PostMessageA` (a Win32 API that is safe to call from any thread/context). The posted WM_KEYDOWN/WM_KEYUP messages go into the window message queue and get processed by `Handle_OS_Messages()` at the start of the NEXT frame.

**Tradeoff**: 1-frame input delay (deterministic). Frame N's TAS log entry causes input to take effect on frame N+1. This is fine for TAS — we just shift the log by 1 frame.

**Implementation**:
```
tasState layout (allocated 64KB):
  +0x00: DWORD mode (0=off, 1=recording, 2=playback)
  +0x04: DWORD start frame
  +0x08: DWORD recorded frame count
  +0x0C: DWORD playback position
  +0x10: DWORD hwnd (game window handle, set by Lua)
  +0x14: DWORD PostMessageA address (set by Lua)
  +0x18: DWORD previous input bitmask (for change detection)
  +0x1C: DWORD current player pointer (updated by cave each frame from replay+0x84)
  +0x20: float expected X (written during playback from tasCoords)
  +0x24: float expected Y
  +0x28: float expected Z
  +0x2C: DWORD current replay pointer (updated by cave each frame from replayCapture)
  +0x30: DWORD cached keyboard object (temp, used within single frame)
  +0x50: DWORD debug bitmask (last recorded input)
  +0x100: input log start (1 byte per frame, bitmask)

tasCoords layout (allocated 512KB):
  12 bytes per frame: float X, float Y, float Z
  Recorded alongside input during recording for drift comparison

Input bitmask per frame:
  bit 0 = LEFT  (game_code 0x3A, VK 0x25, scan 0x4B)
  bit 1 = RIGHT (game_code 0x3B, VK 0x27, scan 0x4D)
  bit 2 = UP    (game_code 0x38, VK 0x26, scan 0x48)
  bit 3 = DOWN  (game_code 0x39, VK 0x28, scan 0x50)
  bit 4 = JUMP  (game_code 0x28, VK 0xA2, scan 0x1D)
  bit 5 = SHIFT (game_code 0x24, VK 0x10, scan 0x2A)
```

**Code cave pseudocode** (hooked at Supreme_Game.dll+0x13FE40):
```asm
; Save all registers
pushad
pushfd

; Get replay frame counter
mov eax, [replayCapture]     ; replay object pointer
test eax, eax
jz .done
mov ebx, [eax+0x14]          ; current frame number

; --- RECORDING MODE ---
cmp dword [tasState], 1
jne .check_playback

; Read key buffer: [[[SG+0x1D5450]+0x530]+0x30]
mov ecx, [Supreme_Game.dll+0x1D5450]
mov ecx, [ecx+0x530]
mov ecx, [ecx+0x30]
; Build bitmask from buffer
xor edx, edx
cmp byte [ecx+0x3A], 0       ; LEFT
je .no_left
or edx, 1
.no_left:
cmp byte [ecx+0x3B], 0       ; RIGHT
je .no_right
or edx, 2
.no_right:
; ... (same for UP=4, DOWN=8, JUMP=16, SHIFT=32)

; Store to log
mov eax, ebx
sub eax, [tasState+0x04]     ; offset = frame - start_frame
mov [tasState+0x100+eax], dl ; store bitmask
inc dword [tasState+0x08]    ; recorded count++
jmp .done

; --- PLAYBACK MODE ---
.check_playback:
cmp dword [tasState], 0x02
jne .done

mov eax, [tasState+0x0C]     ; playback position
cmp eax, [tasState+0x08]     ; past end of recording?
jge .playback_done

; Read desired input for this frame
movzx esi, byte [tasState+0x100+eax]
inc dword [tasState+0x0C]    ; advance playback position

; Compare with previous mask to find changes
mov edi, [tasState+0x18]     ; previous mask
mov [tasState+0x18], esi     ; update previous
xor edi, esi                 ; changed bits
test edi, edi
jz .done                     ; no changes

; For each changed bit, call PostMessageA(hwnd, WM_KEYDOWN/UP, VK, lParam)
; PostMessageA is stdcall: push lParam, push wParam, push uMsg, push hWnd, call
; Check bit 0 (LEFT):
test edi, 1
jz .skip_left
test esi, 1
jz .left_up
; LEFT keydown
push 0x014B0001              ; lParam (scancode 0x4B, repeat=1)
push 0x25                    ; VK_LEFT
push 0x100                   ; WM_KEYDOWN
push dword [tasState+0x10]   ; hwnd
call dword [tasState+0x14]   ; PostMessageA
jmp .skip_left
.left_up:
push 0xC14B0001              ; lParam (keyup flags)
push 0x25                    ; VK_LEFT
push 0x101                   ; WM_KEYUP
push dword [tasState+0x10]   ; hwnd
call dword [tasState+0x14]   ; PostMessageA
.skip_left:
; ... repeat for RIGHT, UP, DOWN, JUMP, SHIFT

.done:
popfd
popad
; original replaced instructions
jmp back

.playback_done:
mov dword [tasState], 0      ; stop playback
jmp .done
```

**Why this is safe**:
- PostMessageA is a standard Win32 API, always safe to call
- It just enqueues a message — no locks, no reentrancy, no game function calls
- The message gets processed by the game's own WndProc on the next Handle_OS_Messages()
- 1-frame delay is deterministic and easily compensated

**Lua setup** (before activating):
```lua
tasState_addr = getAddress("tasState")
-- Write hwnd
writeInteger(tasState_addr + 0x10, findWindow("Supreme", nil))
-- Write PostMessageA address
writeInteger(tasState_addr + 0x14, getAddress("user32.PostMessageA"))
```

---

### Approach B: Inline Buffer Write + Direct Event Dispatch Call (MEDIUM RISK)

**Idea**: Instead of calling the full WM handler (which has `ret 0x0C` stack cleanup), replicate just the two things it does inline in the code cave:
1. Write `buffer[game_code] = 1/0`
2. Call the event dispatch function at `Win32+0x3B10` with `lea ecx, [keyboard+0x18]`

**Why this might crash**: The event dispatch sets up SEH, acquires a lock (possibly a critical section), and calls virtual functions on listener objects. If called from mid-Cycle when a listener is already executing, it could deadlock or corrupt state.

**Implementation notes**:
- Event dispatch calling convention: thiscall, ECX = keyboard+0x18
- Stack params: game_code (DWORD), key_state (DWORD: 0 or 1), VK_code (DWORD), lParam (DWORD)
- Does NOT clean stack (caller cleanup? Need to verify)

**Only try this if Approach A's 1-frame delay is unacceptable.**

---

### Approach C: Hook the Message Pump (MOST ACCURATE)

**Idea**: Instead of hooking Supreme::Cycle, hook `Thread::Handle_OS_Messages()` at `HMG_Kernel.dll+0x4EF0`. After the real message pump runs, inject synthetic WM_KEYDOWN/WM_KEYUP messages by calling the keyboard's WM handler directly. Since we're in the message-pump context (same place real WM messages are processed), this is the natural calling context for the handlers.

**Implementation**:
- Hook at the END of Handle_OS_Messages (just before it returns)
- Read TAS state, compute key changes
- Call the WM handlers with correct thiscall convention and 3 DWORD stack params
- The handlers do `ret 0x0C` so stack is auto-cleaned

**Risk**: Need to find the exact return point of Handle_OS_Messages. Also need the keyboard object pointer resolved at hook time.

---

---

## Results So Far

### Physics Determinism: CONFIRMED
Zero-input recording + playback showed **exactly zero drift** (0.0000 across all 3 axes).
The game physics are fully deterministic given identical input timing.

### Supreme::Cycle Call Rate: 1:1 with Replay Frame
Diagnostic cave confirmed `Supreme::Cycle` is called exactly **once per replay frame tick**.
Not once per render frame. Ratio = 1.00 over 2 seconds (201 calls, 201 frame advances).

### Approach A (PostMessage from Cave): FAILED — Non-Deterministic
PostMessage from the code cave on Supreme::Cycle **works functionally** (keys are applied)
but the timing is **non-deterministic**. The user reports "it hits different points every time"
during playback. The message queue delay is not a fixed 1-frame offset — it varies per message,
likely due to OS thread scheduling and message queue ordering.

### Approach B (Direct Handler Calls): FAILED — Crashes
Calling the WM_KEYDOWN handler (Win32+0x3940) directly from the code cave **crashes the game**.
Also crashes when called via `executeCodeEx` from Lua. The handlers internally call the event
dispatch (Win32+0x3B10) which sets up SEH, acquires locks, and iterates listener linked lists.
This is not safe outside the WndProc/message-pump context.

### Comprehensive Input Method Testing
Tested 8 methods from Lua timers (external to game thread):

| # | Method | Works? |
|---|--------|--------|
| 1 | PostMessageA (single keydown) | **YES** |
| 2 | PostMessageA (repeat every 20ms) | **YES** |
| 3 | SendMessageA (synchronous) | NO |
| 4 | keybd_event (OS-level) | NO |
| 5 | Buffer write game_code [buf+0x3A] | NO |
| 6 | Buffer write VK-indexed [buf+0x25] | NO |
| 7 | Both buffer offsets | NO |
| 8 | PostMessage + Buffer write | **YES** (PostMessage is the active ingredient) |

**Only PostMessage works.** The game input is event-driven (dispatch callbacks), not buffer-polled.

### Handle_OS_Messages (Kernel+0x4EF0)
Disassembled. Classic PeekMessage/TranslateMessage/DispatchMessage loop:
```
sub esp, 1C
push esi
call [checkTerminate]         ; Kernel+0x4BE0
test al, al
je return
mov esi, [PeekMessageA]       ; from Kernel+0x71E0
push 1, 0, 0, 0, &msg
call esi                       ; PeekMessageA(msg, 0, 0, 0, PM_REMOVE)
test eax, eax
je return
push ebx
mov ebx, [DispatchMessageA]   ; from Kernel+0x71E4
push edi
mov edi, [TranslateMessage]   ; from Kernel+0x71E8
loop:
  push &msg; call edi          ; TranslateMessage
  push &msg; call ebx          ; DispatchMessage
  push 1, 0, 0, 0, &msg
  call esi                     ; PeekMessage
  test eax, eax
  jne loop
pop edi, ebx
return:
pop esi
add esp, 1C
ret
```
- Called via vtable (no direct CALL references found)
- **DO NOT breakpoint PeekMessageA** — caused BSOD (system-wide hot path)

---

## Current Blocker & Next Steps

**The core problem**: PostMessage is the only working injection method, but its timing is
non-deterministic when called from the code cave. We need a way to make input injection
both functional AND frame-precise.

### Remaining Approaches to Try

#### Approach C-revised: Hook BEFORE Handle_OS_Messages
Instead of hooking the message pump itself, hook at the call site that invokes
Handle_OS_Messages. Post our messages JUST BEFORE the pump runs, so they're
first in queue and processed immediately. Need to find the vtable call site.

#### Approach D: Hook DispatchMessage / WndProc
Hook inside the message loop — after DispatchMessage returns, or in the game's WndProc.
This gives us the correct calling context for the event dispatch system.

#### Approach E: Call Event Dispatch Directly (Not the Handler)
Skip the WM handler entirely. Write the buffer manually AND call Event Dispatch
(Win32+0x3B10) directly with proper setup. The handler crash may have been from
the full handler, not the dispatch alone. The dispatch takes:
- ECX = keyboard+0x18
- Stack: game_code, key_state, VK_code, lParam
Need to test if calling JUST the dispatch (not the full handler) is safe from the cave.

#### Approach F: Intercept Where Input is Actually Read
Instead of injecting through the input pipeline, find where the game reads
steering/jump values from the event dispatch output, and write those values
directly. This bypasses the entire input system. Requires finding the output
variables of the event dispatch listeners.

## Recommended Order (Updated)

1. ~~Approach A~~ — FAILED (non-deterministic)
2. ~~Approach B~~ — FAILED (crashes)
3. **Try Approach E** (direct event dispatch call) — may work if dispatch alone is safe
4. **Try Approach C-revised** (hook before message pump) — deterministic PostMessage
5. **Try Approach F** (bypass input, write steering values) — most complex but most reliable

## Pre-requisites (must be set up before playback)

1. **Replay capture code cave** on `Supreme_Game.dll+0x9E8F0` — captures replay object pointer to `replayCapture` symbol. Needed to read frame counter.
2. **tasState memory allocation** — 64KB at a registered symbol `tasState`
3. **Game must be in a race** — replay frame counter only increments during gameplay
4. **Lua UI** — buttons for REC/STOP/PLAY, frame counter display, frame editor

## Recording (Already Working)

Recording code cave reads `[[[SG+0x1D5450]+0x530]+0x30]` (the key state buffer) at game key code offsets and builds a bitmask. One byte per frame stored at `tasState+0x100+offset`.

## Module Addresses (REBASE ON EVERY LAUNCH)

All offsets are relative to module base. Resolve at runtime:
- `Supreme_Game.dll` — game logic
- `HMG_Cetsup_Win32.dll` — keyboard handlers, event dispatch
- Use CE symbol notation: `"Supreme_Game.dll+0x13FE40"` or `getAddress("Supreme_Game.dll") + 0x13FE40`

## Key Functions Reference

| Function | Module+Offset | Convention | Description |
|----------|---------------|------------|-------------|
| Supreme::Cycle | SG+0x13FE40 | thiscall | Main game tick (HOOK POINT) |
| Replay record | SG+0x9E8F0 | thiscall | Captures replay obj ptr (HOOK POINT) |
| WM_KEYDOWN handler | Win32+0x3940 | thiscall, ret 0x0C | Writes buffer + fires dispatch |
| WM_KEYUP handler | Win32+0x3980 | thiscall, ret 0x0C | Clears buffer + fires dispatch |
| Event dispatch | Win32+0x3B10 | thiscall | Notifies all key listeners |
| VK→game_code | Win32+0x17B0 | CX=VK | Lookup table translation |
| game_code→VK | Win32+0x17C0 | ECX=game_code | Reverse translation |
| Handle_OS_Messages | Kernel+0x4EF0 | thiscall | Window message pump |
| PostMessageA | user32.dll | stdcall, 4 params | Safe Win32 message posting |
