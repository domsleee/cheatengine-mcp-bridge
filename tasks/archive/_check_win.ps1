Add-Type @"
using System;
using System.Runtime.InteropServices;
public class WinHelper {
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
}
"@

$h = [IntPtr]3082258
$vis = [WinHelper]::IsWindowVisible($h)
$iconic = [WinHelper]::IsIconic($h)
Write-Host "vis=$vis iconic=$iconic"

if ($iconic) {
    [WinHelper]::ShowWindow($h, 9)  # SW_RESTORE
    Start-Sleep -Milliseconds 300
}

# Use Alt trick to allow SetForegroundWindow
[WinHelper]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)  # Alt down
[WinHelper]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)  # Alt up
Start-Sleep -Milliseconds 100

$fg = [WinHelper]::GetForegroundWindow()
$myTid = [WinHelper]::GetCurrentThreadId()
$dummy = [uint32]0
$fgTid = [WinHelper]::GetWindowThreadProcessId($fg, [ref]$dummy)
[WinHelper]::AttachThreadInput($myTid, $fgTid, $true)
[WinHelper]::SetForegroundWindow($h)
[WinHelper]::AttachThreadInput($myTid, $fgTid, $false)
Start-Sleep -Milliseconds 300

$fg2 = [WinHelper]::GetForegroundWindow()
Write-Host "fg=$fg2 target=$h match=$($fg2 -eq $h)"

# Send Enter to start a race
[WinHelper]::PostMessage($h, 0x100, [IntPtr]0x0D, [IntPtr]0)
Start-Sleep -Milliseconds 50
[WinHelper]::PostMessage($h, 0x101, [IntPtr]0x0D, [IntPtr]0)
Start-Sleep -Milliseconds 1000
[WinHelper]::PostMessage($h, 0x100, [IntPtr]0x0D, [IntPtr]0)
Start-Sleep -Milliseconds 50
[WinHelper]::PostMessage($h, 0x101, [IntPtr]0x0D, [IntPtr]0)
Write-Host "done"
