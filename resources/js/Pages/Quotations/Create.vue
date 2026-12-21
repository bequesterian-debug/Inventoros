<script setup>
import AppLayout from '@/Layouts/AppLayout.vue';
import PageHeader from '@/Components/ui/PageHeader.vue';
import Button from '@/Components/ui/Button.vue';
import { Head, useForm } from '@inertiajs/vue3';
import { computed } from 'vue';
import { useI18n } from 'vue-i18n';

const { t } = useI18n();
const props = defineProps({
    products: { type: Array, default: () => [] },
    customers: { type: Array, default: () => [] },
    currency: { type: String, default: 'KES' },
    defaultIssueDate: { type: String, default: '' },
    defaultValidUntil: { type: String, default: '' },
});

const blankItem = () => ({
    is_custom: false,
    product_id: '',
    product_unit_id: '',
    description: '',
    unit_name: 'Unit',
    quantity: 1,
    unit_price: '',
    discount_type: 'fixed',
    discount_value: '',
    tax_rate: '',
});

const form = useForm({
    customer_id: '',
    customer_name: '',
    customer_email: '',
    customer_phone: '',
    customer_address: '',
    customer_tax_id: '',
    pricing_mode: 'retail',
    issue_date: props.defaultIssueDate,
    valid_until: props.defaultValidUntil,
    discount_type: 'fixed',
    discount_value: '',
    notes: '',
    terms: '',
    items: [blankItem()],
});

const selectCustomer = () => {
    const c = props.customers.find((row) => String(row.id) === String(form.customer_id));
    if (c) {
        form.customer_name = c.name || '';
        form.customer_email = c.email || '';
        form.customer_phone = c.phone || '';
        form.customer_address = c.billing_address || '';
        form.customer_tax_id = c.tax_id || '';
    }
};

const unitsFor = (item) => {
    const p = props.products.find((row) => String(row.id) === String(item.product_id));
    return p?.units || [];
};

const onSelectProduct = (item) => {
    item.product_unit_id = '';
    const p = props.products.find((row) => String(row.id) === String(item.product_id));
    if (!p) return;
    item.description = p.name;
    item.unit_price = form.pricing_mode === 'wholesale' && p.wholesale_price ? p.wholesale_price : p.price;
};

const onSelectUnit = (item) => {
    const p = props.products.find((row) => String(row.id) === String(item.product_id));
    if (!p) return;
    const u = (p.units || []).find((row) => String(row.id) === String(item.product_unit_id));
    if (!u) {
        item.unit_price = form.pricing_mode === 'wholesale' && p.wholesale_price ? p.wholesale_price : p.price;
        return;
    }
    item.unit_price = form.pricing_mode === 'wholesale' && u.wholesale_price
        ? u.wholesale_price
        : (u.price ?? p.price);
};

const estimatedSubtotal = computed(() => form.items.reduce((sum, item) => {
    return sum + (Number(item.quantity || 0) * Number(item.unit_price || 0));
}, 0));

const submit = () => form.post(route('quotations.store'));
</script>

<template>
    <AppLayout>
        <Head :title="t('quotations.actions.new')" />
        <PageHeader :title="t('quotations.actions.new')" :description="t('quotations.createHint')" />

        <form class="mt-6 space-y-6" @submit.prevent="submit">
            <div class="grid grid-cols-1 gap-4 rounded-lg border border-border-subtle bg-surface-base p-5 md:grid-cols-3">
                <div>
                    <label class="block text-xs font-medium text-text-secondary">{{ t('quotations.fields.customer') }}</label>
                    <select v-model="form.customer_id" class="mt-1 w-full rounded-md border border-border-default bg-surface-base px-3 py-2 text-sm" @change="selectCustomer">
                        <option value="">{{ t('quotations.walkInCustomer') }}</option>
                        <option v-for="c in customers" :key="c.id" :value="c.id">{{ c.name }}</option>
                    </select>
                </div>
                <div>
                    <label class="block text-xs font-medium text-text-secondary">{{ t('quotations.fields.customerName') }}</label>
                    <input v-model="form.customer_name" type="text" class="mt-1 w-full rounded-md border border-border-default bg-surface-base px-3 py-2 text-sm" />
                </div>
                <div>
                    <label class="block text-xs font-medium text-text-secondary">{{ t('quotations.fields.pricingMode') }}</label>
                    <select v-model="form.pricing_mode" class="mt-1 w-full rounded-md border border-border-default bg-surface-base px-3 py-2 text-sm">
                        <option value="retail">{{ t('quotations.pricing.retail') }}</option>
                        <option value="wholesale">{{ t('quotations.pricing.wholesale') }}</option>
                    </select>
                </div>
                <div>
                    <label class="block text-xs font-medium text-text-secondary">{{ t('quotations.fields.customerPhone') }}</label>
                    <input v-model="form.customer_phone" type="text" class="mt-1 w-full rounded-md border border-border-default bg-surface-base px-3 py-2 text-sm" />
                </div>
                <div>
                    <label class="block text-xs font-medium text-text-secondary">{{ t('quotations.fields.issueDate') }}</label>
                    <input v-model="form.issue_date" type="date" class="mt-1 w-full rounded-md border border-border-default bg-surface-base px-3 py-2 text-sm" />
                </div>
                <div>
                    <label class="block text-xs font-medium text-text-secondary">{{ t('quotations.fields.validUntil') }}</label>
                    <input v-model="form.valid_until" type="date" class="mt-1 w-full rounded-md border border-border-default bg-surface-base px-3 py-2 text-sm" />
                </div>
            </div>

            <div class="rounded-lg border border-border-subtle bg-surface-base p-5">
                <div class="mb-3 flex items-center justify-between">
                    <h3 class="text-sm font-semibold text-text-primary">{{ t('quotations.fields.items') }}</h3>
                    <div class="flex gap-2">
                        <Button type="button" variant="secondary" @click="form.items.push(blankItem())">{{ t('quotations.actions.addCatalogItem') }}</Button>
                        <Button type="button" variant="secondary" @click="form.items.push({ ...blankItem(), is_custom: true })">{{ t('quotations.actions.addCustomItem') }}</Button>
                    </div>
                </div>

                <div class="space-y-3">
                    <div v-for="(item, idx) in form.items" :key="idx" class="grid grid-cols-1 gap-2 rounded-md border border-border-subtle p-3 md:grid-cols-12">
                        <div class="md:col-span-4">
                            <template v-if="!item.is_custom">
                                <select v-model="item.product_id" class="w-full rounded-md border border-border-default bg-surface-base px-2 py-1.5 text-sm" @change="onSelectProduct(item)">
                                    <option value="">{{ t('quotations.fields.selectProduct') }}</option>
                                    <option v-for="p in products" :key="p.id" :value="p.id">{{ p.name }} ({{ p.sku }})</option>
                                </select>
                            </template>
                            <template v-else>
                                <input v-model="item.description" type="text" :placeholder="t('quotations.fields.customDescription')" class="w-full rounded-md border border-border-default bg-surface-base px-2 py-1.5 text-sm" />
                            </template>
                        </div>
                        <div class="md:col-span-2">
                            <select v-if="!item.is_custom && unitsFor(item).length" v-model="item.product_unit_id" class="w-full rounded-md border border-border-default bg-surface-base px-2 py-1.5 text-sm" @change="onSelectUnit(item)">
                                <option value="">{{ t('quotations.fields.baseUnit') }}</option>
                                <option v-for="u in unitsFor(item)" :key="u.id" :value="u.id">{{ u.name }}</option>
                            </select>
                            <input v-else v-model="item.unit_name" type="text" class="w-full rounded-md border border-border-default bg-surface-base px-2 py-1.5 text-sm" />
                        </div>
                        <div class="md:col-span-2">
                            <input v-model="item.quantity" type="number" step="0.01" min="0.01" class="w-full rounded-md border border-border-default bg-surface-base px-2 py-1.5 text-sm text-end" />
                        </div>
                        <div class="md:col-span-2">
                            <input v-model="item.unit_price" type="number" step="0.01" min="0" class="w-full rounded-md border border-border-default bg-surface-base px-2 py-1.5 text-sm text-end" />
                        </div>
                        <div class="flex items-center justify-end gap-2 md:col-span-2">
                            <input v-model="item.tax_rate" type="number" step="0.01" min="0" max="100" :placeholder="t('quotations.fields.taxPercent')" class="w-20 rounded-md border border-border-default bg-surface-base px-2 py-1.5 text-sm text-end" />
                            <Button v-if="form.items.length > 1" type="button" variant="secondary" @click="form.items.splice(idx, 1)">×</Button>
                        </div>
                    </div>
                </div>

                <div class="mt-4 flex flex-wrap items-center justify-between gap-4 border-t border-border-subtle pt-4">
                    <div class="flex items-center gap-2">
                        <select v-model="form.discount_type" class="rounded-md border border-border-default bg-surface-base px-2 py-1.5 text-sm">
                            <option value="fixed">{{ currency }}</option>
                            <option value="percent">%</option>
                        </select>
                        <input v-model="form.discount_value" type="number" step="0.01" min="0" :placeholder="t('quotations.fields.discount')" class="w-32 rounded-md border border-border-default bg-surface-base px-2 py-1.5 text-sm" />
                    </div>
                    <div class="text-end text-sm font-semibold">
                        {{ t('quotations.fields.estimatedSubtotal') }}: {{ currency }} {{ estimatedSubtotal.toFixed(2) }}
                    </div>
                </div>
            </div>

            <div class="grid grid-cols-1 gap-4 rounded-lg border border-border-subtle bg-surface-base p-5 md:grid-cols-2">
                <div>
                    <label class="block text-xs font-medium text-text-secondary">{{ t('quotations.fields.notes') }}</label>
                    <textarea v-model="form.notes" rows="3" class="mt-1 w-full rounded-md border border-border-default bg-surface-base px-3 py-2 text-sm"></textarea>
                </div>
                <div>
                    <label class="block text-xs font-medium text-text-secondary">{{ t('quotations.fields.terms') }}</label>
                    <textarea v-model="form.terms" rows="3" class="mt-1 w-full rounded-md border border-border-default bg-surface-base px-3 py-2 text-sm"></textarea>
                </div>
            </div>

            <div v-if="Object.keys(form.errors).length" class="rounded-md border border-status-danger/40 bg-status-danger-soft p-3 text-sm text-status-danger">
                <div v-for="(msg, key) in form.errors" :key="key">{{ msg }}</div>
            </div>

            <div class="flex justify-end gap-3">
                <Button as="Link" :href="route('quotations.index')" variant="secondary">{{ t('common.cancel') }}</Button>
                <Button type="submit" variant="default" :loading="form.processing" :disabled="form.processing">
                    {{ t('quotations.actions.saveDraft') }}
                </Button>
            </div>
        </form>
    </AppLayout>
</template>
