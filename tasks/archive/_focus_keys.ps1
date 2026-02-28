Add-Type @"
using System;
using System.Runtime.InteropServices;
public class WF {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
}
"@
[WF]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[WF]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 100
[WF]::SetForegroundWindow([IntPtr]5245840)
Start-Sleep -Milliseconds 500
# Send F5
[WF]::keybd_event(0x74, 0x3F, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 50
[WF]::keybd_event(0x74, 0x3F, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 1000
# Send F5 again
[WF]::keybd_event(0x74, 0x3F, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 50
[WF]::keybd_event(0x74, 0x3F, 2, [UIntPtr]::Zero)
