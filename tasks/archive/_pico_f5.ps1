# Send F5 via Pico serial and keep game focused
Add-Type @"
using System;
using System.Runtime.InteropServices;
using System.IO;
public class PicoF5 {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
}
"@

$proc = Get-Process -Name "Supreme" -ErrorAction SilentlyContinue
if (-not $proc) { Write-Host "Supreme not running"; exit 1 }
$hwnd = $proc.MainWindowHandle
Write-Host "hwnd=$hwnd"

# Focus game
[PicoF5]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[PicoF5]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 50

$fg = [PicoF5]::GetForegroundWindow()
$myTid = [PicoF5]::GetCurrentThreadId()
$dummy = [uint32]0
$fgTid = [PicoF5]::GetWindowThreadProcessId($fg, [ref]$dummy)
$tgtTid = [PicoF5]::GetWindowThreadProcessId($hwnd, [ref]$dummy)
[PicoF5]::AttachThreadInput($myTid, $fgTid, $true)
[PicoF5]::AttachThreadInput($myTid, $tgtTid, $true)
[PicoF5]::ShowWindow($hwnd, 5)
[PicoF5]::BringWindowToTop($hwnd)
[PicoF5]::SetForegroundWindow($hwnd)
[PicoF5]::AttachThreadInput($myTid, $fgTid, $false)
[PicoF5]::AttachThreadInput($myTid, $tgtTid, $false)
Start-Sleep -Milliseconds 200

$fg2 = [PicoF5]::GetForegroundWindow()
Write-Host "focused: fg=$fg2 match=$($fg2 -eq $hwnd)"

# Open Pico serial and send F5
$port = New-Object System.IO.Ports.SerialPort "COM6", 9600
$port.Open()
Write-Host "pico opened"

# Send F5 (bit 6 = 0x40)
$port.Write([byte[]]@(0x40), 0, 1)
Start-Sleep -Milliseconds 200
# Release
$port.Write([byte[]]@(0x00), 0, 1)
Start-Sleep -Milliseconds 50
$port.Close()
Write-Host "F5 sent and released"
