# GRAVEL Windows Offline Edition — Architecture Decision Record

**Status:** Accepted for the GRAVEL implementation branch  
**Date:** 2026-12-10  
**Branch:** `gravel/windows-offline-foundation`

## Product target

GRAVEL is a single-computer Windows inventory and business-management application for independent client installations. Each client receives its own application installation and its own local database. The first release is offline-first: routine operation must not depend on internet access, a hosted service, cloud authentication, Redis, or a remote database.

Initial defaults:
- Currency: KES (configurable at installation).
- Database: SQLite stored in the Windows user's local application data directory.
- Deployment: one Windows computer per client; no branch/warehouse management in the initial product scope.
- Distribution: installer/package that can be delivered on removable media.
- Internet: not required for normal operation, sales, inventory, reports, backup, or restore.

## Architecture decision

Retain the existing Laravel 13 + Inertia 3 + Vue 3 application as the application engine, and package it as a local-only Windows desktop experience. The first packaging spike will use the bundled PHP CLI runtime and Laravel's local HTTP server bound strictly to loopback, with a dedicated browser app window/shortcut. This avoids rewriting the existing inventory, purchasing, sales, permissions, audit and reporting domains before there is a tested replacement.

This is a desktop-style local application, not a claim that Laravel itself is a native Windows executable. A WebView2 shell can replace the browser app window later if the spike proves it is needed and can be distributed reliably offline.

## Runtime boundaries

1. Bind the application server only to `127.0.0.1`; never use `0.0.0.0` or expose the app to the LAN by default.
2. Choose a free local port safely, persist it only for the running process, and verify the health endpoint before opening the UI.
3. Store mutable data outside the versioned application directory:
   - `%LOCALAPPDATA%\\GRAVEL\\Data\\gravel.sqlite`
   - `%LOCALAPPDATA%\\GRAVEL\\Storage\\`
   - `%LOCALAPPDATA%\\GRAVEL\\Backups\\`
   - `%LOCALAPPDATA%\\GRAVEL\\Logs\\`
4. Keep application files in a versioned install directory. An application update must not overwrite the database, uploads, or backups.
5. Use SQLite for database, cache, queue, and sessions where supported. No external database service is required.
6. Disable outbound integrations by default in the offline profile: marketplace checks, S3, SMTP, webhooks, remote error reporting, external exchange-rate calls, and online update checks. Local exports and locally generated documents remain available.
7. Do not silently run schema migrations during ordinary application startup. Initial installation runs migrations from the installer wizard. An application upgrade must stop the local server, create and integrity-check a SQLite online backup, preserve the prior application files, apply migrations, and automatically restore the prior application and data if migration fails.
8. Generate a unique Laravel application key during first-run setup and preserve it across upgrades and backups.
9. Provide an explicit clean shutdown path for the local PHP process; do not leave a background listener after the user closes GRAVEL.
10. Keep all runtime network listeners on loopback and verify that the firewall is not asked to open an inbound port.

## Data and tenant model

Each customer installation has its own SQLite file and is provisioned for one business. The current upstream application supports organizations and multi-tenancy; for GRAVEL, the installer will create the initial organization and administrator. The first release must not require a GRAVEL customer to create or manage multiple organizations. The installer provisions one unassigned default stock location ("Main Stock") so receiving, adjustments, and counts have a usable location without exposing warehouse or branch administration. Organization switching, warehouses, stock transfers, returns, work orders, reservations, and plugins are hidden and blocked in the GRAVEL profile. The underlying tenant isolation and authorization checks must remain intact unless a focused test proves a safe single-organization simplification.

KES is the default currency, not a hard-coded assumption in calculations. Store money in the application's existing decimal-safe representation and display it using the configured organization currency.

## ElectroManager handover: reusable capabilities

The 2026-12-03 ElectroManager handover is a separate Python/Tkinter + SQLite application. It is a reference implementation, not a codebase to merge wholesale. Its most useful behaviours to port/adapt into GRAVEL are:
- stock movement ledger and auditable receiving/adjustment/count operations;
- protection against negative stock and reconciliation of counted quantities;
- customer balances and payment allocation;
- cash, M-Pesa and bank payment workflows;
- Excel import preview, validation, row-level errors, and export safety;
- verified SQLite backup/restore procedures;
- Windows shortcuts, first-run owner creation, and separation of application files from customer data.

Do not enable or port the unapproved ElectroManager Stage 6B returns/refunds/exchanges workflow merely because source code exists. Its approved client database remains schema v7; do not point GRAVEL development or tests at any ElectroManager production database or backup. Do not import customer workbooks or production data into GRAVEL development.

## Existing Inventoros capabilities to retain and evaluate

The current repository already contains substantial domain modules for catalog/inventory, stock, purchasing, sales, customers, approvals, cycle counts, reports, roles/permissions, audit trails, imports/exports, and SQLite support. GRAVEL's feature policy deliberately hides and blocks multi-organization, warehouse administration, stock transfers, returns, work orders, reservations, and plugin management until those features are explicitly approved for this product. Prefer adapting and testing these modules over duplicating them in a second framework. Before enabling a module in the client-facing GRAVEL profile, verify that its full workflow works with SQLite and without network services.

Initial scope excludes multi-branch/warehouse workflows and cloud-only integrations. Preserve source functionality in the branch where practical, but keep it out of the first-run GRAVEL navigation and workflows unless it is necessary for the approved single-computer scope.

## Release gates

A build is not ready for a client until all of these are true:

- [ ] Clean Windows installation succeeds from removable/offline media on a clean Windows user profile.
- [ ] First-run setup creates the data directories, SQLite database, organization, and first administrator without a network connection.
- [ ] Reboot/start/stop works; the app listens only on loopback and shuts down cleanly.
- [ ] Core inventory, receiving, adjustments, stock counts, sales, customer balances, and payments pass end-to-end tests on SQLite.
- [ ] Currency defaults to KES and can be changed before business transactions begin.
- [ ] No runtime network dependency is required; external integrations fail closed or remain disabled.
- [ ] Backup is made using SQLite's online backup API, integrity-checked, and restorable through a documented workflow.
- [ ] Upgrade test proves that app files can be replaced without losing customer data or the Laravel encryption key.
- [ ] Automated PHP, JavaScript, and browser tests pass; Windows-specific packaging checks pass on Windows CI or a real Windows test host.
- [ ] Licensing and third-party notices are included in the distributed package.

## Implementation sequence

1. Establish this isolated branch and preserve `main`.
2. Add a GRAVEL-specific offline configuration profile and tests for safe defaults.
3. Add Windows launcher/runtime scripts and a deterministic local health check.
4. Add first-run Windows provisioning and explicit backup/upgrade commands.
5. Run the existing test suite, then add focused SQLite/offline integration tests.
6. Build and validate an installable Windows package on a Windows runner.
7. Only then prepare a client pilot release.

## Licensing note

The repository currently declares `AGPL-3.0-only`. A distributed GRAVEL build derived from this code must preserve the applicable license, notices, and corresponding-source obligations unless a separate compatible licensing arrangement is established. Do not remove upstream attribution or imply that this repository is proprietary.
