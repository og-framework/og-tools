# SPDX-License-Identifier: MPL-2.0
function Move-OgProcessWindow {
    <#
    .SYNOPSIS
        Waits for a started process's main window and places it in a row slot, for programs that take no window position
        argument.

    .DESCRIPTION
        Polls the process's MainWindowHandle every 250 ms until it is set. The window then goes to
        X = Slot * (its own width + Gap), Y = the -Y parameter, by SetWindowPos (position only: the size, the Z order and the focus are kept),
        so windows of one size line up side by side whatever the display scaling.

        A program may still move its window while it starts (measured: a Bevy window was moved back to the system's
        cascade position after an early move), so the position is checked every 250 ms and applied again until it has
        held for -SettleSeconds. It gives up with a warning when the process exits or the window has not settled within
        -TimeoutSeconds. A console window is not the process's own window, so a console program's window is found once it
        creates one.

    .PARAMETER Process
        The process, as Start-Process -PassThru returns it.

    .PARAMETER Slot
        The window's place in the row: 0 is the left edge of the screen.

    .PARAMETER Y
        The window's top edge, in screen pixels. Default: 40.

    .PARAMETER Gap
        Pixels between two windows of the row. Default: 10.

    .PARAMETER SettleSeconds
        How long the window must stay where it was put. Default: 2.

    .PARAMETER TimeoutSeconds
        How long to wait for the window and for it to settle. Default: 30.

    .OUTPUTS
        [bool] whether the window was placed and stayed there.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [System.Diagnostics.Process] $Process,
        [Parameter(Mandatory)] [ValidateRange(0, 64)] [int] $Slot,
        [int] $Y = 40,
        [ValidateRange(0, 1000)] [int] $Gap = 10,
        [ValidateRange(0, 60)] [double] $SettleSeconds = 2,
        [ValidateRange(1, 600)] [int] $TimeoutSeconds = 30
    )

    if (-not ('OgFramework.WindowPlacement' -as [type])) {
        Add-Type -Namespace OgFramework -Name WindowPlacement -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
[DllImport("user32.dll", SetLastError = true)]
public static extern bool SetWindowPos(System.IntPtr hWnd, System.IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
[DllImport("user32.dll")]
public static extern bool GetWindowRect(System.IntPtr hWnd, out RECT rect);
'@
    }

    $noSizeNoZOrderNoActivate = 0x0001 -bor 0x0004 -bor 0x0010
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    $heldSince = $null
    while ([datetime]::UtcNow -lt $deadline) {
        $Process.Refresh()
        if ($Process.HasExited) {
            Write-Warning "Move-OgProcessWindow: process $($Process.Id) exited before its window was placed."
            return $false
        }
        $handle = $Process.MainWindowHandle
        $rect = New-Object OgFramework.WindowPlacement+RECT
        if ($handle -ne [System.IntPtr]::Zero -and [OgFramework.WindowPlacement]::GetWindowRect($handle, [ref]$rect)) {
            $x = $Slot * (($rect.Right - $rect.Left) + $Gap)
            if ($rect.Left -eq $x -and $rect.Top -eq $Y) {
                if (-not $heldSince) { $heldSince = [datetime]::UtcNow }
                if (([datetime]::UtcNow - $heldSince).TotalSeconds -ge $SettleSeconds) { return $true }
            }
            else {
                $heldSince = $null
                [void][OgFramework.WindowPlacement]::SetWindowPos($handle, [System.IntPtr]::Zero, $x, $Y, 0, 0, $noSizeNoZOrderNoActivate)
            }
        }
        Start-Sleep -Milliseconds 250
    }
    Write-Warning "Move-OgProcessWindow: the window of process $($Process.Id) was not placed within $TimeoutSeconds s; it was left where it is."
    $false
}
