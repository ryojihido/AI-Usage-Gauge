param(
    [string]$TaskName = 'AIUsageGaugeAutoStart',

    [ValidateRange(0,600)]
    [int]$DelaySeconds = 30
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Quote-TaskArgument([string]$Value) {
    return '"' + ($Value -replace '"', '\"') + '"'
}

$gaugeScriptPath = Join-Path $PSScriptRoot 'Start-AIUsageGauge.ps1'
$launcherPath = Join-Path $PSScriptRoot 'Start-AIUsageGauge-hidden.vbs'

foreach ($requiredFile in @(
    @{ Label = 'AI Usage Gauge script'; Path = $gaugeScriptPath },
    @{ Label = 'AI Usage Gauge hidden launcher'; Path = $launcherPath }
)) {
    if (!(Test-Path -LiteralPath $requiredFile.Path -PathType Leaf)) {
        throw ("{0} was not found: {1}" -f $requiredFile.Label, $requiredFile.Path)
    }
}

Get-Command 'pwsh' -CommandType Application -ErrorAction Stop | Out-Null
$wscript = Get-Command 'wscript.exe' -CommandType Application -ErrorAction Stop | Select-Object -First 1

$principalUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $principalUser
$trigger.Delay = ('PT{0}S' -f $DelaySeconds)

$action = New-ScheduledTaskAction -Execute $wscript.Source -Argument (Quote-TaskArgument $launcherPath)
$settings = New-ScheduledTaskSettingsSet `
    -MultipleInstances IgnoreNew `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
$settings.StartWhenAvailable = $true
$principal = New-ScheduledTaskPrincipal `
    -UserId $principalUser `
    -LogonType Interactive `
    -RunLevel Limited

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $action `
    -Trigger $trigger `
    -Settings $settings `
    -Principal $principal `
    -Description 'Starts AI Usage Gauge at logon.' `
    -Force | Out-Null

Get-ScheduledTask -TaskName $TaskName | Select-Object TaskName, State
