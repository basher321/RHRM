<#
.SYNOPSIS
    Runs ruff and the backend tests (pytest).

.DESCRIPTION
    Runs "ruff check" and then pytest in backend\ with D:\RHRM\.venv. The tests connect
    as rakub_app using RAKUB_TEST_DB_DSN (from the environment or the project .env);
    every test rolls back what it does. Extra arguments are passed to pytest.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File backend\tools\test.ps1
    powershell -ExecutionPolicy Bypass -File backend\tools\test.ps1 -k b06 -v
#>
[CmdletBinding()]
param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$PytestArgs = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$BackendDir = Split-Path -Parent $PSScriptRoot
$RepoDir    = Split-Path -Parent $BackendDir
$Python     = Join-Path $RepoDir '.venv\Scripts\python.exe'

if (-not (Test-Path $Python)) {
    Write-Error "Python not found at $Python. Run backend\tools\setup.ps1 first."
    exit 1
}

Push-Location $BackendDir
try {
    Write-Output '== ruff check'
    & $Python -m ruff check .
    if ($LASTEXITCODE -ne 0) {
        Write-Output 'ruff found problems; tests not run.'
        exit $LASTEXITCODE
    }
    Write-Output '== pytest'
    & $Python -m pytest @PytestArgs
    exit $LASTEXITCODE
} finally {
    Pop-Location
}
