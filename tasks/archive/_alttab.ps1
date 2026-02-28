Add-Type @"
using System;
using System.Runtime.InteropServices;
public class WF2 {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern IntPtr GetDesktopWindow();
}
"@

# Focus desktop briefly
$desktop = [WF2]::GetDesktopWindow()
[WF2]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[WF2]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 50
[WF2]::SetForegroundWindow($desktop)
Start-Sleep -Milliseconds 1000

# Focus game back
[WF2]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[WF2]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 50
[WF2]::SetForegroundWindow([IntPtr]4458542)
