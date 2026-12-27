# GRAVEL Network Edition PostgreSQL Security

This document covers the secure native PostgreSQL service for the GRAVEL Windows Network Edition. It does not cover ElectroManager, the offline SQLite edition, or the GRAVEL Desktop package.

## 1. Selected Version and Compatibility

**Selected version:** PostgreSQL 16, 64-bit Windows native service, latest 16.x maintenance release from the official EDB Windows installer. The EDB download page listed **16.16** as the current 16.x release at the time of review (December 2026). Default Windows service name: `postgresql-x64-16`.

### Why PostgreSQL 16 instead of 17

| Item | PostgreSQL 16 | PostgreSQL 17 | Decision |
|---|---|---|---|
| Bundled PHP 8.4.28 `pdo_pgsql` client library | Uses libpq 16.15 (verified locally) | Would use the newer libpq 16 client against a newer server major version | **16** matches the bundled libpq major version exactly. |
| Protocol compatibility | Same major as libpq 16 | Libpq protocol is generally compatible, but this combination was not tested here | Avoid an untested client/server major skew. |
| Windows 10 | PostgreSQL 16 Windows requirements state Windows 10 or later (64-bit) | PostgreSQL 17 Windows requirements also state Windows 10 or later (64-bit) | Both meet the documented requirement; neither was tested on the exact shop PC. |
| EDB Windows installer | EDB lists Windows Server 2019/2022 in its installer test matrix | EDB lists Windows Server 2019/2022 in its installer test matrix | Windows 10 desktop is expected but not certified by that matrix. Live test is required. |
| Support lifetime | PostgreSQL 16 is supported through November 2028 | PostgreSQL 17 is supported through November 2029 | PostgreSQL 16 is supported for the planned deployment period. |
| Core 2 Duo E7500 (no AVX) | No official AVX CPU requirement found; x64 build uses runtime CPU feature checks | PostgreSQL 17 adds AVX-512 code with runtime detection | **Not verified on the E7500.** Test on the shop PC before cutover. |

### Evidence checked

- Local PHP runtime: PHP 8.4.28 NTS x64 with `pdo_pgsql` 8.4.28 and `PDO::getAvailableDrivers()` including `pgsql`. The bundled client library reports **libpq 16.15**.
- PHP manual (`pdo_pgsql`): PHP 8.4 `pdo_pgsql` requires PostgreSQL client library (libpq) 10 or newer. Libpq 16.15 satisfies this and matches the selected PostgreSQL 16 server major version.
- PostgreSQL Windows installation documentation: native Windows builds require Windows 10 or later; 64-bit builds require 64-bit Windows.
- EDB PostgreSQL download page and installer notes: Windows x64 installer; test matrix lists Windows Server 2019/2022; download URL `https://www.postgresql.org/download/windows/`.
- PostgreSQL 17 release notes: AVX-512 support uses runtime detection. No AVX requirement is documented for PostgreSQL 16 or 17; absence of AVX on the Core 2 Duo E7500 is still an **unverified live-test risk**.

Do not assume the shop PC is supported until PostgreSQL 16 starts, accepts loopback connections, and passes the checks below on that computer.

## 2. Network Isolation and Authentication

Managed files are generated from templates under `deployment\windows\PostgreSQL\` by `Set-GravelPostgresSecurity.ps1`.

### `postgresql.gravel.conf`

- `listen_addresses = '127.0.0.1'` — IPv4 loopback only. PostgreSQL does not listen on LAN, Tailscale, or wildcard addresses.
- `port = 5432` (expected managed port).
- `password_encryption = 'scram-sha-256'`.
- `log_connections = on`, `log_disconnections = on`, and slow-query logging for diagnostics.

`Set-GravelPostgresSecurity.ps1` backs up `postgresql.conf` and `pg_hba.conf` as `*.pre-gravel-<timestamp>.bak`, writes `postgresql.gravel.conf` in the PostgreSQL data directory, and makes `include = 'postgresql.gravel.conf'` the **last active line** of `postgresql.conf` so it overrides earlier values.

### `pg_hba.conf`

Only these active rules are permitted (first match wins):

```text
local   all             all                                     reject
host    gravel          gravel_app      127.0.0.1/32            scram-sha-256
host    gravel          gravel_backup   127.0.0.1/32            scram-sha-256
host    all             gravel_maint    127.0.0.1/32            scram-sha-256
host    all             postgres        127.0.0.1/32            scram-sha-256
host    all             all             127.0.0.1/32            reject
host    all             all             ::1/128                 reject
host    all             all             0.0.0.0/0               reject
host    all             all             ::/0                    reject
```

- No `trust`, `md5`, `password`, or `peer` authentication is allowed.
- `gravel_app` can reach only the `gravel` database from IPv4 loopback.
- `gravel_backup` can reach only the `gravel` database from IPv4 loopback.
- `gravel_maint` can reach databases from IPv4 loopback for maintenance and staging restore.
- `postgres` superuser is limited to IPv4 loopback.
- All other local and remote addresses are rejected, including IPv6 loopback and all LAN/Tailscale ranges.

### Windows Firewall and listener checks

`Set-GravelPostgresSecurity.ps1` creates an enabled inbound **Block** rule for TCP `5432` on all profiles:

```text
GRAVEL PostgreSQL Block TCP 5432
```

This block rule is defense in depth; loopback traffic is not blocked by Windows Firewall. Do not add an allow rule for port `5432`.

`Start-GravelNetwork.ps1` detects the PostgreSQL service, starts it if stopped, waits up to 60 seconds for `Running`, and confirms that port `5432` listens only on loopback (`127.0.0.1` is required; `::1` is tolerated only as an additional loopback listener). It refuses to start GRAVEL if PostgreSQL listens on a non-loopback address. `network.json` `database_host` accepts only `127.0.0.1` or `localhost`; IPv6 loopback `::1` is rejected with a validation error by initialization, backup, restore, migration, and startup scripts because the managed `pg_hba.conf` and `listen_addresses` configuration uses IPv4 loopback only. Then it verifies the PHP database connection before starting Caddy or `php-cgi.exe`.

PostgreSQL is never exposed to the LAN or Tailscale. Remote users use Caddy HTTPS (LAN) or Tailscale Serve to the loopback Caddy listener only.

## 3. Database Roles and Permissions

`Initialize-GravelPostgresRoles.ps1` applies `roles-and-privileges.sql.template` through `psql` stdin with `ON_ERROR_STOP`. It is idempotent and **never drops roles, databases, schemas, or data**. It does not run application migrations. `Invoke-GravelNetworkMigration.ps1` runs migrations as `gravel_maint` after role provisioning, using the DPAPI maintenance credential. The browser installer never collects database credentials, never migrates the database, and never writes `DB_PASSWORD`.

| Role | Default name | Login | Superuser | CREATEDB | CREATEROLE | Replication | Bypass RLS | Purpose |
|---|---|---|---|---|---|---|---|---|
| Application | `gravel_app` | Yes | No | No | No | No | No | GRAVEL runtime DML only |
| Backup | `gravel_backup` | Yes | No | No | No | No | No | `pg_dump` SELECT only |
| Maintenance | `gravel_maint` | Yes | No | Yes | No | No | No | Database/schema owner, DDL, migrations, staging restore |

### Ownership and privileges

- `gravel_maint` owns the `gravel` database and the `public` schema. It can create databases for restore staging (`CREATEDB`) and is a member of `pg_signal_backend` so restore can terminate app sessions during cutover. It is **not** a superuser and cannot create roles or bypass row-level security.
- `gravel_app` has `CONNECT` on `gravel` and `USAGE` on schema `public`. It has no `CREATE` or `TEMP` privilege on the database or schema. It has `SELECT, INSERT, UPDATE, DELETE` on tables, `USAGE, SELECT, UPDATE` on sequences, and `EXECUTE` on functions in `public`, plus matching default privileges for objects created by `gravel_maint`.
- `gravel_backup` has `CONNECT` on `gravel` and `USAGE` on schema `public`. It has `SELECT` on tables and sequences and matching default privileges, with no write or DDL privileges.
- `PUBLIC` has all privileges revoked on database `gravel` and schema `public`, and `PUBLIC` has no `EXECUTE` on functions in schema `public`.
- `roles-and-privileges.sql.template` runs `SET password_encryption = 'scram-sha-256';` before it sets role passwords.
- Role provisioning also revokes stale grants from `gravel_app` and `gravel_backup` before it grants the required privileges, so a re-run repairs extra privileges.
- Application migrations must run as the maintenance role, not the runtime role.

### Password handling

- No production password or secret is stored in scripts, templates, documentation, or git.
- Application, backup, and maintenance passwords are stored only as Windows DPAPI encrypted XML files under the protected `DataRoot\Secrets` folder:
  - `postgres-password.xml` (application role, created by `Initialize-GravelNetwork.ps1`)
  - `postgres-backup-password.xml` (backup role)
  - `postgres-maintenance-password.xml` (maintenance role)
- The three role passwords must be different. `Initialize-GravelPostgresRoles.ps1` rejects equal passwords. It prompts with `Read-Host -AsSecureString` for missing backup/maintenance passwords and the PostgreSQL superuser password, then saves the new role credentials with `Export-Clixml` (DPAPI). Each generated credential file immediately receives an explicit protected ACL that grants only the GRAVEL service account and `SYSTEM`.
- DPAPI `CurrentUser` encryption ties every XML secret to the Windows account that created it. Run `Initialize-GravelNetwork.ps1`, `Initialize-GravelPostgresRoles.ps1`, startup, migration, backup, restore, update, and scheduled-task registration under the exact account that runs the `GRAVEL-Network-Server` scheduled task. All of these scripts use the shared account resolver in `GravelNetworkCommon.ps1`, which derives the initialized service account from the protected `DataRoot\Secrets` ACL and rejects a mismatched existing server task or a different current account before making changes. `Initialize-GravelNetwork.ps1` resolves and verifies the service account before it creates directories or writes the first DPAPI file; an explicit `-ServiceAccount` must agree with any existing task or protected profile ACL. `Protect-GravelCaddyData.ps1` requires an explicit `-ServiceAccount` and never falls back to the current administrator.
- `DataRoot\Secrets` inherits the `DataRoot` ACL: inheritance is disabled, and only the GRAVEL service account and `SYSTEM` have allow entries. Credential files created later by `Initialize-GravelPostgresRoles.ps1` get the same protected file ACL immediately through one ACL application point before any PostgreSQL connection, so a normal fresh installation passes validation without re-running `Initialize-GravelNetwork.ps1`. `Initialize-GravelPostgresRoles.ps1` performs one authoritative service-account check before profile changes or prompts. `Test-GravelPostgresSecurity.ps1` verifies the `Secrets` folder and each credential file.

### Legacy credential-file ACL repair

Existing installations created before credential-file ACL hardening may have one or more DPAPI XML files under `DataRoot\Secrets` that still inherit permissions or allow another account. This is a Windows file-permission issue only; it does not require PostgreSQL, the PostgreSQL service, database credentials, DPAPI decryption, or any password prompt.

- **Symptoms:** `Test-GravelPostgresSecurity.ps1` fails with `Secrets ACL error: <path> still inherits permissions` or `Secrets ACL error: unexpected permission for '<account>' at <path>`. The Secrets directory itself may still pass its check while one or more `postgres-*.xml` files fail.
- **Prerequisites:** Run on the GRAVEL server while signed in as the initialized GRAVEL service account (the shared resolver rejects another account or a task/Secrets ACL mismatch). The `DataRoot\Secrets` directory ACL must already meet the restricted requirement: protected, with only the service account and `SYSTEM`. Keep all credential XML files inside `DataRoot\Secrets`. Back up the folder or take a current backup before maintenance if you want an audit copy; do not move credential files out of `Secrets`.
- **Supported repair procedure (no database access):**

```powershell
.\deployment\windows\Initialize-GravelPostgresRoles.ps1 `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -RepairCredentialAcls
```

  The repair validates the Secrets directory ACL, refuses credential paths outside `DataRoot\Secrets`, replaces each existing credential file's ACL with an exact protected ACL for the verified service account and `SYSTEM` (removing inheritance and any extra explicit entries), and then re-runs the full Secrets ACL validation. It does not contact PostgreSQL, call `psql`, decrypt or prompt for any credential, or modify `network.json` or `.env`. Run `Test-GravelPostgresSecurity.ps1` afterward to confirm the runtime checks pass.
- **Recovery when repair refuses:** If the command reports that the Secrets directory ACL is invalid, run `Initialize-GravelNetwork.ps1 -Resume` under the GRAVEL service account (elevated, as required by initialization) to restore the DataRoot and Secrets directory ACLs, then repeat `Initialize-GravelPostgresRoles.ps1 -RepairCredentialAcls`. If a credential file is outside `DataRoot\Secrets` or unexpected files remain under `Secrets`, keep the protected directory ACL, return the configured credential path to `DataRoot\Secrets` (or remove an approved stray file after review), and rerun the repair. Never grant broader access to `DataRoot\Secrets` or its files as a workaround.
- `Start-GravelNetwork.ps1` reads and decrypts `postgres-password.xml` under the service account for the database preflight check. It then starts the hidden `Watch-GravelPhpCgi.ps1 -Guardian` crash guardian, which keeps a single supervisor running and restarts an unexpected supervisor exit; the supervisor validates process executable path and start time (and the owner SID when available) and checks loopback FastCGI listener health. The supervisor decrypts the same DPAPI credential under the service account and passes `DB_PASSWORD` only to `php-cgi.exe` through the child process environment for each start and restart. The supervisor clears `DB_PASSWORD` after each start and never writes it to logs. Laravel reads `DB_PASSWORD` from that environment; `.env` keeps an empty value. `Start-GravelNetwork.ps1` refuses to start if `.env` contains a non-empty `DB_PASSWORD`. Do not run `php artisan config:cache` (or `optimize`) for the network edition, because a cached configuration would freeze the empty value and ignore the supervisor-provided password.
- `Invoke-GravelNetworkMigration.ps1` reads `postgres-maintenance-password.xml` under the service account and passes `DB_USERNAME=gravel_maint` and `DB_PASSWORD` only through the process environment for `php artisan migrate --force`. It clears the environment in `finally`, masks the password on failure, and never writes credentials to `.env`, temp files, or logs. It uses the shared account resolver and requires the same Windows account as the protected `Secrets` ACL and any existing `GRAVEL-Network-Server` task.
- `Backup-GravelNetwork.ps1`, `Restore-GravelNetwork.ps1`, `Register-GravelBackupTask.ps1`, and `Apply-GravelUpdate.ps1` use the same shared account resolver so the scheduled-task identity and protected `Secrets` ACL identity must agree before a backup, restore, task registration, or update proceeds. `Initialize-GravelNetwork.ps1` rejects an explicit `-ServiceAccount` that conflicts with an existing task or protected profile ACL.
- Passwords are passed to `psql` only through the process environment (`PGPASSWORD`) and SQL on stdin. Passwords are never placed on the command line or written to temporary SQL files. Environment variables are removed in `finally`. If `psql` fails, the script masks known password values before it reports the error.
- `network.json` stores role names and password-file paths, never passwords. `Update-GravelNetworkProfile.ps1` adds missing `backup_database_user`, `backup_password_file`, `maintenance_database_user`, and `maintenance_password_file` fields while preserving existing values.

## 4. Windows Service Management and Recovery

- Service name: `postgresql-x64-16` (pass a different name to scripts with `-ServiceName` / `-PostgresServiceName` only if the approved installation uses another name).
- Startup type: `Automatic` (applied by `Set-GravelPostgresSecurity.ps1`).
- Recovery: first failure restart after 5 seconds, second after 10 seconds, later failures after 60 seconds, failure counter reset after 86,400 seconds (`sc.exe failure`). `Test-GravelPostgresSecurity.ps1` reads the language-independent registry `FailureActions` value and checks reset period 86400 and the three restart delays. `sc.exe qfailure` is kept only as diagnostic text.
- Service identity: the EDB installer normally uses `NT AUTHORITY\NetworkService`. `Set-GravelPostgresSecurity.ps1` and `Start-GravelNetwork.ps1` reject a service that runs as `LocalSystem` (`NT AUTHORITY\SYSTEM`), and `Test-GravelPostgresSecurity.ps1` also fails if the service identity is `LocalSystem`. Use a low-privilege service account. Confirm the real identity on the target PC.
- The GRAVEL scheduled task passes `-PostgresServiceName` to `Start-GravelNetwork.ps1`.
- Startup diagnostics:
  - Service missing: clear message with the approved version and service name.
  - Service stopped: tries `Start-Service`; if that fails, reports the error and points to the PostgreSQL log.
  - Service not running after 60 seconds: reports status, elapsed wait, and log/Event Log hint.
  - No loopback listener: reports that the service is running but not ready or misconfigured.
  - Non-loopback listener: refuses to start GRAVEL.
  - PHP connection failure: reports host, port, database, role, and points to `Test-GravelPostgresSecurity.ps1`.
- `Set-GravelPostgresSecurity.ps1` does not initialize, reset, drop, or migrate a database. It changes only managed configuration, pg_hba, startup/recovery, and the firewall rule. Use `-RestartService` only when a service restart is intended.
- `Register-GravelNetworkService.ps1` checks that the PostgreSQL service exists before registering the startup task. Before registering or replacing the task, it resolves the initialized service account from the protected `DataRoot\Secrets` ACL, rejects a mismatched existing task account or registering account, verifies DataRoot access, and decrypts all three existing DPAPI PostgreSQL credentials without outputting secrets; these checks also apply to `-InteractiveOnly`. For password-logon registration it also requires the service account to hold `SeBatchLogonRight` (`Log on as a batch job`). If the right is missing it stops with administrator instructions; an administrator must grant it in Local Security Policy (`Local Policies > User Rights Assignment > Log on as a batch job`) or with `secedit.exe`, then the service account must sign in again before re-running the script elevated without `-InteractiveOnly`. It does not weaken the task to interactive logon. It registers the task with password logon and verifies `LogonType Password`, so the server starts at boot while the service account is logged off and can open DPAPI credentials.

## 5. Commands

Run in elevated PowerShell on the central shop computer after installing PostgreSQL 16 with the EDB installer and after `Initialize-GravelNetwork.ps1`:

```powershell
# 1. Apply managed PostgreSQL config, pg_hba.conf, Automatic startup, recovery, firewall block.
.\deployment\windows\Set-GravelPostgresSecurity.ps1 `
  -ServiceName 'postgresql-x64-16' -DatabasePort 5432 `
  -DatabaseName 'gravel' -AppRole 'gravel_app' `
  -BackupRole 'gravel_backup' -MaintRole 'gravel_maint' `
  -RestartService

# 2. Create/update roles, grants, and the gravel database. Prompts for missing role
#    passwords and the PostgreSQL superuser password. No drops, no migrations.
.\deployment\windows\Initialize-GravelPostgresRoles.ps1 `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -ServiceName 'postgresql-x64-16'

# 3. Run application migrations as gravel_maint through the DPAPI credential.
#    The browser installer never asks for database credentials.
.\deployment\windows\Invoke-GravelNetworkMigration.ps1 `
  -AppRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network'

# 4. Validate config, listener, firewall, service recovery, roles, privileges, readiness.
.\deployment\windows\Test-GravelPostgresSecurity.ps1 `
  -ServiceName 'postgresql-x64-16' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -DatabasePort 5432 -DatabaseName 'gravel' `
  -AppRole 'gravel_app' -BackupRole 'gravel_backup' -MaintRole 'gravel_maint'

# 5. Register GRAVEL startup with password logon; it waits for PostgreSQL readiness.
.\deployment\windows\Register-GravelNetworkService.ps1 `
  -AppRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -PostgresServiceName 'postgresql-x64-16'
```

`Set-GravelPostgresSecurity.ps1 -ConfigOnly -DataDirectory <path>` and `Test-GravelPostgresSecurity.ps1 -ConfigOnly -DataDirectory <path>` validate only managed config files and pg_hba rules without touching services, firewall, or roles.

## 6. Validation and Drift Checks

`Test-GravelPostgresSecurity.ps1` checks:

1. `postgresql.conf` has the managed include as the last active line.
2. `listen_addresses` is exactly `127.0.0.1`, port matches, `password_encryption` is `scram-sha-256`.
3. `pg_hba.conf` active rules exactly match the expected loopback-only allow/reject list; no `trust`, `md5`, `password`, or `peer`.
4. Service exists, is `Running`, startup type is `Automatic`, has the low-privilege service identity check, and has the expected registry `FailureActions` recovery actions (reset period 86400; restart after 5000, 10000, and 60000 ms). `sc.exe qfailure` text is collected for diagnostics only, so localized Windows output does not break the check.
5. Firewall rule `GRAVEL PostgreSQL Block TCP <port>` is enabled, inbound, Block, all profiles, TCP `<port>`.
6. PostgreSQL listens on loopback only (`127.0.0.1` required; `::1` tolerated only as an additional loopback listener; any other address fails).
7. `DataRoot\Secrets` and each secret file have inheritance disabled and allow entries only for the GRAVEL service account and `SYSTEM`.
8. Roles have the required attributes: app and backup are `NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS`; maintenance is `NOSUPERUSER CREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS`.
9. Privileges: app has `CONNECT`/`USAGE` but no `CREATE`/`TEMP` on database/schema; backup has `CONNECT`/`USAGE` and no `CREATE`; maintenance is a member of `pg_signal_backend`. The check also proves database readiness by running a `SELECT` through the maintenance role DPAPI credential.

### Backup and restore roles

See `NETWORK-RECOVERY.md` for scheduled backups, strict manifest validation, retention, destinations, diagnostics, and recovery procedures.

- `Backup-GravelNetwork.ps1` validates the service account, then checks that `database_host` is `127.0.0.1` or `localhost` (rejecting `::1`), and uses `backup_database_user` / `backup_password_file` for `pg_dump`, `pg_restore --list`, and the PostgreSQL server version query (`psql`). It still copies the application DPAPI secret into the backup set for manifest checksum compatibility.
- `Restore-GravelNetwork.ps1` validates the service account, then checks that `database_host` is `127.0.0.1` or `localhost` (rejecting `::1`), and uses `maintenance_database_user` / `maintenance_password_file` for `CREATE DATABASE`, `pg_restore`, staging verification, connection termination, and `ALTER DATABASE ... RENAME`. The pre-restore safety backup uses the backup role.
- A new PostgreSQL database does not inherit the live database's grants or default privileges. After `pg_restore`, `Restore-GravelNetwork.ps1` re-applies the same least-privilege grants, `PUBLIC` revokes, schema ownership, and `ALTER DEFAULT PRIVILEGES` to the staging database before the cutover. It also checks that `gravel_app` has no `CREATE`/`TEMP` and can read the 5 core tables. Without this step `gravel_app` would have no access to restored tables.
- Backup and restore share `GravelBackupCommon.ps1` for strict manifest checks, checksum and size validation, locks, path safety, disk-space checks, and retention.
- Missing role fields in an old profile are added by `Update-GravelNetworkProfile.ps1` (with backup) before role provisioning.

## 7. Remote Access Rejection Test (Live)

After installation, run from another LAN/Wi-Fi computer (not the shop computer):

```powershell
Test-NetConnection -ComputerName <SHOP-PC-LAN-IP> -Port 5432
```

Expected result: `TcpTestSucceeded : False`. A connection attempt must also fail when using a Tailscale IP or hostname on port 5432. On the shop computer, confirm that `Test-GravelPostgresSecurity.ps1` passes and `Get-NetTCPConnection -LocalPort 5432 -State Listen` shows only `127.0.0.1`.

## 8. Live-Test Checklist (Not Run in This Phase)

This phase did not install PostgreSQL, start a PostgreSQL service, create a live database, or run migrations. Complete these checks on a test machine before production:

- [ ] Install EDB PostgreSQL 16 x64 on Windows 10 and record the actual version and service name.
- [ ] Confirm the installer-created service name and data directory; run `Set-GravelPostgresSecurity.ps1 -RestartService`.
- [ ] Run `Initialize-GravelPostgresRoles.ps1` and confirm no password appears in command lines, temp files, or logs.
- [ ] Run `Invoke-GravelNetworkMigration.ps1` under the service account and confirm `.env` `DB_PASSWORD` stays empty and no plaintext password appears in logs.
- [ ] Confirm the browser installer has no database credential form and `GET /install/database` redirects to `/install/admin`.
- [ ] Run `Test-GravelPostgresSecurity.ps1`; confirm all checks pass.
- [ ] Confirm `Test-NetConnection <SHOP-PC-LAN-IP> -Port 5432` fails from another LAN device and over Tailscale.
- [ ] Confirm `Get-NetTCPConnection -LocalPort 5432 -State Listen` shows only `127.0.0.1`.
- [ ] Confirm Windows Firewall rule `GRAVEL PostgreSQL Block TCP 5432` is enabled for all profiles.
- [ ] Confirm `sc.exe qfailure postgresql-x64-16` shows restart actions, then stop/start the service and test a forced failure recovery in a test environment.
- [ ] Confirm `gravel_app` can run application queries but cannot `CREATE TABLE`, `DROP TABLE`, or create a database.
- [ ] Confirm `gravel_backup` can run `pg_dump` but cannot write data.
- [ ] Confirm `gravel_maint` owns `gravel` and `public`, can create a staging database, and is not a superuser.
- [ ] Confirm the PostgreSQL service runs as a low-privilege account (not `LocalSystem`) and that `Test-GravelPostgresSecurity.ps1` reports the expected identity.
- [ ] Confirm `icacls` on `DataRoot\Secrets` and its XML files lists only the GRAVEL service account and `SYSTEM`.
- [ ] Confirm `Register-GravelNetworkService.ps1` stops before replacing the task when run as another account or when an existing `GRAVEL-Network-Server` task uses another account, and that `-InteractiveOnly` still enforces the same account, DataRoot, and DPAPI checks. Confirm all three DPAPI PostgreSQL credentials decrypt under the service account without any plaintext secret in output or logs.
- [ ] Confirm the service account has `SeBatchLogonRight` (`Log on as a batch job`). Temporarily test with the right missing and confirm registration stops with administrator instructions; grant it in Local Security Policy or with `secedit.exe`, sign in again, and confirm registration succeeds.
- [ ] Run `Backup-GravelNetwork.ps1` and a verified staging restore in a test environment. After restore, confirm `gravel_app` can read and write the restored tables, cannot create objects, and `PUBLIC` has no access to the restored database.
- [ ] Confirm the `GRAVEL-Network-Server` task has `LogonType Password` and starts after reboot while the service account is logged off.
- [ ] Run `Install-GravelNetwork.ps1 -Resume` and `Initialize-GravelNetwork.ps1 -Resume` on a partial test install and confirm existing secrets and data are preserved.
- [ ] Confirm the package validator passes, the three bundled Visual C++ runtime DLLs pass Microsoft Authenticode, x64, approved version, and pinned SHA-256 checks, and `php.exe` runs on a clean shop PC.
- [ ] Reboot the shop computer and confirm PostgreSQL reaches Running and GRAVEL waits for readiness before serving HTTPS.
- [ ] Test startup failure messages with the PostgreSQL service stopped, with a non-loopback listener (temporary test config), and with a wrong app password.
- [ ] Test `Set-GravelPostgresSecurity.ps1` and `Test-GravelPostgresSecurity.ps1 -ConfigOnly` drift detection by changing `listen_addresses`, `password_encryption`, and one `pg_hba.conf` rule, then restore.

## 9. Unresolved Risks and Decisions

- **Core 2 Duo E7500 (no AVX) compatibility with PostgreSQL 16 is not tested.** PostgreSQL documents runtime CPU feature checks and no AVX requirement, but the shop PC must be tested.
- **Windows 10 desktop is not in the EDB installer test matrix** (matrix lists Windows Server 2019/2022). PostgreSQL documentation lists Windows 10 or later. Confirm on the exact shop OS build.
- **Live PostgreSQL 16 client/server handshake with bundled libpq 16.15 is not tested** because no PostgreSQL instance was installed in this phase. Same-major selection reduces risk.
- **Recovery settings check** now reads the language-independent registry `FailureActions` value. On a non-English Windows display language, the `sc.exe qfailure` text is only a diagnostic hint. The registry layout must still be confirmed on the target Windows build during the live test.
- **DPAPI account binding:** if the GRAVEL task account changes, or an administrator runs `Backup-GravelNetwork.ps1` or `Restore-GravelNetwork.ps1` under another account, Windows cannot decrypt the credential XML. Run those operations under the service account, or re-create the credentials under the new account.
- **Role password rotation** is not automated. Re-run `Initialize-GravelPostgresRoles.ps1` with updated DPAPI files to rotate role passwords; it updates role passwords idempotently.
- **Maintenance role can signal backends cluster-wide** through `pg_signal_backend`; this is required for safe restore cutover and is narrower than superuser. Restrict maintenance credential access to administrators.
- **No production secrets are included.** The superuser password is entered interactively during role provisioning and is not stored.
