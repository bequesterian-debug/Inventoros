# GRAVEL Windows Packaging, Branding & Signing Requirements

## Editions & Directory Separation

| Edition | Default Application Directory (replaceable) | Default Business Data Directory (preserved) | Database |
|---|---|---|---|
| **Standalone Offline** | `%LOCALAPPDATA%\Programs\GRAVEL` | `%LOCALAPPDATA%\GRAVEL` | SQLite (`Data\gravel.sqlite`) |
| **Network Edition** | `%ProgramFiles%\GRAVEL\Network` | `%ProgramData%\GRAVEL\Network` | PostgreSQL `16+` on `127.0.0.1:5432` |

Both `Install-Gravel.ps1` and `Uninstall-Gravel.ps1` enforce that business data stays **outside** the replaceable application directory. Uninstalling removes only application files, the `public\storage` junction, and shortcuts—never databases, archived PDF receipts, backups, `.env`, or secrets.

## Official Branding Asset

- Source file: `3D G Warehouse Inventory Icon.png` (`960,768` bytes)
- SHA-256 (unchanged byte-for-byte): `016A41A0CC7A46333D8F2FD9E3516B8EA36488BFFDB7E0BA5736E34917C9A5E2`
- Installed locations:
  - `public\images\brand\gravel-icon.png` (identical copy)
  - `public\images\brand\gravel-icon.ico` (lossless ICO wrapper embedding the exact PNG bytes, used by Windows shortcuts)
- Embedded as a data URI in offline PDF receipts (`resources/views/pdf/invoice.blade.php`).

## Signed Update Verification & Certificate Requirements

Production updates are **disabled by default** until the official release key is pinned.

1. **In-App / Package Update Signing (Ed25519 via libsodium):**
   - Generate an offline Ed25519 keypair stored securely (never committed to Git).
   - Pin only the base64 **public key** via `GRAVEL_UPDATE_PUBLIC_KEY`.
   - `Apply-GravelUpdate.ps1` calls `php artisan gravel:update-verify`, which enforces:
     - Valid detached Ed25519 signature over exact manifest UTF-8 bytes
     - Matching `product` (`GRAVEL`) and `edition` (`offline` or `network`)
     - Strictly newer semver version (blocks downgrades and replays)
     - Matching SHA-256 checksum and filename
     - Safe ZIP entries (blocks zip-slip and expansion > 2 GB)
     - Required deployment files and their `runtime/manifest.json` checksums: `deployment/windows/GravelNetworkCommon.ps1`, `deployment/windows/Watch-GravelPhpCgi.ps1`, `deployment/windows/Start-GravelNetwork.ps1`, and `deployment/windows/Stop-GravelNetwork.ps1`
   - A missing, unlisted, or modified required deployment file fails verification before the updater stops services or changes files.
   - Never use the upstream Inventoros updater.

2. **Optional Windows Executable / Installer Signing (Authenticode):**
   - To eliminate Windows SmartScreen "Unknown publisher" warnings when wrapping the package in an `.exe` / `.msi` installer (e.g. Inno Setup, which is not yet installed on this dev machine), purchase an **OV or EV Code Signing Certificate** issued to the legal business entity from a trusted CA (e.g. DigiCert, Sectigo, SSL.com).
   - Sign all distributed `.exe` / `.msi` artifacts and PowerShell scripts with `signtool.exe` using SHA-256 + RFC 3161 timestamping.
   - **No self-signed or unverified certificate is generated or pinned in this repository.**
