# GRAVEL Network Edition for Windows

The network edition runs on **one central shop computer** hosting **one PostgreSQL database** (loopback only) and **one production web application stack** (`Caddy` + bundled `php-cgi.exe` over FastCGI on loopback). Owner and employee devices connect through a standard web browser over HTTPS; they do not install GRAVEL or keep local databases.

The standalone SQLite offline edition (`Install-Gravel.ps1`, `Start-Gravel.ps1`, `Backup-Gravel.ps1`, `Restore-Gravel.ps1`) remains completely separate and unaffected.

For a step-by-step customer installation manual, technician checklist, client handover checklist, and setup diagrams, see `docs\network-installation\GRAVEL-Network-Installation-Manual.md`. That manual uses the deployed scripts and package in this edition. Items that still need a live client-computer test are listed at the end of the manual.

```text
Remote Owner Browser ── Tailscale HTTPS ──> tailscale serve (shop PC)
                                                  │ loopback HTTP
Shop LAN Browsers ── HTTPS (internal CA) ──> Caddy (LAN HTTPS :443)
                                                  │            │
                                                  │            └── http://127.0.0.1:8081 (Tailscale only)
                                                  └── php_fastcgi 127.0.0.1:9000
                                                        └── Laravel (network edition)
                                                              └── PostgreSQL 127.0.0.1:5432 ONLY
```

## Security Boundaries

- **LAN entry point (HTTPS only):** Caddy serves `https://gravel.home.arpa` (configurable) with a certificate from Caddy's internal CA (`tls internal`). Caddy uses `auto_https disable_redirects` and `skip_install_trust`. Caddy does not create an automatic HTTP-to-HTTPS redirect listener on port 80 and does not modify the Windows trust store. There is **no plain HTTP application login path**. Plain HTTP must not be enabled for LAN or loopback clients.
- **Tailscale entry point (loopback only):** Caddy runs a separate HTTP listener on `127.0.0.1:8081` (configurable) for Tailscale Serve. It is bound **only** to `127.0.0.1` and is never exposed to the LAN. `Start-GravelNetwork.ps1` stops the server if this listener is not loopback-only.
- **Forwarded headers:** Caddy removes all client-supplied forwarding headers on the LAN listener, then sets trusted values. LAN clients cannot spoof the protocol or client IP. `TRUSTED_PROXIES=127.0.0.1` is fixed.
- **Tailscale client IP:** Tailscale Serve overwrites `X-Forwarded-For` with the real tailnet client IP, sets `X-Forwarded-Proto: https`, and sets `X-Forwarded-Host`. Caddy accepts `X-Forwarded-For` only on the loopback-only Tailscale listener and only when it is a single IP-shaped value. Any other value falls back to `127.0.0.1`. A local process on the shop computer can reach the loopback listener; local administrators are already inside the trust boundary, but they can change the logged remote IP. LAN clients cannot reach this listener.
- **Sessions:** `SESSION_SECURE_COOKIE=true` is fixed for network mode. Session cookies are host-only and Secure.
- **HSTS:** The application sends `Strict-Transport-Security` only on HTTPS responses.
- **PHP FastCGI (`127.0.0.1:9000`):** Bundled `php-cgi.exe` binds to loopback only. `php artisan serve` is **not** used in the network edition. `Start-GravelNetwork.ps1` starts `Watch-GravelPhpCgi.ps1 -Guardian` as a hidden child process of the `GRAVEL-Network-Server` startup flow and checks that FastCGI is loopback-only; an unsuccessful startup or preflight check does not stop an already-running healthy supervisor. The guardian keeps one supervisor process alive across unexpected supervisor exits. The supervisor starts `php-cgi.exe` with `PHP_FCGI_MAX_REQUESTS=50000`, decrypts the DPAPI PostgreSQL credential for the child environment only, writes `php-cgi.pid` and `php-cgi.identity.json`, validates executable path and start time (and the owner SID when available) before adoption, monitoring and termination, and checks the loopback FastCGI listener continuously. It restarts `php-cgi.exe` with bounded backoff (2 seconds up to 60 seconds) when the process exits, loses its listener, or fails to start. A file lock prevents two supervisors, and port conflicts or foreign/non-loopback listeners are rejected with bounded backoff instead of starting a second `php-cgi.exe`. Early validation failures clean up the supervisor PID file. `Start-GravelNetwork.ps1` records `caddy.identity.json` for Caddy. `Stop-GravelNetwork.ps1` writes a stop marker, stops Caddy and php-cgi only after matching their PID and identity records (executable path, start time and, when available, owner SID), and verifies termination of the supervisor stack even when PID files are missing or stale. Guardian and supervisor discovery matches only the exact `Watch-GravelPhpCgi.ps1` script path and `DataRoot` command line; it never terminates an unverified process. Before launching, the supervisor verifies preserved tracking files and scans for an untracked php-cgi from the same installation. A verified live child is adopted without a duplicate launch; unresolved tracking blocks replacement and is kept on shutdown. Backup, restore and stop detection also checks untracked Caddy and php-cgi processes. Process enumeration failure is fail-safe. It removes PID, identity and marker files only after termination and lock release are confirmed. If termination cannot be confirmed, it keeps the PID, identity and stop-marker files and reports the failure. Supervisor events are written to `C:\ProgramData\GRAVEL\Network\Logs\php-cgi-supervisor.log` without secrets.
- **PostgreSQL (`127.0.0.1:5432`):** PostgreSQL 16 x64 runs as a native Windows service with `listen_addresses = '127.0.0.1'` and managed `pg_hba.conf` rules that allow only required loopback SCRAM connections and reject all remote access. A Windows Firewall inbound block rule for TCP `5432` covers all profiles. Never open port `5432` on the router. `Start-GravelNetwork.ps1` refuses to start if `network.json` specifies a non-loopback PostgreSQL host or if PostgreSQL listens on a non-loopback address. See `NETWORK-POSTGRESQL.md`.
- **Caddy CA private keys:** Caddy stores its CA and certificates under `CaddyData\pki\authorities\local\`. **Never export or share any `.key` file.** Export only the public `root.crt` certificate. `CaddyData` and all its files (including every `.key` file) have inheritance disabled and allow only the GRAVEL Windows service account and `SYSTEM`. The service account is the Windows account registered for the `GRAVEL-Network-Server` task (the same account that runs `Start-GravelNetwork.ps1`, Caddy, and php-cgi). No inherited access and no `Users`, `Authenticated Users`, or `Everyone` entries are allowed. `Protect-GravelCaddyData.ps1` applies and verifies these permissions; the server stops if verification fails.
- **No cloud database & no Cloudflare Tunnel:** All remote owner access uses **Tailscale** private networking.
- **Windows Firewall (Private profile only):** Allow inbound TCP `443` (or the LAN HTTPS port) on the **Private** profile only. Never allow `Public` profile access, port `8081`, port `9000`, or port `5432`. `Set-GravelPostgresSecurity.ps1` adds an explicit inbound block rule named `GRAVEL PostgreSQL Block TCP 5432` on all profiles as defense in depth.

```powershell
# Run elevated on the central shop computer (Private LAN profile only)
New-NetFirewallRule -DisplayName "GRAVEL Network HTTPS (Private LAN)" `
    -Direction Inbound -Protocol TCP -LocalPort 443 -Profile Private -Action Allow
```

## URL Configuration

`Initialize-GravelNetwork.ps1` writes explicit HTTPS URLs into `network.json`:

- `lan_url` (default `https://gravel.home.arpa`): LAN HTTPS URL. The hostname is the Caddy site name and certificate name. Set it during setup, for example `-LanUrl 'https://gravel.home.arpa'` or `-LanUrl 'https://shop.gravel.lan'`.
- `tailscale_url` (optional): the Tailscale HTTPS URL shown by Tailscale, for example `https://shop-pc.tail1234.ts.net`. Record it with `-TailscaleUrl 'https://shop-pc.tail1234.ts.net'`. It must use `https://`.
- `public_url`: the URL used in links and setup messages. Defaults to `lan_url`. You can set `-PublicUrl` to the Tailscale URL if remote access is the primary address.

All URLs must use `https://` and contain only scheme, hostname, and optional port. Plain `http://` is rejected.

### Existing Profile Upgrade

Older network profiles may have `network.json` without `lan_url`. `Start-GravelNetwork.ps1` detects this and runs `Update-GravelNetworkProfile.ps1` before starting the server. You can also run it by hand:

```powershell
.\Update-GravelNetworkProfile.ps1 `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -LanUrl 'https://gravel.home.arpa'
```

The upgrade:

- Copies the original file to `network.json.pre-upgrade-<timestamp>.bak` in the same folder.
- Adds missing `lan_url`, `tailscale_url`, `backup_database_user`, `backup_password_file`, `maintenance_database_user`, and `maintenance_password_file` values and keeps every existing database setting, `password_file`, `public_url`, and extra setting.
- Uses `-LanUrl` if given, else the existing `https://` `public_url`, else `https://gravel.home.arpa`.
- Does not run `Initialize-GravelNetwork.ps1`, does not recreate the profile, and does not change `.env`, secrets, storage, or the database.
- Does nothing when the profile already has URL settings.

Pass `-LanUrl` to `Start-GravelNetwork.ps1` during the first start if you want a different LAN hostname for an old profile.

LAN devices must resolve the LAN hostname to the shop computer's LAN IP address. Add a DNS record on the shop router, or add a hosts file entry on each LAN device:

```text
192.168.1.20  gravel.home.arpa
```

## First Installation

For package layout, build, validation, exact runtime versions, and compatibility findings, see `NETWORK-PACKAGE.md`. The package includes PHP 8.4.28 (CLI and CGI), required PHP extensions including `pdo_pgsql`, Caddy v2.11.9, vendor dependencies, built frontend assets, and `runtime\manifest.json`. It needs no global PHP, Composer, Git, Node.js, or PostgreSQL development tools.

1. Install **PostgreSQL 16** (latest 16.x, 64-bit) as a separate native Windows service on the central shop computer using the official EDB installer. Default service name is `postgresql-x64-16`. Do not create the application roles by hand and do not expose port `5432`. PostgreSQL is not bundled in the GRAVEL package. See `NETWORK-POSTGRESQL.md` for version evidence and configuration details.
2. Use the bundled **Caddy** (`runtime\caddy\caddy.exe`). A system `PATH` copy is only a fallback for development.
3. Run elevated PowerShell scripts:

```powershell
.\Install-GravelNetwork.ps1 -SourceRoot 'C:\path\to\GRAVEL' `
  -InstallRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network'

.\Initialize-GravelNetwork.ps1 `
  -LanUrl 'https://gravel.home.arpa' `
  -TailscaleUrl '' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -DatabaseHost '127.0.0.1' -DatabaseName 'gravel' -DatabaseUser 'gravel_app'
```

For remote access, pass `-TailscaleUrl 'https://<shop-pc>.<tailnet>.ts.net'`.

4. Configure and validate PostgreSQL 16 after `Initialize-GravelNetwork.ps1`:

```powershell
.\Set-GravelPostgresSecurity.ps1 `
  -ServiceName 'postgresql-x64-16' -DatabaseName 'gravel' `
  -AppRole 'gravel_app' -BackupRole 'gravel_backup' -MaintRole 'gravel_maint' `
  -RestartService

.\Initialize-GravelPostgresRoles.ps1 `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' -ServiceName 'postgresql-x64-16'

.\Invoke-GravelNetworkMigration.ps1 `
  -AppRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network'

.\Test-GravelPostgresSecurity.ps1 `
  -ServiceName 'postgresql-x64-16' -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -DatabaseName 'gravel' -AppRole 'gravel_app' `
  -BackupRole 'gravel_backup' -MaintRole 'gravel_maint'
```

`Set-GravelPostgresSecurity.ps1` backs up the existing files, applies loopback-only settings and `pg_hba.conf`, sets Automatic startup and restart recovery, and adds the firewall block rule. `Initialize-GravelPostgresRoles.ps1` creates the least-privilege roles and `gravel` database without drops or migrations; it prompts for missing role passwords and the PostgreSQL superuser password. `Invoke-GravelNetworkMigration.ps1` decrypts the DPAPI maintenance credential (`postgres-maintenance-password.xml`), runs migrations as `gravel_maint`, and keeps `.env` `DB_PASSWORD` empty. `Test-GravelPostgresSecurity.ps1` checks drift, listener, firewall, service recovery, roles, privileges, and readiness.

The browser installer no longer has a database credential step. `GET /install/database` redirects to `/install/admin`; `POST /install/database/test` rejects credentials; `POST /install/database/install` only verifies that the migration script has created the core tables. The first admin step creates the Shop Owner and Shop Employee roles and keeps `SESSION_DRIVER=file`, `CACHE_STORE=file`, and `QUEUE_CONNECTION=sync` for the Network Edition. `Install-GravelNetwork.ps1` and `Initialize-GravelNetwork.ps1` run preflight checks and accept `-Resume` to finish or repair a partial first install without overwriting existing secrets, `.env`, or `network.json`.

Run `Initialize-GravelNetwork.ps1`, `Initialize-GravelPostgresRoles.ps1`, `Invoke-GravelNetworkMigration.ps1`, `Backup-GravelNetwork.ps1`, `Restore-GravelNetwork.ps1`, and `Start-GravelNetwork.ps1` under the exact Windows account that runs the server. `postgres-password.xml`, `postgres-backup-password.xml`, and `postgres-maintenance-password.xml` use Windows DPAPI for that account. That account is the GRAVEL service account used by the `GRAVEL-Network-Server` scheduled task and by Caddy. `Initialize-GravelNetwork.ps1` resolves the account with `-ServiceAccount` (or the task, or the current account) and stops if the current account differs, so it never writes a DPAPI secret for another account. An administrator cannot initialize the profile for a different service account: run initialization under the service account itself. `-ServiceAccount` must match the current account and selects the account that receives DataRoot and CA file permissions.

`Start-GravelNetwork.ps1`, `Backup-GravelNetwork.ps1`, `Restore-GravelNetwork.ps1`, `Initialize-GravelPostgresRoles.ps1`, `Invoke-GravelNetworkMigration.ps1`, `Apply-GravelUpdate.ps1`, and `Register-GravelBackupTask.ps1` resolve the initialized GRAVEL service account from the `GRAVEL-Network-Server` scheduled task (when it exists) and the protected `DataRoot\Secrets` ACL. They stop with a clear diagnostic if the current Windows account differs from that service account or if the task and protected ACL disagree, before reading DPAPI secrets, changing `CaddyData` permissions, or writing profile or backup state. This prevents a manual run under another administrator account from reassigning `CaddyData` or other workflow state to the wrong account.

## LAN Certificate Export and Trust

Caddy creates its internal root CA on first start. Export only the public root certificate:

```powershell
.\Export-GravelNetworkCaCertificate.ps1 `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -OutputPath 'C:\ProgramData\GRAVEL\Network\Exports\gravel-lan-root.crt'
```

The certificate is `C:\ProgramData\GRAVEL\Network\CaddyData\pki\authorities\local\root.crt`. The export script refuses `.key` files and never copies private keys.

Private-key protection: `Initialize-GravelNetwork.ps1` and `Start-GravelNetwork.ps1` run `Protect-GravelCaddyData.ps1`. It sets these permissions on `CaddyData` and all files under it:

- Inheritance disabled.
- Full control for the GRAVEL Windows service account.
- Full control for `NT AUTHORITY\SYSTEM`.
- No other allow entries. No inherited access. No `Users`, `Authenticated Users`, or `Everyone` access.

For `Initialize-GravelNetwork.ps1`, the service account is resolved from the `GRAVEL-Network-Server` scheduled task when it exists, otherwise from the protected existing `DataRoot\Secrets` ACL, otherwise from the explicit `-ServiceAccount` argument or the current Windows account. An explicit `-ServiceAccount` must agree with an existing task or protected profile ACL, and the current account must match the resolved account. The script stops before creating directories or writing a DPAPI credential if validation fails, so an administrator cannot create a DPAPI credential or `DataRoot` for a different account. `Start-GravelNetwork.ps1` resolves the initialized service account from the scheduled task or the protected `DataRoot\Secrets` ACL and passes that account to `Protect-GravelCaddyData.ps1`. `Protect-GravelCaddyData.ps1` requires an explicit `-ServiceAccount` and verifies it through the shared resolver; it never falls back to the account running the script and fails with a clear error instead. `Backup-GravelNetwork.ps1`, `Restore-GravelNetwork.ps1`, migration, updates, and backup task registration use the same shared resolution and validation.

Directories use `(OI)(CI)F`; files, including `*.key`, use `F`. The script verifies every folder and key file. Start fails if a broad or inherited permission is present. `Start-GravelNetwork.ps1` checks the permissions again after Caddy creates `pki`.

Install `gravel-lan-root.crt` as a trusted root certificate on each LAN device:

- **Windows:** double-click the `.crt` file, choose **Install Certificate**, select **Local Machine**, place it in **Trusted Root Certification Authorities**. Restart the browser.
- **macOS:** import the `.crt` into **Keychain Access** and set **Always Trust**.
- **Linux:** copy it to `/usr/local/share/ca-certificates/gravel-lan-root.crt` and run `sudo update-ca-certificates`.
- **Android/iOS:** install the `.crt` as a user CA certificate from device settings.

Never copy, share, or export files ending in `.key` from `CaddyData\pki`. They are CA private keys.

## Service Startup & Automatic Recovery

PostgreSQL 16 runs as Windows service `postgresql-x64-16` with Automatic startup and restart recovery (5s, 10s, then 60s). `Set-GravelPostgresSecurity.ps1` and `Start-GravelNetwork.ps1` reject a PostgreSQL service that runs as `LocalSystem`; use a lower-privilege service account. `database_host` in `network.json` must be `127.0.0.1` or `localhost`; IPv6 loopback `::1` is rejected by initialization, backup, restore, migration, and startup validation. `Start-GravelNetwork.ps1` detects the service, starts it if stopped, waits up to 60 seconds for readiness, and verifies loopback-only port `5432` listening before it checks the PHP database connection and starts Caddy or php-cgi. Failure messages identify a missing, stopped, unhealthy, or misconfigured service. GRAVEL never creates, resets, or migrates the database automatically.

Register the auto-start Windows Scheduled Task (runs at boot under the same Windows account, retries up to 5 times at 1-minute intervals on failure):

```powershell
.\Register-GravelNetworkService.ps1 `
  -AppRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -TailscalePort 8081 -FastCgiPort 9000
```

`Register-GravelNetworkService.ps1` checks that the PostgreSQL service exists. Before it registers or replaces the task, it establishes the initialized GRAVEL service account from the protected `DataRoot\Secrets` ACL (and requires an existing `GRAVEL-Network-Server` task to use that same account), verifies the current elevated account matches it, verifies Modify or Full control and read access on `DataRoot`, and decrypts all three existing DPAPI PostgreSQL credentials (`password_file`, `backup_password_file`, and `maintenance_password_file`) without printing or logging the secrets. A mismatch stops before any task change. If the ACL or DPAPI state is damaged, run `Initialize-GravelNetwork.ps1 -Resume` under the service account before registering the task. These account and DPAPI checks also apply to `-InteractiveOnly`.

For normal registration, the script also checks that the service account has the Windows user right `SeBatchLogonRight` (`Log on as a batch job`) before it prompts for the password or registers the password-logon task. If the right is missing, the script stops with administrator instructions and does not weaken the task to interactive logon. An administrator must grant `SeBatchLogonRight` to the service account in Local Security Policy (`Local Policies > User Rights Assignment > Log on as a batch job`) or with `secedit.exe`. Sign out and back in (or reboot) if the right was just granted, then re-run `Register-GravelNetworkService.ps1` elevated without `-InteractiveOnly`. The script then prompts for the account's Windows password, registers the startup task with password logon, and verifies `LogonType Password`. The task starts at boot when the account is logged off and can open DPAPI credentials. Use `-InteractiveOnly` only for a logged-on test; it still enforces the service-account and DPAPI checks and warns that the task will not run after logoff. Windows Task Scheduler stores the password, so update the task if the Windows account password changes.

`Register-GravelNetworkService.ps1` passes `-PostgresServiceName` to `Start-GravelNetwork.ps1`. `Start-GravelNetwork.ps1` runs preflight checks (PHP, `pdo_pgsql`, Visual C++ runtime, empty `.env` `DB_PASSWORD`), waits for PostgreSQL readiness, verifies the migrated core tables exist, renders the Caddyfile from `network.json`, validates it, starts `php-cgi.exe` on `127.0.0.1:9000` and Caddy, checks that FastCGI and the Tailscale listener are loopback-only, and runs an HTTPS health check to `https://<LAN hostname>:<port>/up`. The health check validates both the certificate chain against Caddy's local `root.crt` and the LAN hostname.

Manual control:
- Start: `.\Start-GravelNetwork.ps1 -AppRoot ... -DataRoot ...`
- Stop:  `.\Stop-GravelNetwork.ps1 -DataRoot ...`
- Unregister task (keeps business data intact): `.\Unregister-GravelNetworkService.ps1 -DataRoot ...`

## Local LAN & Remote Owner Access (Tailscale)

- **Shop LAN computers:** Open `https://gravel.home.arpa` (or your configured LAN URL) in a browser. Works even without internet access as long as the local network, shop computer, and trusted CA certificate are in place.
- **Remote owner device:** Install Tailscale on both the central shop computer and the owner's remote device, join the same tailnet, and run on the shop computer:

```powershell
tailscale serve --bg http://127.0.0.1:8081
```

Tailscale terminates TLS with a trusted tailnet certificate and proxies to Caddy on `http://127.0.0.1:8081`. Tailscale overwrites `X-Forwarded-For` with the real client IP. Caddy removes other forwarded headers, accepts only a single IP-shaped `X-Forwarded-For` value, and marks the request as HTTPS for the application. The resulting URL is `https://<shop-pc>.<tailnet>.ts.net`, visible only to authorized devices in the tailnet.

Live verification is required with the installed Tailscale version. The local probe only sent synthetic `X-Forwarded-For` headers to the loopback listener; it did not run Tailscale Serve. A live Tailscale Serve test must confirm that `X-Forwarded-For`, `X-Forwarded-Proto`, and `X-Forwarded-Host` reach Caddy as documented. If Tailscale does not send `X-Forwarded-For`, the app logs `127.0.0.1` for the remote owner. Never add a rule that trusts `X-Forwarded-For` from the LAN listener or from other addresses.

The Tailscale listener must stay loopback-only. Do not change `127.0.0.1:8081` to a LAN address, do not allow port `8081` in Windows Firewall, and do not use plain HTTP for LAN login.

## Owner & Employee Roles

The first administrator setup calls `App\Domains\Organizations\Support\GravelRoles::ensureForOrganization($org)` automatically for both GRAVEL editions. Existing installations can still call it directly. The roles are:
- **Shop Owner (`gravel-owner-{orgId}`):** Full oversight — users, roles, settings, reports, exports/imports, activity/audit logs, products, orders, payments, deletes.
- **Shop Employee (`gravel-employee-{orgId}`):** Daily POS operations — view products, manage customers, create/edit/view orders, record payments, download receipts. Explicitly denied (HTTP `403`) users, roles, settings, activity logs, reports, import/export, and destructive deletes.

## Backups & Safe Staging Restore

See `NETWORK-RECOVERY.md` for the full backup policy, strict manifest format, retention rules, destinations, diagnostics, and recovery procedures.

- **Backup:** Run `.\Backup-GravelNetwork.ps1`. It uses `GravelBackupCommon.ps1`, the least-privilege `gravel_backup` role (SELECT only), and the DPAPI backup credential. It checks the PostgreSQL service and free disk space, prevents overlapping backups with a lock, stops Caddy/php-cgi briefly, writes a custom-format dump through `gravel-postgres.dump.partial`, validates it with `pg_restore --list`, copies `.env`, `network.json`, `postgres-password.xml`, and `Storage`, and writes a strict `BACKUP-MANIFEST.txt` with database identity, timestamp, GRAVEL version, PostgreSQL version, dump size, and SHA-256 checksums. It protects the local backup with a restrictive ACL (service account and SYSTEM only), verifies it, optionally copies to external/offsite roots with the same ACL and verification, applies retention under the same lock, and restarts the web stack. Backups contain `.env`, `network.json`, the DPAPI application credential, the database dump, and Storage; protect external and offsite copies with NTFS/ReFS ACLs and encryption.
- **Scheduled daily backups:** Run `.\Register-GravelBackupTask.ps1` under the GRAVEL service account with `-BackupTime` and optional `-ExternalBackupRoot` / `-OffsiteBackupRoot`. It writes `DataRoot\backup-policy.json` and registers the daily task `GRAVEL-Network-Backup` with `MultipleInstances IgnoreNew`. By default it prompts for the account password and uses password logon, so the task runs when the account is logged off and can open DPAPI credentials. Windows Task Scheduler stores the password. Update the task if the account password changes. `-InteractiveOnly` is for a logged-on test only. Local backups need no internet access.
- **Retention:** Configurable by count, days, and weekly copies. Uses the backup lock and aborts during an active restore. Never deletes the newest verified backup, a backup marked for restore, an invalid backup, a reparse point or junction, or anything outside the designated backup root. Logs operations and failures to `DataRoot\Logs\backup.log`.
- **Diagnostics:** Run `.\Test-GravelBackup.ps1` to check policy, latest verified backup age, integrity, disk space, external/offsite copies, locks, and the scheduled task (including password logon type).
- **Restore (staging + atomic cutover):** Run `.\Restore-GravelNetwork.ps1 -BackupDirectory <path>`. Restore database operations use the separate `gravel_maint` maintenance role and its DPAPI credential; the pre-restore safety backup uses `gravel_backup`.
  1. Rejects path traversal and verifies the strict manifest, version, database identity, file sizes, SHA-256 checksums, and `pg_restore --list`, then requires typed `RESTORE` confirmation.
  2. Locks out backups and retention and marks the backup as in use.
  3. Stops Caddy and php-cgi.
  4. Takes a mandatory pre-restore safety backup of the current live DB and Storage.
  5. Restores into a **new staging database** (`<db>_staging_<timestamp>`), verifies all 5 core tables exist, re-applies least-privilege privileges, verifies the app role has no `CREATE`/`TEMP`, and checks app role access to all 5 core tables.
  6. Terminates remaining active DB connections and atomically swaps databases via `ALTER DATABASE ... RENAME`.
  7. Preserves current `.env`, `network.json`, and DPAPI secret intact, keeps the old live DB as `<db>_prerestore_<timestamp>`, and rolls back database names and Storage automatically on failure. The pre-restore backup never stops or restarts the web stack.
- **Replacement computer recovery:** Run `.\Restore-GravelReplacement.ps1` on a new Windows computer with a new GRAVEL service account. It validates the backup, preserves `.env` (including `APP_KEY`), does not reuse the backed-up DPAPI XML, creates fresh DPAPI credentials and random PostgreSQL role passwords, restores the database and Storage, and validates application access before any service is enabled. See `NETWORK-RECOVERY.md` section 9. The backed-up `postgres-password.xml` cannot be decrypted on another computer or account.

## Safe Application Updates

See `UPDATES.md`. The owner can check the signed HTTPS release feed, download and verify a package, and view update status on the GRAVEL Updates screen. The screen never installs an update. A local operator runs `Apply-GravelUpdate.ps1 -Edition network` on the shop computer. Updates are disabled while no release feed URL and signing public key are configured. The applier coordinates the update, backup, and restore locks, verifies the signed manifest and `runtime/manifest.json` package contents, takes and verifies a Network backup before changing files, and uses `Restore-GravelNetwork.ps1` for rollback. Restoring a pre-update database backup can lose transactions entered after that backup was taken.

## SQLite-to-PostgreSQL Migration (Optional / Secondary)

Migrating an existing standalone SQLite database into a fresh PostgreSQL network database is intentionally treated as an optional, separate step and does not block core network deployment. Always verify counts, decimal quantities, and receipts in a disposable staging PostgreSQL database before cutover.

## Outstanding Live Deployment Tests

The Phase 1 local probes did not complete a LAN HTTPS TLS request through Caddy. That probe is an outstanding live deployment test. The local Tailscale probe used synthetic headers and did not use the Tailscale Serve daemon. The following items are not yet verified on the shop computer:

- LAN HTTPS request with certificate chain and hostname validation (local probe failed to complete).
- Live Tailscale Serve header behavior (client IP, protocol, host) with the installed Tailscale version.
- Real Windows Firewall rules, loopback-only listener checks, and reboot recovery.
- Real Caddy CA private-key ACL result under the scheduled task service account.
- Live PostgreSQL 16 install on Windows 10 and Core 2 Duo E7500: service startup, loopback listener, `pg_hba.conf`, Windows Firewall block, remote access rejection, role privileges, backup/restore roles, and recovery behavior. See `NETWORK-POSTGRESQL.md`.
- Live scheduled backup, real `pg_dump`/`pg_restore --list`, retention on real backups, removable/offsite destinations, and restore rollback. See `NETWORK-RECOVERY.md`.

## Verification Checklist (Live Two-Device Testing Required)

- [ ] Two separate computers on the shop LAN can open `https://gravel.home.arpa` after trusting the exported root certificate.
- [ ] LAN upgrade from HTTP to HTTPS works without browser certificate warnings.
- [ ] Plain HTTP login to the application is not possible from a LAN device.
- [ ] A LAN device cannot spoof `X-Forwarded-Proto` or client IP to change URLs, HSTS, or logged addresses.
- [ ] A remote Tailscale client shows its tailnet client IP in GRAVEL activity logs, not `127.0.0.1`.
- [ ] A malformed or multi-value `X-Forwarded-For` to the Tailscale listener falls back to `127.0.0.1`.
- [ ] `Protect-GravelCaddyData.ps1 -DataRoot ... -VerifyOnly` passes, and no `Users` or `Authenticated Users` entry exists on `CaddyData\pki`.
- [ ] An old `network.json` without `lan_url` upgrades safely with a backup, and keeps database and password settings.
- [ ] Remote owner device over Tailscale (`https://<shop-pc>.<tailnet>.ts.net`) can view dashboard, reports, payments, and audit logs.
- [ ] Confirm `http://127.0.0.1:8081` is reachable only on the shop computer and not from another LAN device.
- [ ] Confirm port `5432` and port `9000` are unreachable from another LAN device.
- [ ] Confirm the LAN site and Tailscale access still work with internet access disconnected (Tailscale remote access obviously needs Tailscale connectivity).
- [ ] Confirm employee account receives `403` on owner-only routes.
- [ ] Register-GravelNetworkService.ps1 succeeds only under the initialized service account with the matching task account, DataRoot access, and all three decryptable DPAPI PostgreSQL credentials; a mismatched account or task fails before replacement, including with `-InteractiveOnly`.
- [ ] The service account has `SeBatchLogonRight` (`Log on as a batch job`); password-logon registration stops with administrator instructions when it is missing, and succeeds with `LogonType Password` after an administrator grants the right and the service account signs in again.
- [ ] Reboot central shop computer and confirm PostgreSQL + GRAVEL task restart cleanly without manual intervention.
- [ ] `Test-GravelPostgresSecurity.ps1` passes and confirms PostgreSQL 16 listens only on `127.0.0.1:5432`, with `pg_hba.conf` rejecting remote access and the firewall block rule active.
- [ ] PostgreSQL service `postgresql-x64-16` is Automatic with restart recovery, and GRAVEL waits for PostgreSQL readiness before serving HTTPS.
- [ ] Backup uses `gravel_backup`, restore uses `gravel_maint`, staging restore succeeds in a test environment, and `Test-GravelBackup.ps1` passes with a fresh verified backup (checks `maximum_backup_age_hours` and password logon).
- [ ] Backup ACLs grant only the GRAVEL service account and `SYSTEM`; backup logs and manifests contain no passwords or app keys; the scheduled backup runs when the service account is logged off.
- [ ] Replacement computer recovery with `Restore-GravelReplacement.ps1` preserves `.env` `APP_KEY`, creates fresh DPAPI credentials, restores database and Storage, validates application access, and does not start services before validation. See `NETWORK-RECOVERY.md` section 9.
- [ ] `Test-NetConnection <SHOP-PC-LAN-IP> -Port 5432` fails from another LAN device and over Tailscale.
- [ ] The package validator passes and confirms the three bundled Visual C++ runtime DLLs are Microsoft Authenticode-signed x64 version 14.52.37029.0 files with the pinned SHA-256 hashes.
