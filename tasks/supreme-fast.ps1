[CmdletBinding()]
param(
    [switch]$FromRevive
)

if (-not $FromRevive) {
    Write-Error "Do not run supreme.ps1 directly. Use 'nu skills/revive-supreme/scripts/revive-supreme.nu'."
    exit 1
}

$script_start = [System.Diagnostics.Stopwatch]::StartNew()

function Log($msg) {
    $ms = $script_start.ElapsedMilliseconds
    Write-Host "${ms}ms | $msg"
}

Log "Killing supreme processes..."
taskkill /f /im supreme_v1.035.exe /im supreme.exe 2>$null

while (Get-Process -Name "supreme_v1.035","supreme" -ErrorAction SilentlyContinue) {
    Start-Sleep -Milliseconds 200
}
Log "Processes killed."

Log "Launching game with -p (instant_play)..."
Start-Process "T:\Games\SupremeORIG\Supreme.exe" -ArgumentList "-p" -WorkingDirectory "T:\Games\SupremeORIG"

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

# With -p (instant_play), the game auto-enters a race. Wait for it to load.
Log "Waiting 6s for race to load (instant_play mode)..."
Start-Sleep -Seconds 6

$total = $script_start.ElapsedMilliseconds
Log "done in ${total}ms."
