# Database backup & restore (IBDMS)

PowerShell scripts to back up and restore the `ibdms_db` MariaDB database that
runs under XAMPP. Dumps are written to `ibdms_backend/backups/` (gitignored —
they contain real data) and are auto-rotated.

> MySQL must be **running** in the XAMPP Control Panel before running either script.

## Back up

```powershell
# from ibdms_backend\scripts\
powershell -ExecutionPolicy Bypass -File backup_db.ps1
```

- Writes `backups\ibdms_db_YYYYMMDD_HHMMSS.sql` — a consistent
  (`--single-transaction`) dump including schema, data, routines and triggers,
  with a `CREATE DATABASE` header so it restores standalone.
- Keeps the newest 20 backups by default (`-Keep 30` to change).

## Restore

```powershell
# newest backup:
powershell -ExecutionPolicy Bypass -File restore_db.ps1

# a specific file:
powershell -ExecutionPolicy Bypass -File restore_db.ps1 -File ..\backups\ibdms_db_20261031_184054.sql
```

Prompts for confirmation (overwrites the current DB). Add `-Force` to skip the prompt.

## Options (both scripts)

Defaults match a stock XAMPP install (`root`, no password, `127.0.0.1:3306`,
`ibdms_db`, mysql tools in `C:\xampp\mysql\bin`). Override if yours differs:

```powershell
powershell -ExecutionPolicy Bypass -File backup_db.ps1 -DbUser root -DbPass secret -XamppBin "D:\xampp\mysql\bin"
```

## Automate a daily backup (optional)

Create a Windows Task Scheduler job that runs the backup every day at 2 AM:

```powershell
$action  = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument '-ExecutionPolicy Bypass -File "D:\VS\Projects\IBDMS_FYP\ibdms_backend\scripts\backup_db.ps1"'
$trigger = New-ScheduledTaskTrigger -Daily -At 2am
Register-ScheduledTask -TaskName "IBDMS DB Backup" -Action $action -Trigger $trigger -Description "Daily ibdms_db dump"
```

(The scheduled run only succeeds while MySQL is running.)
