# TAS Deep Analysis: Why inject_mode=3 Fails on Hardware

## DEFINITIVE ROOT CAUSE (v0x2602250F analysis)

### The Buffer Offset Mismatch

**The DI buffer at `[keyboard+0x30]` uses TWO different indexing schemes:**

1. **+3940/+3980 (WM handlers)** write using the **+17B0 table** (DWORD table at `Win32+9AD8`):
   - VK_LEFT (0x25) → writes `buffer[0x3A]`
   - VK_UP (0x26) → writes `buffer[0x38]`
   - VK_RIGHT (0x27) → writes `buffer[0x3B]`
   - VK_DOWN (0x28) → writes `buffer[0x39]`

2. **IsDown virtual function** (`Win32+38D0`, vtable slot +14) reads using a **jump table** and **direct VK indexing**:
   - VK_LEFT (0x25) → reads `buffer[0x24]` (hardcoded jump table)
   - VK_UP (0x26) → reads `buffer[0x24]` (same jump table entry — likely VK grouping)
   - VK_RIGHT (0x27) → reads `buffer[0x27]` (default path: `buffer[VK_code]`)
   - VK_DOWN (0x28) → reads `buffer[0x27]` (hardcoded jump table)

**The +3940 buffer writes go to COMPLETELY DIFFERENT offsets than what IsDown reads.**

### Why This Means inject_mode=3 Cannot Work

Our bufwrite code writes to the +17B0 offsets (0x3A/0x3B/0x38/0x39). The game's physics
reads via the IsDown function which uses different offsets (0x24/0x27). The bufwrite has
NO EFFECT on what IsDown returns.

The +3940/+3980 direct handler calls also write to these same wrong offsets. The +3B10
dispatch that +3940/+3980 fire is what actually connects to the game's internal state —
but only for NON-STEERING keys (ESC=0x48, Ctrl=0x27/0x28/0x29, Space=0x31, Backspace=0x33).

### The Complete Native Recording Path

During recording with source=1 (real hardware), the full chain is:
1. Message pump delivers WM_KEYDOWN/WM_KEYUP to the window
2. +1830 (WinMsg handler) receives the message
3. +1830 dispatches to its WM_KEYDOWN handler at `+18C8`
4. The handler calls functions at `+4DC0` which update the game's **action state system**
5. The handler ALSO calls +3940/+3980 for buffer write + dispatch
6. Physics reads action state (NOT the DI buffer directly)

Step 4 is the critical one. The `+1830` handler doesn't just call +3940/+3980 — it ALSO
calls `+4DC0` which updates action states that the physics reads. This is what the jump
table at `+38D0` special-cases — it translates VK codes to action states, not DI offsets.

### Why inject_mode=2 (fullwm) Works

inject_mode=2 calls +1830 directly. +1830's WM_KEYDOWN handler runs step 4 (the +4DC0
action state update) AND step 5 (+3940/+3980 for dispatch). Since +1830 runs the full
message processing chain, the action states get correctly updated.

The 0.138 drift is purely a TIMING issue: +1830 is called at Cave2 (Cycle entry) instead
of between pump exit and Cycle entry.

## Verified Facts (from reverse engineering)

### Object Identity: SAME
- Cave2's kbd object: `[SG+1D5450]+530` = 0x02A8D590
- Translate's kbd object: `[[tasMsgCap+2C]]` = 0x02A8D590
- Objects are IDENTICAL — wrong-object hypothesis ELIMINATED

### +3B10 Dispatch: Has Listeners, But Not For Steering
- 3 registered listeners in the dispatch list
- The listener at 0x453760 checks scan indices: 0x48 (ESC), 0x33 (Backspace),
  0x27/0x28/0x29 (Ctrl variants), 0x31 (Space)
- NO listener checks for 0x3A (LEFT) or 0x3B (RIGHT)
- Steering is NOT driven by +3B10 dispatch

### Game's Key State Architecture
The game has a TWO-LAYER key state system:

**Layer 1: DI Buffer** (`[keyboard+0x30]`, 256 bytes)
- Written by: DI hardware polling, +3940/+3980 handlers
- Indexed by: +17B0 scan indices (0x38-0x3B for arrows)
- Used by: +3B10 dispatch listeners (non-steering actions)

**Layer 2: Action State** (internal to message handler context)
- Updated by: +1830's WM_KEYDOWN/UP handler calling +4DC0
- Read by: IsDown virtual function (`Win32+38D0`) via jump table
- Used by: Physics/steering system via `DA0BA0`/`DA0C00` wrappers

The +3940/+3980 handlers bridge Layer 1 only. Steering requires Layer 2 updates,
which only happen through the +1830 message processing path.

### How IsDown Works (`Win32+38D0`)
```
IsDown(this, key_index):
  if key_index in [0x25..0x2C]:
    jump table → read buffer[hardcoded_offset]   // special-case arrow/modifier region
  else:
    scan = translate_17C0(key_index)              // validity check only
    if scan == 0xFFFF: return 0
    return buffer[key_index]                      // default: buffer[VK_code]
```

The "buffer" is at `[this+0x30]`. The jump table special-cases map VK_LEFT→buffer[0x24],
etc. These offsets don't match the +17B0 scan indices that +3940 writes.

### Higher-Level Key Check (`SG+DA0BA0`)
```
DA0BA0(this, key_index):
  vtable_call = this.vtable[+14]   // → keyboard IsDown
  al = vtable_call(key_index)      // checks DI buffer
  cl = al  (1 if down)
  existing = [this + 0x430 + key_index]  // byte array at +0x430
  if existing == 1 and cl == 1: [this + 0x430 + key_index] = 0  // edge consumed
  return cl (was newly pressed)
```

### Higher-Level Key Check (`SG+DA0C00`)
```
DA0C00(this, key_index):
  kbd = [this + 0x530]             // keyboard sub-object
  al = kbd.vtable[+14](key_index)  // IsDown
  state = [this + key_index*4 + 0x30]  // DWORD array at +0x30
  // edge detection logic comparing al with state
```

## Player Rotation Matrix (from domsleee/SS-Dat-Info)

### Replay Frame Format (109 bytes per frame in .dat files)
| Offset | Type | Field |
|--------|------|-------|
| +44 | float32 LE | Position X |
| +48 | float32 LE | Position Y |
| +52 | float32 LE | Position Z |
| +56 | float32 LE | Rotation[0][0] |
| +60 | float32 LE | Rotation[0][1] |
| +64 | float32 LE | Rotation[0][2] |
| +68 | float32 LE | Rotation[1][0] |
| +72 | float32 LE | Rotation[1][1] |
| +76 | float32 LE | Rotation[1][2] |
| +80 | float32 LE | Rotation[2][0] |
| +84 | float32 LE | Rotation[2][1] |
| +88 | float32 LE | Rotation[2][2] |

### In-Memory Player Object
| Offset | Type | Field |
|--------|------|-------|
| +0xF8 | float | X position |
| +0xFC | float | Y position |
| +0x100 | float | Z position |
| +0x104 | 9 floats (36 bytes) | 3x3 rotation matrix (row-major, inferred) |

### Rotation Matrix Interpretation
- Left-handed coordinate system
- Matrix is orthonormal (direct rotation)
- Row-major storage (same as .dat file)
- For yaw (heading) extraction: key elements are [0][0], [0][2], [2][0], [2][2]
- Euler decomposition order: XYZ (pitch, yaw, roll)

### Robust Turn Detection
Instead of checking X delta (unreliable if player is on a slope), check the
rotation matrix elements. The yaw angle can be extracted via:
```lua
-- Read rotation matrix from player object
local r00 = readFloat(player + 0x104)
local r02 = readFloat(player + 0x10C)
local yaw = math.atan2(r02, r00)  -- radians
```
If yaw changes between frames, the player is turning. This is more robust than
position deltas because it measures actual character orientation.

## Solution Plan

### Solution B: fullwm from Cave3 post-pump (RECOMMENDED)

**Rationale**: inject_mode=2 (fullwm via +1830) is PROVEN to make the player turn.
The only issue is 0.138 drift due to wrong timing. Move injection from Cave2 (Cycle
entry) to Cave3 (post-pump), matching native message timing.

**Implementation**:
1. Cave3 post-pump reads recorded mask from input log (same as Cave2 does now)
2. For changed keys, calls `+1830` with `ecx=[tasMsgCap]` and full WM args
3. Cave2 does NOT inject for inject_mode=4 (new mode number)
4. Cave 1C blocks external +3940/+3980 during playback (same as current)
5. Use simple latch for play_start_frame (anchor_z_bits=0)

**inject_mode=4** (new mode, "post-pump fullwm"):
- Cave3 post-pump: reads input log, calls +1830 for transitions
- Cave2: captures coordinates only, no injection
- Cave 1B: captures context + blocks eating
- Cave 1C: blocks external +3940/+3980

**Challenge**: Cave3 needs access to the recorded input log and playback position.
Cave2 currently manages these at Cycle entry. For mode 4, Cave3 needs to peek ahead
in the log without advancing past where Cave2 expects.

**Simpler Alternative**: Keep injection in Cave2 (mode 2/fullwm), but have Cave3
post-pump set a flag that tells Cave2 "this frame's input was already processed in
post-pump context." This avoids duplicating log logic in Cave3.

Actually the simplest approach: **inject_mode=2 from Cave2, but with post-pump DI
buffer priming**. Cave3 post-pump writes the DI buffer (like mode 3's bufwrite), then
Cave2 calls +1830 normally. The +1830 call at Cycle entry processes the already-correct
buffer state. This might reduce timing drift because the buffer state matches what
native Translate would have set.

### Solution F: Direct action-state writes (NEW)

Instead of going through +1830 or +3940/+3980, directly write the game's action state
at the offsets that IsDown reads: buffer[0x24] for LEFT, buffer[0x27] for RIGHT.

**How**:
1. Determine exact buffer offsets for all 6 keys via IsDown jump table analysis
2. Write those offsets in Cave2 bufwrite (instead of the +17B0 offsets)
3. Also update `[SG+1D5450]+0x430+key` byte array (edge detection)
4. Also update `[SG+1D5450]+0x30+key*4` DWORD array (transition state)

**Advantage**: Direct, minimal, no need for +1830 or +3940/+3980 calls.
**Risk**: May miss other state updates that +1830 performs. Need to verify
that writing buffer + edge arrays is sufficient.

**Required mapping (from IsDown jump table at Win32+38D0)**:
```
VK_LEFT  (0x25) → buffer[0x24]   (jump table special case)
VK_UP    (0x26) → buffer[0x24]   (same entry — need to verify individually)
VK_RIGHT (0x27) → buffer[0x27]   (default path, buffer[VK_code])
VK_DOWN  (0x28) → buffer[0x27]   (jump table special case)
VK_CTRL  (0xA2) → buffer[0xA2]   (default path, >0x2C range)
VK_SHIFT (0x10) → buffer[0x10]   (default path, <0x25 range)
```

NOTE: VK_LEFT and VK_UP mapping to the same buffer offset seems wrong.
Need more investigation — the jump table entries might route to different
code that I misread, or the game uses a different key numbering.

### Systematic Test Harness

For each candidate approach, the test harness should:

1. **Record** with real hardware input (or DI buffer simulation for synthetic)
2. **Play back** using the candidate injection mode
3. **Verify** three gates:
   - Gate 1: Player moves during REC (transitions > 0)
   - Gate 2: Player TURNS during PLAY (rotation matrix changes)
   - Gate 3: Drift is zero (maxDrift == 0.000000000)

**Turn detection using rotation matrix:**
```lua
local function getPlayerYaw(playerPtr)
  local r00 = readFloat(playerPtr + 0x104)
  local r02 = readFloat(playerPtr + 0x10C)
  return math.atan2(r02, r00)
end
```

Gate 2 should check that yaw changes during known steering windows.

### Test Matrix

| Mode | Description | Cave2 | Cave3 | Cave 1C | Expected |
|------|-------------|-------|-------|---------|----------|
| 2 | fullwm at Cycle entry | +1830 calls | no action | blocks | turns, drift ~0.138 |
| 3 | bufwrite+direct at Cycle | bufwrite+3940 | no action | blocks | NO TURN (proven) |
| 4 | fullwm at post-pump | skip | +1830 calls | blocks | turns, drift ~0? |
| 5 | action-state write | direct offsets | no action | blocks | turns? drift? |
