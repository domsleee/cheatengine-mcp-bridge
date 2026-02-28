# Minimal focus script - focuses the Supreme window
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class WinFocus {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
}
"@

$proc = Get-Process -Name "Supreme" -ErrorAction SilentlyContinue
if (-not $proc) { exit 1 }
$hwnd = $proc.MainWindowHandle

# Alt-press trick to bypass foreground lock
[WinFocus]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[WinFocus]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 50

[WinFocus]::ShowWindow($hwnd, 9)  # SW_RESTORE
[WinFocus]::SetForegroundWindow($hwnd)
