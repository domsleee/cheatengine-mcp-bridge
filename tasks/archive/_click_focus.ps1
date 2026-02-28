Add-Type @"
using System;
using System.Runtime.InteropServices;
public class WF2 {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, int dx, int dy, uint data, UIntPtr extra);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L,T,R,B; }
}
"@
$r = New-Object WF2+RECT
[WF2]::GetWindowRect([IntPtr]6359136, [ref]$r)
$cx = [int](($r.L + $r.R) / 2)
$cy = [int](($r.T + $r.B) / 2)

# Alt trick
[WF2]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[WF2]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 50

# SetForegroundWindow
[WF2]::SetForegroundWindow([IntPtr]6359136)
Start-Sleep -Milliseconds 100

# Move mouse to center of game window and click
[WF2]::SetCursorPos($cx, $cy)
Start-Sleep -Milliseconds 50
[WF2]::mouse_event(0x02, 0, 0, 0, [UIntPtr]::Zero) # LEFTDOWN
Start-Sleep -Milliseconds 50
[WF2]::mouse_event(0x04, 0, 0, 0, [UIntPtr]::Zero) # LEFTUP
