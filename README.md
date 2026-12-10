# GRAVEL

**Offline-first inventory and business operations for small businesses.**

GRAVEL is being developed as a locally installed Windows application. Each client receives a separate installation on one computer, with one business and one stock location. The core inventory and sales workflows are designed to run without an internet connection.

> **Development status:** GRAVEL is not yet ready for customer deployment. The Windows packaging, clean-machine qualification, restore workflow and release signing are still in progress.

## Product profile

- **Operating system:** Windows 10 and Windows 11 are the target platforms.
- **Deployment:** one local installation per client; no hosted SaaS account is required.
- **Location model:** one internal stock location. Warehouse administration, branches, location switching and stock transfers are not part of the GRAVEL customer workflow.
- **Database:** local SQLite database stored separately from the application files.
- **Default currency:** Kenyan shillings (KES).
- **Default timezone:** Africa/Nairobi.
- **Connectivity:** core workflows are local. Network-dependent scheduled tasks and upstream Inventoros update checks are disabled in the GRAVEL local profile.

The application retains an internal default stock location because the inherited stock ledger and purchase-receiving workflows use location relationships. That internal record is not exposed as a warehouse-management feature.

## Business workflows

The current foundation includes the following inherited capabilities, which are being reviewed and qualified for the GRAVEL single-location profile:

- Product catalogue, categories, SKUs, variants, barcodes and stock levels.
- Stock adjustments, stock counts/audits and inventory history.
- Suppliers, purchase orders and receiving.
- Customers, sales orders, payments, refunds and order history.
- Mobile Money payment reference capture with duplicate-reference warnings. GRAVEL records the reference; it does not verify transactions with Safaricom or another provider.
- CSV/Excel import and export.
- Operational and inventory reports.
- User accounts, roles and granular permissions.
- Local application backups and a verified USB backup script.

Not every inherited screen or integration is enabled for GRAVEL. In particular, multi-warehouse operations and online carrier/update integrations are not part of the local customer profile.

## Windows deployment

The deployment foundation is in `deployment/windows/`:

- `Install-GRAVEL.ps1` — copies and configures a local installation.
- `Start-GRAVEL.ps1` — starts the local server on loopback.
- `Stop-GRAVEL.ps1` — stops the managed local server.
- `Backup-GRAVEL.ps1` — creates a full backup, verifies the SQLite snapshot and foreign keys, copies it to a selected USB folder, and checks the SHA-256 hash.

The package builder can bundle a PHP 8.4 runtime supplied by the build environment together with production Composer dependencies and built frontend assets. The runtime binary is not committed to this repository, and the resulting package has not yet completed clean Windows 10/11 qualification. Do not use this development branch as a production installer.

For installation and packaging instructions, see the [Windows deployment notes](deployment/windows/README.md). The internal architecture and reuse plan is maintained separately in the development repository.

## Technology

- Laravel 13 / PHP 8.4
- Vue 3, Inertia and Tailwind CSS
- SQLite for the local client database
- Existing REST and GraphQL APIs and an MCP interface, subject to the local-profile review

## License and source

This repository is based on the Inventoros project and retains its **GNU Affero General Public License v3.0 only (AGPL-3.0-only)** licensing.

Commercial use and charging for GRAVEL are not prohibited by the AGPL. However, distributing modified versions carries source-code and license obligations. Review those obligations before commercial packaging or distribution. The source code for this development fork is available at [bequesterian-debug/Inventoros](https://github.com/bequesterian-debug/Inventoros).

---

GRAVEL is an active development project. Features, packaging and deployment instructions may change until the first qualified customer release.
