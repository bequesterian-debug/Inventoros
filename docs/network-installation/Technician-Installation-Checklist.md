# GRAVEL Network Edition — Technician Installation Checklist

Use this checklist at the client site. Tick each item only after you see the result yourself.
Do not write passwords in this checklist. Store passwords in the client's password manager or a sealed envelope.

**Client:** ______________________________  **Date:** ______________  **Technician:** ____________________
**Server computer name:** __________________  **Server LAN IP:** __________________  **Setup (A/B/C/D):** ______

## 1. Client information and server choice

- [ ] Setup chosen: one computer / shop LAN / remote owner (Tailscale) / combined.
- [ ] Business name recorded for Organization Name.
- [ ] Owner admin name and email recorded.
- [ ] Employee names and emails collected (optional for day one).
- [ ] Server computer chosen and client agrees it stays on during shop hours.
- [ ] LAN hostname agreed, for example `gravel.home.arpa`.
- [ ] Client approved a Tailscale decision: now / later / no.
- [ ] Backup destination and schedule agreed with the client.

## 2. Windows, hardware, storage, and network readiness

- [ ] Windows is 64-bit (Windows 11 preferred, or Windows 10 1809+ with the out-of-support risk explained).
- [ ] PowerShell version is 5.1 or later.
- [ ] Processor is x64. Record model: ______________________________________
- [ ] Core 2 Duo E7500 / no-AVX risk explained if applicable.
- [ ] Disk check passed: at least 1 GB free for install; enough extra space for database, uploads, and backups.
- [ ] Network profile is **Private** on the shop LAN.
- [ ] Server LAN IP recorded; DHCP reservation requested from the router owner.
- [ ] Sleep and hibernation disabled for the server.

## 3. Required software

- [ ] Official EDB PostgreSQL 16 (64-bit) installed on the server.
- [ ] Service `postgresql-x64-16` is **Running** and set to Automatic.
- [ ] PostgreSQL `postgres` superuser password is in the client's password manager.
- [ ] No GRAVEL database or roles were created by hand.
- [ ] Port 5432 was not opened in the router or firewall.

## 4. Package check and installation

- [ ] Package copied fully to the server (not run from a ZIP).
- [ ] `Test-GravelNetworkPackage.ps1` passed: package validation OK, hashes, PHP 8.4.28, Caddy v2.11.9, 30 extensions, VC++ runtime OK.
- [ ] `Install-GravelNetwork.ps1` completed and installed to `C:\Program Files\GRAVEL\Network\Current`.
- [ ] `C:\ProgramData\GRAVEL\Network` exists and app/data folders are separate.
- [ ] Installed package check passed again.

## 5. Service account and permissions

- [ ] Dedicated local Windows account `GravelSvc` created with a strong password.
- [ ] `GravelSvc` password stored in the client's password manager.
- [ ] `GravelSvc` is a local Administrator (needed for elevated setup and server task).
- [ ] `GravelSvc` has **Log on as a batch job** (`SeBatchLogonRight`).
- [ ] Signed out and back in (or rebooted) after granting the batch logon right.
- [ ] All setup commands run in elevated PowerShell as `GravelSvc` (`whoami` checked).

## 6. Database and protected credentials

- [ ] `Initialize-GravelNetwork.ps1` completed as `GravelSvc`.
- [ ] Application role password entered at the hidden prompt; no password written in notes.
- [ ] Setup access code saved for the browser installer.
- [ ] `network.json` created with the loopback database host `127.0.0.1` and the agreed LAN HTTPS URL.
- [ ] `.env` has empty `DB_PASSWORD`.
- [ ] `Set-GravelPostgresSecurity.ps1` completed: loopback only, strict `pg_hba.conf`, Automatic startup, recovery, firewall block rule.
- [ ] `Initialize-GravelPostgresRoles.ps1` completed: `gravel_app`, `gravel_backup`, `gravel_maint`; three different passwords; DPAPI files created.
- [ ] `Invoke-GravelNetworkMigration.ps1` completed and core tables exist.
- [ ] `Test-GravelPostgresSecurity.ps1` passed with `GRAVEL PostgreSQL security validation OK.`
- [ ] `Secrets` ACL verified: only `GravelSvc` and `SYSTEM`.

## 7. HTTPS, certificate, and automatic startup

- [ ] `Register-GravelNetworkService.ps1` completed with **LogonType Password**.
- [ ] `GRAVEL-Network-Server` task started and healthy.
- [ ] Ports `8081` and `9000` listen on `127.0.0.1` only.
- [ ] Port `5432` listens on `127.0.0.1` only.
- [ ] `Export-GravelNetworkCaCertificate.ps1` exported `gravel-lan-root.crt` (public certificate only).
- [ ] No `.key` file was copied or shared.
- [ ] `Protect-GravelCaddyData.ps1 -VerifyOnly` passed.
- [ ] `gravel-lan-root.crt` trusted on the server computer.
- [ ] `https://gravel.home.arpa/up` opens on the server with no certificate warning.

## 8. Shop LAN access

- [ ] Firewall rule `GRAVEL Network HTTPS (Private LAN)` exists: Inbound, Allow, TCP 443, **Private** profile only.
- [ ] Firewall does **not** allow 443 on Public, does not allow 8081, 9000, or 5432.
- [ ] Hostname resolves to the server IP on every shop client (router DNS preferred, or hosts file).
- [ ] Root certificate trusted on every shop client computer and device.
- [ ] Login page opens on a second shop computer with no certificate warning.
- [ ] From a second computer: `Test-NetConnection <server-IP> -Port 443` is **True**; ports **5432**, **8081**, and **9000** are **False**.
- [ ] Plain `http://` does not provide a GRAVEL login page.
- [ ] Shop GRAVEL works with the shop internet disconnected (LAN only).

## 9. Browser setup

- [ ] `/install` opened with the setup token.
- [ ] Requirements page showed **All requirements met!**
- [ ] Create Admin Account completed: Organization Name, owner name, owner email, strong password.
- [ ] **Installation Complete!** page reached.
- [ ] Owner signed in at `https://gravel.home.arpa/login`.
- [ ] Test product, customer, and order created, then visible on a second shop computer (same data).
- [ ] Test order/data removed or clearly marked as test data before handover (if the client wants a clean start).

## 10. Employee accounts and permissions

- [ ] At least one employee account created: Base Role **Member**, Additional Roles **Shop Employee**.
- [ ] Employee signs in successfully on a shop computer.
- [ ] Employee sees daily shop menus, not owner menus.
- [ ] Employee gets **403 Access Denied** on `/users` and `/settings`.
- [ ] Client knows how to add or edit users (**Users > Add User** or pencil icon).

## 11. Optional Tailscale remote access (skip if not chosen)

- [ ] Tailscale installed and signed in on the server and owner device, same tailnet.
- [ ] MagicDNS and HTTPS Certificates enabled in Tailscale admin console.
- [ ] Tailscale URL recorded with `Update-GravelNetworkProfile.ps1` (if used).
- [ ] Server restarted and healthy after profile update.
- [ ] `tailscale serve --bg http://127.0.0.1:8081` run; `tailscale serve status` shows the listener.
- [ ] Owner device opens `https://<device>.<tailnet>.ts.net` with no warning.
- [ ] Owner sees the same business data.
- [ ] Activity log shows the owner's tailnet IP, not `127.0.0.1` (live Tailscale test).
- [ ] Ports 5432, 8081, and 9000 are not reachable over Tailscale.
- [ ] Owner knows remote access needs internet and Tailscale on both devices.

## 12. Backups and restore readiness

- [ ] `Register-GravelBackupTask.ps1` completed with an agreed daily time.
- [ ] `GRAVEL-Network-Backup` task exists, is enabled, and uses **Password** logon.
- [ ] Backup policy saved at `C:\ProgramData\GRAVEL\Network\backup-policy.json`.
- [ ] First manual backup created and verified at `C:\ProgramData\GRAVEL\Network\Backups\<backup-id>`.
- [ ] External drive backup tested if configured (NTFS/ReFS, BitLocker/device encryption).
- [ ] Offsite copy tested if configured (encrypted or access-controlled).
- [ ] `Test-GravelBackup.ps1` passed with `GRAVEL backup diagnostics OK.`
- [ ] Client shown the backup folder path and told backups contain confidential data.
- [ ] Restore steps explained to the client; restore test done on a test copy or marked as a follow-up item.

## 13. Reboot and final checks

- [ ] Server restarted; without signing in, GRAVEL opens from a client after 2–3 minutes.
- [ ] PostgreSQL and `GRAVEL-Network-Server` start automatically after reboot.
- [ ] `Test-GravelPostgresSecurity.ps1`, `Test-GravelBackup.ps1`, and package check all pass at the end.
- [ ] Client Handover Checklist completed and signed.
- [ ] Any untested item listed in the manual is recorded as a follow-up and explained to the client.

**Technician signature:** ______________________________  **Client signature:** ______________________________
