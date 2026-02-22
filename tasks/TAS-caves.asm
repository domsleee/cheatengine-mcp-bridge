// ============================================================================
// TAS Code Caves for Supreme Snowboarding v1.035
// ============================================================================
// Two caves needed:
//   1. Replay Capture Cave (on SG+0x9E8F0) - captures replay object pointer
//   2. TAS Main Cave (on SG+0x13FE40) - recording + playback logic
//
// Prerequisites:
//   - tasState: 64KB allocation (registered symbol)
//   - tasCoords: 512KB allocation (registered symbol)
//   - replayCapture: from replay capture cave (registered symbol)
//
// Install order: replay capture first, then TAS main cave.
// ============================================================================


// ============================================================================
// CAVE 1: Replay Capture
// ============================================================================
// Hooks the replay recording function entry.
// Captures ECX (replay object pointer) every frame to replayCapture symbol.
// This is the ONLY reliable way to get the replay object — no static pointer
// chain exists, and the pointer changes on F5 restart.
//
// Original instruction replaced: sub esp, 00000080 (6 bytes, we use 5 + 1 nop)
// ============================================================================

alloc(replayCapture, 256)
registersymbol(replayCapture)
alloc(replayCave, 128)
label(rcReturn)

Supreme_Game.dll+9E8F0:
  jmp replayCave
  nop
rcReturn:

replayCave:
  mov [replayCapture], ecx
  sub esp, 00000080
  jmp rcReturn


// ============================================================================
// CAVE 2: TAS Main Cave (PostMessage version — Approach A)
// ============================================================================
// Hooks Supreme::Cycle entry. Handles recording AND playback.
//
// NOTE: PostMessage playback is NON-DETERMINISTIC. The message queue delay
// varies per frame. This cave is kept as reference. A better injection method
// is needed for frame-accurate TAS.
//
// Original instructions replaced: push ebp / mov ebp,esp / push -01 (5 bytes)
//
// tasState layout:
//   +0x00: DWORD mode (0=off, 1=recording, 2=playback)
//   +0x04: DWORD start frame (replay frame when recording/playback started)
//   +0x08: DWORD recorded frame count
//   +0x0C: DWORD playback position (sequential counter)
//   +0x10: DWORD hwnd (game window handle, set by Lua before playback)
//   +0x14: DWORD PostMessageA address (set by Lua before playback)
//   +0x18: DWORD previous input bitmask (for change detection during playback)
//   +0x1C: DWORD current player pointer (written by cave: replay+0x84)
//   +0x20: float expected X (written during playback from tasCoords)
//   +0x24: float expected Y
//   +0x28: float expected Z
//   +0x2C: DWORD current replay pointer (written by cave from replayCapture)
//   +0x30: DWORD cached keyboard object (temp, used within single frame)
//   +0x50: DWORD debug bitmask (last recorded input)
//   +0x100: input log (1 byte per frame, bitmask)
//
// Input bitmask:
//   bit 0 = LEFT   (game_code 0x3A, VK 0x25, scan 0x4B)
//   bit 1 = RIGHT  (game_code 0x3B, VK 0x27, scan 0x4D)
//   bit 2 = UP     (game_code 0x38, VK 0x26, scan 0x48)
//   bit 3 = DOWN   (game_code 0x39, VK 0x28, scan 0x50)
//   bit 4 = JUMP   (game_codes 0x27 OR 0x28, VK 0xA2+0x11, scan 0x1D)
//   bit 5 = SHIFT  (game_codes 0x24 OR 0x25, VK 0x10+0xA0, scan 0x2A)
//
// tasCoords layout (512KB):
//   12 bytes per frame: float X (player+0xF8), float Y (+0xFC), float Z (+0x100)
// ============================================================================

alloc(tasCave, 4096)
label(rec_mode)
label(playback_mode)
label(playback_done)
label(done)
label(skip_left)
label(skip_right)
label(skip_up)
label(skip_down)
label(skip_jump)
label(skip_shift)
label(returnAddr)

registersymbol(tasCave)

tasCave:
  pushad
  pushfd

  // Get replay object from replayCapture (updated every frame by Cave 1)
  mov eax, [replayCapture]
  test eax, eax
  je done

  // Store replay pointer for Lua to read
  mov [tasState+2C], eax

  // Get player from replay+0x84
  mov ebp, [eax+84]
  mov [tasState+1C], ebp
  test ebp, ebp
  je done

  // Get replay frame counter
  mov ebx, [eax+14]

  // Branch on mode
  cmp dword ptr [tasState], 1
  je rec_mode
  cmp dword ptr [tasState], 2
  je playback_mode
  jmp done

// ---- RECORDING MODE ----
rec_mode:
  // Read key state buffer: [[[SG+0x1D5450]+0x530]+0x30]
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je done
  mov ecx, [ecx+530]
  test ecx, ecx
  je done
  mov ecx, [ecx+30]
  test ecx, ecx
  je done

  // Build bitmask from game key code buffer
  xor edx, edx

  cmp byte ptr [ecx+3A], 0    // LEFT
  je @f
  or dl, 01
@@:
  cmp byte ptr [ecx+3B], 0    // RIGHT
  je @f
  or dl, 02
@@:
  cmp byte ptr [ecx+38], 0    // UP
  je @f
  or dl, 04
@@:
  cmp byte ptr [ecx+39], 0    // DOWN
  je @f
  or dl, 08
@@:
  // JUMP: check BOTH game codes 0x28 and 0x27 (LCTRL + CTRL)
  cmp byte ptr [ecx+28], 0
  jne @f
  cmp byte ptr [ecx+27], 0
  je +3
@@:
  or dl, 10
@@:
  // SHIFT: check BOTH game codes 0x24 and 0x25 (SHIFT + LSHIFT)
  cmp byte ptr [ecx+24], 0
  jne @f
  cmp byte ptr [ecx+25], 0
  je +3
@@:
  or dl, 20
@@:

  // Store debug bitmask for Lua UI
  mov [tasState+50], edx

  // Calculate log offset = replay_frame - start_frame
  mov eax, ebx
  sub eax, [tasState+04]

  // Bounds check (max 40000 frames = 400 seconds)
  cmp eax, 9C40
  jnl done

  // Store input bitmask to log
  lea edi, [tasState+100]
  mov [eax+edi], dl

  // Store player coordinates to tasCoords (12 bytes per frame)
  lea edi, [eax+eax*2]        // edi = offset * 3
  shl edi, 2                   // edi = offset * 12
  add edi, tasCoords

  mov esi, [ebp+F8]            // X
  mov [edi], esi
  mov esi, [ebp+FC]            // Y
  mov [edi+04], esi
  mov esi, [ebp+100]           // Z
  mov [edi+08], esi

  // Update recorded count
  lea eax, [eax+01]
  mov [tasState+08], eax
  jmp done

// ---- PLAYBACK MODE (PostMessage — non-deterministic, see notes) ----
playback_mode:
  mov eax, [tasState+0C]       // playback position
  cmp eax, [tasState+08]       // past end of recording?
  jnl playback_done

  // Read this frame's input
  movzx esi, byte ptr [tasState+100+eax]

  // Load expected coordinates from tasCoords for drift comparison
  lea edx, [eax+eax*2]
  shl edx, 2
  add edx, tasCoords
  mov ecx, [edx]
  mov [tasState+20], ecx       // expected X
  mov ecx, [edx+04]
  mov [tasState+24], ecx       // expected Y
  mov ecx, [edx+08]
  mov [tasState+28], ecx       // expected Z

  // Advance playback position
  inc dword ptr [tasState+0C]

  // Change detection: XOR current mask with previous
  mov edi, [tasState+18]       // previous mask
  mov [tasState+18], esi       // update previous
  xor edi, esi                 // changed bits
  test edi, edi
  jz done                     // no changes = no messages needed

  // --- For each changed bit, PostMessage keydown or keyup ---

  // LEFT (bit 0)
  test edi, 1
  jz skip_left
  test esi, 1
  jz @f
  push 014B0001                // lParam down
  push 25                      // VK_LEFT
  push 100                     // WM_KEYDOWN
  push dword ptr [tasState+10] // hwnd
  call dword ptr [tasState+14] // PostMessageA
  jmp skip_left
@@:
  push C14B0001                // lParam up
  push 25
  push 101                     // WM_KEYUP
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
skip_left:

  // RIGHT (bit 1)
  test edi, 2
  jz skip_right
  test esi, 2
  jz @f
  push 014D0001
  push 27
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  jmp skip_right
@@:
  push C14D0001
  push 27
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
skip_right:

  // UP (bit 2)
  test edi, 4
  jz skip_up
  test esi, 4
  jz @f
  push 01480001
  push 26
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  jmp skip_up
@@:
  push C1480001
  push 26
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
skip_up:

  // DOWN (bit 3)
  test edi, 8
  jz skip_down
  test esi, 8
  jz @f
  push 01500001
  push 28
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  jmp skip_down
@@:
  push C1500001
  push 28
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
skip_down:

  // JUMP (bit 4) — must send BOTH VK_LCONTROL (0xA2) and VK_CONTROL (0x11)
  test edi, 10
  jz skip_jump
  test esi, 10
  jz @f
  // LCTRL keydown
  push 001D0001
  push 000000A2
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  // CTRL keydown
  push 001D0001
  push 11
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  jmp skip_jump
@@:
  // LCTRL keyup
  push C01D0001
  push 000000A2
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  // CTRL keyup
  push C01D0001
  push 11
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
skip_jump:

  // SHIFT (bit 5) — must send BOTH VK_SHIFT (0x10) and VK_LSHIFT (0xA0)
  test edi, 20
  jz skip_shift
  test esi, 20
  jz @f
  // SHIFT keydown
  push 002A0001
  push 10
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  // LSHIFT keydown
  push 002A0001
  push 000000A0
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  jmp skip_shift
@@:
  // SHIFT keyup
  push C02A0001
  push 10
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  // LSHIFT keyup
  push C02A0001
  push 000000A0
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
skip_shift:

  jmp done

playback_done:
  mov dword ptr [tasState], 0  // stop playback
  jmp done

done:
  popfd
  popad
  // Restore original instructions
  push ebp
  mov ebp, esp
  push -01
returnAddr:
  jmp Supreme_Game.dll+13FE45

// Install the hook
Supreme_Game.dll+13FE40:
  jmp tasCave
