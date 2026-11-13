<#
.SYNOPSIS
    Applies new database migrations to rakub_hr_dev as rakub_owner.

.DESCRIPTION
    Runs db/migrations/*.sql in filename order. Files already recorded in
    hr.schema_migrations are skipped. If an applied file has changed since it was
    applied (SHA-256 differs), the script stops before applying anything.
    The password comes from pgpass.conf; the script never asks for or prints it.

.PARAMETER Seed
    Also runs db/seed/*.sql in filename order after the migrations.

.PARAMETER Sample
    Also runs db/seed/sample/*.sql (development-only sample data) in filename order
    after the normal seed. Sample data needs the seed data, so on a fresh database
    use it together with -Seed.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File db\tools\migrate.ps1
    powershell -ExecutionPolicy Bypass -File db\tools\migrate.ps1 -Seed
    powershell -ExecutionPolicy Bypass -File db\tools\migrate.ps1 -Seed -Sample
#>
[CmdletBinding()]
param(
    [switch]$Seed,
    [switch]$Sample
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$DbHost = 'localhost'
$DbPort = '5432'
$DbName = 'rakub_hr_dev'
$DbUser = 'rakub_owner'

$DbRoot        = Split-Path -Parent $PSScriptRoot
$MigrationsDir = Join-Path $DbRoot 'migrations'
$SeedDir       = Join-Path $DbRoot 'seed'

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

function Invoke-Psql {
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [string]$InputText
    )
    $all = @('-X', '-w', '-h', $DbHost, '-p', $DbPort, '-U', $DbUser, '-d', $DbName,
             '-v', 'ON_ERROR_STOP=1') + $Arguments
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if ($PSBoundParameters.ContainsKey('InputText')) {
            $output = $InputText | & $Psql @all 2>&1
        } else {
            $output = & $Psql @all 2>&1
        }
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prev
    }
    # Blank stderr lines arrive as a bare RemoteException; drop them.
    $lines = @($output | ForEach-Object { $_.ToString() } |
        Where-Object { $_ -ne 'System.Management.Automation.RemoteException' })
    return [pscustomobject]@{ ExitCode = $code; Output = $lines }
}

$prevEncoding = $env:PGCLIENTENCODING
$env:PGCLIENTENCODING = 'UTF8'
try {
    # Which migrations are already applied? (Before 001 the table does not exist.)
    $check = Invoke-Psql -Arguments @('-A', '-t', '-c', "SELECT to_regclass('hr.schema_migrations') IS NOT NULL")
    if ($check.ExitCode -ne 0) {
        Stop-WithError "Cannot connect to $DbName as $DbUser. Check that PostgreSQL is running and pgpass.conf has an entry for $DbUser." $check.Output
    }
    $tableExists = (($check.Output -join '').Trim() -eq 't')

    $applied = @{}
    if ($tableExists) {
        $r = Invoke-Psql -Arguments @('-A', '-t', '-F', ',', '-c', 'SELECT filename, checksum_sha256 FROM hr.schema_migrations ORDER BY filename')
        if ($r.ExitCode -ne 0) { Stop-WithError 'Cannot read hr.schema_migrations.' $r.Output }
        foreach ($line in $r.Output) {
            if ($line.Trim() -eq '') { continue }
            $parts = $line.Split(',')
            $applied[$parts[0]] = $parts[1]
        }
    }

    $files = @(Get-ChildItem -Path $MigrationsDir -Filter '*.sql' -File | Sort-Object Name)

    # Validate names and checksums before applying anything.
    $hashes = @{}
    foreach ($f in $files) {
        if ($f.Name -notmatch '^\d{3}_[a-z0-9_]+\.sql$') {
            Stop-WithError "Migration file name must look like 001_name.sql: $($f.Name)"
        }
        $hash = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        $hashes[$f.Name] = $hash
        if ($applied.ContainsKey($f.Name) -and $applied[$f.Name] -ne $hash) {
            Stop-WithError "Migration $($f.Name) was changed after it was applied (checksum differs). Add a new migration instead of editing an applied one."
        }
    }

    foreach ($f in $files) {
        if ($applied.ContainsKey($f.Name)) {
            Write-Output "SKIPPED  $($f.Name)"
            continue
        }
        $r = Invoke-Psql -Arguments @('-q', '-1', '-f', $f.FullName)
        if ($r.ExitCode -ne 0) {
            Write-Output "FAILED   $($f.Name)"
            Stop-WithError "Migration $($f.Name) failed. Nothing from this file was applied." $r.Output
        }
        $sql = "INSERT INTO hr.schema_migrations (filename, checksum_sha256) VALUES ('$($f.Name)', '$($hashes[$f.Name])');"
        $rec = Invoke-Psql -Arguments @('-q', '-f', '-') -InputText $sql
        if ($rec.ExitCode -ne 0) {
            Write-Output "FAILED   $($f.Name)"
            Stop-WithError "Migration $($f.Name) was applied but could not be recorded in hr.schema_migrations." $rec.Output
        }
        Write-Output "APPLIED  $($f.Name)"
    }

    if ($Seed) {
        $seedFiles = @(Get-ChildItem -Path $SeedDir -Filter '*.sql' -File | Sort-Object Name)
        foreach ($f in $seedFiles) {
            $r = Invoke-Psql -Arguments @('-q', '-1', '-f', $f.FullName)
            if ($r.ExitCode -ne 0) {
                Write-Output "FAILED   seed/$($f.Name)"
                Stop-WithError "Seed file $($f.Name) failed." $r.Output
            }
            Write-Output "SEEDED   seed/$($f.Name)"
        }
    }

    if ($Sample) {
        $sampleFiles = @(Get-ChildItem -Path (Join-Path $SeedDir 'sample') -Filter '*.sql' -File | Sort-Object Name)
        foreach ($f in $sampleFiles) {
            $r = Invoke-Psql -Arguments @('-q', '-1', '-f', $f.FullName)
            if ($r.ExitCode -ne 0) {
                Write-Output "FAILED   seed/sample/$($f.Name)"
                Stop-WithError "Sample file $($f.Name) failed." $r.Output
            }
            Write-Output "SAMPLED  seed/sample/$($f.Name)"
        }
    }
} finally {
    $env:PGCLIENTENCODING = $prevEncoding
}

exit 0
