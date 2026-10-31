<#
    backup_db.ps1  —  IBDMS database backup (XAMPP / MariaDB)

    Creates a timestamped, consistent mysqldump of the ibdms_db database and
    keeps the most recent N backups (older ones are pruned automatically).

    Usage (from anywhere):
        powershell -ExecutionPolicy Bypass -File backup_db.ps1
        powershell -ExecutionPolicy Bypass -File backup_db.ps1 -Keep 30
        powershell -ExecutionPolicy Bypass -File backup_db.ps1 -DbName ibdms_db -DbUser root

    Output:
        ibdms_backend\backups\ibdms_db_YYYYMMDD_HHMMSS.sql
#>

param(
    [string]$DbName   = "ibdms_db",
    [string]$DbUser   = "root",
    [string]$DbPass   = "",                       # XAMPP default: empty
    [string]$DbHost   = "127.0.0.1",
    [int]   $DbPort   = 3306,
    [string]$XamppBin = "C:\xampp\mysql\bin",     # folder containing mysqldump.exe
    [int]   $Keep     = 20                         # how many backups to retain
)

$ErrorActionPreference = "Stop"

# backups/ lives next to this script's parent (the backend folder)
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$BackupDir = Join-Path (Split-Path -Parent $ScriptDir) "backups"
New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null

$mysqldump = Join-Path $XamppBin "mysqldump.exe"
if (-not (Test-Path $mysqldump)) {
    Write-Error "mysqldump.exe not found at $mysqldump. Pass -XamppBin with the correct path."
    exit 1
}

$stamp   = Get-Date -Format "yyyyMMdd_HHmmss"
$outFile = Join-Path $BackupDir "$($DbName)_$stamp.sql"

# Pass the password via the MYSQL_PWD env var so it never appears in the process list.
if ($DbPass -ne "") { $env:MYSQL_PWD = $DbPass }

$dumpArgs = @(
    "--host=$DbHost", "--port=$DbPort", "--user=$DbUser",
    "--single-transaction",      # consistent snapshot without locking (InnoDB)
    "--routines", "--triggers", "--events",
    "--default-character-set=utf8mb4",
    "--result-file=$outFile",    # write the file directly (no PowerShell re-encoding / BOM)
    "--databases", $DbName       # includes CREATE DATABASE so restore is self-contained
)

Write-Host "Backing up '$DbName' -> $outFile"
& $mysqldump @dumpArgs
$code = $LASTEXITCODE
if ($DbPass -ne "") { Remove-Item Env:\MYSQL_PWD -ErrorAction SilentlyContinue }

if ($code -ne 0 -or -not (Test-Path $outFile) -or (Get-Item $outFile).Length -eq 0) {
    Write-Error "Backup FAILED (mysqldump exit $code). Is MySQL running in XAMPP?"
    if (Test-Path $outFile) { Remove-Item $outFile -Force }
    exit 1
}

$sizeKB = [math]::Round((Get-Item $outFile).Length / 1KB, 1)
Write-Host ("OK - {0} KB written." -f $sizeKB) -ForegroundColor Green

# Prune: keep only the newest $Keep dumps for this database
$all = Get-ChildItem $BackupDir -Filter "$($DbName)_*.sql" | Sort-Object LastWriteTime -Descending
if ($all.Count -gt $Keep) {
    $all | Select-Object -Skip $Keep | ForEach-Object {
        Write-Host "Pruning old backup: $($_.Name)"
        Remove-Item $_.FullName -Force
    }
}

Write-Host "Done. $($all.Count) backup(s) retained in $BackupDir"
