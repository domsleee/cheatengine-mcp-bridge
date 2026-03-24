// ============================================================================
// TAS Code Caves for Supreme Snowboarding v1.035
// ============================================================================
// Caves:
//   1) Replay Capture (SG+0x9E8F0): captures replay object pointer
//   1B) WinMsg Context Capture (Win32+0x1830): captures full message-call context
//   2) TAS Record/State (SG+0x13FE40): recording + state capture
//   3) TAS Playback Pump Hook (Kernel+0x497B): deterministic playback injection
//   3B) Supreme Message-Loop Wrapper Hook (Supreme.exe+0x55980): source2 replay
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
//   10 = SendMessage from Cave 2 (game thread)
//       Sends recorded WM_KEYDOWN/WM_KEYUP synchronously via SendMessageA.
//       Keeps the full WndProc path but removes queue-delivery jitter.
//   11 = Win32 wrapper call from Cave 2 (game thread)
//       Calls HMG_Cetsup_Win32.dll+0x1B40 with a synthetic MSG struct and
//       current Kernel::Time::Current args, matching the live message-loop
//       wrapper path more closely than SendMessageA or naked +0x1830.
//   12 = Supreme message-loop wrapper replay
//       Hooks Supreme.exe+0x55980 (the live call ebx wrapper site) and
//       dispatches source2 ordered REC events from that exact loop context.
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
//   +0x518 DWORD SendMessageA ptr (used by synchronous WM mode)
//   +0x18 DWORD prev_mask
//   +0x1C DWORD current_player_ptr
//   +0x20 float expected_x
//   +0x24 float expected_y
//   +0x28 float expected_z
//   +0x2C DWORD current_replay_ptr
//   +0x30 DWORD inject_mode       (0=direct, 1=PostMessage, 2=full WinMsg, 3=bufwrite+direct, 6=pure bufwrite, 8=PostMsg from Cave2, 10=SendMsg from Cave2, 11=wrapper-call from Cave2, 12=Supreme loop wrapper replay)
//   +0x34 DWORD last_replay_frame (set to FFFFFFFF when PLAY starts)
//   +0x38 DWORD play_start_frame   (set to FFFFFFFF before PLAY; latched by cave)
//   +0x3C DWORD play_coords_index (last published tasPlayCoords index; FFFFFFFF=none)
//   +0x40 DWORD last_rec_offset   (last written record offset; FFFFFFFF=none; dedup guard)
//   +0x44 DWORD last_play_index   (last written play-coord index; FFFFFFFF=none; dedup guard)
//   +0x48 DWORD anchor_z_bits     (FFFFFFFF=self-capture mode; 0=disabled; other=captured anchor Z)
//   +0x4C DWORD rec_first_move   (recording frame index where movement first occurs; set by Lua)
//   +0x50 DWORD debug_mask
//   +0x5C DWORD rec_input_source   (0=buffer sample, 1=WM live-mask, 2=WM edge-events, 3=pre-pump transition/fullwm test, 4=pre-pump mask/fullwm playback test, 5=pre-pump PostMessage playback, 6=buffer+direct parity, 7=WM+inject parity with DI buffer suppress, 8=action-state sample experimental, 9=pre-pump ordered event playback experimental)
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
//   +0x540 DWORD diag_play_injection_frames (frames through playback injection router)
//   +0x544 DWORD diag_play_transition_frames (frames where EDI!=0)
//   +0x558 DWORD diag_play_transitions_seen (nonzero EDI before route)
//   +0x55C DWORD diag_play_fullwm_route_selected (route decision count)
//   +0x560 DWORD diag_play_fullwm_entered (entered tr_play_apply_fullwm body)
//   +0x564 DWORD diag_play_fullwm_msgcap_null (fullwm route but no tasMsgCap)
//   +0x568 DWORD diag_play_last_index (last playback index seen by Cave 2)
//   +0x56C DWORD diag_play_last_mask  (last ESI mask used by Cave 2)
//   +0x570 DWORD diag_play_last_log_mask (byte read from tasInputLog[last_index])
//   +0x578 DWORD diag_play_prev_expected_mask (Cave 2 expected prev mask)
//   +0x57C DWORD diag_play_prev_mask_mismatch_count
//   +0x580 DWORD play_ev_delay_l_down (source2: extra tick delay for LEFT down events)
//   +0x584 DWORD play_ev_delay_l_up   (source2: extra tick delay for LEFT up events)
//   +0x588 DWORD play_ev_delay_r_down (source2: extra tick delay for RIGHT down events)
//   +0x58C DWORD play_ev_delay_r_up   (source2: extra tick delay for RIGHT up events)
//   +0x590 DWORD play_ev_delay_l_down_alt (0=off,1=delay every other LEFT-down by +1 tick)
//   +0x594 DWORD play_ev_delay_l_down_alt_state (internal toggle state)
//   +0x598 DWORD play_ev_seq_split_mode (0=legacy source2 loop, 1=one equal-offset event per Cave2 entry)
//   +0x59C DWORD play_ev_eq_dispatch_break (internal: source2 one-equal-event-per-entry flag)
//   +0x5A0 DWORD play_ev_dup_up_delay (0=off, 1=delay key-up by +1 when preceded by same-offset same-bit key-down)
//   +0x5A4 DWORD play_ev_seq_offset_mode (0=off, 1=effectiveOffset = offset + seq for source2)
//   +0x5A8 DWORD play_ev_state_mask (source2 dispatched key-mask state for repeat filtering)
//   +0x5AC DWORD play_ev_ignore_redundant (0=off, 1=skip no-op down/up repeats)
//   +0x5B0 DWORD play_ev_force_direct (0=off, 1=skip WinMsg +1830 and call direct handlers)
//   +0x5B4 DWORD play_ev_apply_mask_state (0=off, 1=apply tasInputLog mask to DI/action/eff each PLAY tick in source2)
//   +0x5B8 DWORD play_ev_half_shift_mode (0=off, 1=delay every other source2 event by +1 tick)
//   +0x5BC DWORD play_ev_half_shift_state (internal toggle state)
//   +0x5C0 DWORD play_ev_apply_rec_state (0=off, 1=apply rec DI/eff/act logs each PLAY tick in source2)
//   +0x5C4 DWORD play_ev_apply_rec_ctl_state (0=off, 1=also apply rec control-helper fields +15C/+160/+174)
//   +0x5C8 DWORD play_ev_apply_rec_raw_lr_state (0=off, 1=override L/R DI+eff+action with raw REC values)
//   +0x5CC DWORD cycle_seq_last_replay_frame (internal)
//   +0x5D0 DWORD cycle_seq_current (internal, Cave2 entry sequence within current replay frame)
//   +0x5D4 DWORD play_event_last_dispatched (internal flag: 1=source2 event called handler this loop)
//   +0x5D8 DWORD play_ev_use_rec_msg_args (0=use live tasMsgCap +10/+14, 1=use per-event recorded +10/+14)
//   +0x5E0 DWORD rec_event_stage (0=idle, 1=pre-pump, 2=in Handle_OS_Messages, 3=post-pump, 4=Cave2/Cycle)
//   +0x5E4 DWORD loop_seq_last_replay_frame (internal, Supreme.exe+0x55980 wrapper-call frame)
//   +0x5E8 DWORD loop_seq_current (internal, wrapper-call ordinal within replay frame)
//   +0x5EC DWORD play_ev_apply_mask_di_only (0=full applymask writes DI+action+eff, 1=DI keyboard buffer only)
//   +0x5F0 DWORD PeekMessageA ptr    (used by inject_mode=8 post-PostMessage pump)
//   +0x5F4 DWORD TranslateMessage ptr (used by inject_mode=8 post-PostMessage pump)
//   +0x5F8 DWORD DispatchMessageA ptr (used by inject_mode=8 post-PostMessage pump)
//   +0x5FC DWORD diag_cave2_pump_iterations (inject_mode=8: message pump iterations in Cave 2)
//   +0x600 DWORD mode12_carrier_posts (total WM_NULL carrier posts queued for mode12)
//   +0x604 DWORD mode12_carrier_last_frame (dedup guard for mode12 carrier queue, FFFFFFFF=none)
//   +0x608 DWORD mode12_carrier_last_count (last carrier count queued for mode12)
//   +0x60C DWORD mode12_last_wrapper_ctx (saved non-null Win32+1B40 ctx from wrapper site)
//   +0x610 DWORD target_start_frame (0=immediate, >0=wait until replay_frame >= this value before latching start)
//   +0x620 DWORD rec_prepump_gaks_mask (Cave 3 pre-pump GAKS sample during REC; read by Cave 2)
//   +0x630 DWORD diag_last_edi (last EDI value from mode-6 early route transition XOR)
//   +0x634 DWORD diag_ecx_capture (Cave 1C: keyboard this ptr on passthrough)
//   +0x638 DWORD diag_vk_capture (Cave 1C: VK code on passthrough)
//   +0x63C DWORD diag_arg2_capture (Cave 1C: arg2 of +3940 on passthrough)
//   +0x640 DWORD diag_arg3_capture (Cave 1C: arg3 of +3940 on passthrough)
//   +0x644 DWORD diag_bb3b10_calls (force_direct=2: BB3B10 observer calls during PLAY)
//   +0x648 DWORD tick_replay_mode (0=off, 1=record tick log, 2=replay tick log)
//   +0x64C DWORD diag_bb3b10_blocks (Cave 1D: BB3B10 blocked during REC mode 6)
//   +0x650 DWORD cave5_last_esi (Cave 5: last computed tick count, for Cave 2 to record)
//   +0x654 DWORD tick_override_next (Cave 2 PLAY: tick count for next render frame; Cave 5 consumes)
//
//   --- Segment fields (Milestone 4: segment-based TAS workflow) ---
//   +0x700 DWORD segment_index          (current segment number, 0-based)
//   +0x704 DWORD segment_start_frame    (frame offset where current segment begins)
//   +0x708 DWORD continue_from_frame    (command: continue recording from this frame; 0=disabled)
//   +0x70C DWORD segment_count          (total segments in current run)
//   +0x710 DWORD snapshot_size          (size in bytes of last captured boundary snapshot)
//   +0x714 DWORD snapshot_flags         (bitmask: bit0=player, bit1=physics, bit2=fpu, bit3=rand_seed)
//   +0x718 DWORD snapshot_buffer_ptr    (pointer to external snapshot allocation; 0=none)
//   +0x71C DWORD snapshot_buffer_capacity (total bytes allocated for snapshot buffer)
//   +0x720 segment_boundaries[32]       (array of 32 boundary entries, 8 bytes each = 256 bytes)
//        each entry:
//          +0x00 DWORD frame            (absolute frame number of segment boundary)
//          +0x04 DWORD input_log_offset (byte offset into tasInputLog where segment starts)
//        entries 0..segment_count-1 are valid; rest zeroed
//        total: +0x720 .. +0x81F (256 bytes)
//   --- end segment fields ---
//
//   +0xA000 rec_event_log (16 bytes/event:
//        +0x00 u16 offset
//        +0x02 u16 dispatchSeq
//        +0x04 u16 cycleSeq
//        +0x06 u16 phaseFlags (0=idle, 1=pre-pump, 2=in Handle_OS_Messages, 3=post-pump, 4=Cave2/Cycle, 5=Supreme.exe+0x55980 wrapper path)
//        +0x08 u8 bit
//        +0x09 u8 down
//        +0x0A u8 vk
//        +0x0B u8 msgKind
//        +0x0C u32 lParam)
//   (input log MOVED to separate tasInputLog allocation — was at +0x100 but overlapped +0x500 config)
//   tasRecCtl15CLog dword[tick] from [input_ctx+0x18]+0x15C
//   tasRecCtl160Log byte[tick]  from [input_ctx+0x18]+0x160
//   tasRecCtl174Log byte[tick]  from [input_ctx+0x18]+0x174
//   tasRecDiRawLRLog  byte[2*tick]  from DI buffer [0x3A LEFT, 0x3B RIGHT]
//   tasRecEffRawLRLog byte[2*tick]  from eff bytes [0x455 LEFT, 0x457 RIGHT]
//   tasRecActRawLRLog dword[2*tick] from action dwords [0xC4 LEFT, 0xCC RIGHT]
//   tasRecCycleSeqLog byte[tick] from tasState+0x5D0 at REC Cave2 entry
//   tasPlayCycleSeqLog byte[tick] from tasState+0x5D0 at PLAY Cave2 entry
//   tasPlayEventOffLog  u16[event] playback index when source2 consumed event
//   tasPlayEventFrameLog dword[event] replay frame when source2 consumed event
//   tasPlayEventCycleLog byte[event] Cave2 cycle sequence when source2 consumed event
//   tasPlayEventDispLog  byte[event] 1=source2 called +1830/+3940/+3980, 0=state-only/skip
//   tasRecEventRetLog   dword[event] upstream caller return address above the Win32+1830 wrapper
//   tasRecEventArg10Log dword[event] recorded Win32+1830 trailing arg (+10)
//   tasRecEventArg14Log dword[event] recorded Win32+1830 trailing arg (+14)
//   tasRecEventLoopSeqLog       byte[event] wrapper-call ordinal (Supreme.exe+0x55980) during REC
//   tasPlayEventLoopSeqLog      byte[event] wrapper-call ordinal used during PLAY dispatch
//   tasPlayEventSrcLog          byte[event] tasState+0x5C at playback dispatch
//   tasPlayEventModeLog         byte[event] tasState+0x30 at playback dispatch
//   tasPlayEventGateNeedLoopLog byte[event] recorded wrapper-call ordinal required at the mode12 gate
//   tasPlayEventGateHaveLoopLog byte[event] wrapper-call ordinal actually seen at the mode12 gate
//   tasPlayEventGateSeenLog    dword[event] times the mode12 gate considered this event
//   tasPlayEventGateSkipLog    dword[event] times the mode12 gate skipped this event for insufficient ordinal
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
  dd 26031625

alloc(tasPlayCoords, 524288)
registersymbol(tasPlayCoords)

alloc(tasInputLog, 65536)
registersymbol(tasInputLog)

alloc(tasTickLog, 32768)
registersymbol(tasTickLog)

alloc(tasRecEffLog, 65536)
registersymbol(tasRecEffLog)

alloc(tasPlayEffLog, 65536)
registersymbol(tasPlayEffLog)

alloc(tasRecDiLog, 65536)
registersymbol(tasRecDiLog)

alloc(tasPlayDiLog, 65536)
registersymbol(tasPlayDiLog)

alloc(tasPlayPostDiLog, 65536)
registersymbol(tasPlayPostDiLog)

alloc(tasPlayPostEffLog, 65536)
registersymbol(tasPlayPostEffLog)

alloc(tasRecActLog, 65536)
registersymbol(tasRecActLog)

alloc(tasRecCtl15CLog, 262144)
registersymbol(tasRecCtl15CLog)

alloc(tasRecCtl160Log, 65536)
registersymbol(tasRecCtl160Log)

alloc(tasRecCtl174Log, 65536)
registersymbol(tasRecCtl174Log)

alloc(tasRecDiRawLRLog, 131072)
registersymbol(tasRecDiRawLRLog)

alloc(tasRecEffRawLRLog, 131072)
registersymbol(tasRecEffRawLRLog)

alloc(tasRecActRawLRLog, 524288)
registersymbol(tasRecActRawLRLog)

alloc(tasPlayActLog, 65536)
registersymbol(tasPlayActLog)

alloc(tasPlayPostActLog, 65536)
registersymbol(tasPlayPostActLog)

alloc(tasRecFrameLog, 262144)
registersymbol(tasRecFrameLog)

alloc(tasRecCycleSeqLog, 65536)
registersymbol(tasRecCycleSeqLog)

alloc(tasPlayFrameLog, 262144)
registersymbol(tasPlayFrameLog)

alloc(tasPlayCycleSeqLog, 65536)
registersymbol(tasPlayCycleSeqLog)

alloc(tasPlayPostFrameLog, 262144)
registersymbol(tasPlayPostFrameLog)

alloc(tasPlayEventOffLog, 131072)
registersymbol(tasPlayEventOffLog)

alloc(tasPlayEventFrameLog, 262144)
registersymbol(tasPlayEventFrameLog)

alloc(tasPlayEventCycleLog, 65536)
registersymbol(tasPlayEventCycleLog)

alloc(tasPlayEventDispLog, 65536)
registersymbol(tasPlayEventDispLog)

alloc(tasRecEventRetLog, 262144)
registersymbol(tasRecEventRetLog)

alloc(tasRecEventArg10Log, 262144)
registersymbol(tasRecEventArg10Log)

alloc(tasRecEventArg14Log, 262144)
registersymbol(tasRecEventArg14Log)

alloc(tasRecEventLoopSeqLog, 65536)
registersymbol(tasRecEventLoopSeqLog)

alloc(tasPlayEventLoopSeqLog, 65536)
registersymbol(tasPlayEventLoopSeqLog)

alloc(tasPlayEventSrcLog, 65536)
registersymbol(tasPlayEventSrcLog)

alloc(tasPlayEventModeLog, 65536)
registersymbol(tasPlayEventModeLog)

alloc(tasPlayEventGateNeedLoopLog, 65536)
registersymbol(tasPlayEventGateNeedLoopLog)

alloc(tasPlayEventGateHaveLoopLog, 65536)
registersymbol(tasPlayEventGateHaveLoopLog)

alloc(tasPlayEventGateSeenLog, 262144)
registersymbol(tasPlayEventGateSeenLog)

alloc(tasPlayEventGateSkipLog, 262144)
registersymbol(tasPlayEventGateSkipLog)

alloc(tasWrapCallScratch, 64)
registersymbol(tasWrapCallScratch)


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
  mov eax, [esp]
  mov [tasMsgCap+20], eax
  cmp eax, HMG_Cetsup_Win32.dll+1B5D
  jne @f
  mov eax, [esp+18]
@@:
  mov [tasMsgCap+24], eax
  mov ax, word ptr [tasState+5E0]
  mov word ptr [tasMsgCap+28], ax
  cmp dword ptr [tasMsgCap+24], 00455982
  jne @f
  mov word ptr [tasMsgCap+28], 05
@@:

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
  // Append ordered edge events during REC for parity diagnostics/playback.
  // struct (16 bytes): u16 offset, u16 dispatchSeq, u16 cycleSeq, u16 reserved,
  //                    u8 bit, u8 isDown, u8 vk, u8 msgKind, u32 lParam
  cmp dword ptr [tasState], 1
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
  mov edx, ecx                      // event index before store
  shl ecx, 4                        // *16 bytes/event
  add ecx, tasState
  add ecx, A000
  mov word ptr [ecx], ax
  mov ax, word ptr [tasState+6C]
  mov word ptr [ecx+2], ax
  mov ax, word ptr [tasState+5D0]
  mov word ptr [ecx+4], ax
  mov ax, word ptr [tasMsgCap+28]
  mov word ptr [ecx+6], ax
  mov al, byte ptr [tasMsgCap+1E]
  mov byte ptr [ecx+8], al
  mov al, byte ptr [tasMsgCap+1C]
  mov byte ptr [ecx+9], al
  mov eax, [esp+08]
  mov byte ptr [ecx+A], al
  mov al, byte ptr [tasMsgCap+1D]
  mov byte ptr [ecx+B], al
  mov eax, [esp+0C]
  mov [ecx+C], eax
  mov eax, [tasMsgCap+24]
  mov [tasRecEventRetLog+edx*4], eax
  mov eax, [tasMsgCap+10]
  mov [tasRecEventArg10Log+edx*4], eax
  mov eax, [tasMsgCap+14]
  mov [tasRecEventArg14Log+edx*4], eax
  mov al, byte ptr [tasState+5E8]
  mov [tasRecEventLoopSeqLog+edx], al
  inc dword ptr [tasState+64]
  inc dword ptr [tasState+6C]

tmcWmRecDone:
  // During PLAY, eat tracked external key messages so WM-side noise cannot
  // perturb deterministic playback. During REC, natural WM flow must pass.
  // Skip eat while Cave 2 is actively injecting (cave2_injecting flag at +0x80),
  // otherwise injected Win32+1830 calls would be swallowed and controls die.
  cmp dword ptr [tasState], 2
  jne tmcWmDone
  cmp dword ptr [tasState+30], 7
  je tmcWmDone
  cmp dword ptr [tasState+30], 8
  je tmcWmDone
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
label(tduLog)
label(tduPass)
label(tduBlock)

HMG_Cetsup_Win32.dll+3940:
  jmp tasDirectDownCave
  nop

HMG_Cetsup_Win32.dll+3980:
  jmp tasDirectUpCave
  nop

tasDirectDownCave:
  // Block EXTERNAL +3940 during PLAY (mode=2) only.
  // REC: let external handlers through — they populate the DI buffer.
  // BB3B10 observer timing is gated by Cave 1D at +3B10 instead.
  // Allow through when Cave 2 sets cave2_injecting flag (tasState+0x80).
  cmp dword ptr [tasState+80], 0
  jne tddPass                     // Cave 2 injection: always let through
  cmp dword ptr [tasState], 2
  je tddBlock
  jmp tddPass                     // mode=0 or mode=1: pass through
tddBlock:
  cmp dword ptr [tasState+30], 7
  je tddPass                      // Mode 7: let real HID keyboard through
  cmp dword ptr [tasState+30], 8
  je tddPass                      // Mode 8: PostMessage WM flow — let through
  cmp dword ptr [tasState+30], #10
  je tddPass                      // Mode 10: SendMessage WM flow — let through
  cmp dword ptr [tasState+30], #11
  je tddPass                      // Mode 11: wrapper WM flow — let through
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
  mov [tasState+634], ecx             // DIAG: capture ECX (this ptr) on handler passthrough
  push eax
  mov eax, [esp+08]                   // arg1 = vk (after push eax, offset shifts by 4)
  mov [tasState+638], eax             // DIAG: captured vk
  mov eax, [esp+0C]                   // arg2 = scancode
  mov [tasState+63C], eax             // DIAG: captured scancode
  mov eax, [esp+10]                   // arg3 = lParam
  mov [tasState+640], eax             // DIAG: captured lParam
  pop eax
  sub esp, 08
  push esi
  mov esi, ecx
  jmp HMG_Cetsup_Win32.dll+3946

tasDirectUpCave:
  // Block EXTERNAL +3980 during PLAY (mode=2) only.
  // REC: let external handlers through — they populate the DI buffer.
  cmp dword ptr [tasState+80], 0
  jne tduPass                     // Cave 2 injection: always let through
  cmp dword ptr [tasState], 2
  je tduBlock
  jmp tduPass                     // mode=0 or mode=1: pass through
tduBlock:
  cmp dword ptr [tasState+30], 7
  je tduPass                      // Mode 7: let real HID keyboard through
  cmp dword ptr [tasState+30], 8
  je tduPass                      // Mode 8: PostMessage WM flow — let through
  cmp dword ptr [tasState+30], #10
  je tduPass                      // Mode 10: SendMessage WM flow — let through
  cmp dword ptr [tasState+30], #11
  je tduPass                      // Mode 11: wrapper WM flow — let through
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
// CAVE 1D: BB3B10 Observer Gate (Win32+0x3B10)
// ============================================================================
// Gates the BB3B10 observer notification for BB3B10 timing symmetry.
// During REC mode 6: block UNLESS cave2_injecting=1 (Cave 2 calls BB3B10).
// During PLAY: +3940/+3980 are blocked by Cave 1C, so BB3B10 never fires
//   naturally. Cave 2 calls BB3B10 directly with cave2_injecting=1.
// During IDLE (mode=0): pass through (no gating).
//
// BB3B10 signature: thiscall(ecx=keyboard+0x18, keyIndex, pressed, arg4, arg5)
//   ret 0010 (4 dword args, callee-cleaned)
//
// Overwritten bytes at +3B10 (7 bytes):
//   push -01                 (6A FF)
//   push 00CD583A            (68 3A58CD00)
// ============================================================================

alloc(tasBB3B10Gate, 128, HMG_Cetsup_Win32.dll+3B10)
registersymbol(tasBB3B10Gate)
label(tbb_pass)
label(tbb_block)

HMG_Cetsup_Win32.dll+3B10:
  jmp tasBB3B10Gate
  nop
  nop

tasBB3B10Gate:
  // Allow through if Cave 2 is injecting (symmetric call from Cave 2)
  cmp dword ptr [tasState+80], 0
  jne tbb_pass
  // Block during REC mode 6 (natural chain blocked for timing symmetry)
  cmp dword ptr [tasState], 1
  jne tbb_pass                     // mode=0 or mode=2: pass through
  cmp dword ptr [tasState+30], 6
  jne tbb_pass                     // non-mode-6 REC: pass through
  // REC mode 6 without cave2_injecting: block BB3B10
tbb_block:
  inc dword ptr [tasState+64C]     // diag: BB3B10 blocks
  ret 0010                         // callee-clean 4 args, skip observer
tbb_pass:
  // Execute overwritten bytes and resume
  push -01
  push HMG_Cetsup_Win32.dll+583A
  jmp HMG_Cetsup_Win32.dll+3B17


// ============================================================================
// CAVE 2: TAS Record/State Cave (Supreme::Cycle)
// ============================================================================
// Original overwritten bytes at SG+0x13FE40 (5 bytes):
//   push ebp
//   mov ebp,esp
//   push -01
// ============================================================================

alloc(tasRecordCave, 16384, Supreme_Game.dll+13FE40)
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
label(tr_pbw_a_jump0)
label(tr_pbw_a_jump_done)
label(tr_pbw_a_shift0)
label(tr_pbw_a_shift_done)
label(tr_pbw_m6_ctx_from_msg)
label(tr_pbw_m6_ctx_ready)
label(tr_play_direct_ctx_from_msg)
label(tr_play_direct_ctx_ready)
label(tr_pbw_m6_as_done)
label(tr_pbw_m6_di_store)
label(tr_pbw_m6_post)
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
label(tr_play_apply_bb3b10)
label(tr_bb3b10_done)
label(tr_bb3b10_skip_left)
label(tr_bb3b10_skip_right)
label(tr_bb3b10_skip_up)
label(tr_bb3b10_skip_down)
label(tr_bb3b10_skip_jump)
label(tr_bb3b10_skip_shift)
label(tr_bb3b10_left_call)
label(tr_bb3b10_right_call)
label(tr_bb3b10_up_call)
label(tr_bb3b10_down_call)
label(tr_bb3b10_jump_call)
label(tr_bb3b10_shift_call)
label(tr_pr_right)
label(tr_pr_up)
label(tr_pr_down)
label(tr_pr_jump)
label(tr_pr_shift)
label(tr_pr_done)
label(tr_rec_skip_coords)
label(tr_rec_di_store)
label(tr_rec_eff_store)
label(tr_rec_act_store)
label(tr_rec_ctrl_zero)
label(tr_rec_ctrl_done)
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
label(tr_rec_inject_direct_mode)
label(tr_rec_inject_direct)
// REC mode 6 BB3B10 timing symmetry labels
label(tr_rec_m6_sym)
label(tr_rec_m6_as_done)
label(tr_rec_m6_a_left0)
label(tr_rec_m6_a_left_done)
label(tr_rec_m6_a_right0)
label(tr_rec_m6_a_right_done)
label(tr_rec_m6_a_up0)
label(tr_rec_m6_a_up_done)
label(tr_rec_m6_a_down0)
label(tr_rec_m6_a_down_done)
label(tr_rec_m6_a_jump0)
label(tr_rec_m6_a_jump_done)
label(tr_rec_m6_a_shift0)
label(tr_rec_m6_a_shift_done)
label(tr_rec_m6_bb3b10_skip_left)
label(tr_rec_m6_bb3b10_left_call)
label(tr_rec_m6_bb3b10_skip_right)
label(tr_rec_m6_bb3b10_right_call)
label(tr_rec_m6_bb3b10_skip_up)
label(tr_rec_m6_bb3b10_up_call)
label(tr_rec_m6_bb3b10_skip_down)
label(tr_rec_m6_bb3b10_down_call)
label(tr_rec_m6_bb3b10_skip_jump)
label(tr_rec_m6_bb3b10_jump_call)
label(tr_rec_m6_bb3b10_skip_shift)
label(tr_rec_m6_bb3b10_shift_call)
label(tr_rec_m6_bb3b10_pop)
label(tr_rec_m6_bb3b10_done)
label(tr_rec_after_inject)
label(tr_rec_tick_log_done)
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
label(tr_play_di_store)
label(tr_play_eff_store)
label(tr_play_act_store)
label(tr_play_latch_done)
label(tr_play_frame0)
label(tr_play_frame_cur)
label(tr_play_have_mask)
label(tr_play_tick_budget_done)
label(tr_play_tick_budget_zero)
label(tr_play_tick_budget_pop)
label(tr_play_dedup_apply)
label(tr_play_dedup_done2)
label(tr_play_event_mode)
label(tr_play_event_applymask_state)
label(tr_play_event_loop)
label(tr_play_event_lup_delay)
label(tr_play_event_rup_delay)
label(tr_play_event_ldown_cfg)
label(tr_play_event_dup_up_prevcalc)
label(tr_play_event_dup_up_done)
label(tr_play_event_delay_done)
label(tr_play_event_late)
label(tr_play_event_have_offset)
label(tr_play_event_miss)
label(tr_play_event_msg_up)
label(tr_play_event_msg_sysdown)
label(tr_play_event_msg_sysup)
label(tr_play_event_msg_ready)
label(tr_play_event_msgcap_null)
label(tr_play_event_postmsg)
label(tr_play_event_sendmsg)
label(tr_play_event_wrapmsg)
label(tr_play_event_wrapmsg_live_args)
label(tr_play_event_wrapmsg_call)
label(tr_play_event_push_live_args)
label(tr_play_event_push_args_done)
label(tr_play_event_skip_dispatch)
label(tr_play_event_direct)
label(tr_play_event_call_down)
label(tr_play_event_direct_restore)
label(tr_play_event_update_mask)
label(tr_play_event_mask_up)
label(tr_play_mode12_queue_scan)
label(tr_play_mode12_queue_scan_done)
label(tr_play_mode12_queue_post_loop)
label(tr_play_mode12_fallback)
label(tr_mode12_dedup_skip)
label(tr_mode6_route_skip)
label(tr_frame_gate_done)
label(tr_play_changed_runtime)
label(tr_play_changed_done)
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
label(tr_pm_pump_loop)
label(tr_pm_pump_done)
label(tr_play_ev_pm_pump_loop)
label(tr_play_ev_pm_pump_done)
label(tr_play_ev_pm_pump_skip)
label(tr_pm_end_release)
label(tr_pm_rel_right)
label(tr_pm_rel_up)
label(tr_pm_rel_down)
label(tr_pm_rel_jump)
label(tr_pm_rel_shift)
label(tr_pm_rel_done)
label(tr_cycle_same)
label(tr_cycle_done)
label(tr_done)
label(tr_done_post_act_store)
label(tr_return)

tasRecordCave:
  pushad
  pushfd
  mov dword ptr [tasState+5E0], 4

  // Focus helper: if tasState+0x510 != 0, call SetForegroundWindow(HWND)
  // from main game thread. Lua sets +0x510 = HWND to request focus.
  cmp dword ptr [tasState+510], 0
  je tr_focus_done
  push dword ptr [tasState+510]
  call dword ptr [tasState+514]       // tasState+0x514 = &SetForegroundWindow
  mov dword ptr [tasState+510], 0     // clear request
tr_focus_done:

  // Early bail-out: in IDLE mode (0), skip rpObj dereferences.
  // During F5 restart, Cave 1 writes ecx→replayCapture but ecx may point to
  // freed memory.  Dereferencing [rpObj+84] without the game's SEH installed
  // (we replaced the prologue that installs it) would crash the game thread.
  cmp dword ptr [tasState], 0
  je tr_done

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
  // Cave2 entry sequence within the current replay frame.
  // First Cave2 entry for a replay frame gets cycle_seq=0, then increments.
  cmp ebx, [tasState+5CC]
  je tr_cycle_same
  mov [tasState+5CC], ebx
  mov dword ptr [tasState+5D0], 0
  jmp tr_cycle_done
tr_cycle_same:
  mov ecx, [tasState+5D0]
  inc ecx
  mov [tasState+5D0], ecx
tr_cycle_done:

  // target_start_frame gate: delay REC/PLAY until replay frame reaches target.
  // Set target_start_frame > 0 from Lua before setting mode=1 or mode=2.
  // This ensures both REC and PLAY start at exactly the same replay frame,
  // eliminating the F5 restart frame nondeterminism that caused baseline drift.
  cmp dword ptr [tasState+610], 0
  je tr_frame_gate_done
  cmp ebx, [tasState+610]
  jb tr_done                          // replay frame not yet at target — skip
  mov dword ptr [tasState+610], 0     // clear gate (one-shot)
tr_frame_gate_done:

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
  // First-input-transition anchor: latch play_start_frame immediately on
  // the first PLAY tick. Both REC and PLAY now align on input log index 0
  // = first frame, removing the non-deterministic Z-position detection
  // that caused REC/PLAY frame anchor misalignment (14/18 evMiss).
  cmp dword ptr [tasState+38], FFFFFFFF
  jne tr_play_latch_done
  mov [tasState+38], ebx            // play_start_frame = current replay_frame
tr_play_latch_done:

  // Map current replay frame to TAS index using latched playback-start frame.
  mov eax, ebx
  sub eax, [tasState+38]            // index = replay_frame - play_start_frame
  js tr_done                        // replay not yet at recorded start

  // End check.
  cmp eax, [tasState+08]            // recorded_count
  jb @f
  // Source4 release/finalize is handled by Cave 3 pre-pump path.
  cmp dword ptr [tasState+5C], 4
  je tr_done
  jmp tr_play_done_release
@@:

  // Tick log v2 PLAY: set tick budget from cumulative total comparison.
  // Only on first Cave 2 call for this replay frame (cycle_seq == 0).
  cmp dword ptr [tasState+648], 2
  jne tr_play_tick_budget_done
  cmp dword ptr [tasState+5D0], 0        // cycle_seq == 0?
  jne tr_play_tick_budget_done
  push ecx
  push edx
  mov edx, tasTickLog
  mov ecx, [edx+eax*4]                   // expected cumulative ticks at this TAS frame
  sub ecx, [tasState+524]                // delta = expected - actual
  // If delta > 0: PLAY is behind, Cave 5 should produce extra ticks next frame
  // If delta <= 0: PLAY is on track or ahead, no override
  test ecx, ecx
  jle tr_play_tick_budget_zero
  mov [tasState+654], ecx                // tick_override_next = delta
  jmp tr_play_tick_budget_pop
tr_play_tick_budget_zero:
  mov dword ptr [tasState+654], 0
tr_play_tick_budget_pop:
  pop edx
  pop ecx
tr_play_tick_budget_done:

  // Dedup playback work by index: Cave 2 can be re-entered multiple times
  // in the same game update path. Injection/transition handling must run
  // exactly once per playback index to avoid duplicate edge dispatch.
  // Source2 event mode intentionally bypasses this hard dedup so same-offset
  // multi-events can be consumed across successive Cave 2 entries.
  cmp dword ptr [tasState+5C], 2
  jne tr_play_dedup_apply
  cmp dword ptr [tasState+598], 1
  je tr_play_dedup_done2
tr_play_dedup_apply:
  cmp eax, [tasState+44]
  je tr_done
  mov [tasState+44], eax
tr_play_dedup_done2:

  // Desired mask for this frame.
  // Legacy buffer-sampled recordings (source=0, inject_mode!=6) use input[index-1]
  // because the buffer sample captured state that was already applied at tick N-1.
  // inject_mode=6 + source=0 recordings are passive and map tick-to-tick directly,
  // so input[N] is the mask that drove physics at tick N → use input[index].
  // WM-sourced recordings (rec_input_source>=1) also use input[index].
  mov [tasState+0C], eax            // expose playback index for UI
  cmp dword ptr [tasState+30], 6
  je tr_play_frame_cur
@@:
  cmp dword ptr [tasState+30], 8
  je tr_play_frame_cur              // inject_mode=8: always use input[index]
  cmp dword ptr [tasState+30], #10
  je tr_play_frame_cur              // inject_mode=10: always use input[index]
  cmp dword ptr [tasState+30], #11
  je tr_play_frame_cur              // inject_mode=11: always use input[index]
  cmp dword ptr [tasState+5C], 1
  jae tr_play_frame_cur
  test eax, eax
  jz tr_play_frame0
  movzx esi, byte ptr [tasState+FF+eax]   // input[index-1]
  jmp tr_play_have_mask
tr_play_frame_cur:
  // Optional signed lookAhead for mode-2 playback timing experiments.
  // Uses tasState+0x500 (same control field as mode-8), clamped to end.
  // EAX must stay as the canonical playback index for coords/diagnostics.
  cmp dword ptr [tasState+30], 2
  jne tr_play_frame_cur_now
  mov edx, [tasState+500]
  test edx, edx
  je tr_play_frame_cur_now
  add edx, eax
  test edx, edx
  jge @f
  xor edx, edx
@@:
  mov ecx, [tasState+08]
  test ecx, ecx
  jz tr_play_frame_cur_now
  dec ecx
  cmp edx, ecx
  jbe @f
  mov edx, ecx
@@:
  movzx esi, byte ptr [tasInputLog+edx]  // input[index + lookAhead]
  jmp tr_play_have_mask
tr_play_frame_cur_now:
  movzx esi, byte ptr [tasInputLog+eax]  // input[index]
  jmp tr_play_have_mask
tr_play_frame0:
  xor esi, esi
tr_play_have_mask:
  mov [tasState+568], eax
  mov edx, [tasState+5D0]
  mov [tasPlayCycleSeqLog+eax], dl
  mov [tasState+56C], esi
  movzx edx, byte ptr [tasInputLog+eax]
  mov [tasState+570], edx
  // Snapshot DI buffer state seen at Cycle entry during PLAY.
  // Bit layout matches tasInputLog (L,R,U,D,JUMP,SHIFT).
  xor edx, edx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_play_di_store
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_play_di_store
  mov ecx, [ecx+30]
  test ecx, ecx
  je tr_play_di_store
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
  cmp byte ptr [ecx+27], 0
  je @f
  or dl, 10
@@:
  cmp byte ptr [ecx+24], 0
  je @f
  or dl, 20
@@:
tr_play_di_store:
  lea ecx, [tasPlayDiLog]
  mov [ecx+eax], dl

  // Snapshot effective control state seen by physics during PLAY.
  // Bit layout matches tasInputLog (L,R,U,D,JUMP,SHIFT), sourced from
  // internal per-key bytes maintained by the input layer.
  xor edx, edx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_play_eff_store
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_play_eff_store
  cmp byte ptr [ecx+455], 0
  je @f
  or dl, 01
@@:
  cmp byte ptr [ecx+457], 0
  je @f
  or dl, 02
@@:
  cmp byte ptr [ecx+456], 0
  je @f
  or dl, 04
@@:
  cmp byte ptr [ecx+458], 0
  je @f
  or dl, 08
@@:
  cmp byte ptr [ecx+441], 0
  je @f
  or dl, 10
@@:
  cmp byte ptr [ecx+440], 0
  je @f
  or dl, 20
@@:
tr_play_eff_store:
  lea ecx, [tasPlayEffLog]
  mov [ecx+eax], dl

  // Snapshot action-state dword table (L,R,U,D,JUMP,SHIFT) at Cycle entry.
  xor edx, edx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_play_act_store
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_play_act_store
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
tr_play_act_store:
  lea ecx, [tasPlayActLog]
  mov [ecx+eax], dl

  // Capture once per index (dedup already enforced above).
  mov [tasPlayFrameLog+eax*4], ebx    // replay frame at PLAY tick for this index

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
  // Diagnostic: source value seen by Cave 2 at playback injection point.
  mov ecx, [tasState+5C]
  mov [tasState+574], ecx

  // Position lock is now handled by Cave 4 (post-physics hook at SG+0x84B7B).
  // Cave 4 fires AFTER the physics position update, so the override sticks.
  // inject_mode=7: hardware HID playback via Pico — no injection from cave,
  // CE Lua + Pico handle all key input. Just capture coords and advance frame.
  cmp dword ptr [tasState+30], 7
  je tr_done

  // Source2 ordered-event playback lives in Cave 2 even when inject_mode=8.
  // Route it before generic mode-8 mask posting so recorded event order is kept.
  cmp dword ptr [tasState+5C], 2
  jne @f
  cmp dword ptr [tasState+30], #12
  jne tr_play_event_mode
  cmp dword ptr [tasState+5B4], 0
  je @f
  call tr_play_event_applymask_state
@@:
  // Mode-12 wrapper-replay dedup: skip if this replay frame was already handled
  // by the wrapper hook at Supreme.exe+0x55980. Only applies to inject_mode=12.
  cmp dword ptr [tasState+30], #12
  jne tr_mode12_dedup_skip
  mov eax, [tasState+34]
  cmp eax, [tasState+5E4]
  je tr_done
tr_mode12_dedup_skip:
  // Mode-6 bufwrite injection: Cave 3 pre-pump is unreachable (game skips
  // Handle_OS_Messages at +497B), so mode-6 buffer+handler injection must
  // happen here in Cave 2. Route to tr_play_m6_bufwrite which writes DI
  // buffer + action_state every frame and calls fullwm on transitions.
  cmp dword ptr [tasState+30], 6
  jne tr_mode6_route_skip
  mov edi, [tasState+18]              // prev_mask
  mov [tasState+18], esi              // update prev_mask = desired
  xor edi, esi                        // edi = changed bits (transitions)
  mov [tasState+630], edi             // DIAG: last EDI value after XOR
  test edi, edi
  jz @f
  inc dword ptr [tasState+544]        // diag: transition frames (mode-6 early route)
@@:
  inc dword ptr [tasState+540]        // diag: play injection frames
  jmp tr_play_m6_bufwrite
tr_mode6_route_skip:
  mov edx, [tasState+568]             // current playback index
  mov ecx, [tasState+68]
  cmp ecx, [tasState+64]
  jae tr_done
  mov edi, ecx
  shl edi, 4
  lea edi, [tasState+edi+A000]
  movzx esi, word ptr [edi]           // next raw event offset
  cmp esi, edx
  jbe tr_play_mode12_fallback         // current/late event: rescue via Cave 2
  lea ebx, [edx+1]                    // next playback index (next replay frame)
  cmp esi, ebx
  ja tr_done
  cmp dword ptr [tasState+10], 0
  je tr_done
  cmp dword ptr [tasState+14], 0
  je tr_done
  inc eax                             // target replay frame for queued carrier(s)
  cmp eax, [tasState+604]
  je tr_done
  mov [tasState+604], eax
  xor esi, esi
  mov edi, [tasState+68]
tr_play_mode12_queue_scan:
  cmp edi, [tasState+64]
  jae tr_play_mode12_queue_scan_done
  mov ecx, edi
  shl ecx, 4
  lea eax, [tasState+ecx+A000]
  movzx ecx, word ptr [eax]
  cmp ecx, ebx
  ja tr_play_mode12_queue_scan_done
  movzx ecx, byte ptr [tasRecEventLoopSeqLog+edi]
  cmp ecx, esi
  jbe @f
  mov esi, ecx
@@:
  inc edi
  jmp tr_play_mode12_queue_scan
tr_play_mode12_queue_scan_done:
  inc esi                             // loop ordinal N needs N+1 wrapper calls
  mov [tasState+608], esi
tr_play_mode12_queue_post_loop:
  push 0                              // lParam
  push 0                              // wParam
  push 0                              // WM_NULL
  push dword ptr [tasState+10]        // hWnd
  call dword ptr [tasState+14]        // PostMessageA
  inc dword ptr [tasState+600]
  dec esi
  jnz tr_play_mode12_queue_post_loop
  jmp tr_done
tr_play_mode12_fallback:
  movzx ecx, byte ptr [tasRecEventLoopSeqLog+ecx]
  mov [tasState+5E8], ecx
  jmp tr_play_event_mode
@@:

  // inject_mode=8: generic mask-transition PostMessage from Cave 2.
  // Source2 handles mode 8 internally in tr_play_event_mode.
  cmp dword ptr [tasState+30], 8
  je tr_play_apply_postmsg

  // Cave 2 handles all playback injection at Supreme::Cycle entry.
  // Direct handlers (+3940/+3980) are blocked during playback by Cave 1C,
  // so the key buffer won't be overwritten between injection and physics read.

  // Pre-pump PostMessage playback path:
  // Cave 3 pre-pump handles WM injection (recording/parity path).
  cmp dword ptr [tasState+5C], 5
  je tr_done
  // Source4 pre-pump mask/fullwm path is also handled by Cave 3.
  cmp dword ptr [tasState+5C], 4
  je tr_done
  // Source9 pre-pump ordered-event path is handled by Cave 3.
  // Optional parity assist: still apply per-tick mask state in Cave 2 so
  // hold strength (DI/eff/action) matches recorded timeline each tick.
  cmp dword ptr [tasState+5C], 9
  jne @f
  cmp dword ptr [tasState+5B4], 0
  je tr_done
  call tr_play_event_applymask_state
  jmp tr_done
@@:

  // Source3 is handled in pre-pump (Cave 3) for phase alignment experiments.
  cmp dword ptr [tasState+5C], 3
  je tr_done

  // (disabled: mode-6 strength parity tweak caused infinite hold feedback loop
  //  — released L/R bits fed back into prev mask, never actually releasing)

  // changed bits = prev ^ current.
  // source=1 strict mode: derive prev directly from recorded log [index-1]
  // to eliminate runtime prev-mask state drift.
  cmp dword ptr [tasState+5C], 1
  jne tr_play_changed_runtime
  xor edi, edi
  test eax, eax
  jz @f
  mov ecx, eax
  dec ecx
  movzx edi, byte ptr [tasInputLog+ecx]
@@:
  and edi, 3F
  mov [tasState+18], esi
  mov [tasState+578], esi
  xor edi, esi
  jmp tr_play_changed_done
tr_play_changed_runtime:
  mov edx, [tasState+578]
  cmp [tasState+18], edx
  je @f
  inc dword ptr [tasState+57C]
@@:
  mov [tasState+578], esi
  mov edi, [tasState+18]
  mov [tasState+18], esi
  xor edi, esi
tr_play_changed_done:
  // DIAG: track every frame through this code path
  inc dword ptr [tasState+540]        // diag: play injection frames counter (+0x540)
  test edi, edi
  jz @f
  inc dword ptr [tasState+544]        // diag: frames where EDI!=0 (transitions, +0x544)
  inc dword ptr [tasState+558]        // diag: nonzero transition frames before mode routing
@@:

  // inject_mode=6: deterministic per-tick playback (bufwrite + action_state).
  // Do NOT use +1830 transition path here; that introduces a one-tick lag.
  cmp dword ptr [tasState+30], 6
  jne @f
  jmp tr_play_apply_bufwrite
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
  inc dword ptr [tasState+564]            // diag: fullwm route requested but msgcap null
  jmp tr_play_apply_direct
@@:
  inc dword ptr [tasState+55C]            // diag: fullwm route selected in tr_play_mode
  mov dword ptr [tasState+80], 1
  jmp tr_play_apply_fullwm

tr_play_event_mode:
  cmp dword ptr [tasState+5B4], 0
  je tr_play_event_loop
  call tr_play_event_applymask_state
tr_play_event_loop:
  // Reload canonical playback index for this loop iteration.
  // +1830/+3940/+3980 calls can clobber EAX, so never carry EAX across
  // event-loop iterations for offset timing compares.
  mov eax, [tasState+568]
  mov ecx, [tasState+68]            // play_event_pos
  cmp ecx, [tasState+64]            // rec_event_count
  jae tr_done
  shl ecx, 4                        // *16 bytes/event
  mov edx, ecx
  add edx, tasState
  add edx, A000
  mov dword ptr [tasState+59C], 0
  mov dword ptr [tasState+5D4], 0   // source2 loop-local dispatched flag
  // Preserve event sub-frame phase: only dispatch after Cave2 entry sequence
  // reaches the cycleSeq captured during REC for this replay frame.
  movzx ecx, word ptr [edx+4]       // event.cycleSeq
  cmp dword ptr [tasState+5D0], ecx
  jb tr_done

  movzx ecx, word ptr [edx]         // event.frameOffset
  mov edi, ecx
  // Deterministic sequence-time mapping:
  // source2 event stream can contain same-offset ordered events (seq=0,1,...).
  // Applying +seq to effective dispatch offset removes dependency on Cave2
  // re-entry frequency for equal-offset ordering.
  cmp dword ptr [tasState+5A4], 0
  je @f
  movzx ecx, word ptr [edx+2]       // event.seq
  add edi, ecx
@@:
  // Per-direction/per-edge event delay controls (source2):
  // dispatch when current_index >= event_offset + configured_delay.
  movzx ecx, byte ptr [edx+8]       // bit
  movzx esi, byte ptr [edx+9]       // isDown
  test ecx, 01
  jz @f
  test esi, esi
  jz tr_play_event_lup_delay
  cmp dword ptr [tasState+590], 0
  je tr_play_event_ldown_cfg
  mov ecx, [tasState+594]
  xor ecx, 1
  mov [tasState+594], ecx
  test ecx, ecx
  jz tr_play_event_ldown_cfg
  inc edi                            // half-tick approximation: delay every other L-down by +1
tr_play_event_ldown_cfg:
  add edi, [tasState+580]           // LEFT down
  jmp tr_play_event_delay_done
tr_play_event_lup_delay:
  add edi, [tasState+584]           // LEFT up
  jmp tr_play_event_delay_done
@@:
  test ecx, 02
  jz tr_play_event_delay_done
  test esi, esi
  jz tr_play_event_rup_delay
  add edi, [tasState+588]           // RIGHT down
  jmp tr_play_event_delay_done
tr_play_event_rup_delay:
  add edi, [tasState+58C]           // RIGHT up
tr_play_event_delay_done:
  cmp dword ptr [tasState+5B8], 0
  je @f
  mov ecx, [tasState+5BC]
  xor ecx, 1
  mov [tasState+5BC], ecx
  test ecx, ecx
  jz @f
  inc edi
@@:
  // Duplicate-edge heuristic:
  // If current event is key-up and previous recorded event is same offset + same bit
  // key-down, delay this up by +1 tick to preserve down->up ordering effects.
  cmp dword ptr [tasState+5A0], 0
  je tr_play_event_dup_up_done
  movzx ecx, byte ptr [edx+9]       // current isDown
  test ecx, ecx
  jne tr_play_event_dup_up_done      // only apply to key-up events
  mov ecx, [tasState+68]             // play_event_pos
  test ecx, ecx
  jz tr_play_event_dup_up_done       // no previous event
  dec ecx
tr_play_event_dup_up_prevcalc:
  mov ebx, ecx
  shl ebx, 4                         // *16
  add ebx, tasState
  add ebx, A000
  movzx ecx, word ptr [ebx]          // prev offset
  movzx esi, word ptr [edx]          // cur offset
  cmp ecx, esi
  jne tr_play_event_dup_up_done
  movzx ecx, byte ptr [ebx+8]        // prev bit
  movzx esi, byte ptr [edx+8]        // cur bit
  cmp ecx, esi
  jne tr_play_event_dup_up_done
  cmp byte ptr [ebx+9], 1            // prev isDown must be key-down
  jne tr_play_event_dup_up_done
  inc edi
tr_play_event_dup_up_done:
  cmp edi, eax                      // delayed event offset vs current playback offset
  ja tr_done
  jb tr_play_event_late
  cmp dword ptr [tasState+598], 1
  jne @f
  mov dword ptr [tasState+59C], 1   // equal-offset event: dispatch one this entry
@@:
  jmp tr_play_event_have_offset
tr_play_event_late:
  // Catch-up policy: never drop ordered events. Dispatch late events in-order
  // so release edges are preserved instead of being permanently missed.
  inc dword ptr [tasState+78]
tr_play_event_have_offset:
  cmp dword ptr [tasState+5AC], 0
  je tr_play_event_msg_kind
  // Invariance guard: ignore redundant repeats that don't change state.
  // This removes sensitivity to WM autorepeat phase jitter:
  // - key-down while bit already set
  // - key-up while bit already clear
  mov ecx, [tasState+5A8]
  movzx esi, byte ptr [edx+8]         // event bit
  movzx ebx, byte ptr [edx+9]         // isDown
  test ebx, ebx
  jz @f
  test ecx, esi
  jnz tr_play_event_skip_dispatch
  jmp tr_play_event_msg_kind
@@:
  test ecx, esi
  jz tr_play_event_skip_dispatch

tr_play_event_msg_kind:

  // msgKind -> uMsg
  movzx ebx, byte ptr [edx+B]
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
  cmp dword ptr [tasState+30], 8
  je tr_play_event_postmsg
  cmp dword ptr [tasState+30], #10
  je tr_play_event_sendmsg
  cmp dword ptr [tasState+30], #11
  je tr_play_event_wrapmsg
  cmp dword ptr [tasState+30], #12
  je tr_play_event_wrapmsg
  cmp dword ptr [tasState+5B0], 0
  jne tr_play_event_direct
  mov ecx, [tasMsgCap]
  test ecx, ecx
  je tr_play_event_msgcap_null
  mov ecx, [tasMsgCap]
  cmp dword ptr [tasState+5D8], 0
  je tr_play_event_push_live_args
  mov eax, [tasState+68]
  push dword ptr [tasRecEventArg14Log+eax*4]
  push dword ptr [tasRecEventArg10Log+eax*4]
  jmp tr_play_event_push_args_done
tr_play_event_push_live_args:
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
tr_play_event_push_args_done:
  push dword ptr [edx+C]            // lParam
  movzx esi, byte ptr [edx+A]       // vk
  push esi
  push ebx                          // uMsg
  mov dword ptr [tasState+5D4], 1
  call HMG_Cetsup_Win32.dll+1830
  mov edx, [tasState+7C]            // restore EDX
  jmp tr_play_event_update_mask
tr_play_event_postmsg:
  cmp dword ptr [tasState+14], 0
  je tr_play_event_direct
  cmp dword ptr [tasState+10], 0
  je tr_play_event_direct
  push dword ptr [edx+C]            // lParam
  movzx esi, byte ptr [edx+A]       // vk
  push esi                          // wParam
  push ebx                          // uMsg
  push dword ptr [tasState+10]      // hWnd
  mov dword ptr [tasState+5D4], 1
  call dword ptr [tasState+14]      // PostMessageA
  inc dword ptr [tasState+504]
  // Post-PostMessage pump: process the just-posted event through WndProc
  // before Cycle physics runs. Same pump logic as the mask-based path.
  cmp dword ptr [tasState+5F0], 0
  je tr_play_ev_pm_pump_skip
  cmp dword ptr [tasState+5F8], 0
  je tr_play_ev_pm_pump_skip
  sub esp, 1C                        // MSG struct (28 bytes)
  mov edi, esp
tr_play_ev_pm_pump_loop:
  push 1                             // PM_REMOVE
  push 109                           // wMsgFilterMax
  push 100                           // wMsgFilterMin (WM_KEYDOWN)
  push dword ptr [tasState+10]       // hWnd
  push edi                           // lpMsg
  call dword ptr [tasState+5F0]      // PeekMessageA
  test eax, eax
  jz tr_play_ev_pm_pump_done
  inc dword ptr [tasState+5FC]       // diag: pump iterations
  push edi
  call dword ptr [tasState+5F4]      // TranslateMessage
  push edi
  call dword ptr [tasState+5F8]      // DispatchMessageA
  jmp tr_play_ev_pm_pump_loop
tr_play_ev_pm_pump_done:
  add esp, 1C                        // free MSG struct
tr_play_ev_pm_pump_skip:
  mov edx, [tasState+7C]            // restore EDX
  jmp tr_play_event_update_mask
tr_play_event_sendmsg:
  cmp dword ptr [tasState+518], 0
  je tr_play_event_direct
  cmp dword ptr [tasState+10], 0
  je tr_play_event_direct
  cmp dword ptr [tasState+5B4], 0
  je @f
  // Sync WM path: pre-apply recorded mask/rec-state so SendMessageA sees
  // the same held-key state that REC-side WndProc observed on repeat edges.
  call tr_play_event_applymask_state
@@:
  push dword ptr [edx+C]            // lParam
  movzx esi, byte ptr [edx+A]       // vk
  push esi                          // wParam
  push ebx                          // uMsg
  push dword ptr [tasState+10]      // hWnd
  mov dword ptr [tasState+5D4], 1
  call dword ptr [tasState+518]     // SendMessageA
  inc dword ptr [tasState+504]
  mov edx, [tasState+7C]            // restore EDX
  jmp tr_play_event_update_mask
tr_play_event_wrapmsg:
  mov ecx, [tasMsgCap]
  test ecx, ecx
  je tr_play_event_msgcap_null
  cmp dword ptr [tasState+5B4], 0
  je @f
  // Wrapper path still benefits from pre-applying recorded held-key state
  // before dispatching repeat-heavy clusters.
  call tr_play_event_applymask_state
@@:
  mov eax, [tasState+10]            // hWnd
  mov [tasWrapCallScratch], eax
  mov [tasWrapCallScratch+4], ebx   // uMsg
  movzx eax, byte ptr [edx+A]       // vk
  mov [tasWrapCallScratch+8], eax
  mov eax, [edx+C]                  // lParam
  mov [tasWrapCallScratch+C], eax
  cmp dword ptr [tasState+5D8], 0
  je tr_play_event_wrapmsg_live_args
  mov eax, [tasState+68]
  push dword ptr [tasRecEventArg14Log+eax*4]
  push dword ptr [tasRecEventArg10Log+eax*4]
  jmp tr_play_event_wrapmsg_call
tr_play_event_wrapmsg_live_args:
  lea ecx, [tasWrapCallScratch+10]
  call HMG_Kernel.dll+3900          // Housemarque::Kernel::Time::Current
  mov edx, [eax+4]
  mov eax, [eax]
  push edx
  push eax
tr_play_event_wrapmsg_call:
  mov edx, tasWrapCallScratch
  mov ecx, [tasMsgCap]
  mov dword ptr [tasState+5D4], 1
  call HMG_Cetsup_Win32.dll+1B40
  mov edx, [tasState+7C]            // restore EDX
  jmp tr_play_event_update_mask
tr_play_event_msgcap_null:
  // Source2 fullwm path could not use +1830 context; track direct fallback.
  inc dword ptr [tasState+564]
  jmp tr_play_event_direct

tr_play_event_direct:
  // Fallback if full WinMsg context is unavailable.
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_play_event_direct_restore
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_play_event_direct_restore
  push dword ptr [edx+C]            // lParam
  mov esi, [edx+C]
  shr esi, 10
  and esi, 0FF
  push esi                          // scan
  movzx esi, byte ptr [edx+A]
  push esi                          // vk
  cmp ebx, 100
  je tr_play_event_call_down
  cmp ebx, 104
  je tr_play_event_call_down
  mov dword ptr [tasState+5D4], 1
  call HMG_Cetsup_Win32.dll+3980
  mov edx, [tasState+7C]            // restore EDX
  jmp tr_play_event_update_mask
tr_play_event_call_down:
  mov dword ptr [tasState+5D4], 1
  call HMG_Cetsup_Win32.dll+3940
  mov edx, [tasState+7C]            // restore EDX
  jmp tr_play_event_update_mask
tr_play_event_direct_restore:
  mov edx, [tasState+7C]            // restore EDX (no call made)

tr_play_event_update_mask:
  // Source2 event path must drop cave2_injecting immediately after the
  // synthetic dispatch call returns. Leaving +0x80 set allows external WM
  // traffic through Cave 1B/1C and adds nondeterministic playback noise.
  mov dword ptr [tasState+80], 0
  mov ecx, [tasState+5A8]
  movzx esi, byte ptr [edx+8]       // bit mask
  cmp byte ptr [edx+9], 0           // isDown
  je tr_play_event_mask_up
  or ecx, esi
  jmp @f
tr_play_event_mask_up:
  not esi
  and ecx, esi
@@:
  mov [tasState+5A8], ecx
  mov [tasState+18], ecx
  mov [tasState+578], ecx
tr_play_event_skip_dispatch:
  // Per-event dispatch telemetry for source2 diagnostics.
  // Logs by event index (play_event_pos) before incrementing to next event.
  mov ecx, [tasState+68]
  mov eax, [tasState+568]
  mov [tasPlayEventOffLog+ecx*2], ax
  mov edx, [tasState+34]
  mov [tasPlayEventFrameLog+ecx*4], edx
  mov dl, [tasState+5D0]
  mov [tasPlayEventCycleLog+ecx], dl
  mov dl, byte ptr [tasState+5E8]
  mov [tasPlayEventLoopSeqLog+ecx], dl
  mov dl, [tasState+5C]
  mov [tasPlayEventSrcLog+ecx], dl
  mov dl, [tasState+30]
  mov [tasPlayEventModeLog+ecx], dl
  mov dl, [tasState+5D4]
  mov [tasPlayEventDispLog+ecx], dl
  inc dword ptr [tasState+68]
  cmp dword ptr [tasState+5B4], 0
  je @f
  call tr_play_event_applymask_state
@@:
  cmp dword ptr [tasState+59C], 0
  jne tr_done
  jmp tr_play_event_loop

tr_play_event_miss:
  inc dword ptr [tasState+78]
  inc dword ptr [tasState+68]
  jmp tr_play_event_loop

tr_play_event_applymask_state:
  // Optional deterministic strength path:
  // apply recorded mask state each tick from tasInputLog[index].
  // If play_ev_apply_rec_state=1, override DI/eff/action writes from
  // tasRecDiLog/tasRecEffLog/tasRecActLog to remove WM-repeat hold jitter.
  // NOTE: do NOT trust EAX here; source2 dispatch calls may clobber it.
  // Always use canonical playback index from tasState+568.
  pushad
  mov ebp, [tasState+568]
  test ebp, ebp
  js tr_play_event_applymask_ret
  cmp ebp, [tasState+08]
  jae tr_play_event_applymask_ret
  movzx esi, byte ptr [tasInputLog+ebp]
  and esi, 3F
  mov [tasState+18], esi
  mov [tasState+578], esi
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_play_event_applymask_ret
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_play_event_applymask_ret
  mov ebx, esi
  mov edi, esi
  mov eax, esi
  cmp dword ptr [tasState+5C0], 0
  je tr_play_event_applymask_bits_ready
  movzx ebx, byte ptr [tasRecDiLog+ebp]
  and ebx, 3F
  movzx edi, byte ptr [tasRecEffLog+ebp]
  and edi, 3F
  movzx eax, byte ptr [tasRecActLog+ebp]
  and eax, 3F
tr_play_event_applymask_bits_ready:
  mov edx, [ecx+30]
  test edx, edx
  je @f
  test ebx, 01
  jz @f
  mov byte ptr [edx+3A], 80
  jmp @f
@@:
  test edx, edx
  je @f
  test ebx, 01
  jnz @f
  mov byte ptr [edx+3A], 00
@@:
  test edx, edx
  je @f
  test ebx, 02
  jz @f
  mov byte ptr [edx+3B], 80
  jmp @f
@@:
  test edx, edx
  je @f
  test ebx, 02
  jnz @f
  mov byte ptr [edx+3B], 00
@@:
  // DI-only mode: skip action-state and effective-byte writes.
  // This lets WM event handlers (+3940/+3980) manage those fields
  // while still providing DI keyboard buffer state for strength parity.
  cmp dword ptr [tasState+5EC], 0
  jne tr_play_event_applymask_ret
  test eax, 01
  jz @f
  mov dword ptr [ecx+C4], 1
  jmp @f
@@:
  mov dword ptr [ecx+C4], 0
@@:
  test eax, 02
  jz @f
  mov dword ptr [ecx+CC], 1
  jmp @f
@@:
  mov dword ptr [ecx+CC], 0
@@:
  test eax, 04
  jz @f
  mov dword ptr [ecx+C8], 1
  jmp @f
@@:
  mov dword ptr [ecx+C8], 0
@@:
  test eax, 08
  jz @f
  mov dword ptr [ecx+D0], 1
  jmp @f
@@:
  mov dword ptr [ecx+D0], 0
@@:
  test eax, 10
  jz @f
  mov dword ptr [ecx+74], 1
  jmp @f
@@:
  mov dword ptr [ecx+74], 0
@@:
  test eax, 20
  jz @f
  mov dword ptr [ecx+70], 1
  jmp @f
@@:
  mov dword ptr [ecx+70], 0
@@:
  test edi, 01
  jz @f
  mov byte ptr [ecx+455], 1
  jmp @f
@@:
  mov byte ptr [ecx+455], 0
@@:
  test edi, 02
  jz @f
  mov byte ptr [ecx+457], 1
  jmp @f
@@:
  mov byte ptr [ecx+457], 0
@@:
  test edi, 04
  jz @f
  mov byte ptr [ecx+456], 1
  jmp @f
@@:
  mov byte ptr [ecx+456], 0
@@:
  test edi, 08
  jz @f
  mov byte ptr [ecx+458], 1
  jmp @f
@@:
  mov byte ptr [ecx+458], 0
@@:
  test edi, 10
  jz @f
  mov byte ptr [ecx+441], 1
  jmp @f
@@:
  mov byte ptr [ecx+441], 0
@@:
  test edi, 20
  jz @f
  mov byte ptr [ecx+440], 1
  jmp @f
@@:
  mov byte ptr [ecx+440], 0
@@:
  // Optional raw-strength override for steering keys:
  // when enabled, replay exact recorded LEFT/RIGHT DI bytes, effective bytes,
  // and action-state dwords instead of collapsed 0/1 bit writes.
  cmp dword ptr [tasState+5C8], 0
  je @f
  cmp dword ptr [tasState+5C0], 0
  je @f
  mov edx, [ecx+30]
  test edx, edx
  je @f
  mov bl, [tasRecDiRawLRLog+ebp*2]
  mov [edx+3A], bl
  mov bl, [tasRecDiRawLRLog+ebp*2+1]
  mov [edx+3B], bl
  mov bl, [tasRecEffRawLRLog+ebp*2]
  mov [ecx+455], bl
  mov bl, [tasRecEffRawLRLog+ebp*2+1]
  mov [ecx+457], bl
  mov edx, [tasRecActRawLRLog+ebp*8]
  mov [ecx+C4], edx
  mov edx, [tasRecActRawLRLog+ebp*8+4]
  mov [ecx+CC], edx
@@:
  cmp dword ptr [tasState+5C4], 0
  je tr_play_event_applymask_ret
  mov edx, [ecx+18]
  test edx, edx
  je tr_play_event_applymask_ret
  mov ebx, [tasRecCtl15CLog+ebp*4]
  mov [edx+15C], ebx
  mov bl, [tasRecCtl160Log+ebp]
  mov [edx+160], bl
  mov bl, [tasRecCtl174Log+ebp]
  mov [edx+174], bl
tr_play_event_applymask_ret:
  popad
  ret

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
  mov byte ptr [ecx+3A], 80
  jmp tr_pbw_left_done
tr_pbw_left0:
  mov byte ptr [ecx+3A], 0
tr_pbw_left_done:
  // RIGHT (bit 1) → buffer +0x3B
  test esi, 2
  jz tr_pbw_right0
  mov byte ptr [ecx+3B], 80
  jmp tr_pbw_right_done
tr_pbw_right0:
  mov byte ptr [ecx+3B], 0
tr_pbw_right_done:
  // UP (bit 2) → buffer +0x38
  test esi, 4
  jz tr_pbw_up0
  mov byte ptr [ecx+38], 80
  jmp tr_pbw_up_done
tr_pbw_up0:
  mov byte ptr [ecx+38], 0
tr_pbw_up_done:
  // DOWN (bit 3) → buffer +0x39
  test esi, 8
  jz tr_pbw_down0
  mov byte ptr [ecx+39], 80
  jmp tr_pbw_down_done
tr_pbw_down0:
  mov byte ptr [ecx+39], 0
tr_pbw_down_done:
  // JUMP (bit 4) → buffer +0x27 (LCTRL) and +0x28 (CTRL)
  test esi, 10
  jz tr_pbw_jump0
  mov byte ptr [ecx+27], 80
  mov byte ptr [ecx+28], 80
  jmp tr_pbw_jump_done
tr_pbw_jump0:
  mov byte ptr [ecx+27], 0
  mov byte ptr [ecx+28], 0
tr_pbw_jump_done:
  // SHIFT (bit 5) → buffer +0x24 (SHIFT) and +0x25 (LSHIFT)
  test esi, 20
  jz tr_pbw_shift0
  mov byte ptr [ecx+24], 80
  mov byte ptr [ecx+25], 80
  jmp tr_pbw_shift_done
tr_pbw_shift0:
  mov byte ptr [ecx+24], 0
  mov byte ptr [ecx+25], 0
tr_pbw_shift_done:
tr_pbw_done:
  pop ecx
  // Mode 6 playback timing parity:
  // Keep direct handler calls out of Cave 2 (they happen too late at tick time),
  // but write action_state every frame alongside DI buffer state.
  // Per-frame transition handlers stay in Cave 3 pre-pump.
  cmp dword ptr [tasState+30], 6
  jne tr_pbw_mode6_skip
  // Always write action_state (every frame)
  push ecx
  mov ecx, [tasMsgCap+2C]
  test ecx, ecx
  jne tr_pbw_m6_ctx_from_msg
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_pbw_m6_as_done
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_pbw_m6_as_done
  jmp tr_pbw_m6_ctx_ready
tr_pbw_m6_ctx_from_msg:
  mov ecx, [ecx+04]
  test ecx, ecx
  je tr_pbw_m6_as_done
tr_pbw_m6_ctx_ready:
  // LEFT
  test esi, 1
  jz tr_pbw_a_left0
  mov byte ptr [ecx+455], 1
  jmp tr_pbw_a_left_done
tr_pbw_a_left0:
  mov byte ptr [ecx+455], 0
tr_pbw_a_left_done:
  // RIGHT
  test esi, 2
  jz tr_pbw_a_right0
  mov byte ptr [ecx+457], 1
  jmp tr_pbw_a_right_done
tr_pbw_a_right0:
  mov byte ptr [ecx+457], 0
tr_pbw_a_right_done:
  // UP
  test esi, 4
  jz tr_pbw_a_up0
  mov byte ptr [ecx+456], 1
  jmp tr_pbw_a_up_done
tr_pbw_a_up0:
  mov byte ptr [ecx+456], 0
tr_pbw_a_up_done:
  // DOWN
  test esi, 8
  jz tr_pbw_a_down0
  mov byte ptr [ecx+458], 1
  jmp tr_pbw_a_down_done
tr_pbw_a_down0:
  mov byte ptr [ecx+458], 0
tr_pbw_a_down_done:
  // JUMP (CTRL)
  test esi, 10
  jz tr_pbw_a_jump0
  mov byte ptr [ecx+441], 1
  jmp tr_pbw_a_jump_done
tr_pbw_a_jump0:
  mov byte ptr [ecx+441], 0
tr_pbw_a_jump_done:
  // SHIFT
  test esi, 20
  jz tr_pbw_a_shift0
  mov byte ptr [ecx+440], 1
  jmp tr_pbw_a_shift_done
tr_pbw_a_shift0:
  mov byte ptr [ecx+440], 0
tr_pbw_a_shift_done:
tr_pbw_m6_as_done:
  // Snapshot FINAL DI buffer state after mode-6 injection.
  push ebx
  xor edx, edx
  mov ebx, [Supreme_Game.dll+1D5450]
  test ebx, ebx
  je tr_pbw_m6_di_store
  mov ebx, [ebx+530]
  test ebx, ebx
  je tr_pbw_m6_di_store
  mov ebx, [ebx+30]
  test ebx, ebx
  je tr_pbw_m6_di_store
  cmp byte ptr [ebx+3A], 0
  je @f
  or dl, 01
@@:
  cmp byte ptr [ebx+3B], 0
  je @f
  or dl, 02
@@:
  cmp byte ptr [ebx+38], 0
  je @f
  or dl, 04
@@:
  cmp byte ptr [ebx+39], 0
  je @f
  or dl, 08
@@:
  cmp byte ptr [ebx+27], 0
  je @f
  or dl, 10
@@:
  cmp byte ptr [ebx+24], 0
  je @f
  or dl, 20
@@:
tr_pbw_m6_di_store:
  lea ebx, [tasPlayDiLog]
  mov [ebx+eax], dl
  pop ebx
  pop ecx
  jmp tr_pbw_m6_post
tr_pbw_m6_post:
  test edi, edi
  jz tr_done
  // +5B0: 0=fullwm(+1830), 1=direct(+3940/+3980), 2=BB3B10 observer direct
  cmp dword ptr [tasState+5B0], 2
  je tr_play_apply_bb3b10            // force_direct=2: call BB3B10 directly
  cmp dword ptr [tasState+5B0], 0
  jne tr_pbw_mode6_skip             // force_direct=1: old direct +3940/+3980 path
  mov eax, [tasMsgCap]
  test eax, eax
  jz tr_done
  mov dword ptr [tasState+80], 1
  jmp tr_play_apply_fullwm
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
  inc dword ptr [tasState+560]             // diag: entered tr_play_apply_fullwm body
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
  // Resolve keyboard object: prefer tasMsgCap context, fallback to SG root.
  mov ebx, [tasMsgCap+2C]
  test ebx, ebx
  jne tr_play_direct_ctx_from_msg
  mov ebx, [Supreme_Game.dll+1D5450]
  test ebx, ebx
  je tr_play_direct_done
  mov ebx, [ebx+530]
  test ebx, ebx
  je tr_play_direct_done
  jmp tr_play_direct_ctx_ready
tr_play_direct_ctx_from_msg:
  mov ebx, [ebx+04]
  test ebx, ebx
  je tr_play_direct_done
tr_play_direct_ctx_ready:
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

// ------------------------------------------------------------------
// force_direct=2: Call BB3B10 observer directly, bypassing +3940/+3980.
// During REC, Pico HID keys go through +1830 → +3940 → BB3B10. Cave 1C
// blocks +3940 during PLAY, so no BB3B10 fires. This path calls BB3B10
// directly from Cave 2 on PLAY transitions to restore observer parity.
//
// BB3B10 signature: thiscall(ecx=keyboard+0x18, keyIndex, pressed, arg4, arg5)
//   ret 0010 (4 dword args, callee-cleaned)
//   keyboard = [SG+1D5450]+530
//   keyIndex: LEFT=58, RIGHT=59, UP=56, DOWN=57, JUMP=39(0x27), SHIFT=36
//   pressed: 1=down, 0=up
//   arg4: varying (from +1830 param4) — using 0 as dummy
//   arg5: constant 0x588
// ------------------------------------------------------------------
tr_play_apply_bb3b10:
  push ebx
  mov ebx, [Supreme_Game.dll+1D5450]
  test ebx, ebx
  je tr_bb3b10_done
  mov ebx, [ebx+530]
  test ebx, ebx
  je tr_bb3b10_done
  // LEFT (bit 0, keyIndex=58=0x3A)
  test edi, 1
  jz tr_bb3b10_skip_left
  inc dword ptr [tasState+644]
  push 588                            // arg5 = 0x588
  push 0                              // arg4 = dummy
  test esi, 1
  jz @f
  push 1                              // pressed = 1 (keyDown)
  jmp tr_bb3b10_left_call
@@:
  push 0                              // pressed = 0 (keyUp)
tr_bb3b10_left_call:
  push 3A                             // keyIndex = 58 (LEFT)
  lea ecx, [ebx+18]                   // this = keyboard+0x18
  call HMG_Cetsup_Win32.dll+3B10      // BB3B10
tr_bb3b10_skip_left:
  // RIGHT (bit 1, keyIndex=59=0x3B)
  test edi, 2
  jz tr_bb3b10_skip_right
  inc dword ptr [tasState+644]
  push 588
  push 0
  test esi, 2
  jz @f
  push 1
  jmp tr_bb3b10_right_call
@@:
  push 0
tr_bb3b10_right_call:
  push 3B                             // keyIndex = 59 (RIGHT)
  lea ecx, [ebx+18]
  call HMG_Cetsup_Win32.dll+3B10
tr_bb3b10_skip_right:
  // UP (bit 2, keyIndex=56=0x38)
  test edi, 4
  jz tr_bb3b10_skip_up
  inc dword ptr [tasState+644]
  push 588
  push 0
  test esi, 4
  jz @f
  push 1
  jmp tr_bb3b10_up_call
@@:
  push 0
tr_bb3b10_up_call:
  push 38                             // keyIndex = 56 (UP)
  lea ecx, [ebx+18]
  call HMG_Cetsup_Win32.dll+3B10
tr_bb3b10_skip_up:
  // DOWN (bit 3, keyIndex=57=0x39)
  test edi, 8
  jz tr_bb3b10_skip_down
  inc dword ptr [tasState+644]
  push 588
  push 0
  test esi, 8
  jz @f
  push 1
  jmp tr_bb3b10_down_call
@@:
  push 0
tr_bb3b10_down_call:
  push 39                             // keyIndex = 57 (DOWN)
  lea ecx, [ebx+18]
  call HMG_Cetsup_Win32.dll+3B10
tr_bb3b10_skip_down:
  // JUMP (bit 4, keyIndex=39=0x27)
  test edi, 10
  jz tr_bb3b10_skip_jump
  inc dword ptr [tasState+644]
  push 588
  push 0
  test esi, 10
  jz @f
  push 1
  jmp tr_bb3b10_jump_call
@@:
  push 0
tr_bb3b10_jump_call:
  push 27                             // keyIndex = 0x27 (JUMP/CTRL)
  lea ecx, [ebx+18]
  call HMG_Cetsup_Win32.dll+3B10
tr_bb3b10_skip_jump:
  // SHIFT (bit 5, keyIndex=36=0x24)
  test edi, 20
  jz tr_bb3b10_skip_shift
  inc dword ptr [tasState+644]
  push 588
  push 0
  test esi, 20
  jz @f
  push 1
  jmp tr_bb3b10_shift_call
@@:
  push 0
tr_bb3b10_shift_call:
  push 24                             // keyIndex = 36 (SHIFT)
  lea ecx, [ebx+18]
  call HMG_Cetsup_Win32.dll+3B10
tr_bb3b10_skip_shift:
tr_bb3b10_done:
  pop ebx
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

  // -----------------------------------------------------------------------
  // POST-POSTMESSAGE PUMP: process the just-posted keyboard messages through
  // the full WndProc path BEFORE Cycle runs. In instant_play mode (-p),
  // PeekMessage only runs inside Scene::Render (AFTER Cycle), so without
  // this pump the PostMessage'd events would be 1 frame late.
  // Filter: WM_KEYDOWN(0x100) through 0x109, game hWnd only.
  // -----------------------------------------------------------------------
  cmp dword ptr [tasState+5F0], 0     // PeekMessageA available?
  je tr_done
  cmp dword ptr [tasState+5F8], 0     // DispatchMessageA available?
  je tr_done
  sub esp, 1C                          // MSG structure (28 bytes = 7 DWORDs)
  mov edi, esp
tr_pm_pump_loop:
  push 1                               // PM_REMOVE
  push 109                             // wMsgFilterMax
  push 100                             // wMsgFilterMin (WM_KEYDOWN)
  push dword ptr [tasState+10]         // hWnd
  push edi                             // lpMsg
  call dword ptr [tasState+5F0]        // PeekMessageA
  test eax, eax
  jz tr_pm_pump_done
  inc dword ptr [tasState+5FC]         // diag: pump iterations
  push edi
  call dword ptr [tasState+5F4]        // TranslateMessage
  push edi
  call dword ptr [tasState+5F8]        // DispatchMessageA
  jmp tr_pm_pump_loop
tr_pm_pump_done:
  add esp, 1C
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
  // Sample the game key buffer (populated by natural handler chain during REC).
  // Cave 1C no longer blocks during REC — Pico HID keys flow through +3940/+3980.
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
  //   - source 1 does NOT suppress (keeps native hardware control alive)
  cmp dword ptr [tasState+5C], 6
  je tr_rec_suppress
  cmp dword ptr [tasState+5C], 7
  je tr_rec_suppress_src7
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

  // ---- Record-time source-0 handling ----
  // For inject_mode=6, REC writes action_state and calls BB3B10 on transitions.
  // Cave 1C blocks external +3940/+3980; Cave 2 calls BB3B10 symmetrically with playback.
  // Mode 8 source 0 is pure observer (PostMessage goes through full WM chain).
  cmp dword ptr [tasState+5C], 0
  jne tr_rec_inject_legacy
  cmp dword ptr [tasState+30], 8
  je tr_rec_after_inject        // mode 8: pure observer
  cmp dword ptr [tasState+30], 6
  jne tr_rec_after_inject       // other modes with source 0: pure observer

  // Mode 6 source 0 REC: symmetric BB3B10 timing.
  // +3940/+3980 run naturally during REC (populate DI buffer + action_state).
  // Cave 1D at +3B10 BLOCKS BB3B10 observer during REC mode 6 (natural chain).
  // Cave 2 samples the buffer (done above), detects transitions, and calls
  // BB3B10 with cave2_injecting=1 — matching PLAY timing exactly.
  mov [tasState+84], edx          // diag: sampled mask used for recording
  jmp tr_rec_m6_sym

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
  jmp tr_rec_after_inject

// ------------------------------------------------------------------
// REC mode 6 symmetric BB3B10 path (v0x26031620)
// ------------------------------------------------------------------
// Makes REC and PLAY handler timing identical:
//   - Writes action_state every frame from sampled DI buffer mask
//   - Calls BB3B10 observer on transitions (changed keys only)
//   - Cave 1C blocks external +3940/+3980 during REC mode 6
//   - DI buffer still populated by Poll_Controllers (real Pico HID)
// Entry: EDX = sampled 6-bit mask (from buffer sampling above)
// ------------------------------------------------------------------
tr_rec_m6_sym:
  push esi
  push edi
  mov esi, edx                          // esi = desired mask (PLAY convention)
  mov edi, [tasState+18]                // edi = prev_mask
  mov [tasState+18], esi                // update prev_mask = desired
  xor edi, esi                          // edi = changed bits (transitions)
  test edi, edi
  jz @f
  inc dword ptr [tasState+544]          // diag: transition frames
@@:
  // Write action_state every frame (matching PLAY mode 6 behavior)
  push ecx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_rec_m6_as_done
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_rec_m6_as_done
  // LEFT
  test esi, 1
  jz tr_rec_m6_a_left0
  mov byte ptr [ecx+455], 1
  jmp tr_rec_m6_a_left_done
tr_rec_m6_a_left0:
  mov byte ptr [ecx+455], 0
tr_rec_m6_a_left_done:
  // RIGHT
  test esi, 2
  jz tr_rec_m6_a_right0
  mov byte ptr [ecx+457], 1
  jmp tr_rec_m6_a_right_done
tr_rec_m6_a_right0:
  mov byte ptr [ecx+457], 0
tr_rec_m6_a_right_done:
  // UP
  test esi, 4
  jz tr_rec_m6_a_up0
  mov byte ptr [ecx+456], 1
  jmp tr_rec_m6_a_up_done
tr_rec_m6_a_up0:
  mov byte ptr [ecx+456], 0
tr_rec_m6_a_up_done:
  // DOWN
  test esi, 8
  jz tr_rec_m6_a_down0
  mov byte ptr [ecx+458], 1
  jmp tr_rec_m6_a_down_done
tr_rec_m6_a_down0:
  mov byte ptr [ecx+458], 0
tr_rec_m6_a_down_done:
  // JUMP (CTRL)
  test esi, 10
  jz tr_rec_m6_a_jump0
  mov byte ptr [ecx+441], 1
  jmp tr_rec_m6_a_jump_done
tr_rec_m6_a_jump0:
  mov byte ptr [ecx+441], 0
tr_rec_m6_a_jump_done:
  // SHIFT
  test esi, 20
  jz tr_rec_m6_a_shift0
  mov byte ptr [ecx+440], 1
  jmp tr_rec_m6_a_shift_done
tr_rec_m6_a_shift0:
  mov byte ptr [ecx+440], 0
tr_rec_m6_a_shift_done:
tr_rec_m6_as_done:
  pop ecx

  // Call BB3B10 on transitions (matching PLAY force_direct=2 behavior)
  test edi, edi
  jz tr_rec_m6_bb3b10_done
  mov dword ptr [tasState+80], 1        // cave2_injecting = 1 (allow Cave 1C passthrough)
  push ebx
  mov ebx, [Supreme_Game.dll+1D5450]
  test ebx, ebx
  je tr_rec_m6_bb3b10_pop
  mov ebx, [ebx+530]
  test ebx, ebx
  je tr_rec_m6_bb3b10_pop
  // LEFT (bit 0, keyIndex=0x3A)
  test edi, 1
  jz tr_rec_m6_bb3b10_skip_left
  inc dword ptr [tasState+644]          // diag: BB3B10 calls
  push 588                              // arg5
  push 0                                // arg4
  test esi, 1
  jz @f
  push 1                                // pressed = 1
  jmp tr_rec_m6_bb3b10_left_call
@@:
  push 0                                // pressed = 0
tr_rec_m6_bb3b10_left_call:
  push 3A                               // keyIndex = LEFT
  lea ecx, [ebx+18]
  call HMG_Cetsup_Win32.dll+3B10
tr_rec_m6_bb3b10_skip_left:
  // RIGHT (bit 1, keyIndex=0x3B)
  test edi, 2
  jz tr_rec_m6_bb3b10_skip_right
  inc dword ptr [tasState+644]
  push 588
  push 0
  test esi, 2
  jz @f
  push 1
  jmp tr_rec_m6_bb3b10_right_call
@@:
  push 0
tr_rec_m6_bb3b10_right_call:
  push 3B                               // keyIndex = RIGHT
  lea ecx, [ebx+18]
  call HMG_Cetsup_Win32.dll+3B10
tr_rec_m6_bb3b10_skip_right:
  // UP (bit 2, keyIndex=0x38)
  test edi, 4
  jz tr_rec_m6_bb3b10_skip_up
  inc dword ptr [tasState+644]
  push 588
  push 0
  test esi, 4
  jz @f
  push 1
  jmp tr_rec_m6_bb3b10_up_call
@@:
  push 0
tr_rec_m6_bb3b10_up_call:
  push 38                               // keyIndex = UP
  lea ecx, [ebx+18]
  call HMG_Cetsup_Win32.dll+3B10
tr_rec_m6_bb3b10_skip_up:
  // DOWN (bit 3, keyIndex=0x39)
  test edi, 8
  jz tr_rec_m6_bb3b10_skip_down
  inc dword ptr [tasState+644]
  push 588
  push 0
  test esi, 8
  jz @f
  push 1
  jmp tr_rec_m6_bb3b10_down_call
@@:
  push 0
tr_rec_m6_bb3b10_down_call:
  push 39                               // keyIndex = DOWN
  lea ecx, [ebx+18]
  call HMG_Cetsup_Win32.dll+3B10
tr_rec_m6_bb3b10_skip_down:
  // JUMP (bit 4, keyIndex=0x27)
  test edi, 10
  jz tr_rec_m6_bb3b10_skip_jump
  inc dword ptr [tasState+644]
  push 588
  push 0
  test esi, 10
  jz @f
  push 1
  jmp tr_rec_m6_bb3b10_jump_call
@@:
  push 0
tr_rec_m6_bb3b10_jump_call:
  push 27                               // keyIndex = 0x27 (JUMP/CTRL)
  lea ecx, [ebx+18]
  call HMG_Cetsup_Win32.dll+3B10
tr_rec_m6_bb3b10_skip_jump:
  // SHIFT (bit 5, keyIndex=0x24)
  test edi, 20
  jz tr_rec_m6_bb3b10_skip_shift
  inc dword ptr [tasState+644]
  push 588
  push 0
  test esi, 20
  jz @f
  push 1
  jmp tr_rec_m6_bb3b10_shift_call
@@:
  push 0
tr_rec_m6_bb3b10_shift_call:
  push 24                               // keyIndex = 0x24 (36 decimal = SHIFT)
  lea ecx, [ebx+18]
  call HMG_Cetsup_Win32.dll+3B10
tr_rec_m6_bb3b10_skip_shift:
tr_rec_m6_bb3b10_pop:
  pop ebx
  mov dword ptr [tasState+80], 0        // clear cave2_injecting
tr_rec_m6_bb3b10_done:
  pop edi
  pop esi
  jmp tr_rec_after_inject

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

  // Tick log v2: record cumulative real tick total per TAS frame (tick_replay_mode=1)
  cmp dword ptr [tasState+648], 1
  jne tr_rec_tick_log_done
  push ecx
  push edx
  mov ecx, [tasState+524]             // cumulative real tick sum
  mov edx, tasTickLog
  mov [edx+eax*4], ecx               // store at TAS frame index
  pop edx
  pop ecx
tr_rec_tick_log_done:

  // Log input byte (always, latest mask wins)
  lea edi, [tasInputLog]
  mov [edi+eax], dl
  mov edx, [tasState+5D0]
  mov [tasRecCycleSeqLog+eax], dl

  // Snapshot DI buffer state seen at Cycle entry during REC.
  // Bit layout matches tasInputLog (L,R,U,D,JUMP,SHIFT).
  xor edx, edx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_rec_di_store
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_rec_di_store
  mov ecx, [ecx+30]
  test ecx, ecx
  je tr_rec_di_store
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
  cmp byte ptr [ecx+27], 0
  je @f
  or dl, 10
@@:
  cmp byte ptr [ecx+24], 0
  je @f
  or dl, 20
@@:
tr_rec_di_store:
  lea edi, [tasRecDiLog]
  mov [edi+eax], dl

  // Snapshot raw LEFT/RIGHT DI byte values during REC.
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_rec_di_raw_zero
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_rec_di_raw_zero
  mov ecx, [ecx+30]
  test ecx, ecx
  je tr_rec_di_raw_zero
  mov dl, [ecx+3A]
  mov [tasRecDiRawLRLog+eax*2], dl
  mov dl, [ecx+3B]
  mov [tasRecDiRawLRLog+eax*2+1], dl
  jmp tr_rec_di_raw_done
tr_rec_di_raw_zero:
  mov byte ptr [tasRecDiRawLRLog+eax*2], 0
  mov byte ptr [tasRecDiRawLRLog+eax*2+1], 0
tr_rec_di_raw_done:

  // Snapshot effective control state seen by physics during REC.
  // Bit layout matches tasInputLog (L,R,U,D,JUMP,SHIFT), sourced from
  // internal per-key bytes maintained by the input layer.
  xor edx, edx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_rec_eff_store
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_rec_eff_store
  cmp byte ptr [ecx+455], 0
  je @f
  or dl, 01
@@:
  cmp byte ptr [ecx+457], 0
  je @f
  or dl, 02
@@:
  cmp byte ptr [ecx+456], 0
  je @f
  or dl, 04
@@:
  cmp byte ptr [ecx+458], 0
  je @f
  or dl, 08
@@:
  cmp byte ptr [ecx+441], 0
  je @f
  or dl, 10
@@:
  cmp byte ptr [ecx+440], 0
  je @f
  or dl, 20
@@:
tr_rec_eff_store:
  lea edi, [tasRecEffLog]
  mov [edi+eax], dl

  // Snapshot raw LEFT/RIGHT effective bytes during REC.
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_rec_eff_raw_zero
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_rec_eff_raw_zero
  mov dl, [ecx+455]
  mov [tasRecEffRawLRLog+eax*2], dl
  mov dl, [ecx+457]
  mov [tasRecEffRawLRLog+eax*2+1], dl
  jmp tr_rec_eff_raw_done
tr_rec_eff_raw_zero:
  mov byte ptr [tasRecEffRawLRLog+eax*2], 0
  mov byte ptr [tasRecEffRawLRLog+eax*2+1], 0
tr_rec_eff_raw_done:

  // Snapshot action-state dword table (L,R,U,D,JUMP,SHIFT) during REC.
  xor edx, edx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_rec_act_store
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_rec_act_store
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
tr_rec_act_store:
  lea edi, [tasRecActLog]
  mov [edi+eax], dl

  // Snapshot raw LEFT/RIGHT action-state dwords during REC.
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_rec_act_raw_zero
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_rec_act_raw_zero
  mov edx, [ecx+C4]
  mov [tasRecActRawLRLog+eax*8], edx
  mov edx, [ecx+CC]
  mov [tasRecActRawLRLog+eax*8+4], edx
  jmp tr_rec_act_raw_done
tr_rec_act_raw_zero:
  mov dword ptr [tasRecActRawLRLog+eax*8], 0
  mov dword ptr [tasRecActRawLRLog+eax*8+4], 0
tr_rec_act_raw_done:

  // Snapshot hidden control helper state that influences +4DC0 behavior.
  // These fields live under [input_ctx+0x18] and are not represented by
  // DI/effective/action bitmasks alone.
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_rec_ctrl_zero
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_rec_ctrl_zero
  mov edi, [ecx+18]
  test edi, edi
  je tr_rec_ctrl_zero
  mov edx, [edi+15C]
  mov [tasRecCtl15CLog+eax*4], edx
  mov dl, [edi+160]
  mov [tasRecCtl160Log+eax], dl
  mov dl, [edi+174]
  mov [tasRecCtl174Log+eax], dl
  jmp tr_rec_ctrl_done
tr_rec_ctrl_zero:
  mov dword ptr [tasRecCtl15CLog+eax*4], 0
  mov byte ptr [tasRecCtl160Log+eax], 0
  mov byte ptr [tasRecCtl174Log+eax], 0
tr_rec_ctrl_done:

  // Dedup: only capture coords on FIRST tick for each offset.
  cmp eax, [tasState+40]
  je tr_rec_skip_coords
  mov [tasState+40], eax
  mov [tasRecFrameLog+eax*4], ebx     // replay frame at first REC tick for this index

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
  // Snapshot final PLAY-side state for this index after Cave 2 logic.
  // Pre snapshots are stored earlier in tasPlayDiLog/tasPlayEffLog.
  // These post snapshots help detect whether injection is effectively late.
  cmp dword ptr [tasState+00], 2
  jne tr_done_cleanup
  mov eax, [tasState+44]                 // last_play_index
  test eax, eax
  js tr_done_cleanup
  cmp eax, [tasState+08]                 // recorded_count
  jae tr_done_cleanup

  // Post DI buffer bits (L,R,U,D,JUMP,SHIFT).
  xor edx, edx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_done_post_di_store
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_done_post_di_store
  mov ecx, [ecx+30]
  test ecx, ecx
  je tr_done_post_di_store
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
  cmp byte ptr [ecx+27], 0
  je @f
  or dl, 10
@@:
  cmp byte ptr [ecx+24], 0
  je @f
  or dl, 20
@@:
tr_done_post_di_store:
  lea ecx, [tasPlayPostDiLog]
  mov [ecx+eax], dl

  // Post effective action-state bits.
  xor edx, edx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_done_post_eff_store
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_done_post_eff_store
  cmp byte ptr [ecx+455], 0
  je @f
  or dl, 01
@@:
  cmp byte ptr [ecx+457], 0
  je @f
  or dl, 02
@@:
  cmp byte ptr [ecx+456], 0
  je @f
  or dl, 04
@@:
  cmp byte ptr [ecx+458], 0
  je @f
  or dl, 08
@@:
  cmp byte ptr [ecx+441], 0
  je @f
  or dl, 10
@@:
  cmp byte ptr [ecx+440], 0
  je @f
  or dl, 20
@@:
tr_done_post_eff_store:
  lea ecx, [tasPlayPostEffLog]
  mov [ecx+eax], dl

  // Post action-state dword table bits.
  xor edx, edx
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tr_done_post_act_store
  mov ecx, [ecx+530]
  test ecx, ecx
  je tr_done_post_act_store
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
tr_done_post_act_store:
  lea ecx, [tasPlayPostActLog]
  mov [ecx+eax], dl
  mov ecx, [tasState+34]                 // last replay frame seen
  mov [tasPlayPostFrameLog+eax*4], ecx

tr_done_cleanup:
  mov dword ptr [tasState+5E0], 0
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
label(tp_pre_rec_gaks)
label(tp_pre_not_rec)
label(tp_pre_dedup_legacy)
label(tp_pre_dedup_done)
label(tp_pre_event_mode)
label(tp_pre_event_loop)
label(tp_pre_event_late)
label(tp_pre_event_have_offset)
label(tp_pre_event_msg_up)
label(tp_pre_event_msg_sysdown)
label(tp_pre_event_msg_sysup)
label(tp_pre_event_msg_ready)
label(tp_pre_event_postmsg)
label(tp_pre_event_msgcap_null)
label(tp_pre_event_push_live_args)
label(tp_pre_event_push_args_done)
label(tp_pre_event_direct)
label(tp_pre_event_call_down)
label(tp_pre_event_direct_restore)
label(tp_pre_event_update_mask)
label(tp_pre_event_mask_up)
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
label(tp_mode12_carrier_done)
label(tp_mode12_carrier_scan)
label(tp_mode12_carrier_scan_done)
label(tp_mode12_carrier_post_loop)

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
  mov dword ptr [tasState+5E0], 1   // stage: pre-pump

  // Mode12 wrapper-site replay needs real message-loop opportunities before
  // Cycle runs. Queue harmless WM_NULL carriers here so Handle_OS_Messages
  // reaches Supreme.exe+0x55980 and the wrapper hook can consume due events
  // from that safe context instead of falling back to Cave 2 mid-cycle.
  cmp dword ptr [tasState], 2
  jne tp_mode12_carrier_done
  cmp dword ptr [tasState+5C], 2
  jne tp_mode12_carrier_done
  cmp dword ptr [tasState+30], #12
  jne tp_mode12_carrier_done
  cmp dword ptr [tasState+38], FFFFFFFF
  je tp_mode12_carrier_done
  cmp dword ptr [tasState+10], 0
  je tp_mode12_carrier_done
  cmp dword ptr [tasState+14], 0
  je tp_mode12_carrier_done
  mov eax, [replayCapture]
  test eax, eax
  je tp_mode12_carrier_done
  mov ebx, [eax+14]                   // current replay frame
  cmp ebx, [tasState+604]
  je tp_mode12_carrier_done
  mov eax, ebx
  sub eax, [tasState+38]              // playback index
  js tp_mode12_carrier_done
  cmp eax, [tasState+08]
  jae tp_mode12_carrier_done
  mov edi, [tasState+68]              // play_event_pos
  cmp edi, [tasState+64]
  jae tp_mode12_carrier_done
  mov ecx, edi
  shl ecx, 4
  lea edx, [tasState+ecx+A000]
  movzx ecx, word ptr [edx]           // next event.frameOffset
  cmp ecx, eax
  ja tp_mode12_carrier_done
  xor esi, esi
tp_mode12_carrier_scan:
  cmp edi, [tasState+64]
  jae tp_mode12_carrier_scan_done
  mov ecx, edi
  shl ecx, 4
  lea edx, [tasState+ecx+A000]
  movzx ecx, word ptr [edx]
  cmp ecx, eax
  ja tp_mode12_carrier_scan_done
  movzx ecx, byte ptr [tasRecEventLoopSeqLog+edi]
  cmp ecx, esi
  jbe @f
  mov esi, ecx
@@:
  inc edi
  jmp tp_mode12_carrier_scan
tp_mode12_carrier_scan_done:
  inc esi                            // loop ordinal N needs N+1 wrapper calls
  mov [tasState+604], ebx
  mov [tasState+608], esi
tp_mode12_carrier_post_loop:
  push 0                             // lParam
  push 0                             // wParam
  push 0                             // WM_NULL
  push dword ptr [tasState+10]       // hWnd
  call dword ptr [tasState+14]       // PostMessageA
  inc dword ptr [tasState+600]
  dec esi
  jnz tp_mode12_carrier_post_loop
tp_mode12_carrier_done:

  // Pre-pump injection path:
  //  - mode 1 + inject_mode=6 + source=0 (REC: GAKS sampling + handler calls)
  //  - mode 4 (legacy test mode)
  //  - mode 2 + rec_input_source=5 (playback via PostMessage before pump)
  //  - mode 2 + rec_input_source=3 (pre-pump transition/fullwm phase test)
  //  - mode 2 + rec_input_source=4 (pre-pump mask/fullwm playback)
  //  - mode 2 + inject_mode=6 + source=0 (mode-6 handler parity)
  cmp dword ptr [tasState], 1
  jne tp_pre_not_rec
  cmp dword ptr [tasState+30], 6
  jne tp_pre_done
  cmp dword ptr [tasState+5C], 0
  jne tp_pre_done
  jmp tp_pre_rec_gaks
tp_pre_not_rec:
  cmp dword ptr [tasState], 4
  je @f
  cmp dword ptr [tasState], 2
  jne tp_pre_done
  cmp dword ptr [tasState+5C], 5
  je @f
  cmp dword ptr [tasState+5C], 3
  je @f
  cmp dword ptr [tasState+5C], 4
  je @f
  cmp dword ptr [tasState+5C], 9
  je @f
  // mode-6 playback (inject_mode=6, source=0): needs pre-pump handler calls
  // for +3940/+3980 transition parity. Cave 2 writes buffer+action_state every
  // frame; Cave 3 pre-pump fires handler calls on transitions only.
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
  // Mode-5/3/4 must NOT share +34 with Cave 2.
  cmp dword ptr [tasState+5C], 5
  je @f
  cmp dword ptr [tasState+5C], 3
  je @f
  cmp dword ptr [tasState+5C], 4
  je @f
  cmp dword ptr [tasState+5C], 9
  jne tp_pre_dedup_legacy
@@:
  cmp ebx, [tasState+9C]
  je tp_pre_done
  mov [tasState+9C], ebx
  jmp tp_pre_dedup_done
tp_pre_dedup_legacy:
  cmp ebx, [tasState+34]
  je tp_pre_done
  mov [tasState+34], ebx
tp_pre_dedup_done:
  // Canonical pre-pump playback index for source9 event scheduling.
  mov [tasState+0C], eax

  // Source9: ordered REC WM event playback in pre-pump phase.
  cmp dword ptr [tasState+5C], 9
  je tp_pre_event_mode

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

tp_pre_event_mode:
  inc dword ptr [tasState+98]       // diag: pre-pump mask-stage frames
tp_pre_event_loop:
  // Reload canonical playback index each iteration; dispatch calls can
  // clobber EAX before we compare event offsets.
  mov eax, [tasState+0C]
  mov ecx, [tasState+68]            // play_event_pos
  cmp ecx, [tasState+64]            // rec_event_count
  jae tp_pre_done
  shl ecx, 4                        // *16 bytes/event
  mov edx, ecx
  add edx, tasState
  add edx, A000
  mov dword ptr [tasState+59C], 0
  mov dword ptr [tasState+5D4], 0   // loop-local dispatched flag for source9 telemetry
  movzx ecx, word ptr [edx+4]       // event.cycleSeq
  cmp dword ptr [tasState+5D0], ecx
  jb tp_pre_done

  movzx ecx, word ptr [edx]         // event.frameOffset
  mov edi, ecx
  // Keep source9 timing semantics aligned with source2:
  // optional +seq offset and per-edge delay knobs.
  cmp dword ptr [tasState+5A4], 0
  je @f
  movzx ecx, word ptr [edx+2]       // event.seq
  add edi, ecx
@@:
  movzx ecx, byte ptr [edx+8]       // bit
  movzx esi, byte ptr [edx+9]       // isDown
  test ecx, 01
  jz @f
  test esi, esi
  jz tp_pre_event_lup_delay
  cmp dword ptr [tasState+590], 0
  je tp_pre_event_ldown_cfg
  mov ecx, [tasState+594]
  xor ecx, 1
  mov [tasState+594], ecx
  test ecx, ecx
  jz tp_pre_event_ldown_cfg
  inc edi                            // half-tick approximation: delay every other L-down by +1
tp_pre_event_ldown_cfg:
  add edi, [tasState+580]            // LEFT down
  jmp tp_pre_event_delay_done
tp_pre_event_lup_delay:
  add edi, [tasState+584]            // LEFT up
  jmp tp_pre_event_delay_done
@@:
  test ecx, 02
  jz tp_pre_event_delay_done
  test esi, esi
  jz tp_pre_event_rup_delay
  add edi, [tasState+588]            // RIGHT down
  jmp tp_pre_event_delay_done
tp_pre_event_rup_delay:
  add edi, [tasState+58C]            // RIGHT up
tp_pre_event_delay_done:
  cmp edi, eax                       // current playback index
  ja tp_pre_done
  jb tp_pre_event_late
  cmp dword ptr [tasState+598], 1
  jne @f
  mov dword ptr [tasState+59C], 1    // equal-offset event: dispatch one this entry
@@:
  jmp tp_pre_event_have_offset
tp_pre_event_late:
  inc dword ptr [tasState+78]       // late/catch-up marker
tp_pre_event_have_offset:
  // msgKind -> uMsg
  movzx ebx, byte ptr [edx+B]
  cmp ebx, 1
  je tp_pre_event_msg_up
  cmp ebx, 2
  je tp_pre_event_msg_sysdown
  cmp ebx, 3
  je tp_pre_event_msg_sysup
  mov ebx, 100
  jmp tp_pre_event_msg_ready
tp_pre_event_msg_up:
  mov ebx, 101
  jmp tp_pre_event_msg_ready
tp_pre_event_msg_sysdown:
  mov ebx, 104
  jmp tp_pre_event_msg_ready
tp_pre_event_msg_sysup:
  mov ebx, 105
tp_pre_event_msg_ready:
  mov [tasState+7C], edx
  mov dword ptr [tasState+80], 1
  // Ordered-event queue replay:
  // if inject_mode=8, enqueue the recorded WM event and let the real pump
  // dispatch it through WndProc instead of direct-calling +1830 here.
  cmp dword ptr [tasState+30], 8
  je tp_pre_event_postmsg
  cmp dword ptr [tasState+5B0], 0
  jne tp_pre_event_direct
  mov ecx, [tasMsgCap]
  test ecx, ecx
  je tp_pre_event_msgcap_null
  mov ecx, [tasMsgCap]
  cmp dword ptr [tasState+5D8], 0
  je tp_pre_event_push_live_args
  mov eax, [tasState+68]
  push dword ptr [tasRecEventArg14Log+eax*4]
  push dword ptr [tasRecEventArg10Log+eax*4]
  jmp tp_pre_event_push_args_done
tp_pre_event_push_live_args:
  push dword ptr [tasMsgCap+14]
  push dword ptr [tasMsgCap+10]
tp_pre_event_push_args_done:
  push dword ptr [edx+C]            // lParam
  movzx esi, byte ptr [edx+A]       // vk
  push esi
  push ebx                          // uMsg
  mov dword ptr [tasState+5D4], 1
  call HMG_Cetsup_Win32.dll+1830
  mov edx, [tasState+7C]
  jmp tp_pre_event_update_mask
tp_pre_event_postmsg:
  cmp dword ptr [tasState+14], 0
  je tp_pre_event_direct
  cmp dword ptr [tasState+10], 0
  je tp_pre_event_direct
  push dword ptr [edx+C]            // lParam
  movzx esi, byte ptr [edx+A]       // vk
  push esi                          // wParam
  push ebx                          // uMsg
  push dword ptr [tasState+10]      // hWnd
  mov dword ptr [tasState+5D4], 1
  call dword ptr [tasState+14]      // PostMessageA
  inc dword ptr [tasState+504]
  mov edx, [tasState+7C]
  jmp tp_pre_event_update_mask
tp_pre_event_msgcap_null:
  // Source9 fullwm path could not use +1830 context; track direct fallback.
  inc dword ptr [tasState+564]
  jmp tp_pre_event_direct
tp_pre_event_direct:
  mov ecx, [Supreme_Game.dll+1D5450]
  test ecx, ecx
  je tp_pre_event_direct_restore
  mov ecx, [ecx+530]
  test ecx, ecx
  je tp_pre_event_direct_restore
  push dword ptr [edx+C]
  mov esi, [edx+C]
  shr esi, 10
  and esi, 0FF
  push esi                          // scan
  movzx esi, byte ptr [edx+A]
  push esi                          // vk
  cmp ebx, 100
  je tp_pre_event_call_down
  cmp ebx, 104
  je tp_pre_event_call_down
  mov dword ptr [tasState+5D4], 1
  call HMG_Cetsup_Win32.dll+3980
  mov edx, [tasState+7C]
  jmp tp_pre_event_update_mask
tp_pre_event_call_down:
  mov dword ptr [tasState+5D4], 1
  call HMG_Cetsup_Win32.dll+3940
  mov edx, [tasState+7C]
  jmp tp_pre_event_update_mask
tp_pre_event_direct_restore:
  mov edx, [tasState+7C]
tp_pre_event_update_mask:
  // Same cave2_injecting lifetime fix for pre-pump ordered event path.
  mov dword ptr [tasState+80], 0
  mov ecx, [tasState+18]
  movzx esi, byte ptr [edx+8]       // bit mask
  cmp byte ptr [edx+9], 0           // isDown
  je tp_pre_event_mask_up
  or ecx, esi
  jmp @f
tp_pre_event_mask_up:
  not esi
  and ecx, esi
@@:
  mov [tasState+18], ecx
  mov [tasState+578], ecx
  // Per-event dispatch telemetry for source9 diagnostics.
  // Logs by event index (play_event_pos) before incrementing to next event.
  mov ecx, [tasState+68]
  mov eax, [tasState+0C]
  mov [tasPlayEventOffLog+ecx*2], ax
  mov eax, [tasState+9C]
  mov [tasPlayEventFrameLog+ecx*4], eax
  mov al, [tasState+5D0]
  mov [tasPlayEventCycleLog+ecx], al
  mov al, [tasState+5D4]
  mov [tasPlayEventDispLog+ecx], al
  inc dword ptr [tasState+68]
  cmp dword ptr [tasState+59C], 0
  jne tp_pre_done
  jmp tp_pre_event_loop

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

// ---------------------------------------------------------------------------
// REC pre-pump GAKS path: sample GetAsyncKeyState, store mask, fire handlers
// on transitions. This runs at the SAME timing as PLAY pre-pump handler calls,
// ensuring handler timing symmetry between REC and PLAY.
// ---------------------------------------------------------------------------
tp_pre_rec_gaks:
  // Need replayCapture for frame tracking
  mov eax, [replayCapture]
  test eax, eax
  je tp_pre_done

  // Dedup: only process once per replay frame advance
  mov ebx, [eax+14]               // current replay frame
  cmp ebx, [tasState+34]
  je tp_pre_done
  mov [tasState+34], ebx

  // Sample GAKS for 6 keys: L, R, U, D, JUMP, SHIFT
  // GetAsyncKeyState is stdcall(int vKey) → SHORT; bit 15 = pressed
  xor esi, esi

  push 25                          // VK_LEFT
  call dword ptr [tasState+534]    // GetAsyncKeyState
  test ax, 8000
  jz @f
  or esi, 01
@@:
  push 27                          // VK_RIGHT
  call dword ptr [tasState+534]
  test ax, 8000
  jz @f
  or esi, 02
@@:
  push 26                          // VK_UP
  call dword ptr [tasState+534]
  test ax, 8000
  jz @f
  or esi, 04
@@:
  push 28                          // VK_DOWN
  call dword ptr [tasState+534]
  test ax, 8000
  jz @f
  or esi, 08
@@:
  push 000000A2                    // VK_LCONTROL (JUMP)
  call dword ptr [tasState+534]
  test ax, 8000
  jz @f
  or esi, 10
@@:
  push 10                          // VK_SHIFT
  call dword ptr [tasState+534]
  test ax, 8000
  jz @f
  or esi, 20
@@:

  // Store GAKS mask for Cave 2 to read
  mov [tasState+620], esi
  inc dword ptr [tasState+98]      // diag: pre-pump frames processed

  // Transition detection: changed = prev ^ current
  mov edi, [tasState+18]           // prev mask
  mov [tasState+18], esi           // update prev = current
  xor edi, esi                     // changed bits
  test edi, edi
  jz tp_pre_done
  inc dword ptr [tasState+94]      // diag: transitions

  // Fire handler calls on transitions — same fullwm path as PLAY mode-6
  jmp tp_fullwm_path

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
  mov dword ptr [tasState+5E0], 2   // stage: inside Handle_OS_Messages
  call HMG_Kernel.dll+4BE0

  // Preserve EAX (AL is consumed by test al,al at +4980)
  push eax
  pushfd
  pushad

  mov dword ptr [tasState+54], 0    // clear pre-pump flag for post-pump phase
  mov dword ptr [tasState+D8], 0    // clear post-pump injection flag
  mov dword ptr [tasState+5E0], 3   // stage: post-pump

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
  mov byte ptr [ecx+3A], 80
  jmp tp_m3_bw_left_done
tp_m3_bw_left0:
  mov byte ptr [ecx+3A], 0
tp_m3_bw_left_done:
  // RIGHT (bit 1) → buffer +0x3B
  test esi, 2
  jz tp_m3_bw_right0
  mov byte ptr [ecx+3B], 80
  jmp tp_m3_bw_right_done
tp_m3_bw_right0:
  mov byte ptr [ecx+3B], 0
tp_m3_bw_right_done:
  // UP (bit 2) → buffer +0x38
  test esi, 4
  jz tp_m3_bw_up0
  mov byte ptr [ecx+38], 80
  jmp tp_m3_bw_up_done
tp_m3_bw_up0:
  mov byte ptr [ecx+38], 0
tp_m3_bw_up_done:
  // DOWN (bit 3) → buffer +0x39
  test esi, 8
  jz tp_m3_bw_down0
  mov byte ptr [ecx+39], 80
  jmp tp_m3_bw_down_done
tp_m3_bw_down0:
  mov byte ptr [ecx+39], 0
tp_m3_bw_down_done:
  // JUMP (bit 4) → buffer +0x27 (LCTRL) and +0x28 (CTRL)
  test esi, 10
  jz tp_m3_bw_jump0
  mov byte ptr [ecx+27], 80
  mov byte ptr [ecx+28], 80
  jmp tp_m3_bw_jump_done
tp_m3_bw_jump0:
  mov byte ptr [ecx+27], 0
  mov byte ptr [ecx+28], 0
tp_m3_bw_jump_done:
  // SHIFT (bit 5) → buffer +0x24 (SHIFT) and +0x25 (LSHIFT)
  test esi, 20
  jz tp_m3_bw_shift0
  mov byte ptr [ecx+24], 80
  mov byte ptr [ecx+25], 80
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

  // Allow Cave 1C to pass through +3940/+3980 handler calls triggered by
  // the +1830 fullwm dispatch below. Without this, Cave 1C blocks all
  // handler calls during playback mode, making steering handlers unreachable.
  mov dword ptr [tasState+80], 1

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
  mov dword ptr [tasState+5E0], 0   // back to idle outside pump/Cave2 hooks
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
// CAVE 3B: Supreme Message-Loop Wrapper Hook (Supreme.exe+0x55980)
// ============================================================================
// Hook point: Supreme.exe+0x55980 (call ebx / test al,al / jne +0x5599C)
//
// Live WM edges are observed at this exact wrapper-call site:
//   Supreme.exe+0x55920 -> call ebx (Win32+1B40) -> Win32+1830
//
// inject_mode=12 replays source2 ordered events from this same loop context
// instead of calling the wrapper from Cave 2. That keeps wrapper execution in
// the real message-loop frame/stack where live input is handled.
// ============================================================================

alloc(tasMsgLoopCave, 4096, Supreme.exe+55980)
registersymbol(tasMsgLoopCave)
label(tlwReturn)
label(tlwInjectDone)
label(tlwJump5599C)
label(tlwEventLoop)
label(tlwEventLate)
label(tlwEventHaveOffset)
label(tlwEventMsgKind)
label(tlwEventMsgUp)
label(tlwEventMsgSysDown)
label(tlwEventMsgSysUp)
label(tlwEventMsgReady)
label(tlwEventLupDelay)
label(tlwEventRupDelay)
label(tlwEventDelayDone)
label(tlwEventLdownCfg)
label(tlwEventDupUpDone)
label(tlwEventDupUpPrevCalc)
label(tlwEventSkipDispatch)
label(tlwEventUpdateMask)
label(tlwEventMaskUp)
label(tlwEventPushLiveArgs)
label(tlwEventPushArgsDone)
label(tlwEventDispatch)
label(tlwEventNoLiveCtx)
label(tlwEventUseSavedCtx)
label(tlwEventNoCtx)
label(tlwEventNoLiveMsg)
label(tlwEventMsgCopied)
label(tlwEventHaveLiveHwnd)
label(tlwEventNoReplayFrame)
label(tlwEventFrameStored)
label(tlwLoopSeqSame)
label(tlwLoopSeqDone)
label(tlwDispatchCore)
label(tlwDispatchDone)
label(tlwCycleAssist)
label(tlwCycleAssistKeep)

Supreme.exe+55980:
  jmp tasMsgLoopCave
  nop
tlwReturn:

tasMsgLoopCave:
  // Preserve the live wrapper-call context before the original call consumes it.
  mov [tasWrapCallScratch+20], eax        // live time low
  mov eax, [esp+04]                       // live time high
  mov [tasWrapCallScratch+24], eax
  mov [tasWrapCallScratch+28], esi        // loop object, [esi+04] is wrapper ctx
  mov [tasWrapCallScratch+2C], edx        // live MSG*
  test esi, esi
  je @f
  mov eax, [esi+04]
  test eax, eax
  je @f
  mov [tasState+60C], eax                 // retain last valid wrapper ctx for carrier WM_NULLs
@@:
  // Skip replayCapture dereference in IDLE mode (mode=0).
  // During F5 restart Cave 1 writes ecx→replayCapture but ecx may point to
  // freed memory, causing an AV before any SEH handler is installed.
  cmp dword ptr [tasState], 0
  je tlwLoopSeqDone
  mov eax, [replayCapture]
  test eax, eax
  je tlwLoopSeqDone
  mov eax, [eax+14]
  cmp eax, [tasState+5E4]
  je tlwLoopSeqSame
  mov [tasState+5E4], eax
  mov dword ptr [tasState+5E8], 0
  jmp tlwLoopSeqDone
tlwLoopSeqSame:
  mov eax, [tasState+5E8]
  inc eax
  mov [tasState+5E8], eax
tlwLoopSeqDone:

  // Original overwritten call ebx / test al,al / jne +0x5599C.
  mov dword ptr [tasState+5E0], 5
  call ebx
  mov dword ptr [tasState+5E0], 0
  push eax
  pushfd
  pushad
  mov dword ptr [tasWrapCallScratch+30], 0
  call tlwDispatchCore

tlwInjectDone:
  mov dword ptr [tasState+80], 0
  mov dword ptr [tasState+5E0], 0
  popad
  popfd
  pop eax
  test al, al
  jne tlwJump5599C
  jmp Supreme.exe+55986
tlwJump5599C:
  jmp Supreme.exe+5599C

tlwCycleAssist:
  mov ecx, [tasState+68]
  cmp ecx, [tasState+64]
  jae @f
  mov edx, ecx
  shl edx, 4
  add edx, tasState
  add edx, A000
  movzx edx, word ptr [edx]
  cmp edx, [tasState+568]
  ja @f
  mov eax, [tasState+34]                    // current replay frame from Cave 2
  cmp eax, [tasState+5E4]
  je @f
  push dword ptr [tasState+5E8]
  push dword ptr [tasState+5E4]
  push dword ptr [tasState+68]
  mov [tasState+5E4], eax
  mov dword ptr [tasState+5E8], 0
  mov dword ptr [tasWrapCallScratch+30], 1
  pushfd
  pushad
  call tlwDispatchCore
  popad
  popfd
  mov dword ptr [tasWrapCallScratch+30], 0
  mov eax, [tasState+68]
  cmp eax, [esp]
  jne tlwCycleAssistKeep
  mov eax, [esp+4]
  mov [tasState+5E4], eax
  mov eax, [esp+8]
  mov [tasState+5E8], eax
tlwCycleAssistKeep:
  add esp, 0C
@@:
  ret

tlwDispatchCore:

  cmp dword ptr [tasState], 2
  jne tlwDispatchDone
  cmp dword ptr [tasState+5C], 2
  jne tlwDispatchDone
  cmp dword ptr [tasState+30], #12
  jne tlwDispatchDone
  cmp dword ptr [tasState+38], FFFFFFFF
  je tlwDispatchDone

  mov eax, [replayCapture]
  test eax, eax
  je tlwDispatchDone
  mov eax, [eax+14]                       // current replay frame
  mov [tasState+34], eax
  sub eax, [tasState+38]                  // playback index
  js tlwDispatchDone
  mov [tasState+568], eax
  cmp eax, [tasState+08]
  jae tlwDispatchDone

  cmp dword ptr [tasState+5B4], 0
  je tlwEventLoop
  call tr_play_event_applymask_state

tlwEventLoop:
  mov eax, [tasState+568]
  mov ecx, [tasState+68]                  // play_event_pos
  cmp ecx, [tasState+64]                  // rec_event_count
  jae tlwDispatchDone
  movzx ebx, byte ptr [tasRecEventLoopSeqLog+ecx]
  inc dword ptr [tasPlayEventGateSeenLog+ecx*4]
  mov [tasPlayEventGateNeedLoopLog+ecx], bl
  mov dl, byte ptr [tasState+5E8]
  mov [tasPlayEventGateHaveLoopLog+ecx], dl
  cmp dword ptr [tasState+5E8], ebx
  jae @f
  // Gate failed: HAVE < NEED.  Pre-pump WM_NULL carrier posts are responsible
  // for creating additional wrapper-call opportunities in this replay frame.
  // Do not synthesize them inline here; keep dispatch in the real wrapper path.
  inc dword ptr [tasPlayEventGateSkipLog+ecx*4]
  jmp tlwDispatchDone
@@:
  shl ecx, 4                              // *16 bytes/event
  mov edx, ecx
  add edx, tasState
  add edx, A000
  mov dword ptr [tasState+59C], 0
  mov dword ptr [tasState+5D4], 0

  movzx ecx, word ptr [edx]               // event.frameOffset
  mov edi, ecx
  cmp dword ptr [tasState+5A4], 0
  je @f
  movzx ecx, word ptr [edx+2]             // event.seq
  add edi, ecx
@@:
  movzx ecx, byte ptr [edx+8]             // bit
  movzx esi, byte ptr [edx+9]             // isDown
  test ecx, 01
  jz @f
  test esi, esi
  jz tlwEventLupDelay
  cmp dword ptr [tasState+590], 0
  je tlwEventLdownCfg
  mov ecx, [tasState+594]
  xor ecx, 1
  mov [tasState+594], ecx
  test ecx, ecx
  jz tlwEventLdownCfg
  inc edi
tlwEventLdownCfg:
  add edi, [tasState+580]
  jmp tlwEventDelayDone
tlwEventLupDelay:
  add edi, [tasState+584]
  jmp tlwEventDelayDone
@@:
  test ecx, 02
  jz tlwEventDelayDone
  test esi, esi
  jz tlwEventRupDelay
  add edi, [tasState+588]
  jmp tlwEventDelayDone
tlwEventRupDelay:
  add edi, [tasState+58C]
tlwEventDelayDone:
  cmp dword ptr [tasState+5B8], 0
  je @f
  mov ecx, [tasState+5BC]
  xor ecx, 1
  mov [tasState+5BC], ecx
  test ecx, ecx
  jz @f
  inc edi
@@:
  cmp dword ptr [tasState+5A0], 0
  je tlwEventDupUpDone
  movzx ecx, byte ptr [edx+9]
  test ecx, ecx
  jne tlwEventDupUpDone
  mov ecx, [tasState+68]
  test ecx, ecx
  jz tlwEventDupUpDone
  dec ecx
tlwEventDupUpPrevCalc:
  mov ebx, ecx
  shl ebx, 4
  add ebx, tasState
  add ebx, A000
  movzx ecx, word ptr [ebx]
  movzx esi, word ptr [edx]
  cmp ecx, esi
  jne tlwEventDupUpDone
  movzx ecx, byte ptr [ebx+8]
  movzx esi, byte ptr [edx+8]
  cmp ecx, esi
  jne tlwEventDupUpDone
  cmp byte ptr [ebx+9], 1
  jne tlwEventDupUpDone
  inc edi
tlwEventDupUpDone:
  cmp edi, eax
  ja tlwDispatchDone
  jb tlwEventLate
  cmp dword ptr [tasState+598], 1
  jne @f
  mov dword ptr [tasState+59C], 1
@@:
  jmp tlwEventHaveOffset
tlwEventLate:
  inc dword ptr [tasState+78]
tlwEventHaveOffset:
  cmp dword ptr [tasState+5AC], 0
  je tlwEventMsgKind
  mov ecx, [tasState+5A8]
  movzx esi, byte ptr [edx+8]
  movzx ebx, byte ptr [edx+9]
  test ebx, ebx
  jz @f
  test ecx, esi
  jnz tlwEventSkipDispatch
  jmp tlwEventMsgKind
@@:
  test ecx, esi
  jz tlwEventSkipDispatch

tlwEventMsgKind:
  movzx ebx, byte ptr [edx+B]
  cmp ebx, 1
  je tlwEventMsgUp
  cmp ebx, 2
  je tlwEventMsgSysDown
  cmp ebx, 3
  je tlwEventMsgSysUp
  mov ebx, 100
  jmp tlwEventMsgReady
tlwEventMsgUp:
  mov ebx, 101
  jmp tlwEventMsgReady
tlwEventMsgSysDown:
  mov ebx, 104
  jmp tlwEventMsgReady
tlwEventMsgSysUp:
  mov ebx, 105

tlwEventMsgReady:
  cmp dword ptr [tasState+5B4], 0
  je @f
  call tr_play_event_applymask_state
@@:
  mov [tasState+7C], edx                   // preserve event ptr across calls
  mov ecx, [tasWrapCallScratch+2C]
  test ecx, ecx
  je tlwEventNoLiveMsg
  mov eax, [ecx]
  mov [tasWrapCallScratch], eax
  mov eax, [ecx+04]
  mov [tasWrapCallScratch+4], eax
  mov eax, [ecx+08]
  mov [tasWrapCallScratch+8], eax
  mov eax, [ecx+0C]
  mov [tasWrapCallScratch+C], eax
  mov eax, [ecx+10]
  mov [tasWrapCallScratch+10], eax
  mov eax, [ecx+14]
  mov [tasWrapCallScratch+14], eax
  mov eax, [ecx+18]
  mov [tasWrapCallScratch+18], eax
  jmp tlwEventMsgCopied
tlwEventNoLiveMsg:
  xor eax, eax
  mov [tasWrapCallScratch], eax
  mov [tasWrapCallScratch+4], eax
  mov [tasWrapCallScratch+8], eax
  mov [tasWrapCallScratch+C], eax
  mov [tasWrapCallScratch+10], eax
  mov [tasWrapCallScratch+14], eax
  mov [tasWrapCallScratch+18], eax
tlwEventMsgCopied:
  mov eax, [tasWrapCallScratch]
  test eax, eax
  jne tlwEventHaveLiveHwnd
  mov eax, [tasState+10]
tlwEventHaveLiveHwnd:
  mov [tasWrapCallScratch], eax
  mov [tasWrapCallScratch+4], ebx        // uMsg
  movzx eax, byte ptr [edx+A]            // vk
  mov [tasWrapCallScratch+8], eax
  mov eax, [edx+C]                       // lParam
  mov [tasWrapCallScratch+C], eax
  cmp dword ptr [tasState+5D8], 0
  je tlwEventPushLiveArgs
  mov eax, [tasState+68]
  push dword ptr [tasRecEventArg14Log+eax*4]
  push dword ptr [tasRecEventArg10Log+eax*4]
  jmp tlwEventPushArgsDone
tlwEventPushLiveArgs:
  push dword ptr [tasWrapCallScratch+24]
  push dword ptr [tasWrapCallScratch+20]
tlwEventPushArgsDone:
  xor ecx, ecx
  mov eax, [tasWrapCallScratch+28]
  test eax, eax
  je tlwEventNoLiveCtx
  mov eax, [eax+04]
  test eax, eax
  cmovnz ecx, eax
tlwEventNoLiveCtx:
tlwEventUseSavedCtx:
  mov eax, [tasMsgCap]
  test ecx, ecx
  cmovz ecx, eax
  mov eax, [tasState+60C]
  test ecx, ecx
  cmovz ecx, eax
  test ecx, ecx
  db 75 08                           // jnz short tlwEventDispatch
tlwEventNoCtx:
  add esp, 08
  jmp tlwEventSkipDispatch
tlwEventDispatch:
  mov edx, tasWrapCallScratch
  mov dword ptr [tasState+80], 1
  mov dword ptr [tasState+5E0], 5
  mov dword ptr [tasState+5D4], 1
  call HMG_Cetsup_Win32.dll+1B40
  test al, al
  jne @f
  push tasWrapCallScratch
  call dword ptr [0046D5AC]               // TranslateMessage
  push tasWrapCallScratch
  call dword ptr [0046D5A8]               // DispatchMessageA
@@:
  mov dword ptr [tasState+5E0], 0
  mov edx, [tasState+7C]

tlwEventUpdateMask:
  mov dword ptr [tasState+80], 0
  mov ecx, [tasState+5A8]
  movzx esi, byte ptr [edx+8]
  cmp byte ptr [edx+9], 0
  je tlwEventMaskUp
  or ecx, esi
  jmp @f
tlwEventMaskUp:
  not esi
  and ecx, esi
@@:
  mov [tasState+5A8], ecx
  mov [tasState+18], ecx
  mov [tasState+578], ecx

tlwEventSkipDispatch:
  mov ecx, [tasState+68]
  mov eax, [tasState+568]
  mov [tasPlayEventOffLog+ecx*2], ax
  mov eax, [replayCapture]
  test eax, eax
  je tlwEventNoReplayFrame
  mov eax, [eax+14]
  mov [tasPlayEventFrameLog+ecx*4], eax
  jmp tlwEventFrameStored
tlwEventNoReplayFrame:
  mov dword ptr [tasPlayEventFrameLog+ecx*4], 0
tlwEventFrameStored:
  mov dl, 0FF
  mov [tasPlayEventCycleLog+ecx], dl
  mov dl, byte ptr [tasState+5E8]
  mov [tasPlayEventLoopSeqLog+ecx], dl
  mov dl, [tasState+5C]
  mov [tasPlayEventSrcLog+ecx], dl
  mov dl, [tasState+30]
  mov [tasPlayEventModeLog+ecx], dl
  mov dl, [tasState+5D4]
  mov [tasPlayEventDispLog+ecx], dl
  inc dword ptr [tasState+68]
  cmp dword ptr [tasState+5B4], 0
  je @f
  call tr_play_event_applymask_state
@@:
  cmp dword ptr [tasState+59C], 0
  jne tlwDispatchDone
  jmp tlwEventLoop

tlwDispatchDone:
  ret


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
alloc(tasFixedTickCave, 512)

label(tft_tick_log_done)
label(tft_budget_clamp_hi)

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
  // Lua/UI controls this: 0=natural ticks (proven zero-drift config), N=force N ticks/frame.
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
  jmp tft_tick_log_done
tft_clamp_hi:
  cmp esi, 14
  jbe tft_tick_log_done
  mov esi, 14
  jmp tft_tick_log_done

tft_fixed:
  // Force tick count from tasState+0x520 (mutually exclusive with tick log)
  mov esi, [tasState+520]
  add [tasState+528], esi
  jmp tft_resume

  // ---- Tick log v2 (v0x26031622) ----
  // tick_replay_mode (+0x648): 0=off, 1=record, 2=replay
  // Cave 5: always writes ESI to +0x650 (cave5_last_esi).
  //         During replay: adds tick_override_next (+0x654) to ESI if > 0.
  //         This is a cumulative budget: Cave 2 PLAY computes how many extra ticks
  //         are needed to match the REC total at each TAS frame, and sets the budget.
  // Cave 2: during REC, records cumulative tick total per TAS frame.
  //         During PLAY, reads expected total, computes delta, sets budget.
tft_tick_log_done:
  mov [tasState+650], esi                      // always save cave5_last_esi
  // Replay budget: if tick_replay_mode=2 and tick_override_next > 0, add to ESI
  cmp dword ptr [tasState+648], 2
  jne tft_resume
  cmp dword ptr [tasState+654], 0
  je tft_resume
  add esi, [tasState+654]                      // ESI += budget (add extra ticks)
  mov dword ptr [tasState+654], 0              // clear budget (one-shot)
  // Clamp to [0, 20]
  test esi, esi
  jge tft_budget_clamp_hi
  xor esi, esi
  jmp tft_resume
tft_budget_clamp_hi:
  cmp esi, 14
  jbe tft_resume
  mov esi, 14
  jmp tft_resume

label(tft_resume)
registersymbol(tft_resume)

Supreme.exe+25C7A:
  jmp tasFixedTickCave
  nop
  nop
tft_resume:
