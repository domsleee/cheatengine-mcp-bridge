# "Failure allocating memory near X for variable named stub"

## The Problem

When CE auto-assembler processes `alloc(name, size, near_address)`, it needs to
place the code cave within ±2 GB of `near_address` so a 32-bit relative `jmp`
can reach it. CE also allocates an internal **stub** (a small trampoline) near
the injection site. If the virtual address space in that ±2 GB range is fully
occupied (fragmented by DLLs, heaps, etc.), the alloc fails with:

```
Error:Failure allocating memory near 000A0000 for variable named stub
```

This is a **hard blocker** — the entire script fails and no caves get installed.

### Why It Happens Here

The TAS script has **6 near-allocations** competing for space near game DLLs:

| alloc | size | near |
|-------|------|------|
| `replayCave` | 128 | `Supreme_Game.dll+9E8F0` |
| `tasMsgCapCave` | 512 | `HMG_Cetsup_Win32.dll+1830` |
| `tasDirectDownCave` | 256 | `HMG_Cetsup_Win32.dll+3940` |
| `tasDirectUpCave` | 256 | `HMG_Cetsup_Win32.dll+3980` |
| `tasRecordCave` | 12288 | `Supreme_Game.dll+13FE40` |
| `tasPumpCave` | 8192 | `HMG_Kernel.dll+497B` |

Supreme is a **32-bit process** — the entire addressable space is 2 GB (or 3 GB
with LAA). With DLLs, heaps, and the game's own allocations, free regions near
these DLLs can run out, especially after repeated install/uninstall cycles that
fragment memory.

---

## Solutions (No CE Source Changes Required)

### 1. Pre-Allocate a Single Large Block, Subdivide Manually

Instead of 6 separate `alloc(..., near)` calls, allocate **one large block** near
the most constrained module, then carve it up with labels:

```asm
alloc(tasCaveBlock, 32768, Supreme_Game.dll)
registersymbol(tasCaveBlock)

// Subdivide by offset
tasCaveBlock:
  // replayCave at +0x0000
replayCave:
  ...
  // tasMsgCapCave at +0x0100
  align 16 CC
tasMsgCapCave:
  ...
  // tasRecordCave at +0x0400
  align 16 CC
tasRecordCave:
  ...
```

**Pros**: One alloc = one chance to fail, not six. Much less fragmentation.
**Cons**: Requires manual offset management. All caves share one memory block.

### 2. Use `allocaliased` + Explicit Addresses via Lua

Lua can call `allocateSharedMemory()` or `virtualAllocEx()` directly to find a
free region, then pass that address into the auto-assembler via `define`:

```lua
-- Find a free spot ourselves
local base = allocateMemory(32768)  -- CE's allocateMemory, no near constraint
local script = string.format([[
define(CAVE_BASE, %08X)
CAVE_BASE:
  // ... all caves ...
]], base)
autoAssemble(script)
```

Then use absolute `jmp` (via register or `push/ret`) instead of relative `jmp`
at the hook sites.

**Pros**: Eliminates the near-allocation requirement entirely.
**Cons**: Absolute jumps are larger (6+ bytes vs 5) — must verify enough room at
each hook site. Slight overhead (extra instructions).

### 3. Use `luacall` for Cave Installation with Retry

Wrap the auto-assembler call with a Lua retry loop that first frees known
obstacles (dealloc old caves) and retries:

```lua
local function installWithRetry(asmText, maxRetries)
  -- Always clean up first
  uninstallCavesBestEffort()
  sleep(100)  -- let OS reclaim pages

  for attempt = 1, maxRetries do
    local ok, ret, extra = pcall(autoAssemble, asmText)
    if ok and ret ~= false then return true end

    print(string.format("Install attempt %d/%d failed: %s",
      attempt, maxRetries, tostring(ret or extra)))

    -- Force garbage collect + free any leaked CE allocs
    collectgarbage("collect")
    sleep(200)
  end
  return false
end
```

**Pros**: Simple, no ASM changes. Helps with transient fragmentation.
**Cons**: If the space is genuinely exhausted, retrying won't help.

### 4. Merge Near-Allocations by Module

Group caves that hook the same DLL into a single alloc:

```asm
// Both hook HMG_Cetsup_Win32.dll — merge into one alloc
alloc(tasWin32Caves, 2048, HMG_Cetsup_Win32.dll+1830)
// Contains: tasMsgCapCave, tasDirectDownCave, tasDirectUpCave
```

This reduces 6 near-allocs to 3 (one per DLL), halving fragmentation pressure.

**Pros**: Straightforward refactor, stays within normal CE idioms.
**Cons**: Still uses near-alloc, just fewer of them.

### 5. Use `createthreadandwait` + `VirtualAllocEx` for Precise Placement

In the ASM script, use CE's Lua bridge to call VirtualAllocEx with a specific
preferred address, scanning for free space:

```lua
-- Scan for a free 64KB region near the target
local function findFreeNear(targetAddr, size)
  local grain = 0x10000  -- 64KB allocation granularity on Windows
  for offset = grain, 0x7FFF0000, grain do
    -- try above
    local addr = targetAddr + offset
    local info = virtualQueryEx(getOpenedProcessID(), addr)
    if info and info.State == MEM_FREE and info.RegionSize >= size then
      return addr
    end
    -- try below
    addr = targetAddr - offset
    if addr > 0 then
      info = virtualQueryEx(getOpenedProcessID(), addr)
      if info and info.State == MEM_FREE and info.RegionSize >= size then
        return addr
      end
    end
  end
  return nil
end
```

**Pros**: Full control over placement.
**Cons**: Significant complexity. Reimplements what CE's alloc already does.

### 6. Switch Hook Sites to 6-Byte Absolute Jump (push+ret / jmp [addr])

If near-allocation is the bottleneck, eliminate the need for it entirely:

```asm
// Instead of: jmp replayCave  (5 bytes, needs near alloc)
// Use:        push replayCave; ret  (6 bytes, works anywhere)
// Or:         jmp [replayCavePtr]   (6 bytes, indirect)

alloc(replayCave, 128)  // no near constraint!

Supreme_Game.dll+9E8F0:
  push replayCave
  ret
```

This uses 6 bytes instead of 5, so you need to verify each hook site has room
for the extra byte (check what's at offset +5 — is it the start of the next
instruction?).

**Pros**: Completely eliminates near-allocation. `stub` is never needed.
**Cons**: Need 6+ bytes at each hook site. `push/ret` breaks return-address
prediction (minor perf hit, irrelevant for this game).

---

## Solutions (Requiring CE Changes or Plugins)

### 7. Patch CE's `alloc` to Search Wider / Use Larger Granularity

CE's allocator scans for free pages near the target. It could be patched to:
- Search with larger step sizes
- Try top-down as well as bottom-up
- Use `MEM_TOP_DOWN` flag in VirtualAllocEx

This is a CE-level change (Delphi source).

### 8. Add a CE Plugin That Pre-Reserves Address Space

A CE plugin that runs on process attach and immediately reserves a block of
address space near each common DLL base, then hands out sub-allocations.

---

## Recommended Approach for TAS-ui.lua

**Combine solutions 4 + 6** (merge + absolute jumps):

1. Merge all Win32 caves into one alloc (3 near-allocs → 1)
2. For the remaining hook sites, check if 6 bytes are available
3. Where 6 bytes fit, switch to `push/ret` and use unconstrained `alloc`
4. Add cleanup with `sleep(100)` before reinstall (solution 3)

This eliminates most near-allocs without any CE changes, and falls back to
near-alloc only where the hook site is too tight for an absolute jump.

---

## Quick Mitigation for AI Workflow

Add this to `installCavesFromFile()` in TAS-ui.lua to make failures non-fatal
and auto-retry:

```lua
-- In installCavesFromFile(), replace the single autoAssemble call:
uninstallCavesBestEffort()
sleep(100)
collectgarbage("collect")

local ok, ret, extra = pcall(autoAssemble, asmText)
if not ok or ret == false then
  -- Retry once after aggressive cleanup
  print("First install attempt failed, retrying after cleanup...")
  uninstallCavesBestEffort()
  sleep(500)
  collectgarbage("collect")
  ok, ret, extra = pcall(autoAssemble, asmText)
end
```

This won't fix a genuinely exhausted address space but handles the transient
case where previous allocs weren't fully released.
