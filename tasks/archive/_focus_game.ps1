# Force Supreme Snowboarding to foreground
# Uses the Alt-key trick + AttachThreadInput to bypass Windows restrictions

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class FocusHelper {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr SetFocus(IntPtr h);
    [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
}
"@

$proc = Get-Process -Name "Supreme" -ErrorAction SilentlyContinue
if (-not $proc) { Write-Host "Supreme not running"; exit 1 }
$hwnd = $proc.MainWindowHandle
Write-Host "hwnd=$hwnd pid=$($proc.Id)"

# Allow any process to set foreground
[FocusHelper]::AllowSetForegroundWindow(-1) | Out-Null

# Alt trick
[FocusHelper]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[FocusHelper]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 50

# Attach to foreground thread
$fg = [FocusHelper]::GetForegroundWindow()
$myTid = [FocusHelper]::GetCurrentThreadId()
$dummy = [uint32]0
$fgTid = [FocusHelper]::GetWindowThreadProcessId($fg, [ref]$dummy)
$tgtTid = [FocusHelper]::GetWindowThreadProcessId($hwnd, [ref]$dummy)

[FocusHelper]::AttachThreadInput($myTid, $fgTid, $true)
[FocusHelper]::AttachThreadInput($myTid, $tgtTid, $true)

[FocusHelper]::ShowWindow($hwnd, 5)  # SW_SHOW
[FocusHelper]::BringWindowToTop($hwnd)
[FocusHelper]::SetForegroundWindow($hwnd)
[FocusHelper]::SetFocus($hwnd)

[FocusHelper]::AttachThreadInput($myTid, $fgTid, $false)
[FocusHelper]::AttachThreadInput($myTid, $tgtTid, $false)

Start-Sleep -Milliseconds 300
$fg2 = [FocusHelper]::GetForegroundWindow()
Write-Host "fg=$fg2 match=$($fg2 -eq $hwnd)"
