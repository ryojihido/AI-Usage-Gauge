param(
    [string]$TaskName = 'AIUsageGaugeAutoStart'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop | Out-Null
Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false

"Removed scheduled task: $TaskName"
