// Renders the real Vue pages through Vite SSR with the Inertia Link and page
// props replaced by small test doubles. This checks the visible navigation
// links and their feature/permission conditions, not source-code strings.
import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { createServer } from 'vite';
import vue from '@vitejs/plugin-vue';
import { createSSRApp, h } from 'vue';
import { renderToString } from 'vue/server-renderer';
import { createI18n } from 'vue-i18n';

const root = fileURLToPath(new URL('../..', import.meta.url));
const en = JSON.parse(readFileSync(new URL('../../resources/js/i18n/locales/en.json', import.meta.url), 'utf8'));

const virtual = {
    inertia: '\0nav-test-inertia',
    component: '\0nav-test-component',
};

function navigationStubs() {
    return {
        name: 'navigation-test-stubs',
        enforce: 'pre',
        resolveId(source) {
            if (source === '@inertiajs/vue3') return virtual.inertia;
            const normalized = source.replaceAll('\\', '/');
            const isComponent = source.startsWith('@/Components/')
                || normalized.includes('/resources/js/Components/');
            if (isComponent) {
                if (normalized.endsWith('/Components/ui/Button.vue') || normalized.endsWith('/Components/ui/PageHeader.vue')) {
                    return null;
                }
                if (normalized.endsWith('.vue')) return virtual.component;
            }
            return null;
        },
        load(id) {
            if (id === virtual.inertia) {
                return `
                    import { defineComponent, h } from 'vue';
                    export function usePage() {
                        return { get props() { return globalThis.__NAV_TEST_PAGE__?.props ?? {}; } };
                    }
                    export const Link = defineComponent({
                        props: { href: { type: [String, Object], default: '#' } },
                        setup(props, { slots, attrs }) {
                            return () => h('a', { ...attrs, href: props.href }, slots.default?.());
                        },
                    });
                    export const Head = defineComponent({ setup: () => () => null });
                    export const router = {
                        get() {}, post() {}, put() {}, delete() {}, visit() {},
                        on() { return () => {}; },
                    };
                    export const useForm = (data) => ({
                        ...data, errors: {}, processing: false,
                        reset() {}, clearErrors() {}, transform() { return this; },
                        get() {}, post() {}, put() {}, delete() {},
                    });
                `;
            }
            if (id === virtual.component) {
                return `
                    import { defineComponent, h } from 'vue';
                    export default defineComponent({
                        inheritAttrs: false,
                        setup: (_, { slots }) => () => h('div', { class: 'nav-test-stub' }, slots.default?.()),
                    });
                `;
            }
            return null;
        },
    };
}

let server;
let AppLayout;
let Dashboard;
let ProductsIndex;
let SettingsOrganizationIndex;
let ResetStock;

before(async () => {
    server = await createServer({
        configFile: false,
        root,
        appType: 'custom',
        logLevel: 'silent',
        plugins: [navigationStubs(), vue()],
        resolve: {
            alias: { '@': fileURLToPath(new URL('../../resources/js', import.meta.url)) },
        },
        server: { middlewareMode: true, hmr: false, watch: null },
        ssr: { noExternal: ['@inertiajs/vue3'] },
    });
    AppLayout = (await server.ssrLoadModule('/resources/js/Layouts/AppLayout.vue')).default;
    Dashboard = (await server.ssrLoadModule('/resources/js/Pages/Dashboard.vue')).default;
    ProductsIndex = (await server.ssrLoadModule('/resources/js/Pages/Products/Index.vue')).default;
    SettingsOrganizationIndex = (await server.ssrLoadModule('/resources/js/Pages/Settings/Organization/Index.vue')).default;
    ResetStock = (await server.ssrLoadModule('/resources/js/Pages/Products/ResetStock.vue')).default;
});

after(async () => {
    await server?.close();
});

function route(name) {
    if (!name) {
        return {
            current: (pattern) => route.current(pattern),
            has: (routeName) => route.has(routeName),
        };
    }
    if (name === 'variant-replenishment.index') return '/variant-replenishment';
    if (name === 'products.index') return '/products';
    if (name === 'stock-transfers.index') return '/stock-transfers';
    if (name === 'stock-transfers.create') return '/stock-transfers/create';
    return `/__route/${name}`;
}
route.current = () => false;
route.has = () => true;

function setPage({ offline = true, variantReplenishment = true, stockTransfers = false, permissions = ['view_products'] } = {}) {
    globalThis.__NAV_TEST_PAGE__ = {
        props: {
            gravelOffline: offline,
            gravelFeatures: {
                variant_replenishment: variantReplenishment,
                warehouses: false,
                stock_transfers: stockTransfers,
            },
            auth: {
                permissions,
                user: { name: 'Owner' },
                organization: { name: 'Fresh Shop' },
            },
            pluginMenuItems: [],
            pendingApprovalsCount: 0,
        },
        url: '/products',
        component: 'Products/Index',
    };
}

async function render(component, props = {}) {
    globalThis.route = route;
    const app = createSSRApp({ render: () => h(component, props) });
    app.config.globalProperties.route = route;
    app.use(createI18n({ legacy: false, locale: 'en', fallbackLocale: 'en', messages: { en } }));
    return renderToString(app);
}

function hasLink(html, href, text) {
    const anchors = html.match(/<a\b[^>]*>[\s\S]*?<\/a>/g) ?? [];
    return anchors.some((anchor) => anchor.includes(`href="${href}"`) && anchor.includes(text));
}

const productsProps = {
    products: { data: [], total: 0, current_page: 1, last_page: 1 },
    filters: {},
    categories: [],
    locations: [],
};

const dashboardProps = {
    stats: { totalProducts: 1, lowStockProducts: 0 },
    widgetPreferences: { low_stock_alerts: true },
};

test('network edition renders replenishment links in the sidebar, Products page and Dashboard', async () => {
    setPage({ offline: true, variantReplenishment: true });
    route.current = (pattern) => pattern === 'stock.*';

    const layout = await render(AppLayout);
    assert.ok(hasLink(layout, '/variant-replenishment', 'Variant replenishment'), 'sidebar link is visible');

    route.current = () => false;
    const products = await render(ProductsIndex, productsProps);
    assert.ok(hasLink(products, '/variant-replenishment', 'Variant replenishment'), 'Products page link is visible');

    const dashboard = await render(Dashboard, dashboardProps);
    assert.ok(hasLink(dashboard, '/variant-replenishment', 'Variant replenishment'), 'Dashboard link is visible');
    assert.ok(!hasLink(dashboard, '/products?low_stock=1', 'View inventory'), 'low-stock fallback is replaced');
});

test('offline edition and missing permission hide every rendered replenishment link', async () => {
    route.current = (pattern) => pattern === 'stock.*';
    setPage({ offline: true, variantReplenishment: false });

    assert.ok(!hasLink(await render(AppLayout), '/variant-replenishment', 'Variant replenishment'));
    route.current = () => false;
    assert.ok(!hasLink(await render(ProductsIndex, productsProps), '/variant-replenishment', 'Variant replenishment'));
    assert.ok(!hasLink(await render(Dashboard, dashboardProps), '/variant-replenishment', 'Variant replenishment'));

    route.current = (pattern) => pattern === 'stock.*';
    setPage({ offline: true, variantReplenishment: true, permissions: [] });

    assert.ok(!hasLink(await render(AppLayout), '/variant-replenishment', 'Variant replenishment'));
    route.current = () => false;
    assert.ok(!hasLink(await render(ProductsIndex, productsProps), '/variant-replenishment', 'Variant replenishment'));
    assert.ok(!hasLink(await render(Dashboard, dashboardProps), '/variant-replenishment', 'Variant replenishment'));
});

const settingsProps = {
    organization: { name: 'Fresh Shop', logo_url: null },
    user: {},
    approvalSettings: { stock_transfers_enabled: true },
    backorderSettings: {},
    can: { manageOrganization: true, viewUsers: false },
    portal: { enabled: false, login_url: null },
    currencies: [],
    timezones: [],
};

const resetStockProps = {
    preview: {
        counts: {
            products: 0,
            product_variants: 0,
            product_location_stocks: 0,
            variant_location_stocks: 0,
            product_serials: 0,
            product_batches: 0,
        },
        blockers: {
            reservations: 0,
            transfers: 1,
            audits: 0,
            production: 0,
            serials: 0,
            integrity: 0,
            limit: 0,
        },
        blocked: true,
    },
    token: 'token',
    organizationName: 'Fresh Shop',
    pendingRun: null,
};

test('stock transfers stay hidden in GRAVEL and return on reactivation and hosted installs', async () => {
    const permissions = ['view_products', 'create_products', 'manage_stock', 'transfer_stock', 'export_data'];

    route.current = (pattern) => pattern === 'stock.*';
    setPage({ offline: true, permissions, stockTransfers: false });
    assert.ok(!hasLink(await render(AppLayout), '/stock-transfers', 'Stock Transfers'), 'sidebar link is hidden');

    route.current = () => false;
    const dashboard = await render(Dashboard, dashboardProps);
    assert.ok(!hasLink(dashboard, '/stock-transfers/create', 'Stock Transfers'), 'dashboard action is hidden');
    assert.ok(hasLink(dashboard, '/__route/stock-adjustments.create', 'Stock Adjustments'), 'other actions remain');

    const settings = await render(SettingsOrganizationIndex, settingsProps);
    assert.ok(!settings.includes('Stock transfers need approval before they ship'), 'approval setting is hidden');
    const reset = await render(ResetStock, resetStockProps);
    assert.ok(!hasLink(reset, '/stock-transfers', 'Stock Transfers'), 'reset blocker has no link');
    assert.ok(reset.includes('Stock Transfers'), 'reset blocker label remains');

    route.current = (pattern) => pattern === 'stock.*';
    setPage({ offline: true, permissions, stockTransfers: true });
    assert.ok(hasLink(await render(AppLayout), '/stock-transfers', 'Stock Transfers'), 'sidebar link returns');
    route.current = () => false;
    assert.ok(hasLink(await render(Dashboard), '/stock-transfers/create', 'Stock Transfers'), 'dashboard action returns');
    assert.ok((await render(SettingsOrganizationIndex, settingsProps)).includes('Stock transfers need approval before they ship'), 'approval setting returns');
    assert.ok(hasLink(await render(ResetStock, resetStockProps), '/stock-transfers', 'Stock Transfers'), 'reset blocker link returns');

    // Hosted Inventoros ignores the GRAVEL flag.
    route.current = (pattern) => pattern === 'stock.*';
    setPage({ offline: false, permissions, stockTransfers: false });
    assert.ok(hasLink(await render(AppLayout), '/stock-transfers', 'Stock Transfers'), 'hosted sidebar link remains');
    route.current = () => false;
    assert.ok(hasLink(await render(Dashboard), '/stock-transfers/create', 'Stock Transfers'), 'hosted dashboard action remains');
    assert.ok((await render(SettingsOrganizationIndex, settingsProps)).includes('Stock transfers need approval before they ship'), 'hosted approval setting remains');
});

test('GRAVEL hides the Approvals link for transfer-only approvers while Stock Transfers are disabled', async () => {
    route.current = () => false;
    setPage({ offline: true, permissions: ['approve_stock_transfers'], stockTransfers: false });
    const layout = await render(AppLayout);
    assert.ok(!hasLink(layout, '/__route/approvals.index', 'Approvals'), 'Approvals link is hidden');
});

test('the Approvals link returns for transfer-only approvers when Stock Transfers are enabled', async () => {
    route.current = () => false;
    setPage({ offline: true, permissions: ['approve_stock_transfers'], stockTransfers: true });
    const layout = await render(AppLayout);
    assert.ok(hasLink(layout, '/__route/approvals.index', 'Approvals'), 'Approvals link is visible');
});

test('the Approvals link stays visible for other approval permissions while Stock Transfers are disabled', async () => {
    route.current = () => false;
    setPage({ offline: true, permissions: ['approve_purchase_orders'], stockTransfers: false });
    assert.ok(hasLink(await render(AppLayout), '/__route/approvals.index', 'Approvals'), 'purchase order approver keeps the link');

    setPage({ offline: true, permissions: ['approve_stock_adjustments'], stockTransfers: false });
    assert.ok(hasLink(await render(AppLayout), '/__route/approvals.index', 'Approvals'), 'stock adjustment approver keeps the link');
});
