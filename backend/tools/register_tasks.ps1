<#
.SYNOPSIS
    Creates the Windows scheduled tasks for the RAKUB HRMS jobs and backups (spec 42).

.DESCRIPTION
    Shows every task it will create (name, schedule, command, run-as account) and asks
    for confirmation before calling Register-ScheduledTask. Nothing is changed when the
    answer is not "yes".

    Tasks are created in the Task Scheduler folder "\RAKUB HRMS\" and run whether or not
    a user is logged on, as -RunAsUser (asked for its Windows password when registering;
    the password is given to Task Scheduler only and never stored by this script). That
    account needs: read access to the application folder, the RAKUB_* environment
    variables (or the .env file), and a pgpass.conf in its own profile with the
    rakub_app and rakub_owner entries.

    Times are the server's local time, which must be Asia/Dhaka (UTC+6).
    Existing tasks with the same name are replaced (only with -Replace).

    The schedule matches backend/app/jobs/registry.py; change both together.

.PARAMETER RunAsUser
    The Windows account the tasks run as, e.g. RAKUB\svc_hrms.

.PARAMETER Python
    python.exe of the application's virtual environment (default: <repo>\.venv\Scripts\python.exe).

.PARAMETER Replace
    Replace tasks that already exist instead of stopping.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File backend\tools\register_tasks.ps1 -RunAsUser RAKUB\svc_hrms
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$RunAsUser,
    [string]$Python = '',
    [switch]$Replace
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$BackendDir = Split-Path -Parent $PSScriptRoot
$RepoDir    = Split-Path -Parent $BackendDir
if (-not $Python) { $Python = Join-Path $RepoDir '.venv\Scripts\python.exe' }
if (-not (Test-Path $Python)) { Write-Error "Python not found at $Python"; exit 1 }

$TaskFolder = '\RAKUB HRMS\'

# Name, kind (daily | weekly | monthly | yearly), time, arguments
$Tasks = @(
    @{ Name = 'job refresh_current'; Kind = 'daily';   Time = '00:30'; Args = '-m app.jobs refresh_current' },
    @{ Name = 'job prl_retirement';  Kind = 'daily';   Time = '00:40'; Args = '-m app.jobs prl_retirement' },
    @{ Name = 'job attendance';      Kind = 'daily';   Time = '01:00'; Args = '-m app.jobs attendance' },
    @{ Name = 'job health';          Kind = 'daily';   Time = '01:30'; Args = '-m app.jobs health' },
    @{ Name = 'job cleanup';         Kind = 'daily';   Time = '02:00'; Args = '-m app.jobs cleanup' },
    @{ Name = 'job leave_accrual';   Kind = 'monthly'; Time = '02:30'; Args = '-m app.jobs leave_accrual' },
    @{ Name = 'job welfare_monthly'; Kind = 'monthly'; Time = '02:45'; Args = '-m app.jobs welfare_monthly' },
    @{ Name = 'job loan_interest';   Kind = 'monthly'; Time = '03:00'; Args = '-m app.jobs loan_interest' },
    @{ Name = 'job casual_year';     Kind = 'yearly';  Time = '03:15'; Args = '-m app.jobs casual_year' },
    @{ Name = 'job archive';         Kind = 'monthly'; Time = '04:00'; Args = '-m app.jobs archive' },
    @{ Name = 'backup run';          Kind = 'daily';   Time = '23:30'; Args = '-m app.backup run' },
    @{ Name = 'backup verify';       Kind = 'weekly';  Time = '05:00'; Args = '-m app.backup verify --latest' }
)

function Get-ScheduleText($t) {
    switch ($t.Kind) {
        'daily'   { "daily $($t.Time)" }
        'weekly'  { "Sunday $($t.Time)" }
        'monthly' { "1st of each month $($t.Time)" }
        'yearly'  { "1 January $($t.Time)" }
    }
}

function Get-TriggerXml($t) {
    $start = "2026-01-01T$($t.Time):00"
    switch ($t.Kind) {
        'daily'   { $inner = '<ScheduleByDay><DaysInterval>1</DaysInterval></ScheduleByDay>' }
        'weekly'  { $inner = '<ScheduleByWeek><WeeksInterval>1</WeeksInterval><DaysOfWeek><Sunday /></DaysOfWeek></ScheduleByWeek>' }
        'monthly' {
            $months = ('January','February','March','April','May','June','July','August','September','October','November','December' | ForEach-Object { "<$_ />" }) -join ''
            $inner = "<ScheduleByMonth><DaysOfMonth><Day>1</Day></DaysOfMonth><Months>$months</Months></ScheduleByMonth>"
        }
        'yearly'  { $inner = '<ScheduleByMonth><DaysOfMonth><Day>1</Day></DaysOfMonth><Months><January /></Months></ScheduleByMonth>' }
    }
    "<CalendarTrigger><StartBoundary>$start</StartBoundary><Enabled>true</Enabled>$inner</CalendarTrigger>"
}

function Get-TaskXml($t) {
    $esc = [System.Security.SecurityElement]
    @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>RAKUB HRMS: $($esc::Escape($t.Args))</Description></RegistrationInfo>
  <Triggers>$(Get-TriggerXml $t)</Triggers>
  <Principals><Principal id="Author"><UserId>$($esc::Escape($RunAsUser))</UserId><LogonType>Password</LogonType><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <StartWhenAvailable>true</StartWhenAvailable>
    <ExecutionTimeLimit>PT6H</ExecutionTimeLimit>
    <Enabled>true</Enabled>
  </Settings>
  <Actions Context="Author"><Exec>
    <Command>$($esc::Escape($Python))</Command>
    <Arguments>$($esc::Escape($t.Args))</Arguments>
    <WorkingDirectory>$($esc::Escape($BackendDir))</WorkingDirectory>
  </Exec></Actions>
</Task>
"@
}

Write-Output "These scheduled tasks will be created in Task Scheduler folder $TaskFolder"
Write-Output "Run as: $RunAsUser (whether or not the user is logged on)"
Write-Output "Command: $Python <arguments>   in $BackendDir"
Write-Output ''
$Tasks | ForEach-Object {
    [pscustomobject]@{ Task = $_.Name; Schedule = (Get-ScheduleText $_); Arguments = $_.Args }
} | Format-Table -AutoSize | Out-String | Write-Output

$existing = @($Tasks | Where-Object {
    Get-ScheduledTask -TaskPath $TaskFolder -TaskName $_.Name -ErrorAction SilentlyContinue
})
if ($existing.Count -gt 0 -and -not $Replace) {
    Write-Output ("Already registered: " + (($existing | ForEach-Object { $_.Name }) -join ', '))
    Write-Output 'Run again with -Replace to replace them. Nothing was changed.'
    exit 1
}

$answer = Read-Host 'Create these tasks? Type yes to continue'
if ($answer -ne 'yes') { Write-Output 'Nothing was changed.'; exit 0 }

$credential = Get-Credential -UserName $RunAsUser -Message 'Windows password of the account the tasks run as'
$password = $credential.GetNetworkCredential().Password

foreach ($t in $Tasks) {
    Register-ScheduledTask -TaskPath $TaskFolder -TaskName $t.Name -Xml (Get-TaskXml $t) `
        -User $RunAsUser -Password $password -Force:$Replace | Out-Null
    Write-Output "Created: $TaskFolder$($t.Name)"
}
$password = $null
Write-Output 'Done. Check them with: Get-ScheduledTask -TaskPath "\RAKUB HRMS\"'
