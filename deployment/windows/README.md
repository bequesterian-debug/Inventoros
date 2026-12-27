# GRAVEL Windows runtime (development scaffold)

This folder contains the first Windows runtime scripts for the GRAVEL offline profile.

## Network Edition scripts and safe shutdown

The Network Edition package includes `Start-GravelNetwork.ps1`, `Stop-GravelNetwork.ps1`, `Watch-GravelPhpCgi.ps1`, and `GravelNetworkCommon.ps1` in `deployment\windows`. `Start-GravelNetwork.ps1` starts `Watch-GravelPhpCgi.ps1 -Guardian` to keep one supervisor process alive. The supervisor starts and monitors `php-cgi.exe`, writes `php-cgi.pid` and `php-cgi.identity.json`, and restarts the child with bounded delay when it exits or loses its loopback FastCGI listener.

Signed update verification and the update applier both require these four deployment files: `deployment/windows/GravelNetworkCommon.ps1`, `deployment/windows/Watch-GravelPhpCgi.ps1`, `deployment/windows/Start-GravelNetwork.ps1`, and `deployment/windows/Stop-GravelNetwork.ps1`. A missing or modified required deployment file stops verification before any service stops or application file changes.

`Stop-GravelNetwork.ps1` writes the stop marker and stops only verified processes. Caddy and php-cgi must match their PID file, identity record, executable path, process start time, and owner SID when available. Verified untracked GRAVEL Caddy or php-cgi processes are also stopped. Supervisor and guardian discovery parses PowerShell arguments and matches only a real `-File` launch of the exact `Watch-GravelPhpCgi.ps1` script path with the exact `DataRoot` value; `-Command` text is rejected. An unverified or unrelated process is never terminated. Process enumeration failure fails safely. If termination is not confirmed, the PID, identity, and stop-marker files are kept for a safe retry.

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
