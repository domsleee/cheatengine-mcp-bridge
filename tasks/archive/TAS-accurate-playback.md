Now I have a clear picture. Let me analyze what each handler does:

  100017B0 (VK→game code translator): Takes VK code in CX, looks up [eax*4 + Win32+0x9AD8] table (DWORD array). Returns
  game code in EAX, or -1 if unmapped.

  WM_KEYDOWN handler (+0x3940) - thiscall, ECX=keyboard, stack: (VK_code, scancode, lParam):
  1. mov esi, ecx (save keyboard ptr)
  2. mov ecx, [esp+10] → loads VK code into CX
  3. call 100017B0 → translate VK to game code (returns in EAX)
  4. If EAX == -1, skip (unknown key)
  5. mov ecx, [esi+30] → get buffer ptr
  6. mov byte [ecx+eax], 01 → buffer[game_code] = 1
  7. Pushes params and calls 10003B10 (event dispatch) with lea ecx,[esi+18]
  8. ret 0x0C (cleans 3 stack params = 12 bytes)

  The event dispatch at +0x3B10 is complex - sets up SEH, iterates a linked list of listeners, calls virtual functions.
  This is what drives the game's input.

  The problem with calling these handlers directly was likely the ret 0x0C - they clean 12 bytes off the stack. The
  previous code cave might not have set up the stack correctly.

  Let me take a completely different, safer approach. Instead of calling the full handler, I'll replicate just the two
  operations inline in the code cave: write the buffer byte AND call the event dispatch with the correct parameters.