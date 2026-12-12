# GRAVEL Windows runtime (development scaffold)

This folder contains the first Windows runtime scripts for the GRAVEL offline profile.

## Expected packaged layout

```text
GRAVEL/
  artisan
  app/
  bootstrap/
  config/
  public/build/manifest.json
  vendor/
  runtime/php/php.exe
  deployment/windows/
    Initialize-Gravel.ps1
    Install-Gravel.ps1
    Install-Gravel.cmd
    Start-Gravel.ps1
    Stop-Gravel.ps1
    Backup-Gravel.ps1
    Restore-Gravel.ps1
```

The package must include a PHP 8.4+ CLI runtime with PDO SQLite, OpenSSL, Mbstring, Fileinfo, Tokenizer, XML, Ctype, JSON and the extensions required by the locked Composer dependencies. Frontend assets and Composer production dependencies must be built before distribution; the customer should not need Composer, Node.js, PHP or an external database server installed separately.

## Installation from removable media

Extract the complete package to a folder on the USB drive and double-click `deployment\\windows\\Install-Gravel.cmd`. It installs the application under `%LOCALAPPDATA%\\Programs\\GRAVEL`, creates Start Menu and Desktop shortcuts, and keeps business data separately under `%LOCALAPPDATA%\\GRAVEL`. A software update stops the local server, creates a verified data backup and previous-app snapshot, then applies migrations. If a migration fails, the installer restores both the previous application files and data backup. The Start Menu includes Backup and Restore shortcuts. Backup briefly stops the local server, creates an SQLite online backup, checks its integrity, copies the environment key and uploaded files, then restarts GRAVEL. Restore validates a selected backup before replacing data and preserves a pre-restore safety copy. Backup folders live under `%LOCALAPPDATA%\\GRAVEL\\Backups`; copy a completed folder to removable media for off-computer protection.

## Development use

From PowerShell in the packaged application folder:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\deployment\windows\Start-Gravel.ps1
```

The launcher creates a per-user data profile under `%LOCALAPPDATA%\GRAVEL`, starts PHP's HTTP server on `127.0.0.1:43127`, checks `/up`, and opens the local UI. The listener is loopback-only. It does not run migrations at startup. First-time schema creation and administrator provisioning are handled by the installer wizard.

To stop the local server explicitly:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\deployment\windows\Stop-Gravel.ps1
```

## Current status and limits

These scripts are a development scaffold, not a signed production installer. The final release still requires a Windows CI/package build, testing on a clean Windows machine, reliable process lifecycle handling, a verified backup/restore workflow, and a versioned upgrade procedure. Do not deploy this scaffold over any existing Inventoros or ElectroManager installation.
