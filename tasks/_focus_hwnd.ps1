Add-Type @"
using System;
using System.Runtime.InteropServices;
public class WF {
    [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr h, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
}
"@
[WF]::AllowSetForegroundWindow(21132)
[WF]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[WF]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 50
[void][WF]::ShowWindowAsync([IntPtr]8325376, 9)
[void][WF]::BringWindowToTop([IntPtr]8325376)
[void][WF]::SetWindowPos([IntPtr]8325376, [IntPtr](-1), 0,0,0,0, 0x0001 -bor 0x0002 -bor 0x0004 -bor 0x0010)
[void][WF]::SetWindowPos([IntPtr]8325376, [IntPtr](-2), 0,0,0,0, 0x0001 -bor 0x0002 -bor 0x0004 -bor 0x0010)
[void][WF]::SetForegroundWindow([IntPtr]8325376)
Start-Sleep -Milliseconds 500
[void][WF]::SetForegroundWindow([IntPtr]8325376)
