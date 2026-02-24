-- ============================================================================
-- Input Deep-Dive Tester for Supreme Snowboarding v1.035
-- ============================================================================
-- Goal:
--   Compare input injection methods with frame-synchronized execution and
--   concrete telemetry, instead of manual "feels like it worked".
--
-- What this tester records per method:
--   - Replay-frame synchronized hold/release timing
--   - Buffer visibility during test ([buf+0x3A] and [buf+0x25])
--   - Call error count
--   - Player position delta over the test window
--
-- Notes:
--   - Requires game attached in Cheat Engine
--   - Requires being in a race (replay frame must advance)
--   - Installs replayCapture hook if needed
-- ============================================================================

if inputLabForm then inputLabForm.destroy() end
inputLabApi = nil

local HOLD_FRAMES = 101
local HOLD_START_DELAY_FRAMES = 500
local WINDOW_USE_ABSOLUTE_FRAME = true
local SETTLE_FRAMES = 80
local FRAME_WAIT_TIMEOUT_SEC = 6.0
local RESTART_TIMEOUT_SEC = 6.0
local POST_REPEAT_EVERY_N_FRAMES = 2
local CONTEXT_ACQUIRE_TIMEOUT_SEC = 1.5
local CONTEXT_RETRY_SLEEP_MS = 10
local DISPATCH_TRACE_SLOTS = 1024
local WM_TRACE_SLOTS = 2048
local RAW_CALLER_SLOTS = 128
local REPLAY_TRACE_SLOTS = 8192
local SAFE_MODE_NO_HOOKS = false
local AUTO_RESTART = true
local SYNTHETIC_FRAME_FALLBACK = true

local KEY_LEFT = {
  vk = 0x25,
  scan = 0x4B,
  game_code = 0x3A,
  down_lp = 0x014B0001,
  up_lp = 0xC14B0001
}

local KEY_RIGHT = {
  vk = 0x27,
  scan = 0x4D,
  game_code = 0x3B,
  down_lp = 0x014D0001,
  up_lp = 0xC14D0001
}

local KEY_UP = {
  vk = 0x26,
  scan = 0x48,
  game_code = 0x38,
  down_lp = 0x01480001,
  up_lp = 0xC1480001
}

local KEY_DOWN = {
  vk = 0x28,
  scan = 0x50,
  game_code = 0x39,
  down_lp = 0x01500001,
  up_lp = 0xC1500001
}

local KEY_JUMP = {
  vk = 0xA2,
  scan = 0x1D,
  game_code = 0x28,
  down_lp = 0x001D0001,
  up_lp = 0xC01D0001
}

local KEY_SHIFT = {
  vk = 0xA0,
  scan = 0x2A,
  game_code = 0x24,
  down_lp = 0x002A0001,
  up_lp = 0xC02A0001
}

local INPUT_MASK = {
  LEFT = 0x01,
  RIGHT = 0x02,
  UP = 0x04,
  DOWN = 0x08,
  JUMP = 0x10,
  SHIFT = 0x20
}

local WM_KEYDOWN = 0x100
local WM_KEYUP = 0x101
local WM_SYSKEYDOWN = 0x104
local WM_SYSKEYUP = 0x105

local TAS_INPUT_SOURCE_BUFFER = 0
local TAS_INPUT_SOURCE_WM_MASK = 1
local TAS_INPUT_SOURCE_WM_EVENTS = 2
local TAS_EVENT_LOG_BASE = 0xA000
local TAS_EVENT_SIZE = 12
local TAS_EVENT_CAPACITY = 2048

local running = false
local stopRequested = false
local lastTraceRuns = nil
local lastTraceCompare = nil
local lastDispatchTraceFrameSource = "none"
local lastWmTraceFrameSource = "none"

local function safeGetAddress(sym)
  if getAddressSafe then
    return getAddressSafe(sym)
  end
  local ok, addr = pcall(getAddress, sym)
  if ok then return addr end
  return nil
end

local function isLikelyPtr(v)
  return type(v) == "number" and v > 0x10000 and v < 0x7FFFFFFF
end

local function isLikelyReplayPtr(v)
  if not isLikelyPtr(v) then return false end
  local f = readInteger(v + 0x14)
  if f == nil then return false end
  if f < 0 or f > 0x3FFFFFFF then return false end
  return true
end

local function runAA(script)
  local ok, ret, extra = pcall(autoAssemble, script)
  if not ok then
    return false, tostring(ret)
  end
  if ret == false then
    return false, tostring(extra or "autoAssemble returned false")
  end
  return true, nil
end

local function cleanupSymbols(symbols)
  if type(symbols) ~= "table" or #symbols == 0 then return end
  local lines = {}
  for _, s in ipairs(symbols) do
    lines[#lines + 1] = string.format("unregistersymbol(%s)", s)
  end
  for _, s in ipairs(symbols) do
    lines[#lines + 1] = string.format("dealloc(%s)", s)
  end
  pcall(autoAssemble, table.concat(lines, "\n"))
end

local KNOWN_HOOK_SYMBOLS = {
  -- replay capture hook
  "inputLabReplayCapture",
  "inputLabReplayCave",
  "inputLabReplayTraceMode",
  "inputLabReplayTracePos",
  "inputLabReplayTraceLastFrame",
  "inputLabReplayTraceFrame",
  "inputLabReplayTraceX",
  "inputLabReplayTraceY",
  "inputLabReplayTraceZ",
  "inputLabReplayTraceGame",
  "inputLabReplayTraceVk",
  -- state-force hook
  "tasInputForceMask",
  "tasInputForceCaller",
  "tasInputCallCounts",
  "tasInputCallerAddr",
  "tasInputCallerKey",
  "tasInputCallerCount",
  "tasInputRetAddrLast",
  "tasInputStateCave2",
  -- pump hook
  "tasPumpThreadCave",
  "tasPumpForceLeft",
  "tasPumpPrevLeft",
  "tasPumpMode",
  "tasPumpStartFrame",
  "tasPumpEndFrame",
  "tasPumpReplayStorageAddr",
  "tasPumpDesiredLeft",
  "tasPumpEntryCount",
  -- wm trace hook
  "tasWmDownTraceCave",
  "tasWmUpTraceCave",
  "tasWmThisCapture",
  "tasWmTraceReplayStorageAddr",
  "tasWmTracePos",
  "tasWmTraceFrame",
  "tasWmTraceTick",
  "tasWmTraceKind",
  "tasWmTraceVk",
  "tasWmTraceScan",
  "tasWmTraceLp",
  -- winmsg capture hook
  "tasMsgCapCave",
  "tasMsgCap",
  -- dispatch trace hook
  "tasDispTraceCave",
  "tasDispReplayStorageAddr",
  "tasDispTracePos",
  "tasDispTraceFrame",
  "tasDispTraceTick",
  "tasDispTraceListener",
  "tasDispTraceFn",
  "tasDispTraceArg0",
  "tasDispTraceArg1",
  "tasDispTraceArg2",
  "tasDispTraceArg3",
  -- raw state hook
  "tasRawStateCave",
  "tasRawCallCounts",
  "tasRawTraceKey",
  "tasRawCallerAddr",
  "tasRawCallerCount",
  "tasRawForceKey",
  "tasRawForceValue",
  "tasRawForceCaller",
  "tasRawFrameMode",
  "tasRawFrameKey",
  "tasRawFrameStart",
  "tasRawFrameEnd",
  "tasRawReplayStorageAddr",
  "tasRawFrameTracePos",
  "tasRawFrameTraceLastFrame",
  "tasRawFrameTraceFrame",
  "tasRawFrameTraceX",
  "tasRawFrameTraceY",
  "tasRawFrameTraceZ",
  "tasRawFrameTraceGame",
  "tasRawFrameTraceVk",
  "tasRawWmMode",
  "tasRawWmMask",
  "tasRawWmBurstMask",
  "tasRawWmBurstFrames",
  "tasRawWmStart",
  "tasRawWmEnd",
  "tasRawWmPrev",
  "tasRawWmDesired",
  "tasRawWmInCall",
  "tasRawWmEntryCount",
  "tasRawWmMsgCap",
  "tasRawWmPath",
  "tasRawWmThis",
  "tasRawWmArg4",
  "tasRawWmArg5",
  "tasRawRetAddrLast"
}

local function getOpenedPidSafe()
  if type(getOpenedProcessID) == "function" then
    local ok, pid = pcall(getOpenedProcessID)
    if ok and type(pid) == "number" then
      return pid
    end
  end
  return 0
end

local function resetStaleSymbolsOnProcessChange()
  local pid = getOpenedPidSafe()
  local prev = rawget(_G, "__inputLabLastPid")
  if type(prev) == "number" and prev ~= 0 and pid ~= 0 and prev ~= pid then
    cleanupSymbols(KNOWN_HOOK_SYMBOLS)
  end
  rawset(_G, "__inputLabLastPid", pid)
end

local function nowSec()
  return os.clock()
end

local function u32FromBytes(addr)
  local b0 = readBytes(addr + 0, 1) or 0
  local b1 = readBytes(addr + 1, 1) or 0
  local b2 = readBytes(addr + 2, 1) or 0
  local b3 = readBytes(addr + 3, 1) or 0
  return b0 + b1 * 0x100 + b2 * 0x10000 + b3 * 0x1000000
end

local function s32FromU32(v)
  if v >= 0x80000000 then
    return v - 0x100000000
  end
  return v
end

local function decodeNearJmpTarget(addr)
  local op = readBytes(addr, 1) or 0
  if op ~= 0xE9 then return nil end
  local rel = s32FromU32(u32FromBytes(addr + 1))
  return addr + 5 + rel
end

local externalTasMsgCapAddr = 0

local function resolveTasMsgCapAddrFromHookEntry(entry)
  local cave = decodeNearJmpTarget(entry)
  if type(cave) ~= "number" or cave == 0 then
    return 0
  end
  -- Expect: mov [imm32], ecx  => 89 0D xx xx xx xx
  local b0 = readBytes(cave + 0, 1) or 0
  local b1 = readBytes(cave + 1, 1) or 0
  if b0 ~= 0x89 or b1 ~= 0x0D then
    return 0
  end
  local cap = readInteger(cave + 2) or 0
  if not isLikelyPtr(cap) then
    return 0
  end
  if readInteger(cap) == nil then
    return 0
  end
  return cap
end

local function resolveTasMsgCapAddr()
  local cap = safeGetAddress("tasMsgCap")
  if cap and cap ~= 0 then
    externalTasMsgCapAddr = cap
    return cap
  end
  if externalTasMsgCapAddr and externalTasMsgCapAddr ~= 0 then
    if readInteger(externalTasMsgCapAddr) ~= nil then
      return externalTasMsgCapAddr
    end
  end
  local w32 = safeGetAddress("HMG_Cetsup_Win32.dll")
  if not w32 or w32 == 0 then
    return 0
  end
  local entry = w32 + 0x1830
  local b0 = readBytes(entry, 1) or 0
  if b0 ~= 0xE9 then
    return 0
  end
  local derived = resolveTasMsgCapAddrFromHookEntry(entry)
  if derived ~= 0 then
    externalTasMsgCapAddr = derived
    return derived
  end
  return 0
end

local function looksLikeStaleRawStateCave(cave)
  if type(cave) ~= "number" or cave == 0 then return false end
  local b0 = readBytes(cave + 0, 1) or 0
  local b1 = readBytes(cave + 1, 1) or 0
  local b2 = readBytes(cave + 2, 1) or 0
  local b3 = readBytes(cave + 3, 1) or 0
  local b8 = readBytes(cave + 8, 1) or 0
  local b9 = readBytes(cave + 9, 1) or 0
  local b10 = readBytes(cave + 10, 1) or 0
  local b11 = readBytes(cave + 11, 1) or 0
  local b12 = readBytes(cave + 12, 1) or 0
  local b13 = readBytes(cave + 13, 1) or 0
  local b14 = readBytes(cave + 14, 1) or 0
  local b15 = readBytes(cave + 15, 1) or 0
  local b16 = readBytes(cave + 16, 1) or 0
  local b17 = readBytes(cave + 17, 1) or 0
  local b18 = readBytes(cave + 18, 1) or 0
  local b19 = readBytes(cave + 19, 1) or 0
  if b0 ~= 0x8B or b1 ~= 0x04 or b2 ~= 0x24 then return false end
  if b3 ~= 0xA3 then return false end
  if b8 ~= 0x60 then return false end
  if b9 ~= 0x8B or b10 ~= 0xCA then return false end
  if b11 ~= 0x81 or b12 ~= 0xE1 then return false end
  if b13 ~= 0xFF or b14 ~= 0x00 or b15 ~= 0x00 or b16 ~= 0x00 then return false end
  if b17 ~= 0xFF or b18 ~= 0x04 or b19 ~= 0x8D then return false end
  return true
end

local function restoreRawStateOriginal(entry)
  writeBytes(
    entry,
    0x56,             -- push esi
    0x8B, 0xF2,       -- mov esi,edx
    0x8D, 0x46, 0xDB, -- lea eax,[esi-25]
    0x83, 0xF8, 0x07, -- cmp eax,07
    0x57,             -- push edi
    0x8B, 0xF9        -- mov edi,ecx
  )
  return (readBytes(entry, 1) or 0) ~= 0xE9
end

local function looksLikeStaleWmTraceCave(cave)
  if type(cave) ~= "number" or cave == 0 then return false end
  local b0 = readBytes(cave + 0, 1) or 0
  local b1 = readBytes(cave + 1, 1) or 0
  local b6 = readBytes(cave + 6, 1) or 0
  local b7 = readBytes(cave + 7, 1) or 0
  local b132 = readBytes(cave + 132, 1) or 0
  local b133 = readBytes(cave + 133, 1) or 0
  local b134 = readBytes(cave + 134, 1) or 0
  local b135 = readBytes(cave + 135, 1) or 0
  local b136 = readBytes(cave + 136, 1) or 0
  local b138 = readBytes(cave + 138, 1) or 0
  if b0 ~= 0x89 or b1 ~= 0x0D then return false end
  if b6 ~= 0x9C or b7 ~= 0x60 then return false end
  if b132 ~= 0x83 or b133 ~= 0xEC or b134 ~= 0x08 then return false end
  if b135 ~= 0x56 or b136 ~= 0x8B then return false end
  if b138 ~= 0xE9 then return false end
  return true
end

local function restoreWmHandlerOriginal(entry)
  writeBytes(entry, 0x83, 0xEC, 0x08, 0x56, 0x8B, 0xF1)
  return (readBytes(entry, 1) or 0) ~= 0xE9
end

resetStaleSymbolsOnProcessChange()

local function isInputLabReplayHookActive()
  local sg = safeGetAddress("Supreme_Game.dll")
  if not sg or sg == 0 then return false end
  local entry = sg + 0x9E8F0
  local op = readBytes(entry, 1) or 0
  if op ~= 0xE9 then return false end
  local cave = decodeNearJmpTarget(entry)
  local ownCave = safeGetAddress("inputLabReplayCave")
  return (type(cave) == "number" and cave ~= 0 and ownCave and ownCave ~= 0 and cave == ownCave) and true or false
end

local function ensureReplayCaptureHook()
  local sg = safeGetAddress("Supreme_Game.dll")
  if not sg or sg == 0 then
    return false, "Supreme_Game.dll not loaded"
  end

  local entry = sg + 0x9E8F0
  local first = readBytes(entry, 1) or 0
  local replaySymbols = {
    "inputLabReplayCapture",
    "inputLabReplayCave",
    "inputLabReplayTraceMode",
    "inputLabReplayTracePos",
    "inputLabReplayTraceLastFrame",
    "inputLabReplayTraceFrame",
    "inputLabReplayTraceX",
    "inputLabReplayTraceY",
    "inputLabReplayTraceZ",
    "inputLabReplayTraceGame",
    "inputLabReplayTraceVk"
  }

  local rcExisting = safeGetAddress("inputLabReplayCapture")
  local tfExisting = safeGetAddress("inputLabReplayTraceFrame")
  local ourHookActive = isInputLabReplayHookActive()
  if first == 0xE9 then
    if ourHookActive and rcExisting and rcExisting ~= 0 and tfExisting and tfExisting ~= 0 then
      return true, nil
    end
    if not ourHookActive then
      return true, "Replay hook already present; tester trace hook unavailable"
    end
    cleanupSymbols(replaySymbols)
  elseif rcExisting and rcExisting ~= 0 then
    cleanupSymbols(replaySymbols)
  end

  local traceBytes = REPLAY_TRACE_SLOTS * 4
  local traceMask = REPLAY_TRACE_SLOTS - 1

  local ok, err = runAA(string.format([[
globalalloc(inputLabReplayCapture, 256, Supreme_Game.dll+9E8F0)
globalalloc(inputLabReplayCave, 2048, Supreme_Game.dll+9E8F0)
globalalloc(inputLabReplayTraceMode, 4)
globalalloc(inputLabReplayTracePos, 4)
globalalloc(inputLabReplayTraceLastFrame, 4)
globalalloc(inputLabReplayTraceFrame, %d)
globalalloc(inputLabReplayTraceX, %d)
globalalloc(inputLabReplayTraceY, %d)
globalalloc(inputLabReplayTraceZ, %d)
globalalloc(inputLabReplayTraceGame, %d)
globalalloc(inputLabReplayTraceVk, %d)
label(inputLabReplayTraceDone)
label(inputLabReplayTraceNoPlayer)
label(inputLabReplayTracePlayerDone)
label(inputLabReplayTraceNoInput)
label(inputLabReplayTraceInputDone)

Supreme_Game.dll+9E8F0:
  jmp inputLabReplayCave
  nop

inputLabReplayCave:
  mov [inputLabReplayCapture], ecx
  pushfd
  pushad
  cmp dword ptr [inputLabReplayTraceMode], 0
  je inputLabReplayTraceDone

  mov eax, [ecx+14]
  cmp eax, [inputLabReplayTraceLastFrame]
  je inputLabReplayTraceDone
  mov [inputLabReplayTraceLastFrame], eax

  mov edx, [inputLabReplayTracePos]
  and edx, %X
  mov [inputLabReplayTraceFrame+edx*4], eax

  mov eax, [ecx+84]
  test eax, eax
  je inputLabReplayTraceNoPlayer
  mov ebx, [eax+F8]
  mov [inputLabReplayTraceX+edx*4], ebx
  mov ebx, [eax+FC]
  mov [inputLabReplayTraceY+edx*4], ebx
  mov ebx, [eax+100]
  mov [inputLabReplayTraceZ+edx*4], ebx
  jmp inputLabReplayTracePlayerDone

inputLabReplayTraceNoPlayer:
  mov dword ptr [inputLabReplayTraceX+edx*4], 0
  mov dword ptr [inputLabReplayTraceY+edx*4], 0
  mov dword ptr [inputLabReplayTraceZ+edx*4], 0

inputLabReplayTracePlayerDone:
  mov eax, [Supreme_Game.dll+1D5450]
  test eax, eax
  je inputLabReplayTraceNoInput
  mov eax, [eax+530]
  test eax, eax
  je inputLabReplayTraceNoInput
  mov eax, [eax+30]
  test eax, eax
  je inputLabReplayTraceNoInput
  movzx ebx, byte ptr [eax+3A]
  mov [inputLabReplayTraceGame+edx*4], ebx
  movzx ebx, byte ptr [eax+25]
  mov [inputLabReplayTraceVk+edx*4], ebx
  jmp inputLabReplayTraceInputDone

inputLabReplayTraceNoInput:
  mov dword ptr [inputLabReplayTraceGame+edx*4], 0
  mov dword ptr [inputLabReplayTraceVk+edx*4], 0

inputLabReplayTraceInputDone:
  inc dword ptr [inputLabReplayTracePos]

inputLabReplayTraceDone:
  popad
  popfd
  sub esp, 00000080
  jmp Supreme_Game.dll+9E8F6
  ]], traceBytes, traceBytes, traceBytes, traceBytes, traceBytes, traceBytes, traceMask))

  if not ok then
    return false, tostring(err)
  end

  local rc = safeGetAddress("inputLabReplayCapture")
  local tm = safeGetAddress("inputLabReplayTraceMode")
  local tp = safeGetAddress("inputLabReplayTracePos")
  local tl = safeGetAddress("inputLabReplayTraceLastFrame")
  if not rc or rc == 0 or not tm or tm == 0 or not tp or tp == 0 or not tl or tl == 0 then
    return false, "Failed to create replay hook symbols"
  end
  writeInteger(rc, 0)
  writeInteger(tm, 0)
  writeInteger(tp, 0)
  writeInteger(tl, -1)
  return true, nil
end

local function ensureStateForceHook()
  local sg = safeGetAddress("Supreme_Game.dll")
  if not sg or sg == 0 then
    return false, "Supreme_Game.dll not loaded"
  end

  local entry = sg + 0xD0C00
  local b0 = readBytes(entry, 1) or 0
  local mask = safeGetAddress("tasInputForceMask")
  if b0 == 0xE9 and mask and mask ~= 0 then
    return true, nil
  end
  if b0 == 0xE9 and (not mask or mask == 0) then
    return false, "Supreme_Game.dll+D0C00 already hooked by another script"
  end
  if mask and mask ~= 0 then
    cleanupSymbols({
      "tasInputStateCave2",
      "tasInputForceMask",
      "tasInputForceCaller",
      "tasInputCallCounts",
      "tasInputCallerAddr",
      "tasInputCallerKey",
      "tasInputCallerCount",
      "tasInputRetAddrLast"
    })
  end

  local ok, err = runAA([[
alloc(tasInputStateCave2, 4096, Supreme_Game.dll+D0C00)
alloc(tasInputForceMask, 4)
alloc(tasInputForceCaller, 4)
alloc(tasInputCallCounts, 1024)
alloc(tasInputCallerAddr, 1024)
alloc(tasInputCallerKey, 256)
alloc(tasInputCallerCount, 1024)
alloc(tasInputRetAddrLast, 4)
registersymbol(tasInputForceMask)
registersymbol(tasInputForceCaller)
registersymbol(tasInputCallCounts)
registersymbol(tasInputCallerAddr)
registersymbol(tasInputCallerKey)
registersymbol(tasInputCallerCount)
registersymbol(tasInputRetAddrLast)
registersymbol(tasInputStateCave2)
label(tasInputStateReturn2)
label(tasInputStateOriginal2)
label(tasInputCheckRight)
label(tasInputCheckUp)
label(tasInputCheckDown)
label(tasInputCheckJump)
label(tasInputCheckShift)
label(tasInputCheckCaller)
label(tasInputRetOne)
label(tasInputFindCaller)
label(tasInputFindNext)
label(tasInputUseEmpty)
label(tasInputLogDone)

tasInputStateCave2:
  mov eax,[esp]
  mov [tasInputRetAddrLast],eax

  pushad
  mov ecx,edx
  and ecx,FF
  inc dword ptr [tasInputCallCounts+ecx*4]
  xor esi,esi

tasInputFindCaller:
  cmp esi,100
  jae tasInputLogDone
  mov edi,[tasInputCallerAddr+esi*4]
  test edi,edi
  je tasInputUseEmpty
  cmp edi,eax
  jne tasInputFindNext
  cmp byte ptr [tasInputCallerKey+esi],cl
  jne tasInputFindNext
  inc dword ptr [tasInputCallerCount+esi*4]
  jmp tasInputLogDone

tasInputUseEmpty:
  mov [tasInputCallerAddr+esi*4],eax
  mov [tasInputCallerKey+esi],cl
  mov dword ptr [tasInputCallerCount+esi*4],1
  jmp tasInputLogDone

tasInputFindNext:
  inc esi
  jmp tasInputFindCaller

tasInputLogDone:
  popad

  cmp edx,3A
  jne tasInputCheckRight
  mov eax,[tasInputForceMask]
  test eax,1
  jnz tasInputCheckCaller
  jmp tasInputStateOriginal2

tasInputCheckRight:
  cmp edx,3B
  jne tasInputCheckUp
  mov eax,[tasInputForceMask]
  test eax,2
  jnz tasInputCheckCaller
  jmp tasInputStateOriginal2

tasInputCheckUp:
  cmp edx,38
  jne tasInputCheckDown
  mov eax,[tasInputForceMask]
  test eax,4
  jnz tasInputCheckCaller
  jmp tasInputStateOriginal2

tasInputCheckDown:
  cmp edx,39
  jne tasInputCheckJump
  mov eax,[tasInputForceMask]
  test eax,8
  jnz tasInputCheckCaller
  jmp tasInputStateOriginal2

tasInputCheckJump:
  cmp edx,28
  jne tasInputCheckShift
  mov eax,[tasInputForceMask]
  test eax,10
  jnz tasInputCheckCaller
  jmp tasInputStateOriginal2

tasInputCheckShift:
  cmp edx,24
  jne tasInputStateOriginal2
  mov eax,[tasInputForceMask]
  test eax,20
  jnz tasInputCheckCaller
  jmp tasInputStateOriginal2

tasInputCheckCaller:
  mov eax,[tasInputForceCaller]
  test eax,eax
  jz tasInputRetOne
  cmp eax,[esp]
  je tasInputRetOne
  jmp tasInputStateOriginal2

tasInputRetOne:
  mov al,1
  ret

tasInputStateOriginal2:
  push esi
  push edi
  mov edi,ecx
  mov ecx,[edi+530]
  jmp tasInputStateReturn2

Supreme_Game.dll+D0C00:
  jmp tasInputStateCave2
  nop
  nop
  nop
  nop
  nop

tasInputStateReturn2:
  ]])

  if not ok then
    return false, tostring(err)
  end

  mask = safeGetAddress("tasInputForceMask")
  if not mask or mask == 0 then
    return false, "state-force hook installed but tasInputForceMask missing"
  end
  writeInteger(mask, 0)
  local cc = safeGetAddress("tasInputCallCounts")
  if cc and cc ~= 0 then
    for i = 0, 255 do
      writeInteger(cc + i * 4, 0)
    end
  end
  local ca = safeGetAddress("tasInputCallerAddr")
  local ck = safeGetAddress("tasInputCallerKey")
  local cn = safeGetAddress("tasInputCallerCount")
  if ca and ca ~= 0 and ck and ck ~= 0 and cn and cn ~= 0 then
    for i = 0, 255 do
      writeInteger(ca + i * 4, 0)
      writeBytes(ck + i, 0)
      writeInteger(cn + i * 4, 0)
    end
  end
  local fc = safeGetAddress("tasInputForceCaller")
  if fc and fc ~= 0 then
    writeInteger(fc, 0)
  end
  return true, nil
end

local ensureWmThisCaptureHook
local ensureWinMsgHook
local resolveReplayStorageAddress

local function ensurePumpThreadHook()
  local kernel = safeGetAddress("HMG_Kernel.dll")
  local sg = safeGetAddress("Supreme_Game.dll")
  local w32 = safeGetAddress("HMG_Cetsup_Win32.dll")
  if not kernel or kernel == 0 then return false, "HMG_Kernel.dll not loaded" end
  if not sg or sg == 0 then return false, "Supreme_Game.dll not loaded" end
  if not w32 or w32 == 0 then return false, "HMG_Cetsup_Win32.dll not loaded" end

  local entry = kernel + 0x4EF4
  local b0 = readBytes(entry, 1) or 0
  local pumpSymbols = {
    "tasPumpThreadCave",
    "tasPumpForceLeft",
    "tasPumpPrevLeft",
    "tasPumpMode",
    "tasPumpStartFrame",
    "tasPumpEndFrame",
    "tasPumpReplayStorageAddr",
    "tasPumpDesiredLeft",
    "tasPumpEntryCount"
  }

  local function hasSymbol(sym)
    local a = safeGetAddress(sym)
    return (a and a ~= 0) and true or false
  end

  local function hasAllPumpSymbols()
    return hasSymbol("tasPumpForceLeft") and
      hasSymbol("tasPumpPrevLeft") and
      hasSymbol("tasPumpMode") and
      hasSymbol("tasPumpStartFrame") and
      hasSymbol("tasPumpEndFrame") and
      hasSymbol("tasPumpReplayStorageAddr") and
      hasSymbol("tasPumpDesiredLeft") and
      hasSymbol("tasPumpEntryCount")
  end

  local anyPumpSymbol = false
  for _, s in ipairs(pumpSymbols) do
    if hasSymbol(s) then
      anyPumpSymbol = true
      break
    end
  end

  if b0 == 0xE9 then
    if hasAllPumpSymbols() then
      return true, nil
    end
    if not anyPumpSymbol then
      return false, "Kernel+4EF4 already hooked by another script"
    end

    -- Upgrade/repair in-session hook versions by restoring original bytes and reinstalling.
    writeBytes(entry, 0xE8, 0xE7, 0xFC, 0xFF, 0xFF) -- call HMG_Kernel.dll+4BE0
    cleanupSymbols(pumpSymbols)
    b0 = readBytes(entry, 1) or 0
    if b0 == 0xE9 then
      return false, "Kernel+4EF4 hook restore failed"
    end
  elseif anyPumpSymbol then
    cleanupSymbols(pumpSymbols)
  end

  local capOk, capErr = ensureWmThisCaptureHook()
  if not capOk then
    return false, "wm-this capture hook failed: " .. tostring(capErr)
  end

  local ok, err = runAA([[
alloc(tasPumpThreadCave, 1024)
alloc(tasPumpForceLeft, 4)
alloc(tasPumpPrevLeft, 4)
alloc(tasPumpMode, 4)
alloc(tasPumpStartFrame, 4)
alloc(tasPumpEndFrame, 4)
alloc(tasPumpReplayStorageAddr, 4)
alloc(tasPumpDesiredLeft, 4)
alloc(tasPumpEntryCount, 4)
registersymbol(tasPumpThreadCave)
registersymbol(tasPumpForceLeft)
registersymbol(tasPumpPrevLeft)
registersymbol(tasPumpMode)
registersymbol(tasPumpStartFrame)
registersymbol(tasPumpEndFrame)
registersymbol(tasPumpReplayStorageAddr)
registersymbol(tasPumpDesiredLeft)
registersymbol(tasPumpEntryCount)
label(tasPumpThreadDone)
label(tasPumpThreadComputeDone)
label(tasPumpThreadUseManualMode)
label(tasPumpThreadSendDown)
label(tasPumpThreadSendUp)
label(tasPumpThreadReturn)

tasPumpThreadCave:
  call HMG_Kernel.dll+4BE0
  push eax
  pushfd
  pushad
  inc dword ptr [tasPumpEntryCount]

  mov eax,[tasPumpMode]
  cmp eax,2
  jne tasPumpThreadUseManualMode
  xor eax,eax
  mov esi,[tasPumpReplayStorageAddr]
  test esi,esi
  je tasPumpThreadComputeDone
  mov esi,[esi]
  test esi,esi
  je tasPumpThreadComputeDone
  mov ecx,[esi+14]
  cmp ecx,[tasPumpStartFrame]
  jl tasPumpThreadComputeDone
  cmp ecx,[tasPumpEndFrame]
  jg tasPumpThreadComputeDone
  mov eax,1
  jmp tasPumpThreadComputeDone

tasPumpThreadUseManualMode:
  mov eax,[tasPumpForceLeft]

tasPumpThreadComputeDone:
  and eax,1
  mov [tasPumpDesiredLeft],eax
  mov edx,[tasPumpPrevLeft]
  cmp eax,edx
  je tasPumpThreadDone
  mov [tasPumpPrevLeft],eax
  cmp eax,0
  jne tasPumpThreadSendDown
  jmp tasPumpThreadSendUp

tasPumpThreadSendDown:
  mov ecx,[tasWmThisCapture]
  test ecx,ecx
  jne @f
  mov ecx,[Supreme_Game.dll+1D5450]
  test ecx,ecx
  je tasPumpThreadDone
  mov ecx,[ecx+530]
@@:
  test ecx,ecx
  je tasPumpThreadDone
  push 014B0001
  push 4B
  push 25
  call HMG_Cetsup_Win32.dll+3940
  jmp tasPumpThreadDone

tasPumpThreadSendUp:
  mov ecx,[tasWmThisCapture]
  test ecx,ecx
  jne @f
  mov ecx,[Supreme_Game.dll+1D5450]
  test ecx,ecx
  je tasPumpThreadDone
  mov ecx,[ecx+530]
@@:
  test ecx,ecx
  je tasPumpThreadDone
  push C14B0001
  push 4B
  push 25
  call HMG_Cetsup_Win32.dll+3980
  jmp tasPumpThreadDone

tasPumpThreadDone:
  popad
  popfd
  pop eax
tasPumpThreadReturn:
  jmp HMG_Kernel.dll+4EF9

HMG_Kernel.dll+4EF4:
  jmp tasPumpThreadCave
  ]])

  if not ok then
    return false, tostring(err)
  end

  local flag = safeGetAddress("tasPumpForceLeft")
  local prev = safeGetAddress("tasPumpPrevLeft")
  local mode = safeGetAddress("tasPumpMode")
  local startFrame = safeGetAddress("tasPumpStartFrame")
  local endFrame = safeGetAddress("tasPumpEndFrame")
  local replayStorageAddr = safeGetAddress("tasPumpReplayStorageAddr")
  local desired = safeGetAddress("tasPumpDesiredLeft")
  local entryCount = safeGetAddress("tasPumpEntryCount")
  if not flag or flag == 0 or not prev or prev == 0 or
     not mode or mode == 0 or
     not startFrame or startFrame == 0 or
     not endFrame or endFrame == 0 or
     not replayStorageAddr or replayStorageAddr == 0 or
     not desired or desired == 0 or
     not entryCount or entryCount == 0 then
    return false, "pump-thread hook installed but symbols unresolved"
  end

  writeInteger(flag, 0)
  writeInteger(prev, 0)
  writeInteger(mode, 0)
  writeInteger(startFrame, 0)
  writeInteger(endFrame, 0)
  writeInteger(replayStorageAddr, 0)
  writeInteger(desired, 0)
  writeInteger(entryCount, 0)
  return true, nil
end

local function getWmTraceAddresses()
  return {
    thisCapture = safeGetAddress("tasWmThisCapture"),
    replayStorageAddr = safeGetAddress("tasWmTraceReplayStorageAddr"),
    pos = safeGetAddress("tasWmTracePos"),
    frame = safeGetAddress("tasWmTraceFrame"),
    tick = safeGetAddress("tasWmTraceTick"),
    kind = safeGetAddress("tasWmTraceKind"),
    vk = safeGetAddress("tasWmTraceVk"),
    scan = safeGetAddress("tasWmTraceScan"),
    lp = safeGetAddress("tasWmTraceLp")
  }
end

local function hasWmTrace()
  local t = getWmTraceAddresses()
  return (t.thisCapture and t.thisCapture ~= 0) and
    (t.replayStorageAddr and t.replayStorageAddr ~= 0) and
    (t.pos and t.pos ~= 0) and
    (t.frame and t.frame ~= 0) and
    (t.tick and t.tick ~= 0) and
    (t.kind and t.kind ~= 0) and
    (t.vk and t.vk ~= 0) and
    (t.scan and t.scan ~= 0) and
    (t.lp and t.lp ~= 0)
end

ensureWmThisCaptureHook = function()
  local w32 = safeGetAddress("HMG_Cetsup_Win32.dll")
  if not w32 or w32 == 0 then return false, "HMG_Cetsup_Win32.dll not loaded" end

  local downEntry = w32 + 0x3940
  local upEntry = w32 + 0x3980
  local downHooked = (readBytes(downEntry, 1) or 0) == 0xE9
  local upHooked = (readBytes(upEntry, 1) or 0) == 0xE9

  local allSymbols = {
    "tasWmDownTraceCave",
    "tasWmUpTraceCave",
    "tasWmThisCapture",
    "tasWmTraceReplayStorageAddr",
    "tasWmTracePos",
    "tasWmTraceFrame",
    "tasWmTraceTick",
    "tasWmTraceKind",
    "tasWmTraceVk",
    "tasWmTraceScan",
    "tasWmTraceLp"
  }

  local anyOurSymbol = false
  for _, s in ipairs(allSymbols) do
    local a = safeGetAddress(s)
    if a and a ~= 0 then
      anyOurSymbol = true
      break
    end
  end

  if downHooked or upHooked then
    if downHooked and upHooked and hasWmTrace() then
      return true, nil
    end

    if anyOurSymbol then
      -- Upgrade/repair in-session hook versions by restoring original bytes and reinstalling.
      restoreWmHandlerOriginal(downEntry)
      restoreWmHandlerOriginal(upEntry)
      cleanupSymbols(allSymbols)
      downHooked = (readBytes(downEntry, 1) or 0) == 0xE9
      upHooked = (readBytes(upEntry, 1) or 0) == 0xE9
      if downHooked or upHooked then
        return false, "Win32+3940/3980 hook restore failed"
      end
    else
      local downCave = decodeNearJmpTarget(downEntry)
      local upCave = decodeNearJmpTarget(upEntry)
      if downHooked and upHooked and
         looksLikeStaleWmTraceCave(downCave) and
         looksLikeStaleWmTraceCave(upCave) then
        if not restoreWmHandlerOriginal(downEntry) or not restoreWmHandlerOriginal(upEntry) then
          return false, "Win32+3940/3980 stale tester hook restore failed"
        end
        downHooked = (readBytes(downEntry, 1) or 0) == 0xE9
        upHooked = (readBytes(upEntry, 1) or 0) == 0xE9
      else
        return false, "Win32+3940/3980 already hooked by another script"
      end
    end
  elseif anyOurSymbol then
    cleanupSymbols(allSymbols)
  end

  local ok, err = runAA(string.format([[
alloc(tasWmDownTraceCave, 512, HMG_Cetsup_Win32.dll+3940)
alloc(tasWmUpTraceCave, 512, HMG_Cetsup_Win32.dll+3980)
alloc(tasWmThisCapture, 4)
alloc(tasWmTraceReplayStorageAddr, 4)
alloc(tasWmTracePos, 4)
alloc(tasWmTraceFrame, %d)
alloc(tasWmTraceTick, %d)
alloc(tasWmTraceKind, %d)
alloc(tasWmTraceVk, %d)
alloc(tasWmTraceScan, %d)
alloc(tasWmTraceLp, %d)
registersymbol(tasWmDownTraceCave)
registersymbol(tasWmUpTraceCave)
registersymbol(tasWmThisCapture)
registersymbol(tasWmTraceReplayStorageAddr)
registersymbol(tasWmTracePos)
registersymbol(tasWmTraceFrame)
registersymbol(tasWmTraceTick)
registersymbol(tasWmTraceKind)
registersymbol(tasWmTraceVk)
registersymbol(tasWmTraceScan)
registersymbol(tasWmTraceLp)
label(tasWmDownStoreFrame)
label(tasWmDownNoReplay)
label(tasWmUpStoreFrame)
label(tasWmUpNoReplay)

tasWmDownTraceCave:
  mov [tasWmThisCapture], ecx
  pushfd
  pushad
  mov edx,[tasWmTracePos]
  and edx,%X
  mov ebx,[tasWmTraceReplayStorageAddr]
  test ebx,ebx
  je tasWmDownNoReplay
  mov ebx,[ebx]
  test ebx,ebx
  je tasWmDownNoReplay
  mov ebx,[ebx+14]
  jmp tasWmDownStoreFrame
tasWmDownNoReplay:
  movzx ebx,word ptr [Supreme_Game.dll+1D5334]
tasWmDownStoreFrame:
  mov [tasWmTraceFrame+edx*4],ebx
  movzx ebx,word ptr [Supreme_Game.dll+1D5334]
  mov [tasWmTraceTick+edx*4],ebx
  mov dword ptr [tasWmTraceKind+edx*4],1
  mov eax,[esp+40]
  mov [tasWmTraceVk+edx*4],eax
  mov eax,[esp+44]
  mov [tasWmTraceScan+edx*4],eax
  mov eax,[esp+48]
  mov [tasWmTraceLp+edx*4],eax
  inc dword ptr [tasWmTracePos]
  popad
  popfd
  sub esp,08
  push esi
  mov esi,ecx
  jmp HMG_Cetsup_Win32.dll+3946

tasWmUpTraceCave:
  mov [tasWmThisCapture], ecx
  pushfd
  pushad
  mov edx,[tasWmTracePos]
  and edx,%X
  mov ebx,[tasWmTraceReplayStorageAddr]
  test ebx,ebx
  je tasWmUpNoReplay
  mov ebx,[ebx]
  test ebx,ebx
  je tasWmUpNoReplay
  mov ebx,[ebx+14]
  jmp tasWmUpStoreFrame
tasWmUpNoReplay:
  movzx ebx,word ptr [Supreme_Game.dll+1D5334]
tasWmUpStoreFrame:
  mov [tasWmTraceFrame+edx*4],ebx
  movzx ebx,word ptr [Supreme_Game.dll+1D5334]
  mov [tasWmTraceTick+edx*4],ebx
  mov dword ptr [tasWmTraceKind+edx*4],2
  mov eax,[esp+40]
  mov [tasWmTraceVk+edx*4],eax
  mov eax,[esp+44]
  mov [tasWmTraceScan+edx*4],eax
  mov eax,[esp+48]
  mov [tasWmTraceLp+edx*4],eax
  inc dword ptr [tasWmTracePos]
  popad
  popfd
  sub esp,08
  push esi
  mov esi,ecx
  jmp HMG_Cetsup_Win32.dll+3986

HMG_Cetsup_Win32.dll+3940:
  jmp tasWmDownTraceCave
  nop

HMG_Cetsup_Win32.dll+3980:
  jmp tasWmUpTraceCave
  nop
  ]], WM_TRACE_SLOTS * 4, WM_TRACE_SLOTS * 4, WM_TRACE_SLOTS * 4, WM_TRACE_SLOTS * 4,
      WM_TRACE_SLOTS * 4, WM_TRACE_SLOTS * 4, WM_TRACE_SLOTS - 1, WM_TRACE_SLOTS - 1))
  if not ok then
    return false, tostring(err)
  end

  local t = getWmTraceAddresses()
  if not hasWmTrace() then
    return false, "WM trace hook installed but symbols unresolved"
  end
  writeInteger(t.thisCapture, 0)
  writeInteger(t.replayStorageAddr, 0)
  writeInteger(t.pos, 0)
  for i = 0, WM_TRACE_SLOTS - 1 do
    writeInteger(t.frame + i * 4, 0)
    writeInteger(t.tick + i * 4, 0)
    writeInteger(t.kind + i * 4, -1)
    writeInteger(t.vk + i * 4, 0)
    writeInteger(t.scan + i * 4, 0)
    writeInteger(t.lp + i * 4, 0)
  end
  return true, nil
end

local function resetWmTrace()
  local ok, err = ensureWmThisCaptureHook()
  if not ok then return false, err end
  local t = getWmTraceAddresses()
  if not hasWmTrace() then
    return false, "WM trace symbols unavailable"
  end

  local replayStorageAddr, replayStorageSource = resolveReplayStorageAddress()
  writeInteger(t.replayStorageAddr, replayStorageAddr or 0)
  lastWmTraceFrameSource = tostring(replayStorageSource or "none")

  writeInteger(t.pos, 0)
  for i = 0, WM_TRACE_SLOTS - 1 do
    writeInteger(t.frame + i * 4, 0)
    writeInteger(t.tick + i * 4, 0)
    writeInteger(t.kind + i * 4, -1)
    writeInteger(t.vk + i * 4, 0)
    writeInteger(t.scan + i * 4, 0)
    writeInteger(t.lp + i * 4, 0)
  end
  return true, nil
end

local function getWmTrace(limit, startFrame, endFrame, kind)
  local ok, err = ensureWmThisCaptureHook()
  if not ok then return nil, err end
  local t = getWmTraceAddresses()
  if not hasWmTrace() then
    return nil, "WM trace symbols unavailable"
  end

  local total = readInteger(t.pos) or 0
  local n = limit or total
  if n > total then n = total end
  if n > WM_TRACE_SLOTS then n = WM_TRACE_SLOTS end
  if n < 0 then n = 0 end
  local startSeq = total - n
  if startSeq < 0 then startSeq = 0 end

  local useRange = (type(startFrame) == "number" and type(endFrame) == "number")
  local filterKind = nil
  if type(kind) == "number" then
    filterKind = (kind ~= 0) and 1 or 0
  end

  local out = {
    total = total,
    frameSource = lastWmTraceFrameSource,
    items = {}
  }

  for seq = startSeq, total - 1 do
    local idx = seq % WM_TRACE_SLOTS
    local fr = readInteger(t.frame + idx * 4) or 0
    local kd = readInteger(t.kind + idx * 4) or -1
    if ((not useRange) or (fr >= startFrame and fr <= endFrame)) and
       (filterKind == nil or kd == filterKind) then
      out.items[#out.items + 1] = {
        seq = seq,
        idx = idx,
        frame = fr,
        tick = readInteger(t.tick + idx * 4) or 0,
        kind = kd,
        vk = readInteger(t.vk + idx * 4) or 0,
        scan = readInteger(t.scan + idx * 4) or 0,
        lParam = readInteger(t.lp + idx * 4) or 0
      }
    end
  end
  return out, nil
end

ensureWinMsgHook = function()
  local w32 = safeGetAddress("HMG_Cetsup_Win32.dll")
  if not w32 or w32 == 0 then return false, "HMG_Cetsup_Win32.dll not loaded" end

  local entry = w32 + 0x1830
  local b0 = readBytes(entry, 1) or 0
  local cap = resolveTasMsgCapAddr()

  if b0 == 0xE9 then
    if cap and cap ~= 0 then
      return true, nil
    end
    local derived = resolveTasMsgCapAddrFromHookEntry(entry)
    if derived ~= 0 then
      externalTasMsgCapAddr = derived
      return true, nil
    end
    return false, "Win32+1830 already hooked by another script"
  end

  if cap and cap ~= 0 then
    cleanupSymbols({ "tasMsgCapCave", "tasMsgCap" })
  end

  local ok, err = runAA([[
alloc(tasMsgCapCave, 512, HMG_Cetsup_Win32.dll+1830)
alloc(tasMsgCap, 64)
registersymbol(tasMsgCapCave)
registersymbol(tasMsgCap)

HMG_Cetsup_Win32.dll+1830:
  jmp tasMsgCapCave
  nop
  nop
  nop
  nop

tasMsgCapCave:
  mov [tasMsgCap],ecx
  mov eax,[esp+04]
  mov [tasMsgCap+04],eax
  mov eax,[esp+08]
  mov [tasMsgCap+08],eax
  mov eax,[esp+0C]
  mov [tasMsgCap+0C],eax
  mov eax,[esp+10]
  mov [tasMsgCap+10],eax
  mov eax,[esp+14]
  mov [tasMsgCap+14],eax
  mov eax,[esp+18]
  mov [tasMsgCap+18],eax

  push esi
  mov esi,ecx
  mov ecx,[esp+08]
  xor al,al
  jmp HMG_Cetsup_Win32.dll+1839
  ]])
  if not ok then
    return false, tostring(err)
  end

  cap = resolveTasMsgCapAddr()
  if not cap or cap == 0 then
    return false, "tasMsgCap unresolved"
  end
  for i = 0, 0x1C, 4 do
    writeInteger(cap + i, 0)
  end
  return true, nil
end

local function ensureDispatchTraceHook()
  local w32 = safeGetAddress("HMG_Cetsup_Win32.dll")
  if not w32 or w32 == 0 then return false, "HMG_Cetsup_Win32.dll not loaded" end

  local entry = w32 + 0x3B5B
  local b0 = readBytes(entry, 1) or 0
  local pos = safeGetAddress("tasDispTracePos")
  local fr = safeGetAddress("tasDispTraceFrame")
  local tk = safeGetAddress("tasDispTraceTick")
  local storage = safeGetAddress("tasDispReplayStorageAddr")
  local l = safeGetAddress("tasDispTraceListener")
  local f = safeGetAddress("tasDispTraceFn")
  local a0 = safeGetAddress("tasDispTraceArg0")
  local a1 = safeGetAddress("tasDispTraceArg1")
  local a2 = safeGetAddress("tasDispTraceArg2")
  local a3 = safeGetAddress("tasDispTraceArg3")

  local allNewPresent = (pos and pos ~= 0) and (fr and fr ~= 0) and (tk and tk ~= 0) and
    (storage and storage ~= 0) and (l and l ~= 0) and (f and f ~= 0) and
    (a0 and a0 ~= 0) and (a1 and a1 ~= 0) and (a2 and a2 ~= 0) and (a3 and a3 ~= 0)
  local legacyPresent = (pos and pos ~= 0) and (l and l ~= 0) and (f and f ~= 0) and
    (a0 and a0 ~= 0) and (a1 and a1 ~= 0) and (a2 and a2 ~= 0) and (a3 and a3 ~= 0)

  if b0 == 0xE9 then
    if allNewPresent then
      return true, nil
    end

    -- Upgrade path for legacy in-session hook versions that don't expose frame symbols.
    if legacyPresent then
      writeBytes(entry, 0x8B, 0x0E, 0x8B, 0x01, 0x8D, 0x54, 0x24, 0x20)
      cleanupSymbols({
        "tasDispTraceCave",
        "tasDispReplayStorageAddr",
        "tasDispTracePos",
        "tasDispTraceFrame",
        "tasDispTraceTick",
        "tasDispTraceListener",
        "tasDispTraceFn",
        "tasDispTraceArg0",
        "tasDispTraceArg1",
        "tasDispTraceArg2",
        "tasDispTraceArg3"
      })
      b0 = readBytes(entry, 1) or 0
      if b0 ~= 0x8B then
        return false, "Win32+3B5B legacy hook present but restore failed"
      end
      pos = nil
    else
      return false, "Win32+3B5B already hooked by another script"
    end
  end
  if pos and pos ~= 0 then
    cleanupSymbols({
      "tasDispTraceCave",
      "tasDispReplayStorageAddr",
      "tasDispTracePos",
      "tasDispTraceFrame",
      "tasDispTraceTick",
      "tasDispTraceListener",
      "tasDispTraceFn",
      "tasDispTraceArg0",
      "tasDispTraceArg1",
      "tasDispTraceArg2",
      "tasDispTraceArg3"
    })
  end

  local ok, err = runAA([[
alloc(tasDispTraceCave, 1024, HMG_Cetsup_Win32.dll+3B5B)
alloc(tasDispReplayStorageAddr, 4)
alloc(tasDispTracePos, 4)
alloc(tasDispTraceFrame, 4096)
alloc(tasDispTraceTick, 4096)
alloc(tasDispTraceListener, 4096)
alloc(tasDispTraceFn, 4096)
alloc(tasDispTraceArg0, 4096)
alloc(tasDispTraceArg1, 4096)
alloc(tasDispTraceArg2, 4096)
alloc(tasDispTraceArg3, 4096)
registersymbol(tasDispTraceCave)
registersymbol(tasDispReplayStorageAddr)
registersymbol(tasDispTracePos)
registersymbol(tasDispTraceFrame)
registersymbol(tasDispTraceTick)
registersymbol(tasDispTraceListener)
registersymbol(tasDispTraceFn)
registersymbol(tasDispTraceArg0)
registersymbol(tasDispTraceArg1)
registersymbol(tasDispTraceArg2)
registersymbol(tasDispTraceArg3)
label(tasDispTraceStoreFrame)

tasDispTraceCave:
  mov ecx,[esi]
  mov eax,[ecx]

  pushfd
  pushad
  mov edx,[tasDispTracePos]
  and edx,3FF
  mov ebx,[tasDispReplayStorageAddr]
  test ebx,ebx
  je @f
  mov ebx,[ebx]
  test ebx,ebx
  je @f
  mov ebx,[ebx+14]
  jmp tasDispTraceStoreFrame
@@:
  movzx ebx,word ptr [Supreme_Game.dll+1D5334]
tasDispTraceStoreFrame:
  mov [tasDispTraceFrame+edx*4],ebx
  movzx ebx,word ptr [Supreme_Game.dll+1D5334]
  mov [tasDispTraceTick+edx*4],ebx
  mov [tasDispTraceListener+edx*4],ecx
  mov ebx,[eax+04]
  mov [tasDispTraceFn+edx*4],ebx
  mov ebx,[esp+44]
  mov [tasDispTraceArg0+edx*4],ebx
  mov ebx,[esp+48]
  mov [tasDispTraceArg1+edx*4],ebx
  mov ebx,[esp+4C]
  mov [tasDispTraceArg2+edx*4],ebx
  mov ebx,[esp+50]
  mov [tasDispTraceArg3+edx*4],ebx
  inc dword ptr [tasDispTracePos]
  popad
  popfd

  lea edx,[esp+24]
  push edx
  lea edx,[esp+20]
  call dword ptr [eax+04]
  jmp HMG_Cetsup_Win32.dll+3B6B

HMG_Cetsup_Win32.dll+3B5B:
  jmp tasDispTraceCave
  nop
  nop
  nop
  ]])

  if not ok then
    return false, tostring(err)
  end

  pos = safeGetAddress("tasDispTracePos")
  if not pos or pos == 0 then
    return false, "dispatch trace hook installed but tasDispTracePos missing"
  end

  writeInteger(pos, 0)
  local l = safeGetAddress("tasDispTraceListener")
  local f = safeGetAddress("tasDispTraceFn")
  local storage = safeGetAddress("tasDispReplayStorageAddr")
  local fr = safeGetAddress("tasDispTraceFrame")
  local tk = safeGetAddress("tasDispTraceTick")
  local a0 = safeGetAddress("tasDispTraceArg0")
  local a1 = safeGetAddress("tasDispTraceArg1")
  local a2 = safeGetAddress("tasDispTraceArg2")
  local a3 = safeGetAddress("tasDispTraceArg3")
  if storage and storage ~= 0 then
    writeInteger(storage, 0)
  end
  if l and f and fr and tk and a0 and a1 and a2 and a3 and
     l ~= 0 and f ~= 0 and fr ~= 0 and tk ~= 0 and
     a0 ~= 0 and a1 ~= 0 and a2 ~= 0 and a3 ~= 0 then
    for i = 0, DISPATCH_TRACE_SLOTS - 1 do
      writeInteger(fr + i * 4, 0)
      writeInteger(tk + i * 4, 0)
      writeInteger(l + i * 4, 0)
      writeInteger(f + i * 4, 0)
      writeInteger(a0 + i * 4, 0)
      writeInteger(a1 + i * 4, 0)
      writeInteger(a2 + i * 4, 0)
      writeInteger(a3 + i * 4, 0)
    end
  end
  return true, nil
end

local function ensureRawStateHook()
  local w32 = safeGetAddress("HMG_Cetsup_Win32.dll")
  if not w32 or w32 == 0 then return false, "HMG_Cetsup_Win32.dll not loaded" end

  local entry = w32 + 0x38D0
  local b0 = readBytes(entry, 1) or 0
  local cc = safeGetAddress("tasRawCallCounts")
  local rawSymbols = {
    "tasRawStateCave",
    "tasRawCallCounts",
    "tasRawTraceKey",
    "tasRawCallerAddr",
    "tasRawCallerCount",
    "tasRawForceKey",
    "tasRawForceValue",
    "tasRawForceCaller",
    "tasRawFrameMode",
    "tasRawFrameKey",
    "tasRawFrameStart",
    "tasRawFrameEnd",
    "tasRawReplayStorageAddr",
    "tasRawFrameTracePos",
    "tasRawFrameTraceLastFrame",
    "tasRawFrameTraceFrame",
    "tasRawFrameTraceX",
    "tasRawFrameTraceY",
    "tasRawFrameTraceZ",
    "tasRawFrameTraceGame",
    "tasRawFrameTraceVk",
    "tasRawWmMode",
    "tasRawWmMask",
    "tasRawWmBurstMask",
    "tasRawWmBurstFrames",
    "tasRawWmStart",
    "tasRawWmEnd",
    "tasRawWmPrev",
    "tasRawWmDesired",
    "tasRawWmInCall",
    "tasRawWmEntryCount",
    "tasRawWmMsgCap",
    "tasRawWmPath",
    "tasRawWmThis",
    "tasRawWmArg4",
    "tasRawWmArg5",
    "tasRawRetAddrLast"
  }

  if b0 == 0xE9 then
    if cc and cc ~= 0 then
      local trpExisting = safeGetAddress("tasRawFrameTracePos")
      local trfExisting = safeGetAddress("tasRawFrameTraceFrame")
      local wmmExisting = safeGetAddress("tasRawWmMode")
      local wmkExisting = safeGetAddress("tasRawWmMask")
      local wmbExisting = safeGetAddress("tasRawWmBurstMask")
      local wmfExisting = safeGetAddress("tasRawWmBurstFrames")
      local wmsExisting = safeGetAddress("tasRawWmStart")
      local wmeExisting = safeGetAddress("tasRawWmEnd")
      local wmpExisting = safeGetAddress("tasRawWmPrev")
      local wmdExisting = safeGetAddress("tasRawWmDesired")
      local wmiExisting = safeGetAddress("tasRawWmInCall")
      local wmcExisting = safeGetAddress("tasRawWmEntryCount")
      local wmcCapExisting = safeGetAddress("tasRawWmMsgCap")
      local wmpathExisting = safeGetAddress("tasRawWmPath")
      local wmthisExisting = safeGetAddress("tasRawWmThis")
      local wmarg4Existing = safeGetAddress("tasRawWmArg4")
      local wmarg5Existing = safeGetAddress("tasRawWmArg5")
      if trpExisting and trpExisting ~= 0 and trfExisting and trfExisting ~= 0 and
         wmmExisting and wmmExisting ~= 0 and
         wmkExisting and wmkExisting ~= 0 and
         wmbExisting and wmbExisting ~= 0 and
         wmfExisting and wmfExisting ~= 0 and
         wmsExisting and wmsExisting ~= 0 and
         wmeExisting and wmeExisting ~= 0 and
         wmpExisting and wmpExisting ~= 0 and
         wmdExisting and wmdExisting ~= 0 and
         wmiExisting and wmiExisting ~= 0 and
         wmcExisting and wmcExisting ~= 0 and
         wmcCapExisting and wmcCapExisting ~= 0 and
         wmpathExisting and wmpathExisting ~= 0 and
         wmthisExisting and wmthisExisting ~= 0 and
         wmarg4Existing and wmarg4Existing ~= 0 and
         wmarg5Existing and wmarg5Existing ~= 0 then
        return true, nil
      end
      -- Safe upgrade path: restore original bytes first so we don't leave
      -- a live jump targeting deallocated memory.
      restoreRawStateOriginal(entry)
      cleanupSymbols(rawSymbols)
      b0 = readBytes(entry, 1) or 0
      if b0 == 0xE9 then
        return false, "Win32+38D0 hook restore failed"
      end
    else
      local cave = decodeNearJmpTarget(entry)
      if cave and looksLikeStaleRawStateCave(cave) then
        if not restoreRawStateOriginal(entry) then
          return false, "Win32+38D0 stale tester hook restore failed"
        end
        b0 = readBytes(entry, 1) or 0
      else
        return false, "Win32+38D0 already hooked by another script"
      end
    end
  elseif cc and cc ~= 0 then
    cleanupSymbols(rawSymbols)
  end

  local ok, err = runAA([[
alloc(tasRawStateCave, 8192, HMG_Cetsup_Win32.dll+38D0)
alloc(tasRawCallCounts, 1024)
alloc(tasRawTraceKey, 4)
alloc(tasRawCallerAddr, 512)
alloc(tasRawCallerCount, 512)
alloc(tasRawForceKey, 4)
alloc(tasRawForceValue, 4)
alloc(tasRawForceCaller, 4)
alloc(tasRawFrameMode, 4)
alloc(tasRawFrameKey, 4)
alloc(tasRawFrameStart, 4)
alloc(tasRawFrameEnd, 4)
alloc(tasRawReplayStorageAddr, 4)
alloc(tasRawFrameTracePos, 4)
alloc(tasRawFrameTraceLastFrame, 4)
alloc(tasRawFrameTraceFrame, 32768)
alloc(tasRawFrameTraceX, 32768)
alloc(tasRawFrameTraceY, 32768)
alloc(tasRawFrameTraceZ, 32768)
alloc(tasRawFrameTraceGame, 32768)
alloc(tasRawFrameTraceVk, 32768)
alloc(tasRawWmMode, 4)
alloc(tasRawWmMask, 4)
alloc(tasRawWmBurstMask, 4)
alloc(tasRawWmBurstFrames, 4)
alloc(tasRawWmStart, 4)
alloc(tasRawWmEnd, 4)
alloc(tasRawWmPrev, 4)
alloc(tasRawWmDesired, 4)
alloc(tasRawWmInCall, 4)
alloc(tasRawWmEntryCount, 4)
alloc(tasRawWmMsgCap, 4)
alloc(tasRawWmPath, 4)
alloc(tasRawWmThis, 4)
alloc(tasRawWmArg4, 4)
alloc(tasRawWmArg5, 4)
alloc(tasRawRetAddrLast, 4)
registersymbol(tasRawStateCave)
registersymbol(tasRawCallCounts)
registersymbol(tasRawTraceKey)
registersymbol(tasRawCallerAddr)
registersymbol(tasRawCallerCount)
registersymbol(tasRawForceKey)
registersymbol(tasRawForceValue)
registersymbol(tasRawForceCaller)
registersymbol(tasRawFrameMode)
registersymbol(tasRawFrameKey)
registersymbol(tasRawFrameStart)
registersymbol(tasRawFrameEnd)
registersymbol(tasRawReplayStorageAddr)
registersymbol(tasRawFrameTracePos)
registersymbol(tasRawFrameTraceLastFrame)
registersymbol(tasRawFrameTraceFrame)
registersymbol(tasRawFrameTraceX)
registersymbol(tasRawFrameTraceY)
registersymbol(tasRawFrameTraceZ)
registersymbol(tasRawFrameTraceGame)
registersymbol(tasRawFrameTraceVk)
registersymbol(tasRawWmMode)
registersymbol(tasRawWmMask)
registersymbol(tasRawWmBurstMask)
registersymbol(tasRawWmBurstFrames)
registersymbol(tasRawWmStart)
registersymbol(tasRawWmEnd)
registersymbol(tasRawWmPrev)
registersymbol(tasRawWmDesired)
registersymbol(tasRawWmInCall)
registersymbol(tasRawWmEntryCount)
registersymbol(tasRawWmMsgCap)
registersymbol(tasRawWmPath)
registersymbol(tasRawWmThis)
registersymbol(tasRawWmArg4)
registersymbol(tasRawWmArg5)
registersymbol(tasRawRetAddrLast)
label(tasRawStateOriginal)
label(tasRawSkipCaller)
label(tasRawSkipFrameTrace)
label(tasRawTraceNoPlayer)
label(tasRawTracePlayerDone)
label(tasRawTraceNoInput)
label(tasRawTraceInputDone)
label(tasRawCallerLoop)
label(tasRawCallerNext)
label(tasRawCallerUseEmpty)
label(tasRawCheckForce)
label(tasRawCheckFrameWindow)
label(tasRawFrameReturnZero)
label(tasRawReturnForced)
label(tasRawWmModeDone)
label(tasRawWmDesiredReady)
label(tasRawWmAfterCall)
label(tasRawWmNoCommit)
label(tasRawWmCallFull)
label(tasRawWmCallDirect)
label(tasRawWmFullArgsReady)
label(tasRawWmFullLeftWasUp)
label(tasRawWmFullLeftDone)
label(tasRawWmFullRightWasUp)
label(tasRawWmFullRightDone)
label(tasRawWmFullUpWasUp)
label(tasRawWmFullUpDone)
label(tasRawWmFullDownWasUp)
label(tasRawWmFullDownDone)
label(tasRawWmFullJumpWasUp)
label(tasRawWmFullJumpDone)
label(tasRawWmFullShiftWasUp)
label(tasRawWmFullShiftDone)
label(tasRawWmDirectLeftWasUp)
label(tasRawWmDirectLeftDone)
label(tasRawWmDirectRightWasUp)
label(tasRawWmDirectRightDone)
label(tasRawWmDirectUpWasUp)
label(tasRawWmDirectUpDone)
label(tasRawWmDirectDownWasUp)
label(tasRawWmDirectDownDone)
label(tasRawWmDirectJumpWasUp)
label(tasRawWmDirectJumpDone)
label(tasRawWmDirectShiftWasUp)
label(tasRawWmDirectShiftDone)

tasRawStateCave:
  mov eax,[esp]
  mov [tasRawRetAddrLast],eax

  pushad
  mov ecx,edx
  and ecx,FF
  inc dword ptr [tasRawCallCounts+ecx*4]

  cmp edx,3A
  jne tasRawSkipFrameTrace
  mov esi,[tasRawReplayStorageAddr]
  test esi,esi
  je tasRawSkipFrameTrace
  mov esi,[esi]
  test esi,esi
  je tasRawSkipFrameTrace
  mov eax,[esi+14]
  cmp eax,[tasRawFrameTraceLastFrame]
  je tasRawSkipFrameTrace
  mov [tasRawFrameTraceLastFrame],eax

  cmp dword ptr [tasRawWmMode],0
  je tasRawWmModeDone
  cmp dword ptr [tasRawWmInCall],0
  jne tasRawWmModeDone
  xor ebx,ebx
  cmp eax,[tasRawWmStart]
  jl tasRawWmDesiredReady
  cmp eax,[tasRawWmEnd]
  jg tasRawWmDesiredReady
  mov ebx,[tasRawWmMask]
  and ebx,3F
  mov ecx,[tasRawWmBurstFrames]
  test ecx,ecx
  jle tasRawWmDesiredReady
  mov edx,[tasRawWmStart]
  add edx,ecx
  dec edx
  cmp eax,edx
  jg tasRawWmDesiredReady
  mov ecx,[tasRawWmBurstMask]
  and ecx,3F
  or ebx,ecx
tasRawWmDesiredReady:
  mov [tasRawWmDesired],ebx
  mov edi,[tasRawWmPrev]
  cmp ebx,edi
  je tasRawWmModeDone
  mov dword ptr [tasRawWmInCall],1
  inc dword ptr [tasRawWmEntryCount]
  mov dword ptr [tasRawWmPath],0
  push eax
  cmp dword ptr [tasRawWmMode],2
  jne tasRawWmCallDirect
  mov esi,[tasRawWmMsgCap]
  test esi,esi
  je tasRawWmCallDirect
  mov ecx,[esi]
  test ecx,ecx
  je tasRawWmCallDirect
  mov [tasRawWmThis],ecx
  mov ecx,[esi+10]
  mov [tasRawWmArg4],ecx
  mov ecx,[esi+14]
  test ecx,ecx
  jne tasRawWmFullArgsReady
  mov ecx,0B
tasRawWmFullArgsReady:
  mov [tasRawWmArg5],ecx
tasRawWmCallFull:
  test edi,01
  jz tasRawWmFullLeftWasUp
  test ebx,01
  jnz tasRawWmFullLeftDone
  mov ecx,[tasRawWmThis]
  mov eax,[tasRawWmArg4]
  mov edx,[tasRawWmArg5]
  push edx
  push eax
  push C14B0001
  push 25
  push 101
  call HMG_Cetsup_Win32.dll+1830
  mov dword ptr [tasRawWmPath],3
  jmp tasRawWmFullLeftDone
tasRawWmFullLeftWasUp:
  test ebx,01
  jz tasRawWmFullLeftDone
  mov ecx,[tasRawWmThis]
  mov eax,[tasRawWmArg4]
  mov edx,[tasRawWmArg5]
  push edx
  push eax
  push 014B0001
  push 25
  push 100
  call HMG_Cetsup_Win32.dll+1830
  mov dword ptr [tasRawWmPath],2
tasRawWmFullLeftDone:
  test edi,02
  jz tasRawWmFullRightWasUp
  test ebx,02
  jnz tasRawWmFullRightDone
  mov ecx,[tasRawWmThis]
  mov eax,[tasRawWmArg4]
  mov edx,[tasRawWmArg5]
  push edx
  push eax
  push C14D0001
  push 27
  push 101
  call HMG_Cetsup_Win32.dll+1830
  mov dword ptr [tasRawWmPath],3
  jmp tasRawWmFullRightDone
tasRawWmFullRightWasUp:
  test ebx,02
  jz tasRawWmFullRightDone
  mov ecx,[tasRawWmThis]
  mov eax,[tasRawWmArg4]
  mov edx,[tasRawWmArg5]
  push edx
  push eax
  push 014D0001
  push 27
  push 100
  call HMG_Cetsup_Win32.dll+1830
  mov dword ptr [tasRawWmPath],2
tasRawWmFullRightDone:
  test edi,04
  jz tasRawWmFullUpWasUp
  test ebx,04
  jnz tasRawWmFullUpDone
  mov ecx,[tasRawWmThis]
  mov eax,[tasRawWmArg4]
  mov edx,[tasRawWmArg5]
  push edx
  push eax
  push C1480001
  push 26
  push 101
  call HMG_Cetsup_Win32.dll+1830
  mov dword ptr [tasRawWmPath],3
  jmp tasRawWmFullUpDone
tasRawWmFullUpWasUp:
  test ebx,04
  jz tasRawWmFullUpDone
  mov ecx,[tasRawWmThis]
  mov eax,[tasRawWmArg4]
  mov edx,[tasRawWmArg5]
  push edx
  push eax
  push 01480001
  push 26
  push 100
  call HMG_Cetsup_Win32.dll+1830
  mov dword ptr [tasRawWmPath],2
tasRawWmFullUpDone:
  test edi,08
  jz tasRawWmFullDownWasUp
  test ebx,08
  jnz tasRawWmFullDownDone
  mov ecx,[tasRawWmThis]
  mov eax,[tasRawWmArg4]
  mov edx,[tasRawWmArg5]
  push edx
  push eax
  push C1500001
  push 28
  push 101
  call HMG_Cetsup_Win32.dll+1830
  mov dword ptr [tasRawWmPath],3
  jmp tasRawWmFullDownDone
tasRawWmFullDownWasUp:
  test ebx,08
  jz tasRawWmFullDownDone
  mov ecx,[tasRawWmThis]
  mov eax,[tasRawWmArg4]
  mov edx,[tasRawWmArg5]
  push edx
  push eax
  push 01500001
  push 28
  push 100
  call HMG_Cetsup_Win32.dll+1830
  mov dword ptr [tasRawWmPath],2
tasRawWmFullDownDone:
  test edi,10
  jz tasRawWmFullJumpWasUp
  test ebx,10
  jnz tasRawWmFullJumpDone
  mov ecx,[tasRawWmThis]
  mov eax,[tasRawWmArg4]
  mov edx,[tasRawWmArg5]
  push edx
  push eax
  push C01D0001
  push A2
  push 101
  call HMG_Cetsup_Win32.dll+1830
  mov dword ptr [tasRawWmPath],3
  jmp tasRawWmFullJumpDone
tasRawWmFullJumpWasUp:
  test ebx,10
  jz tasRawWmFullJumpDone
  mov ecx,[tasRawWmThis]
  mov eax,[tasRawWmArg4]
  mov edx,[tasRawWmArg5]
  push edx
  push eax
  push 001D0001
  push A2
  push 100
  call HMG_Cetsup_Win32.dll+1830
  mov dword ptr [tasRawWmPath],2
tasRawWmFullJumpDone:
  test edi,20
  jz tasRawWmFullShiftWasUp
  test ebx,20
  jnz tasRawWmFullShiftDone
  mov ecx,[tasRawWmThis]
  mov eax,[tasRawWmArg4]
  mov edx,[tasRawWmArg5]
  push edx
  push eax
  push C02A0001
  push 10
  push 101
  call HMG_Cetsup_Win32.dll+1830
  mov dword ptr [tasRawWmPath],3
  jmp tasRawWmFullShiftDone
tasRawWmFullShiftWasUp:
  test ebx,20
  jz tasRawWmFullShiftDone
  mov ecx,[tasRawWmThis]
  mov eax,[tasRawWmArg4]
  mov edx,[tasRawWmArg5]
  push edx
  push eax
  push 002A0001
  push 10
  push 100
  call HMG_Cetsup_Win32.dll+1830
  mov dword ptr [tasRawWmPath],2
tasRawWmFullShiftDone:
  jmp tasRawWmAfterCall
tasRawWmCallDirect:
  mov esi,[Supreme_Game.dll+1D5450]
  test esi,esi
  je tasRawWmAfterCall
  mov esi,[esi+530]
  test esi,esi
  je tasRawWmAfterCall
  test edi,01
  jz tasRawWmDirectLeftWasUp
  test ebx,01
  jnz tasRawWmDirectLeftDone
  mov ecx,esi
  push C14B0001
  push 4B
  push 25
  call HMG_Cetsup_Win32.dll+3980
  mov dword ptr [tasRawWmPath],1
  jmp tasRawWmDirectLeftDone
tasRawWmDirectLeftWasUp:
  test ebx,01
  jz tasRawWmDirectLeftDone
  mov ecx,esi
  push 014B0001
  push 4B
  push 25
  call HMG_Cetsup_Win32.dll+3940
  mov dword ptr [tasRawWmPath],1
tasRawWmDirectLeftDone:
  test edi,02
  jz tasRawWmDirectRightWasUp
  test ebx,02
  jnz tasRawWmDirectRightDone
  mov ecx,esi
  push C14D0001
  push 4D
  push 27
  call HMG_Cetsup_Win32.dll+3980
  mov dword ptr [tasRawWmPath],1
  jmp tasRawWmDirectRightDone
tasRawWmDirectRightWasUp:
  test ebx,02
  jz tasRawWmDirectRightDone
  mov ecx,esi
  push 014D0001
  push 4D
  push 27
  call HMG_Cetsup_Win32.dll+3940
  mov dword ptr [tasRawWmPath],1
tasRawWmDirectRightDone:
  test edi,04
  jz tasRawWmDirectUpWasUp
  test ebx,04
  jnz tasRawWmDirectUpDone
  mov ecx,esi
  push C1480001
  push 48
  push 26
  call HMG_Cetsup_Win32.dll+3980
  mov dword ptr [tasRawWmPath],1
  jmp tasRawWmDirectUpDone
tasRawWmDirectUpWasUp:
  test ebx,04
  jz tasRawWmDirectUpDone
  mov ecx,esi
  push 01480001
  push 48
  push 26
  call HMG_Cetsup_Win32.dll+3940
  mov dword ptr [tasRawWmPath],1
tasRawWmDirectUpDone:
  test edi,08
  jz tasRawWmDirectDownWasUp
  test ebx,08
  jnz tasRawWmDirectDownDone
  mov ecx,esi
  push C1500001
  push 50
  push 28
  call HMG_Cetsup_Win32.dll+3980
  mov dword ptr [tasRawWmPath],1
  jmp tasRawWmDirectDownDone
tasRawWmDirectDownWasUp:
  test ebx,08
  jz tasRawWmDirectDownDone
  mov ecx,esi
  push 01500001
  push 50
  push 28
  call HMG_Cetsup_Win32.dll+3940
  mov dword ptr [tasRawWmPath],1
tasRawWmDirectDownDone:
  test edi,10
  jz tasRawWmDirectJumpWasUp
  test ebx,10
  jnz tasRawWmDirectJumpDone
  mov ecx,esi
  push C01D0001
  push 1D
  push A2
  call HMG_Cetsup_Win32.dll+3980
  mov dword ptr [tasRawWmPath],1
  jmp tasRawWmDirectJumpDone
tasRawWmDirectJumpWasUp:
  test ebx,10
  jz tasRawWmDirectJumpDone
  mov ecx,esi
  push 001D0001
  push 1D
  push A2
  call HMG_Cetsup_Win32.dll+3940
  mov dword ptr [tasRawWmPath],1
tasRawWmDirectJumpDone:
  test edi,20
  jz tasRawWmDirectShiftWasUp
  test ebx,20
  jnz tasRawWmDirectShiftDone
  mov ecx,esi
  push C02A0001
  push 2A
  push 10
  call HMG_Cetsup_Win32.dll+3980
  mov dword ptr [tasRawWmPath],1
  jmp tasRawWmDirectShiftDone
tasRawWmDirectShiftWasUp:
  test ebx,20
  jz tasRawWmDirectShiftDone
  mov ecx,esi
  push 002A0001
  push 2A
  push 10
  call HMG_Cetsup_Win32.dll+3940
  mov dword ptr [tasRawWmPath],1
tasRawWmDirectShiftDone:
tasRawWmAfterCall:
  cmp dword ptr [tasRawWmPath],0
  je tasRawWmNoCommit
  mov [tasRawWmPrev],ebx
tasRawWmNoCommit:
  pop eax
  mov dword ptr [tasRawWmInCall],0
tasRawWmModeDone:
  mov edi,[tasRawFrameTracePos]
  and edi,1FFF
  mov [tasRawFrameTraceFrame+edi*4],eax

  mov ebx,[esi+84]
  test ebx,ebx
  je tasRawTraceNoPlayer
  mov eax,[ebx+F8]
  mov [tasRawFrameTraceX+edi*4],eax
  mov eax,[ebx+FC]
  mov [tasRawFrameTraceY+edi*4],eax
  mov eax,[ebx+100]
  mov [tasRawFrameTraceZ+edi*4],eax
  jmp tasRawTracePlayerDone

tasRawTraceNoPlayer:
  mov dword ptr [tasRawFrameTraceX+edi*4],0
  mov dword ptr [tasRawFrameTraceY+edi*4],0
  mov dword ptr [tasRawFrameTraceZ+edi*4],0

tasRawTracePlayerDone:
  mov esi,[Supreme_Game.dll+1D5450]
  test esi,esi
  je tasRawTraceNoInput
  mov esi,[esi+530]
  test esi,esi
  je tasRawTraceNoInput
  mov esi,[esi+30]
  test esi,esi
  je tasRawTraceNoInput
  movzx eax,byte ptr [esi+3A]
  mov [tasRawFrameTraceGame+edi*4],eax
  movzx eax,byte ptr [esi+25]
  mov [tasRawFrameTraceVk+edi*4],eax
  jmp tasRawTraceInputDone

tasRawTraceNoInput:
  mov dword ptr [tasRawFrameTraceGame+edi*4],0
  mov dword ptr [tasRawFrameTraceVk+edi*4],0

tasRawTraceInputDone:
  inc dword ptr [tasRawFrameTracePos]

tasRawSkipFrameTrace:
  mov eax,[tasRawRetAddrLast]
  mov ebx,[tasRawTraceKey]
  cmp ebx,-1
  je tasRawSkipCaller
  cmp edx,ebx
  jne tasRawSkipCaller

  xor esi,esi
tasRawCallerLoop:
  cmp esi,80
  jae tasRawSkipCaller
  mov edi,[tasRawCallerAddr+esi*4]
  test edi,edi
  je tasRawCallerUseEmpty
  cmp edi,eax
  jne tasRawCallerNext
  inc dword ptr [tasRawCallerCount+esi*4]
  jmp tasRawSkipCaller

tasRawCallerUseEmpty:
  mov [tasRawCallerAddr+esi*4],eax
  mov dword ptr [tasRawCallerCount+esi*4],1
  jmp tasRawSkipCaller

tasRawCallerNext:
  inc esi
  jmp tasRawCallerLoop

tasRawSkipCaller:
  popad

tasRawCheckForce:
  mov eax,[tasRawForceValue]
  cmp eax,-1
  je tasRawCheckFrameWindow
  cmp edx,[tasRawForceKey]
  jne tasRawCheckFrameWindow
  mov eax,[tasRawForceCaller]
  test eax,eax
  jz tasRawReturnForced
  cmp eax,[esp]
  jne tasRawCheckFrameWindow

tasRawReturnForced:
  mov eax,[tasRawForceValue]
  and eax,1
  ret

tasRawCheckFrameWindow:
  mov eax,[tasRawFrameMode]
  test eax,eax
  jz tasRawStateOriginal
  mov eax,[tasRawFrameKey]
  cmp edx,eax
  jne tasRawStateOriginal
  mov eax,[tasRawReplayStorageAddr]
  test eax,eax
  je tasRawStateOriginal
  mov eax,[eax]
  test eax,eax
  je tasRawStateOriginal
  mov eax,[eax+14]
  cmp eax,[tasRawFrameStart]
  jl tasRawFrameReturnZero
  cmp eax,[tasRawFrameEnd]
  jg tasRawFrameReturnZero
  mov eax,1
  ret

tasRawFrameReturnZero:
  xor eax,eax
  ret

tasRawStateOriginal:
  push esi
  mov esi,edx
  lea eax,[esi-25]
  cmp eax,07
  push edi
  mov edi,ecx
  jmp HMG_Cetsup_Win32.dll+38DC

HMG_Cetsup_Win32.dll+38D0:
  jmp tasRawStateCave
  nop
  nop
  nop
  nop
  nop
  nop
  nop
  ]])

  if not ok then
    return false, tostring(err)
  end

  cc = safeGetAddress("tasRawCallCounts")
  local tk = safeGetAddress("tasRawTraceKey")
  local ca = safeGetAddress("tasRawCallerAddr")
  local cn = safeGetAddress("tasRawCallerCount")
  local fk = safeGetAddress("tasRawForceKey")
  local fv = safeGetAddress("tasRawForceValue")
  local fc = safeGetAddress("tasRawForceCaller")
  local fm = safeGetAddress("tasRawFrameMode")
  local fmk = safeGetAddress("tasRawFrameKey")
  local fs = safeGetAddress("tasRawFrameStart")
  local fe = safeGetAddress("tasRawFrameEnd")
  local frs = safeGetAddress("tasRawReplayStorageAddr")
  local trp = safeGetAddress("tasRawFrameTracePos")
  local trl = safeGetAddress("tasRawFrameTraceLastFrame")
  local trf = safeGetAddress("tasRawFrameTraceFrame")
  local trx = safeGetAddress("tasRawFrameTraceX")
  local try_ = safeGetAddress("tasRawFrameTraceY")
  local trz = safeGetAddress("tasRawFrameTraceZ")
  local trg = safeGetAddress("tasRawFrameTraceGame")
  local trv = safeGetAddress("tasRawFrameTraceVk")
  local wmm = safeGetAddress("tasRawWmMode")
  local wmk = safeGetAddress("tasRawWmMask")
  local wmb = safeGetAddress("tasRawWmBurstMask")
  local wmf = safeGetAddress("tasRawWmBurstFrames")
  local wms = safeGetAddress("tasRawWmStart")
  local wme = safeGetAddress("tasRawWmEnd")
  local wmp = safeGetAddress("tasRawWmPrev")
  local wmd = safeGetAddress("tasRawWmDesired")
  local wmi = safeGetAddress("tasRawWmInCall")
  local wmc = safeGetAddress("tasRawWmEntryCount")
  local wmcCap = safeGetAddress("tasRawWmMsgCap")
  local wmpath = safeGetAddress("tasRawWmPath")
  local wmthis = safeGetAddress("tasRawWmThis")
  local wmarg4 = safeGetAddress("tasRawWmArg4")
  local wmarg5 = safeGetAddress("tasRawWmArg5")

  if not cc or cc == 0 or not tk or tk == 0 or
     not ca or ca == 0 or not cn or cn == 0 or
     not fk or fk == 0 or not fv or fv == 0 or not fc or fc == 0 or
     not fm or fm == 0 or not fmk or fmk == 0 or
     not fs or fs == 0 or not fe or fe == 0 or
     not frs or frs == 0 or not trp or trp == 0 or not trl or trl == 0 or
     not trf or trf == 0 or not trx or trx == 0 or not try_ or try_ == 0 or
     not trz or trz == 0 or not trg or trg == 0 or not trv or trv == 0 or
     not wmm or wmm == 0 or not wmk or wmk == 0 or
     not wmb or wmb == 0 or not wmf or wmf == 0 or
     not wms or wms == 0 or not wme or wme == 0 or
     not wmp or wmp == 0 or not wmd or wmd == 0 or not wmi or wmi == 0 or
     not wmc or wmc == 0 or
     not wmcCap or wmcCap == 0 or
     not wmpath or wmpath == 0 or
     not wmthis or wmthis == 0 or
     not wmarg4 or wmarg4 == 0 or
     not wmarg5 or wmarg5 == 0 then
    return false, "raw-state hook installed but symbols unresolved"
  end

  for i = 0, 255 do
    writeInteger(cc + i * 4, 0)
  end
  for i = 0, RAW_CALLER_SLOTS - 1 do
    writeInteger(ca + i * 4, 0)
    writeInteger(cn + i * 4, 0)
  end
  writeInteger(tk, -1)
  writeInteger(fk, KEY_LEFT.game_code)
  writeInteger(fv, -1)
  writeInteger(fc, 0)
  writeInteger(fm, 0)
  writeInteger(fmk, KEY_LEFT.game_code)
  writeInteger(fs, 0)
  writeInteger(fe, 0)
  writeInteger(frs, 0)
  writeInteger(trp, 0)
  writeInteger(trl, -1)
  writeInteger(wmm, 0)
  writeInteger(wmk, 1)
  writeInteger(wmb, 0)
  writeInteger(wmf, 0)
  writeInteger(wms, 0)
  writeInteger(wme, 0)
  writeInteger(wmp, 0)
  writeInteger(wmd, 0)
  writeInteger(wmi, 0)
  writeInteger(wmc, 0)
  writeInteger(wmcCap, 0)
  writeInteger(wmpath, 0)
  writeInteger(wmthis, 0)
  writeInteger(wmarg4, 0)
  writeInteger(wmarg5, 0)
  for i = 0, REPLAY_TRACE_SLOTS - 1 do
    writeInteger(trf + i * 4, 0)
    writeInteger(trx + i * 4, 0)
    writeInteger(try_ + i * 4, 0)
    writeInteger(trz + i * 4, 0)
    writeInteger(trg + i * 4, 0)
    writeInteger(trv + i * 4, 0)
  end
  local ra = safeGetAddress("tasRawRetAddrLast")
  if ra and ra ~= 0 then writeInteger(ra, 0) end
  return true, nil
end

local function getReplayPtrFallback()
  if isInputLabReplayHookActive() then
    local rc2 = safeGetAddress("inputLabReplayCapture")
    if rc2 and rc2 ~= 0 then
      local p = readInteger(rc2)
      if p and p ~= 0 and isLikelyReplayPtr(p) then
        return p, "inputLabReplayCapture"
      end
    end
  end

  local rc = safeGetAddress("replayCapture")
  if rc and rc ~= 0 then
    local p = readInteger(rc)
    if p and p ~= 0 and isLikelyReplayPtr(p) then
      return p, "replayCapture"
    end
  end

  -- Dynamic cave discovery:
  -- SG+0x9E8F0 = jmp cave
  -- cave starts with: mov [imm32], ecx
  -- Use imm32 as replay pointer storage address
  local sg = safeGetAddress("Supreme_Game.dll")
  if sg and sg ~= 0 then
    local hook = sg + 0x9E8F0
    local cave = decodeNearJmpTarget(hook)
    if cave then
      local c0 = readBytes(cave + 0, 1) or 0
      local c1 = readBytes(cave + 1, 1) or 0
      if c0 == 0x89 and c1 == 0x0D then
        local storage = u32FromBytes(cave + 2)
        if storage and storage ~= 0 then
          local p = readInteger(storage)
          if p and p ~= 0 and isLikelyReplayPtr(p) then
            return p, string.format("cave_storage@0x%X", storage)
          end
        end
      end
    end
  end

  local tasState = safeGetAddress("tasState")
  if tasState and tasState ~= 0 then
    local p = readInteger(tasState + 0x2C)
    if p and p ~= 0 and isLikelyReplayPtr(p) then
      return p, "tasState+0x2C"
    end
  end

  return nil, "none"
end

local function getReplayHookSnapshot()
  local sg = safeGetAddress("Supreme_Game.dll")
  if not sg or sg == 0 then return nil, "Supreme_Game.dll not loaded" end

  local hook = sg + 0x9E8F0
  local cave = decodeNearJmpTarget(hook)
  local snap = {
    hook = hook,
    cave = cave or 0,
    storage = 0,
    replay = 0
  }

  if cave and cave ~= 0 then
    local c0 = readBytes(cave + 0, 1) or 0
    local c1 = readBytes(cave + 1, 1) or 0
    if c0 == 0x89 and c1 == 0x0D then
      snap.storage = u32FromBytes(cave + 2)
      if snap.storage ~= 0 then
        snap.replay = readInteger(snap.storage) or 0
      end
    end
  end
  return snap, nil
end

resolveReplayStorageAddress = function()
  if isInputLabReplayHookActive() then
    local rc2 = safeGetAddress("inputLabReplayCapture")
    if rc2 and rc2 ~= 0 then
      return rc2, "inputLabReplayCapture"
    end
  end

  local rc = safeGetAddress("replayCapture")
  if rc and rc ~= 0 then
    return rc, "replayCapture"
  end

  local snap = select(1, getReplayHookSnapshot())
  if snap and snap.storage and snap.storage ~= 0 then
    return snap.storage, "replay_hook_storage"
  end

  return 0, "none"
end

local function getReplayTraceAddresses()
  return {
    mode = safeGetAddress("inputLabReplayTraceMode"),
    pos = safeGetAddress("inputLabReplayTracePos"),
    lastFrame = safeGetAddress("inputLabReplayTraceLastFrame"),
    frame = safeGetAddress("inputLabReplayTraceFrame"),
    x = safeGetAddress("inputLabReplayTraceX"),
    y = safeGetAddress("inputLabReplayTraceY"),
    z = safeGetAddress("inputLabReplayTraceZ"),
    game = safeGetAddress("inputLabReplayTraceGame"),
    vk = safeGetAddress("inputLabReplayTraceVk")
  }
end

local function hasReplayTrace()
  local t = getReplayTraceAddresses()
  return (isInputLabReplayHookActive() and
         (t.mode and t.mode ~= 0) and
         (t.pos and t.pos ~= 0) and
         (t.lastFrame and t.lastFrame ~= 0) and
         (t.frame and t.frame ~= 0) and
         (t.x and t.x ~= 0) and
         (t.y and t.y ~= 0) and
         (t.z and t.z ~= 0) and
         (t.game and t.game ~= 0) and
         (t.vk and t.vk ~= 0)) and true or false
end

local function setReplayTraceEnabled(enabled)
  local t = getReplayTraceAddresses()
  if not hasReplayTrace() then
    return false, "replay trace symbols unavailable"
  end
  writeInteger(t.mode, enabled and 1 or 0)
  if enabled then
    writeInteger(t.pos, 0)
    writeInteger(t.lastFrame, -1)
  end
  return true, nil
end

local function readReplayTraceSamples(startFrame, endFrame, limit)
  local t = getReplayTraceAddresses()
  if not hasReplayTrace() then
    return nil, "replay trace symbols unavailable"
  end

  local total = readInteger(t.pos) or 0
  if total < 0 then total = 0 end
  local n = limit or total
  if n > total then n = total end
  if n > REPLAY_TRACE_SLOTS then n = REPLAY_TRACE_SLOTS end
  if n < 0 then n = 0 end
  local startSeq = total - n
  if startSeq < 0 then startSeq = 0 end

  local useRange = (type(startFrame) == "number" and type(endFrame) == "number")
  local out = {}
  for seq = startSeq, total - 1 do
    local idx = seq % REPLAY_TRACE_SLOTS
    local fr = readInteger(t.frame + idx * 4) or 0
    if (not useRange) or (fr >= startFrame and fr <= endFrame) then
      out[#out + 1] = {
        frame = fr,
        phase = "trace",
        idx = #out,
        g = readInteger(t.game + idx * 4) or 0,
        v = readInteger(t.vk + idx * 4) or 0,
        x = readFloat(t.x + idx * 4) or 0,
        y = readFloat(t.y + idx * 4) or 0,
        z = readFloat(t.z + idx * 4) or 0
      }
    end
  end
  return out, nil
end

local function applyTraceSamplesToStats(stats, samples)
  if type(stats) ~= "table" or type(samples) ~= "table" then
    return
  end
  if #samples == 0 then
    return
  end

  table.sort(samples, function(a, b)
    return (a.frame or 0) < (b.frame or 0)
  end)

  stats.samples = samples
  stats.frameSamples = #samples
  stats.startFrame = samples[1].frame or stats.startFrame
  stats.endFrame = samples[#samples].frame or stats.endFrame
  stats.gameCodePressedFrames = 0
  stats.vkPressedFrames = 0
  for _, s in ipairs(samples) do
    if (s.g or 0) ~= 0 then stats.gameCodePressedFrames = stats.gameCodePressedFrames + 1 end
    if (s.v or 0) ~= 0 then stats.vkPressedFrames = stats.vkPressedFrames + 1 end
  end

  local downSeen = -1
  local downFrom = stats.downInjectFrame
  for _, s in ipairs(samples) do
    local fr = s.frame or 0
    if (s.g or 0) ~= 0 and (downFrom < 0 or fr >= downFrom) then
      downSeen = fr
      break
    end
  end
  stats.downSeenFrame = downSeen
  if stats.downInjectFrame >= 0 and downSeen >= 0 then
    stats.downLatency = downSeen - stats.downInjectFrame
  end

  local upSeen = -1
  local upFrom = stats.upInjectFrame
  for _, s in ipairs(samples) do
    local fr = s.frame or 0
    if downSeen >= 0 and fr >= downSeen and (upFrom < 0 or fr >= upFrom) and (s.g or 0) == 0 then
      upSeen = fr
      break
    end
  end
  stats.upSeenFrame = upSeen
  if stats.upInjectFrame >= 0 and upSeen >= 0 then
    stats.upLatency = upSeen - stats.upInjectFrame
  end
end

local function readFrameCounter(ctx)
  if ctx.replay and ctx.replay ~= 0 then
    return readInteger(ctx.replay + 0x14) or 0
  end
  if ctx.globalTickAddr and ctx.globalTickAddr ~= 0 then
    local w
    if readSmallInteger then
      w = readSmallInteger(ctx.globalTickAddr)
    else
      w = (readInteger(ctx.globalTickAddr) or 0) & 0xFFFF
    end
    return w or 0
  end
  return 0
end

local function resolveContext(requirePlayer)
  if requirePlayer == nil then requirePlayer = true end

  local sg = safeGetAddress("Supreme_Game.dll")
  local w32 = safeGetAddress("HMG_Cetsup_Win32.dll")
  if not sg or sg == 0 then return nil, "Supreme_Game.dll not loaded" end
  if not w32 or w32 == 0 then return nil, "HMG_Cetsup_Win32.dll not loaded" end

  local inputObj = readInteger(sg + 0x1D5450)
  if not inputObj or inputObj == 0 then return nil, "inputObj is null (not in gameplay state)" end

  local keyboard = readInteger(inputObj + 0x530)
  if not keyboard or keyboard == 0 then return nil, "keyboard ptr is null" end

  local buffer = readInteger(keyboard + 0x30)
  if not buffer or buffer == 0 then return nil, "key buffer ptr is null" end

  local wmThis = 0
  local wmThisCapture = safeGetAddress("tasWmThisCapture")
  if wmThisCapture and wmThisCapture ~= 0 then
    wmThis = readInteger(wmThisCapture) or 0
  end
  if not isLikelyPtr(wmThis) then
    wmThis = keyboard
  end

  local replay, replaySource = getReplayPtrFallback()

  local player = nil
  if replay and replay ~= 0 then
    player = readInteger(replay + 0x84)
  end
  if (not player or player == 0) then
    local tasState = safeGetAddress("tasState")
    if tasState and tasState ~= 0 then
      player = readInteger(tasState + 0x1C)
    end
  end
  if (not player or player == 0) then
    -- Candidate from decompiled globals
    player = readInteger(sg + 0x1D5B10)
  end

  local hwnd = findWindow(nil, "Supreme Snowboarding")
  if not hwnd or hwnd == 0 then hwnd = findWindow("Supreme", nil) end

  local globalPosBase = sg + 0x1D5310
  local gx = readFloat(globalPosBase + 0x0)
  local gy = readFloat(globalPosBase + 0x4)
  local gz = readFloat(globalPosBase + 0x8)
  local hasGlobalPos = (gx ~= nil and gy ~= nil and gz ~= nil)
  local hasPlayer = (player and player ~= 0) and true or false
  local hasPos = hasPlayer or hasGlobalPos
  if requirePlayer and not hasPos then
    return nil, "player/global pos source unavailable"
  end

  return {
    sg = sg,
    w32 = w32,
    inputObj = inputObj,
    keyboard = keyboard,
    buffer = buffer,
    replay = replay,
    player = player or 0,
    hasPlayer = hasPlayer,
    hasGlobalPos = hasGlobalPos,
    hasPos = hasPos,
    posSource = hasPlayer and "player" or (hasGlobalPos and "sg_global" or "none"),
    frame = 0,
    hwnd = hwnd or 0,
    post = safeGetAddress("user32.PostMessageA") or 0,
    postW = safeGetAddress("user32.PostMessageW") or 0,
    send = safeGetAddress("user32.SendMessageA") or 0,
    keybd = safeGetAddress("user32.keybd_event") or 0,
    wmDown = w32 + 0x3940,
    wmUp = w32 + 0x3980,
    wmThis = wmThis,
    wmThisCapture = wmThisCapture or 0,
    dispatch = w32 + 0x3B10
    , remapWrite = sg + 0xD0BE0
    , replaySource = replaySource
    , globalTickAddr = sg + 0x1D5334
    , globalPosBase = globalPosBase
  }, nil
end

local function acquireContext(timeoutSec, requirePlayer)
  local deadline = nowSec() + (timeoutSec or CONTEXT_ACQUIRE_TIMEOUT_SEC)
  local lastErr = "context unavailable"

  while true do
    local ctx, err = resolveContext(requirePlayer)
    if ctx then return ctx, nil end
    lastErr = err or lastErr

    if stopRequested then return nil, "stopped" end
    if nowSec() >= deadline then break end

    if processMessages then processMessages() end
    sleep(CONTEXT_RETRY_SLEEP_MS)
  end

  return nil, lastErr
end

local function readPos(v)
  if type(v) == "table" then
    local ctx = v
    if ctx.player and ctx.player ~= 0 then
      return readFloat(ctx.player + 0xF8) or 0,
             readFloat(ctx.player + 0xFC) or 0,
             readFloat(ctx.player + 0x100) or 0
    end
    if ctx.globalPosBase and ctx.globalPosBase ~= 0 then
      return readFloat(ctx.globalPosBase + 0x0) or 0,
             readFloat(ctx.globalPosBase + 0x4) or 0,
             readFloat(ctx.globalPosBase + 0x8) or 0
    end
    return 0, 0, 0
  end

  local player = v
  return readFloat(player + 0xF8) or 0, readFloat(player + 0xFC) or 0, readFloat(player + 0x100) or 0
end

local function sendF5(ctx)
  if not ctx.hwnd or ctx.hwnd == 0 then return false, "Window handle not found" end
  if ctx.post and ctx.post ~= 0 then
    executeCodeEx(0, nil, ctx.post, ctx.hwnd, WM_KEYDOWN, 0x74, 0x003F0001)
    sleep(35)
    executeCodeEx(0, nil, ctx.post, ctx.hwnd, WM_KEYUP, 0x74, 0xC03F0001)
    return true, nil
  end

  if ctx.send and ctx.send ~= 0 then
    executeCodeEx(0, nil, ctx.send, ctx.hwnd, WM_KEYDOWN, 0x74, 0x003F0001)
    sleep(35)
    executeCodeEx(0, nil, ctx.send, ctx.hwnd, WM_KEYUP, 0x74, 0xC03F0001)
    return true, nil
  end

  if (not ctx.post or ctx.post == 0) and (not ctx.send or ctx.send == 0) then
    return false, "PostMessageA/SendMessageA not resolved"
  end
  return false, "failed to send F5"
end

local function sendF5Keybd(ctx)
  if not ctx or not ctx.keybd or ctx.keybd == 0 then
    return false, "keybd_event unresolved"
  end
  -- keybd_event(VK_F5, scan=0x3F, flags, extraInfo)
  executeCodeEx(0, nil, ctx.keybd, 0x74, 0x3F, 0, 0)
  sleep(20)
  executeCodeEx(0, nil, ctx.keybd, 0x74, 0x3F, 2, 0)
  return true, nil
end

local function waitForRestart(ctx)
  local oldReplay = ctx.replay
  local oldPlayer = ctx.player
  local oldFrame = readFrameCounter(ctx)
  local lastFrame = oldFrame
  local function waitRestartWindow(timeoutSec)
    local deadline = nowSec() + timeoutSec
    while nowSec() < deadline do
      if stopRequested then return false, "stopped" end
      if processMessages then processMessages() end
      local nowCtx = select(1, resolveContext(false))
      if type(nowCtx) == "table" then
        local rp = nowCtx.replay or 0
        local fr = readFrameCounter(nowCtx)
        lastFrame = fr
        local pp = nowCtx.player or 0
        if rp ~= 0 then
          if (rp ~= oldReplay) or (fr < oldFrame) then
            return true, nil
          end
        else
          -- Fallback mode (no replay ptr): detect player change, else time-based settle
          if pp ~= 0 and oldPlayer ~= 0 and pp ~= oldPlayer then
            return true, nil
          end
          if (nowSec() + 0.001) > (deadline - (timeoutSec - 1.5)) then
            return true, nil
          end
        end
      end
      sleep(10)
    end
    return false, nil
  end

  local ok, err = sendF5(ctx)
  if ok then
    local done, derr = waitRestartWindow(RESTART_TIMEOUT_SEC)
    if done then return true, nil end
    if derr == "stopped" then return false, derr end
  end

  -- Fallback: send an actual keybd_event F5 if message-based restart did not trigger.
  local okKb = select(1, sendF5Keybd(ctx))
  if okKb then
    local done2, derr2 = waitRestartWindow(RESTART_TIMEOUT_SEC)
    if done2 then return true, nil end
    if derr2 == "stopped" then return false, derr2 end
  end

  if not ok and not okKb then
    return false, tostring(err or "failed to send F5")
  end
  return false, string.format("restart timeout (oldFrame=%d lastFrame=%d oldReplay=0x%X)", oldFrame or -1, lastFrame or -1, oldReplay or 0)
end

local function waitNextFrame(ctx, prevFrame, timeoutSec)
  local deadline = nowSec() + timeoutSec
  local syntheticDeadline = nowSec() + 0.008
  while nowSec() < deadline do
    if stopRequested then return nil, "stopped" end
    if processMessages then processMessages() end
    local fr = readFrameCounter(ctx)
    if fr and fr ~= prevFrame then
      return fr, nil
    end
    if SYNTHETIC_FRAME_FALLBACK and nowSec() >= syntheticDeadline then
      return (prevFrame or 0) + 1, nil
    end
    sleep(1)
  end
  if SYNTHETIC_FRAME_FALLBACK then
    return (prevFrame or 0) + 1, nil
  end
  local nowFr = readFrameCounter(ctx)
  return nil, string.format("frame wait timeout (prev=%d now=%d)", prevFrame or -1, nowFr or -1)
end

local function postLeft(ctx, isDown)
  if ctx.post == 0 or ctx.hwnd == 0 then return false, "post/hwnd missing" end
  executeCodeEx(
    0,
    nil,
    ctx.post,
    ctx.hwnd,
    isDown and WM_KEYDOWN or WM_KEYUP,
    KEY_LEFT.vk,
    isDown and KEY_LEFT.down_lp or KEY_LEFT.up_lp
  )
  return true, nil
end

local function postLeftW(ctx, isDown)
  if ctx.postW == 0 or ctx.hwnd == 0 then return false, "postW/hwnd missing" end
  executeCodeEx(
    0,
    nil,
    ctx.postW,
    ctx.hwnd,
    isDown and WM_KEYDOWN or WM_KEYUP,
    KEY_LEFT.vk,
    isDown and KEY_LEFT.down_lp or KEY_LEFT.up_lp
  )
  return true, nil
end

local function postMaskW(ctx, mask, isDown)
  if ctx.postW == 0 or ctx.hwnd == 0 then return false, "postW/hwnd missing" end
  local m = (type(mask) == "number") and (math.floor(mask) & 0x3F) or INPUT_MASK.LEFT
  local keyOrder = {
    { bit = INPUT_MASK.LEFT, key = KEY_LEFT },
    { bit = INPUT_MASK.RIGHT, key = KEY_RIGHT },
    { bit = INPUT_MASK.UP, key = KEY_UP },
    { bit = INPUT_MASK.DOWN, key = KEY_DOWN },
    { bit = INPUT_MASK.JUMP, key = KEY_JUMP },
    { bit = INPUT_MASK.SHIFT, key = KEY_SHIFT }
  }
  for _, it in ipairs(keyOrder) do
    if (m & it.bit) ~= 0 then
      executeCodeEx(
        0,
        nil,
        ctx.postW,
        ctx.hwnd,
        isDown and WM_KEYDOWN or WM_KEYUP,
        it.key.vk,
        isDown and it.key.down_lp or it.key.up_lp
      )
    end
  end
  return true, nil
end

local function emitMaskTransitionW(ctx, prevMask, desiredMask)
  local prev = (type(prevMask) == "number") and (math.floor(prevMask) & 0x3F) or 0
  local desired = (type(desiredMask) == "number") and (math.floor(desiredMask) & 0x3F) or 0
  local changed = (prev ~ desired) & 0x3F
  if changed == 0 then
    return true, nil
  end
  local keyOrder = {
    { bit = INPUT_MASK.LEFT, key = KEY_LEFT },
    { bit = INPUT_MASK.RIGHT, key = KEY_RIGHT },
    { bit = INPUT_MASK.UP, key = KEY_UP },
    { bit = INPUT_MASK.DOWN, key = KEY_DOWN },
    { bit = INPUT_MASK.JUMP, key = KEY_JUMP },
    { bit = INPUT_MASK.SHIFT, key = KEY_SHIFT }
  }
  -- Release edges first, then press edges. This keeps deterministic ordering.
  for _, it in ipairs(keyOrder) do
    if (changed & it.bit) ~= 0 and (desired & it.bit) == 0 then
      executeCodeEx(0, nil, ctx.postW, ctx.hwnd, WM_KEYUP, it.key.vk, it.key.up_lp)
    end
  end
  for _, it in ipairs(keyOrder) do
    if (changed & it.bit) ~= 0 and (desired & it.bit) ~= 0 then
      executeCodeEx(0, nil, ctx.postW, ctx.hwnd, WM_KEYDOWN, it.key.vk, it.key.down_lp)
    end
  end
  return true, nil
end

local postWScriptPrevMask = 0

local function computePostWMultiMask(i, holdFramesToRun)
  local total = (type(holdFramesToRun) == "number" and holdFramesToRun > 0) and holdFramesToRun or HOLD_FRAMES
  if total < 4 then
    return 0
  end
  -- Four phases in one window:
  --   30% LEFT, 20% neutral, 30% RIGHT, 20% neutral
  local p1 = math.floor(total * 0.30)
  local p2 = p1 + math.floor(total * 0.20)
  local p3 = p2 + math.floor(total * 0.30)
  if i < p1 then
    return INPUT_MASK.LEFT
  end
  if i < p2 then
    return 0
  end
  if i < p3 then
    return INPUT_MASK.RIGHT
  end
  return 0
end

local function fastZeroRegion(addr, size)
  if type(addr) ~= "number" or addr == 0 or type(size) ~= "number" or size <= 0 then
    return
  end
  local chunk = {}
  for i = 1, 256 do chunk[i] = 0 end
  local pos = 0
  while pos < size do
    local n = math.min(256, size - pos)
    if n == 256 then
      writeBytes(addr + pos, chunk)
    else
      local tail = {}
      for i = 1, n do tail[i] = 0 end
      writeBytes(addr + pos, tail)
    end
    pos = pos + n
  end
end

local function resolveTasRecordPlaybackSymbols()
  local tasState = safeGetAddress("tasState") or 0
  local tasCoords = safeGetAddress("tasCoords") or 0
  local tasPlayCoords = safeGetAddress("tasPlayCoords") or 0
  if tasState == 0 or tasCoords == 0 or tasPlayCoords == 0 then
    return nil, "tasState/tasCoords/tasPlayCoords unresolved (load TAS-ui.lua first)"
  end
  return {
    tasState = tasState,
    tasCoords = tasCoords,
    tasPlayCoords = tasPlayCoords
  }, nil
end

local function computeRecFirstMove(tasCoords, count)
  if count <= 1 then return -1 end
  local z0 = readInteger(tasCoords + 8) or 0
  for i = 1, count - 1 do
    local zi = readInteger(tasCoords + i * 12 + 8) or 0
    if zi ~= z0 then
      return i
    end
  end
  return -1
end

local function compareTasRecordedVsPlayback(tasState, tasCoords, tasPlayCoords, count, epsilon)
  local eps = (type(epsilon) == "number") and epsilon or 0.0001
  local firstMove = readInteger(tasState + 0x4C) or -1
  local fm = math.max(0, firstMove)
  local out = {
    count = count,
    firstMove = firstMove,
    firstDrift = -1,
    maxDrift = 0.0,
    maxDriftFrame = -1,
    compared = 0,
    firstInput = -1,
    transitions = 0
  }

  local prev = 0
  for i = 0, count - 1 do
    local b = readBytes(tasState + 0x100 + i, 1) or 0
    if out.firstInput < 0 and b ~= 0 then out.firstInput = i end
    if b ~= prev then
      out.transitions = out.transitions + 1
      prev = b
    end
  end

  for i = fm, count - 1 do
    local rx = readFloat(tasCoords + i * 12) or 0
    local ry = readFloat(tasCoords + i * 12 + 4) or 0
    local rz = readFloat(tasCoords + i * 12 + 8) or 0
    local px = readFloat(tasPlayCoords + i * 12) or 0
    local py = readFloat(tasPlayCoords + i * 12 + 4) or 0
    local pz = readFloat(tasPlayCoords + i * 12 + 8) or 0
    local dx = px - rx
    local dy = py - ry
    local dz = pz - rz
    local d = math.sqrt(dx * dx + dy * dy + dz * dz)
    out.compared = out.compared + 1
    if out.firstDrift < 0 and d > eps then
      out.firstDrift = i
    end
    if d > out.maxDrift then
      out.maxDrift = d
      out.maxDriftFrame = i
    end
  end
  return out
end

local function readPosAt(coordsBase, i)
  return readFloat(coordsBase + i * 12) or 0,
         readFloat(coordsBase + i * 12 + 4) or 0,
         readFloat(coordsBase + i * 12 + 8) or 0
end

local function computeSpeedXZ(coordsBase, i)
  if i <= 0 then return 0 end
  local x0, _, z0 = readPosAt(coordsBase, i - 1)
  local x1, _, z1 = readPosAt(coordsBase, i)
  local dx = x1 - x0
  local dz = z1 - z0
  return math.sqrt(dx * dx + dz * dz)
end

local function normalizeAngle(a)
  while a > math.pi do a = a - (2 * math.pi) end
  while a < -math.pi do a = a + (2 * math.pi) end
  return a
end

local function computeDeltaYaw(coordsBase, i)
  if i <= 1 then return 0 end
  local x0, _, z0 = readPosAt(coordsBase, i - 2)
  local x1, _, z1 = readPosAt(coordsBase, i - 1)
  local x2, _, z2 = readPosAt(coordsBase, i)
  local a0 = math.atan(z1 - z0, x1 - x0)
  local a1 = math.atan(z2 - z1, x2 - x1)
  return normalizeAngle(a1 - a0)
end

local function detectTurnResponseFrame(coordsBase, transitionFrame, maxLookahead, yawThresholdAbs)
  local look = (type(maxLookahead) == "number" and maxLookahead > 0) and maxLookahead or 24
  local thr = (type(yawThresholdAbs) == "number" and yawThresholdAbs > 0) and yawThresholdAbs or 0.0005
  local startF = math.max(2, transitionFrame + 1)
  local endF = transitionFrame + look
  for f = startF, endF do
    local dy = computeDeltaYaw(coordsBase, f)
    if math.abs(dy) >= thr then
      return f, dy
    end
  end
  return -1, 0
end

local function readInputMaskFromBuffer(ctx)
  if type(ctx) ~= "table" or not ctx.buffer or ctx.buffer == 0 then
    return 0
  end
  local b = ctx.buffer
  local m = 0
  if (readBytes(b + 0x3A, 1) or 0) ~= 0 then m = m | INPUT_MASK.LEFT end
  if (readBytes(b + 0x3B, 1) or 0) ~= 0 then m = m | INPUT_MASK.RIGHT end
  if (readBytes(b + 0x38, 1) or 0) ~= 0 then m = m | INPUT_MASK.UP end
  if (readBytes(b + 0x39, 1) or 0) ~= 0 then m = m | INPUT_MASK.DOWN end
  if (readBytes(b + 0x28, 1) or 0) ~= 0 or (readBytes(b + 0x27, 1) or 0) ~= 0 then m = m | INPUT_MASK.JUMP end
  if (readBytes(b + 0x24, 1) or 0) ~= 0 or (readBytes(b + 0x25, 1) or 0) ~= 0 then m = m | INPUT_MASK.SHIFT end
  return m
end

local function readRecordedMaskAtIndex(tasState, idx)
  return readBytes(tasState + 0x100 + idx, 1) or 0
end

local function normalize22PModeName(modeName, fallback)
  if type(modeName) ~= "string" then return fallback end
  local m = string.lower(modeName)
  if m == "event" or m == "events" or m == "wm_events" then return "event" end
  if m == "mask" or m == "wm_mask" then return "mask" end
  return fallback
end

local function modeNameToTasSource(modeName)
  return (modeName == "event") and TAS_INPUT_SOURCE_WM_EVENTS or TAS_INPUT_SOURCE_WM_MASK
end

local function readU16(addr)
  local b0 = readBytes(addr + 0, 1) or 0
  local b1 = readBytes(addr + 1, 1) or 0
  return (b0 | (b1 << 8)) & 0xFFFF
end

local function msgKindToMsg(msgKind)
  if msgKind == 1 then return WM_KEYUP end
  if msgKind == 2 then return WM_SYSKEYDOWN end
  if msgKind == 3 then return WM_SYSKEYUP end
  return WM_KEYDOWN
end

local function readTasEventAt(tasState, idx)
  local base = tasState + TAS_EVENT_LOG_BASE + (idx * TAS_EVENT_SIZE)
  local msgKind = readBytes(base + 7, 1) or 0
  return {
    index = idx,
    offset = readU16(base + 0),
    dispatchSeq = readU16(base + 2),
    bitMask = (readBytes(base + 4, 1) or 0) & 0x3F,
    isDown = (readBytes(base + 5, 1) or 0) ~= 0 and 1 or 0,
    vk = readBytes(base + 6, 1) or 0,
    msgKind = msgKind,
    msg = msgKindToMsg(msgKind),
    lParam = readInteger(base + 8) or 0
  }
end

local function readTasEvents(tasState, eventCount, maxItems)
  local out = {}
  local count = math.max(0, math.min(math.floor(eventCount or 0), TAS_EVENT_CAPACITY))
  local cap = count
  if type(maxItems) == "number" and maxItems > 0 then
    cap = math.min(cap, math.floor(maxItems))
  end
  for i = 0, cap - 1 do
    out[#out + 1] = readTasEventAt(tasState, i)
  end
  return out
end

local function findBufferFlipFrameForEvent(ev, transitionDetails)
  if type(ev) ~= "table" then return -1 end
  local bit = ev.bitMask or 0
  if bit == 0 then return -1 end
  local wantDown = (ev.isDown or 0) ~= 0
  for _, tr in ipairs(transitionDetails or {}) do
    local frame = tr.frame or -1
    if frame >= (ev.offset or 0) then
      if wantDown then
        if ((tr.downBits or 0) & bit) ~= 0 then
          return frame
        end
      else
        if ((tr.upBits or 0) & bit) ~= 0 then
          return frame
        end
      end
    end
  end
  return -1
end

local function computeFirstEventDelta(events, playEventMissCount)
  if type(events) ~= "table" or #events == 0 then return nil end
  local rec = events[1]
  local miss = math.max(0, math.floor(playEventMissCount or 0))
  local playIdx = math.min(#events, miss + 1)
  local play = events[playIdx]
  if type(play) ~= "table" then return nil end
  return {
    recIndex = rec.index or 0,
    recFrame = rec.offset or -1,
    recSeq = rec.dispatchSeq or -1,
    playIndex = play.index or -1,
    playFrame = play.offset or -1,
    playSeq = play.dispatchSeq or -1,
    frameDelta = (play.offset or 0) - (rec.offset or 0),
    seqDelta = (play.dispatchSeq or 0) - (rec.dispatchSeq or 0),
    inferred = true
  }
end

local function buildEventEdgeAttribution(events, playEventMissCount, transitionDetails, tasPlayCoords)
  local out = {}
  local miss = math.max(0, math.floor(playEventMissCount or 0))
  for i, ev in ipairs(events or {}) do
    local idx0 = i - 1
    local played = idx0 >= miss
    local playFrame = played and (ev.offset or -1) or -1
    local playSeq = played and (ev.dispatchSeq or -1) or -1
    local motionResponseFrame = -1
    if played then
      local bit = ev.bitMask or 0
      if ((bit & INPUT_MASK.LEFT) ~= 0) or ((bit & INPUT_MASK.RIGHT) ~= 0) then
        motionResponseFrame = select(1, detectTurnResponseFrame(tasPlayCoords, playFrame, 24, 0.0005))
      end
    end
    out[#out + 1] = {
      edgeId = idx0,
      recFrame = ev.offset or -1,
      recSeq = ev.dispatchSeq or -1,
      playFrame = playFrame,
      playSeq = playSeq,
      bufferFlipFrame = findBufferFlipFrameForEvent(ev, transitionDetails),
      motionResponseFrame = motionResponseFrame,
      bitMask = ev.bitMask or 0,
      isDown = ev.isDown or 0,
      vk = ev.vk or 0,
      msg = ev.msg or WM_KEYDOWN
    }
  end
  return out
end

local function collectMaskTransitionsFromLog(tasState, count, maxItems)
  local out = {}
  local prev = 0
  local nmax = (type(maxItems) == "number" and maxItems > 0) and maxItems or 32
  for i = 0, count - 1 do
    local m = readRecordedMaskAtIndex(tasState, i)
    if m ~= prev then
      out[#out + 1] = { frame = i, mask = m }
      prev = m
      if #out >= nmax then break end
    end
  end
  return out
end

local function buildTransitionDetails(transitions)
  local out = {}
  local prev = 0
  for _, t in ipairs(transitions or {}) do
    local cur = t.mask or 0
    local changed = (prev ~ cur) & 0x3F
    local downBits = changed & cur
    local upBits = changed & prev
    local kind = "mixed"
    if downBits ~= 0 and upBits == 0 then kind = "keydown"
    elseif upBits ~= 0 and downBits == 0 then kind = "keyup" end
    out[#out + 1] = {
      frame = t.frame or -1,
      prevMask = prev,
      newMask = cur,
      changedBits = changed,
      downBits = downBits,
      upBits = upBits,
      kind = kind
    }
    prev = cur
  end
  return out
end

local function snapshotInputLog(tasState, count)
  local out = {}
  for i = 0, count - 1 do
    out[i + 1] = readRecordedMaskAtIndex(tasState, i)
  end
  return out
end

local function writeInputLogShifted(tasState, srcLog, count, shift)
  local s = (type(shift) == "number") and math.floor(shift) or 0
  for i = 0, count - 1 do
    local srcIdx = i + s
    local v = 0
    if srcIdx >= 0 and srcIdx < count then
      v = srcLog[srcIdx + 1] or 0
    end
    writeBytes(tasState + 0x100 + i, v)
  end
end

local function buildEdgeShiftedLog(srcLog, count, downShift, upShift)
  local ds = (type(downShift) == "number") and math.floor(downShift) or 0
  local us = (type(upShift) == "number") and math.floor(upShift) or 0
  local setAt = {}
  local clrAt = {}
  local prev = 0
  for i = 0, count - 1 do
    local cur = (srcLog[i + 1] or 0) & 0x3F
    local changed = (prev ~ cur) & 0x3F
    local downs = changed & cur
    local ups = changed & prev
    if downs ~= 0 then
      local t = i + ds
      if t < 0 then t = 0 end
      if t >= count then t = count - 1 end
      setAt[t] = ((setAt[t] or 0) | downs) & 0x3F
    end
    if ups ~= 0 then
      local t = i + us
      if t < 0 then t = 0 end
      if t >= count then t = count - 1 end
      clrAt[t] = ((clrAt[t] or 0) | ups) & 0x3F
    end
    prev = cur
  end

  local out = {}
  local m = 0
  for i = 0, count - 1 do
    local c = clrAt[i] or 0
    local s = setAt[i] or 0
    if c ~= 0 then
      m = m & (~c)
    end
    if s ~= 0 then
      m = m | s
    end
    out[i + 1] = m & 0x3F
  end
  return out
end

local function sendLeft(ctx, isDown)
  if ctx.send == 0 or ctx.hwnd == 0 then return false, "send/hwnd missing" end
  executeCodeEx(
    0,
    nil,
    ctx.send,
    ctx.hwnd,
    isDown and WM_KEYDOWN or WM_KEYUP,
    KEY_LEFT.vk,
    isDown and KEY_LEFT.down_lp or KEY_LEFT.up_lp
  )
  return true, nil
end

local function keybdLeft(ctx, isDown)
  if ctx.keybd == 0 then return false, "keybd_event missing" end
  executeCodeEx(
    0,
    nil,
    ctx.keybd,
    KEY_LEFT.vk,
    KEY_LEFT.scan,
    isDown and 0x01 or 0x03,
    0
  )
  return true, nil
end

local function writeBufferGameCode(ctx, isDown)
  writeBytes(ctx.buffer + KEY_LEFT.game_code, isDown and 1 or 0)
  return true, nil
end

local function writeBufferVK(ctx, isDown)
  writeBytes(ctx.buffer + KEY_LEFT.vk, isDown and 1 or 0)
  return true, nil
end

local function writeBufferBoth(ctx, isDown)
  writeBytes(ctx.buffer + KEY_LEFT.game_code, isDown and 1 or 0)
  writeBytes(ctx.buffer + KEY_LEFT.vk, isDown and 1 or 0)
  return true, nil
end

local function writeRemapSlot(ctx, isDown)
  local slot = ctx.inputObj + 0x30 + (KEY_LEFT.game_code * 4)
  -- 1 = forced pressed, 2 = forced released (auto-clears when raw matches)
  writeInteger(slot, isDown and 1 or 2)
  return true, nil
end

local function callRemapWrite(ctx, isDown)
  if type(executeMethod) ~= "function" then
    return false, "executeMethod not available in this CE build"
  end
  -- FUN_100d0be0(this=inputObj, key_code, stateChar)
  -- stateChar: 1=pressed, 0=released
  executeMethod(
    0,
    nil,
    ctx.remapWrite,
    ctx.inputObj,
    KEY_LEFT.game_code,
    isDown and 1 or 0
  )
  return true, nil
end

local function wmHandlerLeft(ctx, isDown)
  if type(executeMethod) ~= "function" then
    return false, "executeMethod not available in this CE build"
  end
  local okCap, errCap = ensureWmThisCaptureHook()
  if not okCap then
    return false, tostring(errCap)
  end
  local thisPtr = ctx.wmThis or 0
  local cap = safeGetAddress("tasWmThisCapture")
  if cap and cap ~= 0 then
    local p = readInteger(cap) or 0
    if isLikelyPtr(p) then
      thisPtr = p
    end
  end
  if not isLikelyPtr(thisPtr) then
    thisPtr = ctx.keyboard
  end
  if not isLikelyPtr(thisPtr) then
    return false, "wm this pointer unavailable"
  end
  local fn = isDown and ctx.wmDown or ctx.wmUp
  executeMethod(
    0,
    nil,
    fn,
    thisPtr,
    KEY_LEFT.vk,
    KEY_LEFT.scan,
    isDown and KEY_LEFT.down_lp or KEY_LEFT.up_lp
  )
  return true, nil
end

local function wmFullMsgLeft(ctx, isDown)
  if type(executeMethod) ~= "function" then
    return false, "executeMethod not available in this CE build"
  end
  local okHook, errHook = ensureWinMsgHook()
  if not okHook then
    return false, tostring(errHook)
  end
  local cap = resolveTasMsgCapAddr()
  if not cap or cap == 0 then
    return false, "tasMsgCap unresolved"
  end

  local thisPtr = readInteger(cap + 0x00) or 0
  local arg4 = readInteger(cap + 0x10) or 0
  local arg5 = readInteger(cap + 0x14) or 0
  if not isLikelyPtr(thisPtr) then
    return false, "winmsg this pointer unavailable"
  end
  if arg5 == 0 then
    arg5 = 0x0B
  end

  executeMethod(
    0,
    nil,
    ctx.w32 + 0x1830,
    thisPtr,
    isDown and WM_KEYDOWN or WM_KEYUP,
    KEY_LEFT.vk,
    isDown and KEY_LEFT.down_lp or KEY_LEFT.up_lp,
    arg4,
    arg5
  )
  return true, nil
end

local function bufferPlusDispatch(ctx, isDown)
  if type(executeMethod) ~= "function" then
    return false, "executeMethod not available in this CE build"
  end
  writeBytes(ctx.buffer + KEY_LEFT.game_code, isDown and 1 or 0)
  executeMethod(
    0,
    nil,
    ctx.dispatch,
    ctx.keyboard + 0x18,
    KEY_LEFT.game_code,
    isDown and 1 or 0,
    KEY_LEFT.vk,
    isDown and KEY_LEFT.down_lp or KEY_LEFT.up_lp
  )
  return true, nil
end

local function releaseEverything(ctx)
  pcall(postLeft, ctx, false)
  pcall(sendLeft, ctx, false)
  pcall(keybdLeft, ctx, false)
  pcall(writeBufferBoth, ctx, false)
  pcall(wmHandlerLeft, ctx, false)
  pcall(bufferPlusDispatch, ctx, false)
  local forceMask = safeGetAddress("tasInputForceMask")
  if forceMask and forceMask ~= 0 then
    pcall(writeInteger, forceMask, 0)
  end
  local pumpFlag = safeGetAddress("tasPumpForceLeft")
  if pumpFlag and pumpFlag ~= 0 then
    pcall(writeInteger, pumpFlag, 0)
  end
  local pumpMode = safeGetAddress("tasPumpMode")
  if pumpMode and pumpMode ~= 0 then
    pcall(writeInteger, pumpMode, 0)
  end
  local pumpPrev = safeGetAddress("tasPumpPrevLeft")
  if pumpPrev and pumpPrev ~= 0 then
    pcall(writeInteger, pumpPrev, 0)
  end
  local pumpStart = safeGetAddress("tasPumpStartFrame")
  if pumpStart and pumpStart ~= 0 then
    pcall(writeInteger, pumpStart, 0)
  end
  local pumpEnd = safeGetAddress("tasPumpEndFrame")
  if pumpEnd and pumpEnd ~= 0 then
    pcall(writeInteger, pumpEnd, 0)
  end
  local pumpReplay = safeGetAddress("tasPumpReplayStorageAddr")
  if pumpReplay and pumpReplay ~= 0 then
    pcall(writeInteger, pumpReplay, 0)
  end
  local pumpDesired = safeGetAddress("tasPumpDesiredLeft")
  if pumpDesired and pumpDesired ~= 0 then
    pcall(writeInteger, pumpDesired, 0)
  end
  local pumpEntry = safeGetAddress("tasPumpEntryCount")
  if pumpEntry and pumpEntry ~= 0 then
    pcall(writeInteger, pumpEntry, 0)
  end
  local rawForceValue = safeGetAddress("tasRawForceValue")
  if rawForceValue and rawForceValue ~= 0 then
    pcall(writeInteger, rawForceValue, -1)
  end
  local rawForceCaller = safeGetAddress("tasRawForceCaller")
  if rawForceCaller and rawForceCaller ~= 0 then
    pcall(writeInteger, rawForceCaller, 0)
  end
  local rawFrameMode = safeGetAddress("tasRawFrameMode")
  if rawFrameMode and rawFrameMode ~= 0 then
    pcall(writeInteger, rawFrameMode, 0)
  end
  local rawWmMode = safeGetAddress("tasRawWmMode")
  if rawWmMode and rawWmMode ~= 0 then
    pcall(writeInteger, rawWmMode, 0)
  end
  local rawWmMask = safeGetAddress("tasRawWmMask")
  if rawWmMask and rawWmMask ~= 0 then
    pcall(writeInteger, rawWmMask, 1)
  end
  local rawWmInCall = safeGetAddress("tasRawWmInCall")
  if rawWmInCall and rawWmInCall ~= 0 then
    pcall(writeInteger, rawWmInCall, 0)
  end
  local rawWmEntry = safeGetAddress("tasRawWmEntryCount")
  if rawWmEntry and rawWmEntry ~= 0 then
    pcall(writeInteger, rawWmEntry, 0)
  end
  local rawWmCap = safeGetAddress("tasRawWmMsgCap")
  if rawWmCap and rawWmCap ~= 0 then
    pcall(writeInteger, rawWmCap, 0)
  end
  local rawWmPath = safeGetAddress("tasRawWmPath")
  if rawWmPath and rawWmPath ~= 0 then
    pcall(writeInteger, rawWmPath, 0)
  end
  local rawWmThis = safeGetAddress("tasRawWmThis")
  if rawWmThis and rawWmThis ~= 0 then
    pcall(writeInteger, rawWmThis, 0)
  end
  local rawWmArg4 = safeGetAddress("tasRawWmArg4")
  if rawWmArg4 and rawWmArg4 ~= 0 then
    pcall(writeInteger, rawWmArg4, 0)
  end
  local rawWmArg5 = safeGetAddress("tasRawWmArg5")
  if rawWmArg5 and rawWmArg5 ~= 0 then
    pcall(writeInteger, rawWmArg5, 0)
  end
end

local function stateForceLeft(ctx, isDown)
  local ok, err = ensureStateForceHook()
  if not ok then return false, err end
  local maskAddr = safeGetAddress("tasInputForceMask")
  if not maskAddr or maskAddr == 0 then return false, "tasInputForceMask unresolved" end
  local m = readInteger(maskAddr) or 0
  if isDown then
    m = (m | 1)
  else
    m = (m & ~1)
  end
  writeInteger(maskAddr, m)
  return true, nil
end

local function readStateCallCount(keyCode)
  local cc = safeGetAddress("tasInputCallCounts")
  if not cc or cc == 0 then return 0 end
  return readInteger(cc + (keyCode * 4)) or 0
end

local function resetStateCallerTrace()
  local ok, err = ensureStateForceHook()
  if not ok then return false, err end

  local cc = safeGetAddress("tasInputCallCounts")
  local ca = safeGetAddress("tasInputCallerAddr")
  local ck = safeGetAddress("tasInputCallerKey")
  local cn = safeGetAddress("tasInputCallerCount")
  if not cc or cc == 0 then return false, "tasInputCallCounts unresolved" end
  if not ca or ca == 0 or not ck or ck == 0 or not cn or cn == 0 then
    return false, "caller-trace symbols unresolved"
  end

  for i = 0, 255 do
    writeInteger(cc + i * 4, 0)
    writeInteger(ca + i * 4, 0)
    writeBytes(ck + i, 0)
    writeInteger(cn + i * 4, 0)
  end
  return true, nil
end

local function getStateCallerStats(keyCode, limit)
  local ok, err = ensureStateForceHook()
  if not ok then return nil, err end

  local ca = safeGetAddress("tasInputCallerAddr")
  local ck = safeGetAddress("tasInputCallerKey")
  local cn = safeGetAddress("tasInputCallerCount")
  local sg = safeGetAddress("Supreme_Game.dll") or 0
  if not ca or ca == 0 or not ck or ck == 0 or not cn or cn == 0 then
    return nil, "caller-trace symbols unresolved"
  end

  local items = {}
  for i = 0, 255 do
    local count = readInteger(cn + i * 4) or 0
    if count > 0 then
      local key = readBytes(ck + i, 1) or 0
      if keyCode == nil or key == keyCode then
        local addr = readInteger(ca + i * 4) or 0
        if addr ~= 0 then
          local rel = nil
          if sg ~= 0 and addr >= sg then
            rel = addr - sg
          end
          local sym = nil
          if getNameFromAddress then
            sym = getNameFromAddress(addr)
          end
          items[#items + 1] = {
            addr = addr,
            key = key,
            count = count,
            rel = rel,
            symbol = sym
          }
        end
      end
    end
  end

  table.sort(items, function(a, b)
    if a.count ~= b.count then return a.count > b.count end
    return a.addr < b.addr
  end)

  local n = limit or 16
  if n < 1 then n = 1 end
  while #items > n do
    table.remove(items)
  end
  return items, nil
end

local function setStateForceCaller(addr)
  local ok, err = ensureStateForceHook()
  if not ok then return false, err end
  local fc = safeGetAddress("tasInputForceCaller")
  if not fc or fc == 0 then return false, "tasInputForceCaller unresolved" end
  if not addr then addr = 0 end
  writeInteger(fc, addr)
  return true, nil
end

local function getStateForceCaller()
  local fc = safeGetAddress("tasInputForceCaller")
  if not fc or fc == 0 then return 0 end
  return readInteger(fc) or 0
end

local function readRawCallCount(keyCode)
  local cc = safeGetAddress("tasRawCallCounts")
  if not cc or cc == 0 then return 0 end
  if type(keyCode) ~= "number" then return 0 end
  keyCode = math.floor(keyCode) & 0xFF
  return readInteger(cc + keyCode * 4) or 0
end

local function setRawTraceKey(keyCode)
  local ok, err = ensureRawStateHook()
  if not ok then return false, err end
  local tk = safeGetAddress("tasRawTraceKey")
  if not tk or tk == 0 then return false, "tasRawTraceKey unresolved" end
  if keyCode == nil then
    writeInteger(tk, -1)
    return true, nil
  end
  if type(keyCode) ~= "number" then return false, "keyCode must be number" end
  writeInteger(tk, math.floor(keyCode) & 0xFF)
  return true, nil
end

local function getRawTraceKey()
  local tk = safeGetAddress("tasRawTraceKey")
  if not tk or tk == 0 then return -1 end
  return readInteger(tk) or -1
end

local function resetRawStateTrace(traceKey)
  local ok, err = ensureRawStateHook()
  if not ok then return false, err end

  local cc = safeGetAddress("tasRawCallCounts")
  local ca = safeGetAddress("tasRawCallerAddr")
  local cn = safeGetAddress("tasRawCallerCount")
  local tk = safeGetAddress("tasRawTraceKey")
  if not cc or cc == 0 or not ca or ca == 0 or not cn or cn == 0 or not tk or tk == 0 then
    return false, "raw trace symbols unresolved"
  end

  for i = 0, 255 do
    writeInteger(cc + i * 4, 0)
  end
  for i = 0, RAW_CALLER_SLOTS - 1 do
    writeInteger(ca + i * 4, 0)
    writeInteger(cn + i * 4, 0)
  end

  if traceKey == nil then
    writeInteger(tk, -1)
  else
    if type(traceKey) ~= "number" then return false, "traceKey must be number" end
    writeInteger(tk, math.floor(traceKey) & 0xFF)
  end
  local ra = safeGetAddress("tasRawRetAddrLast")
  if ra and ra ~= 0 then writeInteger(ra, 0) end
  return true, nil
end

local function getRawCallerStats(limit)
  local ok, err = ensureRawStateHook()
  if not ok then return nil, err end

  local ca = safeGetAddress("tasRawCallerAddr")
  local cn = safeGetAddress("tasRawCallerCount")
  if not ca or ca == 0 or not cn or cn == 0 then
    return nil, "raw caller symbols unresolved"
  end

  local out = {}
  for i = 0, RAW_CALLER_SLOTS - 1 do
    local count = readInteger(cn + i * 4) or 0
    if count > 0 then
      local addr = readInteger(ca + i * 4) or 0
      if addr ~= 0 then
        local item = {
          addr = addr,
          count = count
        }
        if getNameFromAddress then
          item.symbol = getNameFromAddress(addr)
        end
        out[#out + 1] = item
      end
    end
  end

  table.sort(out, function(a, b)
    if a.count ~= b.count then return a.count > b.count end
    return a.addr < b.addr
  end)

  local n = limit or 16
  if n < 1 then n = 1 end
  while #out > n do
    table.remove(out)
  end
  return out, nil
end

local function setRawForce(keyCode, value, caller)
  local ok, err = ensureRawStateHook()
  if not ok then return false, err end

  local fk = safeGetAddress("tasRawForceKey")
  local fv = safeGetAddress("tasRawForceValue")
  local fc = safeGetAddress("tasRawForceCaller")
  if not fk or fk == 0 or not fv or fv == 0 or not fc or fc == 0 then
    return false, "raw force symbols unresolved"
  end

  if keyCode == nil then keyCode = KEY_LEFT.game_code end
  if type(keyCode) ~= "number" then return false, "keyCode must be number" end
  keyCode = math.floor(keyCode) & 0xFF

  if value == nil then value = -1 end
  if value ~= -1 then
    value = (value ~= 0) and 1 or 0
  end

  if caller == nil then caller = 0 end
  if type(caller) ~= "number" then return false, "caller must be number" end
  caller = math.floor(caller)

  writeInteger(fk, keyCode)
  writeInteger(fv, value)
  writeInteger(fc, caller)
  local fm = safeGetAddress("tasRawFrameMode")
  if fm and fm ~= 0 then
    writeInteger(fm, 0)
  end
  return true, nil
end

local function getRawForce()
  local fk = safeGetAddress("tasRawForceKey")
  local fv = safeGetAddress("tasRawForceValue")
  local fc = safeGetAddress("tasRawForceCaller")
  return {
    key = (fk and fk ~= 0) and (readInteger(fk) or 0) or 0,
    value = (fv and fv ~= 0) and (readInteger(fv) or -1) or -1,
    caller = (fc and fc ~= 0) and (readInteger(fc) or 0) or 0
  }
end

local function setRawFrameWindow(keyCode, startFrame, endFrame, replayStorageAddr)
  local ok, err = ensureRawStateHook()
  if not ok then return false, err end

  local fm = safeGetAddress("tasRawFrameMode")
  local fk = safeGetAddress("tasRawFrameKey")
  local fs = safeGetAddress("tasRawFrameStart")
  local fe = safeGetAddress("tasRawFrameEnd")
  local frs = safeGetAddress("tasRawReplayStorageAddr")
  if not fm or fm == 0 or not fk or fk == 0 or not fs or fs == 0 or not fe or fe == 0 or not frs or frs == 0 then
    return false, "raw frame-window symbols unresolved"
  end

  if keyCode == nil then keyCode = KEY_LEFT.game_code end
  if type(keyCode) ~= "number" then return false, "keyCode must be number" end
  keyCode = math.floor(keyCode) & 0xFF

  if type(startFrame) ~= "number" or type(endFrame) ~= "number" then
    return false, "startFrame/endFrame must be numbers"
  end
  startFrame = math.max(0, math.floor(startFrame))
  endFrame = math.max(startFrame, math.floor(endFrame))

  if type(replayStorageAddr) ~= "number" or replayStorageAddr == 0 then
    replayStorageAddr = select(1, resolveReplayStorageAddress())
  end
  if type(replayStorageAddr) ~= "number" or replayStorageAddr == 0 then
    return false, "replay storage pointer unresolved"
  end

  writeInteger(fk, keyCode)
  writeInteger(fs, startFrame)
  writeInteger(fe, endFrame)
  writeInteger(frs, replayStorageAddr)
  writeInteger(fm, 1)

  -- Disable one-shot force mode while frame mode is active.
  local fv = safeGetAddress("tasRawForceValue")
  if fv and fv ~= 0 then
    writeInteger(fv, -1)
  end
  local wmm = safeGetAddress("tasRawWmMode")
  if wmm and wmm ~= 0 then
    writeInteger(wmm, 0)
  end
  return true, nil
end

local function clearRawFrameWindow()
  local fm = safeGetAddress("tasRawFrameMode")
  local fs = safeGetAddress("tasRawFrameStart")
  local fe = safeGetAddress("tasRawFrameEnd")
  local frs = safeGetAddress("tasRawReplayStorageAddr")
  if fm and fm ~= 0 then writeInteger(fm, 0) end
  if fs and fs ~= 0 then writeInteger(fs, 0) end
  if fe and fe ~= 0 then writeInteger(fe, 0) end
  if frs and frs ~= 0 then writeInteger(frs, 0) end
  return true, nil
end

local function getRawFrameWindow()
  local fm = safeGetAddress("tasRawFrameMode")
  local fk = safeGetAddress("tasRawFrameKey")
  local fs = safeGetAddress("tasRawFrameStart")
  local fe = safeGetAddress("tasRawFrameEnd")
  local frs = safeGetAddress("tasRawReplayStorageAddr")
  return {
    enabled = (fm and fm ~= 0) and ((readInteger(fm) or 0) ~= 0) or false,
    key = (fk and fk ~= 0) and (readInteger(fk) or 0) or 0,
    startFrame = (fs and fs ~= 0) and (readInteger(fs) or 0) or 0,
    endFrame = (fe and fe ~= 0) and (readInteger(fe) or 0) or 0,
    replayStorageAddr = (frs and frs ~= 0) and (readInteger(frs) or 0) or 0
  }
end

local function setRawWmFrameWindow(startFrame, endFrame, replayStorageAddr, mode, msgCapAddr, mask, burstMask, burstFrames)
  local ok, err = ensureRawStateHook()
  if not ok then return false, err end

  local wmm = safeGetAddress("tasRawWmMode")
  local wmk = safeGetAddress("tasRawWmMask")
  local wmb = safeGetAddress("tasRawWmBurstMask")
  local wmf = safeGetAddress("tasRawWmBurstFrames")
  local wms = safeGetAddress("tasRawWmStart")
  local wme = safeGetAddress("tasRawWmEnd")
  local wmp = safeGetAddress("tasRawWmPrev")
  local wmd = safeGetAddress("tasRawWmDesired")
  local wmi = safeGetAddress("tasRawWmInCall")
  local wmc = safeGetAddress("tasRawWmEntryCount")
  local wmcCap = safeGetAddress("tasRawWmMsgCap")
  local wmpath = safeGetAddress("tasRawWmPath")
  local frs = safeGetAddress("tasRawReplayStorageAddr")
  if not wmm or wmm == 0 or not wmk or wmk == 0 or
     not wmb or wmb == 0 or not wmf or wmf == 0 or
     not wms or wms == 0 or not wme or wme == 0 or
     not wmp or wmp == 0 or not wmd or wmd == 0 or not wmi or wmi == 0 or
     not wmc or wmc == 0 or
     not wmcCap or wmcCap == 0 or
     not wmpath or wmpath == 0 or
     not frs or frs == 0 then
    return false, "raw WM frame-window symbols unresolved"
  end

  if type(startFrame) ~= "number" or type(endFrame) ~= "number" then
    return false, "startFrame/endFrame must be numbers"
  end
  startFrame = math.max(0, math.floor(startFrame))
  endFrame = math.max(startFrame, math.floor(endFrame))

  local replaySource = "provided"
  if type(replayStorageAddr) ~= "number" or replayStorageAddr == 0 then
    replayStorageAddr, replaySource = resolveReplayStorageAddress()
  end
  if type(replayStorageAddr) ~= "number" or replayStorageAddr == 0 then
    return false, "replay storage pointer unresolved"
  end

  writeInteger(frs, replayStorageAddr)
  writeInteger(wms, startFrame)
  writeInteger(wme, endFrame)
  local maskValue = (type(mask) == "number") and math.floor(mask) or 1
  maskValue = maskValue & 0x3F
  writeInteger(wmk, maskValue)
  local burstMaskValue = (type(burstMask) == "number") and math.floor(burstMask) or 0
  burstMaskValue = burstMaskValue & 0x3F
  writeInteger(wmb, burstMaskValue)
  local burstFrameCount = (type(burstFrames) == "number") and math.floor(burstFrames) or 0
  if burstFrameCount < 0 then burstFrameCount = 0 end
  writeInteger(wmf, burstFrameCount)
  writeInteger(wmp, 0)
  writeInteger(wmd, 0)
  writeInteger(wmi, 0)
  writeInteger(wmc, 0)
  writeInteger(wmcCap, (type(msgCapAddr) == "number") and msgCapAddr or 0)
  writeInteger(wmpath, 0)
  local modeValue = (type(mode) == "number") and math.floor(mode) or 1
  if modeValue ~= 2 then modeValue = 1 end
  writeInteger(wmm, modeValue)

  -- Disable raw state-force/window modes while WM-window mode is active.
  local fm = safeGetAddress("tasRawFrameMode")
  local fv = safeGetAddress("tasRawForceValue")
  if fm and fm ~= 0 then
    writeInteger(fm, 0)
  end
  if fv and fv ~= 0 then
    writeInteger(fv, -1)
  end
  return true, nil, replayStorageAddr, replaySource
end

local function clearRawWmFrameWindow()
  local wmm = safeGetAddress("tasRawWmMode")
  local wmk = safeGetAddress("tasRawWmMask")
  local wmb = safeGetAddress("tasRawWmBurstMask")
  local wmf = safeGetAddress("tasRawWmBurstFrames")
  local wms = safeGetAddress("tasRawWmStart")
  local wme = safeGetAddress("tasRawWmEnd")
  local wmp = safeGetAddress("tasRawWmPrev")
  local wmd = safeGetAddress("tasRawWmDesired")
  local wmi = safeGetAddress("tasRawWmInCall")
  local wmc = safeGetAddress("tasRawWmEntryCount")
  local wmcCap = safeGetAddress("tasRawWmMsgCap")
  local wmpath = safeGetAddress("tasRawWmPath")
  local wmthis = safeGetAddress("tasRawWmThis")
  local wmarg4 = safeGetAddress("tasRawWmArg4")
  local wmarg5 = safeGetAddress("tasRawWmArg5")
  if wmm and wmm ~= 0 then writeInteger(wmm, 0) end
  if wmk and wmk ~= 0 then writeInteger(wmk, 1) end
  if wmb and wmb ~= 0 then writeInteger(wmb, 0) end
  if wmf and wmf ~= 0 then writeInteger(wmf, 0) end
  if wms and wms ~= 0 then writeInteger(wms, 0) end
  if wme and wme ~= 0 then writeInteger(wme, 0) end
  if wmp and wmp ~= 0 then writeInteger(wmp, 0) end
  if wmd and wmd ~= 0 then writeInteger(wmd, 0) end
  if wmi and wmi ~= 0 then writeInteger(wmi, 0) end
  if wmc and wmc ~= 0 then writeInteger(wmc, 0) end
  if wmcCap and wmcCap ~= 0 then writeInteger(wmcCap, 0) end
  if wmpath and wmpath ~= 0 then writeInteger(wmpath, 0) end
  if wmthis and wmthis ~= 0 then writeInteger(wmthis, 0) end
  if wmarg4 and wmarg4 ~= 0 then writeInteger(wmarg4, 0) end
  if wmarg5 and wmarg5 ~= 0 then writeInteger(wmarg5, 0) end
  return true, nil
end

local function getRawWmFrameWindow()
  local wmm = safeGetAddress("tasRawWmMode")
  local wmk = safeGetAddress("tasRawWmMask")
  local wms = safeGetAddress("tasRawWmStart")
  local wme = safeGetAddress("tasRawWmEnd")
  local wmp = safeGetAddress("tasRawWmPrev")
  local wmd = safeGetAddress("tasRawWmDesired")
  local wmi = safeGetAddress("tasRawWmInCall")
  local wmc = safeGetAddress("tasRawWmEntryCount")
  local wmcCap = safeGetAddress("tasRawWmMsgCap")
  local wmpath = safeGetAddress("tasRawWmPath")
  local frs = safeGetAddress("tasRawReplayStorageAddr")
  local modeValue = (wmm and wmm ~= 0) and (readInteger(wmm) or 0) or 0
  return {
    enabled = modeValue ~= 0,
    mode = modeValue,
    mask = (wmk and wmk ~= 0) and (readInteger(wmk) or 0) or 0,
    startFrame = (wms and wms ~= 0) and (readInteger(wms) or 0) or 0,
    endFrame = (wme and wme ~= 0) and (readInteger(wme) or 0) or 0,
    prev = (wmp and wmp ~= 0) and (readInteger(wmp) or 0) or 0,
    desired = (wmd and wmd ~= 0) and (readInteger(wmd) or 0) or 0,
    inCall = (wmi and wmi ~= 0) and (readInteger(wmi) or 0) or 0,
    entryCount = (wmc and wmc ~= 0) and (readInteger(wmc) or 0) or 0,
    msgCapAddr = (wmcCap and wmcCap ~= 0) and (readInteger(wmcCap) or 0) or 0,
    lastPath = (wmpath and wmpath ~= 0) and (readInteger(wmpath) or 0) or 0,
    replayStorageAddr = (frs and frs ~= 0) and (readInteger(frs) or 0) or 0
  }
end

local function hasRawFrameTrace()
  local trp = safeGetAddress("tasRawFrameTracePos")
  local trl = safeGetAddress("tasRawFrameTraceLastFrame")
  local trf = safeGetAddress("tasRawFrameTraceFrame")
  local trx = safeGetAddress("tasRawFrameTraceX")
  local try_ = safeGetAddress("tasRawFrameTraceY")
  local trz = safeGetAddress("tasRawFrameTraceZ")
  local trg = safeGetAddress("tasRawFrameTraceGame")
  local trv = safeGetAddress("tasRawFrameTraceVk")
  return ((trp and trp ~= 0) and (trl and trl ~= 0) and
          (trf and trf ~= 0) and (trx and trx ~= 0) and
          (try_ and try_ ~= 0) and (trz and trz ~= 0) and
          (trg and trg ~= 0) and (trv and trv ~= 0)) and true or false
end

local function setRawReplayStorageAddr(replayStorageAddr)
  local ok, err = ensureRawStateHook()
  if not ok then return false, err end
  local frs = safeGetAddress("tasRawReplayStorageAddr")
  if not frs or frs == 0 then return false, "tasRawReplayStorageAddr unresolved" end
  if type(replayStorageAddr) ~= "number" or replayStorageAddr == 0 then
    replayStorageAddr = select(1, resolveReplayStorageAddress())
  end
  if type(replayStorageAddr) ~= "number" or replayStorageAddr == 0 then
    return false, "replay storage pointer unresolved"
  end
  writeInteger(frs, replayStorageAddr)
  return true, nil
end

local function resetRawFrameTrace(replayStorageAddr)
  local ok, err = ensureRawStateHook()
  if not ok then return false, err end
  if replayStorageAddr ~= nil then
    local okSet, errSet = setRawReplayStorageAddr(replayStorageAddr)
    if not okSet then return false, errSet end
  end
  local trp = safeGetAddress("tasRawFrameTracePos")
  local trl = safeGetAddress("tasRawFrameTraceLastFrame")
  if not trp or trp == 0 or not trl or trl == 0 then
    return false, "raw frame trace symbols unresolved"
  end
  writeInteger(trp, 0)
  writeInteger(trl, -1)
  return true, nil
end

local function readRawFrameTraceSamples(startFrame, endFrame, limit)
  if not hasRawFrameTrace() then
    return nil, "raw frame trace unavailable"
  end

  local trp = safeGetAddress("tasRawFrameTracePos")
  local trf = safeGetAddress("tasRawFrameTraceFrame")
  local trx = safeGetAddress("tasRawFrameTraceX")
  local try_ = safeGetAddress("tasRawFrameTraceY")
  local trz = safeGetAddress("tasRawFrameTraceZ")
  local trg = safeGetAddress("tasRawFrameTraceGame")
  local trv = safeGetAddress("tasRawFrameTraceVk")

  local total = readInteger(trp) or 0
  if total < 0 then total = 0 end
  local n = limit or total
  if n > total then n = total end
  if n > REPLAY_TRACE_SLOTS then n = REPLAY_TRACE_SLOTS end
  if n < 0 then n = 0 end
  local startSeq = total - n
  if startSeq < 0 then startSeq = 0 end

  local useRange = (type(startFrame) == "number" and type(endFrame) == "number")
  local out = {}
  for seq = startSeq, total - 1 do
    local idx = seq % REPLAY_TRACE_SLOTS
    local fr = readInteger(trf + idx * 4) or 0
    if (not useRange) or (fr >= startFrame and fr <= endFrame) then
      out[#out + 1] = {
        frame = fr,
        phase = "rawtrace",
        idx = #out,
        g = readInteger(trg + idx * 4) or 0,
        v = readInteger(trv + idx * 4) or 0,
        x = readFloat(trx + idx * 4) or 0,
        y = readFloat(try_ + idx * 4) or 0,
        z = readFloat(trz + idx * 4) or 0
      }
    end
  end
  return out, nil
end

local function rawStateForceLeft(ctx, isDown)
  local _ = ctx
  return setRawForce(KEY_LEFT.game_code, isDown and 1 or 0, 0)
end

local function rawStateForceVkLeft(ctx, isDown)
  local _ = ctx
  return setRawForce(KEY_LEFT.vk, isDown and 1 or 0, 0)
end

local function rawFrameWindowLeftPrepare(ctx, targetStartFrame, targetEndFrame, stats)
  local _ = ctx
  local storageAddr, storageSource = resolveReplayStorageAddress()
  local ok, err = setRawFrameWindow(KEY_LEFT.game_code, targetStartFrame, targetEndFrame, storageAddr)
  if not ok then
    return false, err
  end
  if type(stats) == "table" then
    stats.rawFrameWindowSource = storageSource
    stats.rawFrameWindowStorage = storageAddr or 0
    if stats.downInjectFrame < 0 then
      stats.downInjectFrame = targetStartFrame or -1
    end
    if stats.upInjectFrame < 0 and type(targetEndFrame) == "number" then
      stats.upInjectFrame = targetEndFrame + 1
    end
  end
  return true, nil
end

local function rawFrameWindowCleanup()
  return clearRawFrameWindow()
end

local function rawWmFrameWindowLeftPrepare(ctx, targetStartFrame, targetEndFrame, stats)
  local _ = ctx
  pcall(ensureWmThisCaptureHook)
  local ok, err, storageAddr, storageSource = setRawWmFrameWindow(
    targetStartFrame,
    targetEndFrame,
    nil,
    1,
    0,
    INPUT_MASK.LEFT
  )
  if not ok then
    return false, err
  end
  if type(stats) == "table" then
    stats.rawWmFrameWindowSource = storageSource
    stats.rawWmFrameWindowStorage = storageAddr or 0
    if stats.downInjectFrame < 0 then
      stats.downInjectFrame = targetStartFrame or -1
    end
    if stats.upInjectFrame < 0 and type(targetEndFrame) == "number" then
      stats.upInjectFrame = targetEndFrame + 1
    end
  end
  return true, nil
end

local function setupRawWmFullFrameWindowMask(mask, targetStartFrame, targetEndFrame, stats)
  local maskValue = (type(mask) == "number") and (math.floor(mask) & 0x3F) or INPUT_MASK.LEFT
  local okCap, errCap = ensureWinMsgHook()
  if not okCap then
    return false, "winmsg cap hook failed: " .. tostring(errCap)
  end
  local capAddr = resolveTasMsgCapAddr()
  local ok, err, storageAddr, storageSource = setRawWmFrameWindow(
    targetStartFrame,
    targetEndFrame,
    nil,
    2,
    capAddr,
    maskValue
  )
  if not ok then
    return false, err
  end
  if type(stats) == "table" then
    stats.rawWmFrameWindowSource = storageSource
    stats.rawWmFrameWindowStorage = storageAddr or 0
    stats.rawWmFrameWindowMode = 2
    stats.rawWmFrameWindowMask = maskValue
    stats.rawWmMsgCapAddr = capAddr or 0
    if stats.downInjectFrame < 0 then
      stats.downInjectFrame = targetStartFrame or -1
    end
    if stats.upInjectFrame < 0 and type(targetEndFrame) == "number" then
      stats.upInjectFrame = targetEndFrame + 1
    end
  end
  return true, nil
end

local function rawWmFullFrameWindowLeftPrepare(ctx, targetStartFrame, targetEndFrame, stats)
  return setupRawWmFullFrameWindowMask(INPUT_MASK.LEFT, targetStartFrame, targetEndFrame, stats)
end

local function makeRawWmFullMaskPrepare(mask)
  local maskValue = (type(mask) == "number") and (math.floor(mask) & 0x3F) or INPUT_MASK.LEFT
  return function(_, targetStartFrame, targetEndFrame, stats)
    return setupRawWmFullFrameWindowMask(maskValue, targetStartFrame, targetEndFrame, stats)
  end
end

local function rawWmFrameWindowCleanup()
  return clearRawWmFrameWindow()
end

local function resetDispatchTrace()
  local ok, err = ensureDispatchTraceHook()
  if not ok then return false, err end

  local storageAddr = safeGetAddress("tasDispReplayStorageAddr")
  local pos = safeGetAddress("tasDispTracePos")
  local fr = safeGetAddress("tasDispTraceFrame")
  local tk = safeGetAddress("tasDispTraceTick")
  local l = safeGetAddress("tasDispTraceListener")
  local f = safeGetAddress("tasDispTraceFn")
  local a0 = safeGetAddress("tasDispTraceArg0")
  local a1 = safeGetAddress("tasDispTraceArg1")
  local a2 = safeGetAddress("tasDispTraceArg2")
  local a3 = safeGetAddress("tasDispTraceArg3")
  if not storageAddr or not pos or not fr or not tk or
     not l or not f or not a0 or not a1 or not a2 or not a3 or
     storageAddr == 0 or pos == 0 or fr == 0 or tk == 0 or
     l == 0 or f == 0 or a0 == 0 or a1 == 0 or a2 == 0 or a3 == 0 then
    return false, "dispatch trace symbols unresolved"
  end

  local replayStorageAddr, replayStorageSource = resolveReplayStorageAddress()
  writeInteger(storageAddr, replayStorageAddr or 0)
  lastDispatchTraceFrameSource = tostring(replayStorageSource or "none")

  writeInteger(pos, 0)
  for i = 0, DISPATCH_TRACE_SLOTS - 1 do
    writeInteger(fr + i * 4, 0)
    writeInteger(tk + i * 4, 0)
    writeInteger(l + i * 4, 0)
    writeInteger(f + i * 4, 0)
    writeInteger(a0 + i * 4, 0)
    writeInteger(a1 + i * 4, 0)
    writeInteger(a2 + i * 4, 0)
    writeInteger(a3 + i * 4, 0)
  end
  return true, nil
end

local function getDispatchTrace(limit)
  local ok, err = ensureDispatchTraceHook()
  if not ok then return nil, err end

  local posAddr = safeGetAddress("tasDispTracePos")
  local fr = safeGetAddress("tasDispTraceFrame")
  local tk = safeGetAddress("tasDispTraceTick")
  local l = safeGetAddress("tasDispTraceListener")
  local f = safeGetAddress("tasDispTraceFn")
  local a0 = safeGetAddress("tasDispTraceArg0")
  local a1 = safeGetAddress("tasDispTraceArg1")
  local a2 = safeGetAddress("tasDispTraceArg2")
  local a3 = safeGetAddress("tasDispTraceArg3")
  if not posAddr or not fr or not tk or
     not l or not f or not a0 or not a1 or not a2 or not a3 or
     posAddr == 0 or fr == 0 or tk == 0 or
     l == 0 or f == 0 or a0 == 0 or a1 == 0 or a2 == 0 or a3 == 0 then
    return nil, "dispatch trace symbols unresolved"
  end

  local total = readInteger(posAddr) or 0
  local n = limit or 128
  if n < 1 then n = 1 end
  if n > DISPATCH_TRACE_SLOTS then n = DISPATCH_TRACE_SLOTS end
  if n > total then n = total end

  local out = {
    total = total,
    frameSource = lastDispatchTraceFrameSource,
    items = {}
  }

  local start = total - n
  if start < 0 then start = 0 end
  for seq = start, total - 1 do
    local idx = seq % DISPATCH_TRACE_SLOTS
    local frame = readInteger(fr + idx * 4) or 0
    local tick = readInteger(tk + idx * 4) or 0
    local li = readInteger(l + idx * 4) or 0
    local fn = readInteger(f + idx * 4) or 0
    local p0 = readInteger(a0 + idx * 4) or 0
    local p1 = readInteger(a1 + idx * 4) or 0
    local p2 = readInteger(a2 + idx * 4) or 0
    local p3 = readInteger(a3 + idx * 4) or 0
    if li ~= 0 or fn ~= 0 or p0 ~= 0 or p1 ~= 0 or p2 ~= 0 or p3 ~= 0 then
      out.items[#out.items + 1] = {
        seq = seq,
        idx = idx,
        frame = frame,
        tick = tick,
        listener = li,
        fn = fn,
        arg0 = p0,
        arg1 = p1,
        arg2 = p2,
        arg3 = p3
      }
    end
  end
  return out, nil
end

local function getDispatchSummary(limit)
  local trace, err = getDispatchTrace(DISPATCH_TRACE_SLOTS)
  if not trace then return nil, err end

  local grouped = {}
  for _, e in ipairs(trace.items) do
    local key = string.format("%08X:%08X:%08X:%08X", e.listener, e.fn, e.arg0, e.arg1)
    local row = grouped[key]
    if not row then
      row = {
        listener = e.listener,
        fn = e.fn,
        arg0 = e.arg0,
        arg1 = e.arg1,
        count = 0
      }
      grouped[key] = row
    end
    row.count = row.count + 1
  end

  local out = {}
  for _, row in pairs(grouped) do
    if getNameFromAddress then
      row.listenerSymbol = getNameFromAddress(row.listener)
      row.fnSymbol = getNameFromAddress(row.fn)
    end
    out[#out + 1] = row
  end

  table.sort(out, function(a, b)
    if a.count ~= b.count then return a.count > b.count end
    if a.listener ~= b.listener then return a.listener < b.listener end
    return a.fn < b.fn
  end)

  local n = limit or 24
  if n < 1 then n = 1 end
  while #out > n do
    table.remove(out)
  end
  return {
    total = trace.total,
    frameSource = trace.frameSource,
    rows = out
  }, nil
end

local function pumpThreadWmLeft(ctx, isDown)
  local ok, err = ensurePumpThreadHook()
  if not ok then return false, err end
  local flag = safeGetAddress("tasPumpForceLeft")
  local mode = safeGetAddress("tasPumpMode")
  if not flag or flag == 0 then return false, "tasPumpForceLeft unresolved" end
  writeInteger(flag, isDown and 1 or 0)
  if mode and mode ~= 0 then
    writeInteger(mode, 1)
  end
  return true, nil
end

local function setPumpFrameWindow(startFrame, endFrame, replayStorageAddr)
  local ok, err = ensurePumpThreadHook()
  if not ok then return false, err end

  local mode = safeGetAddress("tasPumpMode")
  local flag = safeGetAddress("tasPumpForceLeft")
  local prev = safeGetAddress("tasPumpPrevLeft")
  local startAddr = safeGetAddress("tasPumpStartFrame")
  local endAddr = safeGetAddress("tasPumpEndFrame")
  local replayAddr = safeGetAddress("tasPumpReplayStorageAddr")
  local desired = safeGetAddress("tasPumpDesiredLeft")
  local entryCount = safeGetAddress("tasPumpEntryCount")
  if not mode or mode == 0 or not flag or flag == 0 or
     not prev or prev == 0 or not startAddr or startAddr == 0 or
     not endAddr or endAddr == 0 or not replayAddr or replayAddr == 0 or
     not desired or desired == 0 or
     not entryCount or entryCount == 0 then
    return false, "pump frame-window symbols unresolved"
  end

  if type(startFrame) ~= "number" or type(endFrame) ~= "number" then
    return false, "startFrame/endFrame must be numbers"
  end
  startFrame = math.max(0, math.floor(startFrame))
  endFrame = math.max(startFrame, math.floor(endFrame))

  local replaySource = "provided"
  if type(replayStorageAddr) ~= "number" or replayStorageAddr == 0 then
    replayStorageAddr, replaySource = resolveReplayStorageAddress()
  end
  if type(replayStorageAddr) ~= "number" or replayStorageAddr == 0 then
    return false, "replay storage pointer unresolved"
  end

  writeInteger(replayAddr, replayStorageAddr)
  writeInteger(startAddr, startFrame)
  writeInteger(endAddr, endFrame)
  writeInteger(flag, 0)
  writeInteger(desired, 0)
  writeInteger(prev, 0)
  writeInteger(entryCount, 0)
  writeInteger(mode, 2)
  return true, nil, replayStorageAddr, replaySource
end

local function clearPumpFrameWindow()
  local mode = safeGetAddress("tasPumpMode")
  local flag = safeGetAddress("tasPumpForceLeft")
  local prev = safeGetAddress("tasPumpPrevLeft")
  local startAddr = safeGetAddress("tasPumpStartFrame")
  local endAddr = safeGetAddress("tasPumpEndFrame")
  local replayAddr = safeGetAddress("tasPumpReplayStorageAddr")
  local desired = safeGetAddress("tasPumpDesiredLeft")
  local entryCount = safeGetAddress("tasPumpEntryCount")
  if mode and mode ~= 0 then writeInteger(mode, 0) end
  if flag and flag ~= 0 then writeInteger(flag, 0) end
  if prev and prev ~= 0 then writeInteger(prev, 0) end
  if startAddr and startAddr ~= 0 then writeInteger(startAddr, 0) end
  if endAddr and endAddr ~= 0 then writeInteger(endAddr, 0) end
  if replayAddr and replayAddr ~= 0 then writeInteger(replayAddr, 0) end
  if desired and desired ~= 0 then writeInteger(desired, 0) end
  if entryCount and entryCount ~= 0 then writeInteger(entryCount, 0) end
  return true, nil
end

local function getPumpFrameWindow()
  local mode = safeGetAddress("tasPumpMode")
  local flag = safeGetAddress("tasPumpForceLeft")
  local prev = safeGetAddress("tasPumpPrevLeft")
  local startAddr = safeGetAddress("tasPumpStartFrame")
  local endAddr = safeGetAddress("tasPumpEndFrame")
  local replayAddr = safeGetAddress("tasPumpReplayStorageAddr")
  local desired = safeGetAddress("tasPumpDesiredLeft")
  local entryCount = safeGetAddress("tasPumpEntryCount")
  local modeValue = (mode and mode ~= 0) and (readInteger(mode) or 0) or 0
  return {
    mode = modeValue,
    enabled = (modeValue == 2),
    force = (flag and flag ~= 0) and (readInteger(flag) or 0) or 0,
    prev = (prev and prev ~= 0) and (readInteger(prev) or 0) or 0,
    desired = (desired and desired ~= 0) and (readInteger(desired) or 0) or 0,
    entryCount = (entryCount and entryCount ~= 0) and (readInteger(entryCount) or 0) or 0,
    startFrame = (startAddr and startAddr ~= 0) and (readInteger(startAddr) or 0) or 0,
    endFrame = (endAddr and endAddr ~= 0) and (readInteger(endAddr) or 0) or 0,
    replayStorageAddr = (replayAddr and replayAddr ~= 0) and (readInteger(replayAddr) or 0) or 0
  }
end

local function pumpFrameWindowLeftPrepare(ctx, targetStartFrame, targetEndFrame, stats)
  local _ = ctx
  local ok, err, storageAddr, storageSource = setPumpFrameWindow(targetStartFrame, targetEndFrame, nil)
  if not ok then
    return false, err
  end
  if type(stats) == "table" then
    stats.pumpFrameWindowSource = storageSource
    stats.pumpFrameWindowStorage = storageAddr or 0
    if stats.downInjectFrame < 0 then
      stats.downInjectFrame = targetStartFrame or -1
    end
    if stats.upInjectFrame < 0 and type(targetEndFrame) == "number" then
      stats.upInjectFrame = targetEndFrame + 1
    end
  end
  return true, nil
end

local function pumpFrameWindowCleanup()
  return clearPumpFrameWindow()
end

local methods = {
  {
    id = "baseline_none",
    label = "0. Baseline (no input)"
  },
  {
    id = "post_once",
    label = "1. PostMessage (keydown once)",
    onHold = function(ctx, i) if i == 0 then return postLeft(ctx, true) end return true, nil end,
    onRelease = function(ctx) return postLeft(ctx, false) end
  },
  {
    id = "post_repeat",
    label = "2. PostMessage (keydown repeat, throttled)",
    onHold = function(ctx, i, holdFramesToRun)
      -- Avoid sending a fresh keydown on the same frame that release keyup is emitted.
      local isFinalHoldFrame = holdFramesToRun and (i >= (holdFramesToRun - 1))
      if (i % POST_REPEAT_EVERY_N_FRAMES) == 0 and not isFinalHoldFrame then
        return postLeft(ctx, true)
      end
      return true, nil
    end,
    onRelease = function(ctx) return postLeft(ctx, false) end
  },
  {
    id = "send_once",
    label = "3. SendMessage (keydown once)",
    onHold = function(ctx, i) if i == 0 then return sendLeft(ctx, true) end return true, nil end,
    onRelease = function(ctx) return sendLeft(ctx, false) end
  },
  {
    id = "keybd_once",
    label = "4. keybd_event (keydown once)",
    onHold = function(ctx, i) if i == 0 then return keybdLeft(ctx, true) end return true, nil end,
    onRelease = function(ctx) return keybdLeft(ctx, false) end
  },
  {
    id = "buf_gamecode",
    label = "5. Buffer write [buf+0x3A] each frame",
    onHold = function(ctx) return writeBufferGameCode(ctx, true) end,
    onRelease = function(ctx) return writeBufferGameCode(ctx, false) end
  },
  {
    id = "buf_vk",
    label = "6. Buffer write [buf+0x25] each frame",
    onHold = function(ctx) return writeBufferVK(ctx, true) end,
    onRelease = function(ctx) return writeBufferVK(ctx, false) end
  },
  {
    id = "buf_both",
    label = "7. Buffer write both offsets each frame",
    onHold = function(ctx) return writeBufferBoth(ctx, true) end,
    onRelease = function(ctx) return writeBufferBoth(ctx, false) end
  },
  {
    id = "remap_mem_once",
    label = "8. Remap slot mem write once (inputObj+0x30)",
    onHold = function(ctx, i) if i == 0 then return writeRemapSlot(ctx, true) end return true, nil end,
    onRelease = function(ctx) return writeRemapSlot(ctx, false) end
  },
  {
    id = "remap_mem_repeat",
    label = "9. Remap slot mem write every frame",
    onHold = function(ctx) return writeRemapSlot(ctx, true) end,
    onRelease = function(ctx) return writeRemapSlot(ctx, false) end
  },
  {
    id = "wm_handler_once",
    label = "10. Direct WM handler call (executeMethod once)",
    risky = true,
    onHold = function(ctx, i) if i == 0 then return wmHandlerLeft(ctx, true) end return true, nil end,
    onRelease = function(ctx) return wmHandlerLeft(ctx, false) end
  },
  {
    id = "wm_full_once",
    label = "17. Full WinMsg handler call (+1830) once",
    risky = true,
    onHold = function(ctx, i) if i == 0 then return wmFullMsgLeft(ctx, true) end return true, nil end,
    onRelease = function(ctx) return wmFullMsgLeft(ctx, false) end
  },
  {
    id = "wm_full_repeat",
    label = "18. Full WinMsg handler call (+1830) every frame",
    risky = true,
    onHold = function(ctx) return wmFullMsgLeft(ctx, true) end,
    onRelease = function(ctx) return wmFullMsgLeft(ctx, false) end
  },
  {
    id = "remap_call_once",
    label = "11. Remap writer call FUN_100d0be0 once",
    onHold = function(ctx, i) if i == 0 then return callRemapWrite(ctx, true) end return true, nil end,
    onRelease = function(ctx) return callRemapWrite(ctx, false) end
  },
  {
    id = "buf_dispatch_once",
    label = "12. Buffer + EventDispatch (executeMethod once)",
    risky = true,
    onHold = function(ctx, i) if i == 0 then return bufferPlusDispatch(ctx, true) end return true, nil end,
    onRelease = function(ctx) return bufferPlusDispatch(ctx, false) end
  },
  {
    id = "state_hook_force",
    label = "13. Hook State() force LEFT (game-thread read path)",
    risky = true,
    onHold = function(ctx, i) if i == 0 then return stateForceLeft(ctx, true) end return true, nil end,
    onRelease = function(ctx) return stateForceLeft(ctx, false) end
  },
  {
    id = "pump_hook_wm",
    label = "14. Pump-thread WM handler transition (no queue)",
    risky = true,
    onHold = function(ctx, i) if i == 0 then return pumpThreadWmLeft(ctx, true) end return true, nil end,
    onRelease = function(ctx) return pumpThreadWmLeft(ctx, false) end
  },
  {
    id = "pump_frame_window_wm",
    label = "20. Pump-thread WM frame-window LEFT (replay-timed)",
    risky = true,
    onPrepare = function(ctx, startFrame, endFrame, stats)
      return pumpFrameWindowLeftPrepare(ctx, startFrame, endFrame, stats)
    end,
    onCleanup = function()
      return pumpFrameWindowCleanup()
    end
  },
  {
    id = "raw_state_force",
    label = "15. Raw backend State(vtbl+0x14) force LEFT",
    risky = true,
    onHold = function(ctx, i) if i == 0 then return rawStateForceLeft(ctx, true) end return true, nil end,
    onRelease = function(ctx) return rawStateForceLeft(ctx, false) end
  },
  {
    id = "raw_state_force_vk",
    label = "16. Raw backend State(vtbl+0x14) force VK_LEFT",
    risky = true,
    onHold = function(ctx, i) if i == 0 then return rawStateForceVkLeft(ctx, true) end return true, nil end,
    onRelease = function(ctx) return rawStateForceVkLeft(ctx, false) end
  },
  {
    id = "raw_frame_window_left",
    label = "19. Raw backend State frame-window LEFT (replay-timed)",
    risky = true,
    onPrepare = function(ctx, startFrame, endFrame, stats)
      return rawFrameWindowLeftPrepare(ctx, startFrame, endFrame, stats)
    end,
    onCleanup = function()
      return rawFrameWindowCleanup()
    end
  },
  {
    id = "raw_wm_frame_window_left",
    label = "21. Raw-state hook WM frame-window LEFT (legacy fallback)",
    risky = true,
    onPrepare = function(ctx, startFrame, endFrame, stats)
      return rawWmFrameWindowLeftPrepare(ctx, startFrame, endFrame, stats)
    end,
    onCleanup = function()
      return rawWmFrameWindowCleanup()
    end
  },
  {
    id = "raw_wm_full_frame_window_left",
    label = "22. Raw-state hook FULL-WM frame-window LEFT (PRIMARY)",
    risky = true,
    onPrepare = function(ctx, startFrame, endFrame, stats)
      return rawWmFullFrameWindowLeftPrepare(ctx, startFrame, endFrame, stats)
    end,
    onCleanup = function()
      return rawWmFrameWindowCleanup()
    end
  },
  {
    id = "post_w_frame_window_left",
    label = "22P. PostMessageW frame-window LEFT (JITTER PROBE)",
    onHold = function(ctx, i)
      if i == 0 then return postLeftW(ctx, true) end
      return true, nil
    end,
    onRelease = function(ctx)
      return postLeftW(ctx, false)
    end
  },
  {
    id = "post_w_frame_window_shift_left",
    label = "22PShiftL. PostMessageW frame-window SHIFT+LEFT",
    onHold = function(ctx, i)
      if i == 0 then return postMaskW(ctx, INPUT_MASK.SHIFT | INPUT_MASK.LEFT, true) end
      return true, nil
    end,
    onRelease = function(ctx)
      return postMaskW(ctx, INPUT_MASK.SHIFT | INPUT_MASK.LEFT, false)
    end
  },
  {
    id = "post_w_frame_window_jump_left",
    label = "22PJumpL. PostMessageW frame-window JUMP+LEFT",
    onHold = function(ctx, i)
      if i == 0 then return postMaskW(ctx, INPUT_MASK.JUMP | INPUT_MASK.LEFT, true) end
      return true, nil
    end,
    onRelease = function(ctx)
      return postMaskW(ctx, INPUT_MASK.JUMP | INPUT_MASK.LEFT, false)
    end
  },
  {
    id = "post_w_frame_window_multi_lr",
    label = "22PMulti. PostMessageW multi-transition L->N->R->N",
    onPrepare = function(_, _, _, stats)
      postWScriptPrevMask = 0
      if type(stats) == "table" then
        stats.hookNote = "22PMulti phases: 30% LEFT, 20% neutral, 30% RIGHT, 20% neutral"
      end
      return true, nil
    end,
    onHold = function(ctx, i, holdFramesToRun)
      local desired = computePostWMultiMask(i, holdFramesToRun)
      local ok, err = emitMaskTransitionW(ctx, postWScriptPrevMask, desired)
      if ok then
        postWScriptPrevMask = desired
      end
      return ok, err
    end,
    onRelease = function(ctx)
      local ok, err = emitMaskTransitionW(ctx, postWScriptPrevMask, 0)
      postWScriptPrevMask = 0
      return ok, err
    end
  },
  {
    id = "raw_wm_full_frame_window_up",
    label = "22U. Raw-state hook FULL-WM frame-window UP",
    risky = true,
    onPrepare = makeRawWmFullMaskPrepare(INPUT_MASK.UP),
    onCleanup = function()
      return rawWmFrameWindowCleanup()
    end
  },
  {
    id = "raw_wm_full_frame_window_right",
    label = "22R. Raw-state hook FULL-WM frame-window RIGHT",
    risky = true,
    onPrepare = makeRawWmFullMaskPrepare(INPUT_MASK.RIGHT),
    onCleanup = function()
      return rawWmFrameWindowCleanup()
    end
  },
  {
    id = "raw_wm_full_frame_window_shift_right",
    label = "22ShiftR. Raw-state hook FULL-WM frame-window SHIFT+RIGHT",
    risky = true,
    onPrepare = makeRawWmFullMaskPrepare(INPUT_MASK.SHIFT | INPUT_MASK.RIGHT),
    onCleanup = function()
      return rawWmFrameWindowCleanup()
    end
  },
  {
    id = "raw_wm_full_frame_window_shift_left",
    label = "22ShiftL. Raw-state hook FULL-WM frame-window SHIFT+LEFT",
    risky = true,
    onPrepare = makeRawWmFullMaskPrepare(INPUT_MASK.SHIFT | INPUT_MASK.LEFT),
    onCleanup = function()
      return rawWmFrameWindowCleanup()
    end
  },
  {
    id = "raw_wm_full_frame_window_jump",
    label = "22Jump. Raw-state hook FULL-WM frame-window JUMP",
    risky = true,
    onPrepare = makeRawWmFullMaskPrepare(INPUT_MASK.JUMP),
    onCleanup = function()
      return rawWmFrameWindowCleanup()
    end
  },
  {
    id = "raw_wm_full_frame_window_hold_jump_left",
    label = "22HoldJumpLeft. Raw-state hook FULL-WM frame-window JUMP+LEFT",
    risky = true,
    onPrepare = makeRawWmFullMaskPrepare(INPUT_MASK.JUMP | INPUT_MASK.LEFT),
    onCleanup = function()
      return rawWmFrameWindowCleanup()
    end
  },
  {
    id = "raw_wm_full_frame_window_hold_jump_right",
    label = "22HoldJumpRight. Raw-state hook FULL-WM frame-window JUMP+RIGHT",
    risky = true,
    onPrepare = makeRawWmFullMaskPrepare(INPUT_MASK.JUMP | INPUT_MASK.RIGHT),
    onCleanup = function()
      return rawWmFrameWindowCleanup()
    end
  }
}

local function invoke(stats, fn, ...)
  stats.callCount = stats.callCount + 1
  local ok, a, b = pcall(fn, ...)
  if not ok then
    stats.callErrors = stats.callErrors + 1
    stats.lastError = tostring(a)
    return false
  end
  if a == false then
    stats.callErrors = stats.callErrors + 1
    stats.lastError = tostring(b or "unknown method failure")
    return false
  end
  return true
end

local function runMethod(method)
  local ctx, err = acquireContext(CONTEXT_ACQUIRE_TIMEOUT_SEC, false)
  if not ctx then return nil, err end

  if AUTO_RESTART then
    local ok, rerr = waitForRestart(ctx)
    if not ok then return nil, "restart failed: " .. tostring(rerr) end
  end

  ctx, err = acquireContext(CONTEXT_ACQUIRE_TIMEOUT_SEC + 1.0, false)
  if not ctx then return nil, err end

  releaseEverything(ctx)
  sleep(20)

  local startFrame = readFrameCounter(ctx)
  local hasPos = ctx.hasPos and true or false
  local posSource = ctx.posSource or "none"
  local sx, sy, sz = 0, 0, 0
  if hasPos then
    sx, sy, sz = readPos(ctx)
  end

  local stats = {
    method = method.label,
    startFrame = startFrame,
    endFrame = startFrame,
    frameSamples = 0,
    gameCodePressedFrames = 0,
    vkPressedFrames = 0,
    callCount = 0,
    callErrors = 0,
    lastError = nil,
    dx = 0,
    dy = 0,
    dz = 0,
    dist = 0,
    stateLeftCalls = 0,
    stateRightCalls = 0,
    stateUpCalls = 0,
    stateDownCalls = 0,
    stateJumpCalls = 0,
    stateShiftCalls = 0,
    rawGameCodeCalls = 0,
    rawVkCalls = 0,
    hasPos = hasPos,
    posSource = posSource,
    downInjectFrame = -1,
    downSeenFrame = -1,
    downLatency = -1,
    upInjectFrame = -1,
    upSeenFrame = -1,
    upLatency = -1,
    samples = {}
  }

  local _ = ensureStateForceHook()
  local _2 = ensureRawStateHook()
  local cL0 = readStateCallCount(0x3A)
  local cR0 = readStateCallCount(0x3B)
  local cU0 = readStateCallCount(0x38)
  local cD0 = readStateCallCount(0x39)
  local cJ0 = readStateCallCount(0x28)
  local cS0 = readStateCallCount(0x24)
  local cRawGame0 = readRawCallCount(KEY_LEFT.game_code)
  local cRawVk0 = readRawCallCount(KEY_LEFT.vk)
  local pumpEntries0 = 0
  local rawWmEntries0 = 0
  local rawWmPath0 = 0
  do
    local pe = safeGetAddress("tasPumpEntryCount")
    if pe and pe ~= 0 then
      pumpEntries0 = readInteger(pe) or 0
    end
    local rw = safeGetAddress("tasRawWmEntryCount")
    if rw and rw ~= 0 then
      rawWmEntries0 = readInteger(rw) or 0
    end
    local rwp = safeGetAddress("tasRawWmPath")
    if rwp and rwp ~= 0 then
      rawWmPath0 = readInteger(rwp) or 0
    end
  end
  local pumpEntries1 = pumpEntries0
  local rawWmEntries1 = rawWmEntries0
  local rawWmPath1 = rawWmPath0
  local frame = startFrame
  local replayTraceEnabled = false

  local function cleanupAfterRun()
    if replayTraceEnabled then
      pcall(setReplayTraceEnabled, false)
      replayTraceEnabled = false
    end
    if method.onCleanup then
      pcall(method.onCleanup, ctx, stats)
    end
    releaseEverything(ctx)
  end

  local function sampleBuffer()
    local g = readBytes(ctx.buffer + KEY_LEFT.game_code, 1) or 0
    local v = readBytes(ctx.buffer + KEY_LEFT.vk, 1) or 0
    if g ~= 0 then stats.gameCodePressedFrames = stats.gameCodePressedFrames + 1 end
    if v ~= 0 then stats.vkPressedFrames = stats.vkPressedFrames + 1 end
    return g, v
  end

  local function sampleFrame(phase, idx)
    local g, v = sampleBuffer()
    local x, y, z = 0, 0, 0
    if hasPos then
      x, y, z = readPos(ctx)
    end
    stats.samples[#stats.samples + 1] = {
      frame = frame,
      phase = phase or "run",
      idx = idx or -1,
      g = g,
      v = v,
      x = x,
      y = y,
      z = z
    }
    return g, v
  end

  local targetStartFrame = HOLD_START_DELAY_FRAMES
  if not WINDOW_USE_ABSOLUTE_FRAME then
    targetStartFrame = startFrame + HOLD_START_DELAY_FRAMES
  end
  local targetEndFrame = targetStartFrame + HOLD_FRAMES - 1
  local effectiveStartFrame = targetStartFrame
  if (frame + 1) > effectiveStartFrame then
    effectiveStartFrame = frame + 1
  end
  local holdFramesToRun = targetEndFrame - effectiveStartFrame + 1
  if holdFramesToRun < 0 then holdFramesToRun = 0 end

  stats.targetStartFrame = targetStartFrame
  stats.targetEndFrame = targetEndFrame
  stats.effectiveStartFrame = effectiveStartFrame
  stats.effectiveEndFrame = effectiveStartFrame + holdFramesToRun - 1
  stats.holdFramesRequested = HOLD_FRAMES
  stats.holdFramesExecuted = holdFramesToRun

  local replayStorageAddr, replayStorageSource = resolveReplayStorageAddress()
  if replayStorageAddr and replayStorageAddr ~= 0 then
    stats.replayStorageSource = replayStorageSource
    stats.replayStorageAddr = replayStorageAddr
  end

  if hasReplayTrace() then
    local okTrace = select(1, setReplayTraceEnabled(true))
    if okTrace then
      replayTraceEnabled = true
      stats.usedReplayTrace = true
    end
  end
  if hasRawFrameTrace() then
    local okRawTrace = select(1, resetRawFrameTrace(replayStorageAddr))
    if okRawTrace then
      stats.usedRawFrameTrace = true
    end
  end

  if method.onPrepare then
    local okPrepare = invoke(stats, method.onPrepare, ctx, targetStartFrame, targetEndFrame, stats)
    if not okPrepare then
      cleanupAfterRun()
      return nil, "prepare failed: " .. tostring(stats.lastError or "unknown")
    end
  end

  local preIdx = 0
  while frame < (effectiveStartFrame - 1) do
    local nf, ferr = waitNextFrame(ctx, frame, FRAME_WAIT_TIMEOUT_SEC)
    if not nf then
      cleanupAfterRun()
      return nil, "pre-hold phase failed: " .. tostring(ferr)
    end
    frame = nf
    stats.frameSamples = stats.frameSamples + 1
    local g = sampleFrame("pre", preIdx)
    preIdx = preIdx + 1
    if stats.downSeenFrame < 0 and g ~= 0 then
      stats.downSeenFrame = frame
    end
  end

  for i = 0, holdFramesToRun - 1 do
    local nf, ferr = waitNextFrame(ctx, frame, FRAME_WAIT_TIMEOUT_SEC)
    if not nf then
      cleanupAfterRun()
      return nil, "hold phase failed: " .. tostring(ferr)
    end
    frame = nf
    stats.frameSamples = stats.frameSamples + 1
    local g = sampleFrame("hold", i)
    if stats.downSeenFrame < 0 and g ~= 0 then
      stats.downSeenFrame = frame
    end
    if method.onHold then
      local okInvoke = invoke(stats, method.onHold, ctx, i, holdFramesToRun)
      if okInvoke and stats.downInjectFrame < 0 and i == 0 then
        stats.downInjectFrame = frame
      end
    end
  end

  if method.onRelease then
    local okRelease = invoke(stats, method.onRelease, ctx)
    if okRelease then stats.upInjectFrame = frame end
  end

  for _ = 1, SETTLE_FRAMES do
    local nf, ferr = waitNextFrame(ctx, frame, FRAME_WAIT_TIMEOUT_SEC)
    if not nf then
      cleanupAfterRun()
      return nil, "settle phase failed: " .. tostring(ferr)
    end
    frame = nf
    stats.frameSamples = stats.frameSamples + 1
    local g = sampleFrame("settle", _ - 1)
    if stats.downSeenFrame < 0 and g ~= 0 then
      stats.downSeenFrame = frame
    end
    if stats.upInjectFrame >= 0 and stats.downSeenFrame >= 0 and stats.upSeenFrame < 0 and g == 0 then
      stats.upSeenFrame = frame
    end
  end

  do
    local pe = safeGetAddress("tasPumpEntryCount")
    if pe and pe ~= 0 then
      pumpEntries1 = readInteger(pe) or pumpEntries0
    end
    local rw = safeGetAddress("tasRawWmEntryCount")
    if rw and rw ~= 0 then
      rawWmEntries1 = readInteger(rw) or rawWmEntries0
    end
    local rwp = safeGetAddress("tasRawWmPath")
    if rwp and rwp ~= 0 then
      rawWmPath1 = readInteger(rwp) or rawWmPath0
    end
  end

  cleanupAfterRun()

  local ex, ey, ez = sx, sy, sz
  if hasPos then
    ex, ey, ez = readPos(ctx)
  end
  stats.endFrame = frame
  stats.dx = ex - sx
  stats.dy = ey - sy
  stats.dz = ez - sz
  stats.dist = math.sqrt(stats.dx * stats.dx + stats.dy * stats.dy + stats.dz * stats.dz)

  stats.stateLeftCalls = readStateCallCount(0x3A) - cL0
  stats.stateRightCalls = readStateCallCount(0x3B) - cR0
  stats.stateUpCalls = readStateCallCount(0x38) - cU0
  stats.stateDownCalls = readStateCallCount(0x39) - cD0
  stats.stateJumpCalls = readStateCallCount(0x28) - cJ0
  stats.stateShiftCalls = readStateCallCount(0x24) - cS0
  stats.rawGameCodeCalls = readRawCallCount(KEY_LEFT.game_code) - cRawGame0
  stats.rawVkCalls = readRawCallCount(KEY_LEFT.vk) - cRawVk0
  stats.pumpEntryCalls = pumpEntries1 - pumpEntries0
  stats.rawWmEntryCalls = rawWmEntries1 - rawWmEntries0
  stats.rawWmLastPath = rawWmPath1 or 0
  if stats.downInjectFrame >= 0 and stats.downSeenFrame >= 0 then
    stats.downLatency = stats.downSeenFrame - stats.downInjectFrame
  end
  if stats.upInjectFrame >= 0 and stats.upSeenFrame >= 0 then
    stats.upLatency = stats.upSeenFrame - stats.upInjectFrame
  end

  local replaySamples = nil
  local rawSamples = nil
  if stats.usedReplayTrace then
    replaySamples = select(1, readReplayTraceSamples(startFrame - 8, frame + 8, REPLAY_TRACE_SLOTS))
  end
  if stats.usedRawFrameTrace then
    rawSamples = select(1, readRawFrameTraceSamples(startFrame - 8, frame + 8, REPLAY_TRACE_SLOTS))
  end

  local chosenSamples = nil
  local chosenSource = nil
  if type(rawSamples) == "table" and #rawSamples > 0 then
    chosenSamples = rawSamples
    chosenSource = "raw_state_hook"
  elseif type(replaySamples) == "table" and #replaySamples > 0 then
    chosenSamples = replaySamples
    chosenSource = "replay_hook"
  end
  if chosenSamples then
    applyTraceSamplesToStats(stats, chosenSamples)
    stats.traceSource = chosenSource
  end

  return stats, nil
end

-- ============================================================================
-- UI
-- ============================================================================

local f = createForm(false)
inputLabForm = f
f.Caption = "Input Deep-Dive Tester"
f.Width = 1000
f.Height = 690
f.Position = "poScreenCenter"

local lbl = createLabel(f)
lbl.Left = 10
lbl.Top = 10
lbl.Width = 970

local function refreshHeader()
  lbl.Caption = string.format(
    "Window[%s]: %d..%d (hold=%d), settle: %d, repeat cadence: 1/%d frames. Each run restarts with F5.",
    WINDOW_USE_ABSOLUTE_FRAME and "abs" or "relative",
    HOLD_START_DELAY_FRAMES,
    HOLD_START_DELAY_FRAMES + HOLD_FRAMES - 1,
    HOLD_FRAMES,
    SETTLE_FRAMES,
    POST_REPEAT_EVERY_N_FRAMES
  )
end

refreshHeader()

local lbMethods = createListBox(f)
lbMethods.Left = 10
lbMethods.Top = 35
lbMethods.Width = 420
lbMethods.Height = 430
for _, m in ipairs(methods) do
  lbMethods.Items.add(m.label)
end
lbMethods.ItemIndex = 0

local memo = createMemo(f)
memo.Left = 440
memo.Top = 35
memo.Width = 540
memo.Height = 560
memo.ScrollBars = "ssVertical"
memo.Lines.add("Input deep-dive log")

local function logLine(msg)
  print(msg)
  memo.Lines.add(msg)
end

local function formatStats(s)
  return string.format(
    "frames=%d (%d->%d) win(req/exe)=%d/%d tgt=%d..%d eff=%d..%d calls=%d errors=%d dfr(inj/seen)=%d/%d ufr(inj/seen)=%d/%d lat(d/u)=%d/%d bufGame=%d bufVK=%d state(L/R/U/D/J/S)=%d/%d/%d/%d/%d/%d raw(3A/25)=%d/%d rawWmEntries/path=%d/%d pumpEntries=%d dPos=(%.3f, %.3f, %.3f) dist=%.5f%s",
    s.frameSamples,
    s.startFrame,
    s.endFrame,
    s.holdFramesRequested or -1,
    s.holdFramesExecuted or -1,
    s.targetStartFrame or -1,
    s.targetEndFrame or -1,
    s.effectiveStartFrame or -1,
    s.effectiveEndFrame or -1,
    s.callCount,
    s.callErrors,
    s.downInjectFrame,
    s.downSeenFrame,
    s.upInjectFrame,
    s.upSeenFrame,
    s.downLatency,
    s.upLatency,
    s.gameCodePressedFrames,
    s.vkPressedFrames,
    s.stateLeftCalls,
    s.stateRightCalls,
    s.stateUpCalls,
    s.stateDownCalls,
    s.stateJumpCalls,
    s.stateShiftCalls,
    s.rawGameCodeCalls,
    s.rawVkCalls,
    s.rawWmEntryCalls or 0,
    s.rawWmLastPath or 0,
    s.pumpEntryCalls or 0,
    s.dx,
    s.dy,
    s.dz,
    s.dist,
    (s.lastError and (" err=\"" .. s.lastError .. "\"") or "") ..
    ((not s.hasPos) and " pos=n/a" or (" possrc=" .. tostring(s.posSource or "unknown"))) ..
    (s.rawFrameWindowSource and (" rawFrameSrc=" .. tostring(s.rawFrameWindowSource)) or "") ..
    (s.rawWmFrameWindowSource and (" rawWmFrameSrc=" .. tostring(s.rawWmFrameWindowSource)) or "") ..
    (s.pumpFrameWindowSource and (" pumpFrameSrc=" .. tostring(s.pumpFrameWindowSource)) or "") ..
    (s.traceSource and (" trace=" .. tostring(s.traceSource)) or "")
  )
end

local function compareRunSamples(aStats, bStats, epsilon)
  local a = (type(aStats) == "table" and type(aStats.samples) == "table") and aStats.samples or {}
  local b = (type(bStats) == "table" and type(bStats.samples) == "table") and bStats.samples or {}
  local eps = (type(epsilon) == "number" and epsilon > 0) and epsilon or 0.0001

  local out = {
    epsilon = eps,
    sampleCountA = #a,
    sampleCountB = #b,
    comparedSamples = 0,
    firstInputMismatchSample = -1,
    firstInputMismatchFrameA = -1,
    firstInputMismatchFrameB = -1,
    firstPosDriftSample = -1,
    firstPosDriftFrameA = -1,
    firstPosDriftFrameB = -1,
    maxPosDrift = 0,
    maxPosDriftSample = -1,
    maxPosDriftFrameA = -1,
    maxPosDriftFrameB = -1,
    firstFrameDelta = 0,
    firstVariableFrameDeltaSample = -1,
    firstUnalignedSampleA = -1,
    firstUnalignedSampleB = -1
  }

  if #a == 0 or #b == 0 then
    return out
  end

  out.firstFrameDelta = (a[1].frame or 0) - (b[1].frame or 0)

  local i = 1
  local j = 1
  while i <= #a and j <= #b do
    local sa = a[i]
    local sb = b[j]
    local fa = sa.frame or 0
    local fb = (sb.frame or 0) + out.firstFrameDelta

    if fa == fb then
      out.comparedSamples = out.comparedSamples + 1
      local sampleIdx = out.comparedSamples

      if out.firstInputMismatchSample < 0 then
        if (sa.g or 0) ~= (sb.g or 0) or (sa.v or 0) ~= (sb.v or 0) then
          out.firstInputMismatchSample = sampleIdx
          out.firstInputMismatchFrameA = sa.frame or 0
          out.firstInputMismatchFrameB = sb.frame or 0
        end
      end

      local dx = (sa.x or 0) - (sb.x or 0)
      local dy = (sa.y or 0) - (sb.y or 0)
      local dz = (sa.z or 0) - (sb.z or 0)
      local d = math.sqrt(dx * dx + dy * dy + dz * dz)

      if d > out.maxPosDrift then
        out.maxPosDrift = d
        out.maxPosDriftSample = sampleIdx
        out.maxPosDriftFrameA = sa.frame or 0
        out.maxPosDriftFrameB = sb.frame or 0
      end

      if out.firstPosDriftSample < 0 and d > eps then
        out.firstPosDriftSample = sampleIdx
        out.firstPosDriftFrameA = sa.frame or 0
        out.firstPosDriftFrameB = sb.frame or 0
      end

      i = i + 1
      j = j + 1
    elseif fa < fb then
      if out.firstUnalignedSampleA < 0 then
        out.firstUnalignedSampleA = i
      end
      i = i + 1
    else
      if out.firstUnalignedSampleB < 0 then
        out.firstUnalignedSampleB = j
      end
      j = j + 1
    end
  end
  return out
end

local function compareRunFrameRange(aStats, bStats, startFrame, endFrame, epsilon)
  local eps = (type(epsilon) == "number" and epsilon > 0) and epsilon or 0.0001
  local out = {
    epsilon = eps,
    startFrame = startFrame or -1,
    endFrame = endFrame or -1,
    comparedFrames = 0,
    missingFramesA = 0,
    missingFramesB = 0,
    firstMissingFrameA = -1,
    firstMissingFrameB = -1,
    firstInputMismatchFrame = -1,
    firstPosDriftFrame = -1,
    maxPosDrift = 0,
    maxPosDriftFrame = -1
  }

  if type(startFrame) ~= "number" or type(endFrame) ~= "number" then
    return out
  end
  startFrame = math.floor(startFrame)
  endFrame = math.floor(endFrame)
  if endFrame < startFrame then
    return out
  end

  local function buildMap(stats)
    local m = {}
    local samples = (type(stats) == "table" and type(stats.samples) == "table") and stats.samples or {}
    for _, s in ipairs(samples) do
      local fr = s.frame
      if type(fr) == "number" and not m[fr] then
        m[fr] = s
      end
    end
    return m
  end

  local aMap = buildMap(aStats)
  local bMap = buildMap(bStats)

  for fr = startFrame, endFrame do
    local sa = aMap[fr]
    local sb = bMap[fr]
    if not sa then
      out.missingFramesA = out.missingFramesA + 1
      if out.firstMissingFrameA < 0 then out.firstMissingFrameA = fr end
    end
    if not sb then
      out.missingFramesB = out.missingFramesB + 1
      if out.firstMissingFrameB < 0 then out.firstMissingFrameB = fr end
    end
    if sa and sb then
      out.comparedFrames = out.comparedFrames + 1
      if out.firstInputMismatchFrame < 0 then
        if (sa.g or 0) ~= (sb.g or 0) or (sa.v or 0) ~= (sb.v or 0) then
          out.firstInputMismatchFrame = fr
        end
      end
      local dx = (sa.x or 0) - (sb.x or 0)
      local dy = (sa.y or 0) - (sb.y or 0)
      local dz = (sa.z or 0) - (sb.z or 0)
      local d = math.sqrt(dx * dx + dy * dy + dz * dz)
      if d > out.maxPosDrift then
        out.maxPosDrift = d
        out.maxPosDriftFrame = fr
      end
      if out.firstPosDriftFrame < 0 and d > eps then
        out.firstPosDriftFrame = fr
      end
    end
  end
  return out
end

local btnRunSelected = createButton(f)
btnRunSelected.Left = 10
btnRunSelected.Top = 480
btnRunSelected.Width = 130
btnRunSelected.Height = 34
btnRunSelected.Caption = "Run Selected"

local btnRunAll = createButton(f)
btnRunAll.Left = 150
btnRunAll.Top = 480
btnRunAll.Width = 130
btnRunAll.Height = 34
btnRunAll.Caption = "Run Safe"

local btnRunRisky = createButton(f)
btnRunRisky.Left = 150
btnRunRisky.Top = 520
btnRunRisky.Width = 130
btnRunRisky.Height = 34
btnRunRisky.Caption = "Run Risky"

local btnRunVerify = createButton(f)
btnRunVerify.Left = 10
btnRunVerify.Top = 520
btnRunVerify.Width = 130
btnRunVerify.Height = 34
btnRunVerify.Caption = "Run & Verify"

local btnStop = createButton(f)
btnStop.Left = 290
btnStop.Top = 480
btnStop.Width = 130
btnStop.Height = 34
btnStop.Caption = "Stop"

local btnRunFullWm = createButton(f)
btnRunFullWm.Left = 290
btnRunFullWm.Top = 520
btnRunFullWm.Width = 130
btnRunFullWm.Height = 34
btnRunFullWm.Caption = "Run #22"

local btnInspect = createButton(f)
btnInspect.Left = 10
btnInspect.Top = 560
btnInspect.Width = 410
btnInspect.Height = 32
btnInspect.Caption = "Inspect Current Input Chain"

local btnClearLog = createButton(f)
btnClearLog.Left = 10
btnClearLog.Top = 600
btnClearLog.Width = 410
btnClearLog.Height = 30
btnClearLog.Caption = "Clear Log"

local btnRun22PRecPlay = createButton(f)
btnRun22PRecPlay.Left = 10
btnRun22PRecPlay.Top = 635
btnRun22PRecPlay.Width = 410
btnRun22PRecPlay.Height = 30
btnRun22PRecPlay.Caption = "Run 22P REC->PLAY Diagnostic"

btnStop.OnClick = function()
  stopRequested = true
  logLine("Stop requested")
end

btnClearLog.OnClick = function()
  memo.Lines.clear()
end

btnRun22PRecPlay.OnClick = function()
  if running then
    logLine("Run blocked: already running")
    return
  end
  if not inputLabApi or type(inputLabApi.run22PRecordPlayMulti) ~= "function" then
    logLine("22P REC->PLAY API unavailable")
    return
  end
  running = true
  stopRequested = false
  local startFrame = HOLD_START_DELAY_FRAMES
  local endFrame = HOLD_START_DELAY_FRAMES + HOLD_FRAMES - 1
  local ok, res = inputLabApi.run22PRecordPlayMulti(startFrame, endFrame, 0.0001, logLine)
  running = false
  stopRequested = false
  if not ok then
    logLine("22P REC->PLAY FAILED: " .. tostring(res))
    return
  end
  local summary = (type(res) == "table" and res.summary) or tostring(res)
  logLine("22P REC->PLAY: " .. tostring(summary))
  if type(res) == "table" then
    logLine(string.format(
      "Diagnostics: recStart=%d recMode=%s playMode=%s recMis=%d firstRecMis=%d playMis=%d firstPlayMis=%d observedSamples=%d ev=%d of=%d evMiss=%d",
      res.recordStartFrame or -1,
      tostring(res.recordMode or "n/a"),
      tostring(res.playMode or "n/a"),
      res.expectedVsRecordedMismatches or 0,
      res.firstExpectedRecordedMismatch or -1,
      res.observedVsRecordedMismatches or 0,
      res.firstObservedRecordedMismatch or -1,
      res.observedSamples or 0,
      res.eventCount or 0,
      res.eventOverflowCount or 0,
      res.playEventMissCount or 0
    ))
    if type(res.firstEventDelta) == "table" then
      local d = res.firstEventDelta
      logLine(string.format(
        "First event delta (inferred): rec=(f%d,s%d) play=(f%d,s%d) d=(%d,%d) recIdx=%d playIdx=%d",
        d.recFrame or -1,
        d.recSeq or -1,
        d.playFrame or -1,
        d.playSeq or -1,
        d.frameDelta or 0,
        d.seqDelta or 0,
        d.recIndex or -1,
        d.playIndex or -1
      ))
    end
    if type(res.edgeAttribution) == "table" and #res.edgeAttribution > 0 then
      logLine("Edge attribution (first 16):")
      for i = 1, math.min(16, #res.edgeAttribution) do
        local e = res.edgeAttribution[i]
        logLine(string.format(
          "  edge[%d] bit=0x%02X down=%d rec=(f%d,s%d) play=(f%d,s%d) flip=%d move=%d",
          e.edgeId or (i - 1),
          e.bitMask or 0,
          e.isDown or 0,
          e.recFrame or -1,
          e.recSeq or -1,
          e.playFrame or -1,
          e.playSeq or -1,
          e.bufferFlipFrame or -1,
          e.motionResponseFrame or -1
        ))
      end
    end
    if type(res.recordedTransitions) == "table" and #res.recordedTransitions > 0 then
      logLine("Recorded transitions:")
      for _, t in ipairs(res.recordedTransitions) do
        logLine(string.format("  rec[%d] mask=0x%02X", t.frame or -1, t.mask or 0))
      end
    end
    if type(res.driftNeighborhood) == "table" and #res.driftNeighborhood > 0 then
      logLine("Drift neighborhood:")
      for _, d in ipairs(res.driftNeighborhood) do
        logLine(string.format(
          "  f=%d rec=0x%02X obs=%s drift=%.9f dXYZ=(%.6f,%.6f,%.6f)",
          d.frame or -1,
          d.recMask or 0,
          (type(d.obsMask) == "number") and string.format("0x%02X", d.obsMask) or "n/a",
          d.drift or 0,
          d.dx or 0,
          d.dy or 0,
          d.dz or 0
        ))
      end
    end
    if type(res.driftEdgeAttribution) == "table" then
      local a = res.driftEdgeAttribution
      logLine(string.format(
        "Drift-edge attribution: firstDrift=%d nearestAny=%s@%d d=%d changed=0x%02X nearestDown=%d d=%d bits=0x%02X nearestUp=%d d=%d bits=0x%02X",
        a.firstDrift or -1,
        tostring(a.nearestAnyKind or "none"),
        a.nearestAnyFrame or -1,
        a.nearestAnyDelta or -1,
        a.nearestAnyChanged or 0,
        a.nearestDownFrame or -1,
        a.nearestDownDelta or -1,
        a.nearestDownBits or 0,
        a.nearestUpFrame or -1,
        a.nearestUpDelta or -1,
        a.nearestUpBits or 0
      ))
    end
    if type(res.turnTiming) == "table" and #res.turnTiming > 0 then
      logLine("Turn timing (LEFT/RIGHT response):")
      for _, t in ipairs(res.turnTiming) do
        logLine(string.format(
          "  tr=%d mask=0x%02X recResp=%d playResp=%d lag=%d recYaw=%.6f playYaw=%.6f recSpd=%.6f playSpd=%.6f",
          t.transitionFrame or -1,
          t.mask or 0,
          t.recRespFrame or -1,
          t.playRespFrame or -1,
          t.lagFrames or -9999,
          t.recRespYaw or 0,
          t.playRespYaw or 0,
          t.recSpeed or 0,
          t.playSpeed or 0
        ))
      end
    end
  end
end

btnInspect.OnClick = function()
  local ctx, err = acquireContext(CONTEXT_ACQUIRE_TIMEOUT_SEC, false)
  if not ctx then
    logLine("Inspect failed: " .. tostring(err))
    return
  end
  local fr = readFrameCounter(ctx)
  local px, py, pz = readPos(ctx)
  logLine(string.format("inputObj=0x%X keyboard=0x%X buffer=0x%X replay=0x%X player=0x%X frame=%d hwnd=0x%X posSrc=%s hasPos=%s pos=(%.3f, %.3f, %.3f)",
    ctx.inputObj, ctx.keyboard, ctx.buffer, ctx.replay, ctx.player, fr, ctx.hwnd,
    tostring(ctx.posSource), tostring(ctx.hasPos), px, py, pz))
  local remapSlot = readInteger(ctx.inputObj + 0x30 + (KEY_LEFT.game_code * 4)) or 0
  logLine(string.format("handlers: wmDown=0x%X wmUp=0x%X dispatch=0x%X remapWrite=0x%X replaySrc=%s remap[0x%X]=%d",
    ctx.wmDown, ctx.wmUp, ctx.dispatch, ctx.remapWrite, tostring(ctx.replaySource), KEY_LEFT.game_code, remapSlot))
  local rawWin = getRawFrameWindow()
  logLine(string.format("rawFrameWindow: enabled=%s key=0x%X range=%d..%d replayStorage=0x%X",
    tostring(rawWin.enabled), rawWin.key or 0, rawWin.startFrame or 0, rawWin.endFrame or 0, rawWin.replayStorageAddr or 0))
  local rawWmWin = getRawWmFrameWindow()
  logLine(string.format("rawWmFrameWindow: enabled=%s mode=%d mask=0x%X range=%d..%d replayStorage=0x%X msgCap=0x%X prev/desired/inCall/entries/path=%d/%d/%d/%d/%d",
    tostring(rawWmWin.enabled), rawWmWin.mode or 0, rawWmWin.mask or 0, rawWmWin.startFrame or 0, rawWmWin.endFrame or 0,
    rawWmWin.replayStorageAddr or 0, rawWmWin.msgCapAddr or 0, rawWmWin.prev or 0, rawWmWin.desired or 0,
    rawWmWin.inCall or 0, rawWmWin.entryCount or 0, rawWmWin.lastPath or 0))
  local pumpWin = getPumpFrameWindow()
  logLine(string.format("pumpFrameWindow: enabled=%s mode=%d range=%d..%d replayStorage=0x%X force/prev/desired/entries=%d/%d/%d/%d",
    tostring(pumpWin.enabled), pumpWin.mode or 0, pumpWin.startFrame or 0, pumpWin.endFrame or 0,
    pumpWin.replayStorageAddr or 0, pumpWin.force or 0, pumpWin.prev or 0, pumpWin.desired or 0, pumpWin.entryCount or 0))
  local snap = select(1, getReplayHookSnapshot())
  if snap then
    logLine(string.format("replayHook: hook=0x%X cave=0x%X storage=0x%X replay=0x%X",
      snap.hook or 0, snap.cave or 0, snap.storage or 0, snap.replay or 0))
  end
end

local function runMethodWithHooks(method)
  if running then return nil, "already running" end
  running = true
  stopRequested = false

  local hookErr = nil
  if not SAFE_MODE_NO_HOOKS then
    local ok, err = ensureReplayCaptureHook()
    if not ok then
      running = false
      stopRequested = false
      return nil, "Replay hook error: " .. tostring(err)
    end
    if err then
      hookErr = tostring(err)
    end
  else
    hookErr = "safe mode: replay hook skipped"
  end

  pcall(ensureWmThisCaptureHook)
  pcall(ensureWinMsgHook)

  local stats, err = runMethod(method)
  running = false
  stopRequested = false

  if not stats then
    return nil, tostring(err)
  end
  if hookErr then
    stats.hookNote = hookErr
  end
  return stats, nil
end

local function executeMethodList(indexes)
  if running then return end
  running = true
  stopRequested = false

  local hookErr = nil
  if not SAFE_MODE_NO_HOOKS then
    local ok, err = ensureReplayCaptureHook()
    if not ok then
      logLine("Replay hook error: " .. tostring(err))
      running = false
      return
    end
    if err then
      logLine("Replay hook note: " .. tostring(err))
    end
  else
    hookErr = "safe mode: replay hook skipped"
    logLine("Replay hook note: " .. hookErr)
  end

  for _, idx in ipairs(indexes) do
    if stopRequested then break end
    local m = methods[idx]
    if not m then break end

    logLine("------------------------------------------------------------")
    logLine("Running: " .. m.label)

    local stats, err = runMethod(m)
    if stats then
      logLine(formatStats(stats))
    else
      logLine("FAILED: " .. tostring(err))
    end
  end

  running = false
  stopRequested = false
  logLine("Done")
end

local function runAndVerifyMethod(index, epsilon)
  if running then
    return nil, "already running"
  end

  local method = methods[index]
  if not method then
    return nil, "method index out of range"
  end
  if method.id == "baseline_none" then
    return nil, "select a non-baseline method"
  end

  local baselineMethod = nil
  for _, m in ipairs(methods) do
    if m.id == "baseline_none" then
      baselineMethod = m
      break
    end
  end
  if not baselineMethod then
    baselineMethod = methods[1]
  end
  if not baselineMethod then
    return nil, "baseline method missing"
  end

  running = true
  stopRequested = false

  local function finish()
    running = false
    stopRequested = false
  end

  local hookErr = nil
  if not SAFE_MODE_NO_HOOKS then
    local ok, err = ensureReplayCaptureHook()
    if not ok then
      finish()
      return nil, "Replay hook error: " .. tostring(err)
    end
    if err then
      hookErr = tostring(err)
    end
  else
    hookErr = "safe mode: replay hook skipped"
  end

  pcall(ensureWmThisCaptureHook)
  pcall(ensureWinMsgHook)

  logLine("------------------------------------------------------------")
  logLine("Run & Verify: baseline + " .. method.label .. " x2")
  if hookErr then
    logLine("Replay hook note: " .. hookErr)
  end

  local baselineStats, err0 = runMethod(baselineMethod)
  if not baselineStats then
    finish()
    return nil, "baseline failed: " .. tostring(err0)
  end

  local run1Stats, err1 = runMethod(method)
  if not run1Stats then
    finish()
    return nil, "item run1 failed: " .. tostring(err1)
  end

  local run2Stats, err2 = runMethod(method)
  if not run2Stats then
    finish()
    return nil, "item run2 failed: " .. tostring(err2)
  end

  finish()

  local eps = (type(epsilon) == "number" and epsilon > 0) and epsilon or 0.0001
  local startFrame = run1Stats.targetStartFrame or HOLD_START_DELAY_FRAMES
  local endFrame = run1Stats.targetEndFrame or (startFrame + HOLD_FRAMES - 1)

  local cmpRun12 = compareRunFrameRange(run1Stats, run2Stats, startFrame, endFrame, eps)
  local cmpBase1 = compareRunFrameRange(baselineStats, run1Stats, startFrame, endFrame, eps)

  local sameRun12 = (cmpRun12.firstInputMismatchFrame < 0) and (cmpRun12.firstPosDriftFrame < 0)
  local baseDiff = false
  if baselineStats.hasPos and run1Stats.hasPos then
    baseDiff = cmpBase1.firstPosDriftFrame >= 0
  else
    baseDiff = (cmpBase1.firstPosDriftFrame >= 0) or (cmpBase1.firstInputMismatchFrame >= 0)
  end

  local pass = sameRun12 and baseDiff

  logLine("Baseline: " .. formatStats(baselineStats))
  logLine("Item run1: " .. formatStats(run1Stats))
  logLine("Item run2: " .. formatStats(run2Stats))
  logLine(string.format(
    "Compare run2/run3 %d..%d: firstInput=%d firstPos=%d maxDrift=%.6f compared=%d",
    startFrame, endFrame,
    cmpRun12.firstInputMismatchFrame or -1,
    cmpRun12.firstPosDriftFrame or -1,
    cmpRun12.maxPosDrift or 0,
    cmpRun12.comparedFrames or 0
  ))
  logLine(string.format(
    "Compare baseline/run2 %d..%d: firstInput=%d firstPos=%d maxDrift=%.6f compared=%d",
    startFrame, endFrame,
    cmpBase1.firstInputMismatchFrame or -1,
    cmpBase1.firstPosDriftFrame or -1,
    cmpBase1.maxPosDrift or 0,
    cmpBase1.comparedFrames or 0
  ))
  if pass then
    logLine("VERIFY PASS: baseline differs, repeated item runs match")
  else
    logLine("VERIFY FAIL: expected baseline different and repeated item runs identical")
  end

  lastTraceRuns = {
    baseline = baselineStats,
    run1 = run1Stats,
    run2 = run2Stats
  }
  lastTraceCompare = {
    verify = {
      pass = pass,
      epsilon = eps,
      windowStart = startFrame,
      windowEnd = endFrame,
      baselineVsRun1 = cmpBase1,
      run1VsRun2 = cmpRun12
    }
  }

  return {
    pass = pass,
    epsilon = eps,
    windowStart = startFrame,
    windowEnd = endFrame,
    baseline = baselineStats,
    run1 = run1Stats,
    run2 = run2Stats,
    baselineVsRun1 = cmpBase1,
    run1VsRun2 = cmpRun12
  }, nil
end

btnRunSelected.OnClick = function()
  local idx = lbMethods.ItemIndex
  if idx < 0 then idx = 0 end
  executeMethodList({ idx + 1 })
end

btnRunAll.OnClick = function()
  local list = {}
  for i = 1, #methods do list[i] = i end
  local safeList = {}
  for _, idx in ipairs(list) do
    if not methods[idx].risky then
      safeList[#safeList + 1] = idx
    end
  end
  executeMethodList(safeList)
end

btnRunRisky.OnClick = function()
  local riskyList = {}
  for i = 1, #methods do
    if methods[i].risky then
      riskyList[#riskyList + 1] = i
    end
  end
  if #riskyList == 0 then
    logLine("No risky methods defined")
    return
  end
  executeMethodList(riskyList)
end

btnRunVerify.OnClick = function()
  local idx = lbMethods.ItemIndex
  if idx < 0 then idx = 0 end
  local _, err = runAndVerifyMethod(idx + 1, 0.0001)
  if err then
    logLine("Run & Verify FAILED: " .. tostring(err))
  end
end

local function findMethodIndexById(id)
  if not id then return nil end
  for i, m in ipairs(methods) do
    if m.id == id then return i end
  end
  return nil
end

btnRunFullWm.OnClick = function()
  local idx = findMethodIndexById("raw_wm_full_frame_window_left")
  if not idx then
    logLine("Method 22 not found: raw_wm_full_frame_window_left")
    return
  end
  executeMethodList({ idx })
end

local function buildSafeMethodList()
  local safeList = {}
  for i = 1, #methods do
    if not methods[i].risky then
      safeList[#safeList + 1] = i
    end
  end
  return safeList
end

local function buildRiskyMethodList()
  local riskyList = {}
  for i = 1, #methods do
    if methods[i].risky then
      riskyList[#riskyList + 1] = i
    end
  end
  return riskyList
end

inputLabApi = {
  inspect = function()
    btnInspect.OnClick()
  end,
  stop = function()
    stopRequested = true
  end,
  forceResetRuntime = function()
    running = false
    stopRequested = false
    return true
  end,
  runSelected = function()
    btnRunSelected.OnClick()
  end,
  runSafe = function()
    executeMethodList(buildSafeMethodList())
  end,
  runRisky = function()
    executeMethodList(buildRiskyMethodList())
  end,
  runByIndex = function(i)
    if type(i) ~= "number" then return false, "index must be number" end
    i = math.floor(i)
    if i < 1 or i > #methods then return false, "method index out of range" end
    executeMethodList({ i })
    return true, nil
  end,
  runById = function(id)
    local idx = findMethodIndexById(id)
    if not idx then return false, "unknown method id: " .. tostring(id) end
    executeMethodList({ idx })
    return true, nil
  end,
  runVerifySelected = function(epsilon)
    local idx = lbMethods.ItemIndex
    if idx < 0 then idx = 0 end
    local result, err = runAndVerifyMethod(idx + 1, epsilon)
    if not result then
      return false, tostring(err)
    end
    return true, {
      pass = result.pass and true or false,
      epsilon = result.epsilon,
      windowStart = result.windowStart,
      windowEnd = result.windowEnd,
      baseline = formatStats(result.baseline),
      run1 = formatStats(result.run1),
      run2 = formatStats(result.run2),
      baselineVsRun1 = result.baselineVsRun1,
      run1VsRun2 = result.run1VsRun2
    }
  end,
  runVerifyById = function(id, epsilon)
    local idx = findMethodIndexById(id)
    if not idx then return false, "unknown method id: " .. tostring(id) end
    local result, err = runAndVerifyMethod(idx, epsilon)
    if not result then
      return false, tostring(err)
    end
    return true, {
      pass = result.pass and true or false,
      epsilon = result.epsilon,
      windowStart = result.windowStart,
      windowEnd = result.windowEnd,
      baseline = formatStats(result.baseline),
      run1 = formatStats(result.run1),
      run2 = formatStats(result.run2),
      baselineVsRun1 = result.baselineVsRun1,
      run1VsRun2 = result.run1VsRun2
    }
  end,
  runPrimary = function()
    local idx = findMethodIndexById("raw_wm_full_frame_window_left")
    if not idx then
      return false, "primary method missing: raw_wm_full_frame_window_left"
    end
    executeMethodList({ idx })
    return true, nil
  end,
  runPrimaryPostW = function()
    local idx = findMethodIndexById("post_w_frame_window_left")
    if not idx then
      return false, "primary PostMessageW method missing: post_w_frame_window_left"
    end
    executeMethodList({ idx })
    return true, nil
  end,
  run22PDiagnostic = function(startFrame, endFrame, epsilon)
    if type(startFrame) == "number" and type(endFrame) == "number" then
      inputLabApi.setWindowMode(true)
      local okSet, errSet = inputLabApi.setFrameWindow(startFrame, endFrame)
      if not okSet then
        return false, tostring(errSet)
      end
    end
    local eps = (type(epsilon) == "number") and epsilon or 0.0001
    local ok22, res22 = inputLabApi.runTwiceCompareById("raw_wm_full_frame_window_left", eps)
    if not ok22 then
      return false, "22 failed: " .. tostring(res22)
    end
    local ok22p, res22p = inputLabApi.runTwiceCompareById("post_w_frame_window_multi_lr", eps)
    if not ok22p then
      return false, "22PMulti failed: " .. tostring(res22p)
    end
    local c22 = (type(res22) == "table" and res22.compareWindow) or {}
    local c22p = (type(res22p) == "table" and res22p.compareWindow) or {}
    return true, {
      method22 = res22,
      method22p = res22p,
      summary = {
        method22FirstPos = c22.firstPosDriftFrame or -1,
        method22MaxDrift = c22.maxPosDrift or 0,
        method22Compared = c22.comparedFrames or 0,
        method22pFirstPos = c22p.firstPosDriftFrame or -1,
        method22pMaxDrift = c22p.maxPosDrift or 0,
        method22pCompared = c22p.comparedFrames or 0
      }
    }
  end,
  run22PRecordPlayMulti = function(startFrame, endFrame, epsilon, progressFn, playbackShift, playbackMode, downEdgeShift, upEdgeShift, recordMode, playMode, opts)
    local function note(msg)
      if type(progressFn) == "function" then
        pcall(progressFn, msg)
      end
    end

    local localOpts = {}
    if type(playbackShift) == "table" then
      localOpts = playbackShift
      playbackShift, playbackMode, downEdgeShift, upEdgeShift, recordMode, playMode = nil, nil, nil, nil, nil, nil
    end
    if type(playMode) == "table" then
      localOpts = playMode
      playMode = nil
    elseif type(opts) == "table" then
      localOpts = opts
    end

    local shift = (type(playbackShift) == "number") and math.floor(playbackShift) or 0
    local dShift = (type(downEdgeShift) == "number") and math.floor(downEdgeShift) or 0
    local uShift = (type(upEdgeShift) == "number") and math.floor(upEdgeShift) or 0
    if type(localOpts.playbackShift) == "number" then shift = math.floor(localOpts.playbackShift) end
    if type(localOpts.downEdgeShift) == "number" then dShift = math.floor(localOpts.downEdgeShift) end
    if type(localOpts.upEdgeShift) == "number" then uShift = math.floor(localOpts.upEdgeShift) end

    local injectMode = (type(playbackMode) == "number") and math.floor(playbackMode) or nil
    if type(localOpts.injectMode) == "number" then
      injectMode = math.floor(localOpts.injectMode)
    elseif type(localOpts.playbackInjectMode) == "number" then
      injectMode = math.floor(localOpts.playbackInjectMode)
    end
    if injectMode ~= 1 and injectMode ~= 2 then injectMode = 2 end

    local recordModeName = normalize22PModeName(recordMode, nil)
    if not recordModeName then
      recordModeName = normalize22PModeName(localOpts.recordMode, nil)
    end
    if not recordModeName then
      recordModeName = "event"
    end

    local playModeName = normalize22PModeName(playMode, nil)
    if not playModeName then
      playModeName = normalize22PModeName(localOpts.playMode, nil)
    end
    if not playModeName then
      playModeName = recordModeName
    end

    local recordSource = modeNameToTasSource(recordModeName)
    local playSource = modeNameToTasSource(playModeName)
    local maskFn = (type(localOpts.maskFn) == "function") and localOpts.maskFn or computePostWMultiMask

    local ctx, err = acquireContext(CONTEXT_ACQUIRE_TIMEOUT_SEC, false)
    if not ctx then return false, "context failed: " .. tostring(err) end
    if not ctx.postW or ctx.postW == 0 or not ctx.hwnd or ctx.hwnd == 0 then
      return false, "PostMessageW/hwnd unavailable"
    end

    local syms, serr = resolveTasRecordPlaybackSymbols()
    if not syms then return false, tostring(serr) end
    local tasState = syms.tasState
    local tasCoords = syms.tasCoords
    local tasPlayCoords = syms.tasPlayCoords

    local sFrame = (type(startFrame) == "number") and math.max(0, math.floor(startFrame)) or HOLD_START_DELAY_FRAMES
    local eFrame = (type(endFrame) == "number") and math.max(sFrame, math.floor(endFrame)) or (sFrame + HOLD_FRAMES - 1)
    local holdFrames = (eFrame - sFrame) + 1
    local compareEps = (type(epsilon) == "number") and epsilon or 0.0001
    local settle = math.max(60, SETTLE_FRAMES)
    local function waitNextFrameStrict(localCtx, prevFrame, timeoutSec)
      local deadline = nowSec() + (timeoutSec or FRAME_WAIT_TIMEOUT_SEC)
      while nowSec() < deadline do
        if stopRequested then return nil, "stopped" end
        if processMessages then processMessages() end
        local fr = readFrameCounter(localCtx)
        if fr and fr ~= prevFrame then
          return fr, nil
        end
        sleep(1)
      end
      local nowFr = readFrameCounter(localCtx)
      return nil, string.format("strict frame wait timeout (prev=%d now=%d)", prevFrame or -1, nowFr or -1)
    end

    note(string.format(
      "Phase 1/2 RECORDING: window=%d..%d hold=%d recMode=%s playMode=%s inject=%d",
      sFrame, eFrame, holdFrames, recordModeName, playModeName, injectMode
    ))

    -- Reset TAS record/play state and buffers.
    writeInteger(tasState + 0x00, 0)
    writeInteger(tasState + 0x04, -1)
    writeInteger(tasState + 0x08, 0)
    writeInteger(tasState + 0x0C, 0)
    writeInteger(tasState + 0x18, 0)
    writeInteger(tasState + 0x30, 2)
    writeInteger(tasState + 0x34, -1)
    writeInteger(tasState + 0x38, -1)
    writeInteger(tasState + 0x3C, -1)
    writeInteger(tasState + 0x40, -1)
    writeInteger(tasState + 0x44, -1)
    writeInteger(tasState + 0x48, 0)
    writeInteger(tasState + 0x4C, 0)
    writeInteger(tasState + 0x5C, recordSource)
    writeInteger(tasState + 0x60, 0) -- wm live mask reset
    writeInteger(tasState + 0x64, 0) -- rec_event_count
    writeInteger(tasState + 0x68, 0) -- play_event_pos
    writeInteger(tasState + 0x6C, 0) -- rec_dispatch_seq
    writeInteger(tasState + 0x70, -1) -- rec_last_frame_seen
    writeInteger(tasState + 0x74, 0) -- rec_event_overflow_count
    writeInteger(tasState + 0x78, 0) -- play_event_miss_count
    fastZeroRegion(tasState + 0x100, 40000)
    fastZeroRegion(tasState + TAS_EVENT_LOG_BASE, TAS_EVENT_SIZE * TAS_EVENT_CAPACITY)
    fastZeroRegion(tasCoords, 40000 * 12)
    fastZeroRegion(tasPlayCoords, 40000 * 12)

    local okR, errR = waitForRestart(ctx)
    if not okR then return false, "record restart failed: " .. tostring(errR) end
    -- After restart, the replay pointer may bounce through intermediate objects.
    -- Wait until replayCapture stabilizes (same value for 50ms) before acquiring context.
    local rcAddr = safeGetAddress("replayCapture")
    if rcAddr and rcAddr ~= 0 then
      local stableStart = nowSec()
      local lastSeen = readInteger(rcAddr) or 0
      while (nowSec() - stableStart) < 0.15 do
        sleep(10)
        local cur = readInteger(rcAddr) or 0
        if cur ~= lastSeen then
          lastSeen = cur
          stableStart = nowSec()
        end
      end
    end
    ctx, err = acquireContext(CONTEXT_ACQUIRE_TIMEOUT_SEC + 1.0, false)
    if not ctx then return false, "context reacquire failed: " .. tostring(err) end

    -- Zero-drift recording: write desired mask to tasState+0x60 each frame.
    -- Cave 2 reads it and injects via Win32+1830 at the exact same point as playback.
    -- This eliminates timing asymmetry (PostMessageW goes through the message pump
    -- at a different point in the frame than Cave 2's direct injection during playback).
    writeInteger(tasState + 0x60, 0) -- start with zero mask
    writeInteger(tasState + 0x00, 1) -- RECORD mode
    local frame = readFrameCounter(ctx)
    local endRecordFrame = eFrame + settle
    local guard = 0
    while true do
      guard = guard + 1
      if guard > 30000 then break end
      local nf, ferr = waitNextFrameStrict(ctx, frame, FRAME_WAIT_TIMEOUT_SEC)
      if not nf then
        writeInteger(tasState + 0x60, 0)
        writeInteger(tasState + 0x00, 0)
        return false, "record frame wait failed: " .. tostring(ferr)
      end
      frame = nf

      local desired = 0
      if frame >= sFrame and frame <= eFrame then
        desired = maskFn(frame - sFrame, holdFrames)
      end
      writeInteger(tasState + 0x60, desired)

      if frame >= endRecordFrame then
        break
      end
    end
    writeInteger(tasState + 0x60, 0)
    writeInteger(tasState + 0x00, 0) -- STOP

    local count = readInteger(tasState + 0x08) or 0
    if count <= 0 then
      return false, "recorded_count=0"
    end
    local eventCount = readInteger(tasState + 0x64) or 0
    local eventOverflowCount = readInteger(tasState + 0x74) or 0
    local eventSample = readTasEvents(tasState, eventCount, 512)
    local eventSampleTruncated = eventCount > #eventSample
    if playSource == TAS_INPUT_SOURCE_WM_EVENTS and eventCount <= 0 then
      return false, "event playback requested but eventCount=0"
    end
    note(string.format(
      "Recording done: recorded_count=%d eventCount=%d overflow=%d",
      count,
      eventCount,
      eventOverflowCount
    ))
    local recStartFrame = readInteger(tasState + 0x04) or 0
    local expectedVsRecordedMismatches = 0
    local firstExpectedRecordedMismatch = -1
    for i = 0, count - 1 do
      local absFr = recStartFrame + i
      local expected = 0
      if absFr >= sFrame and absFr <= eFrame then
        expected = maskFn(absFr - sFrame, holdFrames)
      end
      local got = readRecordedMaskAtIndex(tasState, i)
      if expected ~= got then
        expectedVsRecordedMismatches = expectedVsRecordedMismatches + 1
        if firstExpectedRecordedMismatch < 0 then
          firstExpectedRecordedMismatch = i
        end
      end
    end
    local recordedTransitions = collectMaskTransitionsFromLog(tasState, count, 24)
    local transitionDetails = buildTransitionDetails(recordedTransitions)

    local recFirstMove = computeRecFirstMove(tasCoords, count)
    if recFirstMove > 0 then
      writeInteger(tasState + 0x48, 0xFFFFFFFF)
      writeInteger(tasState + 0x4C, recFirstMove)
    else
      writeInteger(tasState + 0x48, 0)
      writeInteger(tasState + 0x4C, 0)
    end

    local originalLog = snapshotInputLog(tasState, count)
    local playbackLog = originalLog
    if playSource == TAS_INPUT_SOURCE_WM_MASK then
      if dShift ~= 0 or uShift ~= 0 then
        playbackLog = buildEdgeShiftedLog(playbackLog, count, dShift, uShift)
        note(string.format("Applied edge shifts down=%d up=%d", dShift, uShift))
      end
      if shift ~= 0 then
        local tmp = playbackLog
        playbackLog = {}
        for i = 0, count - 1 do
          local srcIdx = i + shift
          local v = 0
          if srcIdx >= 0 and srcIdx < count then
            v = tmp[srcIdx + 1] or 0
          end
          playbackLog[i + 1] = v & 0x3F
        end
        note(string.format("Applied global playback shift=%d", shift))
      end
      if playbackLog ~= originalLog then
        for i = 0, count - 1 do
          writeBytes(tasState + 0x100 + i, playbackLog[i + 1] or 0)
        end
      end
    elseif shift ~= 0 or dShift ~= 0 or uShift ~= 0 then
      note("Mask shifts requested, but ignored because playMode=event")
    end

    -- Start playback of recorded TAS log.
    note("Phase 2/2 PLAYBACK: restarting and replaying recorded log")
    writeInteger(tasState + 0x0C, 0)
    writeInteger(tasState + 0x18, 0)
    writeInteger(tasState + 0x30, injectMode)
    if injectMode == 1 then
      writeInteger(tasState + 0x14, ctx.postW or ctx.post or 0)
    end
    writeInteger(tasState + 0x34, -1)
    writeInteger(tasState + 0x38, -1)
    writeInteger(tasState + 0x3C, -1)
    writeInteger(tasState + 0x40, -1)
    writeInteger(tasState + 0x44, -1)
    writeInteger(tasState + 0x5C, playSource)
    writeInteger(tasState + 0x68, 0) -- play_event_pos
    writeInteger(tasState + 0x78, 0) -- play_event_miss_count

    local okP, errP = waitForRestart(ctx)
    if not okP then return false, "play restart failed: " .. tostring(errP) end
    -- Wait for replayCapture to stabilize (same fix as recording phase).
    if rcAddr and rcAddr ~= 0 then
      local stableStart = nowSec()
      local lastSeen = readInteger(rcAddr) or 0
      while (nowSec() - stableStart) < 0.15 do
        sleep(10)
        local cur = readInteger(rcAddr) or 0
        if cur ~= lastSeen then
          lastSeen = cur
          stableStart = nowSec()
        end
      end
    end
    ctx, err = acquireContext(CONTEXT_ACQUIRE_TIMEOUT_SEC + 1.0, false)
    if not ctx then return false, "context reacquire failed (play): " .. tostring(err) end

    writeInteger(tasState + 0x34, -1)
    writeInteger(tasState + 0x00, 2) -- PLAY mode
    local playStart = readFrameCounter(ctx)
    local observedPlaybackMaskByIndex = {}
    local playGuard = 0
    local hardStop = playStart + count + settle + 300
    while true do
      playGuard = playGuard + 1
      if playGuard > 30000 then break end
      local mode = readInteger(tasState + 0x00) or 0
      if mode == 0 then break end
      local fr = readFrameCounter(ctx)
      if fr >= hardStop then
        writeInteger(tasState + 0x00, 0)
        break
      end
      local idx = readInteger(tasState + 0x0C) or -1
      if idx >= 0 and idx < count then
        local observed = readInputMaskFromBuffer(ctx) & 0x03
        observedPlaybackMaskByIndex[idx] = observed
      end
      local nf = select(1, waitNextFrameStrict(ctx, fr, FRAME_WAIT_TIMEOUT_SEC))
      if not nf then break end
    end

    local playEventPos = readInteger(tasState + 0x68) or 0
    local playEventMissCount = readInteger(tasState + 0x78) or 0
    local firstEventDelta = computeFirstEventDelta(eventSample, playEventMissCount)

    local cmp = compareTasRecordedVsPlayback(tasState, tasCoords, tasPlayCoords, count, compareEps)
    local observedVsRecordedMismatches = 0
    local firstObservedRecordedMismatch = -1
    local observedSamples = 0
    for i = 0, count - 1 do
      local obs = observedPlaybackMaskByIndex[i]
      if type(obs) == "number" then
        observedSamples = observedSamples + 1
        local rec = (readRecordedMaskAtIndex(tasState, i) or 0) & 0x03
        if obs ~= rec then
          observedVsRecordedMismatches = observedVsRecordedMismatches + 1
          if firstObservedRecordedMismatch < 0 then
            firstObservedRecordedMismatch = i
          end
        end
      end
    end

    local driftNeighborhood = {}
    if cmp.firstDrift and cmp.firstDrift >= 0 then
      local a = math.max(0, cmp.firstDrift - 3)
      local b = math.min(count - 1, cmp.firstDrift + 4)
      for i = a, b do
        local rx = readFloat(tasCoords + i * 12) or 0
        local ry = readFloat(tasCoords + i * 12 + 4) or 0
        local rz = readFloat(tasCoords + i * 12 + 8) or 0
        local px = readFloat(tasPlayCoords + i * 12) or 0
        local py = readFloat(tasPlayCoords + i * 12 + 4) or 0
        local pz = readFloat(tasPlayCoords + i * 12 + 8) or 0
        local dx = px - rx
        local dy = py - ry
        local dz = pz - rz
        driftNeighborhood[#driftNeighborhood + 1] = {
          frame = i,
          recMask = readRecordedMaskAtIndex(tasState, i),
          obsMask = observedPlaybackMaskByIndex[i],
          drift = math.sqrt(dx * dx + dy * dy + dz * dz),
          dx = dx, dy = dy, dz = dz
        }
      end
    end

    local driftEdgeAttribution = {
      firstDrift = cmp.firstDrift or -1,
      nearestAnyFrame = -1,
      nearestAnyDelta = 999999,
      nearestAnyKind = "none",
      nearestAnyChanged = 0,
      nearestDownFrame = -1,
      nearestDownDelta = 999999,
      nearestDownBits = 0,
      nearestUpFrame = -1,
      nearestUpDelta = 999999,
      nearestUpBits = 0
    }
    if (cmp.firstDrift or -1) >= 0 and type(transitionDetails) == "table" then
      local fd = cmp.firstDrift
      for _, tr in ipairs(transitionDetails) do
        local fr = tr.frame or -1
        if fr >= 0 then
          local d = math.abs(fd - fr)
          if d < driftEdgeAttribution.nearestAnyDelta then
            driftEdgeAttribution.nearestAnyDelta = d
            driftEdgeAttribution.nearestAnyFrame = fr
            driftEdgeAttribution.nearestAnyKind = tr.kind or "mixed"
            driftEdgeAttribution.nearestAnyChanged = tr.changedBits or 0
          end
          if (tr.downBits or 0) ~= 0 and d < driftEdgeAttribution.nearestDownDelta then
            driftEdgeAttribution.nearestDownDelta = d
            driftEdgeAttribution.nearestDownFrame = fr
            driftEdgeAttribution.nearestDownBits = tr.downBits or 0
          end
          if (tr.upBits or 0) ~= 0 and d < driftEdgeAttribution.nearestUpDelta then
            driftEdgeAttribution.nearestUpDelta = d
            driftEdgeAttribution.nearestUpFrame = fr
            driftEdgeAttribution.nearestUpBits = tr.upBits or 0
          end
        end
      end
      if driftEdgeAttribution.nearestAnyDelta == 999999 then driftEdgeAttribution.nearestAnyDelta = -1 end
      if driftEdgeAttribution.nearestDownDelta == 999999 then driftEdgeAttribution.nearestDownDelta = -1 end
      if driftEdgeAttribution.nearestUpDelta == 999999 then driftEdgeAttribution.nearestUpDelta = -1 end
    end
    local edgeAttribution = buildEventEdgeAttribution(eventSample, playEventMissCount, transitionDetails, tasPlayCoords)

    local turnTiming = {}
    if type(recordedTransitions) == "table" then
      for _, t in ipairs(recordedTransitions) do
        local m = t.mask or 0
        local tf = t.frame or -1
        local isTurnMask = ((m & INPUT_MASK.LEFT) ~= 0) or ((m & INPUT_MASK.RIGHT) ~= 0)
        if tf >= 0 and isTurnMask then
          local recRespFrame, recYaw = detectTurnResponseFrame(tasCoords, tf, 24, 0.0005)
          local playRespFrame, playYaw = detectTurnResponseFrame(tasPlayCoords, tf, 24, 0.0005)
          local lag = -9999
          if recRespFrame >= 0 and playRespFrame >= 0 then
            lag = playRespFrame - recRespFrame
          end
          turnTiming[#turnTiming + 1] = {
            transitionFrame = tf,
            mask = m,
            recRespFrame = recRespFrame,
            playRespFrame = playRespFrame,
            lagFrames = lag,
            recRespYaw = recYaw,
            playRespYaw = playYaw,
            recSpeed = computeSpeedXZ(tasCoords, tf),
            playSpeed = computeSpeedXZ(tasPlayCoords, tf)
          }
        end
      end
    end

    return true, {
      method = "22PRecordPlayMulti",
      startFrame = sFrame,
      endFrame = eFrame,
      recorded = count,
      playbackShift = shift,
      downEdgeShift = dShift,
      upEdgeShift = uShift,
      playbackMode = injectMode,
      recordMode = recordModeName,
      playMode = playModeName,
      recordStartFrame = recStartFrame,
      eventCount = eventCount,
      eventOverflowCount = eventOverflowCount,
      playEventPos = playEventPos,
      playEventMissCount = playEventMissCount,
      firstEventDelta = firstEventDelta,
      edgeAttribution = edgeAttribution,
      eventSample = eventSample,
      eventSampleTruncated = eventSampleTruncated,
      result = cmp,
      expectedVsRecordedMismatches = expectedVsRecordedMismatches,
      firstExpectedRecordedMismatch = firstExpectedRecordedMismatch,
      observedVsRecordedMismatches = observedVsRecordedMismatches,
      firstObservedRecordedMismatch = firstObservedRecordedMismatch,
      observedSamples = observedSamples,
      recordedTransitions = recordedTransitions,
      transitionDetails = transitionDetails,
      driftNeighborhood = driftNeighborhood,
      driftEdgeAttribution = driftEdgeAttribution,
      turnTiming = turnTiming,
      summary = string.format(
        "recorded=%d recStart=%d recMode=%s playMode=%s inject=%d shift=%d ds/us=%d/%d firstMove=%d firstInput=%d transitions=%d firstDrift=%d maxDrift=%.9f at=%d compared=%d recMis=%d(obsFirst=%d) playMis=%d(playFirst=%d samples=%d) ev=%d of=%d evMiss=%d nearEdge=%s@%d d=%d",
        cmp.count or 0,
        recStartFrame or 0,
        recordModeName,
        playModeName,
        injectMode,
        shift,
        dShift,
        uShift,
        cmp.firstMove or -1,
        cmp.firstInput or -1,
        cmp.transitions or 0,
        cmp.firstDrift or -1,
        cmp.maxDrift or 0,
        cmp.maxDriftFrame or -1,
        cmp.compared or 0,
        expectedVsRecordedMismatches or 0,
        firstExpectedRecordedMismatch or -1,
        observedVsRecordedMismatches or 0,
        firstObservedRecordedMismatch or -1,
        observedSamples or 0,
        eventCount or 0,
        eventOverflowCount or 0,
        playEventMissCount or 0,
        driftEdgeAttribution.nearestAnyKind or "none",
        driftEdgeAttribution.nearestAnyFrame or -1,
        driftEdgeAttribution.nearestAnyDelta or -1
      )
    }
  end,
  run22PRecordPlayShiftSweep = function(startFrame, endFrame, epsilon)
    local shifts = { -1, 0, 1 }
    local runs = {}
    local best = nil
    for _, s in ipairs(shifts) do
      local ok, res = inputLabApi.run22PRecordPlayMulti(startFrame, endFrame, epsilon, nil, s, nil, nil, nil, "mask", "mask")
      if not ok then
        return false, "shift " .. tostring(s) .. " failed: " .. tostring(res)
      end
      runs[#runs + 1] = {
        shift = s,
        summary = res.summary,
        firstDrift = (res.result and res.result.firstDrift) or -1,
        maxDrift = (res.result and res.result.maxDrift) or math.huge
      }
      if (not best) or ((res.result and res.result.maxDrift or math.huge) < best.maxDrift) then
        best = {
          shift = s,
          maxDrift = (res.result and res.result.maxDrift) or math.huge,
          firstDrift = (res.result and res.result.firstDrift) or -1,
          summary = res.summary
        }
      end
    end
    return true, { runs = runs, best = best }
  end,
  runSingleById = function(id)
    local idx = findMethodIndexById(id)
    if not idx then return false, "unknown method id: " .. tostring(id) end
    local m = methods[idx]
    local stats, err = runMethodWithHooks(m)
    if not stats then
      return false, tostring(err)
    end

    local summary = formatStats(stats)
    if stats.hookNote then
      summary = "note=\"" .. tostring(stats.hookNote) .. "\" " .. summary
    end
    return true, summary
  end,
  runTraceById = function(id)
    local idx = findMethodIndexById(id)
    if not idx then return false, "unknown method id: " .. tostring(id) end
    local m = methods[idx]
    local stats, err = runMethodWithHooks(m)
    if not stats then
      return false, tostring(err)
    end
    return true, {
      summary = formatStats(stats),
      hookNote = stats.hookNote,
      stats = stats
    }
  end,
  runTwiceCompareById = function(id, epsilon)
    local idx = findMethodIndexById(id)
    if not idx then return false, "unknown method id: " .. tostring(id) end
    local m = methods[idx]

    local run1, err1 = runMethodWithHooks(m)
    if not run1 then return false, "run1 failed: " .. tostring(err1) end
    local run2, err2 = runMethodWithHooks(m)
    if not run2 then return false, "run2 failed: " .. tostring(err2) end

    local cmp = compareRunSamples(run1, run2, epsilon)
    local cmpWindow = compareRunFrameRange(
      run1,
      run2,
      run1.targetStartFrame or -1,
      run1.targetEndFrame or -1,
      epsilon
    )
    lastTraceRuns = { run1 = run1, run2 = run2 }
    lastTraceCompare = {
      full = cmp,
      window = cmpWindow
    }

    return true, {
      run1 = formatStats(run1),
      run2 = formatStats(run2),
      hookNote1 = run1.hookNote,
      hookNote2 = run2.hookNote,
      compare = cmp,
      compareWindow = cmpWindow
    }
  end,
  getLastTraceCompare = function()
    return lastTraceCompare
  end,
  getLastTraceRuns = function()
    return lastTraceRuns
  end,
  listMethods = function()
    local out = {}
    for i, m in ipairs(methods) do
      out[#out + 1] = {
        index = i,
        id = m.id,
        label = m.label,
        risky = m.risky and true or false
      }
    end
    return out
  end,
  setTiming = function(holdFrames, settleFrames, repeatCadence)
    if type(holdFrames) == "number" then
      HOLD_FRAMES = math.max(1, math.floor(holdFrames))
    end
    if type(settleFrames) == "number" then
      SETTLE_FRAMES = math.max(0, math.floor(settleFrames))
    end
    if type(repeatCadence) == "number" then
      POST_REPEAT_EVERY_N_FRAMES = math.max(1, math.floor(repeatCadence))
    end
    refreshHeader()
  end,
  setFrameWindow = function(startFrame, endFrame)
    if type(startFrame) ~= "number" or type(endFrame) ~= "number" then
      return false, "startFrame/endFrame must be numbers"
    end
    startFrame = math.max(0, math.floor(startFrame))
    endFrame = math.max(startFrame, math.floor(endFrame))
    HOLD_START_DELAY_FRAMES = startFrame
    HOLD_FRAMES = (endFrame - startFrame) + 1
    refreshHeader()
    return true, nil
  end,
  compareLastRunsInRange = function(startFrame, endFrame, epsilon)
    if type(lastTraceRuns) ~= "table" or not lastTraceRuns.run1 or not lastTraceRuns.run2 then
      return false, "no prior trace runs"
    end
    local cmp = compareRunFrameRange(lastTraceRuns.run1, lastTraceRuns.run2, startFrame, endFrame, epsilon)
    return true, cmp
  end,
  setWindowMode = function(isAbsolute)
    if isAbsolute == nil then
      return false, "isAbsolute must be true/false"
    end
    WINDOW_USE_ABSOLUTE_FRAME = isAbsolute and true or false
    refreshHeader()
    return true, nil
  end,
  getWindowMode = function()
    return {
      absolute = WINDOW_USE_ABSOLUTE_FRAME and true or false
    }
  end,
  getFrameWindow = function()
    return {
      absolute = WINDOW_USE_ABSOLUTE_FRAME and true or false,
      startFrame = HOLD_START_DELAY_FRAMES,
      endFrame = HOLD_START_DELAY_FRAMES + HOLD_FRAMES - 1
    }
  end,
  getTiming = function()
    return {
      windowAbsolute = WINDOW_USE_ABSOLUTE_FRAME and true or false,
      startDelayFrames = HOLD_START_DELAY_FRAMES,
      holdFrames = HOLD_FRAMES,
      settleFrames = SETTLE_FRAMES,
      repeatCadence = POST_REPEAT_EVERY_N_FRAMES
    }
  end,
  setOptions = function(opts)
    if type(opts) ~= "table" then return false, "opts must be table" end
    if opts.safeModeNoHooks ~= nil then
      SAFE_MODE_NO_HOOKS = opts.safeModeNoHooks and true or false
    end
    if opts.autoRestart ~= nil then
      AUTO_RESTART = opts.autoRestart and true or false
    end
    if opts.syntheticFrameFallback ~= nil then
      SYNTHETIC_FRAME_FALLBACK = opts.syntheticFrameFallback and true or false
    end
    return true, nil
  end,
  getOptions = function()
    return {
      safeModeNoHooks = SAFE_MODE_NO_HOOKS and true or false,
      autoRestart = AUTO_RESTART and true or false,
      syntheticFrameFallback = SYNTHETIC_FRAME_FALLBACK and true or false
    }
  end,
  getReplayHookSnapshot = function()
    return getReplayHookSnapshot()
  end,
  hasReplayTrace = function()
    return hasReplayTrace()
  end,
  setReplayTraceEnabled = function(enabled)
    return setReplayTraceEnabled(enabled and true or false)
  end,
  getReplayTraceSamples = function(startFrame, endFrame, limit)
    return readReplayTraceSamples(startFrame, endFrame, limit)
  end,
  acquireContext = function(requirePlayer)
    return acquireContext(CONTEXT_ACQUIRE_TIMEOUT_SEC, requirePlayer ~= false)
  end,
  resetStateTrace = function()
    return resetStateCallerTrace()
  end,
  getStateCallers = function(keyCode, limit)
    return getStateCallerStats(keyCode, limit)
  end,
  setStateForceCaller = function(addr)
    return setStateForceCaller(addr)
  end,
  getStateForceCaller = function()
    return getStateForceCaller()
  end,
  resetRawTrace = function(traceKey)
    return resetRawStateTrace(traceKey)
  end,
  setRawTraceKey = function(keyCode)
    return setRawTraceKey(keyCode)
  end,
  getRawTraceKey = function()
    return getRawTraceKey()
  end,
  getRawCallCount = function(keyCode)
    return readRawCallCount(keyCode)
  end,
  getRawCallCounts = function()
    return {
      gameCode = readRawCallCount(KEY_LEFT.game_code),
      vk = readRawCallCount(KEY_LEFT.vk)
    }
  end,
  getRawCallers = function(limit)
    return getRawCallerStats(limit)
  end,
  setRawForce = function(keyCode, value, caller)
    return setRawForce(keyCode, value, caller)
  end,
  getRawForce = function()
    return getRawForce()
  end,
  clearRawForce = function()
    return setRawForce(KEY_LEFT.game_code, -1, 0)
  end,
  setRawFrameWindow = function(startFrame, endFrame, keyCode, replayStorageAddr)
    return setRawFrameWindow(keyCode, startFrame, endFrame, replayStorageAddr)
  end,
  clearRawFrameWindow = function()
    return clearRawFrameWindow()
  end,
  getRawFrameWindow = function()
    return getRawFrameWindow()
  end,
  setRawWmFrameWindow = function(startFrame, endFrame, replayStorageAddr, mode, msgCapAddr, mask)
    return setRawWmFrameWindow(startFrame, endFrame, replayStorageAddr, mode, msgCapAddr, mask)
  end,
  setRawWmFullFrameWindow = function(startFrame, endFrame, replayStorageAddr, mask)
    local okCap, errCap = ensureWinMsgHook()
    if not okCap then
      return false, "winmsg cap hook failed: " .. tostring(errCap)
    end
    local capAddr = resolveTasMsgCapAddr()
    local maskValue = (type(mask) == "number") and (math.floor(mask) & 0x3F) or INPUT_MASK.LEFT
    return setRawWmFrameWindow(startFrame, endFrame, replayStorageAddr, 2, capAddr, maskValue)
  end,
  clearRawWmFrameWindow = function()
    return clearRawWmFrameWindow()
  end,
  getRawWmFrameWindow = function()
    return getRawWmFrameWindow()
  end,
  setPumpFrameWindow = function(startFrame, endFrame, replayStorageAddr)
    return setPumpFrameWindow(startFrame, endFrame, replayStorageAddr)
  end,
  clearPumpFrameWindow = function()
    return clearPumpFrameWindow()
  end,
  getPumpFrameWindow = function()
    return getPumpFrameWindow()
  end,
  hasRawFrameTrace = function()
    return hasRawFrameTrace()
  end,
  setRawReplayStorageAddr = function(addr)
    return setRawReplayStorageAddr(addr)
  end,
  resetRawFrameTrace = function(replayStorageAddr)
    return resetRawFrameTrace(replayStorageAddr)
  end,
  getRawFrameTraceSamples = function(startFrame, endFrame, limit)
    return readRawFrameTraceSamples(startFrame, endFrame, limit)
  end,
  resolveReplayStorageAddress = function()
    return resolveReplayStorageAddress()
  end,
  resetWmTrace = function()
    return resetWmTrace()
  end,
  getWmTrace = function(limit, startFrame, endFrame, kind)
    return getWmTrace(limit, startFrame, endFrame, kind)
  end,
  resetDispatchTrace = function()
    return resetDispatchTrace()
  end,
  getDispatchTrace = function(limit)
    return getDispatchTrace(limit)
  end,
  getDispatchSummary = function(limit)
    return getDispatchSummary(limit)
  end,

  -- Test 23: Overlapping keys — Forward, Fwd+Left, Fwd+Right, Fwd+Shift+Left, Fwd+Shift+Right
  run23 = function(startFrame, endFrame, epsilon, progressFn)
    local UP = INPUT_MASK.UP
    local LEFT = INPUT_MASK.LEFT
    local RIGHT = INPUT_MASK.RIGHT
    local SHIFT = INPUT_MASK.SHIFT
    local phases = {
      UP,                       -- forward
      UP + LEFT,                -- forward+left
      UP + RIGHT,               -- forward+right
      UP + SHIFT + LEFT,        -- forward+shift+left
      UP + SHIFT + RIGHT        -- forward+shift+right
    }
    local function maskFn23(i, total)
      if total < 5 then return 0 end
      local phase = math.floor(i / (total / #phases))
      if phase >= #phases then phase = #phases - 1 end
      return phases[phase + 1]
    end
    return inputLabApi.run22PRecordPlayMulti(startFrame, endFrame, epsilon, progressFn,
      { maskFn = maskFn23, recordMode = "mask", playMode = "mask" })
  end,

  -- Test 24: All-at-once combo — Left+Jump+Shift+Up
  run24 = function(startFrame, endFrame, epsilon, progressFn)
    local COMBO = INPUT_MASK.LEFT + INPUT_MASK.JUMP + INPUT_MASK.SHIFT + INPUT_MASK.UP
    local function maskFn24(i, total)
      if total < 4 then return 0 end
      -- 40% combo on, 20% off, 30% combo on, 10% off
      local p1 = math.floor(total * 0.40)
      local p2 = p1 + math.floor(total * 0.20)
      local p3 = p2 + math.floor(total * 0.30)
      if i < p1 then return COMBO end
      if i < p2 then return 0 end
      if i < p3 then return COMBO end
      return 0
    end
    return inputLabApi.run22PRecordPlayMulti(startFrame, endFrame, epsilon, progressFn,
      { maskFn = maskFn24, recordMode = "mask", playMode = "mask" })
  end
}

f.show()
print("Input deep-dive tester ready (inputLabApi available)")
