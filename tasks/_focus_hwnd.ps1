Add-Type @"
using System;
using System.Runtime.InteropServices;
public class WF {
    [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
}
"@
[WF]::AllowSetForegroundWindow(61736)
[WF]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[WF]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 50
[WF]::SetForegroundWindow([IntPtr]12978284)
Start-Sleep -Milliseconds 500
[WF]::SetForegroundWindow([IntPtr]12978284)
