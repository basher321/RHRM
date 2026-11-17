<#
.SYNOPSIS
    Installs the backend's Python packages into the project virtual environment.

.DESCRIPTION
    Uses the existing virtual environment D:\RHRM\.venv (Python 3.12) and the project
    requirements file D:\RHRM\requirements.txt. If .venv does not exist yet, it offers
    to create it with the Python 3.12 launcher (py -3.12). Before running pip it shows
    exactly what it will install and asks for confirmation; nothing is installed
    without a "y".

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File backend\tools\setup.ps1
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$BackendDir   = Split-Path -Parent $PSScriptRoot
$RepoDir      = Split-Path -Parent $BackendDir
$VenvDir      = Join-Path $RepoDir '.venv'
$Python       = Join-Path $VenvDir 'Scripts\python.exe'
$Requirements = Join-Path $RepoDir 'requirements.txt'

function Confirm-Step([string]$Question) {
    $answer = Read-Host "$Question [y/N]"
    return ($answer -match '^(y|yes)$')
}

if (-not (Test-Path $Requirements)) {
    Write-Error "Requirements file not found: $Requirements"
    exit 1
}

if (-not (Test-Path $Python)) {
    Write-Output "No virtual environment found at $VenvDir."
    Write-Output "It would be created with: py -3.12 -m venv `"$VenvDir`""
    if (-not (Confirm-Step 'Create the virtual environment now?')) {
        Write-Output 'Nothing was changed.'
        exit 1
    }
    & py -3.12 -m venv $VenvDir
    if ($LASTEXITCODE -ne 0) { Write-Error 'Creating the virtual environment failed.'; exit 1 }
}

Write-Output "Python: $Python"
& $Python --version
Write-Output ''
Write-Output "pip will install these packages from $Requirements :"
Get-Content $Requirements | Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' } |
    ForEach-Object { Write-Output "    $_" }
Write-Output ''
Write-Output "Command: `"$Python`" -m pip install -r `"$Requirements`""

if (-not (Confirm-Step 'Install these packages into .venv now?')) {
    Write-Output 'Nothing was installed.'
    exit 1
}

& $Python -m pip install -r $Requirements
exit $LASTEXITCODE
