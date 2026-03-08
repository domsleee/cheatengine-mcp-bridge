[CmdletBinding()]
param(
    [UInt64]$Hwnd = 0,
    [UInt32]$TargetPid = 0,
    [int]$Retries = 6,
    [int]$SettleMs = 200
)

Add-Type @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public class WF {
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern int GetWindowTextLengthW(IntPtr hWnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr hWnd, StringBuilder text, int maxCount);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
}
"@

function Get-WindowTitle {
    param([IntPtr]$Handle)

    if ($Handle -eq [IntPtr]::Zero) {
        return ""
    }

    $length = [WF]::GetWindowTextLengthW($Handle)
    if ($length -le 0) {
        return ""
    }

    $buffer = [System.Text.StringBuilder]::new($length + 1)
    [void][WF]::GetWindowTextW($Handle, $buffer, $buffer.Capacity)
    return $buffer.ToString()
}

function Find-WindowByPid {
    param([UInt32]$Pid)

    if ($Pid -eq 0) {
        return [IntPtr]::Zero
    }

    $matches = [System.Collections.Generic.List[IntPtr]]::new()
    $callback = [WF+EnumWindowsProc]{
        param([IntPtr]$Current, [IntPtr]$Param)

        if (-not [WF]::IsWindowVisible($Current)) {
            return $true
        }

        $currentPid = 0
        [void][WF]::GetWindowThreadProcessId($Current, [ref]$currentPid)
        if ($currentPid -ne $Pid) {
            return $true
        }

        if ([string]::IsNullOrWhiteSpace((Get-WindowTitle -Handle $Current))) {
            return $true
        }

        $matches.Add($Current)
        return $true
    }

    [void][WF]::EnumWindows($callback, [IntPtr]::Zero)
    if ($matches.Count -gt 0) {
        return $matches[0]
    }

    return [IntPtr]::Zero
}

function Test-WindowFocused {
    param(
        [IntPtr]$Handle,
        [UInt32]$FocusPid
    )

    $foreground = [WF]::GetForegroundWindow()
    if ($foreground -eq [IntPtr]::Zero) {
        return $false
    }

    if ($foreground -eq $Handle) {
        return $true
    }

    if ($FocusPid -eq 0) {
        return $false
    }

    $foregroundPid = 0
    [void][WF]::GetWindowThreadProcessId($foreground, [ref]$foregroundPid)
    return ($foregroundPid -eq $FocusPid)
}

function Resolve-TargetHwnd {
    param(
        [UInt64]$RawHwnd,
        [UInt32]$HintPid
    )

    if ($RawHwnd -ne 0) {
        $candidate = [IntPtr]::new([Int64]$RawHwnd)
        if ([WF]::IsWindow($candidate)) {
            return $candidate
        }
    }

    if ($HintPid -ne 0) {
        $proc = Get-Process -Id $HintPid -ErrorAction SilentlyContinue
        if ($proc) {
            $proc.Refresh()
            if ($proc.MainWindowHandle -ne 0) {
                return [IntPtr]::new([Int64]$proc.MainWindowHandle)
            }
        }

        $pidWindow = Find-WindowByPid -Pid $HintPid
        if ($pidWindow -ne [IntPtr]::Zero) {
            return $pidWindow
        }
    }

    $fallback = Get-Process -Name "Supreme","supreme_v1.035" -ErrorAction SilentlyContinue |
        Sort-Object StartTime -Descending |
        Select-Object -First 1
    if ($fallback) {
        $fallback.Refresh()
        if ($fallback.MainWindowHandle -ne 0) {
            return [IntPtr]::new([Int64]$fallback.MainWindowHandle)
        }

        $fallbackWindow = Find-WindowByPid -Pid ([UInt32]$fallback.Id)
        if ($fallbackWindow -ne [IntPtr]::Zero) {
            return $fallbackWindow
        }
    }

    return [IntPtr]::Zero
}

function Focus-TargetWindow {
    param(
        [IntPtr]$Handle,
        [UInt32]$HintPid,
        [int]$Attempts,
        [int]$DelayMs
    )

    if ($Handle -eq [IntPtr]::Zero -or -not [WF]::IsWindow($Handle)) {
        return $false
    }

    $windowPid = 0
    $windowTid = [WF]::GetWindowThreadProcessId($Handle, [ref]$windowPid)
    if ($windowTid -eq 0) {
        return $false
    }

    $resolvedPid = if ($HintPid -ne 0) { $HintPid } else { $windowPid }

    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        if (Test-WindowFocused -Handle $Handle -FocusPid $resolvedPid) {
            return $true
        }

        [void][WF]::AllowSetForegroundWindow(-1)
        [WF]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
        [WF]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 40

        $callerTid = [WF]::GetCurrentThreadId()
        $foreground = [WF]::GetForegroundWindow()
        $foregroundPid = 0
        $foregroundTid = if ($foreground -ne [IntPtr]::Zero) {
            [WF]::GetWindowThreadProcessId($foreground, [ref]$foregroundPid)
        } else {
            0
        }
        $attachedForeground = $false
        $attachedTarget = $false
        try {
            if ($foregroundTid -ne 0 -and $foregroundTid -ne $callerTid) {
                $attachedForeground = [WF]::AttachThreadInput($callerTid, $foregroundTid, $true)
            }
            if ($windowTid -ne 0 -and $windowTid -ne $callerTid) {
                $attachedTarget = [WF]::AttachThreadInput($callerTid, $windowTid, $true)
            }
            [void][WF]::ShowWindowAsync($Handle, 9)
            [void][WF]::BringWindowToTop($Handle)
            [void][WF]::SetForegroundWindow($Handle)
        } finally {
            if ($attachedTarget) {
                [void][WF]::AttachThreadInput($callerTid, $windowTid, $false)
            }
            if ($attachedForeground) {
                [void][WF]::AttachThreadInput($callerTid, $foregroundTid, $false)
            }
        }

        Start-Sleep -Milliseconds $DelayMs
        [void][WF]::SetForegroundWindow($Handle)
        Start-Sleep -Milliseconds $DelayMs

        if (Test-WindowFocused -Handle $Handle -FocusPid $resolvedPid) {
            return $true
        }
    }

    return (Test-WindowFocused -Handle $Handle -FocusPid $resolvedPid)
}

$targetHwnd = Resolve-TargetHwnd -RawHwnd $Hwnd -HintPid $TargetPid
if ($targetHwnd -eq [IntPtr]::Zero) {
    Write-Error "Unable to resolve a valid Supreme window handle."
    exit 1
}

if ($TargetPid -eq 0) {
    $resolvedPid = 0
    [void][WF]::GetWindowThreadProcessId($targetHwnd, [ref]$resolvedPid)
    $TargetPid = $resolvedPid
}

if (Focus-TargetWindow -Handle $targetHwnd -HintPid $TargetPid -Attempts $Retries -DelayMs $SettleMs) {
    exit 0
}

Write-Error ("Failed to focus hwnd={0} pid={1}" -f $targetHwnd, $TargetPid)
exit 1
