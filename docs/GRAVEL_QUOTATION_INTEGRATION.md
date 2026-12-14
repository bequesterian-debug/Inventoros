# GRAVEL quotation integration

## Decision

Implement ElectroQuote as a native GRAVEL module. Do not bundle or launch its standalone
Python/Tkinter executable from GRAVEL. GRAVEL is a Laravel/Inertia application; keeping
quotation records, permissions, product references, document storage and sales conversion
inside GRAVEL avoids a second application, a second database and duplicated product catalogues.

## Source review: ElectroQuote.zip

The uploaded archive is a valid ZIP. Its source application is Python/Tkinter with SQLite
and ReportLab. The source modules are:

- `electroquote.py`: quotation desktop UI and business settings.
- `quote_services.py`: SQLite migrations, money calculations, catalogue operations,
  quote numbering, quote persistence and A4 PDF rendering.
- `catalogue_ui.py` and `inventory_ui.py`: catalogue maintenance and Excel inventory import.
- `inventory_import.py`: workbook parsing, duplicate/match detection and explicit import.
- `ui_theme.py` and `dark_dialogs.py`: desktop presentation and dialogs.

The archive also contains development virtual environments, bundled Python runtimes,
PyInstaller build output, staged client deliveries and repeated distribution folders.
Those generated artifacts are not suitable for copying into the GRAVEL source tree.

The README and user guide describe these source behaviours:

- quotations can be created, saved, edited and re-exported;
- quote lines can use catalogue products or custom items;
- quote-specific prices are snapshots and do not change catalogue prices;
- subtotal, percentage discount, tax and total are calculated and rounded to cents;
- quotation numbers are sequential by prefix and year;
- A4 PDF output includes business profile, customer details, items, totals and terms;
- quotations do not decrement stock;
- the catalogue can import Excel workbooks with a preview and explicit confirmation;
- quotation-only release does not issue tax invoices, record payments or connect to eTIMS.

## GRAVEL implementation mapping

| ElectroQuote capability | GRAVEL implementation |
| --- | --- |
| Local SQLite quotations database | Organization-scoped Laravel records in GRAVEL's configured database |
| Product/service catalogue | Existing GRAVEL product catalogue; quote line snapshots preserve description, unit and price |
| Custom quote items | Quote-only custom lines, with an explicit conversion rule before they can become stocked sales |
| Business settings | Existing organization profile, currency and document settings where available |
| Sequential quote numbers | Organization-scoped, transaction-safe quotation numbering |
| Discount and tax | Reuse GRAVEL money/tax primitives; store calculated monetary snapshots |
| A4 PDF | GRAVEL document/PDF service and local document archive |
| Quotation history | Authenticated, organization-scoped Inertia pages |
| Convert accepted quote to sale | Call the canonical OrderService so stock, ledger, approval and audit invariants are applied once |
| Excel catalogue import | Reuse GRAVEL's existing import/export workflow rather than introducing a parallel catalogue |

## Non-negotiable safety rules

1. Creating, editing, previewing or exporting a quotation must never change stock.
2. Quote prices and descriptions are historical snapshots; later catalogue edits must not rewrite old quotes.
3. Monetary amounts retain two-decimal precision (for example KSh 150.50).
4. GRAVEL's physical stock/sale quantity rule is whole numbers only. Reject fractional quantities in
   quote lines intended for stock products; do not silently round or truncate.
5. Conversion to a sale must be an explicit action, organization-scoped, idempotent, and routed
   through `OrderService::create()`. It must not create a second sale if retried.
6. A custom/non-catalogue line cannot be silently converted into an inventory sale. The user must
   map it to a GRAVEL product/service or leave it as a quote-only line.
7. Use existing GRAVEL authorization and organization scoping; do not create a parallel login.
8. Preserve the supplied quotation source and its business rules; do not ship its Python runtime,
   virtual environment, staging tree or build artifacts inside GRAVEL.

## Verification required

- Calculation tests for discount-before-tax and half-up currency rounding.
- Quote numbering under concurrent requests.
- Organization isolation and authorization tests.
- Historical snapshot test after catalogue price/description changes.
- Confirm quotation CRUD/PDF does not mutate stock or stock ledgers.
- Whole-number quantity validation, including rejection of 1.5 and 2.25.
- Conversion tests proving a quote converts once, uses the canonical order service, and decrements stock once.
- PDF content/branding, archive and backup/restore checks.
- Run the existing PHP, JavaScript and browser suites plus new focused tests.

## Current status

This document records the source review and architecture decision only. No quotation module
has been merged into GRAVEL and no client installation or business database has been modified.
