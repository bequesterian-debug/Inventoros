# GRAVEL network edition for Windows

The network edition has one central shop computer, one PostgreSQL database on that computer, and one browser application served by that computer. Owner and employee devices use a browser; they do not install GRAVEL and do not receive local databases. The offline edition remains a separate single-computer SQLite installation using `Install-Gravel.ps1` and `Start-Gravel.ps1`.

```text
Owner/employee browser ── HTTPS ──┐
                                 ├── central Windows shop computer
LAN browser ───────────── HTTPS ─┘      ├── GRAVEL PHP app (loopback only)
                                        ├── PostgreSQL (loopback only)
                                        └── protected GRAVEL data/backups
```

## First installation

Run these commands in an elevated PowerShell session on the central shop computer. Keep the application and data paths separate. `Install-GravelNetwork.ps1` refuses an existing target and never mirrors over an existing application.

```powershell
.\Install-GravelNetwork.ps1 -SourceRoot 'C:\path\to\GRAVEL-Windows-Offline' `
  -InstallRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network'

.\Initialize-GravelNetwork.ps1 `
  -PublicUrl 'https://gravel.shop.example' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -DatabaseHost '127.0.0.1' -DatabaseName 'gravel' -DatabaseUser 'gravel_app'
```

Install PostgreSQL as a service on that same central computer first. Create one database and a least-privilege application role, and keep PostgreSQL listening on loopback. Initialize GRAVEL under the Windows account that will run it; the PostgreSQL password is stored with Windows DPAPI encryption for that account. The profile contains no SQLite database.

Start GRAVEL with `Start-GravelNetwork.ps1`. It checks for PHP 8.4.1+ with PDO PostgreSQL and starts the app on `127.0.0.1:43127`. The app port is loopback-only; never open it on the router or Windows Firewall. Migrations are not run at startup. Complete the one-time installer through the HTTPS proxy at `/install`, then save the owner account credentials securely.

## Browser access and TLS

Place an HTTPS reverse proxy on the central computer in front of `http://127.0.0.1:43127`. Use `https://gravel.shop.example` as the shared browser address. For the LAN, configure split-horizon DNS so that hostname resolves to the central computer's private address and the local reverse proxy presents a valid certificate for that hostname. For remote access, use an outbound Cloudflare Tunnel protected by Cloudflare Access (owner identity allowlist and MFA); route it to the loopback reverse proxy. The tunnel makes no inbound router port mapping. Set `TRUSTED_PROXIES` to the exact local proxy address; do not trust arbitrary proxy headers.

Staff and owners need only a browser and their existing identity provider sign-in. Both routes reach the same central GRAVEL process and PostgreSQL database. Do not configure per-device databases, synchronization jobs, public PostgreSQL access, or direct public access to the PHP port. The LAN hostname can work without Internet when local DNS, certificate, and reverse proxy stay on the shop network; remote access requires the Internet and the tunnel service.

The public hostname, DNS provider, certificate mechanism, and Cloudflare Access identities must be chosen for the real shop before deployment. No tunnel, certificate, firewall rule, or live service is created by this development change.

## Backups

Run `Backup-GravelNetwork.ps1` on the central computer under the same Windows account. It briefly stops the GRAVEL web process, writes a PostgreSQL custom-format dump with `pg_dump`, verifies that `pg_restore --list` can read it, copies GRAVEL storage/configuration, and writes a SHA-256 manifest. PostgreSQL remains local; browser devices never connect to port 5432.

Use an encrypted, access-controlled volume for `C:\ProgramData\GRAVEL\Network\Backups` and copy verified backups to a separate protected destination. A PostgreSQL restore/rollback workflow is a separate operation and must restore into a staging database before replacing the live database; do not use `pg_restore --clean` against customer data as an ad hoc recovery step.

## Boundaries

- SQLite, backups, configuration and uploads for standalone edition stay in its per-install data root.
- PostgreSQL, sessions, cache, configuration, uploads and backups for network edition stay on the central shop computer.
- Network clients receive HTML/JS over HTTPS and hold no authoritative business data.
- Only the central application account connects to PostgreSQL; the database does not accept employee/owner device connections.
- Updating the network edition will back up the one central PostgreSQL database and app data, migrate that database once, health-check the central app, and switch all browsers to that updated app. No device synchronization is involved.
