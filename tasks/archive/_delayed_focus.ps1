Add-Type @"
using System;
using System.Runtime.InteropServices;
public class WF3 {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
}
"@
Start-Sleep -Seconds 2
[WF3]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[WF3]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 50
[WF3]::SetForegroundWindow([IntPtr]4458542)
Start-Sleep -Seconds 5
