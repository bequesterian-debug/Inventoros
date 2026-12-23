# GRAVEL Network Edition — Client Handover Checklist

Complete this checklist with the client before you leave. Keep it in the client's records.
**Never write actual passwords, recovery codes, or private keys in this document.** Put them in the client's password manager or a sealed envelope.

**Client business name:** ______________________________________
**Handover date:** ______________________  **Technician:** ______________________
**Client representative:** ______________________________________

## 1. Server computer and service account

- [ ] Server computer name: ______________________________________
- [ ] Server location in the shop: ______________________________________
- [ ] Server LAN IP address: ______________________________________
- [ ] Server computer must stay **switched on** during shop hours. Client understands this.
- [ ] Sleep and hibernation are disabled on the server.
- [ ] Windows service account name: `GravelSvc` (or: ______________________). Password is in the password manager, not here.
- [ ] Client knows not to change the Windows account password without contacting support, because the startup and backup tasks store it.
- [ ] Client knows not to stop the PostgreSQL service or the `GRAVEL-Network-Server` task.

## 2. Browser address and access

- [ ] Shop LAN address to use in the browser: `https://______________________________`
- [ ] HTTPS only. There is no plain `http://` address for login.
- [ ] Client knows how to open GRAVEL in Chrome, Edge, Firefox, or Safari.
- [ ] Shop computers do not need GRAVEL installed. They use the same central system and data.
- [ ] Shop access works without internet.
- [ ] Browser shows no certificate warning on shop computers. (If not, do not hand over until fixed.)

## 3. Remote owner access (optional — tick if configured)

- [ ] Remote access provider: **Tailscale**.
- [ ] Remote address: `https://______________________________` (the `.ts.net` address).
- [ ] Tailscale is installed and connected on the server and on the owner's device.
- [ ] Owner knows remote access needs internet and Tailscale on both devices.
- [ ] Owner knows not to share Tailscale access or GRAVEL login details.
- [ ] No ports were opened on the router. PostgreSQL is not exposed to the internet.
- [ ] If remote access is not configured: client understands it is optional and can be added later.

## 4. Administrator access handover

- [ ] First administrator account email: ______________________________________
- [ ] Administrator password handed over securely: password manager entry / sealed envelope (circle one).
- [ ] Administrator signed in successfully and changed the password if required.
- [ ] Client knows the administrator account has full access, including users, roles, settings, reports, and deletes.
- [ ] Client knows how to create another owner or manager account only when needed.
- [ ] Client knows the installer at `/install` is closed and cannot be reused.
- [ ] Setup token has been removed from `.env` by the completed installer.

## 5. Employee setup

- [ ] Employee accounts created: ______ accounts.
- [ ] Employee setup method shown: **Users > Add User > Base Role: Member > Additional Roles: Shop Employee**.
- [ ] Client knows employees sign in with their email and password at the same browser address.
- [ ] Client knows **Shop Employee** can do daily sales, customers, orders, payments, and receipts.
- [ ] Client knows **Shop Employee** cannot open users, roles, settings, reports, activity logs, imports/exports, or deletes.
- [ ] Client knows how to reset an employee password (**Users > Edit**). Email reset links are not sent by default.
- [ ] Client knows how to change an employee's roles (**Users > Edit**).

## 6. Backups

- [ ] Automatic backup task `GRAVEL-Network-Backup` is registered and enabled.
- [ ] Daily backup time: ____________ (24-hour time).
- [ ] Local backup folder: `C:\ProgramData\GRAVEL\Network\Backups`
- [ ] First verified backup exists. Backup ID / date: ______________________________________
- [ ] External backup drive or folder (if configured): ______________________________________
- [ ] Offsite copy location (if configured): ______________________________________
- [ ] Client knows backups hold confidential business data and must be stored securely (encrypted drive/folder, restricted access).
- [ ] Client knows external drives must be NTFS or ReFS and encrypted (for example BitLocker).
- [ ] Client shown how to check backup status or call support for `Test-GravelBackup.ps1`.
- [ ] Client warned: Do not copy old `Secrets` files to another computer; they only work on this computer and account.
- [ ] Client knows how to request a restore: call support, provide the backup folder name/date, and do not delete old databases or folders.
- [ ] Restore test completed on a test copy, or recorded as a required follow-up before relying on backups.

## 7. Basic operating instructions

- [ ] Turn on the server computer and wait 2–3 minutes before opening GRAVEL in the morning.
- [ ] Open the browser and go to the HTTPS address above.
- [ ] Sign in with your own email and password. Do not share accounts.
- [ ] If the server is off, other computers cannot use GRAVEL. Turn the server on.
- [ ] If the internet is down, shop computers still work on the shop LAN. Remote owner access will not work until internet returns.
- [ ] If a shop computer cannot connect, check that it is on the shop Wi-Fi/cable and the server is on.
- [ ] Do not change network settings, firewall rules, or PostgreSQL settings.
- [ ] Do not plug in unknown USB drives or install other web servers on the server computer.
- [ ] Keep the server in a dry, ventilated place and clean dust from vents regularly.
- [ ] Report errors with the exact message and time to support.

## 8. Support arrangements

- [ ] Support contact name / company: ______________________________________
- [ ] Support phone: ______________________________________
- [ ] Support email / WhatsApp: ______________________________________
- [ ] Support hours: ______________________________________
- [ ] Emergency procedure (server failure, suspected data loss): call support first. Do not reinstall or delete files.
- [ ] Client knows where this manual and the handover checklist are stored:
  `docs\network-installation\` in the installation documentation.
- [ ] Any follow-up items or untested items recorded here:
  ______________________________________________________________________
  ______________________________________________________________________

## 9. Client acknowledgement

- [ ] I received the handover explanation.
- [ ] I received the administrator login securely (not in this document).
- [ ] I understand the server must stay on, backups must be protected, and passwords must not be shared.
- [ ] I understand the support arrangements.

**Client signature:** ______________________________  **Date:** ______________

**Technician signature:** ______________________________  **Date:** ______________
