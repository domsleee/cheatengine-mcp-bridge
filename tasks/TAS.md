# Tool Assisted Speedrun (TAS) - Supreme Snowboarding v1.035

## Target
- **Process**: Supreme_v1.035.exe (PID 29580, x86/32-bit)
- **Key Modules**:
  - `Supreme_Game.dll` (0x00CA0000) - Game logic
  - `HMG_3DE.dll` (0x10000000) - 3D engine
  - `DINPUT.dll` (0x62640000) - DirectInput (keyboard/controller input)
  - `HMG_Kernel.dll` (0x00BF0000) - Engine kernel
  - `HMG_Cetsup_DI.dll` (0x00BC0000) - DirectInput wrapper (custom)

## Tasks

### Task 1: Find the Game Loop
- **Goal**: Identify the main game loop (tick/update function) that runs every frame
- **Approach**:
  - Look for timing functions (QueryPerformanceCounter, GetTickCount, timeGetTime)
  - Look for DirectX Present/Flip calls (frame boundary)
  - Look for a function that calls game update + render each frame
  - Identify the frame rate / tick rate
- **Status**: TODO

### Task 2: Identify Input Handling
- **Goal**: Find where keyboard input (specifically arrow keys) is read and processed
- **Approach**:
  - User will tap the left arrow key repeatedly
  - Set breakpoints on DirectInput functions (GetDeviceState, GetDeviceData)
  - Trace from DINPUT.dll through HMG_Cetsup_DI.dll into game code
  - Find the input buffer/state structure
  - Map out which memory addresses correspond to which keys
- **Status**: TODO

### Task 3: Hook Input for Script Control
- **Goal**: Inject hooks that allow a script to control the player instead of physical keyboard
- **Approach**:
  - Write to the input state structure directly (bypassing DirectInput)
  - OR hook the input read function to return scripted values
  - Create a Lua script in CE that can send frame-by-frame inputs
  - Verify the player responds to injected inputs
- **Status**: TODO

### Task 4: Frame-by-Frame TAS Infrastructure
- **Goal**: Build the TAS framework
- **Approach**:
  - Hook the game loop for frame-advance capability
  - Create input recording/playback system
  - Add save-state support if possible (snapshot/restore game state)
  - Build MCP tool integration for controlling TAS from external scripts
- **Status**: TODO

## Notes
- Game uses DirectInput (DINPUT.dll) - older DInput, not DInput8
- Custom DI wrapper: HMG_Cetsup_DI.dll suggests engine has its own input abstraction layer
- x86 process running under WOW64 on 64-bit Windows
