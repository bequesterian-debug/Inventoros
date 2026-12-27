# GRAVEL Network Edition Windows Package

This file describes the self-contained Windows Network Edition package. The offline SQLite edition is separate and is not changed by these packaging tools.

## Package Layout

```text
GRAVEL-Network-win-x64/
  artisan
  app/ bootstrap/ config/ database/ lang/ plugins/ resources/ routes/ vendor/
  public/build/manifest.json
  public/build/assets/...
  GRAVEL_VERSION
  docs/network-installation/
    GRAVEL-Network-Installation-Manual.md
    Technician-Installation-Checklist.md
    Client-Handover-Checklist.md
    diagrams/
      one-computer.svg
      shop-lan.svg
      remote-owner.svg
      combined.svg
  composer.json
  composer.lock
  runtime/
    manifest.json
    php/
      php.exe
      php-cgi.exe
      php8.dll
      php.ini
      msvcp140.dll
      vcruntime140.dll
      vcruntime140_1.dll
      *.dll
      ext/
        php_pdo_pgsql.dll
        php_pgsql.dll
        php_pdo_sqlite.dll
        php_sqlite3.dll
        php_curl.dll
        php_fileinfo.dll
        php_gd.dll
        php_intl.dll
        php_mbstring.dll
        php_openssl.dll
        php_sodium.dll
        php_zip.dll
        php_opcache.dll
      extras/ssl/
    caddy/
      caddy.exe
      LICENSE
  deployment/windows/
    Caddyfile.network.template
    Install-GravelNetwork.ps1
    Initialize-GravelNetwork.ps1
    Start-GravelNetwork.ps1
    Watch-GravelPhpCgi.ps1
    Stop-GravelNetwork.ps1
    Register-GravelNetworkService.ps1
    Protect-GravelCaddyData.ps1
    Update-GravelNetworkProfile.ps1
    Set-GravelPostgresSecurity.ps1
    Initialize-GravelPostgresRoles.ps1
    Invoke-GravelNetworkMigration.ps1
    Test-GravelPostgresSecurity.ps1
    GravelBackupCommon.ps1
    GravelNetworkCommon.ps1
    Backup-GravelNetwork.ps1
    Restore-GravelNetwork.ps1
    Restore-GravelReplacement.ps1
    Register-GravelBackupTask.ps1
    Test-GravelBackup.ps1
    Apply-GravelUpdate.ps1
    UPDATES.md
    PostgreSQL/
      postgresql.gravel.conf.template
      pg_hba.gravel.conf.template
      roles-and-privileges.sql.template
    Test-GravelNetworkPackage.ps1
    NETWORK-EDITION.md
    NETWORK-POSTGRESQL.md
    NETWORK-RECOVERY.md
    NETWORK-PACKAGE.md
    UPDATES.md
```

The package does **not** include `.git`, `tests`, `e2e`, `node_modules`, `storage`, `.env`, SQLite databases, Composer, PHP development tools, or PHP source ZIP files. Application secrets and business data live under `%ProgramData%\GRAVEL\Network` after installation.

The package includes the customer installation manual, technician checklist, client handover checklist, and network setup diagrams under `docs\network-installation\`. `Test-GravelNetworkPackage.ps1` requires these files, so a package without them fails validation.

Safe updates for both editions are described in `UPDATES.md`. The web update screen checks, downloads, and verifies packages only; a local operator applies them with `Apply-GravelUpdate.ps1`.

## Runtime Versions and Sources

| Component | Version | Source | SHA-256 |
|---|---|---|---|
| PHP CLI + CGI (NTS, Visual C++ 2022, x64) | 8.4.28 | `https://windows.php.net/downloads/releases/php-8.4.28-nts-Win32-vs17-x64.zip` | ZIP SHA-256: `c1f9280588b7b6ad7b518969022f0b0175f106fab9d0639ad0e4ce7cd47ac1ed` |
| Caddy (Windows amd64) | v2.11.9 | `https://github.com/caddyserver/caddy/releases/download/v2.11.9/caddy_2.11.9_windows_amd64.zip` | ZIP SHA-256: `ad93112d335ee687100c4c9f11bced16ca590377976b7fe7883882b9e797e472`; ZIP SHA-512: `98753d5d42650383d00619ac70917a217141f9e92314185bf6c1b8b439cfcfdf8393da0ebb4675c8cb3b23d29a19aabe99dc5aca64fa1bfc3a1ba22509b06871` |
| PostgreSQL (native Windows service) | 16 (latest 16.x; 16.16 at review), 64-bit | `https://www.postgresql.org/download/windows/` | Not bundled |
| GRAVEL application dependencies | `composer.lock` (122 production packages) | Vendored under `vendor/` | Every installable file is listed in `runtime/manifest.json` |
| Frontend assets | Built with Vite | `public/build/` | Every installable file is listed in `runtime/manifest.json` |

Hash sources: PHP uses the official `https://www.php.net/~windows/releases/sha256sum.txt` record (and `https://downloads.php.net/~windows/releases/releases.json`). Caddy uses the official `caddy_2.11.9_checksums.txt` release manifest (SHA-512) and the official GitHub release asset SHA-256 digest. The build script pins these values and checks them before extraction. A mismatched archive stops the build before any file is extracted.

The build-produced `runtime/manifest.json` records exact versions, source URLs, required PHP extensions, whether PostgreSQL is bundled, source archive hashes, and SHA-256 checksums for all runtime files, deployment files, and key application files.

### Required PHP Extensions

Built-in extensions: `bcmath`, `ctype`, `dom`, `filter`, `hash`, `iconv`, `json`, `libxml`, `pcre`, `pdo`, `phar`, `session`, `simplexml`, `tokenizer`, `xml`, `xmlreader`, `xmlwriter`, `zlib`.

Shared extension DLLs copied into `runtime/php/ext/`: `curl`, `fileinfo`, `gd`, `intl`, `mbstring`, `openssl`, `pdo_pgsql`, `pgsql`, `pdo_sqlite`, `sqlite3`, `sodium`, `zip`, `opcache`.

`pdo_pgsql` is required for the network PostgreSQL connection. `pdo_sqlite` and `sqlite3` stay available for application compatibility and SQLite tooling.

## Build and Validate

Place the official release archives at `runtime\php\php-8.4.28-nts-Win32-vs17-x64.zip` and `runtime\caddy\caddy_2.11.9_windows_amd64.zip`, or pass their paths. Run these steps on the build computer after `composer install --no-dev` (or `composer install`) and `npm run build`:

```powershell
.\deployment\windows\Build-GravelNetworkPackage.ps1 `
  -SourceRoot (Get-Location) `
  -OutputRoot '.\work\GRAVEL-Network-win-x64' `
  -PhpArchivePath '.\runtime\php\php-8.4.28-nts-Win32-vs17-x64.zip' `
  -CaddyArchivePath '.\runtime\caddy\caddy_2.11.9_windows_amd64.zip'
```

`Build-GravelNetworkPackage.ps1` first verifies the pinned SHA-256 hash of the PHP ZIP and the pinned SHA-256 and SHA-512 hashes of the Caddy ZIP. Only after both archives pass does it extract them. It copies only the required runtime files and extension DLLs. The builder reads `GRAVEL_VERSION`, rejects a missing, empty, or malformed version, and requires the staged package copy to match it exactly before it writes the package manifest. For the three Visual C++ 2015-2022 x64 runtime DLLs (`msvcp140.dll`, `vcruntime140.dll`, `vcruntime140_1.dll`), it selects one trusted source directory only: `-VcRuntimeDirectory` when supplied, otherwise `runtime\php` if that directory contains any of the three DLLs, otherwise `%SystemRoot%\System32`. It never mixes DLLs from different directories. Before copying, the builder validates all three files as valid Microsoft Authenticode-signed x64 DLLs with approved version `14.52.37029.0` and pinned SHA-256 hashes; any missing, unsigned, wrong-architecture, wrong-version, or unexpected-hash DLL stops the build. It copies `caddy.exe`, writes `runtime\manifest.json` including the `vc_runtime` version and hashes, and runs the validator before it accepts the package. The validator repeats the same VC++ integrity checks on `runtime\php`. It does not download anything and does not need network access.

If `-PhpArchivePath` or `-CaddyArchivePath` is omitted, the builder looks for the pinned archive name under `runtime\php\` or `runtime\caddy\`.

Validate an existing package at any time:

```powershell
.\deployment\windows\Test-GravelNetworkPackage.ps1 `
  -PackageRoot '.\work\GRAVEL-Network-win-x64'
```

The validator fails when a required binary, extension DLL, configuration file, version, checksum, or path is missing or wrong. It reads the package `GRAVEL_VERSION`, rejects a missing, empty, or malformed version, and requires `runtime/manifest.json` -> `package_version` to match it exactly. Do not publish a release package when the package version does not match `GRAVEL_VERSION`. It runs the bundled `php.exe`, `php-cgi.exe`, and `caddy.exe` directly, without using global PHP or PATH entries. It also checks that PostgreSQL is marked as separate and rejects secrets or development files in the package.

## Installation on the Shop Computer

### Prerequisites

- Windows 10 x64 or later (Windows 10 version 1809 or later is recommended) with PowerShell 5.1 or later.
- A 64-bit processor. The shop computer is reported as a Core 2 Duo E7500. This CPU is x64 but has no AVX. Compatibility with the official PHP 8.4 and Caddy 2.11 x64 binaries is **not verified on that CPU yet**. See "Compatibility Findings" below.
- Administrator rights for installation and Windows service setup.
- PostgreSQL 16 (latest 16.x), 64-bit, installed separately as a native Windows service with the EDB installer (default service `postgresql-x64-16`). Use `Set-GravelPostgresSecurity.ps1` to set loopback-only listening, strict `pg_hba.conf`, Automatic startup, restart recovery, and the firewall block rule. Do not expose port `5432`. See `NETWORK-POSTGRESQL.md`.
- No global PHP, Composer, Git, Node.js, or PostgreSQL development tools are required. The package contains the PHP CLI, PHP-CGI, extensions, vendor dependencies, built frontend, and Caddy.

### Install

1. Copy the package folder to the shop computer. Do not install over an existing GRAVEL offline edition or ElectroManager.
2. Install PostgreSQL 16 (latest 16.x, 64-bit) separately as Windows service `postgresql-x64-16`. Keep PostgreSQL on `127.0.0.1:5432`. Do not create roles by hand.
3. Run elevated PowerShell from the package folder:

```powershell
.\deployment\windows\Test-GravelNetworkPackage.ps1 -PackageRoot (Get-Location)

.\deployment\windows\Install-GravelNetwork.ps1 `
  -SourceRoot (Get-Location) `
  -InstallRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network'

.\deployment\windows\Initialize-GravelNetwork.ps1 `
  -LanUrl 'https://gravel.home.arpa' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -ServiceAccount 'DOMAIN\ShopUser' `
  -DatabaseHost '127.0.0.1' -DatabaseName 'gravel' -DatabaseUser 'gravel_app'
```

`Install-GravelNetwork.ps1` runs `Test-GravelNetworkPackage.ps1` before it copies files. It refuses to install if the package fails validation.

4. Configure and validate PostgreSQL 16 as described in `NETWORK-POSTGRESQL.md`:

```powershell
.\deployment\windows\Set-GravelPostgresSecurity.ps1 -ServiceName 'postgresql-x64-16' -RestartService
.\deployment\windows\Initialize-GravelPostgresRoles.ps1 -DataRoot 'C:\ProgramData\GRAVEL\Network' -ServiceName 'postgresql-x64-16'
.\deployment\windows\Test-GravelPostgresSecurity.ps1 -ServiceName 'postgresql-x64-16' -DataRoot 'C:\ProgramData\GRAVEL\Network'
```

5. Run migrations as the maintenance role through DPAPI (`Invoke-GravelNetworkMigration.ps1`), then register and start the service task as described in `NETWORK-EDITION.md` and `NETWORK-POSTGRESQL.md`. The browser installer never asks for database credentials and never writes `DB_PASSWORD`; the migration script decrypts the DPAPI maintenance credential, runs `php artisan migrate --force`, and keeps `.env` `DB_PASSWORD` empty. `Initialize-GravelNetwork.ps1` and `Install-GravelNetwork.ps1` also run preflight checks and accept `-Resume` to repair or finish a partial first install without overwriting existing secrets or data. Keep the Phase 1 LAN HTTPS, loopback Tailscale listener, trusted proxy, secure cookie, and Caddy CA key ACL rules unchanged.

### Verify

Run these checks on the shop computer:

```powershell
.\deployment\windows\Test-GravelNetworkPackage.ps1 -PackageRoot 'C:\Program Files\GRAVEL\Network\Current'
.\deployment\windows\Protect-GravelCaddyData.ps1 -DataRoot 'C:\ProgramData\GRAVEL\Network' -VerifyOnly
```

Then complete the live checklist in `NETWORK-EDITION.md`: LAN HTTPS certificate validation, Tailscale Serve headers, firewall rules, loopback-only listeners, reboot recovery, and real service-account ACL verification. For a replacement computer, follow the replacement recovery procedure in `NETWORK-RECOVERY.md` and use `Restore-GravelReplacement.ps1`; do not copy old DPAPI secret files to the new computer.

## Compatibility Findings (Shop PC: Windows 10, Core 2 Duo E7500)

| Item | Finding | Status |
|---|---|---|
| PHP 8.4.28 NTS x64 | Official PHP 8.4 Windows builds use Visual C++ 2022 and require Windows 8 or later. The package bundles the required VC++ runtime DLLs in `runtime/php/`. The vendor build supports x64. | Official requirement checked. Not tested on the shop PC. |
| Core 2 Duo E7500 + PHP | The CPU is x64 and supports SSE4.1, but not AVX. PHP's MSVC x64 default target is SSE2; PHP 8.4 adds AVX runtime detection. | **Unverified on this CPU.** Test the bundled `php.exe` and `php-cgi.exe` on the shop PC before cutover. |
| Caddy v2.11.9 windows_amd64 | Official Go-based Windows amd64 release; no extra runtime needed. | Version and local binary checks passed on the development PC. Not tested on Core 2 Duo or shop Windows 10. |
| PostgreSQL 16 | Selected to match bundled PHP 8.4.28 libpq 16.15. Native Windows builds require Windows 10 or later (64-bit). Use the official EDB installer. Core 2 Duo E7500 (no AVX) compatibility is not verified; EDB's test matrix lists Windows Server 2019/2022. | Not bundled. Must be installed and tested separately; see `NETWORK-POSTGRESQL.md`. |
| Visual C++ runtime | The package includes `msvcp140.dll`, `vcruntime140.dll`, and `vcruntime140_1.dll` in `runtime/php/`, all from one trusted source directory. Build and validator enforce valid Microsoft Authenticode signatures, x64 architecture, approved version `14.52.37029.0`, and pinned SHA-256 hashes, and the manifest `vc_runtime` records that version and hashes. Preflight in `Initialize-GravelNetwork.ps1` and `Start-GravelNetwork.ps1` checks the bundled files or the Windows `System32` runtime. | Build and package validation passed locally. Verify `php.exe` starts on a clean shop PC. Installing the Microsoft Visual C++ 2015-2022 Redistributable (x64) is the supported fallback. |
| Windows 10 | PHP, Caddy, and PostgreSQL list supported Windows versions that include Windows 10. | Not verified on the exact shop OS build. |
| Memory and disk | Core 2 Duo systems often have limited RAM. PHP, Caddy, and PostgreSQL run together. The package adds about 80–100 MB of runtime files plus vendor and build assets. | Confirm free disk and RAM on the shop PC. |

Do not assume the Core 2 Duo shop PC is supported until the package validator and a live HTTPS smoke test pass on that computer.

## Unresolved Limits

- No live installation, database migration, or HTTPS test was performed against the shop computer.
- No live PostgreSQL installation, service configuration, database creation, or role provisioning was performed in this phase. PostgreSQL templates, scripts, and configuration-only validation were tested locally.
- No Windows installer or Authenticode signing is included in this phase.
- Caddy and PHP binaries are copied from the local development environment. A release process should pin official download checksums and verify signatures before distribution.
- The build uses the existing local PHP runtime and Caddy binary; it does not download or upgrade them.
