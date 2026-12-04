<#
.SYNOPSIS
    Starts the backend development server (uvicorn) on http://127.0.0.1:8000.

.DESCRIPTION
    Runs app.main:create_app from D:\RHRM\.venv through tools\dev_server.py.
    Settings come from the environment and the project .env (see backend\.env.example).
    Any required setting missing from both gets a development-only value for this run
    (local rakub_hr_dev database as rakub_app, a random session secret, and the file store
    D:\RHRM_files, created if missing); nothing is written to .env and no value is printed.
    On Windows the asyncio selector event loop is used, because psycopg's async driver
    cannot run on the default Proactor loop. Stop the server with Ctrl+C.
    Open http://127.0.0.1:8000/api/v1/health/ready to check the database, and
    http://127.0.0.1:8000/api/docs for the API documentation (development only).

.PARAMETER Reload
    Restarts the server automatically when a file in the backend app folder changes.

.PARAMETER SetSuperadminPassword
    Instead of starting the server, sets the first superadmin password (asks for it twice).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File backend\tools\dev.ps1
    powershell -ExecutionPolicy Bypass -File backend\tools\dev.ps1 -Reload
    powershell -ExecutionPolicy Bypass -File backend\tools\dev.ps1 -Port 8001
    powershell -ExecutionPolicy Bypass -File backend\tools\dev.ps1 -SetSuperadminPassword
#>
[CmdletBinding()]
param(
    [string]$BindHost = '127.0.0.1',
    [int]$Port = 8000,
    [switch]$Reload,
    [switch]$SetSuperadminPassword
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$BackendDir = Split-Path -Parent $PSScriptRoot
$RepoDir    = Split-Path -Parent $BackendDir
$Python     = Join-Path $RepoDir '.venv\Scripts\python.exe'
$Launcher   = Join-Path $PSScriptRoot 'dev_server.py'

if (-not (Test-Path $Python)) {
    Write-Error "Python not found at $Python. Run backend\tools\setup.ps1 first."
    exit 1
}

Push-Location $BackendDir
try {
    if ($SetSuperadminPassword) {
        & $Python $Launcher 'set-superadmin-password'
    } else {
        $ServeArgs = @('serve', $BindHost, $Port)
        if ($Reload) { $ServeArgs += '--reload' }
        & $Python $Launcher @ServeArgs
    }
    exit $LASTEXITCODE
} finally {
    Pop-Location
}
