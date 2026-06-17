param(
    [string]$TaskName = "Project Pulse Daily Refresh",
    [string]$At = "7:00AM"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scanner = Join-Path $PSScriptRoot "Update-ProjectPulse.ps1"
if (-not (Test-Path -LiteralPath $scanner -PathType Leaf)) {
    throw "Scanner not found: $scanner"
}

$time = [datetime]::Parse($At)
$action = New-ScheduledTaskAction `
    -Execute "powershell.exe" `
    -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$scanner`""

$trigger = New-ScheduledTaskTrigger -Daily -At $time
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $action `
    -Trigger $trigger `
    -Settings $settings `
    -Description "Read-only Project Pulse scan and dashboard refresh." `
    -Force | Out-Null

Write-Host "Registered scheduled task '$TaskName' for $($time.ToShortTimeString())."

