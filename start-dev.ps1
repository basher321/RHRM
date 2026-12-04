<#
.SYNOPSIS
    Starts the RAKUB HR Payroll development backend and frontend.

.DESCRIPTION
    Opens two PowerShell windows:
      "RHRM Backend"  - API on http://127.0.0.1:8000 (restarts itself when backend code changes)
      "RHRM Frontend" - website on http://localhost:3000
    then opens the website in the browser. To stop the software, close those two windows
    (or press Ctrl+C in each).

.EXAMPLE
    cd D:\RHRM
    .\start-dev.ps1
#>
[CmdletBinding()]
param(
    [switch]$NoBrowser
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Root     = $PSScriptRoot
$Backend  = Join-Path $Root 'backend\tools\dev.ps1'
$Frontend = Join-Path $Root 'frontend'

foreach ($port in 8000, 3000) {
    if (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue) {
        Write-Warning "Port $port is already in use - the software may already be running. Close its window first."
    }
}

Start-Process powershell -WorkingDirectory $Root -ArgumentList @(
    '-NoExit', '-ExecutionPolicy', 'Bypass', '-Command',
    "`$Host.UI.RawUI.WindowTitle = 'RHRM Backend'; & '$Backend' -Reload"
)
Start-Process powershell -WorkingDirectory $Frontend -ArgumentList @(
    '-NoExit', '-ExecutionPolicy', 'Bypass', '-Command',
    "`$Host.UI.RawUI.WindowTitle = 'RHRM Frontend'; npm run dev"
)

Write-Output 'Starting RAKUB HR Payroll: two windows opened (RHRM Backend, RHRM Frontend).'
if (-not $NoBrowser) {
    Write-Output 'The website opens in your browser in about 20 seconds...'
    Start-Sleep -Seconds 20
    Start-Process 'http://localhost:3000'
}
Write-Output 'To stop: close the two windows.'
