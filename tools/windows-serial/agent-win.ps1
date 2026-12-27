# agent-win.ps1
# Command channel over USB CDC-ACM (phone <-> Windows).
# Run in an ELEVATED PowerShell:
#   powershell -ep bypass -File agent-win.ps1
# Optional: pass a COM port as the first argument.
#
# Protocol (serial, LF-terminated):
#   phone -> PC : command line
#   PC -> phone : "[start] <cmd>" ... output ... "[<seconds>s]"
#
# Isolation: each command runs in its own runspace, so variables in the
# command (e.g. $p) cannot overwrite the agent's own state.
# Timeout: a command that runs longer than $TimeoutSec is stopped, reported
# as TIMEOUT, and the channel keeps working.
#
# The process runs only as long as this window stays open.

$ErrorActionPreference = 'Continue'

$TimeoutSec = 180

$com = $null
if ($args.Count -ge 1) { $com = $args[0] }
if (-not $com) {
    $ports = Get-CimInstance Win32_PnPEntity |
             Where-Object { $_.Name -match '\(COM\d+\)' }
    # Prefer the phone's USB serial device (Google VID 18D1) over other
    # USB-serial adapters (e.g. CH340 also matches "USB" in its name),
    # then any USB serial device, then any port.
    $dev = $ports | Where-Object { $_.PNPDeviceID -match 'VID_18D1' } | Select-Object -First 1
    if (-not $dev) { $dev = $ports | Where-Object { $_.Name -match 'USB' } | Select-Object -First 1 }
    if (-not $dev) { $dev = $ports | Select-Object -First 1 }
    if ($dev) { $com = [regex]::Match($dev.Name, 'COM\d+').Value }
}
if (-not $com) {
    Write-Host "No serial port found. Pass the COM port explicitly."
    exit 1
}

Write-Host "Serial agent on $com (elevated: $([bool](([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))))"

$p = New-Object System.IO.Ports.SerialPort(
    $com, 115200,
    [System.IO.Ports.Parity]::None, 8,
    [System.IO.Ports.StopBits]::One)
$p.Encoding = [System.Text.Encoding]::UTF8
$p.NewLine = "`n"
$p.ReadTimeout = 500
try {
    $p.Open()
} catch {
    Write-Host "Cannot open ${com}: $($_.Exception.Message)"
    exit 1
}

$p.WriteLine("AGENT_READY $com")
$p.WriteLine("AGENT_VERSION 2 (runspace + timeout)")

# Dedicated runspace: commands execute here, isolated from agent state.
$rs = [runspacefactory]::CreateRunspace()
$rs.Open()
$ps = [powershell]::Create()
$ps.Runspace = $rs

while ($true) {
    try {
        $cmd = $p.ReadLine()
    } catch {
        Start-Sleep -Milliseconds 200
        continue
    }
    if ($null -eq $cmd) { continue }
    $cmd = $cmd.Trim()
    if (-not $cmd) { continue }
    if ($cmd -eq 'EXIT') { break }

    $p.WriteLine("[start] $cmd")
    $t0 = Get-Date
    $out = ''

    try {
        $ps.Commands.Clear()
        $ps.Streams.Error.Clear()
        [void]$ps.AddScript($cmd)
        $h = $ps.BeginInvoke()
        if ($h.AsyncWaitHandle.WaitOne($TimeoutSec * 1000)) {
            $res = $ps.EndInvoke($h)
            $errText = ($ps.Streams.Error | Out-String)
            $out = (($res | Out-String) + $errText)
        } else {
            try { $ps.Stop() } catch {}
            $out = "TIMEOUT: command exceeded ${TimeoutSec}s and was stopped.`n"
            # A stopped PowerShell instance cannot be reused.
            try { $ps.Dispose() } catch {}
            $ps = [powershell]::Create()
            $ps.Runspace = $rs
        }
    } catch {
        $out = ($_ | Out-String)
        try { $ps.Stop() } catch {}
        try { $ps.Dispose() } catch {}
        try {
            $ps = [powershell]::Create()
            $ps.Runspace = $rs
        } catch {
            $rs = [runspacefactory]::CreateRunspace()
            $rs.Open()
            $ps = [powershell]::Create()
            $ps.Runspace = $rs
        }
    }

    if ([string]::IsNullOrWhiteSpace($out)) { $out = "(no output)`n" }
    $dt = [math]::Round(((Get-Date) - $t0).TotalSeconds, 2)
    $p.Write($out)
    $p.WriteLine("[${dt}s]")
}

$p.Close()
