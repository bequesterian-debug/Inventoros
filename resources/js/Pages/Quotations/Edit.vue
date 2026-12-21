<script setup>
import AppLayout from '@/Layouts/AppLayout.vue';
import PageHeader from '@/Components/ui/PageHeader.vue';
import Button from '@/Components/ui/Button.vue';
import { Head, useForm } from '@inertiajs/vue3';
import { useI18n } from 'vue-i18n';

const { t } = useI18n();
const props = defineProps({
    quotation: Object,
    products: { type: Array, default: () => [] },
    customers: { type: Array, default: () => [] },
    currency: { type: String, default: 'KES' },
});

const form = useForm({
    customer_id: props.quotation.customer_id || '',
    customer_name: props.quotation.customer_name || '',
    customer_email: props.quotation.customer_email || '',
    customer_phone: props.quotation.customer_phone || '',
    customer_address: props.quotation.customer_address || '',
    customer_tax_id: props.quotation.customer_tax_id || '',
    pricing_mode: props.quotation.pricing_mode || 'retail',
    issue_date: String(props.quotation.issue_date || '').slice(0, 10),
    valid_until: props.quotation.valid_until ? String(props.quotation.valid_until).slice(0, 10) : '',
    discount_type: props.quotation.discount_type || 'fixed',
    discount_value: props.quotation.discount_value || '',
    notes: props.quotation.notes || '',
    terms: props.quotation.terms || '',
    items: (props.quotation.items || []).map((item) => ({
        is_custom: !!item.is_custom,
        product_id: item.product_id || '',
        product_unit_id: item.product_unit_id || '',
        description: item.description || '',
        unit_name: item.unit_name || 'Unit',
        quantity: item.quantity,
        unit_price: item.unit_price,
        discount_type: item.discount_type || 'fixed',
        discount_value: item.discount_value || '',
        tax_rate: item.tax_rate || '',
    })),
});

const unitsFor = (item) => {
    const p = props.products.find((row) => String(row.id) === String(item.product_id));
    return p?.units || [];
};

const addItem = (isCustom) => {
    form.items.push({
        is_custom: isCustom,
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
};

const submit = () => form.patch(route('quotations.update', props.quotation.id));
</script>

<template>
    <AppLayout>
        <Head :title="`${t('quotations.actions.edit')} ${quotation.quotation_number}`" />
        <PageHeader :title="`${t('quotations.actions.edit')} ${quotation.quotation_number}`" />

        <form class="mt-6 space-y-6" @submit.prevent="submit">
            <div class="grid grid-cols-1 gap-4 rounded-lg border border-border-subtle bg-surface-base p-5 md:grid-cols-3">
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
                    <label class="block text-xs font-medium text-text-secondary">{{ t('quotations.fields.validUntil') }}</label>
                    <input v-model="form.valid_until" type="date" class="mt-1 w-full rounded-md border border-border-default bg-surface-base px-3 py-2 text-sm" />
                </div>
            </div>

            <div class="rounded-lg border border-border-subtle bg-surface-base p-5">
                <div class="mb-3 flex items-center justify-between">
                    <h3 class="text-sm font-semibold text-text-primary">{{ t('quotations.fields.items') }}</h3>
                    <div class="flex gap-2">
                        <Button type="button" variant="secondary" @click="addItem(false)">{{ t('quotations.actions.addCatalogItem') }}</Button>
                        <Button type="button" variant="secondary" @click="addItem(true)">{{ t('quotations.actions.addCustomItem') }}</Button>
                    </div>
                </div>
                <div class="space-y-3">
                    <div v-for="(item, idx) in form.items" :key="idx" class="grid grid-cols-1 gap-2 rounded-md border border-border-subtle p-3 md:grid-cols-12">
                        <div class="md:col-span-4">
                            <select v-if="!item.is_custom" v-model="item.product_id" class="w-full rounded-md border border-border-default bg-surface-base px-2 py-1.5 text-sm">
                                <option value="">{{ t('quotations.fields.selectProduct') }}</option>
                                <option v-for="p in products" :key="p.id" :value="p.id">{{ p.name }} ({{ p.sku }})</option>
                            </select>
                            <input v-else v-model="item.description" type="text" class="w-full rounded-md border border-border-default bg-surface-base px-2 py-1.5 text-sm" />
                        </div>
                        <div class="md:col-span-2">
                            <select v-if="!item.is_custom && unitsFor(item).length" v-model="item.product_unit_id" class="w-full rounded-md border border-border-default bg-surface-base px-2 py-1.5 text-sm">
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
            </div>

            <div class="flex justify-end gap-3">
                <Button as="Link" :href="route('quotations.show', quotation.id)" variant="secondary">{{ t('common.cancel') }}</Button>
                <Button type="submit" variant="default" :loading="form.processing" :disabled="form.processing">{{ t('common.saveChanges') }}</Button>
            </div>
        </form>
    </AppLayout>
</template>
