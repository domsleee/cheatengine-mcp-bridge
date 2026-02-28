# Supreme Snowboarding v1.035 - Reverse Engineering Notes

## Engine: Housemarque Engine (HMG)
Finnish game studio's proprietary engine with modular DLL architecture.

## Process Info
- **Executable**: Supreme_v1.035.exe (x86/32-bit, WOW64)
- **PID**: varies per session

## IMPORTANT: Use Module-Relative Addresses
All addresses below are **module+offset** format. Modules rebase on every launch.
To resolve at runtime: `getAddress("ModuleName.dll") + offset`
Or use CE symbol notation: `"Supreme_Game.dll+0x13FE40"`

## Modules
| Module | Purpose |
|--------|---------|
| Supreme_v1.035.exe | Main executable (base typically 0x00400000) |
| Supreme_Game.dll | Game logic |
| HMG_3DE.dll | 3D rendering engine |
| HMG_Kernel.dll | Engine kernel (threading, timing, mutexes) |
| HMG_Cetsup.dll | Engine platform layer (input abstraction) |
| HMG_Cetsup_Win32.dll | Win32 platform impl (keyboard, mouse) |
| HMG_Cetsup_DI.dll | DirectInput wrapper |
| HMG_Grandma.dll | Scene graph / object system |
| Main_Menu.dll | Menu system |
| HMG_Sound.dll | Sound system |
| sr.dll | Statistics |

## Namespaces (C++ mangled names)
- `Housemarque::Kernel` - Threading, timing, mutexes, errors
- `Housemarque::Threedee_Engine` - 3D rendering (Engine, Scene, Device)
- `Housemarque::Cetsup` - Platform abstraction (Keyboard, Joystick, Mouse)
- `Housemarque::Supreme_Snowboarding` - Game-specific (Supreme, Detail_Control, Cheat_Flags, Music_Handler)

## KEY GAME LOOP FUNCTIONS

### Supreme_Game.dll
| Function | Offset | Description |
|----------|--------|-------------|
| `Supreme::Cycle(Time)` | **+0x13FE40** | **MAIN GAME UPDATE/TICK** - called every frame with delta time |
| `Supreme::Paint()` | **+0x140500** | **RENDER** - called every frame to draw |
| `Supreme::Enter(Input*, Supreme_Start_Info_Struct*)` | +0x13EA70 | Enter gameplay state |
| `Supreme::Exit()` | +0x13FB20 | Exit gameplay state |
| `Supreme::Restart()` | +0x140930 | Restart level |
| `Supreme::Stop()` | +0x1408F0 | Stop game |
| `Supreme::Set_Game_Mode()` | +0x141860 | Switch to game mode |
| `Supreme::Set_Replay_Mode()` | +0x1417E0 | Switch to replay mode |
| `Supreme::Get_Game_Mode()` | +0x142D10 | Get current mode (returns int) |
| `Supreme::Save_Replay(const char*)` | +0x141FA0 | Save replay to file |
| `Supreme::Return_Active_Player_To_Track()` | +0x142D70 | Reset player position |
| `Supreme::Supreme(Engine*, Keyboard*, Joystick*, Mouse*)` | +0x13DAE0 | Constructor |

### Supreme Global Pointer
`Supreme_Game.dll+0x1D5F34` -- global `Supreme*` stored here by the constructor.

### HMG_3DE.dll (3D Engine)
| Function | Offset | Description |
|----------|--------|-------------|
| `Scene::Begin_Frame()` | +0xD4F0 | Start frame rendering |
| `Scene::End_Frame()` | +0xD5C0 | End frame rendering |
| `Scene::Render()` | +0xD5E0 | Execute scene render |
| `Engine::Select_Card(Device)` | +0xAE20 | Select GPU |
| `Engine::Open_Display(Mode, bool)` | +0xB3E0 | Open display |

### HMG_Kernel.dll (Engine Kernel)
| Function | Offset | Description |
|----------|--------|-------------|
| `Time::Current()` | +0x3900 | Get current time |
| `Thread::Handle_OS_Messages()` | +0x4EF0 | Windows message pump |
| `Thread::Execute()` | +0x4830 | Execute thread |
| `Idle(float)` | +0x5A70 | Idle/sleep |
| `Thread::Terminate_Flag()` | +0x48F0 | Check termination |

## Cheat Flags (in Supreme_Game.dll data section)
| Flag | Offset | Type |
|------|--------|------|
| `Cheat_Flags::game_cheat` | Supreme_Game.dll+0x1D5394 | bool |
| `Cheat_Flags::guide_player` | Supreme_Game.dll+0x1D5395 | bool |

## INPUT SYSTEM (Complete Analysis)

### Architecture Overview
```
Supreme_Game.dll+0x1D5450 -> Global Input Object (game-level wrapper)
  +0x30:  key mapping array (DWORD per game_key, all 0 = no remapping)
  +0x430: edge detection buffer (256 bytes, tracks key-down transitions)
  +0x530: -> Win32_Keyboard* (raw keyboard driver)
              +0x00: vtable (= HMG_Cetsup_Win32.dll+0x625C)
              +0x18: secondary vtable
              +0x30: -> key_state_buffer[256] (indexed by Windows VK codes)
```

### Key State Buffer
- **256 bytes**, one per Windows Virtual Key code
- Populated by game thread via WM_KEYDOWN/WM_KEYUP message processing
- 0 = released, non-zero = pressed
- **CRITICAL**: Buffer is populated and read on the GAME THREAD only. CE Lua runs on a different thread, so `GetKeyboardState()` from CE shows stale data. Use `GetAsyncKeyState()` if you need to detect keys from CE's thread.
- **TAS INJECTION**: Writing to the buffer from CE IS viable -- values persist until the game thread processes the next message, which means the game WILL read injected values.

### Game Key Code System (HMG Engine)
The game uses its own key code enum, NOT Windows VK codes or DirectInput scan codes.
Translation table at `HMG_Cetsup_Win32.dll+0x98D4` (WORD array: game_code -> VK_code).

| Game Code Range | Maps To |
|-----------------|---------|
| 0x00-0x09 | '0'-'9' (VK 0x30-0x39) |
| 0x0A-0x23 | 'A'-'Z' (VK 0x41-0x5A) |
| 0x24-0x2C | Shift/Ctrl/Alt variants |
| 0x30 | Enter (VK 0x0D) |
| 0x31 | Space (VK 0x20) |
| 0x32 | Tab (VK 0x09) |
| 0x38 | **Up Arrow** (VK 0x26) |
| 0x39 | **Down Arrow** (VK 0x28) |
| 0x3A | **Left Arrow** (VK 0x25) |
| 0x3B | **Right Arrow** (VK 0x27) |
| 0x48 | Escape (VK 0x1B) |
| 0x54-0x5F | F1-F12 (VK 0x70-0x7B) |

### Win32_Keyboard::State(key_code) at HMG_Cetsup_Win32.dll+0x38D0
- Uses `__fastcall` with EDX = key_code (game key code)
- For game codes 0x25-0x2C: uses jump table with hardcoded buffer offsets
- For all other codes: calls translate function at +0x17C0 to get VK code, reads buffer[VK_code]
- Returns: 0 = not pressed, non-zero = pressed

### Input Query Functions (Supreme_Game.dll)
| Function | Offset | Description |
|----------|--------|-------------|
| `GetInputObject()` | +0x130B80 | Returns global input obj from +0x1D5450 |
| `IsKeyPressed(key)` | +0x130BA0 | **Edge-trigger**: returns true ONLY on first frame of keydown. Uses edge buffer at inputObj+0x430 |
| `State(key)` (wrapper) | +0x130C00 | Game's State wrapper. Gets keyboard from inputObj+0x530, calls vtable[5] |

### TAS Key Injection Method — CONFIRMED WORKING
Use **PostMessage** to inject WM_KEYDOWN/WM_KEYUP to the game window:
```lua
local hwnd = findWindow("Supreme", nil)
local postMsg = getAddress("user32.PostMessageA")
-- PostMessageA(hwnd, WM_KEYDOWN, VK_code, lParam)
-- lParam: repeat=1, scancode, extended flag (bit 24), previous/transition for keyup
executeCodeEx(0, nil, postMsg, hwnd, 0x100, VK_code, lParam_down)  -- keydown
executeCodeEx(0, nil, postMsg, hwnd, 0x101, VK_code, lParam_up)    -- keyup
```

**Confirmed working TAS key mappings:**
| Action | VK code | Scan code | lParam_down | lParam_up |
|--------|---------|-----------|-------------|-----------|
| Steer Left | 0x25 | 0x4B | 0x014B0001 | 0xC14B0001 |
| Steer Right | 0x27 | 0x4D | 0x014D0001 | 0xC14D0001 |
| Accelerate | 0x26 | 0x48 | 0x01480001 | 0xC1480001 |
| Down/Brake | 0x28 | 0x50 | 0x01500001 | 0xC1500001 |
| Jump | 0xA2 (LCTRL) | 0x1D | 0x001D0001 | 0xC01D0001 |
| Sharp Turn | 0x10 (SHIFT) | 0x2A | 0x002A0001 | 0xC02A0001 |
| Enter | 0x0D | 0x1C | 0x001C0001 | 0xC01C0001 |
| Escape | 0x1B | 0x01 | 0x00010001 | 0xC0010001 |

**Sharp turn = Shift + Arrow together.** Send both WM_KEYDOWN messages.
**VK quirks**: Jump needs VK_LCONTROL (0xA2), NOT generic VK_CONTROL (0x11).
Sharp turn needs generic VK_SHIFT (0x10), NOT VK_LSHIFT (0xA0).
**Focus**: Works even without window focus for some keys (up arrow confirmed).

**Why this works**: The game processes WM_KEYDOWN/WM_KEYUP in its WndProc message pump.
PostMessage adds to the queue, which the game thread reads. Direct buffer writes DON'T work
because the WM handlers continuously overwrite the buffer.

**Why previous methods failed:**
- Direct buffer writes: overwritten by WM handlers within milliseconds
- CE keyDown(): targets CE's own window, not the game
- SendMessage(): synchronous, may cause timing issues
- SendInput(): hardware-level, game window must be focused

### Pointer Chain to Key State Buffer (for reading, not injection)
```
Supreme_Game.dll+0x1D5450  -> Global Input Object
  [inputObj+0x530]          -> Win32_Keyboard*
    [keyboard+0x30]          -> key_state_buffer[256] (indexed by game key codes)
```

## Supreme::Cycle Analysis (Decompiled)
- `Supreme::Cycle` at `Supreme_Game.dll+0x13FE40` is the main per-frame update
- Uses `thiscall` convention (this ptr in ECX)
- Reads flags at `+0x1D5FCC`, `+0x1D5FCD`, `+0x1D5FCF` early (game state flags)
- `[Supreme+0x94]` = game mode enum (0=gameplay, 1=replay/editor)
- **Mode 0 (gameplay)**: calls FUN_10004be0 (game world update), HandleCheatEditorAndDebug (+0x140650), RunBenchmarkMode (+0x142530)
- **Mode 1**: calls FUN_100f0ac0 (editor input handler with key remapping)
- Both modes reach LAB_1013ffe4 which calls FUN_10011c10 (physics update)

### Internal State
- `Supreme_Game.dll+0x1D5460` → internal state object
  - `[state+0x40]` → game world/scene object (passed to FUN_10004be0)

### Key Remapping System (FUN_100f3e50 at +0xF3E50)
- **Only called from FUN_100f0ac0 (mode 1)** — NOT called during gameplay mode 0!
- Reads `DAT_101d5b10` (player pointer) — NULL during normal gameplay
- If player pointer set: reads player vtable functions to check actions, writes to key mapping array
- `FUN_100d0be0(inputObj, key_index, state)`: writes `inputObj + key_index*4 + 0x30 = (state==0)+1`

### Supreme_Keyboard::State (Supreme_Game.dll+0xD0C00)
- Calls underlying keyboard driver State via `[this+0x530]->vtable[5]`
- Then checks key mapping array at `this + 0x30 + key_code * 4`
- If mapping value matches raw state, clears the mapping
- This is the function the game calls to check if a key is pressed

### Input Class Hierarchy
- Base `Input` vtable at Supreme_Game.dll+0x16DCB4 (8 entries)
  - vtable[0]: +0x12B2F0 (destructor)
  - vtable[1]: +0x144070 (_purecall — Update is pure virtual)
  - vtable[2]: +0x12B290 (Reset — clears +0x04-0x10, sets +0x18=0.01f)
  - vtable[7]: +0x144070 (_purecall — Get_Target is pure virtual)
- `AI_Player_Input` vtable at Supreme_Game.dll+0x16DC90
  - vtable[1]: +0x12B3B0 (AI Update)
  - vtable[2]: +0x12C880 (AI Reset)
  - vtable[7]: +0x12CA00 (AI Get_Target — reads this+0x30 and this+0x34 as floats)
- No separate "Human_Player_Input" class exists — human input works differently

### Key Buffer Polling (DISCOVERED)
- HMG_Cetsup_Win32.dll has Key Down handler at ~Win32+0x3940 and Key Up handler at ~Win32+0x3980
- These process WM_KEYDOWN/WM_KEYUP messages and write to the key state buffer
- The buffer is continuously overwritten by these handlers every frame
- Writing to buffer from CE is immediately overwritten — NOT viable for TAS injection

### Frame Counter / Tick System (100Hz)
**The engine runs game logic at a fixed 100Hz tick rate**, independent of display refresh.
Rendering runs at display rate (e.g. 165Hz).

| Counter | Location | Type | Rate | Description |
|---------|----------|------|------|-------------|
| **Global tick** | `Supreme_Game.dll+0x1D5334` | WORD | 100Hz | Wraps at 65535. Incremented by tiny vtable func at SG+0xB4B80: `inc word ptr [addr]` |
| **Render counter** | `Supreme_Game.dll+0x1D328C` | DWORD | display Hz | Matches monitor refresh rate |
| **Replay frame** | `replay_obj+0x14` | DWORD | 100Hz | Per-race frame counter, starts at 0 each race |
| Benchmark counter | `Supreme_Game.dll+0x1D5FFC` | DWORD | 100Hz | Only active in benchmark mode (gated by +0x1D53DF) |

**Delta time**: `DAT_101c274c` (speed multiplier, normally 1.0) × 0.01 = stored at `state+0x140`.
Timer objects increment by 0.01s per tick. Speed calcs use `frame_diff * 0.01`.

### Replay System (100Hz Recording)
- Each frame = **0x70 bytes** (112 bytes) of pose/rotation data
- Buffer starts at 6000 frames capacity (0xA4100 bytes) but can grow
- Recording happens **unconditionally** every tick in player update `FUN_100849e0` (SG+0x849E0)
- Recording function: `FUN_1009e8f0` (SG+0x9E8F0) — thiscall, ECX = replay object

**Replay object structure** (accessed from player+0x14C):
| Offset | Type | Description |
|--------|------|-------------|
| +0x10 | DWORD | Playback read position |
| +0x14 | DWORD | **Frame counter** (write position / total recorded) |
| +0x18 | float | Playback interpolation |
| +0x24 | ptr | Buffer start pointer |
| +0x28 | ptr | Buffer write pointer (= start + count × 0x70) |
| +0x2C | ptr | Buffer capacity end |
| +0x80 | DWORD | Max frames reached (tracking) |
| +0x84 | ptr | Back-pointer to player object |

**File format**: Binary version 5, writer at `FUN_1009fe10` (SG+0x9FE10).
**Playback velocity**: Uses `× 100.0` confirming 100Hz base rate (`FUN_1009efd0`, SG+0x9EFD0).

### Accessing Replay Object at Runtime (Code Cave Method)
The replay object has no simple static pointer chain from globals. Use a code cave to capture it:
```
-- Code cave at FUN_1009e8f0 entry (replay recording function)
-- Captures ECX (replay this pointer) to allocated memory
alloc(replayCapture, 256)
registersymbol(replayCapture)
alloc(replayCave, 128)
label(returnHere)

Supreme_Game.dll+9E8F0:
jmp replayCave
nop
returnHere:

replayCave:
mov [replayCapture], ecx
sub esp, 00000080
jmp returnHere
```
Then read: `[replayCapture]+0x14` = current race frame number.

### Player Object
- Vtable at `Supreme_Game.dll+0x1E9E10` (relative: SG + offset of vtable in data section)
- Player update: `FUN_100849e0` at SG+0x849E0 (thiscall, ECX = player)
- Called from SG+0x129E15 via vtable dispatch
- `player+0x14C` → replay object pointer
- `player+0xA8` → sub-object (physics?)
- `player+0x1CC` → state field
- `player+0x1D0` → position data area
- No static pointer chain found; replay code cave provides indirect access via `replay+0x84`

### HandleCheatEditorAndDebug (+0x140650)
- Only handles: speed control (Numpad+/- = key codes 0x4F/0x4E), replay/save, debug toggles
- Writes joystick speed to `+0x1C274C` and `+0x1C2750`
- Does NOT handle steering/acceleration/jump

### Decompiled Source Available
- `C:\Users\user\Desktop\OLD DESKTOP2\mysource\Supreme_Game.c` (278K lines, Ghidra output)
- `C:\Users\user\Desktop\OLD DESKTOP2\mysource\HMG_Cetsup_DI.c` (also available)

## WARNINGS / GOTCHAS
- **DO NOT set hardware breakpoints on hot paths (100Hz+ functions)** -- caused BSOD. This includes:
  - Win32_Keyboard::State, Supreme_Keyboard::State (+0xD0C00)
  - Replay recording function (SG+0x9E8F0)
  - Any function called every tick
- **Use code caves instead of breakpoints** for capturing runtime data from hot paths
- **Code caves can crash the game** if overlapping or improperly restored. Keep caves minimal and non-overlapping.
- **dissect_structure is disabled** -- autoGuess hangs in CE C code, bypasses Lua timeout
- Modules rebase on every launch -- never hardcode absolute addresses
- GetKeyboardState returns stale data from CE's Lua thread (different thread than game)
- Key buffer writes are immediately overwritten by game's WM_KEYDOWN/WM_KEYUP handlers
- read_pointer_chain offsets are in DECIMAL not hex — use explicit hex addresses instead
- state+0x24 float goes 0→1→0 each frame (NOT a cumulative counter)

## UNSOLVED: How Does Steering Actually Work in Mode 0?
The key mystery remains: during normal gameplay (mode 0), the arrow key remapping function
(FUN_100f3e50) is never called. The player pointer (DAT_101d5b10) is NULL. The game world
update (FUN_10004be0) calls controller vtable methods. The actual steering input path must go
through the controller chain, not through the key remapping system.

**Next approach**: Instead of tracing code, find a float value that changes when steering
(player X position or rotation angle) and use a data breakpoint to trace back to what writes it.
This avoids the BSOD-prone keyboard State functions entirely.

## TODO / Next Steps
- [x] Find frame counter — DONE: replay+0x14 (per-race) and SG+0x1D5334 (global tick)
- [x] Confirm 100Hz engine tick rate — DONE
- [x] Confirm PostMessage input injection — DONE
- [x] Understand replay system — DONE: 100Hz, 0x70-byte frames
- [ ] Build TAS playback system (frame-precise input tied to 100Hz ticks)
- [ ] Find player position/rotation floats for state tracking
- [ ] Design TAS recording/playback file format
- [ ] Investigate determinism: does same input sequence always produce same result?
