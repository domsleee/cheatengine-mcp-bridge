Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Win32SR {
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
}
"@

$WM_KEYDOWN = 0x0100
$WM_KEYUP = 0x0101
$hwnd = [IntPtr]3082258

function SendKey($vk) {
    [Win32SR]::PostMessage($hwnd, $WM_KEYDOWN, [IntPtr]$vk, [IntPtr]::Zero) | Out-Null
    Start-Sleep -Milliseconds 10
    [Win32SR]::PostMessage($hwnd, $WM_KEYUP, [IntPtr]$vk, [IntPtr]::Zero) | Out-Null
    Start-Sleep -Milliseconds 10
}

$VK_UP = 0x26; $VK_DOWN = 0x28; $VK_LEFT = 0x25; $VK_RIGHT = 0x27; $VK_ENTER = 0x0D

# Alt-tab trick to enable SetForegroundWindow
[Win32SR]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[Win32SR]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 100
[Win32SR]::SetForegroundWindow($hwnd)

# Navigate menus: Up x10 -> Enter -> Up x4 -> Down x1 -> Enter -> Down x7 -> Right x7 -> Enter x4
Write-Host "Sending menu navigation..."

1..10 | ForEach-Object { SendKey $VK_UP }
SendKey $VK_ENTER
Start-Sleep -Milliseconds 200

1..4 | ForEach-Object { SendKey $VK_UP }
SendKey $VK_DOWN
SendKey $VK_ENTER
Start-Sleep -Milliseconds 200

1..7 | ForEach-Object { SendKey $VK_DOWN }
1..7 | ForEach-Object { SendKey $VK_RIGHT }

1..4 | ForEach-Object {
    SendKey $VK_ENTER
    Start-Sleep -Milliseconds 200
}

Write-Host "Menu navigation done. Race should be starting."
