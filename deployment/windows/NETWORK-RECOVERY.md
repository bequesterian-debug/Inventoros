# GRAVEL Network Edition Backup and Disaster Recovery

This document covers automated PostgreSQL backups, backup integrity, retention, backup destinations, safe restore, diagnostics, and recovery procedures for the GRAVEL Windows Network Edition. It does not cover ElectroManager, the offline SQLite edition, or the GRAVEL Desktop package.

## 1. Backup Architecture

- `Backup-GravelNetwork.ps1` uses the least-privilege `gravel_backup` role (SELECT only) and its DPAPI encrypted credential file.
- It reads `DataRoot\backup-policy.json` (or `-PolicyPath`) for schedule, destinations, disk-space limits, and retention rules.
- It acquires `DataRoot\Backups\.backup.lock` before work. A second backup, or a restore, stops with a clear message. A stale lock whose process no longer exists is removed safely.
- It checks the PostgreSQL service state (unless `-SkipServiceCheck` is used by an internal caller), checks free disk space against the estimated backup size plus reserve, uses `Stop-GravelNetwork.ps1` to stop Caddy/php-cgi while taking the dump, and restarts the web stack after the local backup finishes or fails. Running-state detection checks PID and identity tracking files, the supervisor stop marker, the supervisor lock, live guardian/supervisor processes whose command line invokes the exact `Watch-GravelPhpCgi.ps1` script path with the exact `DataRoot`, and untracked Caddy or php-cgi processes owned by the GRAVEL app path or rendered Caddyfile. Process enumeration failure reports a running or uncertain stack and aborts safely. The stop script verifies the recorded PID, executable path, process start time, and owner SID when available; it refuses to terminate when identity cannot be established. Verified untracked GRAVEL processes are stopped, while incomplete process details are never treated as stopped. If termination is not confirmed, it keeps the PID, identity and stop-marker files and reports an error. It never stops or restarts the web stack during an active restore: the restore lock disables web-stack control, and the restore calls the backup script with `-NoWebStackControl`.
- It writes the dump to `gravel-postgres.dump.partial` first, checks the exit code and size, then renames it to `gravel-postgres.dump`. A failed or interrupted dump removes the partial backup folder and keeps existing verified backups. Storage is checked for reparse points or junctions before copying.
- It queries the PostgreSQL server version and current database with `psql` using the backup role, then writes a strict `BACKUP-MANIFEST.txt`.
- It applies and verifies a restrictive ACL on the completed local backup folder, then validates it with `Assert-GravelBackupSet` (manifest, sizes, SHA-256, file counts, and `pg_restore --list`) before reporting success.
- Optional copies go to the configured external or offsite folder. Each copy is copied, ACL-protected, ACL-verified, and validated with the same strict checks. A failed copy removes only its incomplete target folder. A missing removable drive or offsite path logs a failure and does not invalidate or delete the verified local backup.
- Retention runs after the backup on the local root and on configured roots that exist. It runs under the same backup lock as backup and restore. It aborts during an active restore. Retention operations and failures go to `DataRoot\Logs\backup.log`.

Ordinary local backups do not need internet access.

### Complete network shutdown sequence

`Stop-GravelNetwork.ps1` runs this sequence for a backup, restore, update, or manual stop:

1. Writes `DataRoot\php-cgi-supervisor.stop` before stopping any process. If the marker cannot be written, it records the failure and continues with safe stop attempts.
2. Stops Caddy only after the PID file, identity record, process name, executable path, process start time, and owner SID (when available) all match. Missing, unreadable, or mismatched identity refuses the stop and keeps the Caddy PID and identity files.
3. Writes the stop marker if needed and calls `Stop-GravelPhpCgiSupervisor` with `-KeepStopMarker`. This finds only PowerShell supervisor or guardian processes whose parsed command line uses `-File` with the exact `Watch-GravelPhpCgi.ps1` script path and the exact `DataRoot` value. `-File` text inside `-Command` is rejected. It waits for the guardian and supervisor to process the stop marker and release the supervisor lock, and force-stops only verified supervisor or guardian processes. An unverified or unrelated PowerShell process is never terminated. If process enumeration fails, the stop fails and keeps the marker.
4. Stops php-cgi only after strict identity validation against `php-cgi.pid` and `php-cgi.identity.json`. If the PID file is missing, a readable identity record can still verify and stop the recorded process. A stale PID whose process is positively gone is cleaned up; a reused PID, foreign executable, owner mismatch, or unavailable identity refuses the stop and keeps the files. Verified untracked GRAVEL Caddy or php-cgi processes are stopped; incomplete process details make the stop fail safely. The supervisor checks preserved tracking before any launch, adopts a verified live child, and never overwrites unresolved tracking files or launches a duplicate child.
5. Attempts all stop steps even if one fails. It keeps the PID, identity, and stop-marker files for each failed or unconfirmed stop and throws a combined error. It removes a process PID and identity file only after termination is confirmed, and removes the stop marker only when all stops succeed.

## 2. Backup Policy File

`C:\ProgramData\GRAVEL\Network\backup-policy.json` is created or updated by `Register-GravelBackupTask.ps1`. It contains no passwords.

```json
{
  "schedule_time": "02:00",
  "local_backup_root": "C:\\ProgramData\\GRAVEL\\Network\\Backups",
  "external_backup_root": "",
  "offsite_backup_root": "",
  "minimum_free_space_mb": 2048,
  "estimated_backup_size_mb": 512,
  "retention_keep_count": 14,
  "retention_keep_days": 30,
  "retention_keep_weekly": 8,
  "maximum_backup_age_hours": 36
}
```

- `schedule_time` uses 24-hour `HH:mm`.
- `local_backup_root` defaults to `DataRoot\Backups`. If it is inside `DataRoot`, it must stay under `DataRoot\Backups`.
- `external_backup_root` is an optional removable drive or external folder, for example `E:\GRAVEL-Backups`. It must be absolute, must not contain `..`, must not be a drive root, must not be a reparse point or junction, and must be outside `DataRoot` and `AppRoot`. Use an NTFS or ReFS volume so the backup ACL can be applied. A FAT/exFAT drive or share that cannot apply the restrictive ACL fails the copy safely; the local backup stays valid.
- `offsite_backup_root` is an optional mounted offsite folder, for example a synchronized folder or a mounted share. It has the same path safety rules as the external root. The script never starts a network connection by itself.
- Disk space check: free space must be at least `estimated_backup_size_mb + minimum_free_space_mb`.
- `maximum_backup_age_hours` is used by `Test-GravelBackup.ps1` to detect a stale or missing backup.

## 3. Scheduled Daily Backups

Run in elevated PowerShell as the GRAVEL service account (the account that runs the `GRAVEL-Network-Server` task):

```powershell
.\deployment\windows\Register-GravelBackupTask.ps1 `
  -AppRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -BackupTime '02:00' `
  -KeepCount 14 -KeepDays 30 -KeepWeekly 8 `
  -MinimumFreeSpaceMB 2048 -EstimatedBackupSizeMB 512 `
  -ExternalBackupRoot 'E:\GRAVEL-Backups'
```

- The script writes the policy file, then registers the daily task `GRAVEL-Network-Backup` with `MultipleInstances IgnoreNew`. The script lock also prevents overlap.
- By default the script prompts for the Windows password of the service account. Windows Task Scheduler stores this password in its protected credential store and the task uses password logon (`LogonType Password`). The task can then run when the account is logged off, and the password logon loads the DPAPI keys that open `Secrets\postgres-backup-password.xml`. The plain password is not written to the policy, scripts, logs, or command line.
- If the Windows account password changes, re-run `Register-GravelBackupTask.ps1` to update the stored password. Otherwise the task will fail at the next scheduled run.
- `-InteractiveOnly` is for a logged-on test only. It registers an interactive token task that does not run when the account is logged off and is not suitable for daily backups.
- Use `-PolicyOnly` to change the policy without re-registering the task.
- The task runs as the current Windows account, which must match the `GRAVEL-Network-Server` task account. DPAPI encrypted credentials are tied to that account. Backups and restores must run under that same account.
- A failed backup logs the reason to `DataRoot\Logs\backup.log`. Existing verified backups are not deleted.
- An interrupted backup (service stop, pg_dump error, power loss) leaves no accepted partial backup folder. Remove stale `.partial` folders only inside the backup root after confirming no backup is running.

## 4. Backup Destinations

- **Local:** default `DataRoot\Backups\<yyyyMMdd-HHmmss>`. This is always created and verified.
- **External / removable drive:** set `external_backup_root` in the policy or pass `-ExternalBackupRoot`. The backup is copied to `<root>\<backup id>`, ACL-protected, and verified. If the drive is missing, read-only, full, or cannot hold ACLs, the local backup stays valid and the failure is logged. Use an NTFS/ReFS drive and enable BitLocker or device encryption because the backup contains secrets.
- **Offsite:** set `offsite_backup_root` to a mounted folder that another tool replicates, or use a documented post-backup copy command. The mounted folder copy receives the same restrictive ACL and is removed if ACL application or verification fails. Use an encrypted remote or access-controlled share because the backup contains secrets. Example with rclone (run by an administrator or a separate scheduled task after backup):
  ```powershell
  rclone copy "C:\ProgramData\GRAVEL\Network\Backups" "remote:gravel-backups" --checksum
  ```
  Or with Robocopy to a mounted share:
  ```powershell
  robocopy "C:\ProgramData\GRAVEL\Network\Backups" "Z:\GRAVEL-Backups" /MIR /R:2 /W:5
  ```
  Do not use `/MIR` against the live `Backups` root without careful review: it can delete remote copies. Prefer copy-only or test on a copy. Never store backup passwords in plain text in a cloud folder; the DPAPI XML files work only under the original Windows account.

## 5. Strict Backup Manifest

Every accepted backup folder has `BACKUP-MANIFEST.txt` with one `Key=Value` line per key. Duplicate keys, malformed lines, missing keys, unsafe values, and path separators are rejected.

Required keys:

| Key | Meaning |
|---|---|
| `Product` | Must be `GRAVEL` |
| `Edition` | Must be `network-postgresql` |
| `ManifestVersion` | Must be `2` |
| `Status` | Must be `complete` |
| `BackupId` | Must match the backup folder name and contain only safe name characters |
| `Created` | ISO-8601 UTC timestamp |
| `Version` | GRAVEL application version |
| `PostgreSQLVersion` | PostgreSQL server version, for example `16.16` |
| `DatabaseHost` | Must be supported loopback (`127.0.0.1` or `localhost`; `::1` is rejected) |
| `DatabasePort` | TCP port |
| `DatabaseName` | Database name |
| `Database` | Must match `DatabaseHost:DatabasePort/DatabaseName` |
| `DatabaseDump` | Must be `gravel-postgres.dump` |
| `DumpSizeBytes` | Exact dump file size in bytes; must be greater than zero |
| `DumpSha256` | Lowercase SHA-256 of the dump |
| `EnvSha256` | SHA-256 of `.env` |
| `NetworkConfigSha256` | SHA-256 of `network.json` |
| `SecretSha256` | SHA-256 of `postgres-password.xml` |
| `StorageFiles` | Number of files under `Storage` |
| `Contents` | Fixed content list |

The backup set also requires `.env`, `network.json`, `postgres-password.xml`, `gravel-postgres.dump`, and the `Storage` folder. `pg_restore --list` must read the dump. Missing or corrupted files are rejected.

## 6. Backup Confidentiality

Every backup folder contains sensitive data. The files copied into a backup are:

| File or folder | Contents | Protection |
|---|---|---|
| `.env` | Application keys and setup tokens (no database password when DPAPI is used) | Restrictive backup ACL |
| `network.json` | Database name, host, port, role names, and file paths (no passwords) | Restrictive backup ACL |
| `postgres-password.xml` | DPAPI encrypted application database credential; decryptable only under the same Windows computer and the same GRAVEL service account profile | Restrictive backup ACL; DPAPI |
| `gravel-postgres.dump` | Full database data, including password hashes and business records | Restrictive backup ACL |
| `Storage` | All uploaded files and receipts | Restrictive backup ACL |
| `BACKUP-MANIFEST.txt` | Metadata, file count, sizes, and SHA-256 hashes only | Restrictive backup ACL |

- The backup does not copy `postgres-backup-password.xml` or `postgres-maintenance-password.xml`. Those credentials stay in `DataRoot\Secrets` only.
- `Protect-GravelBackupAcl` removes inheritance and grants Full control only to the current Windows service account and `SYSTEM` on the backup folder and every file and subfolder. `Assert-GravelBackupAcl` verifies protection and rejects inherited rules, unexpected accounts, and non-allow rules. This applies to the local backup folder and to external and offsite copies.
- The local backup root stays under the protected `DataRoot` ACL. External and offsite destinations must use NTFS/ReFS ACLs. If ACL protection or verification fails, `Copy-GravelBackupToRoot` removes that copy and throws; the local verified backup is not changed.
- Removable drives must use NTFS/ReFS and device encryption. Offsite storage must be encrypted or access-controlled. Do not copy backup folders into an unencrypted shared folder or a public cloud folder without encryption.
- Restore validates `.env`, `network.json`, and `postgres-password.xml` checksums inside the backup, but it never overwrites the live copies. It uses the current `postgres-maintenance-password.xml` and `postgres-password.xml` and preserves `.env`, `network.json`, and all DPAPI secrets unchanged. Therefore DPAPI credentials stay usable under the same Windows service account after restore.
- The backed-up `postgres-password.xml` cannot be decrypted on another Windows computer, under a recreated Windows account, or under a different account. Replacement computer recovery never reuses it. See section 9.
- Manifests and `DataRoot\Logs\backup.log` contain metadata, paths, backup IDs, database/role names, and operation results only. They do not contain passwords, app keys, or secret file contents.

## 7. Retention Behaviour

`Invoke-GravelRetention` is part of `GravelBackupCommon.ps1` and runs after each backup. It acquires the backup lock unless the caller already holds it (`-LockAlreadyHeld`). If a restore lock is active, retention aborts immediately and deletes nothing. Rules:

1. Only verified backups are candidates for deletion. Invalid or incomplete folders are kept for manual review and logged.
2. The newest verified backup is never deleted.
3. A backup with `.restore-in-progress` inside its folder, or listed in `DataRoot\Backups\.restore.lock`, is never deleted. A global restore lock stops all retention until the restore ends.
4. Keep when the backup is within `retention_keep_count`, within `retention_keep_days`, or is the newest backup of its ISO week within `retention_keep_weekly` weeks.
5. Deletion is allowed only for a direct child folder of the designated backup root. Root paths, drive roots, nested paths, reparse points or junctions (at the root, child folder, or inside a backup), paths with `..`, and paths outside the root are refused. Reparse-point children are skipped during retention and never traversed.
6. Deletions, skips, invalid backups, aborts, and failures are written to `DataRoot\Logs\backup.log`. Deletion failure is reported but does not invalidate the new backup.
7. A missing or offline external destination is not added to the retention set. Its absence cannot delete local backups; local retention still follows the local policy and always keeps the newest verified backup.

## 8. Restore Safety

Run `Restore-GravelNetwork.ps1` as the GRAVEL service account. The restore flow:

1. Rejects path traversal in `-BackupDirectory` and validates the strict manifest, version, database identity, sizes, SHA-256 checksums, and `pg_restore --list`.
2. Requires the operator to type `RESTORE` unless `-Force` is given.
3. Locks out backups, and marks the chosen backup as in use by a restore.
4. Stops Caddy and php-cgi if the running-state check finds the web stack, supervisor or guardian running. The check uses PID and identity files, the supervisor stop marker, the supervisor lock, and live supervisor/guardian processes matched by the exact `Watch-GravelPhpCgi.ps1` script path and `DataRoot` command line. Process stops verify the recorded executable path, start time, and owner SID when available; an unverified process is never terminated. A failed or unconfirmed stop keeps the PID, identity and stop-marker files and aborts the restore. The pre-restore backup runs with `-LockAlreadyHeld -NoWebStackControl`, so it cannot stop or restart the web stack during the restore.
5. Creates a mandatory verified pre-restore backup of the live database and Storage. If this backup fails, the restore aborts before creating a staging database or renaming anything.
6. Restores into a new staging database (`<db>_staging_<timestamp>`) and never overwrites the live database.
7. Verifies the 5 core tables (`users`, `organizations`, `products`, `orders`, `order_payments`), reapplies least-privilege database/schema/table/sequence/function/default privileges, checks that `gravel_app` has no `CREATE` or `TEMP` privilege, and checks that `gravel_app` can read all 5 core tables in staging.
8. Terminates live connections and uses `ALTER DATABASE ... RENAME` to move the live database to `<db>_prerestore_<timestamp>` and promote staging to the live name.
9. Swaps Storage while preserving current `.env`, `network.json`, and DPAPI secrets.
10. On any failure, rolls back database names and Storage, drops only the failed staging database, logs the failure, and leaves the old live data in place. If a Storage move or rollback fails, the previous Storage stays at `Storage.pre-restore-<timestamp>` and the error is logged. If a database rollback rename fails, the previous database stays as `<db>_prerestore_<timestamp>` and is never dropped; the error is logged.

Restore does not silently overwrite or delete the existing database. The old live database and old Storage remain for manual review. Cleanup never deletes the only valid recovery copy: the source backup folder, the pre-restore safety backup, the old database, and the old Storage folder are kept. Remove old `<db>_prerestore_*` databases and `Storage.pre-restore-*` folders manually only after verification.

## 9. Replacement Computer Recovery

A Phase 4 backup can recover the shop data onto a replacement Windows computer. It cannot transfer the DPAPI credential from the old computer. Use `Restore-GravelReplacement.ps1` for a new computer. Do not use `Restore-GravelNetwork.ps1` for a new computer: the normal restore keeps the live secrets and expects a live GRAVEL profile and database.

### 9.1 DPAPI Credential Portability

PowerShell `Export-Clixml` stores a `SecureString` with Windows DPAPI in `CurrentUser` scope. Windows ties the encryption key to the computer and to the Windows account profile (SID). The result is:

| Scenario | DPAPI credential result | Reason |
|---|---|---|
| same computer, same Windows account, same profile | Decrypts | Same computer and same account DPAPI keys |
| same computer, recreated account (same name, new SID and profile) | Fails | New account profile and new DPAPI keys |
| replacement computer, same account name | Fails | Different computer key and new account profile |
| replacement computer, different account | Fails | Different computer and different account |

An administrator password reset that removes the user's DPAPI master keys also breaks decryption. A Windows account rename or profile rebuild has the same effect. Do not copy or restore the backed-up `postgres-password.xml` as a live credential on another computer. The backed-up postgres-password.xml is never reused as a live credential. It stays in the backup for checksum verification and audit only. Never export the password to plaintext or store it in Git, a script, or a backup file.

### 9.2 APP_KEY and Other Application Secrets

The `.env` `APP_KEY` is not tied to a Windows computer. The value in the backup stays valid on a replacement computer. Preserve the exact `APP_KEY` from the backup `.env`. The restored database contains values encrypted with this key, including two-factor secrets and recovery codes, encrypted settings, shipping and webhook secrets, currency provider settings, and organization marketplace tokens. If you generate a new `APP_KEY`, those values become unreadable and all users are signed out.

- **Preserve:** `.env` (especially `APP_KEY`, `APP_URL`, timezone, and edition flags), all encrypted database values, and all files under `Storage`.
- **Rotate after recovery if needed:** `INVENTOROS_SETUP_TOKEN` in `.env`. This token does not decrypt data.
- **Regenerate:** Windows DPAPI credential files, PostgreSQL role passwords, `network.json`, Caddy CA keys and certificates (`CaddyData`), the Caddy root certificate trust on client devices, scheduled tasks, and `backup-policy.json`.
- **Re-provision:** the GRAVEL Windows service account, PostgreSQL roles and database (least privilege), Docker-free runtime installation, `DataRoot` ACLs, the server task, and the backup task.

| Secret or data | Action on a replacement computer |
|---|---|
| `.env` `APP_KEY` | **Preserve** exactly from the backup `.env` |
| Other `.env` values | **Preserve** with the backup `.env`; rotate the setup token only if required |
| Database password hashes and business data | **Preserve** through the restored PostgreSQL dump |
| Database encrypted columns and 2FA secrets | **Preserve**; readable only with the original `APP_KEY` |
| `Storage` uploads and receipts | **Preserve** from the backup `Storage` folder |
| `postgres-password.xml` (application DB credential) | **Re-provision** as a new DPAPI file under the new service account |
| `postgres-backup-password.xml` and `postgres-maintenance-password.xml` | **Re-provision** as new DPAPI files; they are not in backups |
| PostgreSQL role passwords for `gravel_app`, `gravel_backup`, `gravel_maint` | **Regenerate** as random passwords |
| `network.json` | **Regenerate** for the new computer with the same database name and role names |
| Caddy CA private keys and LAN certificate | **Regenerate**; export and trust the new public root certificate on client devices |
| Windows service account password and Task Scheduler stored password | **Re-provision** on the new computer; never stored in backups |

### 9.3 Safe Replacement Procedure

Run elevated PowerShell as the new GRAVEL service account for every step that writes `DataRoot` or PostgreSQL credentials. All DPAPI files must be created by that same account.

1. **Prepare Windows and the runtime.** Create the new GRAVEL service account. Install the approved GRAVEL package with `Install-GravelNetwork.ps1` to a new `InstallRoot`. Install the approved PostgreSQL 16 x64 service and run `Set-GravelPostgresSecurity.ps1` (loopback only, strict `pg_hba.conf`, firewall block, restart recovery). Do not copy the old `CaddyData`, `Secrets`, or `.env` manually.
2. **Copy a verified backup.** Copy a verified local, external, or offsite backup folder to the new computer. Apply a restrictive ACL with Full control only for the new service account and `SYSTEM` (for example with `icacls /inheritance:r /grant:r`). Do not loosen the backup ACL. Keep the old computer and the source backup until the shop confirms the data.
3. **Run preflight.** This validates the backup, version, database identity, `APP_KEY`, and the new `DataRoot`. It changes nothing.
   ```powershell
   .\deployment\windows\Restore-GravelReplacement.ps1 `
     -BackupDirectory 'D:\GRAVEL-Backups\<backup id>' `
     -AppRoot 'C:\Program Files\GRAVEL\Network\Current' `
     -DataRoot 'C:\ProgramData\GRAVEL\Network' `
     -PreflightOnly
   ```
4. **Run replacement recovery.** The script prompts for the PostgreSQL superuser password with hidden input (needed only to create roles). It creates random role passwords in memory and writes only DPAPI XML files. Type `RECOVER` when prompted.
   ```powershell
   .\deployment\windows\Restore-GravelReplacement.ps1 `
     -BackupDirectory 'D:\GRAVEL-Backups\<backup id>' `
     -AppRoot 'C:\Program Files\GRAVEL\Network\Current' `
     -DataRoot 'C:\ProgramData\GRAVEL\Network' `
     -LanUrl 'https://gravel.home.arpa' `
     -TailscaleUrl ''
   ```
   The script:
   - Validates the strict manifest, checksums, version, and loopback database identity.
   - Refuses an existing `DataRoot` profile.
   - Copies only `.env` from the backup into the new `DataRoot`. It preserves `APP_KEY`.
   - Does not copy the backed-up `postgres-password.xml`. It creates new DPAPI files for the application, backup, and maintenance roles under the current service account.
   - Writes a new `network.json` and applies restrictive ACLs to `DataRoot` and `Secrets` (service account and `SYSTEM` only).
   - Runs `Initialize-GravelPostgresRoles.ps1` to create least-privilege roles and an empty database.
   - Refuses a non-empty target database. Restores the dump with `pg_restore --no-owner --no-acl`, applies least-privilege grants, checks the 5 core tables, checks application role privileges, and checks application role access.
   - Restores `Storage` from the backup and checks `.env` checksum again.
   - Runs a bundled PHP probe: Laravel boot, `APP_KEY` present, PostgreSQL connection, `Crypt` encrypt/decrypt check, and `users` table read.
   - Never starts Caddy or php-cgi, never registers scheduled tasks, and never enables services.
5. **Validate before enabling services.** Confirm the script prints success. Run `Test-GravelPostgresSecurity.ps1`. Export the new Caddy root certificate with `Export-GravelNetworkCaCertificate.ps1` and install it on client devices.
6. **Enable services.** Only after validation passes, run `Register-GravelNetworkService.ps1` under the service account (it prompts for the Windows password and verifies `LogonType Password`), run `Register-GravelBackupTask.ps1` with password logon, and start GRAVEL with `Start-GravelNetwork.ps1` or the scheduled task. For a fresh installation (not a restored backup), run `Invoke-GravelNetworkMigration.ps1` under the service account before starting GRAVEL. Run `Test-GravelBackup.ps1` after the first new backup.
7. **Confirm the shop data.** Open GRAVEL and check owner login, employee login, two-factor login or recovery codes, products, orders, payments, receipts, and any encrypted integration settings. Then remove old databases or folders only after the shop accepts the recovery.

If recovery fails, do not enable services. Read `DataRoot\Logs\backup.log`. Keep the source backup. Fix the error, remove the failed new profile only after review, and run the procedure again. The procedure stores no plaintext password in backup files, policy files, logs, or Git.

## 10. Recovery Diagnostics

```powershell
.\deployment\windows\Test-GravelBackup.ps1 `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -PgRestorePath 'C:\Program Files\PostgreSQL\16\bin\pg_restore.exe'
```

It checks:

- Backup policy validity.
- Local backup root exists, is accessible, and is safe.
- Latest verified local backup exists, is valid, and is not older than `maximum_backup_age_hours`.
- Every matching backup folder has a valid strict manifest and checksums.
- Free disk space is sufficient.
- Configured external/offsite roots are accessible and contain a verified backup.
- Active restore lock and backup lock state.
- Scheduled task `GRAVEL-Network-Backup` exists, is not disabled, and uses `LogonType Password` so it can run when the account is logged off and open DPAPI credentials. Use `-SkipScheduledTaskCheck` only for offline tests.

Failures are printed with `[FAIL]` and the command throws a summary. `DataRoot\Logs\backup.log` holds backup, restore, and retention history. No credentials are written to the log.

## 11. Recovery Procedures

### Failed PostgreSQL Service

1. Check the service: `Get-Service postgresql-x64-16`.
2. Try `Start-Service postgresql-x64-16`.
3. Check the PostgreSQL log under the data directory (`log` folder) and Windows Event Log.
4. Run `Test-GravelPostgresSecurity.ps1` and the backup diagnostics.
5. If the service starts, run `Start-GravelNetwork.ps1`. If the data directory is damaged, follow **Damaged Database** below.

### Damaged Database

1. Stop GRAVEL with `Stop-GravelNetwork.ps1`.
2. Run `Test-GravelBackup.ps1` and select the newest verified local backup (or verified external copy if local is lost).
3. Run `Restore-GravelNetwork.ps1 -BackupDirectory <verified backup>` and type `RESTORE`.
4. Confirm the old database is preserved as `<db>_prerestore_<timestamp>` and Storage as `Storage.pre-restore-<timestamp>`.
5. Run `Test-GravelPostgresSecurity.ps1`, open GRAVEL, and verify login, products, orders, payments, and receipts.
6. Copy the verified backup to an external/offsite destination if the original was lost.

### Replacement Shop Computer

A failed computer is a replacement scenario, not a normal restore. Follow **Replacement Computer Recovery** in section 9. Do not copy `Secrets` or `CaddyData` from the old computer.

### Failed Application Update

1. Stop GRAVEL with `Stop-GravelNetwork.ps1`.
2. Restore the previous application release folder (the package folder used before the update) and the `GRAVEL_VERSION` that matches it.
3. Restore the database and Storage from the pre-update backup using `Restore-GravelNetwork.ps1`. If the update failed before any database migration, a database restore may not be needed; verify before choosing.
4. Run `Test-GravelBackup.ps1`, `Test-GravelPostgresSecurity.ps1`, then `Start-GravelNetwork.ps1`.
5. Confirm GRAVEL version, login, and recent orders. Keep the pre-restore database and Storage until the shop confirms the data.

## 12. Credential Handling

- No password is stored in scripts, policy files, manifests, or logs.
- Backup and restore use DPAPI encrypted XML files under `DataRoot\Secrets` and must run as the GRAVEL service account. The scheduled backup task uses password logon so Windows loads that account's DPAPI keys when the account is logged off. DPAPI files do not move between computers or Windows accounts. Replacement recovery creates fresh DPAPI files and never exports plaintext passwords.
- Passwords go to PostgreSQL through `PGPASSWORD` and `psql` input only. They are not placed on command lines or written to temporary SQL files.
- Backups contain `.env`, `network.json`, `postgres-password.xml`, the database dump, and Storage. Protect backup copies with restrictive NTFS/ReFS ACLs and encrypt removable or offsite media. See section 6.
- Restore logs contain paths, backup IDs, database names, and operation results only.

## 13. Automated Test Evidence vs Live Verification

Automated tests use temporary fixtures and fake PostgreSQL tools. They cover:

- Strict manifest validation and missing/duplicate keys.
- SHA-256 checksum mismatch, dump size mismatch, missing/empty dump, and `pg_restore --list` failure.
- Retention keep rules, newest backup protection, global restore-lock abort, backup-lock exclusion, junction skipping, logging, and safe deletion bounds.
- Backup lock overlap prevention, restore-lock blocking, and stale lock recovery.
- Backup success with local/external/offsite copies, restrictive ACL verification on each copy, manifest/log secret checks, Storage junction rejection, insufficient disk space, and interrupted pg_dump cleanup.
- External/offsite copy failure, drive disappearance, failed copy target cleanup, and local backup preservation.
- Restore staging, grant reapplication, application access check, privilege check, successful cutover, secret/DPAPI preservation, failed cutover rollback, Storage switch failure rollback, rollback rename failure, pre-restore backup failure, wrong identity/version/path, and failed staging checks.
- Recovery diagnostics for fresh, stale, missing, corrupt, and inaccessible backups.
- Policy validation and unsafe destination rejection.
- Replacement recovery preflight: existing profile rejection, version mismatch, missing or invalid `APP_KEY`, valid backup acceptance, no writes during preflight, and reports that the backed-up DPAPI XML is not reused.
- Fresh random `SecureString` role credentials and least-privilege grant SQL generation for replacement recovery.

These tests do not install PostgreSQL and do not touch the shop database. Live verification is still required on the target Windows computer:

- [ ] Register the daily task with password logon, confirm `Test-GravelBackup.ps1` reports `logon: Password`, then confirm the task runs while the service account is logged off and decrypts the DPAPI backup credential. Confirm no plain password is written to files or logs.
- [ ] Run a real `pg_dump` as `gravel_backup`, then run `Test-GravelBackup.ps1` and confirm `pg_restore --list` on the real dump.
- [ ] Confirm external/removable and offsite copies and retention on real-size backups.
- [ ] Stop the PostgreSQL service during a backup window and confirm failure is logged and old backups stay intact.
- [ ] Fill a test volume to below the reserve and confirm backup aborts before stopping the web stack.
- [ ] Run a real staging restore with `gravel_maint`, confirm application access, old database preservation, and rollback on a forced cutover failure in a test environment.
- [ ] Confirm backup ACLs grant only the GRAVEL service account and `SYSTEM` on local and external copies, and confirm `DataRoot\Logs\backup.log` and manifests have no passwords or app keys on success and on failure.
- [ ] Confirm a non-English Windows display language still passes `Test-GravelBackup.ps1`.
- [ ] On a replacement Windows test computer with a new service account, run `Restore-GravelReplacement.ps1 -PreflightOnly`, then the full recovery with a real backup. Confirm it refuses the old DPAPI XML, preserves `.env` `APP_KEY`, creates new DPAPI credentials, restores data and Storage, passes the PHP probe, and does not start services or tasks before validation.
- [ ] Confirm two-factor login or recovery codes and encrypted integration settings work after replacement recovery. Regenerating `APP_KEY` must make these fail, so preserve the original key.
- [ ] Confirm `postgres-password.xml` from the old computer fails `Import-Clixml` on the replacement computer, under a recreated same-name account, and under a different account. Do not use this test to export any plaintext password.
