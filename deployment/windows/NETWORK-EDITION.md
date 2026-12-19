# GRAVEL Network Edition for Windows

The network edition runs on **one central shop computer** hosting **one PostgreSQL database** (loopback only) and **one production web application stack** (`Caddy` + bundled `php-cgi.exe` over FastCGI on loopback). Owner and employee devices connect through a standard web browser; they do not install GRAVEL or keep local databases.

The standalone SQLite offline edition (`Install-Gravel.ps1`, `Start-Gravel.ps1`, `Backup-Gravel.ps1`, `Restore-Gravel.ps1`) remains completely separate and unaffected.

```text
Remote Owner Browser ── Tailscale (HTTPS) ──┐
                                            ├── Central Windows Shop Computer
Shop LAN Browsers ───── HTTP/HTTPS (LAN) ───┘      ├── Caddy web server (reverse proxy)
                                                   ├── php-cgi.exe FastCGI (127.0.0.1:9000)
                                                   ├── PostgreSQL service (127.0.0.1:5432 ONLY)
                                                   └── Protected Data / Storage / Backups
```

## Security Boundaries

- **PostgreSQL (`127.0.0.1:5432`):** MUST stay bound to `listen_addresses = '127.0.0.1'` in `postgresql.conf`. Never open port `5432` on Windows Firewall or the router. `Start-GravelNetwork.ps1` refuses to start if `network.json` specifies a non-loopback PostgreSQL host.
- **PHP FastCGI (`127.0.0.1:9000`):** Bundled `php-cgi.exe` binds to loopback only. `php artisan serve` is **not** used in the network edition.
- **No cloud database & no Cloudflare Tunnel:** All remote owner access uses **Tailscale** private networking.
- **Windows Firewall (Private profile only):** Allow inbound TCP `8080` (or configured `HttpPort`) on the **Private** network profile only for shop LAN computers. Never allow `Public` profile inbound access, port `9000`, or port `5432`.

```powershell
# Run elevated on the central shop computer (Private LAN profile only)
New-NetFirewallRule -DisplayName "GRAVEL Network Web (Private LAN)" `
    -Direction Inbound -Protocol TCP -LocalPort 8080 -Profile Private -Action Allow
```

## First Installation

1. Install **PostgreSQL 16/17** as a Windows service on the central shop computer. Confirm `listen_addresses = '127.0.0.1'` and create one database (`gravel`) and one application role (`gravel_app`).
2. Install **Caddy** (`caddy.exe`) under `runtime\caddy\caddy.exe` or on system `PATH`.
3. Run elevated PowerShell scripts:

```powershell
.\Install-GravelNetwork.ps1 -SourceRoot 'C:\path\to\GRAVEL' `
  -InstallRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network'

.\Initialize-GravelNetwork.ps1 `
  -PublicUrl 'http://127.0.0.1:8080' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -DatabaseHost '127.0.0.1' -DatabaseName 'gravel' -DatabaseUser 'gravel_app'
```

Initialize under the exact Windows account that will run the server; `postgres-password.xml` is encrypted with Windows DPAPI for that account.

## Service Startup & Automatic Recovery

Register the auto-start Windows Scheduled Task (runs at boot under the same Windows account, retries up to 5 times at 1-minute intervals on failure):

```powershell
.\Register-GravelNetworkService.ps1 `
  -AppRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -HttpPort 8080 -FastCgiPort 9000
```

Manual control:
- Start: `.\Start-GravelNetwork.ps1 -AppRoot ... -DataRoot ...`
- Stop:  `.\Stop-GravelNetwork.ps1 -DataRoot ...`
- Unregister task (keeps business data intact): `.\Unregister-GravelNetworkService.ps1 -DataRoot ...`

## Local LAN & Remote Owner Access (Tailscale)

- **Shop LAN computers:** Open `http://<SHOP-COMPUTER-LAN-IP>:8080` in a browser. Works even without internet access as long as the local network and shop computer stay running.
- **Remote owner device:** Install Tailscale on both the central shop computer and the owner's remote device, join the same tailnet, and run on the shop computer:

```powershell
tailscale serve --bg 8080
```

Tailscale provides an encrypted HTTPS URL (`https://<shop-pc>.<tailnet>.ts.net`) visible only to authorized devices in the tailnet. Set `TRUSTED_PROXIES=127.0.0.1` in `.env` when fronting with `tailscale serve`.

## Owner & Employee Roles

Use `App\Domains\Organizations\Support\GravelRoles::ensureForOrganization($org)`:
- **Shop Owner (`gravel-owner-{orgId}`):** Full oversight — users, roles, settings, reports, exports/imports, activity/audit logs, products, orders, payments, deletes.
- **Shop Employee (`gravel-employee-{orgId}`):** Daily POS operations — view products, manage customers, create/edit/view orders, record payments, download receipts. Explicitly denied (HTTP `403`) users, roles, settings, activity logs, reports, import/export, and destructive deletes.

## Backups & Safe Staging Restore

- **Backup:** Run `.\Backup-GravelNetwork.ps1`. Stops Caddy/php-cgi briefly, writes a custom-format PostgreSQL dump (`pg_dump --format=custom`), validates readability with `pg_restore --list`, copies `.env`, `network.json`, `postgres-password.xml`, and `Storage` (including archived PDF receipts), records SHA-256 checksums in `BACKUP-MANIFEST.txt`, and restarts the web stack.
- **Restore (staging + atomic cutover):** Run `.\Restore-GravelNetwork.ps1 -BackupDirectory <path>`.
  1. Verifies manifest version and SHA-256 checksums for dump, `.env`, `network.json`, and encrypted secret.
  2. Stops Caddy and php-cgi.
  3. Takes a mandatory pre-restore safety backup of the current live DB and Storage.
  4. Restores into a **new staging database** (`<db>_staging_<timestamp>`) and verifies all 5 core tables exist.
  5. Terminates remaining active DB connections and atomically swaps databases via `ALTER DATABASE ... RENAME`.
  6. Preserves current `.env`, `network.json`, and DPAPI secret intact, keeps the old live DB as `<db>_prerestore_<timestamp>`, and rolls back automatically on failure.

## SQLite-to-PostgreSQL Migration (Optional / Secondary)

Migrating an existing standalone SQLite database into a fresh PostgreSQL network database is intentionally treated as an optional, separate step and does not block core network deployment. Always verify counts, decimal quantities, and receipts in a disposable staging PostgreSQL database before cutover.

## Verification Checklist (Live Two-Device Testing Required)

- [ ] Two separate computers on the shop LAN can log in concurrently and see shared stock/orders.
- [ ] Remote owner device over Tailscale (`https://<shop-pc>.<tailnet>.ts.net`) can view dashboard, reports, payments, and audit logs.
- [ ] Confirm port `5432` and port `9000` are unreachable from another LAN device.
- [ ] Confirm employee account receives `403` on owner-only routes.
- [ ] Reboot central shop computer and confirm PostgreSQL + GRAVEL task restart cleanly without manual intervention.
