// ============================================================================
// TAS Code Caves for Supreme Snowboarding v1.035
// ============================================================================
// Caves:
//   1) Replay Capture (SG+0x9E8F0): captures replay object pointer
//   1B) WinMsg Context Capture (Win32+0x1830): captures full message-call context
//   2) TAS Record/State (SG+0x13FE40): recording + state capture
//   3) TAS Playback Pump Hook (Kernel+0x497B): deterministic playback injection
//
// Core reliability goal:
//   - Keep playback synchronized to replay ticks
//   - Remove message-queue jitter as much as possible
//
// Injection modes (tasState+0x30):
//   0 = Direct WM handlers (legacy fallback)
//       Calls HMG_Cetsup_Win32.dll WM_KEYDOWN/WM_KEYUP handlers directly
//       from message-pump context.
//   1 = PostMessage fallback
//       Uses PostMessageA from the same pump hook.
//   2 = Full WinMsg handler (method 22 style, primary)
//       Calls HMG_Cetsup_Win32.dll+0x1830 with captured context and
//       deterministic replay-frame gating.
//   3 = DI buffer write + direct handlers (Option 3)
//       Cave 1C blocks ALL +3940/+3980 during playback (including Translate).
//       Cave 2 writes DI buffer AND calls +3940/+3980 for transitions.
//       Buffer write keeps DI state consistent; direct handlers update physics.
//   5 = Action-state direct write (experimental)
//       Writes SG input-context state dwords directly (no WM/DI handler calls).
//   6 = Pure buffer write (no handler calls)
//       Writes game key buffer directly at [SG+1D5450]+530+30.
//       No +3940/+3980 handler calls, no +1830, no PostMessage.
//       Relies on State() reading buffer[game_key_code] each frame.
//       Recording uses source=0 (buffer sample), playback writes buffer only.
//   8 = PostMessage from Cave 2 (game thread)
//       Posts WM_KEYDOWN/WM_KEYUP to the game window via PostMessageA.
//       Messages enter the window's message queue and are dispatched by the
//       main thread through the full WndProc → +1830 → +3940/+3980 chain.
//       Cave 1C allows +3940/+3980 passthrough for mode 8 (like mode 7).
//       Uses lookAhead: reads input[index + tasState+0x500] for timing.
//
// Prerequisites (allocated by Lua UI):
//   - tasState  (64KB, registersymbol)
//   - tasCoords (512KB, registersymbol)
//
// tasState layout used here:
//   +0x00 DWORD mode              (0=off, 1=record, 2=playback)
//   +0x04 DWORD record_start_frame (set to FFFFFFFF before REC; latched by cave)
//   +0x08 DWORD recorded_count
//   +0x0C DWORD playback_pos
//   +0x10 DWORD hwnd              (used by PostMessage mode + UI hotkeys)
//   +0x14 DWORD PostMessageA ptr  (used by PostMessage mode)
//   +0x18 DWORD prev_mask
//   +0x1C DWORD current_player_ptr
//   +0x20 float expected_x
//   +0x24 float expected_y
//   +0x28 float expected_z
//   +0x2C DWORD current_replay_ptr
//   +0x30 DWORD inject_mode       (0=direct, 1=PostMessage, 2=full WinMsg, 3=bufwrite+direct, 6=pure bufwrite, 8=PostMsg from Cave2)
//   +0x34 DWORD last_replay_frame (set to FFFFFFFF when PLAY starts)
//   +0x38 DWORD play_start_frame   (set to FFFFFFFF before PLAY; latched by cave)
//   +0x3C DWORD play_coords_index (last published tasPlayCoords index; FFFFFFFF=none)
//   +0x40 DWORD last_rec_offset   (last written record offset; FFFFFFFF=none; dedup guard)
//   +0x44 DWORD last_play_index   (last written play-coord index; FFFFFFFF=none; dedup guard)
//   +0x48 DWORD anchor_z_bits     (FFFFFFFF=self-capture mode; 0=disabled; other=captured anchor Z)
//   +0x4C DWORD rec_first_move   (recording frame index where movement first occurs; set by Lua)
//   +0x50 DWORD debug_mask
//   +0x5C DWORD rec_input_source   (0=buffer sample, 1=WM live-mask, 2=WM edge-events, 3=WM live+events+eat, 5=pre-pump PostMessage playback, 6=buffer+direct parity, 7=WM+inject parity with DI buffer suppress, 8=action-state sample experimental)
//   +0x60 DWORD rec_wm_live_mask   (updated in WinMsg hook, low 6 bits)
//   +0x64 DWORD rec_event_count
//   +0x68 DWORD play_event_pos
//   +0x6C DWORD rec_dispatch_seq
//   +0x70 DWORD rec_last_frame_seen
//   +0x74 DWORD rec_event_overflow_count
//   +0x78 DWORD play_event_miss_count
//   +0x7C DWORD scratch_edx_save    (event playback EDX preservation)
//   +0x80 DWORD cave2_injecting     (1=Cave 2 is calling Win32+1830, skip eat in Cave 1B)
//   +0x84 DWORD diag_buf_mask       (last buffer-sampled mask, always updated)
//   +0x88 DWORD diag_wm_mask        (last WM live mask from +0x60, always updated)
//   +0x8C DWORD play_buf_readback   (last buffer readback after write, for verify)
//   +0x90 DWORD play_buf_mismatch   (count of frames where readback != desired mask)
//   +0x94 DWORD diag_post_transitions (mode-5: changed-mask transitions processed in pre-pump)
//   +0x98 DWORD diag_post_frames      (mode-5: pre-pump frames that reached mask stage)
//   +0x9C DWORD pre_frame_gate        (mode-5: pre-pump per-frame dedup latch)
//   +0xA0 DWORD diag_pump_hits        (times tasPumpCave entry executed)
//   +0xA4 DWORD diag_mode5_wm_hits    (mode-5: key WM calls observed in Win32+1830 hook)
//   +0xA8 DWORD diag_rec_fullwm_inject_count  (persistent count: times fullwm injection fired during REC)
//   +0xAC DWORD diag_play_fullwm_entries  (playback: times tr_play_apply_fullwm was entered)
//   +0xB0 DWORD diag_play_msgcap_null_fallbacks  (playback: tasMsgCap was null, fell back to direct)
//   +0xB4 DWORD diag_mode5_ret_hits   (mode-5: count of observed Win32+1830 caller hits)
//   +0xB8 DWORD diag_rec_wm_key_hits  (record mode: tracked WM key edges seen in Win32 hook)
//   +0xBC DWORD diag_rec_wm_eat_hits  (record mode: tracked WM key edges eaten by Cave 1B)
//   +0xC0 DWORD diag_direct_down_hits (calls into Win32+3940 while TAS mode active)
//   +0xC4 DWORD diag_direct_up_hits   (calls into Win32+3980 while TAS mode active)
//   +0xC8 DWORD diag_direct_last_ret  (last return address that called +3940/+3980)
//   +0xCC DWORD diag_direct_ret_hits  (count of sampled return-address updates)
//   +0xD0 DWORD diag_rec_wm_inject_bypass_hits (record mode WM keys bypassing eat due TAS synthetic caller)
//   +0xD4 DWORD src1_wm_force_latch (source-1: latch synthetic +0x60 drive across down/up cycle)
//   +0xD8 DWORD postpump_injected (1=Cave3 post-pump handled injection this frame, Cave2 skips)
//   +0xDC DWORD diag_rec_direct_down_total  (REC-phase +3940 hits, NOT reset at PLAY start)
//   +0xE0 DWORD diag_rec_direct_up_total    (REC-phase +3980 hits, NOT reset at PLAY start)
//   +0xE4 DWORD diag_rec_prepump_mask       (buffer mask sampled at Cave3 pre-pump, last frame during REC)
//   +0xE8 DWORD diag_rec_postpump_mask      (buffer mask sampled at Cave3 post-pump, last frame during REC)
//   +0xEC DWORD diag_rec_buf_changed_in_pump   (count: frames where buf mask changed during pump)
//   +0xF0 DWORD diag_rec_buf_changed_post_pump (count: frames where buf mask changed between pump exit and Cave2)
//   +0xF4 DWORD diag_rec_direct_last_ret    (last return addr calling +3940/+3980 during REC, preserved)
//   +0xF8 DWORD diag_play_direct_entries    (playback: times tr_play_apply_direct was entered)
//   +0xFC DWORD diag_play_direct_calls     (playback: individual key handler calls from tr_play_apply_direct)
//   +0x500 DWORD postmsg_lookahead  (mode-8: read input[index+lookahead], default 1)
//   +0x504 DWORD diag_postmsg_calls (mode-8: total PostMessageA calls made)
//   +0x508 DWORD position_lock     (1=force player coords to match recording during playback)
//   +0x510 DWORD focus_hwnd_request (nonzero=HWND to focus via SFW; cleared by Cave 2)
//   +0x514 DWORD SetForegroundWindow_addr (stored by Lua for Cave 2 focus helper)
//   +0x520 DWORD force_fixed_tick  (1=force fixed tick count even when mode==0; for F5 restart determinism)
//   +0x524 DWORD diag_real_tick_sum  (accumulates real __ftol tick counts; never reset by cave)
//   +0x528 DWORD diag_forced_tick_sum (accumulates forced ticks when in fixed-tick mode)
//   +0x52C DWORD diag_frame_count    (render frame count since cave install)
//   +0x534 DWORD GetAsyncKeyState_addr (stored by Lua; used by Cave 2 REC mode 6 source 0)
//   +0xA000 rec_event_log (12 bytes/event: u16 offset, u16 seq, u8 bit, u8 down, u8 vk, u8 msgKind, u32 lParam)
//   (input log MOVED to separate tasInputLog allocation — was at +0x100 but overlapped +0x500 config)
//
// Input bitmask:
//   bit 0 LEFT   (VK 0x25, scan 0x4B)
//   bit 1 RIGHT  (VK 0x27, scan 0x4D)
//   bit 2 UP     (VK 0x26, scan 0x48)
//   bit 3 DOWN   (VK 0x28, scan 0x50)
//   bit 4 JUMP   (VK 0xA2 + VK 0x11, scan 0x1D)
//   bit 5 SHIFT  (VK 0x10 + VK 0xA0, scan 0x2A)
//
// tasCoords layout:
//   frame * 12 bytes: float X(player+0xF8), Y(+0xFC), Z(+0x100)
// ============================================================================

alloc(tasCaveVersion, 4)
registersymbol(tasCaveVersion)
tasCaveVersion:
  dd 26030103

alloc(tasPlayCoords, 524288)
registersymbol(tasPlayCoords)

alloc(tasInputLog, 65536)
registersymbol(tasInputLog)


// ============================================================================
// CAVE 1: Replay Capture
// ============================================================================
// Original overwritten instruction at SG+0x9E8F0:
//   sub esp,00000080  (6 bytes -> jmp + nop)
// ============================================================================

alloc(replayCapture, 256)
registersymbol(replayCapture)
alloc(replayCave, 128, Supreme_Game.dll+9E8F0)
label(rcReturn)
label(rcStore)
label(rcKeep)

Supreme_Game.dll+9E8F0:
  jmp replayCave
  nop
rcReturn:

replayCave:
  // Keep replay pointer stable while REC/PLAY is active.
  // The +9E8F0 site can be hit by non-replay flows; blindly overwriting
  // replayCapture mid-run can null out player capture and zero play coords.
  // v0x26022507: removed [eax+84] deref here — stale pointer after F5 restart
  // would crash. Just check non-NULL to keep; Cave 2 validates the chain.
  cmp dword ptr [tasState], 0
  je rcStore
  mov eax, [replayCapture]
  test eax, eax
  jne rcKeep
rcStore:
  mov [replayCapture], ecx
rcKeep:
  sub esp, 00000080
  jmp rcReturn


// ============================================================================
// CAVE 1B: WinMsg Context Capture (Win32+0x1830)
// ============================================================================
// Captures 'this' and trailing context args for full WinMsg replay path.
// Overwritten bytes at +0x1830 are recreated before jumping back to +0x1839.
// ============================================================================

alloc(tasMsgCap, 64)
registersymbol(tasMsgCap)
alloc(tasMsgCapCave, 512, HMG_Cetsup_Win32.dll+1830)
registersymbol(tasMsgCapCave)
label(tmcReturn)
label(tmcWmDone)
label(tmcWmCheckVk)
label(tmcWmHaveBit)
label(tmcWmKeyUp)
label(tmcWmMsgDown)
label(tmcWmMsgUp)
label(tmcWmApplyDown)
label(tmcWmAppendEvent)
label(tmcWmAppendHaveFrame)
label(tmcWmAppendHaveStart)
label(tmcWmAppendDoStore)
label(tmcVkRight)
label(tmcVkUp)
label(tmcVkDown)
label(tmcVkCtrl)
label(tmcVkShift)
label(tmcWmMsgSysDown)
label(tmcWmMsgSysUp)
label(tmcWmSetShift)
label(tmcWmBitDone)
label(tmcWmRecDone)
label(tmcWmEatNatural)
label(tmcWmAppendDo)
label(tmcMode5DiagHit)
label(tmcMode5DiagDone)

HMG_Cetsup_Win32.dll+1830:
  jmp tasMsgCapCave
  nop
  nop
  nop
  nop
tmcReturn:

tasMsgCapCave:
  mov [tasMsgCap], ecx
  mov eax, [esp+04]
  mov [tasMsgCap+04], eax
  mov eax, [esp+08]
  mov [tasMsgCap+08], eax
  mov eax, [esp+0C]
  mov [tasMsgCap+0C], eax
  mov eax, [esp+10]
  mov [tasMsgCap+10], eax
  mov eax, [esp+14]
  test eax, eax
  jne @f
  mov eax, 0B
@@:
  mov [tasMsgCap+14], eax
  mov eax, [esp+18]
  mov [tasMsgCap+18], eax

  // Mode-5 playback diagnostics: count key WM messages that actually reach
  // Win32+1830 (this hook). If this stays zero while transitions > 0, posted
  // messages are not traversing the same path as natural keyboard input.
  cmp dword ptr [tasState], 2
  jne tmcMode5DiagDone
  cmp dword ptr [tasState+5C], 5
  jne tmcMode5DiagDone
  mov eax, [esp+04]                 // uMsg
  cmp eax, 100
  je tmcMode5DiagHit
  cmp eax, 101
  je tmcMode5DiagHit
  cmp eax, 104
  je tmcMode5DiagHit
  cmp eax, 105
  jne tmcMode5DiagDone
tmcMode5DiagHit:
  inc dword ptr [tasState+A4]
  mov [tasState+A8], eax
  mov eax, [esp+08]                 // vk
  and eax, 0FF
  mov [tasState+AC], eax
  mov eax, [esp]                    // caller return address into Win32+1830
  mov [tasState+B0], eax
  inc dword ptr [tasState+B4]
tmcMode5DiagDone:

  // Optional recorder source: update live 6-bit mask directly from WM edges.
  // rec_input_source>=1 uses this WM live mask path (including source 7).
  // Skip when cave2_injecting=1 to avoid feedback loop: Cave 2's own fullwm
  // injection should NOT update the WM live mask (only natural WM messages should).
  cmp dword ptr [tasState], 1
  jne tmcWmDone
  cmp dword ptr [tasState+80], 0
  jne tmcWmDone                     // Cave 2 injecting: don't update WM mask
  cmp dword ptr [tasState+5C], 1
  jb tmcWmDone
  mov eax, [esp+04]                 // uMsg
  cmp eax, 100                      // WM_KEYDOWN
  je tmcWmMsgDown
  cmp eax, 104                      // WM_SYSKEYDOWN
  je tmcWmMsgSysDown
  cmp eax, 101                      // WM_KEYUP
  je tmcWmMsgUp
  cmp eax, 105                      // WM_SYSKEYUP
  je tmcWmMsgSysUp
  jmp tmcWmDone
tmcWmMsgDown:
  mov eax, 1                        // isDown
  mov ah, 00                        // msgKind=WM_KEYDOWN
  jmp tmcWmCheckVk
tmcWmMsgSysDown:
  mov eax, 1                        // isDown
  mov ah, 02                        // msgKind=WM_SYSKEYDOWN
  jmp tmcWmCheckVk
tmcWmMsgUp:
  xor eax, eax                      // isDown=0
  mov ah, 01                        // msgKind=WM_KEYUP
  jmp tmcWmCheckVk
tmcWmMsgSysUp:
  xor eax, eax                      // isDown=0
  mov ah, 03                        // msgKind=WM_SYSKEYUP
tmcWmCheckVk:
  xor edx, edx
  mov ecx, [esp+08]                 // VK
  cmp ecx, 25
  jne tmcVkRight
  mov edx, 01
tmcVkRight:
  cmp ecx, 27
  jne tmcVkUp
  mov edx, 02
tmcVkUp:
  cmp ecx, 26
  jne tmcVkDown
  mov edx, 04
tmcVkDown:
  cmp ecx, 28
  jne tmcVkCtrl
  mov edx, 08
tmcVkCtrl:
  cmp ecx, 11                       // CTRL
  je tmcWmHaveBit
  cmp ecx, 0A2                      // LCTRL
  jne tmcVkShift
tmcWmHaveBit:
  or edx, 10
tmcVkShift:
  cmp ecx, 10                       // SHIFT
  je tmcWmSetShift
  cmp ecx, 0A0                      // LSHIFT
  jne tmcWmBitDone
tmcWmSetShift:
  or edx, 20
tmcWmBitDone:
  test edx, edx
  jz tmcWmDone
  inc dword ptr [tasState+B8]
  mov byte ptr [tasMsgCap+1C], al   // cache isDown
  mov byte ptr [tasMsgCap+1D], ah   // cache msgKind
  mov byte ptr [tasMsgCap+1E], dl   // cache mapped bit

  // Apply to live mask first.
  mov ecx, [tasState+60]
  test al, al
  jnz tmcWmApplyDown
tmcWmKeyUp:
  not edx
  and ecx, edx
  not edx                           // restore bit value
  mov [tasState+60], ecx
  jmp tmcWmAppendEvent
tmcWmApplyDown:
  or ecx, edx
  mov [tasState+60], ecx
  jmp tmcWmAppendEvent

tmcWmAppendEvent:
  // Append ordered edge events only for event modes (2/3).
  // struct: u16 offset, u16 dispatchSeq, u8 bit, u8 isDown, u8 vk, u8 msgKind, u32 lParam
  cmp dword ptr [tasState+5C], 2
  je tmcWmAppendDo
  cmp dword ptr [tasState+5C], 3
  jne tmcWmRecDone
tmcWmAppendDo:
  mov ecx, [replayCapture]
  test ecx, ecx
  je tmcWmRecDone
  mov ecx, [ecx+14]                 // replay frame
  cmp ecx, [tasState+70]
  je tmcWmAppendHaveFrame
  mov [tasState+70], ecx
  mov dword ptr [tasState+6C], 0    // dispatch seq resets each frame
tmcWmAppendHaveFrame:
  cmp dword ptr [tasState+04], FFFFFFFF
  jne tmcWmAppendHaveStart
  mov [tasState+04], ecx            // latch start if needed
tmcWmAppendHaveStart:
  sub ecx, [tasState+04]            // offset
  js tmcWmRecDone
  cmp ecx, 0FFFF
  jae tmcWmRecDone
  mov eax, ecx                      // offset -> AX for store
  mov ecx, [tasState+64]            // event count
  cmp ecx, 0800                     // max events in 64KB state tail
  jb tmcWmAppendDoStore
  inc dword ptr [tasState+74]
  jmp tmcWmRecDone
tmcWmAppendDoStore:
  lea ecx, [ecx+ecx*2]
  shl ecx, 2                        // *12 bytes/event
  add ecx, tasState
  add ecx, A000
  mov word ptr [ecx], ax
  mov ax, word ptr [tasState+6C]
  mov word ptr [ecx+2], ax
  mov al, byte ptr [tasMsgCap+1E]
  mov byte ptr [ecx+4], al
  mov al, byte ptr [tasMsgCap+1C]
  mov byte ptr [ecx+5], al
  mov eax, [esp+08]
  mov byte ptr [ecx+6], al
  mov al, byte ptr [tasMsgCap+1D]
  mov byte ptr [ecx+7], al
  mov eax, [esp+0C]
  mov [ecx+8], eax
  inc dword ptr [tasState+64]
  inc dword ptr [tasState+6C]

tmcWmRecDone:
  // When inject_mode=6: eat tracked key messages so only Cave 2 injection
  // drives game state. This keeps recording/playback timing symmetric.
  // Skip eat while Cave 2 is actively injecting (cave2_injecting flag at +0x80),
  // otherwise injected Win32+1830 calls would be swallowed and controls die.
  cmp dword ptr [tasState+30], 6
  jne tmcWmDone
  cmp dword ptr [tasState+80], 0
  je tmcWmEatNatural
  inc dword ptr [tasState+D0]
  jmp tmcWmDone
tmcWmEatNatural:
  inc dword ptr [tasState+BC]
  mov al, 01
  ret 14

tmcWmDone:
  // Restore original `this` before replaying overwritten prologue bytes.
  mov ecx, [tasMsgCap]

  push esi
  mov esi, ecx
  mov ecx, [esp+08]
  xor al, al
  jmp HMG_Cetsup_Win32.dll+1839


// ============================================================================
// CAVE 1C: Direct Key Handler Diagnostics (Win32+0x3940 / +0x3980)
// ============================================================================
// These handlers are hit by non-WM key paths as well. We only log when TAS is
// active so dumps can reveal hidden parallel input routes.
// Overwritten bytes at each site (6 bytes):
//   sub esp,08
//   push esi
//   mov esi,ecx
// ============================================================================

alloc(tasDirectDownCave, 256, HMG_Cetsup_Win32.dll+3940)
registersymbol(tasDirectDownCave)
alloc(tasDirectUpCave, 256, HMG_Cetsup_Win32.dll+3980)
registersymbol(tasDirectUpCave)
label(tddLog)
label(tddPass)
label(tddBlock)
label(tddBlockRec)
label(tduLog)
label(tduPass)
label(tduBlock)
label(tduBlockRec)

HMG_Cetsup_Win32.dll+3940:
  jmp tasDirectDownCave
  nop

HMG_Cetsup_Win32.dll+3980:
  jmp tasDirectUpCave
  nop

tasDirectDownCave:
  // Block EXTERNAL +3940 during both REC (mode=1, inject_mode=6) and PLAY (mode=2).
  // During REC, Cave 2 reads GAKS and calls +3940/+3980 itself — external WM dispatch
  // calls are redundant and cause double-fire (drift between REC and PLAY).
  // Allow through when Cave 2 sets cave2_injecting flag (tasState+0x80).
  cmp dword ptr [tasState+80], 0
  jne tddPass                     // Cave 2 injection: always let through
  cmp dword ptr [tasState], 2
  je tddBlock
  cmp dword ptr [tasState], 1
  je tddBlockRec
  jmp tddPass                     // mode=0: not recording/playing, pass through
tddBlockRec:
  cmp dword ptr [tasState+30], 6
  je tddBlock                     // REC inject_mode=6: block (Cave 2 handles via GAKS)
  jmp tddPass                     // Other inject modes: pass through
tddBlock:
  cmp dword ptr [tasState+30], 7
  je tddPass                      // Mode 7: let real HID keyboard through
  cmp dword ptr [tasState+30], 8
  je tddPass                      // Mode 8: PostMessage WM flow — let through
  inc dword ptr [tasState+C0]
  ret 000C
tddLog:
  inc dword ptr [tasState+C0]
  mov eax, [esp]
  mov [tasState+C8], eax
  inc dword ptr [tasState+CC]
  inc dword ptr [tasState+DC]
  mov [tasState+F4], eax
tddPass:
  sub esp, 08
  push esi
  mov esi, ecx
  jmp HMG_Cetsup_Win32.dll+3946

tasDirectUpCave:
  // Block EXTERNAL +3980 during both REC (mode=1, inject_mode=6) and PLAY (mode=2).
  // Same logic as tasDirectDownCave — see comments there.
  cmp dword ptr [tasState+80], 0
  jne tduPass                     // Cave 2 injection: always let through
  cmp dword ptr [tasState], 2
  je tduBlock
  cmp dword ptr [tasState], 1
  je tduBlockRec
  jmp tduPass                     // mode=0: pass through
tduBlockRec:
  cmp dword ptr [tasState+30], 6
  je tduBlock                     // REC inject_mode=6: block
  jmp tduPass
tduBlock:
  cmp dword ptr [tasState+30], 7
  je tduPass                      // Mode 7: let real HID keyboard through
  cmp dword ptr [tasState+30], 8
  je tduPass                      // Mode 8: PostMessage WM flow — let through
  inc dword ptr [tasState+C4]
  ret 000C
tduLog:
  inc dword ptr [tasState+C4]
  mov eax, [esp]
  mov [tasState+C8], eax
  inc dword ptr [tasState+CC]
  inc dword ptr [tasState+E0]
  mov [tasState+F4], eax
tduPass:
  sub esp, 08
  push esi
  mov esi, ecx
  jmp HMG_Cetsup_Win32.dll+3986


// ============================================================================
// CAVE 2: TAS Record/State Cave (Supreme::Cycle)
// ============================================================================
// Original overwritten bytes at SG+0x13FE40 (5 bytes):
//   push ebp
//   mov ebp,esp
//   push -01
// ============================================================================

alloc(tasRecordCave, 12288, Supreme_Game.dll+13FE40)
registersymbol(tasRecordCave)
label(tr_rec_mode)
label(tr_play_mode)
label(tr_play_apply_fullwm)
// (removed: tr_play_m6_skip, tr_play_m6_bufwrite — no longer needed, mode 6 in Cave 3)
label(tr_play_apply_bufwrite)
label(tr_play_apply_postmsg)
label(tr_play_apply_action)
label(tr_play_action_left0)
label(tr_play_action_left_done)
label(tr_play_action_right0)
label(tr_play_action_right_done)
label(tr_play_action_up0)
label(tr_play_action_up_done)
label(tr_play_action_down0)
label(tr_play_action_down_done)
label(tr_play_action_jump0)
label(tr_play_action_jump_done)
label(tr_play_action_shift0)
label(tr_play_action_shift_done)
label(tr_play_action_done)
label(tr_play_action_c2)
label(tr_play_action_c4)
label(tr_play_action_c8)
label(tr_play_action_c10)
label(tr_play_action_c20)
label(tr_play_action_call_down)
label(tr_play_action_call_up)
label(tr_play_action_call_up2)
label(tr_play_action_call_up4)
label(tr_play_action_call_up8)
label(tr_play_action_call_up10)
label(tr_play_action_call_up20)
label(tr_play_action_call_done)
label(tr_play_action_ctx_left_ready)
label(tr_play_action_ctx_leftup_ready)
label(tr_play_action_ctx_right_ready)
label(tr_play_action_ctx_rightup_ready)
label(tr_pbw_left0)
label(tr_pbw_right0)
label(tr_pbw_up0)
label(tr_pbw_down0)
label(tr_pbw_jump0)
label(tr_pbw_shift0)
label(tr_pbw_left_done)
label(tr_pbw_right_done)
label(tr_pbw_up_done)
label(tr_pbw_down_done)
label(tr_pbw_jump_done)
label(tr_pbw_shift_done)
label(tr_pbw_done)
// label(tr_pbw_action_state) — removed in v0x26022732
label(tr_pbw_a_left0)
label(tr_pbw_a_left_done)
label(tr_pbw_a_right0)
label(tr_pbw_a_right_done)
label(tr_pbw_a_up0)
label(tr_pbw_a_up_done)
label(tr_pbw_a_down0)
label(tr_pbw_a_down_done)
// label(tr_pbw_action_done) — removed in v0x26022732
label(tr_play_apply_direct)
label(tr_play_direct_done)
label(tr_play_done_release)
label(tr_pbr_fallback)
label(tr_pas_release)
label(tr_pas_release_done)
label(tr_play_done_finalize)
label(tr_p_skip_left)
label(tr_p_skip_right)
label(tr_p_skip_up)
label(tr_p_skip_down)
label(tr_p_skip_jump)
label(tr_p_skip_shift)
label(tr_p_left_up)
label(tr_p_right_up)
label(tr_p_up_up)
label(tr_p_down_up)
label(tr_p_jump_up)
label(tr_p_shift_up)
label(tr_pd_skip_left)
label(tr_pd_skip_right)
label(tr_pd_skip_up)
label(tr_pd_skip_down)
label(tr_pd_skip_jump)
label(tr_pd_skip_shift)
label(tr_pd_left_up)
label(tr_pd_right_up)
label(tr_pd_up_up)
label(tr_pd_down_up)
label(tr_pd_jump_up)
label(tr_pd_shift_up)
label(tr_pr_right)
label(tr_pr_up)
label(tr_pr_down)
label(tr_pr_jump)
label(tr_pr_shift)
label(tr_pr_done)
label(tr_rec_skip_coords)
label(tr_rec_buf_done)
label(tr_rec_suppress_src7)
label(tr_rec_suppress)
label(tr_rec_source_done)
label(tr_rec_source_check1)
label(tr_rec_check_mode6)
label(tr_rec_have_mask)
label(tr_rec_inject)
label(tr_rec_inject_fullwm_check)
label(tr_rec_inject_legacy)
label(tr_rec_m6_l0)
label(tr_rec_m6_l_done)
label(tr_rec_m6_r0)
label(tr_rec_m6_r_done)
label(tr_rec_m6_u0)
label(tr_rec_m6_u_done)
label(tr_rec_m6_d0)
label(tr_rec_m6_d_done)
label(tr_rec_m6_j0)
label(tr_rec_m6_j_done)
label(tr_rec_m6_s0)
label(tr_rec_m6_s_done)
label(tr_rec_m6_buf_skip)
label(tr_rec_m6_buf_pop)
label(tr_rec_m6_as_done)
label(tr_rec_m6_as2_done)
label(tr_rec_inject_direct_mode)
label(tr_rec_inject_direct)
label(tr_rec_m6_gaks)
label(tr_rec_m6_gaks_done)
// (handler call labels removed in v0x26022727 — no handler calls from REC)
label(tr_rec_after_inject)
label(tr_ri_skip_left)
label(tr_ri_skip_right)
label(tr_ri_skip_up)
label(tr_ri_skip_down)
label(tr_ri_skip_jump)
label(tr_ri_skip_shift)
label(tr_ri_left_up)
label(tr_ri_right_up)
label(tr_ri_up_up)
label(tr_ri_down_up)
label(tr_ri_jump_up)
label(tr_ri_shift_up)
label(tr_rid_skip_left)
label(tr_rid_skip_right)
label(tr_rid_skip_up)
label(tr_rid_skip_down)
label(tr_rid_skip_jump)
label(tr_rid_skip_shift)
label(tr_rid_left_up)
label(tr_rid_right_up)
label(tr_rid_up_up)
label(tr_rid_down_up)
label(tr_rid_jump_up)
label(tr_rid_shift_up)
label(tr_play_skip_coords)
label(tr_play_latch_now)
label(tr_play_check_move)
label(tr_play_latch_done)
label(tr_play_frame0)
label(tr_play_frame_cur)
label(tr_play_m6_clamp)
label(tr_play_have_mask)
label(tr_play_event_mode)
label(tr_play_event_loop)
label(tr_play_event_miss)
label(tr_play_event_msg_up)
label(tr_play_event_msg_sysdown)
label(tr_play_event_msg_sysup)
label(tr_play_event_msg_ready)
label(tr_play_event_direct)
label(tr_play_event_call_down)
label(tr_play_event_direct_restore)
label(tr_play_event_update_mask)
label(tr_play_event_mask_up)
label(tr_pm_skip_left)
label(tr_pm_skip_right)
label(tr_pm_skip_up)
label(tr_pm_skip_down)
label(tr_pm_skip_jump)
label(tr_pm_skip_shift)
label(tr_pm_left_up)
label(tr_pm_right_up)
label(tr_pm_up_up)
label(tr_pm_down_up)
label(tr_pm_jump_up)
label(tr_pm_shift_up)
label(tr_pm_have_mask)
label(tr_pm_end_release)
label(tr_pm_rel_right)
label(tr_pm_rel_up)
label(tr_pm_rel_down)
label(tr_pm_rel_jump)
label(tr_pm_rel_shift)
label(tr_pm_rel_done)
label(tr_done)
label(tr_return)

tasRecordCave:
  pushad
  pushfd

  // Focus helper: if tasState+0x510 != 0, call SetForegroundWindow(HWND)
  // from main game thread. Lua sets +0x510 = HWND to request focus.
  cmp dword ptr [tasState+510], 0
  je tr_focus_done
  push dword ptr [tasState+510]
  call dword ptr [tasState+514]       // tasState+0x514 = &SetForegroundWindow
  mov dword ptr [tasState+510], 0     // clear request
tr_focus_done:

  // Replay ptr captured by Cave 1
  mov eax, [replayCapture]
  test eax, eax
  je tr_done
  mov [tasState+2C], eax

  // Player ptr for UI and coord capture
  mov ebp, [eax+84]
  mov [tasState+1C], ebp
  test ebp, ebp
  je tr_done

  // Replay frame counter
  mov ebx, [eax+14]

  // Playback in mode 2, record in mode 1.
  cmp dword ptr [tasState], 2
  je tr_play_mode
  cmp dword ptr [tasState], 1
  jne tr_done
  jmp tr_rec_mode

tr_play_mode:
  inc dword ptr [tasState+550]        // DIAG: play_mode entries (+0x550)
  // Keep replay frame visible for UI/debug.
  mov [tasState+34], ebx

  // Latch playback-start frame.
  // Movement-detection alignment (self-capture mode):
  //   +0x48 = FFFFFFFF -> capture initial Z from current frame, wait for change
  //   +0x48 = 0        -> disabled, simple latch
  //   +0x48 = other    -> anchor captured, compare current Z
  cmp dword ptr [tasState+38], FFFFFFFF
  jne tr_play_latch_done
  cmp dword ptr [tasState+48], 0
  je tr_play_latch_now
  cmp dword ptr [tasState+48], FFFFFFFF
  jne tr_play_check_move
  // Self-capture: grab initial Z on first playback tick
  mov ecx, [ebp+100]
  mov [tasState+48], ecx
  mov [tasState+B4], ecx          // diag: captured anchor Z
  mov [tasState+34], ebx          // diag: replay frame at anchor capture
  jmp tr_done
tr_play_check_move:
  // Compare current Z to captured anchor Z
  mov ecx, [ebp+100]
  cmp ecx, [tasState+48]
  je tr_done                      // still at initial position, keep waiting
  // Movement detected! Latch play_start = replay_frame - rec_first_move
  mov ecx, ebx
  sub ecx, [tasState+4C]
  mov [tasState+38], ecx
  jmp tr_play_latch_done
tr_play_latch_now:
  mov [tasState+38], ebx
tr_play_latch_done:

  // Map current replay frame to TAS index using latched playback-start frame.
  mov eax, ebx
  sub eax, [tasState+38]            // index = replay_frame - play_start_frame
  js tr_done                        // replay not yet at recorded start

  // End check.
  cmp eax, [tasState+08]            // recorded_count
  jae tr_play_done_release

  // Desired mask for this frame.
  // Legacy buffer-sampled recordings (source=0, inject_mode!=6) use input[index-1]
  // because the buffer sample captured state that was already applied at tick N-1.
  // inject_mode=6 + source=0 recordings inject from Cave2 (symmetric with playback),
  // so input[N] is the mask that drove physics at tick N → use input[index].
  // WM-sourced recordings (rec_input_source>=1) also use input[index].
  mov [tasState+0C], eax            // expose playback index for UI
  // inject_mode=6: read input[index+1] to compensate for fullwm one-tick delay.
  // Injection at Cave 2 is after Poll_Controllers, so the effect appears one tick late.
  // Lookahead compensates: inject input[N+1] during tick N so it takes effect at tick N+1.
  // Coord capture uses index-1 offset to stay aligned with recording.
  cmp dword ptr [tasState+30], 6
  jne @f
  inc eax
  cmp eax, [tasState+08]
  jae tr_play_m6_clamp
  movzx esi, byte ptr [tasInputLog+eax]
  dec eax
  jmp tr_play_have_mask
tr_play_m6_clamp:
  dec eax
  jmp tr_play_frame_cur
@@:
  cmp dword ptr [tasState+30], 8
  je tr_play_frame_cur              // inject_mode=8: always use input[index]
  cmp dword ptr [tasState+5C], 1
  jae tr_play_frame_cur
  test eax, eax
  jz tr_play_frame0
  movzx esi, byte ptr [tasState+FF+eax]   // input[index-1]
  jmp tr_play_have_mask
tr_play_frame_cur:
  movzx esi, byte ptr [tasInputLog+eax]  // input[index]
  jmp tr_play_have_mask
tr_play_frame0:
  xor esi, esi
tr_play_have_mask:

  // Dedup: only capture coords on FIRST tick for each index.
  cmp eax, [tasState+44]
  je tr_play_skip_coords
  mov [tasState+44], eax

  // Expected coords for drift UI (first tick only).
  lea edx, [eax+eax*2]
  shl edx, 2
  add edx, tasCoords
  mov ecx, [edx]
  mov [tasState+20], ecx
  mov ecx, [edx+04]
  mov [tasState+24], ecx
  mov ecx, [edx+08]
  mov [tasState+28], ecx

  // Capture playback-time actual coords (first tick only).
  lea edx, [eax+eax*2]
  shl edx, 2
  add edx, tasPlayCoords
  mov ecx, [ebp+F8]
  mov [edx], ecx
  mov ecx, [ebp+FC]
  mov [edx+04], ecx
  mov ecx, [ebp+100]
  mov [edx+08], ecx
  mov [tasState+3C], eax            // publish coordinate index after full write

tr_play_skip_coords:
  // Position lock is now handled by Cave 4 (post-physics hook at SG+0x84B7B).
  // Cave 4 fires AFTER the physics position update, so the override sticks.
  // inject_mode=7: hardware HID playback via Pico — no injection from cave,
  // CE Lua + Pico handle all key input. Just capture coords and advance frame.
  cmp dword ptr [tasState+30], 7
  je tr_done

  // inject_mode=8: PostMessage from Cave 2.
  // Re-read mask with lookAhead applied, then post WM_KEYDOWN/WM_KEYUP.
  cmp dword ptr [tasState+30], 8
  je tr_play_apply_postmsg

  // Cave 2 handles all playback injection at Supreme::Cycle entry.
  // Direct handlers (+3940/+3980) are blocked during playback by Cave 1C,
  // so the key buffer won't be overwritten between injection and physics read.

  // Pre-pump PostMessage playback path:
  // Cave 3 pre-pump handles WM injection (recording/parity path).
  cmp dword ptr [tasState+5C], 5
  je tr_done

  // Event-mode playback consumes ordered WM events (frame + dispatch seq).
  // Only sources 2 and 3 use event-based playback.
  cmp dword ptr [tasState+5C], 2
  je tr_play_event_mode
  cmp dword ptr [tasState+5C], 3
  je tr_play_event_mode

  // changed bits = prev ^ current.
  mov edi, [tasState+18]
  mov [tasState+18], esi
  xor edi, esi
  // DIAG: track every frame through this code path
  inc dword ptr [tasState+540]        // diag: play injection frames counter (+0x540)
  test edi, edi
  jz @f
  inc dword ptr [tasState+544]        // diag: frames where EDI!=0 (transitions, +0x544)
@@:

  // inject_mode=6: fullwm on transitions (via +1830).
  // Cave 3 pre-pump is dead (hook point not called during gameplay).
  // fullwm from Cave 2 steers but with ~8 drift due to mid-tick timing.
  cmp dword ptr [tasState+30], 6
  jne @f
  test edi, edi
  jz tr_done
  mov eax, [tasMsgCap]
  test eax, eax
  jz tr_done
  mov dword ptr [tasState+80], 1
  jmp tr_play_apply_fullwm
@@:
  // inject_mode=9: direct +3940/+3980 calls on transitions.
  // v0x26022809: cave2_injecting now properly set so Cave 1D allows through.
  // Previously direct calls were silently BLOCKED by Cave 1D.
  cmp dword ptr [tasState+30], 9
  jne @f
  test edi, edi
  jz tr_done
  jmp tr_play_apply_direct
@@:
  // inject_mode=3: DI buffer write + direct handlers (Option 3)
  // Bufwrite must happen EVERY frame (not just transitions) because the game
  // consumes/resets key effect each frame. Direct handlers only on transitions.
  cmp dword ptr [tasState+30], 3
  je tr_play_apply_bufwrite
  // inject_mode=5: direct action-state writes (experimental)
  cmp dword ptr [tasState+30], 5
  je tr_play_apply_action

  test edi, edi
  jz tr_done

  // Source 6 is deterministic direct-handler parity by design.
  cmp dword ptr [tasState+5C], 6
  je tr_play_apply_direct

  // Full WinMsg path (Win32+1830): includes dispatch (+3B10) and downstream
  // +3940/+3980 handlers. Direct buffer writes don't work because DirectInput
  // polling overwrites them before physics reads. The fullwm path survives DI
  // because +3940/+3980 set internal state that DI doesn't clear.
  // Set cave2_injecting so Cave 1C allows the downstream +3940/+3980 calls through.
  mov eax, [tasMsgCap]
  test eax, eax
  jne @f
  inc dword ptr [tasState+B0]             // diag: tasMsgCap null fallback count
  jmp tr_play_apply_direct
@@:
  mov dword ptr [tasState+80], 1
  jmp tr_play_apply_fullwm

tr_play_event_mode:
tr_play_event_loop:
  mov ecx, [tasState+68]            // play_event_pos
  cmp ecx, [tasState+64]            // rec_event_count
  jae tr_done
  lea edx, [ecx+ecx*2]
  shl edx, 2                        // *12 bytes/event
  add edx, tasState
  add edx, A000

  movzx ecx, word ptr [edx]         // event.frameOffset
  cmp ecx, eax                      // current playback offset
  jb tr_play_event_miss
  ja tr_done

  // msgKind -> uMsg
  movzx ebx, byte ptr [edx+7]
  cmp ebx, 1
  je tr_play_event_msg_up
  cmp ebx, 2
  je tr_play_event_msg_sysdown
  cmp ebx, 3
  je tr_play_event_msg_sysup
  mov ebx, 100
  jmp tr_play_event_msg_ready
tr_play_event_msg_up:
  mov ebx, 101
  jmp tr_play_event_msg_ready
tr_play_event_msg_sysdown:
  mov ebx, 104
  jmp tr_play_event_msg_ready
tr_play_event_msg_sysup:
  mov ebx, 105

tr_play_event_msg_ready:
  // Save EDX (event struct ptr) to scratch slot — calls below clobber it.
  mov [tasState+7C], edx
  mov dword ptr [tasState+80], 1    // allow Cave 1C passthrough for event injection
  mov ecx, [tasMsgCap]
  test ecx, ecx
  je tr_play_event_direct
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push dword ptr [edx+8]            // lParam
  movzx esi, byte ptr [edx+6]       // vk
  push esi
  push ebx                          // uMsg
  call HMG_Cetsup_Win32.dll+1830
  mov edx, [tasState+7C]            // restore EDX
  jmp tr_play_event_update_mask

tr_play_event_direct:
  // Fallback if full WinMsg context is unavailable.
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_play_event_direct_restore
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_play_event_direct_restore
  push dword ptr [edx+8]            // lParam
  mov esi, [edx+8]
  shr esi, 10
  and esi, 0FF
  push esi                          // scan
  movzx esi, byte ptr [edx+6]
  push esi                          // vk
  cmp ebx, 100
  je tr_play_event_call_down
  cmp ebx, 104
  je tr_play_event_call_down
  call HMG_Cetsup_Win32.dll+3980
  mov edx, [tasState+7C]            // restore EDX
  jmp tr_play_event_update_mask
tr_play_event_call_down:
  call HMG_Cetsup_Win32.dll+3940
  mov edx, [tasState+7C]            // restore EDX
  jmp tr_play_event_update_mask
tr_play_event_direct_restore:
  mov edx, [tasState+7C]            // restore EDX (no call made)

tr_play_event_update_mask:
  mov ecx, [tasState+18]
  movzx esi, byte ptr [edx+4]       // bit mask
  cmp byte ptr [edx+5], 0           // isDown
  je tr_play_event_mask_up
  or ecx, esi
  jmp @f
tr_play_event_mask_up:
  not esi
  and ecx, esi
@@:
  mov [tasState+18], ecx
  inc dword ptr [tasState+68]
  jmp tr_play_event_loop

tr_play_event_miss:
  inc dword ptr [tasState+78]
  inc dword ptr [tasState+68]
  jmp tr_play_event_loop

tr_play_m6_bufwrite:
  // Mode 6 playback: buffer write every frame, fullwm (+1830) on transitions.
  // First do the buffer write (shared code below), then route to fullwm.
  // Falls through to tr_play_apply_bufwrite, which writes buffer + pops ecx.
  // After buffer write, check transitions and go to fullwm if needed.

tr_play_apply_bufwrite_only:
  // Pure buffer write path: write key buffer, no handler calls.
  // Falls through to shared buffer write code, then exits to tr_done.
tr_play_apply_bufwrite:
  // Direct buffer write: resolve key buffer pointer, write each key byte.
  // ESI = desired 6-bit mask. Buffer at [SG+1D5450]+530+30.
  push ecx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_pbw_done
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_pbw_done
  mov ecx, [ecx+30]
  test ecx, ecx
  je tr_pbw_done
  // LEFT (bit 0) → buffer +0x3A
  test esi, 1
  jz tr_pbw_left0
  mov byte ptr [ecx+3A], 1
  jmp tr_pbw_left_done
tr_pbw_left0:
  mov byte ptr [ecx+3A], 0
tr_pbw_left_done:
  // RIGHT (bit 1) → buffer +0x3B
  test esi, 2
  jz tr_pbw_right0
  mov byte ptr [ecx+3B], 1
  jmp tr_pbw_right_done
tr_pbw_right0:
  mov byte ptr [ecx+3B], 0
tr_pbw_right_done:
  // UP (bit 2) → buffer +0x38
  test esi, 4
  jz tr_pbw_up0
  mov byte ptr [ecx+38], 1
  jmp tr_pbw_up_done
tr_pbw_up0:
  mov byte ptr [ecx+38], 0
tr_pbw_up_done:
  // DOWN (bit 3) → buffer +0x39
  test esi, 8
  jz tr_pbw_down0
  mov byte ptr [ecx+39], 1
  jmp tr_pbw_down_done
tr_pbw_down0:
  mov byte ptr [ecx+39], 0
tr_pbw_down_done:
  // JUMP (bit 4) → buffer +0x27 (LCTRL) and +0x28 (CTRL)
  test esi, 10
  jz tr_pbw_jump0
  mov byte ptr [ecx+27], 1
  mov byte ptr [ecx+28], 1
  jmp tr_pbw_jump_done
tr_pbw_jump0:
  mov byte ptr [ecx+27], 0
  mov byte ptr [ecx+28], 0
tr_pbw_jump_done:
  // SHIFT (bit 5) → buffer +0x24 (SHIFT) and +0x25 (LSHIFT)
  test esi, 20
  jz tr_pbw_shift0
  mov byte ptr [ecx+24], 1
  mov byte ptr [ecx+25], 1
  jmp tr_pbw_shift_done
tr_pbw_shift0:
  mov byte ptr [ecx+24], 0
  mov byte ptr [ecx+25], 0
tr_pbw_shift_done:
tr_pbw_done:
  pop ecx
  // v0x26022732: inject_mode=6 → buffer write + action_state + handler calls on transitions.
  // Buffer writes alone don't steer. Action_state at correct offsets (0xC4/CC/C8/D0).
  // Handler calls (+3940/+3980) via cave2_injecting flag for transitions.
  cmp dword ptr [tasState+30], 6
  jne tr_pbw_mode6_skip
  // Always write action_state (every frame)
  push ecx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_pbw_m6_as_done
  // LEFT
  test esi, 1
  jz tr_pbw_a_left0
  mov dword ptr [ecx+C4], 1
  jmp tr_pbw_a_left_done
tr_pbw_a_left0:
  mov dword ptr [ecx+C4], 0
tr_pbw_a_left_done:
  // RIGHT
  test esi, 2
  jz tr_pbw_a_right0
  mov dword ptr [ecx+CC], 1
  jmp tr_pbw_a_right_done
tr_pbw_a_right0:
  mov dword ptr [ecx+CC], 0
tr_pbw_a_right_done:
  // UP
  test esi, 4
  jz tr_pbw_a_up0
  mov dword ptr [ecx+C8], 1
  jmp tr_pbw_a_up_done
tr_pbw_a_up0:
  mov dword ptr [ecx+C8], 0
tr_pbw_a_up_done:
  // DOWN
  test esi, 8
  jz tr_pbw_a_down0
  mov dword ptr [ecx+D0], 1
  jmp tr_pbw_a_down_done
tr_pbw_a_down0:
  mov dword ptr [ecx+D0], 0
tr_pbw_a_down_done:
tr_pbw_m6_as_done:
  pop ecx
  // Route transitions through direct handlers (+3940/+3980).
  // Must use the SAME handler path as REC (direct +3940/+3980) for symmetry.
  // The fullwm path (+1830 Translate) causes ~8 drift due to extra state management.
  test edi, edi
  jz tr_done
  mov dword ptr [tasState+80], 1    // allow Cave 1C passthrough for +3940/+3980
  jmp tr_play_apply_direct           // call direct handlers for changed keys (EDI)
tr_pbw_mode6_skip:
  test edi, edi
  jz tr_done                          // no transitions → buffer written, skip direct handlers
  mov dword ptr [tasState+80], 1    // allow Cave 1C passthrough for +3940/+3980
  jmp tr_play_apply_direct           // call direct handlers for changed keys (EDI)

// (Dead code block tr_pbw_action_state removed in v0x26022732 — replaced by inline
// mode 6 action_state writes above that handle both pressed=1 and unpressed=0)

tr_play_apply_action:
  inc dword ptr [tasState+F8]             // diag: mode5 action path entries
  // Experimental: write action-state dwords directly on the SG input context.
  // This bypasses WM/DI buffer handlers and targets the state that higher-level
  // key checks read (see SG+DA0C00 notes).
  // ESI = desired 6-bit mask.
  push ecx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_play_action_done
  // LEFT (VK 0x25): [ctx + 0x30 + 0x25*4] = [ctx + 0xC4]
  test esi, 1
  jz tr_play_action_left0
  mov dword ptr [ecx+C4], 1
  mov byte ptr [ecx+455], 1
  jmp tr_play_action_left_done
tr_play_action_left0:
  mov dword ptr [ecx+C4], 0
  mov byte ptr [ecx+455], 0
tr_play_action_left_done:
  // RIGHT (VK 0x27): [ctx + 0xCC]
  test esi, 2
  jz tr_play_action_right0
  mov dword ptr [ecx+CC], 1
  mov byte ptr [ecx+457], 1
  jmp tr_play_action_right_done
tr_play_action_right0:
  mov dword ptr [ecx+CC], 0
  mov byte ptr [ecx+457], 0
tr_play_action_right_done:
  // UP (VK 0x26): [ctx + 0xC8]
  test esi, 4
  jz tr_play_action_up0
  mov dword ptr [ecx+C8], 1
  mov byte ptr [ecx+456], 1
  jmp tr_play_action_up_done
tr_play_action_up0:
  mov dword ptr [ecx+C8], 0
  mov byte ptr [ecx+456], 0
tr_play_action_up_done:
  // DOWN (VK 0x28): [ctx + 0xD0]
  test esi, 8
  jz tr_play_action_down0
  mov dword ptr [ecx+D0], 1
  mov byte ptr [ecx+458], 1
  jmp tr_play_action_down_done
tr_play_action_down0:
  mov dword ptr [ecx+D0], 0
  mov byte ptr [ecx+458], 0
tr_play_action_down_done:
  // JUMP (VK 0x11): [ctx + 0x74]
  test esi, 10
  jz tr_play_action_jump0
  mov dword ptr [ecx+74], 1
  mov byte ptr [ecx+441], 1
  jmp tr_play_action_jump_done
tr_play_action_jump0:
  mov dword ptr [ecx+74], 0
  mov byte ptr [ecx+441], 0
tr_play_action_jump_done:
  // SHIFT (VK 0x10): [ctx + 0x70]
  test esi, 20
  jz tr_play_action_shift0
  mov dword ptr [ecx+70], 1
  mov byte ptr [ecx+440], 1
  jmp tr_play_action_shift_done
tr_play_action_shift0:
  mov dword ptr [ecx+70], 0
  mov byte ptr [ecx+440], 0
tr_play_action_shift_done:
  // Also pulse key-specific Win32 helpers on transitions to mirror +1830
  // action notifications more closely than a generic +4DC0 call.
  // EDI = changed bits, ESI = desired mask.
  test edi, edi
  jz tr_play_action_done

  test edi, 1
  jz tr_play_action_c2
  test esi, 1
  jz tr_play_action_call_up
tr_play_action_call_down:
  mov ecx, [tasMsgCap+2C]
  test ecx, ecx
  jne @f
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_play_action_c2
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_play_action_c2
  jmp tr_play_action_ctx_left_ready
@@:
  mov ecx, [ecx+04]
  test ecx, ecx
  je tr_play_action_c2
tr_play_action_ctx_left_ready:
  inc dword ptr [tasState+FC]
  push 014B0001
  push 25
  push 1
  call HMG_Cetsup_Win32.dll+3CB0
  jmp tr_play_action_c2
tr_play_action_call_up:
  mov ecx, [tasMsgCap+2C]
  test ecx, ecx
  jne @f
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_play_action_c2
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_play_action_c2
  jmp tr_play_action_ctx_leftup_ready
@@:
  mov ecx, [ecx+04]
  test ecx, ecx
  je tr_play_action_c2
tr_play_action_ctx_leftup_ready:
  inc dword ptr [tasState+FC]
  push C14B0001
  push 25
  push 0
  call HMG_Cetsup_Win32.dll+3CB0
tr_play_action_c2:
  test edi, 2
  jz tr_play_action_c4
  test esi, 2
  jz tr_play_action_call_up2
  mov ecx, [tasMsgCap+2C]
  test ecx, ecx
  jne @f
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_play_action_c4
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_play_action_c4
  jmp tr_play_action_ctx_right_ready
@@:
  mov ecx, [ecx+04]
  test ecx, ecx
  je tr_play_action_c4
tr_play_action_ctx_right_ready:
  inc dword ptr [tasState+FC]
  push 014D0001
  push 27
  push 1
  call HMG_Cetsup_Win32.dll+3CB0
  jmp tr_play_action_c4
tr_play_action_call_up2:
  mov ecx, [tasMsgCap+2C]
  test ecx, ecx
  jne @f
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_play_action_c4
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_play_action_c4
  jmp tr_play_action_ctx_rightup_ready
@@:
  mov ecx, [ecx+04]
  test ecx, ecx
  je tr_play_action_c4
tr_play_action_ctx_rightup_ready:
  inc dword ptr [tasState+FC]
  push C14D0001
  push 27
  push 0
  call HMG_Cetsup_Win32.dll+3CB0
tr_play_action_c4:
  test edi, 4
  jz tr_play_action_c8
  test esi, 4
  jz tr_play_action_call_up4
  push 1
  call HMG_Cetsup_Win32.dll+4DC0
  jmp tr_play_action_c8
tr_play_action_call_up4:
  push 0
  call HMG_Cetsup_Win32.dll+4DC0
tr_play_action_c8:
  test edi, 8
  jz tr_play_action_c10
  test esi, 8
  jz tr_play_action_call_up8
  push 1
  call HMG_Cetsup_Win32.dll+4DC0
  jmp tr_play_action_c10
tr_play_action_call_up8:
  push 0
  call HMG_Cetsup_Win32.dll+4DC0
tr_play_action_c10:
  test edi, 10
  jz tr_play_action_c20
  test esi, 10
  jz tr_play_action_call_up10
  push 1
  call HMG_Cetsup_Win32.dll+4DC0
  jmp tr_play_action_c20
tr_play_action_call_up10:
  push 0
  call HMG_Cetsup_Win32.dll+4DC0
tr_play_action_c20:
  test edi, 20
  jz tr_play_action_call_done
  test esi, 20
  jz tr_play_action_call_up20
  push 1
  call HMG_Cetsup_Win32.dll+4DC0
  jmp tr_play_action_call_done
tr_play_action_call_up20:
  push 0
  call HMG_Cetsup_Win32.dll+4DC0
tr_play_action_call_done:
tr_play_action_done:
  pop ecx
  jmp tr_done

tr_play_apply_fullwm:
  inc dword ptr [tasState+AC]             // diag: tr_play_apply_fullwm entries
  // LEFT (bit 0)
  test edi, 1
  jz tr_p_skip_left
  test esi, 1
  jz tr_p_left_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 014B0001
  push 25
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tr_p_skip_left
tr_p_left_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C14B0001
  push 25
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_p_skip_left:

  // RIGHT (bit 1)
  test edi, 2
  jz tr_p_skip_right
  test esi, 2
  jz tr_p_right_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 014D0001
  push 27
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tr_p_skip_right
tr_p_right_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C14D0001
  push 27
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_p_skip_right:

  // UP (bit 2)
  test edi, 4
  jz tr_p_skip_up
  test esi, 4
  jz tr_p_up_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 01480001
  push 26
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tr_p_skip_up
tr_p_up_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C1480001
  push 26
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_p_skip_up:

  // DOWN (bit 3)
  test edi, 8
  jz tr_p_skip_down
  test esi, 8
  jz tr_p_down_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 01500001
  push 28
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tr_p_skip_down
tr_p_down_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C1500001
  push 28
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_p_skip_down:

  // JUMP (bit 4)
  test edi, 10
  jz tr_p_skip_jump
  test esi, 10
  jz tr_p_jump_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 001D0001
  push 000000A2
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tr_p_skip_jump
tr_p_jump_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C01D0001
  push 000000A2
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_p_skip_jump:

  // SHIFT (bit 5)
  test edi, 20
  jz tr_p_skip_shift
  test esi, 20
  jz tr_p_shift_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 002A0001
  push 10
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tr_p_skip_shift
tr_p_shift_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C02A0001
  push 10
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_p_skip_shift:
  mov dword ptr [tasState+80], 0          // clear cave2_injecting after fullwm playback
  jmp tr_done

tr_play_apply_direct:
  inc dword ptr [tasState+F8]             // diag: tr_play_apply_direct entries
  // v0x26022809: set cave2_injecting so Cave 1D allows +3940/+3980 through.
  // Previously direct calls were BLOCKED because this flag was never set!
  mov dword ptr [tasState+80], 1
  // Resolve keyboard object: [SG+0x1D5450]+0x530.
  mov ebx, [Supreme_Game.dll+1D5450]
  test ebx, ebx
  je tr_play_direct_done
  mov ebx, [ebx+530]
  test ebx, ebx
  je tr_play_direct_done
  // Safety: check [ebx+30] (buffer ptr) is valid. +3940 dereferences it internally.
  cmp dword ptr [ebx+30], 0
  je tr_play_direct_done

  // LEFT (bit 0)
  test edi, 1
  jz tr_pd_skip_left
  inc dword ptr [tasState+FC]             // diag: direct handler call count
  test esi, 1
  jz tr_pd_left_up
  mov ecx, ebx
  push 014B0001
  push 4B
  push 25
  call HMG_Cetsup_Win32.dll+3940
  jmp tr_pd_skip_left
tr_pd_left_up:
  mov ecx, ebx
  push C14B0001
  push 4B
  push 25
  call HMG_Cetsup_Win32.dll+3980
tr_pd_skip_left:
  // RIGHT (bit 1)
  test edi, 2
  jz tr_pd_skip_right
  test esi, 2
  jz tr_pd_right_up
  mov ecx, ebx
  push 014D0001
  push 4D
  push 27
  call HMG_Cetsup_Win32.dll+3940
  jmp tr_pd_skip_right
tr_pd_right_up:
  mov ecx, ebx
  push C14D0001
  push 4D
  push 27
  call HMG_Cetsup_Win32.dll+3980
tr_pd_skip_right:
  // UP (bit 2)
  test edi, 4
  jz tr_pd_skip_up
  test esi, 4
  jz tr_pd_up_up
  mov ecx, ebx
  push 01480001
  push 48
  push 26
  call HMG_Cetsup_Win32.dll+3940
  jmp tr_pd_skip_up
tr_pd_up_up:
  mov ecx, ebx
  push C1480001
  push 48
  push 26
  call HMG_Cetsup_Win32.dll+3980
tr_pd_skip_up:
  // DOWN (bit 3)
  test edi, 8
  jz tr_pd_skip_down
  test esi, 8
  jz tr_pd_down_up
  mov ecx, ebx
  push 01500001
  push 50
  push 28
  call HMG_Cetsup_Win32.dll+3940
  jmp tr_pd_skip_down
tr_pd_down_up:
  mov ecx, ebx
  push C1500001
  push 50
  push 28
  call HMG_Cetsup_Win32.dll+3980
tr_pd_skip_down:
  // JUMP (bit 4)
  test edi, 10
  jz tr_pd_skip_jump
  test esi, 10
  jz tr_pd_jump_up
  mov ecx, ebx
  push 001D0001
  push 1D
  push 000000A2
  call HMG_Cetsup_Win32.dll+3940
  jmp tr_pd_skip_jump
tr_pd_jump_up:
  mov ecx, ebx
  push C01D0001
  push 1D
  push 000000A2
  call HMG_Cetsup_Win32.dll+3980
tr_pd_skip_jump:
  // SHIFT (bit 5)
  test edi, 20
  jz tr_pd_skip_shift
  test esi, 20
  jz tr_pd_shift_up
  mov ecx, ebx
  push 002A0001
  push 2A
  push 10
  call HMG_Cetsup_Win32.dll+3940
  jmp tr_pd_skip_shift
tr_pd_shift_up:
  mov ecx, ebx
  push C02A0001
  push 2A
  push 10
  call HMG_Cetsup_Win32.dll+3980
tr_pd_skip_shift:
tr_play_direct_done:
  mov dword ptr [tasState+80], 0          // clear cave2_injecting after direct playback
  jmp tr_done

tr_play_apply_postmsg:
  // inject_mode=8: PostMessage WM_KEYDOWN/WM_KEYUP from Cave 2 (game thread).
  // Messages queue into the game window and are dispatched by the main thread
  // through the full WndProc → +1830 → +3940/+3980 chain.
  // Re-read mask with lookAhead: input[index + tasState+0x500].
  // EAX = current playback index, ESI = mask at current index.
  push eax
  mov ecx, [tasState+500]           // lookAhead (default 1)
  add eax, ecx
  // Clamp to recorded_count - 1
  mov ecx, [tasState+08]
  test ecx, ecx
  jz tr_pm_have_mask
  dec ecx
  cmp eax, ecx
  jbe @f
  mov eax, ecx                      // clamp to last frame
@@:
  movzx esi, byte ptr [tasInputLog+eax]  // input[index + lookAhead]
tr_pm_have_mask:
  pop eax

  // Changed bits = prev ^ current
  mov edi, [tasState+18]
  mov [tasState+18], esi
  xor edi, esi
  test edi, edi
  jz tr_done                          // no transitions → nothing to post

  // Verify PostMessageA and hwnd are available
  cmp dword ptr [tasState+14], 0
  je tr_done
  cmp dword ptr [tasState+10], 0
  je tr_done

  // LEFT (bit 0): VK=0x25, scan=0x4B
  test edi, 1
  jz tr_pm_skip_left
  test esi, 1
  jz tr_pm_left_up
  push 014B0001                      // lParam: scan=4B, repeat=1
  push 25                            // wParam: VK_LEFT
  push 100                           // uMsg: WM_KEYDOWN
  push dword ptr [tasState+10]       // hWnd
  call dword ptr [tasState+14]       // PostMessageA
  inc dword ptr [tasState+504]
  jmp tr_pm_skip_left
tr_pm_left_up:
  push C14B0001                      // lParam: scan=4B, release+transition bits
  push 25                            // wParam: VK_LEFT
  push 101                           // uMsg: WM_KEYUP
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  inc dword ptr [tasState+504]
tr_pm_skip_left:

  // RIGHT (bit 1): VK=0x27, scan=0x4D
  test edi, 2
  jz tr_pm_skip_right
  test esi, 2
  jz tr_pm_right_up
  push 014D0001
  push 27
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  inc dword ptr [tasState+504]
  jmp tr_pm_skip_right
tr_pm_right_up:
  push C14D0001
  push 27
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  inc dword ptr [tasState+504]
tr_pm_skip_right:

  // UP (bit 2): VK=0x26, scan=0x48
  test edi, 4
  jz tr_pm_skip_up
  test esi, 4
  jz tr_pm_up_up
  push 01480001
  push 26
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  inc dword ptr [tasState+504]
  jmp tr_pm_skip_up
tr_pm_up_up:
  push C1480001
  push 26
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  inc dword ptr [tasState+504]
tr_pm_skip_up:

  // DOWN (bit 3): VK=0x28, scan=0x50
  test edi, 8
  jz tr_pm_skip_down
  test esi, 8
  jz tr_pm_down_up
  push 01500001
  push 28
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  inc dword ptr [tasState+504]
  jmp tr_pm_skip_down
tr_pm_down_up:
  push C1500001
  push 28
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  inc dword ptr [tasState+504]
tr_pm_skip_down:

  // JUMP (bit 4): VK=0xA2 (LCONTROL), scan=0x1D
  test edi, 10
  jz tr_pm_skip_jump
  test esi, 10
  jz tr_pm_jump_up
  push 001D0001
  push 000000A2
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  inc dword ptr [tasState+504]
  jmp tr_pm_skip_jump
tr_pm_jump_up:
  push C01D0001
  push 000000A2
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  inc dword ptr [tasState+504]
tr_pm_skip_jump:

  // SHIFT (bit 5): VK=0x10 (SHIFT), scan=0x2A
  test edi, 20
  jz tr_pm_skip_shift
  test esi, 20
  jz tr_pm_shift_up
  push 002A0001
  push 10
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  inc dword ptr [tasState+504]
  jmp tr_pm_skip_shift
tr_pm_shift_up:
  push C02A0001
  push 10
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  inc dword ptr [tasState+504]
tr_pm_skip_shift:

  jmp tr_done

// Mode 8 end-of-playback release: post WM_KEYUP for all held keys
tr_pm_end_release:
  test esi, 1
  jz tr_pm_rel_right
  push C14B0001
  push 25
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
tr_pm_rel_right:
  test esi, 2
  jz tr_pm_rel_up
  push C14D0001
  push 27
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
tr_pm_rel_up:
  test esi, 4
  jz tr_pm_rel_down
  push C1480001
  push 26
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
tr_pm_rel_down:
  test esi, 8
  jz tr_pm_rel_jump
  push C1500001
  push 28
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
tr_pm_rel_jump:
  test esi, 10
  jz tr_pm_rel_shift
  push C01D0001
  push 000000A2
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
tr_pm_rel_shift:
  test esi, 20
  jz tr_pm_rel_done
  push C02A0001
  push 10
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
tr_pm_rel_done:
  jmp tr_play_done_finalize

tr_play_done_release:
  mov esi, [tasState+18]
  test esi, esi
  jz tr_play_done_finalize

  // Source 6 release must mirror direct-handler parity path.
  cmp dword ptr [tasState+5C], 6
  je tr_pr_done
  // inject_mode=8 release: PostMessage WM_KEYUP for held keys.
  cmp dword ptr [tasState+30], 8
  je tr_pm_end_release
  // inject_mode=5 release: clear action-state dwords/edge bytes.
  cmp dword ptr [tasState+30], 5
  je tr_pas_release
  // v0x26022508: buffer-write release — zero all key bytes directly.
  // v0x26022703: also clear action-state for inject_mode=6 (full parity).
  push ecx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_pbr_fallback
  // Clear action-state first (inject_mode=6 needs this)
  cmp dword ptr [tasState+30], 6
  jne tr_pbr_skip_action_clear
  mov dword ptr [ecx+C4], 0
  mov byte ptr [ecx+455], 0
  mov dword ptr [ecx+CC], 0
  mov byte ptr [ecx+457], 0
  mov dword ptr [ecx+C8], 0
  mov byte ptr [ecx+456], 0
  mov dword ptr [ecx+D0], 0
  mov byte ptr [ecx+458], 0
  mov dword ptr [ecx+74], 0
  mov byte ptr [ecx+441], 0
  mov dword ptr [ecx+70], 0
  mov byte ptr [ecx+440], 0
tr_pbr_skip_action_clear:
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_pbr_fallback
  mov ecx, [ecx+30]
  test ecx, ecx
  je tr_pbr_fallback
  mov byte ptr [ecx+3A], 0
  mov byte ptr [ecx+3B], 0
  mov byte ptr [ecx+38], 0
  mov byte ptr [ecx+39], 0
  mov byte ptr [ecx+27], 0
  mov byte ptr [ecx+28], 0
  mov byte ptr [ecx+24], 0
  mov byte ptr [ecx+25], 0
  pop ecx
  jmp tr_play_done_finalize
tr_pbr_fallback:
  pop ecx
  // Fallback: full WinMsg release
  mov eax, [tasMsgCap]
  test eax, eax
  je tr_pr_done
  mov dword ptr [tasState+80], 1          // allow Cave 1C passthrough for release

  test esi, 1
  jz tr_pr_right
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C14B0001
  push 25
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_pr_right:
  test esi, 2
  jz tr_pr_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C14D0001
  push 27
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_pr_up:
  test esi, 4
  jz tr_pr_down
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C1480001
  push 26
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_pr_down:
  test esi, 8
  jz tr_pr_jump
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C1500001
  push 28
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_pr_jump:
  test esi, 10
  jz tr_pr_shift
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C01D0001
  push 000000A2
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_pr_shift:
  test esi, 20
  jz tr_play_done_finalize
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C02A0001
  push 10
  push 101
  call HMG_Cetsup_Win32.dll+1830
  jmp tr_play_done_finalize

tr_pr_done:
  // Fallback release through direct WM handlers if full context is unavailable.
  mov ebx, [Supreme_Game.dll+1D5450]
  test ebx, ebx
  je tr_play_done_finalize
  mov ebx, [ebx+530]
  test ebx, ebx
  je tr_play_done_finalize
  test esi, 1
  jz @f
  mov ecx, ebx
  push C14B0001
  push 4B
  push 25
  call HMG_Cetsup_Win32.dll+3980
@@:
  test esi, 2
  jz @f
  mov ecx, ebx
  push C14D0001
  push 4D
  push 27
  call HMG_Cetsup_Win32.dll+3980
@@:
  test esi, 4
  jz @f
  mov ecx, ebx
  push C1480001
  push 48
  push 26
  call HMG_Cetsup_Win32.dll+3980
@@:
  test esi, 8
  jz @f
  mov ecx, ebx
  push C1500001
  push 50
  push 28
  call HMG_Cetsup_Win32.dll+3980
@@:
  test esi, 10
  jz @f
  mov ecx, ebx
  push C01D0001
  push 1D
  push 000000A2
  call HMG_Cetsup_Win32.dll+3980
@@:
  test esi, 20
  jz tr_play_done_finalize
  mov ecx, ebx
  push C02A0001
  push 2A
  push 10
  call HMG_Cetsup_Win32.dll+3980

tr_pas_release:
  push ecx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_pas_release_done
  mov dword ptr [ecx+C4], 0
  mov dword ptr [ecx+CC], 0
  mov dword ptr [ecx+C8], 0
  mov dword ptr [ecx+D0], 0
  mov dword ptr [ecx+74], 0
  mov dword ptr [ecx+70], 0
  mov byte ptr [ecx+455], 0
  mov byte ptr [ecx+457], 0
  mov byte ptr [ecx+456], 0
  mov byte ptr [ecx+458], 0
  mov byte ptr [ecx+441], 0
  mov byte ptr [ecx+440], 0
tr_pas_release_done:
  pop ecx
  jmp tr_play_done_finalize

tr_play_done_finalize:
  mov dword ptr [tasState+80], 0          // clear cave2_injecting
  mov dword ptr [tasState+18], 0
  mov dword ptr [tasState], 0
  mov dword ptr [tasState+34], FFFFFFFF
  mov dword ptr [tasState+9C], FFFFFFFF
  mov dword ptr [tasState+38], FFFFFFFF
  mov dword ptr [tasState+3C], FFFFFFFF
  // Keep last_play_index (+0x44) for post-run drift diagnostics.
  // It is reset at REC/PLAY setup by Lua.
  mov dword ptr [tasState+48], 0          // clear anchor to prevent re-trigger
  // v0x26022507: clear replayCapture so Cave 1 picks up fresh pointer on next hit.
  // Prevents stale pointer dereference after mode transition.
  mov dword ptr [replayCapture], 0
  jmp tr_done

tr_rec_mode:
  // Always sample the game key buffer for diagnostics (+0x84).
  xor edx, edx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_rec_buf_done
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_rec_buf_done
  mov ecx, [ecx+30]
  test ecx, ecx
  je tr_rec_buf_done
  cmp byte ptr [ecx+3A], 0
  je @f
  or dl, 01
@@:
  cmp byte ptr [ecx+3B], 0
  je @f
  or dl, 02
@@:
  cmp byte ptr [ecx+38], 0
  je @f
  or dl, 04
@@:
  cmp byte ptr [ecx+39], 0
  je @f
  or dl, 08
@@:
  cmp byte ptr [ecx+28], 0
  jne @f
  cmp byte ptr [ecx+27], 0
  je +3
@@:
  or dl, 10
@@:
  cmp byte ptr [ecx+24], 0
  jne @f
  cmp byte ptr [ecx+25], 0
  je +3
@@:
  or dl, 20
@@:
tr_rec_buf_done:
  mov [tasState+84], edx           // diag: buffer-sampled mask
  // Compare Cave2 buffer mask vs post-pump buffer mask
  cmp edx, [tasState+E8]
  je @f
  inc dword ptr [tasState+F0]      // buf changed between pump exit and Cycle entry
@@:
  mov eax, [tasState+60]
  and eax, 3F
  mov [tasState+88], eax           // diag: WM live mask

  // Source mode:
  //   0: buffer sample only (legacy)
  //   1: WM live-mask (+0x60), with buffer fallback when WM traffic is absent.
  //      Source-1 WM-force latch (+0xD4) is set when external synthetic masks
  //      drive +0x60 (22P-style scripts), so source 1 can stay deterministic.
  //   2/3/5: WM live-mask (+0x60)
  //   6: buffer sample + Cave2 direct-handler injection parity (+3940/+3980)
  //   7: WM live-mask + Cave2 full-WM injection parity + DI buffer suppress
  //      (suppress raw buffer bytes so natural DI path doesn't double-apply).
  //      Safety fallback: if no WM key traffic observed yet, don't force WM mask.
  // Suppression: zero raw DirectInput buffer so Cave 2 has full control.
  //   - source 6 always suppresses raw buffer (parity mode)
  //   - source 7 suppresses only after first WM key edge
  //   - source 0 + inject_mode 6: suppress (Cave 2 will overwrite with GAKS values)
  //   - source 1 does NOT suppress (keeps native hardware control alive)
  cmp dword ptr [tasState+5C], 6
  je tr_rec_suppress
  cmp dword ptr [tasState+5C], 7
  je tr_rec_suppress_src7
  cmp dword ptr [tasState+5C], 0
  jne tr_rec_source_done
  cmp dword ptr [tasState+30], 6
  je tr_rec_suppress
  jmp tr_rec_source_done
tr_rec_suppress_src7:
  cmp dword ptr [tasState+B8], 0
  je tr_rec_source_done
tr_rec_suppress:
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_rec_source_done
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_rec_source_done
  mov ecx, [ecx+30]
  test ecx, ecx
  je tr_rec_source_done
  mov byte ptr [ecx+3A], 0
  mov byte ptr [ecx+3B], 0
  mov byte ptr [ecx+38], 0
  mov byte ptr [ecx+39], 0
  mov byte ptr [ecx+28], 0
  mov byte ptr [ecx+27], 0
  mov byte ptr [ecx+24], 0
  mov byte ptr [ecx+25], 0
tr_rec_source_done:
  // source 8: sample action-state dwords directly (experimental parity path)
  cmp dword ptr [tasState+5C], 8
  jne tr_rec_source_check1
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_rec_have_mask
  xor edx, edx
  cmp dword ptr [ecx+C4], 0
  je @f
  or dl, 01
@@:
  cmp dword ptr [ecx+CC], 0
  je @f
  or dl, 02
@@:
  cmp dword ptr [ecx+C8], 0
  je @f
  or dl, 04
@@:
  cmp dword ptr [ecx+D0], 0
  je @f
  or dl, 08
@@:
  cmp dword ptr [ecx+74], 0
  je @f
  or dl, 10
@@:
  cmp dword ptr [ecx+70], 0
  je @f
  or dl, 20
@@:
  jmp tr_rec_have_mask
tr_rec_source_check1:
  cmp dword ptr [tasState+5C], 1
  jb tr_rec_have_mask              // mode 0: EDX already has buffer mask
  cmp dword ptr [tasState+5C], 1
  jne tr_rec_check_mode6
  cmp dword ptr [tasState+B8], 0
  jne tr_rec_use_wm_mask
  cmp dword ptr [tasState+D4], 0
  jne tr_rec_use_wm_mask
  cmp dword ptr [tasState+60], 0
  je tr_rec_have_mask              // source-1 hardware fallback: keep buffer mask
  mov dword ptr [tasState+D4], 1   // latch source-1 synthetic WM-mask drive
  jmp tr_rec_use_wm_mask
tr_rec_check_mode6:
  cmp dword ptr [tasState+5C], 6
  je tr_rec_have_mask              // mode 6: keep buffer mask in EDX
  cmp dword ptr [tasState+5C], 7
  jne tr_rec_use_wm_mask
  cmp dword ptr [tasState+B8], 0
  je tr_rec_have_mask              // mode 7 safety fallback before first WM key
  mov eax, [tasMsgCap]
  test eax, eax
  je tr_rec_have_mask              // mode 7 safety fallback before WinMsg ctx exists
tr_rec_use_wm_mask:
  mov edx, [tasState+60]
  and edx, 3F

tr_rec_have_mask:
  mov [tasState+50], edx

  // ---- Record-time injection (mode 6/8, source 0) ----
  // v0x26022724: Mode 6 source 0 reads input via GetAsyncKeyState, writes buffer+
  // action_state, and calls +3940/+3980 handlers — ALL from Cave 2 at Supreme::Cycle time.
  // Cave 1C BLOCKS WM dispatch's +3940/+3980 for mode=1 inject_mode=6 source=0.
  // This ensures both REC and PLAY fire handlers at identical timing (Cave 2).
  // Mode 8 source 0 is pure observer (PostMessage goes through full WM chain).
  cmp dword ptr [tasState+5C], 0
  jne tr_rec_inject_legacy
  cmp dword ptr [tasState+30], 8
  je tr_rec_after_inject        // mode 8: pure observer
  cmp dword ptr [tasState+30], 6
  jne tr_rec_after_inject       // other modes with source 0: pure observer

  // Mode 6 source 0: Build mask from GetAsyncKeyState (not buffer — blocked by Cave 1C).
  // GetAsyncKeyState is at [tasState+534].
  // NOTE: GetAsyncKeyState is stdcall — clobbers EAX, ECX, EDX. Use ESI to accumulate.
tr_rec_m6_gaks:
  push esi                        // save ESI (will restore after building mask)
  xor esi, esi                    // build fresh mask in ESI (callee-saved)
  // LEFT (VK_LEFT = 0x25)
  push 25
  call dword ptr [tasState+534]
  test ax, 8000
  jz @f
  or esi, 01
@@:
  // RIGHT (VK_RIGHT = 0x27)
  push 27
  call dword ptr [tasState+534]
  test ax, 8000
  jz @f
  or esi, 02
@@:
  // UP (VK_UP = 0x26)
  push 26
  call dword ptr [tasState+534]
  test ax, 8000
  jz @f
  or esi, 04
@@:
  // DOWN (VK_DOWN = 0x28)
  push 28
  call dword ptr [tasState+534]
  test ax, 8000
  jz @f
  or esi, 08
@@:
  // JUMP (VK_RCONTROL = 0xA2)
  push 000000A2
  call dword ptr [tasState+534]
  test ax, 8000
  jz @f
  or esi, 10
@@:
  // SHIFT (VK_SHIFT = 0x10)
  push 10
  call dword ptr [tasState+534]
  test ax, 8000
  jz @f
  or esi, 20
@@:
  mov edx, esi                    // transfer mask to EDX
  pop esi                         // restore ESI
tr_rec_m6_gaks_done:
  // EDX now has GetAsyncKeyState-derived mask.
  mov [tasState+84], edx          // diag: overwrite buffer mask with GAKS mask
  // Also write it to +0x50 (the recorded mask for this frame).
  mov [tasState+50], edx

  mov esi, edx                    // desired mask
  mov edi, [tasState+18]          // prev mask
  mov [tasState+18], esi          // update prev
  xor edi, esi                    // changed bits

  // --- Buffer write + Action state write ---
  // Inlined for REC mode 6 source 0. Buffer = [SG+1D5450]+530+30.
  // Action state = [SG+1D5450]+offset.
  push ecx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_rec_m6_as_done

  // Action state: LEFT→[ctx+0xC4], RIGHT→[ctx+0xCC], UP→[ctx+0xC8], DOWN→[ctx+0xD0]
  // Buffer: resolve [ctx+530]+30
  push eax                          // save eax for buffer ptr
  mov eax, [ecx+530]
  test eax, eax
  jz tr_rec_m6_buf_skip
  mov eax, [eax+30]
  test eax, eax
  jz tr_rec_m6_buf_skip

  // LEFT (bit 0): buf+0x3A, action_state [ctx+0xC4]
  // Write action_state=1 for pressed, DON'T write for unpressed (leave natural state).
  test esi, 1
  jz tr_rec_m6_l0
  mov byte ptr [eax+3A], 1
  mov dword ptr [ecx+C4], 1
  jmp tr_rec_m6_l_done
tr_rec_m6_l0:
  mov byte ptr [eax+3A], 0
tr_rec_m6_l_done:
  // RIGHT (bit 1): buf+0x3B, action_state [ctx+0xCC]
  test esi, 2
  jz tr_rec_m6_r0
  mov byte ptr [eax+3B], 1
  mov dword ptr [ecx+CC], 1
  jmp tr_rec_m6_r_done
tr_rec_m6_r0:
  mov byte ptr [eax+3B], 0
tr_rec_m6_r_done:
  // UP (bit 2): buf+0x38, action_state [ctx+0xC8]
  test esi, 4
  jz tr_rec_m6_u0
  mov byte ptr [eax+38], 1
  mov dword ptr [ecx+C8], 1
  jmp tr_rec_m6_u_done
tr_rec_m6_u0:
  mov byte ptr [eax+38], 0
tr_rec_m6_u_done:
  // DOWN (bit 3): buf+0x39, action_state [ctx+0xD0]
  test esi, 8
  jz tr_rec_m6_d0
  mov byte ptr [eax+39], 1
  mov dword ptr [ecx+D0], 1
  jmp tr_rec_m6_d_done
tr_rec_m6_d0:
  mov byte ptr [eax+39], 0
tr_rec_m6_d_done:
  // JUMP (bit 4): buf+0x27/0x28 (no action_state for JUMP)
  test esi, 10
  jz tr_rec_m6_j0
  mov byte ptr [eax+27], 1
  mov byte ptr [eax+28], 1
  jmp tr_rec_m6_j_done
tr_rec_m6_j0:
  mov byte ptr [eax+27], 0
  mov byte ptr [eax+28], 0
tr_rec_m6_j_done:
  // SHIFT (bit 5): buf+0x24/0x25 (no action_state for SHIFT)
  test esi, 20
  jz tr_rec_m6_s0
  mov byte ptr [eax+24], 1
  mov byte ptr [eax+25], 1
  jmp tr_rec_m6_s_done
tr_rec_m6_s0:
  mov byte ptr [eax+24], 0
  mov byte ptr [eax+25], 0
tr_rec_m6_s_done:
tr_rec_m6_buf_skip:
  // Buffer ptr null — skip everything
tr_rec_m6_buf_pop:
  pop eax
tr_rec_m6_as_done:
  pop ecx

  // v0x26022732: Also write action_state for unpressed (=0), and call +3940/+3980
  // handlers for transitions via cave2_injecting flag. This ensures REC and PLAY
  // both fire handlers at the same timing (Cave 2), making them symmetric.
  // Cave 1C blocks WM dispatch's +3940/+3980 for mode=1 inject_mode=6 source=0.
  // Note: eax and ecx were just popped above. Re-read ctx for action_state writes.
  push ecx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_rec_m6_as2_done
  // Write action_state=0 for unpressed keys
  test esi, 1
  jnz @f
  mov dword ptr [ecx+C4], 0
@@:
  test esi, 2
  jnz @f
  mov dword ptr [ecx+CC], 0
@@:
  test esi, 4
  jnz @f
  mov dword ptr [ecx+C8], 0
@@:
  test esi, 8
  jnz @f
  mov dword ptr [ecx+D0], 0
@@:
tr_rec_m6_as2_done:
  pop ecx
  // Call +3940/+3980 handlers for transitions
  test edi, edi
  jz tr_rec_after_inject
  mov dword ptr [tasState+80], 1    // allow Cave 1C passthrough
  jmp tr_rec_inject_direct_mode

tr_rec_inject_legacy:
  // When rec_input_source >= 1, the desired mask is in EDX.
  // Inject at this exact point (start of Supreme::Cycle), mirroring playback.
  cmp dword ptr [tasState+5C], 8
  je tr_rec_after_inject
  cmp dword ptr [tasState+5C], 1
  jb tr_rec_after_inject

  // Compute changed bits: prev_mask ^ desired_mask.
  mov esi, edx                          // esi = desired mask
  mov edi, [tasState+18]                // edi = prev mask
  mov [tasState+18], esi                // update prev_mask = desired
  xor edi, esi                          // edi = changed bits
  test edi, edi
  jz tr_rec_after_inject

  // Source 6 uses deterministic direct-handler parity.
  cmp dword ptr [tasState+5C], 6
  je tr_rec_inject_direct_mode

  // Source 1 hardware fallback (no WM traffic, no synthetic latch):
  // keep native path and skip Cave2 injection.
  cmp dword ptr [tasState+5C], 1
  jne tr_rec_inject_fullwm_check
  cmp dword ptr [tasState+B8], 0
  jne tr_rec_inject_fullwm_check
  cmp dword ptr [tasState+D4], 0
  je tr_rec_after_inject
  jmp tr_rec_inject_direct_mode

tr_rec_inject_fullwm_check:
  // Full-WM parity path: require context, otherwise skip injection.
  mov eax, [tasMsgCap]
  test eax, eax
  jz tr_rec_after_inject
  // Set cave2_injecting flag so Cave 1B doesn't eat synthetic Win32+1830 calls.
  mov dword ptr [tasState+80], 1
  inc dword ptr [tasState+A8]         // persistent counter: fullwm injection fired during REC
  jmp tr_rec_inject

tr_rec_inject_direct_mode:
  mov dword ptr [tasState+80], 1
  jmp tr_rec_inject_direct

tr_rec_inject:
  // LEFT (bit 0)
  test edi, 1
  jz tr_ri_skip_left
  test esi, 1
  jz tr_ri_left_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 014B0001
  push 25
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tr_ri_skip_left
tr_ri_left_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C14B0001
  push 25
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_ri_skip_left:

  // RIGHT (bit 1)
  test edi, 2
  jz tr_ri_skip_right
  test esi, 2
  jz tr_ri_right_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 014D0001
  push 27
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tr_ri_skip_right
tr_ri_right_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C14D0001
  push 27
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_ri_skip_right:

  // UP (bit 2)
  test edi, 4
  jz tr_ri_skip_up
  test esi, 4
  jz tr_ri_up_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 01480001
  push 26
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tr_ri_skip_up
tr_ri_up_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C1480001
  push 26
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_ri_skip_up:

  // DOWN (bit 3)
  test edi, 8
  jz tr_ri_skip_down
  test esi, 8
  jz tr_ri_down_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 01500001
  push 28
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tr_ri_skip_down
tr_ri_down_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C1500001
  push 28
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_ri_skip_down:

  // JUMP (bit 4)
  test edi, 10
  jz tr_ri_skip_jump
  test esi, 10
  jz tr_ri_jump_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 001D0001
  push 000000A2
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tr_ri_skip_jump
tr_ri_jump_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C01D0001
  push 000000A2
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_ri_skip_jump:

  // SHIFT (bit 5)
  test edi, 20
  jz tr_ri_skip_shift
  test esi, 20
  jz tr_ri_shift_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 002A0001
  push 10
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tr_ri_skip_shift
tr_ri_shift_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C02A0001
  push 10
  push 101
  call HMG_Cetsup_Win32.dll+1830
tr_ri_skip_shift:
  jmp tr_rec_after_inject

tr_rec_inject_direct:
  // Preserve replay frame in EBX; this path needs a temp object pointer.
  mov [tasState+7C], ebx
  // Resolve keyboard object: [SG+0x1D5450]+0x530.
  mov ebx, [Supreme_Game.dll+1D5450]
  test ebx, ebx
  je tr_rec_inject_direct_restore
  mov ebx, [ebx+530]
  test ebx, ebx
  je tr_rec_inject_direct_restore
  // Safety: check [ebx+30] (buffer ptr) is valid. +3940 dereferences it internally.
  cmp dword ptr [ebx+30], 0
  je tr_rec_inject_direct_restore

  // LEFT (bit 0)
  test edi, 1
  jz tr_rid_skip_left
  test esi, 1
  jz tr_rid_left_up
  mov ecx, ebx
  push 014B0001
  push 4B
  push 25
  call HMG_Cetsup_Win32.dll+3940
  jmp tr_rid_skip_left
tr_rid_left_up:
  mov ecx, ebx
  push C14B0001
  push 4B
  push 25
  call HMG_Cetsup_Win32.dll+3980
tr_rid_skip_left:

  // RIGHT (bit 1)
  test edi, 2
  jz tr_rid_skip_right
  test esi, 2
  jz tr_rid_right_up
  mov ecx, ebx
  push 014D0001
  push 4D
  push 27
  call HMG_Cetsup_Win32.dll+3940
  jmp tr_rid_skip_right
tr_rid_right_up:
  mov ecx, ebx
  push C14D0001
  push 4D
  push 27
  call HMG_Cetsup_Win32.dll+3980
tr_rid_skip_right:

  // UP (bit 2)
  test edi, 4
  jz tr_rid_skip_up
  test esi, 4
  jz tr_rid_up_up
  mov ecx, ebx
  push 01480001
  push 48
  push 26
  call HMG_Cetsup_Win32.dll+3940
  jmp tr_rid_skip_up
tr_rid_up_up:
  mov ecx, ebx
  push C1480001
  push 48
  push 26
  call HMG_Cetsup_Win32.dll+3980
tr_rid_skip_up:

  // DOWN (bit 3)
  test edi, 8
  jz tr_rid_skip_down
  test esi, 8
  jz tr_rid_down_up
  mov ecx, ebx
  push 01500001
  push 50
  push 28
  call HMG_Cetsup_Win32.dll+3940
  jmp tr_rid_skip_down
tr_rid_down_up:
  mov ecx, ebx
  push C1500001
  push 50
  push 28
  call HMG_Cetsup_Win32.dll+3980
tr_rid_skip_down:

  // JUMP (bit 4)
  test edi, 10
  jz tr_rid_skip_jump
  test esi, 10
  jz tr_rid_jump_up
  mov ecx, ebx
  push 001D0001
  push 1D
  push 000000A2
  call HMG_Cetsup_Win32.dll+3940
  jmp tr_rid_skip_jump
tr_rid_jump_up:
  mov ecx, ebx
  push C01D0001
  push 1D
  push 000000A2
  call HMG_Cetsup_Win32.dll+3980
tr_rid_skip_jump:

  // SHIFT (bit 5)
  test edi, 20
  jz tr_rid_skip_shift
  test esi, 20
  jz tr_rid_shift_up
  mov ecx, ebx
  push 002A0001
  push 2A
  push 10
  call HMG_Cetsup_Win32.dll+3940
  jmp tr_rid_skip_shift
tr_rid_shift_up:
  mov ecx, ebx
  push C02A0001
  push 2A
  push 10
  call HMG_Cetsup_Win32.dll+3980
tr_rid_skip_shift:
tr_rec_inject_direct_restore:
  mov ebx, [tasState+7C]

tr_rec_after_inject:
  // Clear cave2_injecting flag.
  mov dword ptr [tasState+80], 0
  // Reload desired mask (Win32+1830 clobbers EDX).
  mov edx, [tasState+50]

  // Latch record-start frame on first processed recording tick.
  cmp dword ptr [tasState+04], FFFFFFFF
  jne @f
  mov [tasState+04], ebx
@@:

  // offset = replay_frame - record_start_frame
  mov eax, ebx
  sub eax, [tasState+04]
  cmp eax, 9C40                 // max 40000 frames
  jae tr_done

  // Log input byte (always, latest mask wins)
  lea edi, [tasInputLog]
  mov [edi+eax], dl

  // Dedup: only capture coords on FIRST tick for each offset.
  cmp eax, [tasState+40]
  je tr_rec_skip_coords
  mov [tasState+40], eax

  // Log coords to tasCoords (12 bytes/frame) — first tick only
  lea edi, [eax+eax*2]
  shl edi, 2
  add edi, tasCoords
  mov esi, [ebp+F8]
  mov [edi], esi
  mov esi, [ebp+FC]
  mov [edi+04], esi
  mov esi, [ebp+100]
  mov [edi+08], esi

tr_rec_skip_coords:
  // recorded_count = max(recorded_count, offset+1)
  lea ecx, [eax+01]
  cmp ecx, [tasState+08]
  jbe tr_done
  mov [tasState+08], ecx
  jmp tr_done

tr_done:
  mov dword ptr [tasState+80], 0          // always clear cave2_injecting on exit
  popfd
  popad
  push ebp
  mov ebp, esp
  push -01
tr_return:
  jmp Supreme_Game.dll+13FE45

Supreme_Game.dll+13FE40:
  jmp tasRecordCave


// ============================================================================
// CAVE 3: Playback Hook at Handle_OS_Messages call site
// ============================================================================
// Hook point: HMG_Kernel.dll+0x497B (5-byte call to +0x4BE0)
//   HMG_Kernel.dll+4979: mov ecx,ebx
//   HMG_Kernel.dll+497B: call +4BE0   <-- replaced
//   HMG_Kernel.dll+4980: test al,al
//
// Flow:
//   1) Run original call (+4BE0), preserve EAX (AL is tested afterward)
//   2) If playback mode and replay frame advanced: emit key transitions
//   3) Return to +4980
// ============================================================================

alloc(tasPumpCave, 8192, HMG_Kernel.dll+497B)
registersymbol(tasPumpCave)
label(tp_playback_done)
label(tp_cleanup)
label(tp_return)
label(tp_post_path)
label(tp_direct_path)
label(tp_fullwm_path)
label(tp_release_post)
label(tp_release_direct)
label(tp_release_fullwm)
label(tp_release_done)

label(tp_skip_left)
label(tp_skip_right)
label(tp_skip_up)
label(tp_skip_down)
label(tp_skip_jump)
label(tp_skip_shift)

label(tp_fw_skip_left)
label(tp_fw_skip_right)
label(tp_fw_skip_up)
label(tp_fw_skip_down)
label(tp_fw_skip_jump)
label(tp_fw_skip_shift)
label(tp_fw_left_up)
label(tp_fw_right_up)
label(tp_fw_up_up)
label(tp_fw_down_up)
label(tp_fw_jump_up)
label(tp_fw_shift_up)

label(tp_rel_left)
label(tp_rel_right)
label(tp_rel_up)
label(tp_rel_down)
label(tp_rel_jump)
label(tp_rel_shift)
label(tp_rel_fw_right)
label(tp_rel_fw_up)
label(tp_rel_fw_down)
label(tp_rel_fw_jump)
label(tp_rel_fw_shift)
label(tp_pre_dedup_legacy)
label(tp_pre_dedup_done)
label(tp_postpump_mode3)
label(tp_m3_bw_left0)
label(tp_m3_bw_left_done)
label(tp_m3_bw_right0)
label(tp_m3_bw_right_done)
label(tp_m3_bw_up0)
label(tp_m3_bw_up_done)
label(tp_m3_bw_down0)
label(tp_m3_bw_down_done)
label(tp_m3_bw_jump0)
label(tp_m3_bw_jump_done)
label(tp_m3_bw_shift0)
label(tp_m3_bw_shift_done)
label(tp_m3_bw_done)
label(tp_m3_end_release)
label(tp_m3_end_finalize)

tasPumpCave:
  // Save pump's 'this' pointer for event queue flush from Cave 2.
  // ecx here = the HMG_Kernel object passed to Handle_OS_Messages (+4BE0).
  mov [tasState+58], ecx
  inc dword ptr [tasState+A0]       // diag: hook entry count

  // -----------------------------------------------------------------------
  // PRE-PUMP section (reserved for future use, currently disabled for mode 2)
  // -----------------------------------------------------------------------
  pushad
  pushfd

  mov dword ptr [tasState+54], 1    // flag: pre-pump injection phase

  // Pre-pump injection path:
  //  - mode 4 (legacy test mode)
  //  - mode 2 + rec_input_source=5 (playback via PostMessage before pump)
  //  - mode 2 + inject_mode=6 (fullwm at pre-pump for correct timing)
  cmp dword ptr [tasState], 4
  je @f
  cmp dword ptr [tasState], 2
  jne tp_pre_done
  cmp dword ptr [tasState+5C], 5
  je @f
  cmp dword ptr [tasState+30], 6
  jne tp_pre_done
@@:

  // Need play_start to be latched (set by Cave 2's movement detection)
  cmp dword ptr [tasState+38], FFFFFFFF
  je tp_pre_done

  // Require replay ptr
  mov eax, [replayCapture]
  test eax, eax
  je tp_pre_done

  // Replay frame → playback index
  mov ebx, [eax+14]
  mov eax, ebx
  sub eax, [tasState+38]            // index = replay_frame - play_start_frame
  js tp_pre_done

  // End check
  cmp eax, [tasState+08]            // recorded_count
  jae tp_pre_end_release

  // Dedup: only inject once per replay frame advance.
  // Mode-5 must NOT share +34 with Cave 2 (Cave 2 writes +34 each cycle).
  cmp dword ptr [tasState+5C], 5
  jne tp_pre_dedup_legacy
  cmp ebx, [tasState+9C]
  je tp_pre_done
  mov [tasState+9C], ebx
  jmp tp_pre_dedup_done
tp_pre_dedup_legacy:
  cmp ebx, [tasState+34]
  je tp_pre_done
  mov [tasState+34], ebx
tp_pre_dedup_done:

  // Desired mask for this frame
  movzx esi, byte ptr [tasInputLog+eax]
  mov [tasState+0C], eax            // expose playback index for UI
  inc dword ptr [tasState+98]       // diag: pre-pump mask-stage frames

  // changed bits = prev ^ current
  mov edi, [tasState+18]
  mov [tasState+18], esi
  xor edi, esi
  test edi, edi
  jz tp_pre_done
  inc dword ptr [tasState+94]       // diag: transitions sent through post/direct/fullwm

  // Inject via full WinMsg path (primary), fallback to direct handlers
  cmp dword ptr [tasState+30], 2
  je tp_fullwm_path
  cmp dword ptr [tasState+30], 6
  je tp_fullwm_path
  cmp dword ptr [tasState+30], 1
  je tp_post_path
  jmp tp_direct_path

tp_pre_end_release:
  // Playback finished — release held keys, stop mode
  mov esi, [tasState+18]
  test esi, esi
  jz tp_pre_end_finalize

  cmp dword ptr [tasState+30], 2
  je tp_release_fullwm
  cmp dword ptr [tasState+30], 6
  je tp_release_fullwm
  cmp dword ptr [tasState+30], 1
  je tp_release_post
  jmp tp_release_direct

tp_pre_end_finalize:
  mov dword ptr [tasState+18], 0
  mov dword ptr [tasState], 0
  mov dword ptr [tasState+34], FFFFFFFF
  mov dword ptr [tasState+9C], FFFFFFFF
  mov dword ptr [replayCapture], 0        // clear stale pointer for Cave 1

tp_pre_done:
  // --- REC pre-pump buffer sample diagnostic ---
  cmp dword ptr [tasState], 1
  jne tp_pre_skip_diag
  pushad
  xor edx, edx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tp_pre_diag_store
  mov ecx, [ecx+530]
  test ecx, ecx
  je tp_pre_diag_store
  mov ecx, [ecx+30]
  test ecx, ecx
  je tp_pre_diag_store
  cmp byte ptr [ecx+3A], 0
  je @f
  or dl, 01
@@:
  cmp byte ptr [ecx+3B], 0
  je @f
  or dl, 02
@@:
  cmp byte ptr [ecx+38], 0
  je @f
  or dl, 04
@@:
  cmp byte ptr [ecx+39], 0
  je @f
  or dl, 08
@@:
  cmp byte ptr [ecx+28], 0
  jne @f
  cmp byte ptr [ecx+27], 0
  je +3
@@:
  or dl, 10
@@:
  cmp byte ptr [ecx+24], 0
  jne @f
  cmp byte ptr [ecx+25], 0
  je +3
@@:
  or dl, 20
@@:
tp_pre_diag_store:
  mov [tasState+E4], edx
  popad
tp_pre_skip_diag:
  popfd
  popad

  // Original overwritten call (processes message queue including our injected keys)
  call HMG_Kernel.dll+4BE0

  // Preserve EAX (AL is consumed by test al,al at +4980)
  push eax
  pushfd
  pushad

  mov dword ptr [tasState+54], 0    // clear pre-pump flag for post-pump phase
  mov dword ptr [tasState+D8], 0    // clear post-pump injection flag

  // --- REC post-pump buffer sample diagnostic ---
  cmp dword ptr [tasState], 1
  jne tp_postpump_skip_diag
  xor edx, edx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tp_postpump_diag_store
  mov ecx, [ecx+530]
  test ecx, ecx
  je tp_postpump_diag_store
  mov ecx, [ecx+30]
  test ecx, ecx
  je tp_postpump_diag_store
  cmp byte ptr [ecx+3A], 0
  je @f
  or dl, 01
@@:
  cmp byte ptr [ecx+3B], 0
  je @f
  or dl, 02
@@:
  cmp byte ptr [ecx+38], 0
  je @f
  or dl, 04
@@:
  cmp byte ptr [ecx+39], 0
  je @f
  or dl, 08
@@:
  cmp byte ptr [ecx+28], 0
  jne @f
  cmp byte ptr [ecx+27], 0
  je +3
@@:
  or dl, 10
@@:
  cmp byte ptr [ecx+24], 0
  jne @f
  cmp byte ptr [ecx+25], 0
  je +3
@@:
  or dl, 20
@@:
tp_postpump_diag_store:
  mov [tasState+E8], edx
  // Compare pre-pump vs post-pump
  cmp edx, [tasState+E4]
  je @f
  inc dword ptr [tasState+EC]        // buf changed during pump
@@:
tp_postpump_skip_diag:

  // Post-pump playback injection:
  // Most inject modes skip here — Cave 2 handles injection at Cycle entry.
  // inject_mode=3 is the exception: it writes DI buffer HERE (post-pump,
  // before Translate runs) so the game's native Translate→+3940/+3980 path
  // processes the input at the same timing as during recording.
  cmp dword ptr [tasState], 2
  jne tp_postpump_legacy
  cmp dword ptr [tasState+30], 3
  je tp_cleanup                          // inject_mode=3: Cave 2 handles bufwrite+direct; Translate blocked by Cave 1C
  jmp tp_cleanup                         // all other modes: Cave 2 handles it
  cmp dword ptr [tasState+5C], 5
  je tp_postpump_legacy
  cmp dword ptr [tasState+5C], 6
  je tp_postpump_legacy
  cmp dword ptr [tasState+5C], 2
  je tp_postpump_legacy
  cmp dword ptr [tasState+5C], 3
  je tp_postpump_legacy

  // Need play_start latched by Cave 2
  cmp dword ptr [tasState+38], FFFFFFFF
  je tp_cleanup

  // Need replay ptr
  mov eax, [replayCapture]
  test eax, eax
  je tp_cleanup
  mov ebx, [eax+14]                 // replay frame

  // Map to TAS index
  mov eax, ebx
  sub eax, [tasState+38]
  js tp_cleanup

  // End check
  cmp eax, [tasState+08]
  jae tp_postpump_end_release

  // Dedup: only inject once per replay frame advance
  cmp ebx, [tasState+34]
  je tp_cleanup
  mov [tasState+34], ebx

  // Desired mask (input[index] for source >= 1)
  movzx esi, byte ptr [tasInputLog+eax]

  // changed bits
  mov edi, [tasState+18]
  mov [tasState+18], esi
  xor edi, esi
  test edi, edi
  jz tp_postpump_mark

  // Set cave2_injecting flag so Cave 1B doesn't eat these
  mov dword ptr [tasState+80], 1
  // Inject via full WinMsg path
  mov eax, [tasMsgCap]
  test eax, eax
  je tp_postpump_direct
  jmp tp_postpump_inject_wm

tp_postpump_direct:
  // Fallback: use direct handlers if no WinMsg context
  jmp tp_direct_path

tp_postpump_inject_wm:
  jmp tp_fullwm_path

tp_postpump_end_release:
  // Playback finished — release via post-pump
  mov esi, [tasState+18]
  test esi, esi
  jz tp_postpump_end_finalize
  mov dword ptr [tasState+80], 1
  mov eax, [tasMsgCap]
  test eax, eax
  je tp_postpump_end_rel_direct
  jmp tp_release_fullwm

tp_postpump_end_rel_direct:
  jmp tp_release_direct

tp_postpump_end_finalize:
  mov dword ptr [tasState+18], 0
  mov dword ptr [tasState], 0
  mov dword ptr [tasState+34], FFFFFFFF
  mov dword ptr [tasState+9C], FFFFFFFF
  mov dword ptr [tasState+48], 0
  jmp tp_cleanup

tp_postpump_mark:
  // Even with no changed bits, mark that post-pump ran for this frame
  mov dword ptr [tasState+D8], 1
  jmp tp_cleanup

// ---------------------------------------------------------------------------
// inject_mode=3: DI buffer write in post-pump (Option 3)
// ---------------------------------------------------------------------------
// Writes key states to DI buffer BEFORE Translate runs, so the game's native
// Translate→+3940/+3980 path processes input at the same timing as recording.
// Cave 1C passes +3940/+3980 through for inject_mode=3.
// Cave 2 still does bufwrite but Translate will have already processed it.
tp_postpump_mode3:
  // Need play_start latched by Cave 2
  cmp dword ptr [tasState+38], FFFFFFFF
  je tp_cleanup

  // Require replay ptr
  mov eax, [replayCapture]
  test eax, eax
  je tp_cleanup

  // Replay frame → playback index
  mov ebx, [eax+14]                 // replay frame
  mov eax, ebx
  sub eax, [tasState+38]            // index = replay_frame - play_start_frame
  js tp_cleanup

  // End check
  cmp eax, [tasState+08]            // recorded_count
  jae tp_m3_end_release

  // Dedup: only inject once per replay frame advance
  cmp ebx, [tasState+34]
  je tp_cleanup
  // Note: do NOT update [tasState+34] here — Cave 2 needs it for its own dedup.
  // Cave 2 will update it when it processes this frame.

  // Desired mask for this frame
  movzx esi, byte ptr [tasInputLog+eax]

  // Resolve DI buffer: [SG+1D5450]+530+30
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tp_cleanup
  mov ecx, [ecx+530]
  test ecx, ecx
  je tp_cleanup
  mov ecx, [ecx+30]
  test ecx, ecx
  je tp_cleanup

  // Write all 6 key bytes to DI buffer (full state, not just changed bits).
  // LEFT (bit 0) → buffer +0x3A
  test esi, 1
  jz tp_m3_bw_left0
  mov byte ptr [ecx+3A], 1
  jmp tp_m3_bw_left_done
tp_m3_bw_left0:
  mov byte ptr [ecx+3A], 0
tp_m3_bw_left_done:
  // RIGHT (bit 1) → buffer +0x3B
  test esi, 2
  jz tp_m3_bw_right0
  mov byte ptr [ecx+3B], 1
  jmp tp_m3_bw_right_done
tp_m3_bw_right0:
  mov byte ptr [ecx+3B], 0
tp_m3_bw_right_done:
  // UP (bit 2) → buffer +0x38
  test esi, 4
  jz tp_m3_bw_up0
  mov byte ptr [ecx+38], 1
  jmp tp_m3_bw_up_done
tp_m3_bw_up0:
  mov byte ptr [ecx+38], 0
tp_m3_bw_up_done:
  // DOWN (bit 3) → buffer +0x39
  test esi, 8
  jz tp_m3_bw_down0
  mov byte ptr [ecx+39], 1
  jmp tp_m3_bw_down_done
tp_m3_bw_down0:
  mov byte ptr [ecx+39], 0
tp_m3_bw_down_done:
  // JUMP (bit 4) → buffer +0x27 (LCTRL) and +0x28 (CTRL)
  test esi, 10
  jz tp_m3_bw_jump0
  mov byte ptr [ecx+27], 1
  mov byte ptr [ecx+28], 1
  jmp tp_m3_bw_jump_done
tp_m3_bw_jump0:
  mov byte ptr [ecx+27], 0
  mov byte ptr [ecx+28], 0
tp_m3_bw_jump_done:
  // SHIFT (bit 5) → buffer +0x24 (SHIFT) and +0x25 (LSHIFT)
  test esi, 20
  jz tp_m3_bw_shift0
  mov byte ptr [ecx+24], 1
  mov byte ptr [ecx+25], 1
  jmp tp_m3_bw_shift_done
tp_m3_bw_shift0:
  mov byte ptr [ecx+24], 0
  mov byte ptr [ecx+25], 0
tp_m3_bw_shift_done:
tp_m3_bw_done:
  // Diagnostic: count Cave3 mode3 buffer writes
  inc dword ptr [tasState+F8]
  // Mark post-pump injection done
  mov dword ptr [tasState+D8], 1
  jmp tp_cleanup

tp_m3_end_release:
  // Playback finished — zero all DI buffer bytes, then stop mode
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tp_m3_end_finalize
  mov ecx, [ecx+530]
  test ecx, ecx
  je tp_m3_end_finalize
  mov ecx, [ecx+30]
  test ecx, ecx
  je tp_m3_end_finalize
  mov byte ptr [ecx+3A], 0
  mov byte ptr [ecx+3B], 0
  mov byte ptr [ecx+38], 0
  mov byte ptr [ecx+39], 0
  mov byte ptr [ecx+27], 0
  mov byte ptr [ecx+28], 0
  mov byte ptr [ecx+24], 0
  mov byte ptr [ecx+25], 0
tp_m3_end_finalize:
  mov dword ptr [tasState+18], 0
  mov dword ptr [tasState], 0
  mov dword ptr [tasState+34], FFFFFFFF
  mov dword ptr [tasState+9C], FFFFFFFF
  mov dword ptr [tasState+48], 0
  mov dword ptr [replayCapture], 0
  jmp tp_cleanup

tp_postpump_legacy:
  // Legacy playback mode only (mode 3).
  cmp dword ptr [tasState], 3
  jne tp_cleanup

  // Require replay ptr and process each replay frame once
  mov eax, [replayCapture]
  test eax, eax
  je tp_cleanup
  mov eax, [eax+14]                 // replay frame
  cmp eax, [tasState+34]
  je tp_cleanup
  mov [tasState+34], eax

  // End check
  mov eax, [tasState+0C]            // playback_pos
  cmp eax, [tasState+08]            // recorded_count
  jae tp_playback_done

  // Desired mask for this frame
  movzx esi, byte ptr [tasInputLog+eax]

  // Expected coords for drift UI
  lea edx, [eax+eax*2]
  shl edx, 2
  add edx, tasCoords
  mov ecx, [edx]
  mov [tasState+20], ecx
  mov ecx, [edx+04]
  mov [tasState+24], ecx
  mov ecx, [edx+08]
  mov [tasState+28], ecx

  // Advance playback position
  inc dword ptr [tasState+0C]

  // changed bits = prev ^ current
  mov edi, [tasState+18]
  mov [tasState+18], esi
  xor edi, esi
  test edi, edi
  jz tp_cleanup

  // Select injection mode
  cmp dword ptr [tasState+30], 1
  je tp_post_path
  cmp dword ptr [tasState+30], 2
  je tp_fullwm_path
  jmp tp_direct_path

// ---------------------------------------------------------------------------
// Full WinMsg mode (method 22 style, primary)
// ---------------------------------------------------------------------------
tp_fullwm_path:
  // Need captured WinMsg context (this,arg4,arg5). Fallback to direct path.
  mov eax, [tasMsgCap]
  test eax, eax
  je tp_direct_path

  // LEFT (bit 0)
  test edi, 1
  jz tp_fw_skip_left
  test esi, 1
  jz tp_fw_left_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 014B0001
  push 25
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tp_fw_skip_left
tp_fw_left_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C14B0001
  push 25
  push 101
  call HMG_Cetsup_Win32.dll+1830
tp_fw_skip_left:

  // RIGHT (bit 1)
  test edi, 2
  jz tp_fw_skip_right
  test esi, 2
  jz tp_fw_right_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 014D0001
  push 27
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tp_fw_skip_right
tp_fw_right_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C14D0001
  push 27
  push 101
  call HMG_Cetsup_Win32.dll+1830
tp_fw_skip_right:

  // UP (bit 2)
  test edi, 4
  jz tp_fw_skip_up
  test esi, 4
  jz tp_fw_up_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 01480001
  push 26
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tp_fw_skip_up
tp_fw_up_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C1480001
  push 26
  push 101
  call HMG_Cetsup_Win32.dll+1830
tp_fw_skip_up:

  // DOWN (bit 3)
  test edi, 8
  jz tp_fw_skip_down
  test esi, 8
  jz tp_fw_down_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 01500001
  push 28
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tp_fw_skip_down
tp_fw_down_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C1500001
  push 28
  push 101
  call HMG_Cetsup_Win32.dll+1830
tp_fw_skip_down:

  // JUMP (bit 4)
  test edi, 10
  jz tp_fw_skip_jump
  test esi, 10
  jz tp_fw_jump_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 001D0001
  push 000000A2
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tp_fw_skip_jump
tp_fw_jump_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C01D0001
  push 000000A2
  push 101
  call HMG_Cetsup_Win32.dll+1830
tp_fw_skip_jump:

  // SHIFT (bit 5)
  test edi, 20
  jz tp_fw_skip_shift
  test esi, 20
  jz tp_fw_shift_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push 002A0001
  push 10
  push 100
  call HMG_Cetsup_Win32.dll+1830
  jmp tp_fw_skip_shift
tp_fw_shift_up:
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C02A0001
  push 10
  push 101
  call HMG_Cetsup_Win32.dll+1830
tp_fw_skip_shift:
  jmp tp_cleanup

// ---------------------------------------------------------------------------
// Direct handler mode (legacy fallback)
// ---------------------------------------------------------------------------
tp_direct_path:
  // Resolve keyboard object: [SG+0x1D5450]+0x530
  mov ebx, [Supreme_Game.dll+1D5450]
  test ebx, ebx
  je tp_cleanup
  mov ebx, [ebx+530]
  test ebx, ebx
  je tp_cleanup

  // LEFT (bit 0)
  test edi, 1
  jz tp_skip_left
  test esi, 1
  jz @f
  mov ecx, ebx
  push 014B0001
  push 4B
  push 25
  call HMG_Cetsup_Win32.dll+3940
  jmp tp_skip_left
@@:
  mov ecx, ebx
  push C14B0001
  push 4B
  push 25
  call HMG_Cetsup_Win32.dll+3980
tp_skip_left:

  // RIGHT (bit 1)
  test edi, 2
  jz tp_skip_right
  test esi, 2
  jz @f
  mov ecx, ebx
  push 014D0001
  push 4D
  push 27
  call HMG_Cetsup_Win32.dll+3940
  jmp tp_skip_right
@@:
  mov ecx, ebx
  push C14D0001
  push 4D
  push 27
  call HMG_Cetsup_Win32.dll+3980
tp_skip_right:

  // UP (bit 2)
  test edi, 4
  jz tp_skip_up
  test esi, 4
  jz @f
  mov ecx, ebx
  push 01480001
  push 48
  push 26
  call HMG_Cetsup_Win32.dll+3940
  jmp tp_skip_up
@@:
  mov ecx, ebx
  push C1480001
  push 48
  push 26
  call HMG_Cetsup_Win32.dll+3980
tp_skip_up:

  // DOWN (bit 3)
  test edi, 8
  jz tp_skip_down
  test esi, 8
  jz @f
  mov ecx, ebx
  push 01500001
  push 50
  push 28
  call HMG_Cetsup_Win32.dll+3940
  jmp tp_skip_down
@@:
  mov ecx, ebx
  push C1500001
  push 50
  push 28
  call HMG_Cetsup_Win32.dll+3980
tp_skip_down:

  // JUMP (bit 4): VK_LCONTROL + VK_CONTROL
  test edi, 10
  jz tp_skip_jump
  test esi, 10
  jz @f
  mov ecx, ebx
  push 001D0001
  push 1D
  push 000000A2
  call HMG_Cetsup_Win32.dll+3940
  mov ecx, ebx
  push 001D0001
  push 1D
  push 11
  call HMG_Cetsup_Win32.dll+3940
  jmp tp_skip_jump
@@:
  mov ecx, ebx
  push C01D0001
  push 1D
  push 000000A2
  call HMG_Cetsup_Win32.dll+3980
  mov ecx, ebx
  push C01D0001
  push 1D
  push 11
  call HMG_Cetsup_Win32.dll+3980
tp_skip_jump:

  // SHIFT (bit 5): VK_SHIFT + VK_LSHIFT
  test edi, 20
  jz tp_skip_shift
  test esi, 20
  jz @f
  mov ecx, ebx
  push 002A0001
  push 2A
  push 10
  call HMG_Cetsup_Win32.dll+3940
  mov ecx, ebx
  push 002A0001
  push 2A
  push 000000A0
  call HMG_Cetsup_Win32.dll+3940
  jmp tp_skip_shift
@@:
  mov ecx, ebx
  push C02A0001
  push 2A
  push 10
  call HMG_Cetsup_Win32.dll+3980
  mov ecx, ebx
  push C02A0001
  push 2A
  push 000000A0
  call HMG_Cetsup_Win32.dll+3980
tp_skip_shift:
  jmp tp_cleanup

// ---------------------------------------------------------------------------
// PostMessage fallback mode
// ---------------------------------------------------------------------------
tp_post_path:
  mov eax, [tasState+10]             // hwnd
  test eax, eax
  je tp_cleanup
  mov eax, [tasState+14]             // PostMessageA
  test eax, eax
  je tp_cleanup

  // LEFT (bit 0)
  test edi, 1
  jz @f
  test esi, 1
  jz @f
  push 014B0001
  push 25
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  jmp @f
@@:
  test edi, 1
  jz @f
  test esi, 1
  jnz @f
  push C14B0001
  push 25
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
@@:

  // RIGHT (bit 1)
  test edi, 2
  jz @f
  test esi, 2
  jz @f
  push 014D0001
  push 27
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  jmp @f
@@:
  test edi, 2
  jz @f
  test esi, 2
  jnz @f
  push C14D0001
  push 27
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
@@:

  // UP (bit 2)
  test edi, 4
  jz @f
  test esi, 4
  jz @f
  push 01480001
  push 26
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  jmp @f
@@:
  test edi, 4
  jz @f
  test esi, 4
  jnz @f
  push C1480001
  push 26
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
@@:

  // DOWN (bit 3)
  test edi, 8
  jz @f
  test esi, 8
  jz @f
  push 01500001
  push 28
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  jmp @f
@@:
  test edi, 8
  jz @f
  test esi, 8
  jnz @f
  push C1500001
  push 28
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
@@:

  // JUMP (bit 4): VK_LCONTROL + VK_CONTROL
  test edi, 10
  jz @f
  test esi, 10
  jz @f
  push 001D0001
  push 000000A2
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  push 001D0001
  push 11
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  jmp @f
@@:
  test edi, 10
  jz @f
  test esi, 10
  jnz @f
  push C01D0001
  push 000000A2
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  push C01D0001
  push 11
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
@@:

  // SHIFT (bit 5): VK_SHIFT + VK_LSHIFT
  test edi, 20
  jz tp_cleanup
  test esi, 20
  jz @f
  push 002A0001
  push 10
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  push 002A0001
  push 000000A0
  push 100
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  jmp tp_cleanup
@@:
  push C02A0001
  push 10
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  push C02A0001
  push 000000A0
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  jmp tp_cleanup

tp_playback_done:
  // Release held keys based on selected injection mode
  mov esi, [tasState+18]
  test esi, esi
  jz tp_release_done

  cmp dword ptr [tasState+30], 1
  je tp_release_post
  cmp dword ptr [tasState+30], 2
  je tp_release_fullwm
  jmp tp_release_direct

tp_release_fullwm:
  mov eax, [tasMsgCap]
  test eax, eax
  je tp_release_direct
  test esi, 1
  jz tp_rel_fw_right
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C14B0001
  push 25
  push 101
  call HMG_Cetsup_Win32.dll+1830

tp_rel_fw_right:
  test esi, 2
  jz tp_rel_fw_up
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C14D0001
  push 27
  push 101
  call HMG_Cetsup_Win32.dll+1830

tp_rel_fw_up:
  test esi, 4
  jz tp_rel_fw_down
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C1480001
  push 26
  push 101
  call HMG_Cetsup_Win32.dll+1830

tp_rel_fw_down:
  test esi, 8
  jz tp_rel_fw_jump
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C1500001
  push 28
  push 101
  call HMG_Cetsup_Win32.dll+1830

tp_rel_fw_jump:
  test esi, 10
  jz tp_rel_fw_shift
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C01D0001
  push 000000A2
  push 101
  call HMG_Cetsup_Win32.dll+1830

tp_rel_fw_shift:
  test esi, 20
  jz tp_release_done
  mov ecx, [tasMsgCap]
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
  push C02A0001
  push 10
  push 101
  call HMG_Cetsup_Win32.dll+1830
  jmp tp_release_done

tp_release_direct:
  mov ebx, [Supreme_Game.dll+1D5450]
  test ebx, ebx
  je tp_release_done
  mov ebx, [ebx+530]
  test ebx, ebx
  je tp_release_done

tp_rel_left:
  test esi, 1
  jz tp_rel_right
  mov ecx, ebx
  push C14B0001
  push 4B
  push 25
  call HMG_Cetsup_Win32.dll+3980

tp_rel_right:
  test esi, 2
  jz tp_rel_up
  mov ecx, ebx
  push C14D0001
  push 4D
  push 27
  call HMG_Cetsup_Win32.dll+3980

tp_rel_up:
  test esi, 4
  jz tp_rel_down
  mov ecx, ebx
  push C1480001
  push 48
  push 26
  call HMG_Cetsup_Win32.dll+3980

tp_rel_down:
  test esi, 8
  jz tp_rel_jump
  mov ecx, ebx
  push C1500001
  push 50
  push 28
  call HMG_Cetsup_Win32.dll+3980

tp_rel_jump:
  test esi, 10
  jz tp_rel_shift
  mov ecx, ebx
  push C01D0001
  push 1D
  push 000000A2
  call HMG_Cetsup_Win32.dll+3980
  mov ecx, ebx
  push C01D0001
  push 1D
  push 11
  call HMG_Cetsup_Win32.dll+3980

tp_rel_shift:
  test esi, 20
  jz tp_release_done
  mov ecx, ebx
  push C02A0001
  push 2A
  push 10
  call HMG_Cetsup_Win32.dll+3980
  mov ecx, ebx
  push C02A0001
  push 2A
  push 000000A0
  call HMG_Cetsup_Win32.dll+3980
  jmp tp_release_done

tp_release_post:
  mov eax, [tasState+10]
  test eax, eax
  je tp_release_done
  mov eax, [tasState+14]
  test eax, eax
  je tp_release_done

  test esi, 1
  jz @f
  push C14B0001
  push 25
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
@@:
  test esi, 2
  jz @f
  push C14D0001
  push 27
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
@@:
  test esi, 4
  jz @f
  push C1480001
  push 26
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
@@:
  test esi, 8
  jz @f
  push C1500001
  push 28
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
@@:
  test esi, 10
  jz @f
  push C01D0001
  push 000000A2
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  push C01D0001
  push 11
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
@@:
  test esi, 20
  jz tp_release_done
  push C02A0001
  push 10
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]
  push C02A0001
  push 000000A0
  push 101
  push dword ptr [tasState+10]
  call dword ptr [tasState+14]

tp_release_done:
  mov dword ptr [tasState+18], 0
  mov dword ptr [tasState], 0
  mov dword ptr [tasState+34], FFFFFFFF
  mov dword ptr [tasState+9C], FFFFFFFF

tp_cleanup:
  // Clear cave2_injecting flag (set by post-pump injection paths)
  mov dword ptr [tasState+80], 0
  // Mark post-pump injection as done for this pump cycle
  // (Cave 2 checks this to skip its own injection)
  cmp dword ptr [tasState], 2
  jne @f
  mov dword ptr [tasState+D8], 1
@@:
  // Check if we came from pre-pump (mode 2) or post-pump (mode 3)
  cmp dword ptr [tasState+54], 1
  je tp_pre_done
  popad
  popfd
  pop eax
tp_return:
  jmp HMG_Kernel.dll+4980

HMG_Kernel.dll+497B:
  jmp tasPumpCave


// ============================================================================
// CAVE 4: Position Lock (post-physics)
// ============================================================================
// Hooks at SG+0x84B7B (right after physics writes player position).
// Original overwritten instruction:
//   mov eax,[ebx+0x1AC]  (6 bytes -> jmp + nop)
//
// During playback with poslock enabled (tasState+0x508==1), overwrites
// player position [ebx+F8/FC/100] with recorded coords from tasCoords.
// This fires AFTER physics, so the override sticks until next cycle.
// ebx = player pointer at this hook point (confirmed via HW breakpoint).
// ============================================================================
alloc(tasPosLockCave, 256)

tasPosLockCave:
  // Quick bail: not in playback mode?
  cmp dword ptr [tasState], 2
  jne tpl_original
  // Poslock enabled?
  cmp dword ptr [tasState+508], 1
  jne tpl_original
  // Get current TAS frame index
  push eax
  mov eax, [tasState+0C]             // playback_pos (current frame index)
  cmp eax, [tasState+08]             // past end of recording?
  jae tpl_restore_eax
  // Verify this player is the one we're tracking
  cmp ebx, [tasState+1C]             // current_player_ptr (set by Cave 2)
  jne tpl_restore_eax
  // Compute tasCoords + index * 12
  push edx
  lea edx, [eax+eax*2]
  shl edx, 2
  add edx, tasCoords
  // Overwrite player position with recorded coords
  push ecx
  mov ecx, [edx]                     // recorded X
  mov [ebx+F8], ecx
  mov [ebx+104], ecx                 // secondary/prev X
  mov ecx, [edx+04]                  // recorded Y
  mov [ebx+FC], ecx
  mov [ebx+108], ecx                 // secondary/prev Y
  mov ecx, [edx+08]                  // recorded Z
  mov [ebx+100], ecx
  mov [ebx+10C], ecx                 // secondary/prev Z
  // Also write to physics sub-object source position
  // [ebx+0x110] = physics object, position at +0x3B4, prev at +0x3C0
  push edi
  mov edi, [ebx+110]                 // physics sub-object
  mov ecx, [edx]                     // X
  mov [edi+3B4], ecx
  mov [edi+3C0], ecx                 // prev X
  mov ecx, [edx+04]                  // Y
  mov [edi+3B8], ecx
  mov [edi+3C4], ecx                 // prev Y
  mov ecx, [edx+08]                  // Z
  mov [edi+3BC], ecx
  mov [edi+3C8], ecx                 // prev Z
  pop edi
  inc dword ptr [tasState+50C]        // diag: poslock writes count
  pop ecx
  pop edx
tpl_restore_eax:
  pop eax
tpl_original:
  mov eax,[ebx+000001AC]             // original instruction
  jmp tpl_return

label(tpl_return)
registersymbol(tpl_return)

Supreme_Game.dll+84B7B:
  jmp tasPosLockCave
  nop
tpl_return:


// ============================================================================
// CAVE 5: Fixed Tick Count (deterministic physics)
// ============================================================================
// Hooks at Supreme.exe+25C7A (the main game loop's tick count calculation).
// Original code:
//   00425C7A: call 0046204C    (float-to-int: elapsed_time * 100 → tick count)
//   00425C7F: mov esi, eax     (esi = tick count)
// Total: 7 bytes → jmp (5) + 2 nop
//
// During REC: passes natural tick count through AND logs the clamped value
// per render frame into tasTickLog. During PLAY: replays the logged tick
// counts from REC, ensuring identical tick grouping per render frame.
//
// The game computes ticks = (int)(elapsed_seconds * 100), clamped to 0-20.
// At high FPS this is 1-2 ticks/frame; at low FPS (CE Lua contention) it
// can be 5-10+. This variable grouping causes physics drift because the
// per-tick delta_time depends on grouping. Replaying the exact sequence
// eliminates this.
//
// Layout:
//   tasState+0x520: force_fixed_tick (0=off, N=force N ticks/frame)
//   tasState+0x524: sum of real (unforced) ticks (diagnostic)
//   tasState+0x528: sum of forced/replayed ticks (diagnostic)
//   tasState+0x52C: render frame count (diagnostic)
//   tasState+0x530: tick log index (reset by Lua before REC/PLAY)
//   tasTickLog:     dword array, one entry per render frame (32KB = 8192 frames)
// ============================================================================
alloc(tasFixedTickCave, 256)

tasFixedTickCave:
  // Always compute the real tick count first (maintains FPU stack)
  // Use fisttp (SSE3 truncation) instead of broken __ftol which returns garbage.
  // __ftol uses fistp (round-to-nearest) giving 125 ticks/sec instead of 100.
  fisttp dword ptr [esp-04]
  mov eax, [esp-04]
  // Diagnostics: always accumulate real tick count and frame count
  add [tasState+524], eax             // +0x524: sum of real (unforced) ticks
  inc dword ptr [tasState+52C]        // +0x52C: render frame count
  // Check force-fixed-tick (tasState+0x520): 0=natural, N=force N ticks/frame.
  // Lua controls this: set to 2 for deterministic PLAY, 0 for natural REC.
  cmp dword ptr [tasState+520], 0
  jne tft_fixed
  // Natural: pass through computed tick count, but clamp __ftol garbage.
  // __ftol returns garbage (negative or huge) when the float exceeds int32 range,
  // which happens after the game runs for a while. The game's existing clamp at
  // +25C81 (cmp esi,14; ja → mov esi,14) catches huge positive but treats negative
  // as unsigned-huge → always 20 ticks/frame → game runs in slow motion.
  // Fix: clamp esi to [0, 20]. esi=0 is fine (game skips tick loop at +25C8E).
  mov esi, eax
  test esi, esi
  jge tft_clamp_hi
  xor esi, esi
  jmp tft_resume
tft_clamp_hi:
  cmp esi, 14
  jbe tft_resume
  mov esi, 14
  jmp tft_resume

tft_fixed:
  // Force tick count from tasState+0x520
  mov esi, [tasState+520]
  add [tasState+528], esi
  jmp tft_resume

label(tft_resume)
registersymbol(tft_resume)

Supreme.exe+25C7A:
  jmp tasFixedTickCave
  nop
  nop
tft_resume:
