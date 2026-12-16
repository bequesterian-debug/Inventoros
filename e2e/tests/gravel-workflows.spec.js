import { test, expect } from '@playwright/test';

const externalQa = Boolean(process.env.GRAVEL_E2E_BASE_URL);
const email = process.env.GRAVEL_E2E_EMAIL || (externalQa ? '' : 'gravel-e2e@example.test');
const password = process.env.GRAVEL_E2E_PASSWORD || (externalQa ? '' : 'GRAVEL-QA-Only-2026!');

test.beforeEach(async ({ page }) => {
    test.skip(!email || !password, 'Set GRAVEL_E2E_EMAIL and GRAVEL_E2E_PASSWORD for the disposable QA admin.');
    await page.goto('/login', { waitUntil: 'domcontentloaded' });
    await page.getByLabel(/email/i).fill(email);
    await page.getByLabel(/password/i).fill(password);
    await page.getByRole('button', { name: /log in|sign in/i }).click();
    await expect(page).toHaveURL(/dashboard/);
});

test('creates, edits, and reopens a product while preserving fractional stock', async ({ page }) => {
    const suffix = `${Date.now()}`;
    const sku = `QA-${suffix}`;
    const name = `QA Product ${suffix}`;

    await page.goto('/products/create', { waitUntil: 'domcontentloaded' });
    await page.locator('#name').fill(name);
    await page.locator('#sku').fill(sku);
    await page.locator('#price').fill('125.50');
    await page.locator('#purchase_price').fill('80.25');
    await page.locator('#stock').fill('6.75');
    await page.locator('#min_stock').fill('1');
    await page.locator('#allow_fractional_sales').check();
    await page.getByRole('button', { name: /add product|create product|save product/i }).click();
    await expect(page).toHaveURL(/products/);

    await page.goto('/products', { waitUntil: 'domcontentloaded' });
    const productRow = page.locator('tr').filter({ hasText: sku });
    await expect(productRow).toBeVisible();
    await productRow.getByRole('link', { name, exact: true }).click();
    await expect(page).toHaveURL(/products\/\d+$/);
    await page.locator('header').getByRole('link', { name: 'Edit', exact: true }).click();
    await expect(page).toHaveURL(/products\/\d+\/edit/);

    await page.locator('#description').fill('Edited through the browser acceptance workflow');
    await page.locator('#price').fill('130.25');
    await page.locator('#purchase_price').fill('82.10');
    await page.getByRole('button', { name: /save changes|update product|save product/i }).click();
    await expect(page).toHaveURL(/products/);

    await page.goto('/products', { waitUntil: 'domcontentloaded' });
    const editedRow = page.locator('tr').filter({ hasText: sku });
    await editedRow.getByRole('link', { name, exact: true }).click();
    await expect(page).toHaveURL(/products\/\d+$/);
    const productDetails = page.locator('main');
    await expect(productDetails.getByText('Edited through the browser acceptance workflow', { exact: true }).first()).toBeVisible();
    await expect(productDetails.getByText('130.25', { exact: true }).first()).toBeVisible();
    await expect(productDetails.getByText('82.10', { exact: true }).first()).toBeVisible();
    await expect(productDetails.getByText('6.75', { exact: true }).first()).toBeVisible();

    await page.locator('header').getByRole('link', { name: 'Edit', exact: true }).click();
    await page.getByRole('link', { name: /adjust stock/i }).click();
    await page.getByLabel(/adjustment quantity/i).fill('1');
    await page.getByLabel(/reason/i).fill('Browser acceptance stock adjustment');
    await page.getByRole('button', { name: /create adjustment/i }).click();
    await expect(page).toHaveURL(/stock-adjustments/);
    await page.goto('/products', { waitUntil: 'domcontentloaded' });
    await page.locator('tr').filter({ hasText: sku }).getByRole('link', { name, exact: true }).click();
    await expect(page).toHaveURL(/products\/\d+$/);
    await page.locator('header').getByRole('link', { name: 'Edit', exact: true }).click();
    await expect(page.locator('#stock')).toHaveValue('7.75');
});

test('navigates through the main sections and records response timings', async ({ page }) => {
    const screens = [
        ['Dashboard', '/dashboard'],
        ['Inventory', '/products'],
        ['Product details', '/products'],
        ['POS', '/orders/create'],
        ['Customers', '/customers'],
        ['Suppliers', '/suppliers'],
        ['Reports', '/reports'],
        ['Settings', '/settings'],
        ['Import / Export', '/import-export'],
    ];
    const timings = [];
    for (const [label, path] of screens) {
        const start = Date.now();
        const navigationLink = page.locator(`a[href="${path}"]`).first();
        if (await navigationLink.count()) {
            await navigationLink.click();
            await page.waitForLoadState('domcontentloaded');
        } else {
            await page.goto(path, { waitUntil: 'domcontentloaded' });
        }
        await page.locator('body').waitFor({ state: 'visible' });
        await expect(page.locator('body')).not.toContainText(/internal server error|exception\s+trace/i);
        timings.push({ screen: label, ms: Date.now() - start });
    }
    console.log(`GRAVEL_NAV_TIMINGS ${JSON.stringify(timings)}`);
});

test('creates a POS sale from the browser', async ({ page }) => {
    await page.goto('/orders/create', { waitUntil: 'domcontentloaded' });
    await page.locator('#customer_name').fill(`Walk-in QA ${Date.now()}`);
    const picker = page.locator('#add_product');
    await picker.fill('GRAVEL-QA-POS');
    const option = page.getByRole('option').first();
    await expect(option).toBeVisible();
    const productName = (await option.locator('span').first().innerText()).trim();
    await option.click();
    await page.locator('#add_product').press('Tab');
    await page.getByRole('button', { name: /^add$/i }).click();
    await expect(page.getByText(productName)).toBeVisible();
    await page.getByRole('button', { name: /create order|save order/i }).click();
    await expect(page).toHaveURL(/orders\/\d+/);
});
