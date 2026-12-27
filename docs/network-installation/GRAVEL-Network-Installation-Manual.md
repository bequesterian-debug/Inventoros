# GRAVEL Network Edition — Customer Installation Manual

This manual is for the technician who installs GRAVEL Network Edition at a client shop.
It uses simple English and numbered steps. It does not assume that you are a software developer or a network expert.

**Package covered:** `GRAVEL-Network-win-x64` (GRAVEL `0.1.0-alpha.4`, PHP `8.4.28`, Caddy `v2.11.9`, Windows x64).
**Database:** PostgreSQL 16 x64, installed separately on the same central computer.
**Document version:** December 2026.

> **Important:** This manual is for **GRAVEL Network Edition** only.
> The **Offline Edition** uses a local SQLite database and different scripts (`Install-Gravel.ps1`, `Start-Gravel.ps1`, `Backup-Gravel.ps1`, `Restore-Gravel.ps1`). Do not mix the two editions.
> The Desktop package is also separate. Do not install Network Edition over an existing Offline Edition, Desktop package, or ElectroManager install.

---

## How to read this manual

- Text in `grey boxes` is a command or a file path. Type commands exactly as shown, then press **Enter**.
- Replace values in angle brackets, such as `<server-IP>`, with your real values.
- "Elevated PowerShell" means PowerShell opened with **Run as administrator**.
- "Service account" means the dedicated Windows account named `GravelSvc` in this manual. You can use another name, but use the same account everywhere.
- Never write real passwords in this manual, in checklists, in tickets, or in chat. Store passwords in the client's password manager or in a sealed handover envelope.

### Simple words used in this manual

| Word | Meaning in this manual |
|---|---|
| Server computer | The one main shop computer that runs GRAVEL and the database. |
| Client computer | Any other computer, phone, or tablet that opens GRAVEL in a web browser. |
| LAN | Local Area Network. The private network inside the shop (cable or Wi-Fi). |
| Browser | Google Chrome, Microsoft Edge, Firefox, or Safari. |
| HTTPS | The secure form of a web address. It starts with `https://`. |
| Certificate | A small file that lets the browser trust HTTPS. Caddy creates a private shop certificate authority for this. |
| CA | Certificate Authority. The part of Caddy that creates and signs the shop's HTTPS certificates. |
| Loopback | The computer talking to itself. The address is `127.0.0.1`. Other computers cannot use it. |
| PostgreSQL | The database program that stores all business data. |
| Service | A Windows program that runs in the background, also when nobody is logged in. |
| Scheduled task | A Windows job that starts a program at boot or at a set time. |
| DPAPI | Windows data protection. It encrypts a password so that only one Windows account on one computer can read it. |
| Tailscale | An optional private network tool. It lets the owner reach the shop computer from outside the shop. |

---

# Part 1 — Choose the setup

There is always **one central GRAVEL application** and **one central PostgreSQL database**.
They run on one central shop computer, called the **server computer** in this manual.

Other computers do not install GRAVEL. They do not have their own database.
They open the same GRAVEL system in a web browser and use the same central business data.

## Setup A — One computer

The client uses one computer for GRAVEL.
The browser, the GRAVEL application, and PostgreSQL are all on that computer.
The GRAVEL web server still uses HTTPS and a shop certificate. This is the Network Edition on one computer, not the SQLite Offline Edition.

![One computer setup](diagrams/one-computer.svg)

- **What the client gets:** One computer that runs everything and one browser address.
- **Internet needed for daily use:** No.
- **Tailscale needed:** No.

## Setup B — Multiple shop computers (shop LAN)

One computer is the server. Other shop computers connect through the shop's local network (cable or Wi-Fi).
All computers use the same database and see the same products, orders, stock, and payments.

![Multiple shop computers on the shop LAN](diagrams/shop-lan.svg)

- **What the client gets:** The server computer plus any number of shop client computers with a modern browser.
- **Internet needed for daily use:** No. The shop LAN works without internet.
- **Tailscale needed:** No.
- **Server rule:** The server computer must stay switched on while other computers need GRAVEL.

## Setup C — Remote owner access (one shop computer + Tailscale)

This is Setup A or Setup B, plus optional remote access for the business owner.
The owner's laptop or phone joins the same private Tailscale network as the shop server.
Tailscale gives the connection an HTTPS certificate that remote devices trust.
GRAVEL is still reached through the one central application and database.

![Remote owner access through Tailscale](diagrams/remote-owner.svg)

- **What the client gets:** Shop access as in Setup A or B, plus the owner can open GRAVEL from outside the shop.
- **Internet needed for shop LAN use:** No.
- **Internet needed for remote owner access:** Yes. The owner device and the shop server must both reach Tailscale.
- **Tailscale needed on the server and on the owner device:** Yes. Same Tailscale account/network (tailnet).

## Setup D — Combined setup (several shop computers + remote owner)

This is the full arrangement. Employees use several shop computers on the LAN.
The owner uses a laptop or phone remotely through Tailscale.
Both entry points reach the same GRAVEL application, the same PostgreSQL database, and the same business data.

![Combined shop LAN and Tailscale setup](diagrams/combined.svg)

## Summary table

| Setup | Server computer | Shop client computers | Owner remote device | Central app + DB | Internet for daily shop use |
|---|---|---|---|---|---|
| A — One computer | Same computer | None | None | Yes, on that computer | No |
| B — Multiple shop computers | 1 | 1 or more on shop LAN | None | Yes, on the server | No |
| C — Remote owner only | 1 | None | 1 or more with Tailscale | Yes, on the server | No (remote access needs internet) |
| D — Combined | 1 | 1 or more on shop LAN | 1 or more with Tailscale | Yes, on the server | No (remote access needs internet) |

### How the parts connect (plain text view)

```text
Shop client browsers ── HTTPS through shop LAN ──┐
                                                 v
Owner device ── Tailscale HTTPS ──> Tailscale Serve ── loopback HTTP ──> Caddy
                                                                          │
                                                                          ├──> php-cgi (GRAVEL app)
                                                                          │        │
                                                                          │        v
                                                                          └──> PostgreSQL (127.0.0.1:5432 only)
```

- Caddy is the web server. It accepts HTTPS from the shop LAN and from the loopback-only Tailscale listener.
- `php-cgi.exe` runs GRAVEL. It listens only on `127.0.0.1:9000`. A hidden crash guardian and supervisor (`Watch-GravelPhpCgi.ps1`), started in `-Guardian` mode by the `GRAVEL-Network-Server` task, keep one supervisor running, check the `php-cgi.exe` executable path and start time (and owner SID when available) plus the loopback FastCGI listener, and restart `php-cgi.exe` automatically if it exits or becomes unhealthy. The stop scripts never terminate an unverified process. If process termination cannot be confirmed, the stop scripts keep the PID, identity and stop-marker files and report an error. They write events to `C:\ProgramData\GRAVEL\Network\Logs\php-cgi-supervisor.log`.
- PostgreSQL listens only on `127.0.0.1:5432`. It is never opened to the shop LAN or the internet.

---

# Part 2 — Install GRAVEL step by step

Do the steps in order. Do not skip a step. If a step fails, use the "If it fails" part of that step before you continue.

## Step 1 — Ask the client and collect what you need

**What to do:** Before you travel, ask the client for the items below. Write the answers in your job sheet.

**What to ask:**

1. **Which setup do you need?** Setup A, B, C, or D (see Part 1).
2. **Business details:** Legal/trading name of the shop. This becomes the Organization Name in GRAVEL.
3. **Server computer choice:** Which computer will stay on during shop hours? See Step 2.
4. **Owner and staff details:** Name and email for the first administrator (owner). List of employees who need GRAVEL accounts, with names and emails.
   GRAVEL login uses an email address and password. GRAVEL does not send login emails by default, so these email addresses are mainly account names.
5. **Remote access decision:** Does the owner want Tailscale remote access now, later, or never? This is optional.
6. **Backup destination:** Where should a second copy of backups go? For example, an external drive or an encrypted mounted folder. This is optional but strongly recommended.
7. **Shop network details:** Who controls the shop router? Can the router add a DNS name for the server? What is the server's LAN IP address or DHCP reservation?
8. **PostgreSQL superuser password:** The client or the technician will choose it during PostgreSQL installation. Store it in the client's password manager. It is needed only for setup and recovery.

**Information the client must provide or approve:**

- Access to the server computer and permission to install software and restart it.
- The Windows service account name and password policy. This manual uses `GravelSvc` as a dedicated local Windows account.
- Permission to add an HTTPS firewall rule on the **Private** network profile only.
- A decision on the LAN hostname. The default is `gravel.home.arpa`. Another example is `shop.gravel.lan`.
- A decision on the remote access method: **Tailscale only**. GRAVEL Network Edition does not support Cloudflare Tunnel or a cloud database.

**Success looks like:** You have all answers above, you have the owner's admin email, and you know which computer is the server.

**If it fails:** Do not guess. Call the client and record the answer. You cannot finish the installation safely without the server choice, admin email, LAN hostname plan, and backup decision.

---

## Step 2 — Choose the main server computer

**What to do:** Pick one Windows 64-bit computer to be the central server. This is the computer that runs PostgreSQL, GRAVEL, Caddy, and the scheduled tasks.

**Where to click:** Use this checklist with the client:

- [ ] It is a **64-bit Windows** computer (Windows 11 x64 preferred; Windows 10 x64 only with the warning in Step 3).
- [ ] It stays in the shop, in a dry and ventilated place, connected by cable (preferred) or stable Wi-Fi.
- [ ] It stays **powered on** during shop hours. Sleep and hibernation will be disabled in Step 3.
- [ ] It has a modern 64-bit processor. Avoid the old Core 2 Duo E7500 if possible (see Step 3).
- [ ] It has enough free disk space. The scripts refuse to install with less than **1 GB free**. Plan for more, because default backups reserve about **2.5 GB** before a backup starts.
- [ ] It is not also used for heavy work that might shut it down or overload it.
- [ ] You can sign in to it with an administrator account.

**What information to enter:** None at this step. Record the chosen computer's name and location.

**Success looks like:** The client agrees that this computer is the server and will stay on.

**If it fails:** If the client has no suitable computer, stop and plan a server purchase or upgrade. Do not install on an unsupported computer and promise that it will work.

---

## Step 3 — Check Windows, hardware, storage, and network readiness

**What to do:** On the chosen server computer, sign in with an administrator account and open **PowerShell**. Check each item below.

### 3.1 Windows version and PowerShell

**Where to click or run:** Press **Win + R**, type `winver`, and press Enter. Then run:

```powershell
$PSVersionTable.PSVersion
```

**What information to enter:** None.

**Success looks like:**
- `winver` shows **Windows 10 x64** or **Windows 11 x64**.
- For Windows 10, the version is **1809 or later** (recommended).
- PowerShell shows **5.1** or later.

**Windows 10 support risk (read this to the client):**
Windows 10 is no longer in standard Microsoft support. It does not receive normal security updates. Use Windows 11 x64 where the hardware supports it. If the client keeps Windows 10, record the risk in the handover and prefer Microsoft Extended Security Updates where available.

### 3.2 Processor, memory, and disk

Run:

```powershell
Get-CimInstance Win32_Processor | Select-Object Name, AddressWidth, NumberOfCores
Get-CimInstance Win32_ComputerSystem | Select-Object TotalPhysicalMemory
Get-PSDrive -Name C | Select-Object Used, Free
```

**Success looks like:**
- `AddressWidth` is **64**.
- Windows sees the full memory installed.
- The C: drive has at least **1 GB free** for install, and enough space for the database, uploads, and backups. For a small shop, keep at least **10 GB free** and add space for external backups.

**Hardware compatibility limitation:**
The known shop computer in project notes is a **Core 2 Duo E7500**. It is 64-bit, but it has **no AVX**. PHP 8.4 and PostgreSQL 16 are **not verified on that CPU**. GRAVEL uses bundled PHP 8.4.28 and Caddy v2.11.9. The package validator passed on the development computer, not on the shop computer. If the server has that CPU, do a test install first and confirm PHP starts before you rely on it.

### 3.3 Network address and network profile

Run:

```powershell
ipconfig
Get-NetConnectionProfile
```

**What information to enter:** Write down the IPv4 address for the shop network adapter. Example: `192.168.1.20`.

**Success looks like:**
- The server has a LAN IPv4 address.
- **NetworkCategory** shows **Private** for the shop network. If it shows **Public**, change it in Windows Settings: **Settings > Network & internet > Ethernet** (or **Wi-Fi**) > select the shop network > set **Network profile type** to **Private**.
- Ask the router administrator to reserve this IP for the server, so it does not change later.

### 3.4 Power settings (prevent sleep)

**Where to click:** **Settings > System > Power & sleep** (Windows 10) or **Settings > System > Power & battery** (Windows 11).
Set **Sleep** to **Never** for the plugged-in case. If the server is a laptop, also set **When I close the lid** to **Do nothing**.

Or run elevated PowerShell:

```powershell
powercfg /change standby-timeout-ac 0
```

**Success looks like:** The server does not sleep or hibernate while it is plugged in.

**If it fails:**
- PowerShell is older than 5.1: update Windows PowerShell or install the supported Windows update.
- Disk space is below 1 GB: free space or choose another server.
- Network profile will not stay Private: check with the network administrator. Do **not** allow GRAVEL HTTPS on the Public profile.
- Windows 10 is out of support: record it and recommend upgrade or Extended Security Updates.

---

## Step 4 — Install PostgreSQL 16 (required software)

PostgreSQL is **not** inside the GRAVEL package. Install it first as a native Windows service.

**What to do:**

1. On the server computer, open a browser and go to the official download page: `https://www.postgresql.org/download/windows/`.
2. Download the **EDB installer** for **PostgreSQL 16 (latest 16.x)**, **Windows x64**.
3. Run the installer. Use these answers:
   - **Installation Directory:** keep the default `C:\Program Files\PostgreSQL\16`.
   - **Select Components:** keep **PostgreSQL Server** and **Command Line Tools** (pgAdmin is optional).
   - **Data Directory:** keep the default `C:\Program Files\PostgreSQL\16\data`.
   - **Password:** enter a strong password for the PostgreSQL superuser named `postgres`. Write it in the client's password manager. Do not use a guessable password.
   - **Port:** `5432`.
   - **Locale:** keep the default, or use the shop's locale.
4. Finish the installer. Clear the checkbox for **Stack Builder** if it opens. You do not need Stack Builder.
5. Verify the service. Open **Services** (`services.msc`) or run:

```powershell
Get-Service -Name 'postgresql-x64-16'
```

**What information to enter:** The `postgres` superuser password (stored privately, not in this document).

**Success looks like:**
- The service `postgresql-x64-16` exists and is **Running**.
- Its startup type is **Automatic**. The GRAVEL script will also set this, recovery settings, loopback-only listening, and the firewall block rule in Step 8.
- `psql.exe` exists at `C:\Program Files\PostgreSQL\16\bin\psql.exe`.

**Do not do these things:**
- Do **not** create the `gravel` database or GRAVEL roles by hand. The GRAVEL scripts do that in Step 8.
- Do **not** open port `5432` in the router or Windows Firewall.
- Do **not** let PostgreSQL listen on the LAN. It must listen only on `127.0.0.1`.

**If it fails:**
- The installer cannot start: check that you are using a 64-bit Windows installer and that you have administrator rights.
- The service is not running: open **Event Viewer > Windows Logs > Application** and check the PostgreSQL log in `C:\Program Files\PostgreSQL\16\data\log`.
- Port `5432` is already in use: run `Get-NetTCPConnection -LocalPort 5432 -State Listen`. Stop the old PostgreSQL service or choose a different port and pass the same port to the GRAVEL scripts. The approved default is `5432`.
- The EDB installer test matrix lists Windows Server 2019/2022. Windows 10 x64 is listed by PostgreSQL as supported, but it is not certified by that matrix. Record this as a live test item.

---

## Step 5 — Check the GRAVEL installation package

**What to do:**

1. Copy the whole folder `GRAVEL-Network-win-x64` from the supplied media to the server, for example to `C:\GRAVEL-Install\GRAVEL-Network-win-x64`. Do not run GRAVEL from inside a ZIP file. Extract it fully first.
2. Sign in to Windows as the dedicated account you will use for GRAVEL (set up in Step 7). For now you can use an administrator account. Later steps must use the service account.
3. Open **elevated PowerShell**: right-click **Start**, then choose **Terminal (Admin)** or **Windows PowerShell (Admin)**.
4. Go to the package folder:

```powershell
cd 'C:\GRAVEL-Install\GRAVEL-Network-win-x64'
```

5. Check the package:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\deployment\windows\Test-GravelNetworkPackage.ps1 -PackageRoot (Get-Location)
```

**What information to enter:** None. The check is read-only. It does not install anything.

**Success looks like:** The last lines include:

```text
GRAVEL network package validation OK: C:\GRAVEL-Install\GRAVEL-Network-win-x64
  GRAVEL 0.1.0-alpha.4; PHP 8.4.28 NTS x64; Caddy v2.11.9
  Files checked by SHA-256: <number>
  Required PHP extensions verified: 30
  Caddyfile template validated; PostgreSQL separate (not bundled).
```

The validator checks every listed file hash, required PHP extensions, bundled PHP and Caddy versions, the three Microsoft Visual C++ runtime DLLs, the Caddyfile template, and that no secrets or development files are in the package.

**If it fails:**
- A checksum mismatch means the package is damaged or changed. Copy it again from the original media. Do not bypass the check.
- "missing file" means the folder copy was incomplete. Copy the whole folder again.
- PHP or Caddy does not start: this may be a CPU compatibility problem (see Step 3). Try the server with a newer CPU before continuing.
- Do not edit files inside the package to make the check pass.

---

## Step 6 — Install GRAVEL

**What to do:** From the same elevated PowerShell window in the package folder, run:

```powershell
.\deployment\windows\Install-GravelNetwork.ps1 `
  -SourceRoot (Get-Location) `
  -InstallRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network'
```

**What information to enter:** None. Do not add `-Resume` on a fresh install.

**What the script does:**
- Runs the package validator before copying.
- Copies the package to `C:\Program Files\GRAVEL\Network\Current`.
- Runs the validator again on the installed copy.
- Creates a link so uploaded files live under `C:\ProgramData\GRAVEL\Network\Storage`.
- Keeps application files and business data in separate folders, so updates can replace the application later.

**Success looks like:** The last lines include:

```text
GRAVEL network application installed to C:\Program Files\GRAVEL\Network\Current
Mutable application data will live under C:\ProgramData\GRAVEL\Network
Initialize the network profile next, ...
```

Also check that `C:\Program Files\GRAVEL\Network\Current\artisan` and `C:\ProgramData\GRAVEL\Network` exist.

**If it fails:**
- "Run Install-GravelNetwork.ps1 from an elevated PowerShell window": close PowerShell and open it with **Run as administrator**.
- "The target already exists": a previous install is there. Do **not** delete it blindly. If it is an earlier partial GRAVEL Network install, add `-Resume`. If it is another product or an Offline Edition, stop and choose a clean server or a new `InstallRoot`.
- "Source package is incomplete": copy the full package again and repeat Step 5.
- Less than 1 GB free: free space or use another disk/server.
- Robocopy copy failed: close programs that lock the folder (antivirus scan or Explorer window) and run again.

**Next:** all remaining scripts are run from the **installed** folder, not the package folder:

```powershell
cd 'C:\Program Files\GRAVEL\Network\Current\deployment\windows'
```

---

## Step 7 — Create the Windows service account and set permissions

GRAVEL must run as one dedicated Windows account. Several GRAVEL secrets are encrypted with Windows DPAPI. Only the same Windows account on the same computer can decrypt them. The scripts check this and stop if the wrong account is used.

**What to do:**

1. Sign in to the server with a local administrator account.
2. Open **Settings > Accounts > Other users** (Windows 11) or **Settings > Accounts > Family & other users** (Windows 10).
3. Click **Add account** / **Add someone else to this PC**.
4. Choose **Add a user without a Microsoft account** (wording varies).
5. Enter:
   - **User name:** `GravelSvc`
   - **Password:** a strong password. Store it in the client's password manager and record it in the handover.
   - Security questions: choose answers and store them securely.
6. Click **Next** and finish.
7. On the same settings page, select `GravelSvc`, click **Change account type**, and choose **Administrator**. This is needed so the account can run the elevated setup scripts and register the server task.
8. Sign out of the current Windows account and sign in as `GRAVEL-PC\GravelSvc` (replace `GRAVEL-PC` with the server's computer name). Confirm in PowerShell:

```powershell
whoami
```

It must show `<server-name>\gravelsvc`.

9. Open **elevated PowerShell** as `GravelSvc`: right-click **Start**, choose **Terminal (Admin)** or **Windows PowerShell (Admin)**.
10. Grant the service account the right **Log on as a batch job**. The server task needs this right to start at boot while the account is logged off. GRAVEL will not weaken the task to an interactive logon.

**Option A — Local Security Policy (Windows Pro, Enterprise, Education):**

1. Press **Win + R**, type `secpol.msc`, press Enter.
2. Open **Local Policies > User Rights Assignment**.
3. Double-click **Log on as a batch job**.
4. Click **Add User or Group**, type `GravelSvc`, click **Check Names**, then **OK** and **OK**.

**Option B — Command fallback if `secpol.msc` is not available (for example Windows Home):**

Run elevated PowerShell as `GravelSvc`:

```powershell
$sid = (New-Object System.Security.Principal.NTAccount("$env:USERDOMAIN\$env:USERNAME")).Translate([System.Security.Principal.SecurityIdentifier]).Value
Write-Host "Service account SID: $sid"
secedit /export /cfg "$env:TEMP\gravel-user-rights.inf" /areas USER_RIGHTS
notepad "$env:TEMP\gravel-user-rights.inf"
```

In Notepad, find the line starting `SeBatchLogonRight`. Add `,*<SID>` at the end of that line, using the SID printed above. Save and close Notepad. Then run:

```powershell
secedit /configure /db "$env:WINDIR\security\local.scc" /cfg "$env:TEMP\gravel-user-rights.inf" /areas USER_RIGHTS
```

11. Sign out and sign back in as `GravelSvc`, or restart the server. The new right takes effect at the next sign-in.

**What the scripts set automatically (do not set these by hand):**
- `C:\ProgramData\GRAVEL\Network` and its files: only `GravelSvc` and `SYSTEM` have access. Inheritance is removed.
- `C:\ProgramData\GRAVEL\Network\Secrets`: only `GravelSvc` and `SYSTEM`.
- `C:\ProgramData\GRAVEL\Network\CaddyData`: only `GravelSvc` and `SYSTEM`, including Caddy CA private keys.

**Success looks like:**
- `whoami` shows the service account.
- `GravelSvc` is in the local **Administrators** group and has **Log on as a batch job**.
- You have the `GravelSvc` password in the password manager.

**If it fails:**
- `whoami` shows a different account: sign out and sign in again as `GravelSvc`.
- `secpol.msc` is missing: use Option B.
- The SID export/import fails: check that PowerShell is elevated. Keep a copy of the exported `.inf` before editing. Do not continue to Step 9 without this right.
- Do not continue with a personal account or an account that changes. DPAPI secrets would become unreadable later.

---

## Step 8 — Set up the database and protected credentials

Run every command in this step from the installed folder, in **elevated PowerShell signed in as `GravelSvc`**:

```powershell
cd 'C:\Program Files\GRAVEL\Network\Current\deployment\windows'
```

### 8.1 Create the GRAVEL profile and application credential

**What to do:** Run:

```powershell
.\Initialize-GravelNetwork.ps1 `
  -LanUrl 'https://gravel.home.arpa' `
  -TailscaleUrl '' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -DatabaseHost '127.0.0.1' -DatabaseName 'gravel' -DatabaseUser 'gravel_app'
```

Replace `https://gravel.home.arpa` with another hostname only if the client approved it. It must start with `https://`.

**What information to enter:** When prompted:

```text
PostgreSQL password for the GRAVEL application role (gravel_app):
```

Type a strong password and press Enter. Input is hidden. This password is stored encrypted with DPAPI in `C:\ProgramData\GRAVEL\Network\Secrets\postgres-password.xml` for `GravelSvc`. You do not need to type it again.

**Success looks like:**
- The script prints "Created the GRAVEL network profile at C:\ProgramData\GRAVEL\Network".
- It prints the LAN HTTPS URL.
- It prints "Initial setup: https://gravel.home.arpa/install".
- It prints **"Setup access code: <long code>"**. Copy this code to a safe place. You need it in Step 11.
- It prints the service account used for Caddy CA data.
- `.env` has an empty `DB_PASSWORD` line.

**Important:**
- Run this under `GravelSvc`, not under another administrator account.
- If you later need to finish a partial install, add `-Resume`. It keeps existing `.env`, `network.json`, and secrets. Do not rerun without `-Resume` on an existing profile.

**If it fails:**
- "A GRAVEL data profile already exists": this is not a first install. For a partial GRAVEL install, add `-Resume`. Otherwise stop and check with a senior technician.
- "Run Initialize-GravelNetwork.ps1 under the GRAVEL service account": sign in as `GravelSvc` and open elevated PowerShell again.
- "missing ...": repeat Step 6. The script needs the installed `artisan`, `runtime`, and `vendor` files.
- Less than 1 GB free: free disk space.

### 8.2 Protect PostgreSQL (loopback only, strict login rules, firewall block)

**What to do:** Run:

```powershell
.\Set-GravelPostgresSecurity.ps1 `
  -ServiceName 'postgresql-x64-16' -DatabasePort 5432 `
  -DatabaseName 'gravel' -AppRole 'gravel_app' `
  -BackupRole 'gravel_backup' -MaintRole 'gravel_maint' `
  -RestartService
```

**What information to enter:** None.

**What it does:**
- Backs up `postgresql.conf` and `pg_hba.conf` as `*.pre-gravel-<timestamp>.bak`.
- Sets PostgreSQL to listen only on `127.0.0.1`.
- Allows only the needed loopback logins with SCRAM passwords and rejects all remote addresses.
- Sets the service to **Automatic** startup and restart recovery (5s, 10s, 60s).
- Adds the Windows Firewall inbound **Block** rule `GRAVEL PostgreSQL Block TCP 5432` for all profiles.
- Restarts the service if you pass `-RestartService`.

**Success looks like:**
- "Windows Firewall block rule ready: GRAVEL PostgreSQL Block TCP 5432 (all profiles, TCP 5432)."
- "PostgreSQL service 'postgresql-x64-16' restarted and running."
- "PostgreSQL security configuration applied in C:\Program Files\PostgreSQL\16\data" (path may differ).

**If it fails:**
- "PostgreSQL service 'postgresql-x64-16' was not found": install PostgreSQL 16 (Step 4), or use the correct service name with `-ServiceName`.
- "Could not detect the PostgreSQL data directory": pass the data folder, for example `-DataDirectory 'C:\Program Files\PostgreSQL\16\data'`.
- Restart timed out: check the PostgreSQL log and Windows Event Log, then start the service manually with `Start-Service postgresql-x64-16`.
- The service cannot start after the config change: restore the `.pre-gravel-*.bak` files, check `listen_addresses` and `port`, and ask for help. Do not expose PostgreSQL to the LAN to "make it work".

### 8.3 Create the least-privilege database roles

**What to do:** Run:

```powershell
.\Initialize-GravelPostgresRoles.ps1 `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' -ServiceName 'postgresql-x64-16'
```

**What information to enter:** Hidden prompts:

1. `PostgreSQL password for backup role gravel_backup (...)` — choose a strong password.
2. `PostgreSQL password for maintenance role gravel_maint (...)` — choose a **different** strong password.
3. `PostgreSQL superuser (postgres) password` — the password chosen in Step 4.

The application, backup, and maintenance passwords must all be different. The script stores the backup and maintenance passwords as DPAPI files in `Secrets`. It uses the application password already stored in Step 8.1.

**What it does:**
- Creates or updates three roles and the `gravel` database.
- `gravel_app`: application runtime only. Data changes, no admin rights, no table creation.
- `gravel_backup`: backup only. Read-only access for `pg_dump`.
- `gravel_maint`: maintenance and migrations. Owns the database and schema, can create databases for safe restore staging. Not a superuser.
- Never drops roles, databases, or data. It does not run migrations.

**Success looks like:**

```text
GRAVEL PostgreSQL roles are ready in database 'gravel'.
Runtime role:    gravel_app (DML only, no superuser, no DDL)
Backup role:     gravel_backup (SELECT only)
Maintenance:     gravel_maint (database/schema owner, CREATEDB for staging restore, no superuser)
```

**If it fails:**
- "psql.exe was not found": install PostgreSQL 16 or pass `-PsqlPath 'C:\Program Files\PostgreSQL\16\bin\psql.exe'`.
- Superuser password rejected: type the same password chosen during the EDB install. Check Caps Lock.
- "passwords must be different": rerun and enter a different password for each role. If a secret file was already created with an old password, do not delete it without reviewing the recovery notes; ask the deployment lead.
- Task account mismatch: make sure you are running as `GravelSvc` and that no old `GRAVEL-Network-Server` task runs under another account.

### 8.4 Run the database migrations

**What to do:** Run:

```powershell
.\Invoke-GravelNetworkMigration.ps1 `
  -AppRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network'
```

**What information to enter:** None. The script decrypts the maintenance credential for `GravelSvc` and passes it only to the PHP process environment. It does not write a password into `.env`.

**What it does:** Creates the GRAVEL tables as the maintenance role, then checks that the core tables exist (`migrations`, `system_settings`, `organizations`, `users`, `roles`).

**Success looks like:**

```text
GRAVEL network database migrations are complete in 'gravel'.
Migrations ran as gravel_maint through the DPAPI credential. .env DB_PASSWORD stays empty.
```

**If it fails:**
- "Encrypted maintenance PostgreSQL credential not found": run Step 8.3 first.
- "could not connect" or migration error: check the PostgreSQL service, run Step 8.2 again, and confirm the role passwords are correct. Read the error text; the script masks passwords.
- Do not paste a password into `.env` to fix it. `Start-GravelNetwork.ps1` refuses a non-empty `DB_PASSWORD`.
- Do not run `php artisan config:cache` or `php artisan optimize`. A cached configuration would freeze the empty password.

### 8.5 Verify PostgreSQL security and readiness

**What to do:** Run:

```powershell
.\Test-GravelPostgresSecurity.ps1 `
  -ServiceName 'postgresql-x64-16' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -DatabaseName 'gravel' -AppRole 'gravel_app' `
  -BackupRole 'gravel_backup' -MaintRole 'gravel_maint'
```

**What information to enter:** None.

**Success looks like:**

```text
GRAVEL PostgreSQL security validation OK.
  [OK] ...
```

The checks cover the service state and recovery, the firewall block rule, the loopback-only listener, the Secrets folder ACL, role attributes and privileges, and database access.

**If it fails:**
- Each error names the problem, for example "Configuration drift", "Privilege drift", "Secrets ACL error", or "PostgreSQL is listening on non-loopback address".
- For configuration drift, rerun `Set-GravelPostgresSecurity.ps1` from Step 8.2.
- For role or privilege drift, rerun `Initialize-GravelPostgresRoles.ps1` from Step 8.3.
- For Secrets ACL errors, rerun `Initialize-GravelNetwork.ps1 -Resume` as `GravelSvc`.
- Do not continue until this command prints `GRAVEL PostgreSQL security validation OK.`

**Keep private:** The files in `C:\ProgramData\GRAVEL\Network\Secrets` are encrypted passwords for `GravelSvc` on this computer. Never copy them to another computer, email them, or put them in cloud storage. They will not decrypt on another computer.

---

## Step 9 — Configure HTTPS and the security certificate

GRAVEL Network Edition uses HTTPS only. Caddy creates its own private shop certificate authority (CA) on first start. It makes a certificate for the LAN hostname, for example `gravel.home.arpa`. There is no plain HTTP login page for the LAN.

### 9.1 Register the automatic startup task

The server task is named `GRAVEL-Network-Server`. It starts at boot, even when `GravelSvc` is logged off, and retries on failure.

**What to do:** In elevated PowerShell as `GravelSvc`, run:

```powershell
.\Register-GravelNetworkService.ps1 `
  -AppRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -PostgresServiceName 'postgresql-x64-16' `
  -TailscalePort 8081 -FastCgiPort 9000
```

**What information to enter:** When prompted, type the **Windows password for `GravelSvc`**. The task uses it to start at boot and to open DPAPI secrets. Windows Task Scheduler stores this password.

**What the script checks before registering:**
- The PostgreSQL service exists.
- The DataRoot ACL shows `GravelSvc` as the one service account, and the current account matches.
- `GravelSvc` can read `DataRoot`, `network.json`, and `.env`.
- All three DPAPI PostgreSQL credentials decrypt under `GravelSvc`.
- `GravelSvc` has **Log on as a batch job** (`SeBatchLogonRight`).

**Success looks like:**

```text
Registered Windows startup task 'GRAVEL-Network-Server' under account '<server>\GravelSvc' with password logon (LogonType Password verified).
It starts automatically at boot, even when the account is logged off, and retries up to 5 times (1-minute interval) on failure.
```

**If it fails:**
- "does not have the 'Log on as a batch job' user right": sign out and back in as `GravelSvc` after granting the right in Step 7, then run again elevated. Do not use `-InteractiveOnly` for the real server.
- "does not match the initialized GRAVEL service account": run the command as `GravelSvc`, or repair the profile with `Initialize-GravelNetwork.ps1 -Resume` as `GravelSvc`.
- "cannot decrypt the ... credential": you are in the wrong Windows account, or the profile was created by another account. Sign in as the account that created the profile. If it is damaged, follow the recovery guide.
- "LogonType 'Interactive'": enter the Windows password when prompted and do not pass `-InteractiveOnly`.

### 9.2 Start GRAVEL and confirm it is healthy

**What to do:** Start the scheduled task:

```powershell
Start-ScheduledTask -TaskName 'GRAVEL-Network-Server'
```

Wait up to 60–90 seconds. Then check the task and listeners:

```powershell
Get-ScheduledTaskInfo -TaskName 'GRAVEL-Network-Server' | Select-Object LastRunTime, LastTaskResult, NextRunTime
Get-NetTCPConnection -State Listen -LocalPort 443, 8081, 9000, 5432 -ErrorAction SilentlyContinue |
  Select-Object LocalAddress, LocalPort, OwningProcess
```

**What information to enter:** None.

**Success looks like:**
- `LastTaskResult` is `0` (or the task is still finishing its startup check).
- Port `8081` and port `9000` show **127.0.0.1** only.
- Port `5432` shows **127.0.0.1** (or `::1`) only.
- Port `443` is listening for Caddy.
- Logs in `C:\ProgramData\GRAVEL\Network\Logs` have no new fatal errors.

You can also open `https://gravel.home.arpa/up` after you trust the certificate in section 9.4. A healthy system shows a successful page, not a browser error.

**If it fails:**
- Read `C:\ProgramData\GRAVEL\Network\Logs\caddy.err.log`, `php-cgi.err.log`, and `php-cgi-supervisor.log`.
- "PostgreSQL service ... is not running": start it with `Start-Service postgresql-x64-16`, then run the task again.
- "database is not migrated": run Step 8.4.
- "Caddy CA private-key permission check failed": run the command as `GravelSvc` and check `Protect-GravelCaddyData.ps1 -DataRoot 'C:\ProgramData\GRAVEL\Network' -ServiceAccount 'GravelSvc' -VerifyOnly`.
- Do not change the Tailscale listener from `127.0.0.1` and do not open ports `8081`, `9000`, or `5432`.

### 9.3 Export the public shop root certificate

Caddy creates `root.crt` on first start. Client devices need this public root certificate so they trust the shop HTTPS certificate.

**What to do:** Run:

```powershell
.\Export-GravelNetworkCaCertificate.ps1 `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -OutputPath 'C:\ProgramData\GRAVEL\Network\Exports\gravel-lan-root.crt'
```

**What information to enter:** None.

**Success looks like:**

```text
Exported public GRAVEL LAN CA certificate: C:\ProgramData\GRAVEL\Network\Exports\gravel-lan-root.crt
```

Copy only this `.crt` file to the devices that need it. You can copy it to a USB drive or a temporary folder for transfer.

**Critical safety rule:** Never copy, share, or export any file ending in `.key` from `C:\ProgramData\GRAVEL\Network\CaddyData\pki`. Those are CA private keys. Anyone with a CA private key can make trusted certificates for the shop. The export script refuses to copy private keys.

**If it fails:**
- "GRAVEL local CA certificate not found": Caddy has not started yet. Check section 9.2 first.
- "Refusing to export a private key": choose a `.crt` file and a folder outside `CaddyData\pki`.
- Access denied: run as `GravelSvc` elevated. DataRoot is restricted to that account and `SYSTEM`.

### 9.4 Trust the shop root certificate on the server computer

**Where to click (Windows server):**

1. Open the folder `C:\ProgramData\GRAVEL\Network\Exports` (as `GravelSvc`).
2. Double-click `gravel-lan-root.crt`.
3. Click **Install Certificate**.
4. Choose **Local Machine**, then **Next**.
5. Choose **Place all certificates in the following store**.
6. Click **Browse**, choose **Trusted Root Certification Authorities**, click **OK**, then **Next** and **Finish**.
7. Accept the security warning for this shop certificate only. Close and reopen the browser.

**Success looks like:** Opening `https://gravel.home.arpa/up` in the server's browser shows no certificate warning, and the address bar shows a secure connection.

**If it fails:**
- "The import was successful" but the warning remains: close all browser windows and reopen the browser. Make sure you trusted the certificate under **Local Machine**, not only the current user, if other Windows users will use the browser.
- Wrong hostname warning: the address must match `-LanUrl`, for example `https://gravel.home.arpa`, not `https://127.0.0.1`.
- `ERR_CERT_AUTHORITY_INVALID`: the root certificate is not trusted on this device yet. Repeat the import.
- Do not click past a certificate warning and call the test passed.

---

## Step 10 — Set up access from other shop computers

Skip the client-device parts of this step for Setup A (one computer only), but still keep the firewall rule and Private network profile ready.

### 10.1 Allow HTTPS on the Private network profile only

**What to do:** On the server, in elevated PowerShell as an administrator (or as `GravelSvc`), run:

```powershell
New-NetFirewallRule -DisplayName "GRAVEL Network HTTPS (Private LAN)" `
  -Direction Inbound -Protocol TCP -LocalPort 443 -Profile Private -Action Allow
```

If the LAN URL uses a different port, change `-LocalPort 443` to that port.

**What information to enter:** None.

**Success looks like:** The rule is created. Check with:

```powershell
Get-NetFirewallRule -DisplayName "GRAVEL Network HTTPS (Private LAN)" | Select-Object Enabled, Direction, Action, Profile
```

It must show **Enabled: True**, **Inbound**, **Allow**, **Private**.

**Rules:**
- Allow only the **Private** profile. Never allow the **Public** profile.
- Never allow inbound ports `8081`, `9000`, or `5432`.
- Never forward port `5432` on the router.

**If it fails:**
- "Access is denied": open PowerShell with **Run as administrator**.
- The shop network shows as **Public**: change it to **Private** in Windows Settings (Step 3.3) first. Do not allow HTTPS on Public as a shortcut.

### 10.2 Make the hostname resolve to the server on the shop LAN

The browser address is a hostname, for example `gravel.home.arpa`. Every shop device must translate that name to the server's LAN IP address (for example `192.168.1.20`). The HTTPS certificate is made for that hostname, so do not use the raw IP address in the browser unless the certificate was made for it.

**Preferred method — router DNS record:**

1. Sign in to the shop router.
2. Find **DNS** or **Local DNS / Host entries / DHCP reservation**.
3. Add a record: `gravel.home.arpa` -> `<server-LAN-IP>` (for example `192.168.1.20`).
4. Save. Reserve the server's IP address in DHCP so it never changes.

**Alternative — hosts file on each device:**

On each **Windows** client computer:

1. Open **Notepad** as administrator.
2. Open the file `C:\Windows\System32\drivers\etc\hosts`.
3. Add one line at the end:

```text
192.168.1.20  gravel.home.arpa
```

4. Save the file.
5. Test in PowerShell:

```powershell
Resolve-DnsName gravel.home.arpa
```

On **macOS**, edit `/etc/hosts` with administrator rights and add the same line.
On **Linux**, add the same line to `/etc/hosts`.

Some phones and tablets do not allow hosts file changes. Use router DNS for them, or use Tailscale for remote access.

**Success looks like:** `Resolve-DnsName gravel.home.arpa` (or `ping gravel.home.arpa`) returns the server's LAN IP on every client computer.

**If it fails:**
- The name does not resolve: check the router DNS entry, or the hosts file line. Keep one space or tab between IP and name.
- The name resolves to the wrong address: remove old entries, renew DHCP (`ipconfig /release` then `ipconfig /renew` on Windows), or check the router record.
- Changing the hosts file is blocked: open Notepad as administrator, or ask the network administrator.

### 10.3 Trust the shop root certificate on each client device

Copy `gravel-lan-root.crt` to each shop client computer. Install the **public** certificate only.

**Windows client:**

1. Double-click `gravel-lan-root.crt`.
2. Click **Install Certificate** > **Local Machine** > **Next**.
3. Select **Place all certificates in the following store** > **Browse** > **Trusted Root Certification Authorities** > **OK** > **Next** > **Finish**.
4. Close and reopen the browser.

**macOS client:**

1. Double-click `gravel-lan-root.crt` to open **Keychain Access**.
2. Add it to the **System** keychain (or login keychain for one user).
3. Double-click the certificate, open **Trust**, set **When using this certificate** to **Always Trust**, and close (enter the Mac password).

**Linux client:**

```bash
sudo cp gravel-lan-root.crt /usr/local/share/ca-certificates/gravel-lan-root.crt
sudo update-ca-certificates
```

Then restart the browser. Chrome or Chromium may use its own certificate store; import the certificate in the browser settings if needed.

**Android device:**

1. Copy the `.crt` file to the device.
2. Open **Settings > Security > Encryption & credentials > Install a certificate > CA certificate** (wording varies by vendor).
3. Select the file and confirm. The device needs a screen lock.

**iPhone or iPad:**

1. Send or copy the `.crt` file to the device and open it to download the profile.
2. Open **Settings > Profile Downloaded** (or **General > VPN & Device Management**) and install the profile.
3. Open **Settings > General > About > Certificate Trust Settings** and turn on full trust for `GRAVEL` root certificate.

**Success looks like:** On a client computer, open `https://gravel.home.arpa`. The browser shows the GRAVEL login page with **no certificate warning**. The address bar shows a secure padlock (or the browser's secure site icon).

**If it fails:**
- `NET::ERR_CERT_AUTHORITY_INVALID`: the root certificate is not trusted on that device. Repeat the import for the right user/store and restart the browser.
- `NET::ERR_CERT_COMMON_NAME_INVALID`: the address does not match the certificate hostname. Use the exact `-LanUrl` hostname.
- Cannot reach the site at all: check that the server is on, the firewall rule is **Private**, the device is on the same shop network, and the hostname resolves to the server IP.
- A phone shows "certificate is not trusted": on iOS, full trust must be enabled under **Certificate Trust Settings**; on Android, some apps ignore user certificates. Use the browser for GRAVEL.
- Never disable HTTPS checks or use a plain `http://` address to work around the problem.

### 10.4 Test from a second shop computer

**What to do:** On another shop computer on the same LAN, open a browser and go to:

```text
https://gravel.home.arpa
```

**Success looks like:** The GRAVEL login page appears. You can reach it before any employees are created (the login page is enough for this network test).

Also test from that client computer that sensitive ports are closed:

```powershell
Test-NetConnection <server-LAN-IP> -Port 5432
Test-NetConnection <server-LAN-IP> -Port 8081
Test-NetConnection <server-LAN-IP> -Port 9000
Test-NetConnection <server-LAN-IP> -Port 443
```

**Success looks like:** `TcpTestSucceeded` is **False** for `5432`, `8081`, and `9000`, and **True** for `443`.

**If it fails:** See Part 4 (Troubleshooting), especially "Other computers cannot connect" and "HTTPS certificate warnings".

---

## Step 11 — Create the first administrator account

**What to do:** On the server computer (or a trusted client computer with the certificate installed), open the browser and go to:

```text
https://gravel.home.arpa/install
```

**What information to enter:**

1. The **Welcome to GRAVEL** page opens.
2. In the **Unlock the installer** box, enter the **Setup token**.
   Where to find it: the code printed by `Initialize-GravelNetwork.ps1` as **"Setup access code: ..."**. It is also the `INVENTOROS_SETUP_TOKEN` value in `C:\ProgramData\GRAVEL\Network\.env`. View `.env` only from elevated PowerShell as `GravelSvc`:

```powershell
Select-String -Path 'C:\ProgramData\GRAVEL\Network\.env' -Pattern '^INVENTOROS_SETUP_TOKEN='
```

3. Click **Unlock**.
4. The **System Requirements** page opens. It checks the server. **All requirements met!** should show. Click **Continue**.
5. The **Database Configuration** page is skipped in Network Edition. GRAVEL goes straight to **Create Admin Account**.
6. Fill in:

| Field on screen | What to enter |
|---|---|
| Organization Name | The shop's business name, for example `Acme Hardware` |
| Full Name | The owner's full name |
| Email Address | The owner's email address. This is the administrator login name. |
| Password | A strong password, at least 8 characters |
| Confirm Password | The same password again |

7. Click **Complete Installation**.

**Success looks like:**
- The page **Installation Complete!** appears with the message that GRAVEL has been successfully installed.
- Click **Go to Login** (or open `https://gravel.home.arpa/login`).
- Sign in with the owner email and password.
- The owner sees the GRAVEL dashboard.
- The first admin can see all features. GRAVEL creates the roles **Shop Owner** and **Shop Employee** for the business.

**What happens behind the scenes:** The installer marks GRAVEL as installed, clears the setup token from `.env`, and closes the web installer. The setup token cannot be used again.

**If it fails:**
- "That setup token is not correct": copy the token again from `.env` or the setup printout. Check for extra spaces. Wait a minute if you tried too many times.
- The page says the database is not ready: run `Invoke-GravelNetworkMigration.ps1` (Step 8.4) as `GravelSvc`, check the task is running, then reload `/install`.
- The installer redirects to the login page: GRAVEL is already installed. Log in instead. Do not try to reinstall over it.
- "The email has already been taken": use a different admin email, or log in with the existing account.
- Password shorter than 8 characters: choose a longer password.
- "Failed to create admin account": check the database connection and logs, then try again. Read the exact message on screen.

**Store the administrator login securely:** Record the admin email in the handover. Put the password in the client's password manager or sealed envelope. Never write the password in this manual or checklists.

---

## Step 12 — Set up employee accounts and permissions

Employees use the same browser address. They do not need a Windows account on the server and do not install GRAVEL.

**What to do:** Sign in as the administrator, then:

1. Open **Users** in the left navigation (under Workspace).
2. Click **Add User**.
3. Fill in the form:

| Field on screen | What to enter |
|---|---|
| Full Name | Employee's name |
| Email Address | Employee's email address (used as login name) |
| Password | A temporary strong password |
| Confirm Password | The same password again |
| Base Role | **Member** |
| Additional Roles (Optional) | Tick **Shop Employee** |

4. Click **Create User**.

**Why these choices:**
- **Member** gives only basic view access. It does not give owner control.
- **Shop Employee** adds daily shop permissions: view products, manage customers, create and edit orders, record payments, and download receipts.
- **Shop Employee** is denied users, roles, settings, activity logs, reports, imports/exports, and destructive deletes.
- Do **not** choose **Administrator** or **Manager** for normal employees. Those give much wider access.
- A second owner can be created with **Administrator** as the base role (full access), or with **Member** plus the **Shop Owner** additional role. Use this only for people who should have owner control.

**What the employee does:**
1. Open `https://gravel.home.arpa` in a browser on a shop computer.
2. Sign in with their email and temporary password.
3. Change the password if needed from account settings.

**Test the permission boundary:**
1. Sign in as an employee in a private browser window.
2. Confirm the employee can view products and create an order.
3. Ask the employee to open `https://gravel.home.arpa/users` or `https://gravel.home.arpa/settings`. The page must show **403 / Access Denied**.
4. Change another employee's role later: **Users** > click the **pencil (Edit)** icon > change **Base Role** or **Additional Roles** > save. You can also edit roles under **Roles** if needed.

**Success looks like:**
- The employee appears in the Users list and can sign in.
- The employee sees only the daily shop features.
- Owner-only pages return **403 Access Denied**.
- All computers show the same products, orders, stock, and payments.

**If it fails:**
- Employee cannot sign in: check the email spelling, reset the password from **Users > Edit**, and check Caps Lock. Confirm the account exists in the same business.
- Employee sees too many menus: edit the user, set **Base Role** to **Member**, and put **Shop Employee** under **Additional Roles**. If an **Administrator** base role was left on, remove it.
- Employee sees "403" on a normal shop page: confirm **Shop Employee** is ticked, not only **Member**. **Member** alone has only basic view access.
- Password reset email does not arrive: GRAVEL uses `MAIL_MAILER=log` by default in Network Edition, so reset emails are not sent. Reset the password as the administrator from **Users > Edit**.

---

## Step 13 — Optional: set up Tailscale for remote owner access

Tailscale is optional. Skip this step if the client does not need remote access. Shop LAN use never needs Tailscale.

**Before you start:** The shop server and the owner device need internet access for Tailscale. Shop GRAVEL still works without internet.

**What to do:**

1. Create or use the business's Tailscale account at `https://tailscale.com`. Keep the owner's login and password in the password manager.
2. Install Tailscale on the **shop server** from the official download page. Sign in.
3. Install Tailscale on the **owner's laptop or phone**. Sign in with the **same Tailscale account/tailnet**.
4. In the Tailscale admin console (`https://login.tailscale.com/admin`):
   - Enable **MagicDNS** for the tailnet.
   - Enable **HTTPS Certificates** for the tailnet. Tailscale Serve needs this.
   - Rename the shop server device if you want a clear name, for example `shop-pc`. Note the full name shown, for example `shop-pc.tail1234.ts.net`.
5. On the shop server, check Tailscale is connected (run in PowerShell):

```powershell
tailscale status
```

6. Record the Tailscale URL in the GRAVEL profile (optional but recommended for links and records). Run elevated PowerShell as `GravelSvc`:

```powershell
cd 'C:\Program Files\GRAVEL\Network\Current\deployment\windows'
.\Update-GravelNetworkProfile.ps1 `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -TailscaleUrl 'https://shop-pc.tail1234.ts.net'
```

Replace the example with your real `.ts.net` name. The script creates a backup `network.json.pre-upgrade-<timestamp>.bak` and keeps the LAN URL and database settings.

7. Stop and start the GRAVEL server task to pick up the profile change:

```powershell
Stop-ScheduledTask -TaskName 'GRAVEL-Network-Server' -ErrorAction SilentlyContinue
.\Stop-GravelNetwork.ps1 -DataRoot 'C:\ProgramData\GRAVEL\Network'
Start-ScheduledTask -TaskName 'GRAVEL-Network-Server'
```

Wait 60–90 seconds and check the logs and `/up` again.

8. On the shop server, publish the local GRAVEL Tailscale listener through Tailscale Serve:

```powershell
tailscale serve --bg http://127.0.0.1:8081
tailscale serve status
```

**What information to enter:** Tailscale account login on both devices. The Tailscale URL only if you choose to record it.

**Success looks like:**
- `tailscale serve status` shows `http://127.0.0.1:8081` proxied at `https://shop-pc.tail1234.ts.net`.
- On the owner's device, open `https://shop-pc.tail1234.ts.net`. The GRAVEL login page opens with a valid HTTPS certificate and no warning.
- The owner signs in and sees the same business data as the shop computers.
- GRAVEL activity logs show the owner's Tailscale client IP, not `127.0.0.1`.

**Security rules:**
- The GRAVEL listener for Tailscale stays on `127.0.0.1:8081`. Never change it to a LAN address.
- Never allow port `8081` in Windows Firewall.
- Never expose PostgreSQL through Tailscale. Remote users use GRAVEL HTTPS only.
- Remove remote access by running `tailscale serve reset` on the server, or disable Tailscale on the owner device.

**If it fails:**
- `tailscale serve` says HTTPS is not enabled: enable **HTTPS Certificates** in the Tailscale admin console, then retry.
- The `.ts.net` address does not open: check `tailscale status` on both devices, confirm both are in the same tailnet, and run `tailscale ping <server-name>` from the owner device.
- "tailscale is not recognized": open a new PowerShell window after installing Tailscale, or use the full path to `tailscale.exe`.
- Certificate error on the Tailscale URL: confirm the owner device is signed in to Tailscale and connected. Tailscale issues its own certificate for the `.ts.net` address.
- Remote user shows as `127.0.0.1` in logs: this live Tailscale header behavior has not been verified in the project. Record it and report it; do not loosen trusted proxy rules.

**Project testing status for Tailscale:** Local probes used synthetic headers. A live Tailscale Serve test with the installed Tailscale version is still required. See "What still needs real-world testing" at the end of this manual.

---

## Step 14 — Configure backups and learn how to restore

A backup contains the database, `.env` (with `APP_KEY`), `network.json`, the DPAPI application credential, and uploaded files under `Storage`. Treat every backup as confidential.

### 14.1 Take a first manual backup

**What to do:** In elevated PowerShell as `GravelSvc`, from the installed `deployment\windows` folder, run:

```powershell
.\Backup-GravelNetwork.ps1 `
  -AppRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network'
```

**What information to enter:** None. If no backup policy exists yet, the default policy is used.

**What it does:**
- Uses the read-only `gravel_backup` role.
- Checks the PostgreSQL service and free disk space.
- Stops Caddy and php-cgi briefly while copying data, then starts them again.
- Writes the dump safely as a partial file, then validates it with `pg_restore --list`.
- Copies `.env`, `network.json`, `postgres-password.xml`, and `Storage`.
- Writes `BACKUP-MANIFEST.txt` with SHA-256 checksums.
- Protects the backup folder with an ACL for `GravelSvc` and `SYSTEM` only.
- Verifies the backup before reporting success.

**Success looks like:**

```text
Verified GRAVEL PostgreSQL backup created: C:\ProgramData\GRAVEL\Network\Backups\<yyyyMMdd-HHmmss>
```

The folder contains `BACKUP-MANIFEST.txt`, `gravel-postgres.dump`, `.env`, `network.json`, `postgres-password.xml`, and `Storage`.

**If it fails:**
- "PostgreSQL service ... is not running": start `postgresql-x64-16` and retry.
- "A GRAVEL restore is in progress" or backup lock error: another operation is running. Wait and retry. Remove a stale lock only after confirming no backup or restore process is running.
- Disk space low: free space. The check needs `estimated_backup_size_mb` plus `minimum_free_space_mb` (defaults 512 MB + 2048 MB).
- "pg_dump failed": check the PostgreSQL log and the `gravel_backup` credential. Run `Test-GravelPostgresSecurity.ps1`.
- "web stack did not restart": start the server task again and check the logs. Do not leave GRAVEL offline.
- Read `C:\ProgramData\GRAVEL\Network\Logs\backup.log` for details.

### 14.2 Register automatic daily backups

**What to do:** In elevated PowerShell as `GravelSvc`, run:

```powershell
.\Register-GravelBackupTask.ps1 `
  -AppRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -BackupTime '02:00' `
  -KeepCount 14 -KeepDays 30 -KeepWeekly 8 `
  -MinimumFreeSpaceMB 2048 -EstimatedBackupSizeMB 512 `
  -MaximumBackupAgeHours 36
```

**What information to enter:**
- `-BackupTime` — the daily time in 24-hour `HH:mm`, chosen with the client. Use a time when the shop is closed.
- Optional destinations:
  - `-ExternalBackupRoot 'E:\GRAVEL-Backups'` for a removable drive.
  - `-OffsiteBackupRoot 'Z:\GRAVEL-Backups'` for a mounted encrypted folder or share.
- When prompted, type the Windows password for `GravelSvc`. The task `GRAVEL-Network-Backup` uses password logon so it runs when the account is logged off and can open DPAPI credentials.

**Success looks like:**
- `Backup policy saved: C:\ProgramData\GRAVEL\Network\backup-policy.json`
- `Registered daily backup task 'GRAVEL-Network-Backup' at 02:00 under account '<server>\GravelSvc' with password logon.`

**Backup destinations and safety:**
- **Local:** always created at `C:\ProgramData\GRAVEL\Network\Backups\<timestamp>`.
- **External drive:** use **NTFS or ReFS** and enable BitLocker/device encryption. The script fails the copy safely on FAT/exFAT because it cannot apply the protected ACL. A missing drive does not destroy the local backup; the failure is logged.
- **Offsite:** use an encrypted or access-controlled folder that another tool copies, or copy the verified backup with a documented tool. Do not use `/MIR` carelessly; it can delete remote copies.
- **Retention defaults:** keep backups within the newest 14 copies, within 30 days, and the newest copy of each ISO week for 8 weeks. The newest verified backup is never deleted. Invalid backups and backups marked for restore are never deleted.
- The backup does **not** copy `postgres-backup-password.xml` or `postgres-maintenance-password.xml`. Those stay in `Secrets`.
- Restoring a backup onto a **new computer** requires the replacement procedure, not the normal restore. The DPAPI XML from the old computer will not decrypt on a new computer.

**If it fails:**
- The task does not run when logged off: the stored Windows password is wrong or changed. Rerun `Register-GravelBackupTask.ps1` without `-InteractiveOnly` and enter the current password.
- External drive copy fails: confirm the drive is connected, uses NTFS/ReFS, has free space, and is not read-only. The local backup remains valid.
- The task is missing: rerun the registration command.

### 14.3 Check backups with the diagnostic tool

**What to do:** Run:

```powershell
.\Test-GravelBackup.ps1 `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -PgRestorePath 'C:\Program Files\PostgreSQL\16\bin\pg_restore.exe'
```

**Success looks like:** `GRAVEL backup diagnostics OK.` with `[OK]` lines for policy, local backup root, latest verified backup age, disk space, any configured external/offsite copy, locks, and the scheduled task (including password logon).

**If it fails:** Each `[FAIL]` line explains the problem. Fix it and rerun. A stale backup, missing task, wrong logon type, or full disk must be corrected before handover.

### 14.4 Restore a backup on the same server (safe staging restore)

Use this procedure when the database or uploaded files are damaged and you want to go back to a verified backup on the **same server and same `GravelSvc` account**.

**What to do:**

1. In elevated PowerShell as `GravelSvc`, run:

```powershell
.\Restore-GravelNetwork.ps1 `
  -BackupDirectory 'C:\ProgramData\GRAVEL\Network\Backups\<backup-id>'
```

`<backup-id>` is a folder name like `20261223-020000`. Keep the full path. Do not include `..` in the path.

2. Type `RESTORE` when prompted and press Enter. The check is exact uppercase.

**What the restore does safely:**
- Validates the backup manifest, version, database identity, file sizes, SHA-256 checksums, and that `pg_restore --list` can read the dump.
- Requires the typed `RESTORE` confirmation unless `-Force` is given.
- Locks out backups and retention during the restore.
- Stops Caddy and php-cgi.
- Takes a **mandatory pre-restore safety backup** of the current live database and Storage first. If that fails, the restore stops before changing anything.
- Restores into a **new staging database**, checks the core tables and permissions, then swaps database names.
- Keeps the old live database as `gravel_prerestore_<timestamp>` and old Storage as `Storage.pre-restore-<timestamp>`.
- Keeps the current `.env`, `network.json`, and DPAPI secrets unchanged.
- Rolls back the database names and Storage on failure.
- Restarts the web stack at the end if it was stopped.
- Never silently deletes the old database, old Storage, source backup, or pre-restore safety backup.

**Success looks like:**

```text
GRAVEL PostgreSQL database restored from <backup path>
Previous live database preserved as: gravel_prerestore_<timestamp>
Previous Storage preserved as: Storage.pre-restore-<timestamp>
Current installation secrets (.env, network.json, DPAPI secret) were preserved intact.
```

Then sign in and check products, orders, payments, and uploaded files. Remove old `gravel_prerestore_*` databases and `Storage.pre-restore-*` folders only after the client confirms the data.

**If it fails:**
- "Backup version ... does not match installed GRAVEL version": use a backup from the same GRAVEL version, or restore with the matching application version.
- Checksum/manifest error: choose another verified backup. Do not edit the manifest.
- "Run ... as the GRAVEL service account": sign in as `GravelSvc`.
- Failure during restore: the script tries to roll back. Read the error and `C:\ProgramData\GRAVEL\Network\Logs\backup.log`. Keep all folders and databases until a technician confirms which copy is live.
- If the web stack does not restart, run `Start-ScheduledTask -TaskName 'GRAVEL-Network-Server'` and check the logs.

### 14.5 Restore onto a replacement computer

Use this only when the old server computer is lost or replaced. The old DPAPI secrets cannot be used on the new computer. Use `Restore-GravelReplacement.ps1`, **not** `Restore-GravelNetwork.ps1`.

**Short procedure (full details are in `deployment\windows\NETWORK-RECOVERY.md`, section 9):**

1. Prepare the new Windows computer, create the new `GravelSvc` account, install PostgreSQL 16, and install the GRAVEL package (Steps 3–7).
2. Run `Set-GravelPostgresSecurity.ps1` on the new computer.
3. Copy one verified backup folder to the new computer and restrict its folder permissions to the new `GravelSvc` and `SYSTEM`.
4. Run the preflight (no changes):

```powershell
cd 'C:\Program Files\GRAVEL\Network\Current\deployment\windows'
.\Restore-GravelReplacement.ps1 `
  -BackupDirectory 'D:\GRAVEL-Backups\<backup-id>' `
  -AppRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -PreflightOnly
```

5. Run the recovery (prompts for the PostgreSQL `postgres` superuser password, then asks you to type `RECOVER`):

```powershell
.\Restore-GravelReplacement.ps1 `
  -BackupDirectory 'D:\GRAVEL-Backups\<backup-id>' `
  -AppRoot 'C:\Program Files\GRAVEL\Network\Current' `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -LanUrl 'https://gravel.home.arpa' `
  -TailscaleUrl ''
```

The script keeps `.env` including `APP_KEY`, creates new DPAPI credentials and new database role passwords, restores the database dump and Storage, and validates the result. It does **not** start services or register tasks.

6. After success, run `Test-GravelPostgresSecurity.ps1`, register the server task and backup task as `GravelSvc`, start GRAVEL, export the new root certificate with `Export-GravelNetworkCaCertificate.ps1`, and trust it on every client device.
7. Run `Test-GravelBackup.ps1` after the first new backup. Confirm owner login, employee login, data, receipts, and encrypted settings.

**If it fails:** Do not enable services. Keep the source backup and logs. Fix the error and rerun, or ask the deployment lead. Never copy the old computer's `Secrets` folder or `CaddyData` folder to the new computer.

**Project testing status:** Replacement recovery and live scheduled backup/restore are not yet tested on a real client computer. They must be tested before relying on them in an emergency. See the end of this manual.

---

## Step 15 — Test everything before handing over

Do these checks on the real installation before you leave. Use the **Technician Installation Checklist** for tick boxes.

### 15.1 Run the built-in checks

In elevated PowerShell as `GravelSvc`:

```powershell
cd 'C:\Program Files\GRAVEL\Network\Current\deployment\windows'

powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Test-GravelNetworkPackage.ps1 -PackageRoot 'C:\Program Files\GRAVEL\Network\Current'

.\Protect-GravelCaddyData.ps1 -DataRoot 'C:\ProgramData\GRAVEL\Network' -VerifyOnly

.\Test-GravelPostgresSecurity.ps1 `
  -ServiceName 'postgresql-x64-16' -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -DatabaseName 'gravel' -AppRole 'gravel_app' `
  -BackupRole 'gravel_backup' -MaintRole 'gravel_maint'

.\Test-GravelBackup.ps1 `
  -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -PgRestorePath 'C:\Program Files\PostgreSQL\16\bin\pg_restore.exe'
```

**Success looks like:** All four commands pass and print their OK lines. The package check confirms the installed copy is intact. The Caddy check confirms only `GravelSvc` and `SYSTEM` can access CA data. The PostgreSQL check confirms loopback-only access and role permissions. The backup check confirms a fresh verified backup and the scheduled task.

### 15.2 Browser and data tests

- [ ] Owner signs in at `https://gravel.home.arpa` from the server and from a shop client computer.
- [ ] Owner creates a test product, a test customer, and a test order; all show on both computers (same data).
- [ ] Employee signs in on a client computer and sees only allowed pages.
- [ ] Employee opening `/users` or `/settings` gets **403 Access Denied**.
- [ ] Plain `http://gravel.home.arpa` does not give a GRAVEL login page (HTTPS only).
- [ ] The browser shows no certificate warning on every client device.

### 15.3 Network boundary tests

From a shop client computer:

```powershell
Test-NetConnection <server-LAN-IP> -Port 443
Test-NetConnection <server-LAN-IP> -Port 5432
Test-NetConnection <server-LAN-IP> -Port 8081
Test-NetConnection <server-LAN-IP> -Port 9000
```

- [ ] `443` succeeds (True).
- [ ] `5432`, `8081`, and `9000` fail (False).
- [ ] Disconnect the shop internet (not the LAN) and confirm shop computers can still sign in and work on GRAVEL.
- [ ] If Tailscale is used: owner device opens the `.ts.net` URL successfully with no warning. Check activity log shows the owner's tailnet IP.
- [ ] From a Tailscale device, port `5432`, `8081`, and `9000` on the server are not reachable.

### 15.4 Reboot and recovery test

1. Restart the server computer.
2. Do not sign in. Wait 2–3 minutes.
3. From a client computer, open `https://gravel.home.arpa` and sign in.
4. Check the PostgreSQL service and GRAVEL task restarted automatically.
5. If the client allows, test restoration on a test computer or staging environment before the real emergency. Never test a destructive restore on live business data without a fresh verified backup and client approval.

**Success looks like:** GRAVEL is available after reboot without manual steps, and PostgreSQL starts on its own.

### 15.5 Handover

Complete the **Client Handover Checklist**. Explain daily use, backup location, what to do when the server is off, and how to contact support. Do not give the client any file ending in `.key` and do not write passwords in handover sheets.

---

# Part 3 — Daily operation and network behaviour

## How employees use GRAVEL

- Employees open a web browser. Supported browsers are current Chrome, Edge, Firefox, and Safari.
- They go to the HTTPS address, for example `https://gravel.home.arpa`.
- They sign in with their email and password.
- They do not install GRAVEL. They do not open a database program. They do not copy data between computers.
- All computers use the **same central business data**. A sale made on one computer appears on every other computer.

## Server computer rules

- The server computer must stay **switched on** for other computers to use GRAVEL.
- It may stay logged off after a reboot. The `GRAVEL-Network-Server` task runs at boot under `GravelSvc` with password logon. Do not prevent that task from running.
- Disable sleep and hibernation. Set the power plan for a shop server.
- Keep the shop network profile set to **Private**.
- Do not change the Windows service account password without updating the server task and the backup task. Windows Task Scheduler stores the password. If the password changes, rerun `Register-GravelNetworkService.ps1` and `Register-GravelBackupTask.ps1` under `GravelSvc`.
- Do not run `php artisan serve`, `php artisan config:cache`, or `php artisan optimize` on the Network Edition.
- Do not install another web server on port 443 or stop the PostgreSQL service.

## Shop LAN access without internet

- Shop computers use only the local network and the server computer.
- Internet is **not required** for login, sales, stock, reports, or local backups.
- If the shop router has no internet, local LAN traffic and router DNS records still work.
- Do not use a public IP address, port forwarding, or Cloudflare Tunnel for GRAVEL. Remote access is Tailscale only.

## Remote owner access

- Remote access uses Tailscale on the shop server and on the owner device. Both must be connected to the same tailnet.
- Tailscale terminates HTTPS with a trusted Tailscale certificate and forwards to GRAVEL's loopback listener `127.0.0.1:8081`.
- Remote access requires an internet connection and a working Tailscale connection. It is optional. It is separate from shop LAN use.
- The owner uses the same GRAVEL login as an owner account. Tailscale does not replace the GRAVEL login.
- To remove remote access, run `tailscale serve reset` on the server and sign out or remove the owner device from Tailscale.

## PostgreSQL is never exposed to the internet

- PostgreSQL listens only on `127.0.0.1:5432` on the central server.
- The firewall rule `GRAVEL PostgreSQL Block TCP 5432` blocks inbound port 5432 on all profiles.
- `pg_hba.conf` allows only specific loopback logins and rejects all remote addresses.
- Never open port `5432` in Windows Firewall, the router, or Tailscale.
- Never change `listen_addresses` from `127.0.0.1`.
- Applications talk to GRAVEL over HTTPS. They never talk to PostgreSQL directly.

## What happens when something goes down

| Situation | What users see | What still works | What to do |
|---|---|---|---|
| Server computer is off or sleeping | Shop clients cannot open the page; "site cannot be reached" | Data is safe on the server disk | Turn on the server, sign in if needed, or start the task. Disable sleep. |
| Server is restarting | Brief "cannot connect" or error page | Nothing during restart; data stays safe | Wait 2–3 minutes for PostgreSQL and the GRAVEL task to start. |
| GRAVEL web task is stopped but PostgreSQL is running | Page does not load | Database data remains | Start `GRAVEL-Network-Server` task. Check logs if it fails. |
| PostgreSQL is stopped | GRAVEL refuses to start or shows a database error | No GRAVEL service | Start `postgresql-x64-16`, run `Test-GravelPostgresSecurity.ps1`, start the GRAVEL task. |
| Shop LAN switch or Wi-Fi fails | Shop clients cannot connect | The server itself can still be used in its own browser if it has a network address or loopback resolution; data remains safe | Fix the network. Do not change GRAVEL settings. |
| Shop internet fails | Shop LAN browsers continue to work normally | Daily GRAVEL use on the LAN, local backups | Restore internet only when remote access is needed. Do not enable plain HTTP. |
| Tailscale is disconnected on owner device or server | Remote owner cannot open the `.ts.net` URL | Shop LAN use continues | Connect Tailscale on both devices. Check `tailscale status`. |
| Power cut | All computers stop; server restarts when power returns | Data was saved in PostgreSQL; recent uncommitted work may be lost | After power returns, wait for the server to boot and test GRAVEL. Use a UPS if the client wants protection. |
| Disk full | Backups fail; GRAVEL may error | Existing data may still be safe | Free space, check `Test-GravelBackup.ps1`, move old backups per policy. |
| Backup drive missing | Scheduled backup logs a copy failure | The local verified backup stays valid | Reconnect the drive or update the backup policy. |

---

# Part 4 — Troubleshooting

Use these simple steps. If a step says "stop", do not keep changing settings at random. Record the exact error message.

## A. GRAVEL does not start

**Symptoms:** Browser shows "site cannot be reached" or a 502/503 error; the server task does not run.

**Check and fix:**

1. Open **Services** (`services.msc`) and confirm `postgresql-x64-16` is **Running**.
2. In elevated PowerShell as `GravelSvc`, check the task:

```powershell
Get-ScheduledTask -TaskName 'GRAVEL-Network-Server' | Select-Object TaskName, State
Get-ScheduledTaskInfo -TaskName 'GRAVEL-Network-Server' | Select-Object LastRunTime, LastTaskResult
```

3. Read the logs:

```powershell
Get-Content 'C:\ProgramData\GRAVEL\Network\Logs\caddy.err.log' -Tail 50
Get-Content 'C:\ProgramData\GRAVEL\Network\Logs\php-cgi.err.log' -Tail 50
Get-Content 'C:\ProgramData\GRAVEL\Network\Logs\php-cgi-supervisor.log' -Tail 50
```

4. Start the task again:

```powershell
Start-ScheduledTask -TaskName 'GRAVEL-Network-Server'
```

5. Check listeners:

```powershell
Get-NetTCPConnection -State Listen -LocalPort 443, 8081, 9000, 5432 -ErrorAction SilentlyContinue |
  Select-Object LocalAddress, LocalPort
```

**Common causes and fixes:**
- **PostgreSQL stopped:** start `postgresql-x64-16`.
- **Database not migrated:** run `Invoke-GravelNetworkMigration.ps1` from Step 8.4 as `GravelSvc`.
- **Wrong Windows account:** the task and all credential scripts must use `GravelSvc`. If you see a DPAPI error, sign in as the account that created the profile.
- **Port 443 used by another program:** stop the other web server (IIS, another Caddy, or a proxy), or agree on a different HTTPS port with the client and reinitialize only if the install has not gone live.
- **Caddy file error:** run the task again; `Start-GravelNetwork.ps1` renders and validates the Caddyfile from `network.json`. Do not edit Caddy files by hand.

## B. The server computer is unavailable

**Symptoms:** No browser can open GRAVEL from any computer.

**Check and fix:**

1. Is the server powered on and connected to power? Turn it on if needed.
2. Is it awake? Press a key or move the mouse. Check power settings and set sleep to **Never**.
3. Is it on the shop network? Check the network cable or Wi-Fi.
4. Sign in (or ask the shop) and check `postgresql-x64-16` and the `GRAVEL-Network-Server` task.
5. If the server hardware has failed, use the replacement computer procedure in Step 14.5. Keep the old disk and backup safe.
6. Check that the server was not shut down by a shop employee. Explain that the server must stay on during shop hours.

## C. Other computers cannot connect

**Symptoms:** The server works in its own browser, but a shop client shows "site cannot be reached" or a DNS error.

**Check and fix:**

1. Confirm the client is on the **shop LAN**, not on guest Wi-Fi or mobile data.
2. On the client, check the server name resolves:

```powershell
Resolve-DnsName gravel.home.arpa
```

It must return the server's LAN IP. If not, fix router DNS or the hosts file (Step 10.2).
3. Test basic reachability from the client:

```powershell
Test-NetConnection <server-LAN-IP> -Port 443
```

`TcpTestSucceeded` must be **True**. If False:
- Check the Windows Firewall rule `GRAVEL Network HTTPS (Private LAN)` exists, is enabled, allows TCP 443, and applies to the **Private** profile.
- Check the server network profile is **Private**, not **Public**.
- Check the server IP did not change. Use the DHCP reservation.
4. Confirm you used `https://` and the configured hostname, not `http://` and not the wrong IP.
5. If the error is "too many redirects" or a certificate warning, fix the certificate trust (Step 10.3), not the network.

## D. HTTPS certificate warnings

**Symptoms:** Browser says "Your connection is not private", `ERR_CERT_AUTHORITY_INVALID`, `NET::ERR_CERT_COMMON_NAME_INVALID`, or "Not secure".

**Check and fix:**

1. **`ERR_CERT_AUTHORITY_INVALID` / unknown authority:** the shop root certificate is not trusted on this device. Install `gravel-lan-root.crt` into **Trusted Root Certification Authorities** (Windows) or the system keychain (macOS/Linux), or as a user CA (Android/iOS). Restart the browser.
2. **`NET::ERR_CERT_COMMON_NAME_INVALID`:** the address does not match the certificate hostname. Open the exact hostname used in `-LanUrl`, for example `https://gravel.home.arpa`, not `https://192.168.1.20` unless the certificate was made for that name.
3. **Certificate expired or changed:** if GRAVEL was reinstalled or `CaddyData` was recreated, export the new public root certificate and install it on all devices. Remove the old shop root certificate from devices.
4. **Warning on a phone:** on iPhone/iPad, enable full trust in **Settings > General > About > Certificate Trust Settings**. On Android, user CA certificates require a screen lock.
5. **Never** click through a warning for daily work. Never disable certificate checks. Never distribute `.key` files.
6. If the certificate is trusted but the warning remains, close all browser windows and reopen. Try a private window to confirm the profile is not caching an old state.

## E. PostgreSQL errors

**Symptoms:** GRAVEL shows a database error; `Start-GravelNetwork.ps1` says it cannot connect; the backup fails.

**Check and fix:**

1. Check the service:

```powershell
Get-Service -Name 'postgresql-x64-16'
Test-NetConnection 127.0.0.1 -Port 5432
```

2. Run the security and readiness check from Step 8.5:

```powershell
.\Test-GravelPostgresSecurity.ps1 `
  -ServiceName 'postgresql-x64-16' -DataRoot 'C:\ProgramData\GRAVEL\Network' `
  -DatabaseName 'gravel' -AppRole 'gravel_app' `
  -BackupRole 'gravel_backup' -MaintRole 'gravel_maint'
```

3. Read the PostgreSQL log in `C:\Program Files\PostgreSQL\16\data\log` (or the data directory shown by the service).
4. If the database is empty or tables are missing, run `Invoke-GravelNetworkMigration.ps1` as `GravelSvc`.
5. If the service will not start, check the last lines of the PostgreSQL log and the `.pre-gravel-*.bak` backups. Do not open port 5432 to the network.
6. If a role password is wrong or the credential file is missing, rerun `Initialize-GravelPostgresRoles.ps1` as `GravelSvc`. If secrets are damaged, use the recovery guide and do not delete files blindly.
7. If `DB_PASSWORD` in `.env` has a value, remove it (keep `DB_PASSWORD=` empty). Passwords must stay in the DPAPI files.

## F. Employee login or permission problems

**Symptoms:** Employee cannot sign in, sees too many or too few menus, or gets 403 errors.

**Check and fix:**

1. **Cannot sign in:** check email spelling and Caps Lock. As administrator, open **Users**, click the pencil icon on the user, set a new password, and save. Give the new password to the employee privately.
2. **Too many menus / can see admin pages:** edit the user and set **Base Role** to **Member**. Remove **Administrator** or **Manager** unless the person should have broad access. Tick **Shop Employee** under **Additional Roles**.
3. **Too few menus / 403 on sales pages:** tick **Shop Employee** under **Additional Roles**. **Member** alone only allows basic viewing.
4. **403 on a page the employee truly needs:** check whether the page is owner-only (users, roles, settings, reports, activity log, import/export). Shop Employee is intentionally denied those. Use an owner account for those tasks.
5. **Password reset link does not arrive:** the default mail setting only writes to the log. Reset the password as administrator.
6. **User is in the wrong business/organization:** the user must belong to the shop's organization. Create the user from the owner account in the same GRAVEL system. In GRAVEL, one business is one organization.

## G. Remote access failures (Tailscale)

**Symptoms:** Owner cannot open the `.ts.net` URL, sees a certificate error, or cannot reach the page.

**Check and fix:**

1. On the owner device and the server, open Tailscale and confirm it is **Connected**.
2. On the server, run `tailscale status`. Confirm both devices show in the same tailnet.
3. On the owner device, run `tailscale ping <server-device-name>` (or use the Tailscale app connection test).
4. On the server, confirm the GRAVEL loopback listener works locally and the Tailscale Serve config exists:

```powershell
tailscale serve status
Test-NetConnection 127.0.0.1 -Port 8081
```

5. If Serve is missing or stopped, run on the server:

```powershell
tailscale serve --bg http://127.0.0.1:8081
```

6. Confirm **MagicDNS** and **HTTPS Certificates** are enabled in the Tailscale admin console.
7. Confirm the owner is using the exact `.ts.net` URL from `tailscale serve status` / the Tailscale admin console.
8. If the shop internet is down, remote access will not work. Shop LAN access still works.
9. If the owner can connect but GRAVEL does not load, check the GRAVEL server task and logs; the problem may be local, not Tailscale.
10. Never solve a remote access problem by opening port 5432, 8081, or 9000 on the router or firewall.

## H. Backup and restore problems

**Symptoms:** No new backup folder, backup task fails, `Test-GravelBackup.ps1` reports old backup, external copy fails, or restore stops.

**Check and fix:**

1. Read the backup log:

```powershell
Get-Content 'C:\ProgramData\GRAVEL\Network\Logs\backup.log' -Tail 50
```

2. Check the backup task and latest verified backup:

```powershell
Get-ScheduledTask -TaskName 'GRAVEL-Network-Backup' | Select-Object TaskName, State
.\Test-GravelBackup.ps1 -DataRoot 'C:\ProgramData\GRAVEL\Network'
```

3. **Latest backup too old:** the scheduled task did not run. Check the task is enabled, uses **Password** logon, and the stored Windows password is current. Re-register with `Register-GravelBackupTask.ps1` and re-enter the `GravelSvc` password.
4. **Disk space low:** free space on the server disk. The backup check requires at least `estimated_backup_size_mb + minimum_free_space_mb`. Reduce old backups only per policy or move them safely.
5. **External or offsite copy failed:** check the drive is connected, is NTFS/ReFS, is not read-only, and has space. The local verified backup remains valid. The copy needs a filesystem that supports the protected ACL.
6. **Backup stopped by restore lock:** wait for the restore to finish. Do not delete lock files while an operation is running. A stale lock from a dead process is cleaned safely by the script.
7. **Restore rejects the backup:** choose a backup with a valid `BACKUP-MANIFEST.txt` and matching GRAVEL version. Do not edit the manifest or checksums.
8. **Restore fails after starting:** read the error and `backup.log`. The restore tries to roll back to the previous live database and Storage. Keep the source backup, pre-restore backup, old database, and old Storage until a technician confirms the data. Check services and start the server task again.
9. **New computer restore fails on DPAPI:** do not copy the old `Secrets` folder. Use `Restore-GravelReplacement.ps1` as described in Step 14.5.
10. Always test a restore on a test copy before relying on it for a real emergency.

---

# Part 5 — Checklists

Use these separate files:

- [Technician Installation Checklist](Technician-Installation-Checklist.md) — complete before you leave the client's premises.
- [Client Handover Checklist](Client-Handover-Checklist.md) — complete with the client on handover day.

Never write real passwords in either checklist.

---

# Part 6 — Roles and permissions quick guide

| Account type | How to create in GRAVEL | What it can do |
|---|---|---|
| First administrator (owner) | Created by `/install` wizard | Full access to everything, including users, roles, settings, reports, exports/imports, stock, orders, payments, and deletes. |
| Shop Owner (additional role) | Users > Add User: Base Role **Member**, tick **Shop Owner** | Full business oversight: users, roles, settings, reports, exports/imports, activity logs, products, orders, payments, deletes. Use only for owners. |
| Shop Employee (additional role) | Users > Add User: Base Role **Member**, tick **Shop Employee** | Daily shop work: view products, manage customers, create/edit/view orders, record payments, download receipts. Denied users, roles, settings, activity logs, reports, imports/exports, and destructive deletes. |
| Additional owner with full access | Users > Add User: Base Role **Administrator** | Same wide access as the first admin. Use only for trusted owners/managers. |
| Normal employee without Shop Employee | Base Role **Member** only | Only basic viewing. Not enough for sales work. |

In GRAVEL Network Edition, the first admin setup automatically creates **Shop Owner** and **Shop Employee** for the business.

---

# Part 7 — What still needs real-world testing

This manual uses the real scripts, paths, parameters, and package files. Local checks were completed on the development computer. The items below were **not** verified on a real client computer at the time of writing. Label them clearly in your job records and test them during the first installations.

| Item | Status | What to do on site |
|---|---|---|
| Full install on Windows 10 x64 shop PC (known Core 2 Duo E7500, no AVX) | Not tested on that computer | Run package validator and check PHP/Caddy start before cutover. Record CPU and OS. Prefer Windows 11 or a newer CPU. |
| Windows 10 end of support risk | Known risk | Explain that Windows 10 has no standard security updates. Record acceptance or recommend upgrade/ESU. |
| Live LAN HTTPS request through Caddy with certificate chain and hostname validation | Outstanding live test (local probe did not complete it) | Trust `gravel-lan-root.crt` and test `https://gravel.home.arpa` from the server and a second computer. Confirm no warning. |
| Live Tailscale Serve header behavior (client IP, protocol, host) with installed Tailscale version | Outstanding live test (local probe used synthetic headers) | Test from a real tailnet device. Confirm the activity log shows the tailnet IP, not `127.0.0.1`. |
| Real Windows Firewall rules and Private profile | Not tested on a real client LAN | Create the rule, check profile Private, test port 443 from a client and port 5432/8081/9000 closed. |
| Reboot recovery | Not tested on a real shop PC | Restart the server and confirm PostgreSQL and GRAVEL start without login. |
| Caddy CA private-key ACL under the scheduled task service account | Not tested on a real client PC | Run `Protect-GravelCaddyData.ps1 -VerifyOnly` as `GravelSvc`; confirm no broad user entry. |
| PostgreSQL 16 live install on Windows 10 / Core 2 Duo | Not tested on that computer | Install, run `Set-GravelPostgresSecurity.ps1`, confirm loopback-only and `Test-GravelPostgresSecurity.ps1` OK. |
| Live scheduled backup, real `pg_dump`, retention, external/offsite copy | Not tested on a real client PC | Register the task, run a manual backup, wait for a scheduled run, run `Test-GravelBackup.ps1`. |
| Real restore and rollback | Not tested on a real client PC | Test restore on a disposable copy or staging computer before relying on it. Confirm rollback behavior. |
| Replacement computer recovery `Restore-GravelReplacement.ps1` | Not tested on a real replacement PC | Test with a copy of a real backup on a spare computer before an emergency. |
| Certificate trust on macOS, Linux, Android, and iOS | Standard device steps, not tested for this release on each device | Follow Step 10.3 and confirm no browser warning on each device type the client uses. |
| Email delivery (password reset, notifications) | Not configured by default; mail writes to log | Do not rely on email links. Reset passwords from Users > Edit. |

**Verified locally by the build and checks:**
- Package validation passed locally: file hashes, required PHP extensions (30), bundled PHP 8.4.28 NTS x64, Caddy v2.11.9, Visual C++ runtime DLL version `14.52.37029.0` and hashes, and Caddyfile template.
- Deployment safety tests passed locally: 63 tests covering deny parsing, group handling, service-account checks, and DB password environment handling.
- All deployment and test PowerShell scripts parse with zero errors.
- PostgreSQL templates and configuration checks are tested locally; PostgreSQL is not bundled in the package.

---

# Part 8 — Quick command reference

Run these from the installed folder in elevated PowerShell as `GravelSvc` unless noted.

```powershell
cd 'C:\Program Files\GRAVEL\Network\Current\deployment\windows'
```

| Task | Command |
|---|---|
| Validate installed package | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Test-GravelNetworkPackage.ps1 -PackageRoot 'C:\Program Files\GRAVEL\Network\Current'` |
| Initialize GRAVEL profile | `.\Initialize-GravelNetwork.ps1 -LanUrl 'https://gravel.home.arpa' -DataRoot 'C:\ProgramData\GRAVEL\Network' -DatabaseHost '127.0.0.1' -DatabaseName 'gravel' -DatabaseUser 'gravel_app'` |
| Protect PostgreSQL | `.\Set-GravelPostgresSecurity.ps1 -ServiceName 'postgresql-x64-16' -DatabaseName 'gravel' -AppRole 'gravel_app' -BackupRole 'gravel_backup' -MaintRole 'gravel_maint' -RestartService` |
| Create DB roles | `.\Initialize-GravelPostgresRoles.ps1 -DataRoot 'C:\ProgramData\GRAVEL\Network' -ServiceName 'postgresql-x64-16'` |
| Run migrations | `.\Invoke-GravelNetworkMigration.ps1 -AppRoot 'C:\Program Files\GRAVEL\Network\Current' -DataRoot 'C:\ProgramData\GRAVEL\Network'` |
| Check PostgreSQL | `.\Test-GravelPostgresSecurity.ps1 -ServiceName 'postgresql-x64-16' -DataRoot 'C:\ProgramData\GRAVEL\Network' -DatabaseName 'gravel' -AppRole 'gravel_app' -BackupRole 'gravel_backup' -MaintRole 'gravel_maint'` |
| Register server task | `.\Register-GravelNetworkService.ps1 -AppRoot 'C:\Program Files\GRAVEL\Network\Current' -DataRoot 'C:\ProgramData\GRAVEL\Network' -PostgresServiceName 'postgresql-x64-16'` |
| Start server task | `Start-ScheduledTask -TaskName 'GRAVEL-Network-Server'` |
| Export LAN root certificate | `.\Export-GravelNetworkCaCertificate.ps1 -DataRoot 'C:\ProgramData\GRAVEL\Network' -OutputPath 'C:\ProgramData\GRAVEL\Network\Exports\gravel-lan-root.crt'` |
| Verify Caddy permissions | `.\Protect-GravelCaddyData.ps1 -DataRoot 'C:\ProgramData\GRAVEL\Network' -VerifyOnly` |
| Manual backup | `.\Backup-GravelNetwork.ps1 -AppRoot 'C:\Program Files\GRAVEL\Network\Current' -DataRoot 'C:\ProgramData\GRAVEL\Network'` |
| Register daily backup | `.\Register-GravelBackupTask.ps1 -AppRoot 'C:\Program Files\GRAVEL\Network\Current' -DataRoot 'C:\ProgramData\GRAVEL\Network' -BackupTime '02:00'` |
| Check backups | `.\Test-GravelBackup.ps1 -DataRoot 'C:\ProgramData\GRAVEL\Network'` |
| Restore same server | `.\Restore-GravelNetwork.ps1 -BackupDirectory 'C:\ProgramData\GRAVEL\Network\Backups\<backup-id>'` |
| Replacement recovery | `.\Restore-GravelReplacement.ps1 -BackupDirectory '<backup path>' -AppRoot 'C:\Program Files\GRAVEL\Network\Current' -DataRoot 'C:\ProgramData\GRAVEL\Network' -LanUrl 'https://gravel.home.arpa'` |

More technical detail is in the package under `deployment\windows\`:
`NETWORK-EDITION.md`, `NETWORK-PACKAGE.md`, `NETWORK-POSTGRESQL.md`, `NETWORK-RECOVERY.md`, and `UPDATES.md`.
