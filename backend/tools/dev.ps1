<#
.SYNOPSIS
    Starts the backend development server (uvicorn) on http://127.0.0.1:8000.

.DESCRIPTION
    Runs app.main:create_app from D:\RHRM\.venv. Settings come from the environment and
    the project .env (see backend\.env.example). On Windows the asyncio selector event
    loop is used, because psycopg's async driver cannot run on the default Proactor
    loop. Stop the server with Ctrl+C.
    Open http://127.0.0.1:8000/api/v1/health/ready to check the database, and
    http://127.0.0.1:8000/api/docs for the API documentation (development only).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File backend\tools\dev.ps1
    powershell -ExecutionPolicy Bypass -File backend\tools\dev.ps1 -Port 8001
#>
[CmdletBinding()]
param(
    [string]$BindHost = '127.0.0.1',
    [int]$Port = 8000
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

# Python code passed to -c; single quotes only (Windows PowerShell 5.1 strips double
# quotes from native-command arguments).
$ServerCode = @'
import asyncio
import sys

import uvicorn

if sys.platform == 'win32':
    asyncio.set_event_loop_policy(asyncio.WindowsSelectorEventLoopPolicy())

config = uvicorn.Config(
    'app.main:create_app',
    factory=True,
    host=sys.argv[1],
    port=int(sys.argv[2]),
    access_log=False,
    log_config=None,
)
asyncio.run(uvicorn.Server(config).serve())
'@

Push-Location $BackendDir
try {
    & $Python -c $ServerCode $BindHost $Port
    exit $LASTEXITCODE
} finally {
    Pop-Location
}
