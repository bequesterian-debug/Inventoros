# GRAVEL architecture and reuse plan

**Status:** initial technical assessment; implementation plan, not a production release  
**Working branch:** `gravel/local-install-foundation`  
**Primary application:** Inventoros (Laravel 13 / Vue 3 / Inertia 3)  
**Reference application:** ElectroManager (Python / Tkinter / SQLite)

## Product constraints already established

- Product name: GRAVEL.
- General-purpose inventory management for different kinds of businesses.
- Default currency: KES.
- One physical business location per installation; no warehouse or multi-branch workflow in the initial product.
- One Windows computer per client installation.
- Each client receives an independent local application and database.
- Core operations must work offline.
- Distribution is intended to be a flash-drive installation.
- Windows 10 and Windows 11 are the compatibility targets, subject to installer/runtime verification.

## Executive architecture decision

Keep Inventoros as the application foundation. It already provides a Laravel/Vue web application, authentication and granular permissions, products, purchasing, orders, suppliers, customers, reports, organization settings, an installation wizard, SQLite support, and a broad test suite.

Use ElectroManager as a reference implementation for business workflows and operational safeguards. Port selected business rules into Laravel services and tests where Inventoros has a gap. Do not combine the Python/Tkinter desktop UI with the Laravel/Vue UI, and do not attempt a wholesale merge of the two applications.

For the first Windows release, prefer a bundled local PHP runtime + SQLite + built frontend assets + loopback-only local web server + browser launcher. This is a direction to validate, not yet a confirmed packaging choice. Do not expose the local server to a LAN by default.

## Comparison and reuse matrix

| Capability | Inventoros baseline | ElectroManager reference | GRAVEL decision |
|---|---|---|---|
| Application/UI | Laravel 13, Vue 3, Inertia 3 | Python Tkinter desktop workspaces | Keep Inventoros UI; do not port Tkinter screens |
| Products/catalogue | Products, categories, variants, kits/bundles, barcodes, serial/batch features are documented | Product service, validation, category assumption, serial tracking | Keep Inventoros product model; review which advanced fields are useful in a one-location general product |
| Stock ledger | Stock, adjustments, audits/counts, reservations, transfers and per-warehouse levels are present in routes/features | Append-only stock movement ledger, opening stock, receiving, adjustments, counts, supplier returns, idempotency and atomic transaction patterns | Retain Inventoros domain model where sound; use ElectroManager as a checklist for ledger immutability, duplicate submission protection, rollback, stale count detection and clear adjustment reasons |
| Receiving/purchasing | Purchase orders, receiving, suppliers, quick reorder | Multi-line stock receiving with actual cost stored separately from product selling/buying price | Check Inventoros receiving semantics; adopt separate actual receipt cost and audit details if missing |
| Sales/POS | Orders, payments, refunds/returns and customer portal | Cart, multi-line POS, payment validation, partial/unpaid customer sales, payment references, append-only payment reversal | Keep Inventoros order domain; evaluate a simpler fast counter-sale/POS path and preserve transaction atomicity and payment audit rules |
| Customer accounts | Customers, orders, payments, portal and balances are documented | Customer account statements, partial payments, outstanding balances, append-only payment/reversal history | Compare accounting semantics; port only missing, tested invariants |
| M-Pesa/bank | Order payment ledger and references; no mobile-money method or duplicate-reference guard before GRAVEL work | M-Pesa and bank references, duplicate reference warnings, manual review explicitly not represented as Safaricom verification | Added a general Mobile Money method, required reference, organization-wide duplicate warning and explicit override; no live Safaricom verification or payment API |
| Import/export | CSV/Excel support is documented in product features | Excel preview, row/sheet source references, duplicate handling, review before import, pre-import backup | Keep Inventoros import stack; use ElectroManager review/preview workflow as QA requirements |
| Receipts | Invoices/PDF documents | PDF receipts with known shop-specific assumptions | Keep Inventoros document infrastructure; make business identity, currency, contact details and receipt footer configurable |
| Users/security | Granular permissions, roles, 2FA, API tokens | Owner/manager/cashier roles, salted password hashing, audit events | Keep Inventoros auth/permission framework; validate least-privilege defaults for one-PC operation |
| Backups/recovery | Existing Laravel installation/update infrastructure; local backup behaviour requires inspection | SQLite online backup API, unique names, verification, integrity + FK checks, daily/weekly/monthly snapshots, separate app/data paths, explicit restore runbook | Strongly reuse the operational design; implement and test Laravel-compatible SQLite backup/restore with pre-update backup and recovery verification |
| Client branding/settings | Organization settings and logos | External JSON branding override | Use validated per-installation/client settings; never hardcode a shop's identity |
| Windows installer | Existing web installer; current stack requires PHP >= 8.4.1 and frontend assets | PowerShell initialization, launcher, shortcuts, owner bootstrap, backup scripts | Adapt the operational patterns, but package the Laravel runtime and dependencies; ElectroManager scripts are not directly reusable as the Laravel installer |
| Reporting | Valuation, movement, sales, margin, low-stock, dead-stock, turnover, ABC and report builder are documented | Reports deliberately postponed until first month of genuine client transactions | Keep reporting features, but ensure empty/demo data are clearly distinguished and never present demo figures as actual business performance |
| Warehouses/branches | Deep warehouse, bin, transfer and location feature surface | One shop deployment | Hide/remove warehouse concepts from the GRAVEL user experience in a staged, dependency-aware way; preserve schema compatibility until every dependency is mapped |

## ElectroManager findings from the supplied handover

The ZIP contains 69 files (about 0.53 MB uncompressed), including:

- `services/stock_operations.py`: receiving, adjustments, counts, stock history and ledger-oriented operations.
- `services/sales.py`, `services/payments.py`, `services/customers.py`: sales, customer balances, payments and reversal workflows.
- `services/excel_import_service.py`, `services/excel_export_service.py`: spreadsheet preview/import/export.
- `services/backup_service.py`, `database/backup_db.py`, and PowerShell deployment scripts: local backup and deployment controls.
- `tests/`: automated tests for authentication, products, stock, sales, customer accounts, backup, deployment and import/export.

Important source constraints:
- The handover explicitly states Stage 6B returns/refunds/exchanges are not approved for production. Do not enable or migrate that work without separate owner approval.
- The handover postpones business reports until after the first month of genuine transactions.
- Never use a production database or backup in development or automated tests.
- The handover's approved production profile is schema v7. Do not run migrations against production.
- Existing assumptions include a specific agency/shop name, an Electrical Materials category, and shop-specific receipt/payment/discount rules. These must not be copied as GRAVEL defaults.
- The supplied ZIP has no top-level LICENSE file. Confirm ownership/redistribution rights and review third-party dependency licenses before copying code into a distributed product.

### Baseline test run

The supplied source was extracted into an isolated temporary folder and tested with Python's unittest runner. Result: **83 tests executed, 81 passed, 2 errored**.

Both errors are in Excel import preview: the import workflow creates a backup, but the backup verifier requires schema v7 while the test database has advanced to schema v8. The error is consistent with the handover's stated separation between development schema and approved production schema. It must be resolved in ElectroManager's own development checkout before treating that path as verified. No production data was used.

## Inventoros findings from the fork

- The fork and working branch exist: `bequesterian-debug/Inventoros`, `gravel/local-install-foundation`. The working branch is isolated from `main`; `main` remains untouched.
- Stack metadata: Laravel 13, PHP `^8.4.1`, Vue 3, Inertia 3, Tailwind CSS, Vite, PHPUnit 13, Playwright.
- `config/database.php` and `.env.example` select SQLite by default.
- The GRAVEL branch adds KES (Kenyan Shilling) as a supported currency and makes it the default in `config/currencies.php`.
- The GRAVEL branch sets the default application name to GRAVEL and the default timezone to Africa/Nairobi in `config/app.php` and `.env.example`.
- A code review found that the installer database step overrode the SQLite default and accepted only MySQL/PostgreSQL. The GRAVEL branch now adds a file-backed SQLite option, hides server-only fields for SQLite, rejects the non-persistent `:memory:` path, and configures SQLite migrations with foreign-key enforcement. Focused tests were added in `tests/Feature/InstallerSqliteTest.php`.
- The SQLite installer tests have not yet been executed in this container because its PHP runtime does not have `pdo_sqlite`; the repository's CI setup explicitly installs that extension and should be used for full verification.
- Inventory routes include stock balances, stock reset, products, barcode/QR, stock adjustments, stock audits/counts, reservations, transfers, location and warehouse-level routes.
- Sales routes include suppliers, customers, purchase orders, receiving, orders, payments, returns and fulfilment.
- Reporting routes include valuation, stock movement, sales, low stock, receivables, dead stock, turnover, profit margin, ABC analysis and a custom report builder.

## Windows deployment design constraints

A distributable Windows build needs more than a launcher script. Validate all of the following in a clean Windows 10 and Windows 11 test environment:

1. Supported PHP 8.4 runtime and required extensions, including PDO SQLite, fileinfo, mbstring, OpenSSL, cURL, XML, ZIP, GD/Imagick as required by installed packages.
2. Composer dependencies installed at build time and production autoload optimized.
3. Vue/Vite assets built and served without Node.js on the client's machine.
4. SQLite database stored in a dedicated per-user writable data directory outside the versioned application directory.
5. Laravel storage, logs, cache, sessions, queue and uploaded files have appropriate local writable paths.
6. A generated APP_KEY and setup marker per client installation; secrets never embedded in the distributable.
7. Local HTTP server bound to loopback only, with a safe port-selection strategy and a launcher that opens the browser.
8. Windows start/stop behaviour, desktop shortcut, uninstall behaviour and application process cleanup.
9. Offline installation from USB with no dependency download during the normal installation path.
10. Verified SQLite online backup, separate-drive backup instructions, tested restore, and pre-update rollback.
11. Optional online features (SMTP, marketplace, shipping APIs, remote update checks, telemetry/error reporting) disabled or clearly unavailable offline.
12. Windows Defender/SmartScreen and code-signing implications documented before broad distribution.

## Proposed implementation milestones

### M0 — Preserve and document the foundation
- Keep work isolated to `gravel/local-install-foundation`.
- Add GRAVEL architecture/reuse notes and record known risks.
- Establish tests and inspect the full dependency map before destructive edits.

### M1 — Product identity and locale baseline
- Set GRAVEL application identity in application metadata, installer defaults, environment template, browser title and relevant UI branding.
- Add KES with the correct currency metadata and make it the default.
- Set a sensible Kenya business timezone default (Africa/Nairobi) while keeping it configurable.
- Add tests for currency formatting, default currency and installer identity.
- Check the AGPL obligations and upstream attribution before preparing a commercial distribution.

### M2 — One-location experience
- Map all warehouse/location/transfer dependencies, queries, policies, seeders, tests, reports and UI components.
- Provide one default stock location internally only if existing domain logic requires it, but do not expose warehouse/branch selection in the client-facing product.
- Do not drop database tables or rewrite historical stock rows as a shortcut.
- Remove or disable shipping/fulfilment features only where they conflict with the product scope and after tests establish safe boundaries.

### M3 — Operational workflow hardening
- Compare stock receiving, adjustments, counts, sales, customer balances, payment references, duplicate submission handling, audit logs and spreadsheet imports against the ElectroManager test cases.
- Port only missing business rules into Laravel services and write Laravel tests for each invariant.
- Treat returns/refunds/exchanges as a separate approval and scope decision, not an automatic import from ElectroManager Stage 6B.

### M4 — Per-client configuration
- Business name/logo, currency, timezone, categories, payment methods, receipt identity, tax settings and discount rules.
- Validate settings and use safe defaults; no shop-specific values in code.
- Preserve KES as the default for new installations.

### M5 — Windows local installer
- Build a repeatable, offline-capable Windows package.
- Keep program version and client data separate.
- Use a dedicated setup wizard/bootstrap flow, desktop shortcut, loopback launcher, backup and restore.
- Test clean installs, upgrades, failed installs and recovery on Windows 10 and 11.

### M6 — Release qualification
- Automated unit/feature/JS/E2E tests.
- Fresh-install and upgrade tests with disposable databases.
- Offline workflow tests.
- Backup/restore and data-integrity tests.
- Performance and security review.
- Produce a versioned installer and client-facing instructions only after release checks pass.

## Current GRAVEL implementation status

- Product defaults: GRAVEL application name, KES default currency and Africa/Nairobi timezone.
- Installer foundation: file-backed SQLite is available in the database wizard; server-only fields are hidden for SQLite, in-memory SQLite databases are rejected, and MySQL/PostgreSQL DSN validation remains strict.
- Installer tests: focused feature tests cover SQLite selection, file-backed connection testing, in-memory rejection and network DSN safety. Full PHPUnit execution is pending CI because the available container PHP build does not include `pdo_sqlite`.
- Windows deployment foundation: PowerShell scripts now define the first USB-copy install, loopback-only launcher, guarded shutdown and verified USB backup flow. The backup script checks the archive manifest, SQLite integrity and foreign keys, then verifies the USB copy with SHA-256. A package contract documents the expected bundled PHP runtime, Composer dependencies and built frontend assets.
- Windows deployment is not yet complete: the repository does not contain the bundled PHP runtime, the scripts have not been run on Windows 10/11, and cross-computer restore/path rebasing, automated backup scheduling, shortcuts, uninstall, update packaging, release signing and clean Windows 10/11 qualification remain outstanding.
- Mobile money workflow: GRAVEL records provider transaction references manually, rejects duplicate references by default across orders, and requires an explicit confirmation to record a duplicate. This is a ledger safeguard only; it does not verify transactions with Safaricom or another provider.
- Offline safeguards: local mode keeps file sessions/cache and synchronous jobs, suppresses network-dependent scheduled tasks, and disables the upstream Inventoros update channel until a signed GRAVEL repository is configured.
- First single-location pass: the local profile provisions one internal stock location, hides warehouse/location management and switching, blocks warehouse/transfer web and API routes, and simplifies the stock overview. The underlying warehouse schema remains intact as an internal dependency; purchase receiving and all stock-ledger flows still need end-to-end qualification.

## Licensing and distribution risk

The Inventoros fork's `composer.json` and `LICENSE` identify the project as AGPL-3.0-only. AGPL does permit commercial use and charging for copies, but distribution of a modified covered work carries source-code and license-notice obligations. Do not advertise GRAVEL as closed-source/proprietary or remove upstream notices unless a separate commercial license or other written permission covers that use. Confirm the rights to all ElectroManager source and dependencies as well; no top-level license file was included in the handover ZIP.

This is a technical risk register, not legal advice. Obtain a licensing review before the first paid client distribution if the intended model is proprietary.

## Working rules

- Never edit Inventoros `main` directly.
- Never use client production data for tests.
- Never import or migrate ElectroManager production data.
- Never enable ElectroManager Stage 6B without separate approval.
- Never remove warehouse tables or historical stock data before dependency mapping and migration tests.
- Keep the core application usable offline.
- Treat a feature as complete only after automated tests and a clean Windows verification where relevant.
- Keep commits focused and record test results.
