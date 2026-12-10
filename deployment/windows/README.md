# GRAVEL Windows deployment package

These scripts establish the first local-installation contract. They do not yet
constitute a finished installer executable or a signed release.

## Required package layout

The release builder must produce a complete application directory with:

- artisan, .env.example, composer.json, composer.lock
- vendor/ installed with production dependencies (composer install --no-dev)
- public/build/manifest.json and all compiled Vite assets
- database/migrations/ and the application source
- runtime/php/php.exe, runtime/php/php.ini, and the PHP ext/ directory
- deployment/windows/Package-GRAVEL.ps1 — creates a distributable ZIP containing the application, production dependencies, built assets and a bundled PHP runtime.
- deployment/windows/Install-GRAVEL.ps1
- deployment/windows/Start-GRAVEL.ps1
- deployment/windows/Stop-GRAVEL.ps1
- deployment/windows/Backup-GRAVEL.ps1

The bundled PHP runtime must be PHP 8.4.1 or newer and include at least:
openssl, pdo_sqlite, sqlite3, mbstring, fileinfo, curl, dom, xml, gd, zip,
intl, bcmath, and tokenizer.

The customer's computer must not need PHP, Composer, Node.js, npm, a database
server, or an internet connection. All dependencies and compiled assets are
expected to be on the installation media.

## Build a Windows package

Build the production dependencies and frontend assets first:

```powershell
composer install --no-dev --no-interaction --prefer-dist --optimize-autoloader
npm ci
npm run build
```

Then run the package builder with the directory containing a PHP 8.4.1+
Windows runtime:

```powershell
.\deployment\windows\Package-GRAVEL.ps1 -PhpRuntimeDirectory "C:\path\to\php" -OutputDirectory "E:\GRAVEL-Packages"
```

The builder stages the production application, bundles the PHP runtime with
the required extensions, writes a package manifest, checks the runtime and
creates a ZIP plus SHA-256 checksum. It excludes developer tests, local
storage, databases, secrets and internal planning documents. Every environment
file matching `.env*` is excluded; only the reviewed `.env.example` template is
copied back into the package. The installer rejects packages without a valid
GRAVEL local-profile manifest.

The GitHub Windows package workflow also publishes the ZIP as a build
artifact. That artifact is for testing until clean Windows 10/11 installation
and restore qualification is complete.

## Install on a client computer

1. Copy the complete release folder to a USB drive.
2. Open PowerShell in deployment/windows.
3. Run .\Install-GRAVEL.ps1.
4. Keep the one-time setup token shown by the script private.
5. Run .\Start-GRAVEL.ps1.
6. Complete the browser wizard at http://127.0.0.1:8765/install and create
   the business administrator.

The scripts install the application under %LOCALAPPDATA%\GRAVEL:

- ClientApplication/ — application files and bundled PHP runtime.
- Data/gravel.sqlite — the client's SQLite database.

The installer creates desktop shortcuts for GRAVEL, GRAVEL Backup and Stop GRAVEL. It generates an application key per installation, configures KES
and Africa/Nairobi defaults, enables GRAVEL local/single-location mode, and
creates a one-time installer token. During first-administrator setup, GRAVEL
creates one internal Main Location warehouse and General Stock location so
existing stock ledgers and purchase receiving can operate. Warehouse
administration, location management, warehouse switching and stock transfers
are hidden or blocked in this profile.

The copy step does not run migrations; the existing web installer owns schema
creation, the internal default stock location and first-administrator setup.

## Back up to a USB drive

1. Insert the USB drive.
2. Run deployment/windows/Backup-GRAVEL.ps1 from the installed GRAVEL folder.
3. Enter a destination folder on the USB drive when prompted.

The script asks GRAVEL to create a full application backup, then verifies the
archive manifest and SQLite database using integrity_check and foreign_key_check.
It copies the archive to the USB drive, compares SHA-256 hashes and verifies
the copied archive again. It never deletes older backups or overwrites an
existing USB backup.

To restore on the same installation, copy the ZIP file back into
ClientApplication/storage/app/backups and use the administrator's Updates
page to restore it. Moving a backup to a different Windows computer/profile
still needs a dedicated path-rebasing migration workflow.

## Start and stop

- Start-GRAVEL.ps1 starts Laravel's local PHP server on 127.0.0.1:8765
  and opens the browser.
- Stop-GRAVEL.ps1 stops only the PHP process whose executable and command
  line match this GRAVEL installation.
- Logs are written under ClientApplication/storage/logs/.

The server binds to loopback only. It is not intended to be reachable by other
computers on the network.

## Current limitations — not release-ready

- The repository does not yet contain the bundled Windows PHP runtime or a
  repeatable release job that assembles it.
- These scripts have not yet been executed on Windows 10 or Windows 11.
- Desktop shortcuts, clean uninstall, application updates, automated backup
  scheduling, cross-computer restore/path rebasing and persistent upload
  storage across upgrades are still pending.
- Code signing and SmartScreen behaviour have not yet been addressed.
- The scripts deliberately do not download dependencies or run database
  migrations during the copy step.
