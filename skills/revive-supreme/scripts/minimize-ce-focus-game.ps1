# minimize-ce-focus-game.ps1
# Minimizes the Cheat Engine window and refocuses the Supreme game window.
# Called by revive-supreme.nu after CE restarts to prevent NVIDIA OpenGL
# driver focus-loss freeze.

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class WF {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
}
"@

# Minimize CE
$ce = Get-Process -Name 'cheatengine*' -EA SilentlyContinue | Select-Object -First 1
if ($ce -and $ce.MainWindowHandle) {
    [WF]::ShowWindow($ce.MainWindowHandle, 6) | Out-Null
    Write-Host "Minimized CE (hwnd=$($ce.MainWindowHandle))"
}

# Focus game with thread-attach trick
$g = Get-Process -Name Supreme -EA SilentlyContinue | Select-Object -First 1
if ($g -and $g.MainWindowHandle) {
    $h = $g.MainWindowHandle
    $gt = [uint32]0; [WF]::GetWindowThreadProcessId($h, [ref]$gt) | Out-Null
    $mt = [WF]::GetCurrentThreadId()
    [WF]::AttachThreadInput($mt, $gt, $true) | Out-Null
    [WF]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
    [WF]::ShowWindow($h, 9) | Out-Null
    [WF]::SetForegroundWindow($h) | Out-Null
    [WF]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
    [WF]::AttachThreadInput($mt, $gt, $false) | Out-Null
    Write-Host "Refocused game (hwnd=$h)"
}
