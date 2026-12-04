<#
.SYNOPSIS
    Runs a manual backup now and verifies it (spec 42 C).

.DESCRIPTION
    Runs "python -m app.backup run --kind manual" and then "python -m app.backup verify
    --latest" in backend\. Needs RAKUB_BACKUP_DIR and RAKUB_BACKUP_DB_DSN (rakub_owner,
    password from pgpass.conf) in the environment or .env, and optionally RAKUB_PG_BIN
    and RAKUB_FILE_STORE_DIR.

    The backup only reads the database (pg_dump) and copies the file store into the
    backup folder; it never changes or restores the live database. Retention may delete
    old backup folders inside RAKUB_BACKUP_DIR (never anything else).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File backend\tools\backup_now.ps1
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$BackendDir = Split-Path -Parent $PSScriptRoot
$RepoDir    = Split-Path -Parent $BackendDir
$Python     = Join-Path $RepoDir '.venv\Scripts\python.exe'
if (-not (Test-Path $Python)) { Write-Error "Python not found at $Python"; exit 1 }

Push-Location $BackendDir
try {
    Write-Output '== backup (manual)'
    & $Python -m app.backup run --kind manual
    if ($LASTEXITCODE -ne 0) { Write-Output 'Backup failed; see the message above.'; exit $LASTEXITCODE }
    Write-Output '== verify'
    & $Python -m app.backup verify --latest
    exit $LASTEXITCODE
} finally {
    Pop-Location
}
