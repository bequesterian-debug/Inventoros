# GRAVEL reproducible QA environment

Run these checks from the development repository only. The commands use a test-only in-memory SQLite database, or an isolated Docker Compose project for PostgreSQL. They do not target a Windows installation or its data directory.

## PHP and JavaScript

Install the locked development dependencies before running the suites:

```powershell
composer install
npm ci
runtime/php/php.exe artisan test
npm run test:js
npm run build
```

`phpunit.xml` forces the PHP suite to use `:memory:` SQLite and the GRAVEL offline profile. Do not copy an installed `.env` into this checkout.

## PostgreSQL

Docker Desktop is required. The unique Compose project name keeps its PostgreSQL volume separate from other applications:

```powershell
docker compose -p gravel-qa --profile postgres up -d postgres
docker compose -p gravel-qa --profile postgres run --rm --no-deps `
  -e APP_ENV=testing -e APP_DEBUG=false `
  -e GRAVEL_OFFLINE=false -e GRAVEL_EDITION=network `
  -e DB_CONNECTION=pgsql -e DB_HOST=postgres -e DB_PORT=5432 `
  -e DB_DATABASE=inventoros -e DB_USERNAME=inventoros -e DB_PASSWORD=inventoros `
  --entrypoint php app artisan test
```

The test command connects only to the Compose `postgres` service. It runs the repository migrations and PHPUnit tests there; it does not connect to a shop server.

## Browser workflows

Prepare a disposable SQLite database under `work/qa-browser` and a test-only admin/product. This path is separate from the installed GRAVEL data directory:

```powershell
.\e2e\prepare-qa.ps1
```

To discard and recreate only that disposable QA database, pass `-Reset`. Install locked npm dependencies and Playwright's Chromium browser, then run:

```powershell
npm ci
$env:PLAYWRIGHT_BROWSERS_PATH = 'work/playwright-browsers'
npx playwright install chromium
npm run test:e2e
```

The local test server binds to `127.0.0.1:43891`, separate from the GRAVEL offline launcher's port. Tests log in with the disposable QA admin, create and edit a product, verify fractional on-hand stock survives editing, change stock through its ledger, visit major sections while logging response timings, and create a POS order. Set `GRAVEL_E2E_BASE_URL`, `GRAVEL_E2E_EMAIL`, and `GRAVEL_E2E_PASSWORD` to use a separately prepared disposable QA server.

## Current test scope

This package snapshot contains the ElectroManager feature test plus product edit and signed update verifier tests added with the current work. It does not contain the upstream repository's full feature suite. PostgreSQL remains a separate Compose profile and does not share the SQLite QA database.
