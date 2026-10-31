<#
    restore_db.ps1  —  Restore ibdms_db from a mysqldump .sql file (XAMPP / MariaDB)

    Usage:
        # restore the most recent backup
        powershell -ExecutionPolicy Bypass -File restore_db.ps1

        # restore a specific file
        powershell -ExecutionPolicy Bypass -File restore_db.ps1 -File ..\backups\ibdms_db_20261031_190000.sql

    WARNING: this overwrites the current contents of the target database with the
    dump's contents. You will be asked to confirm unless you pass -Force.
#>

param(
    [string]$File     = "",                       # dump to restore; default = newest in backups\
    [string]$DbUser   = "root",
    [string]$DbPass   = "",
    [string]$DbHost   = "127.0.0.1",
    [int]   $DbPort   = 3306,
    [string]$XamppBin = "C:\xampp\mysql\bin",
    [switch]$Force
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$BackupDir = Join-Path (Split-Path -Parent $ScriptDir) "backups"

if ($File -eq "") {
    $newest = Get-ChildItem $BackupDir -Filter "*.sql" -ErrorAction SilentlyContinue |
              Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $newest) { Write-Error "No .sql backups found in $BackupDir. Pass -File explicitly."; exit 1 }
    $File = $newest.FullName
}
if (-not (Test-Path $File)) { Write-Error "Backup file not found: $File"; exit 1 }

$mysql = Join-Path $XamppBin "mysql.exe"
if (-not (Test-Path $mysql)) { Write-Error "mysql.exe not found at $mysql."; exit 1 }

$sizeKB = [math]::Round((Get-Item $File).Length / 1KB, 1)
Write-Host "About to restore: $File ($sizeKB KB)" -ForegroundColor Yellow
Write-Host "This OVERWRITES matching databases/tables with the dump's contents." -ForegroundColor Yellow

if (-not $Force) {
    $ans = Read-Host "Type 'yes' to continue"
    if ($ans -ne "yes") { Write-Host "Cancelled."; exit 0 }
}

if ($DbPass -ne "") { $env:MYSQL_PWD = $DbPass }
# The dump created with --databases carries its own CREATE DATABASE/USE, so no DB arg needed.
# Feed the file to mysql via cmd input redirection so bytes are read verbatim
# (no PowerShell decode/re-encode, which could corrupt utf8mb4 characters).
# Password (if any) is passed through MYSQL_PWD, which the child cmd inherits —
# never on the command line, so it stays out of the process list.
$cmd = "`"$mysql`" --host=$DbHost --port=$DbPort --user=$DbUser --default-character-set=utf8mb4 < `"$File`""
& cmd.exe /c $cmd
$code = $LASTEXITCODE
if ($DbPass -ne "") { Remove-Item Env:\MYSQL_PWD -ErrorAction SilentlyContinue }

if ($code -ne 0) { Write-Error "Restore FAILED (mysql exit $code). Is MySQL running in XAMPP?"; exit 1 }
Write-Host "Restore complete." -ForegroundColor Green
