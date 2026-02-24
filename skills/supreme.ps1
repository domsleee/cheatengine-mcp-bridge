Add-Type @"
    using System;
    using System.Runtime.InteropServices;
    public class Win32 {
        [DllImport("user32.dll")]
        public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
    }
"@

$WM_KEYDOWN = 0x0100
$WM_KEYUP   = 0x0101
$script_start = [System.Diagnostics.Stopwatch]::StartNew()

$VK = @{
    UP    = 0x26
    DOWN  = 0x28
    LEFT  = 0x25
    RIGHT = 0x27
    ENTER = 0x0D
}

function Log($msg) {
    $ms = $script_start.ElapsedMilliseconds
    Write-Host "${ms}ms | $msg"
}

function SendKey($hwnd, $vk) {
    [Win32]::PostMessage($hwnd, $WM_KEYDOWN, [IntPtr]$vk, [IntPtr]::Zero) | Out-Null
    Start-Sleep -Milliseconds 5
    [Win32]::PostMessage($hwnd, $WM_KEYUP, [IntPtr]$vk, [IntPtr]::Zero) | Out-Null
    Start-Sleep -Milliseconds 5
}

# Kill existing supreme processes
Log "Killing supreme processes..."
taskkill /f /im supreme_v1.035.exe /im supreme.exe 2>$null

# Wait until no supreme processes remain
while (Get-Process -Name "supreme_v1.035","supreme" -ErrorAction SilentlyContinue) {
    Start-Sleep -Milliseconds 200
}
Log "Processes killed."

# Launch the game with correct working directory
Log "Launching game..."
Start-Process "T:\Games\SupremeORIG\Supreme.exe" -WorkingDirectory "T:\Games\SupremeORIG"

# Wait for process to appear
Log "Waiting for game process..."
$timeout = 30
$elapsed = 0
while ($elapsed -lt $timeout) {
    $proc = Get-Process -Name "Supreme" -ErrorAction SilentlyContinue
    if ($proc) { break }
    Start-Sleep -Milliseconds 500
    $elapsed += 0.5
}
if (!$proc) {
    Log "ERROR: Game process not found after ${timeout}s"
    exit 1
}
Log "Game process found (PID: $($proc.Id)). Waiting for window handle..."

# Poll for window handle (up to 10s, checking every 100ms)
$hwnd = [IntPtr]::Zero
$timeout = 10
$elapsed = 0
$savedPid = $proc.Id
while ($elapsed -lt $timeout) {
    $proc = Get-Process -Id $savedPid -ErrorAction SilentlyContinue
    if (-not $proc) {
        Log "ERROR: Game process $savedPid died while waiting for window handle"
        exit 1
    }
    if ($proc.MainWindowHandle -ne [IntPtr]::Zero) {
        $hwnd = $proc.MainWindowHandle
        break
    }
    Start-Sleep -Milliseconds 100
    $elapsed += 0.1
}
if ($hwnd -eq [IntPtr]::Zero) {
    Log "ERROR: Could not get window handle after ${timeout}s"
    exit 1
}
Log "Window handle: $hwnd (took ~$([math]::Round($elapsed,1))s)"

Log "Sleep for 4s"
Start-Sleep -Seconds 4

# Up x7
Log "Sending Up x7"
1..10 | ForEach-Object { SendKey $hwnd $VK.UP }

# Enter
Log "Sending Enter"
SendKey $hwnd $VK.ENTER
Start-Sleep -Milliseconds 200

# Up x4
Log "Sending Up x4"
1..4 | ForEach-Object { SendKey $hwnd $VK.UP }

# Down x1
Log "Sending Down x1"
SendKey $hwnd $VK.DOWN

# Enter
Log "Sending Enter"
SendKey $hwnd $VK.ENTER
Start-Sleep -Milliseconds 200

# Down x10
Log "Sending Down x10"
1..7 | ForEach-Object { SendKey $hwnd $VK.DOWN }

# Right x10
Log "Sending Right x10"
1..7 | ForEach-Object { SendKey $hwnd $VK.RIGHT }

# Enter x4
Log "Sending Enter x4"
1..4 | ForEach-Object {
    SendKey $hwnd $VK.ENTER
    Start-Sleep -Milliseconds 200
}

$total = $script_start.ElapsedMilliseconds
Log "done in ${total}ms."
