# GRAVEL Safe Application Updates

This document covers safe updates for the GRAVEL Windows Offline Edition (SQLite) and Network Edition (PostgreSQL).

## Safety Model

- The web update screen can check, download, verify, and import updates. It never installs an update.
- Only an authorized local operator runs `Apply-GravelUpdate.ps1` on the shop computer. The script requires the typed word `APPLY` unless `-Force` is supplied for controlled automation.
- The update state, history, downloads, prepared packages, and log live under `DataRoot\Updates\` (Offline: `%LOCALAPPDATA%\GRAVEL\Updates`; Network: `%ProgramData%\GRAVEL\Network\Updates`), outside the application package and customer data.
- Updates are disabled while no release feed URL or signing public key is configured. Never put a private signing key in the package, `.env`, or Git. Use temporary keys only in tests.

## Release Signing

Releases use the existing GRAVEL Ed25519 manifest format:

- `manifest.json` contains `product` (`GRAVEL`), `version`, `edition` (`offline` or `network`), `package` (`gravel-<edition>-<version>.zip`), `sha256`, `release_notes`, and optional `minimum_version` and `download_url`.
- `manifest.json.sig` contains the base64 Ed25519 signature over the exact UTF-8 bytes of `manifest.json`.
- The package ZIP is named `gravel-<edition>-<version>.zip` and contains `GRAVEL_VERSION` matching the manifest version and `runtime/manifest.json` with SHA-256 checksums for the packaged files.
- Pin only the base64 public key with `GRAVEL_UPDATE_PUBLIC_KEY`. Never commit a secret key.

## Release Feed

Set `GRAVEL_UPDATE_FEED_URL` to a configurable HTTPS URL that returns a signed JSON feed:

```json
{
  "schema": 1,
  "product": "GRAVEL",
  "edition": "network",
  "releases": [
    { "manifest": "<exact signed manifest JSON text>", "signature": "<base64 Ed25519 signature>" }
  ]
}
```

Each manifest is verified before it is listed. The feed container is not trusted: an edited feed cannot forge a signed release. Extra redirect hosts for the feed and package downloads must use HTTPS and be listed in `GRAVEL_UPDATE_ALLOWED_HOSTS`. The feed host is allowed automatically.

The default feed URL and public key are unconfigured. Do not invent a production feed or signing key.

## What the Web Update Screen Does

- Shows the installed version, edition, available version, verification status, update state, prepared package, recovery notes, and recent log lines.
- Network Edition owners/administrators can check the feed and download/verify a release to `DataRoot\Updates\Packages`.
- Feed checks and release downloads are refused server-side in the Offline Edition, even if a feed URL is configured.
- Offline Edition owners can import a local/USB folder that contains `manifest.json`, `manifest.json.sig`, and the signed package. USB import is local and refused in Network Edition.
- The screen never installs or runs shell commands. It displays the operator script command.

## Applying an Update (Local Operator)

1. Stop shop work for a few minutes. Announce that GRAVEL will be briefly unavailable.
2. Make sure the package, manifest, and signature are present (for Offline USB: the verified folder; for Network: the prepared package shown on the update screen).
3. Run elevated PowerShell as the account that can read the edition data and DPAPI secrets (Network: the GRAVEL service account). For Network Edition, run from the installed application folder:

```powershell
.\deployment\windows\Apply-GravelUpdate.ps1 `
  -Edition network `
  -ManifestPath '<manifest.json>' -SignaturePath '<manifest.json.sig>' -PackagePath '<gravel-network-<version>.zip>' `
  -InstallRoot 'C:\Program Files\GRAVEL\Network\Current' -DataRoot 'C:\ProgramData\GRAVEL\Network'
```

Offline Edition:

```powershell
.\deployment\windows\Apply-GravelUpdate.ps1 `
  -Edition offline `
  -ManifestPath '<manifest.json>' -SignaturePath '<manifest.json.sig>' -PackagePath '<gravel-offline-<version>.zip>' `
  -InstallRoot "$env:LOCALAPPDATA\Programs\GRAVEL" -DataRoot "$env:LOCALAPPDATA\GRAVEL"
```

4. Use `-PreflightOnly` to verify the package without changing anything.
5. Type `APPLY` when prompted.

The script performs these steps:

- Refuses to run while an update, backup, or restore is active. It holds an update lock that backup and restore scripts respect. Backup, restore, and update lock checks are repeated after locks are taken, so the operations cannot overlap. Offline backup and restore also use the shared serialization locks.
- Verifies the manifest signature, edition, newer version, replay floor, package SHA-256, ZIP safety, duplicate ZIP entries, `runtime/manifest.json` file hashes and sizes, required files, forbidden paths (`.env`, `storage`, databases, tests, dev folders), and that every installable package file is listed in `runtime/manifest.json`. Required files include `deployment/windows/GravelNetworkCommon.ps1`, `Watch-GravelPhpCgi.ps1`, `Start-GravelNetwork.ps1` and `Stop-GravelNetwork.ps1`. A missing, unlisted, or modified required deployment file fails both PHP verification and the PowerShell staged-package check before the updater stops services or changes files.
- Network Edition checks the operator context before stopping services or taking a backup: the account must match the GRAVEL service account (or `-ServiceAccount`), elevated PowerShell is required when the service task exists or `-ServiceAccount` is supplied, and the current account must be able to decrypt the PostgreSQL DPAPI credential.
- Stops the edition server, runs the existing edition backup script, and verifies the backup before changing application files. A failed backup leaves the installation unchanged. The Network backup call receives `-LockAlreadyHeld` because the update already holds the update lock. The Network stop script verifies the recorded PID, executable path, process start time, and owner SID when available, refuses termination when identity cannot be established, and keeps PID, identity and stop-marker files when termination is not confirmed, so the update stops before changing files. Guardian and supervisor discovery matches only the exact `Watch-GravelPhpCgi.ps1` script path and `DataRoot` command line.
- Saves an application snapshot under `DataRoot\Backups\AppVersions\`.
- Copies only allowlisted top-level paths (`app`, `bootstrap`, `config`, `database`, `deployment`, `lang`, `plugins`, `public`, `resources`, `routes`, `runtime`, `vendor`, and selected root files). It preserves `.env`, `APP_KEY`, DPAPI secret XML files, `network.json`, SQLite data, `Storage`, receipts, existing backups, `public\storage`, `bootstrap\cache`, and plugin runtime data.
- Runs `php artisan migrate --force` and clears caches, then writes the new `GRAVEL_VERSION` marker.
- Runs the edition start script health check (`/up`). For Network Edition, `Start-GravelNetwork.ps1` must restart the crash guardian and supervisor stack, confirm the supervisor and php-cgi PIDs, confirm the loopback-only FastCGI and Tailscale listeners, and pass the HTTPS `/up` health check. The guardian restarts an unexpected supervisor exit, and the supervisor adopts or starts `php-cgi.exe` only after executable path, start time, and owner SID (when available) verification. A health-check failure triggers rollback.
- On success, records the version in replay history and logs the result.

## Recovery and Data Loss Disclosure

- A failed migration or failed health check restores the previous application snapshot and the pre-update backup with the edition restore script:
  - Offline: `Restore-Gravel.ps1 -Force -LockHeldByUpdate`
  - Network: `Restore-GravelNetwork.ps1 -Force -LockHeldByUpdate`
- **Restoring a pre-update database backup can lose transactions entered after that backup was taken. Those transactions are not preserved.**
- If automatic recovery fails, update state becomes `rollback_failed` and keeps the backup folder and snapshot path for manual recovery. The recovery text states that the server may remain stopped and gives the manual edition start command.
- `-RollbackLast` checks that the state edition matches the requested edition, that backup and snapshot paths are inside `DataRoot\Backups` and `DataRoot\Backups\AppVersions`, that the backup checksums and version are valid, and that the snapshot structure and version match the recorded previous version. It never restores an arbitrary path from `state.json`.
- If the update stopped after server shutdown but before the backup or snapshot was recorded, `-RollbackLast` restores nothing, marks the state `interrupted`, and prints the manual start command for the edition.
- Crash detection: if a run stops while state says in progress and the update lock has no live owner PID, the next status view or run marks the state `interrupted` and includes stale-lock recovery instructions. Run `Apply-GravelUpdate.ps1 -RollbackLast` to restore the recorded snapshot and backup.
- State writes keep the last valid state until the replacement is in place and can recover from the `.bak` copy if the process stops during replacement.
- Logs: `DataRoot\Updates\update.log` and `DataRoot\Updates\state.json`.

## Tests

- `tests/windows/Test-GravelPhase5SafeUpdates.ps1` tests Offline and Network Edition separately with temporary fixtures, fake PHP, fake edition scripts, real backup-script lock checks, interrupted rollback, lock release, package coverage, missing or modified required deployment files, operator context, and restart-failure reporting.
- `tests/Feature/GravelUpdateTest.php` and `tests/Feature/SignedGravelUpdateVerifierTest.php` test the verifier, feed, download/resume, USB import, replay history, state, stale locks, Offline network isolation, unlisted files, duplicate ZIP entries, and access control.

## Remaining Live Checks

These items need real shop-computer testing:

- Real bundled PHP verifies a release signed with the real public key, and runs real migrations against SQLite and PostgreSQL.
- Network apply run as the GRAVEL service account with real DPAPI credentials and real `Start/Stop-GravelNetwork.ps1` health checks.
- Real Offline server restart and `/up` health check from `Start-Gravel.ps1`.
- Real backup and restore scripts during rollback, including PostgreSQL staging restore and Storage restore.
- A real interrupted run and `-RollbackLast` on Windows.
- ACL protection of `DataRoot\Updates` under the service account.
