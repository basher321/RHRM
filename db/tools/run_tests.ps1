<#
.SYNOPSIS
    Runs the database tests (db/tests/t*.sql) as rakub_app.

.DESCRIPTION
    Runs each test file in filename order with ON_ERROR_STOP=1 and stops at the first
    failure. Every test rolls back its own changes. Run migrate.ps1 -Seed first.
    The password comes from pgpass.conf; the script never asks for or prints it.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File db\tools\run_tests.ps1
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$DbHost = 'localhost'
$DbPort = '5432'
$DbName = 'rakub_hr_dev'
$DbUser = 'rakub_app'

$TestsDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'tests'

function Stop-WithError([string]$Message, [string[]]$Detail = @()) {
    foreach ($line in $Detail) { [Console]::Error.WriteLine("    $line") }
    [Console]::Error.WriteLine("ERROR: $Message")
    exit 1
}

function Resolve-Psql {
    $cmd = Get-Command psql -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    $found = Get-ChildItem -Path (Join-Path $env:ProgramFiles 'PostgreSQL\*\bin\psql.exe') -ErrorAction SilentlyContinue |
        Sort-Object { [int](($_.Directory.Parent.Name -replace '\D', '') + '0') } -Descending |
        Select-Object -First 1
    if ($found) { return $found.FullName }
    Stop-WithError 'psql not found. Add the PostgreSQL bin folder to PATH.'
}

$Psql = Resolve-Psql

$files = @(Get-ChildItem -Path $TestsDir -Filter 't*.sql' -File | Sort-Object Name)
if ($files.Count -eq 0) { Stop-WithError "No test files found in $TestsDir" }

$prevEncoding = $env:PGCLIENTENCODING
$env:PGCLIENTENCODING = 'UTF8'
try {
    foreach ($f in $files) {
        $psqlArgs = @('-X', '-w', '-q', '-h', $DbHost, '-p', $DbPort, '-U', $DbUser, '-d', $DbName,
                      '-v', 'ON_ERROR_STOP=1', '-f', $f.FullName)
        $prev = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $output = & $Psql @psqlArgs 2>&1
            $code = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $prev
        }
        # Blank stderr lines arrive as a bare RemoteException; drop them.
        $lines = @($output | ForEach-Object { $_.ToString() } |
            Where-Object { $_ -ne 'System.Management.Automation.RemoteException' })
        if ($code -ne 0) {
            Stop-WithError "Test $($f.Name) FAILED." $lines
        }
        foreach ($line in $lines) { Write-Output $line }
    }
} finally {
    $env:PGCLIENTENCODING = $prevEncoding
}

Write-Output 'ALL TESTS PASSED'
exit 0
