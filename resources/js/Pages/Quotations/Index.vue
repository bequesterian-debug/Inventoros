<script setup>
import AppLayout from '@/Layouts/AppLayout.vue';
import PageHeader from '@/Components/ui/PageHeader.vue';
import Button from '@/Components/ui/Button.vue';
import Badge from '@/Components/ui/Badge.vue';
import TableViewport from '@/Components/ui/TableViewport.vue';
import { Head, Link, router } from '@inertiajs/vue3';
import { ref } from 'vue';
import { useI18n } from 'vue-i18n';

const { t } = useI18n();
const props = defineProps({
    quotations: Object,
    filters: { type: Object, default: () => ({ search: '', status: '' }) },
    statuses: { type: Array, default: () => [] },
    can: { type: Object, default: () => ({}) },
});

const search = ref(props.filters.search || '');
const status = ref(props.filters.status || '');

const applyFilters = () => {
    router.get(route('quotations.index'), {
        search: search.value || undefined,
        status: status.value || undefined,
    }, { preserveState: true, replace: true });
};

const progressVariant = (progress) => {
    if (progress === 'completed_paid') return 'success';
    if (progress === 'paid_awaiting_fulfilment' || progress === 'partially_paid') return 'info';
    if (progress === 'order_cancelled' || progress === 'quotation_cancelled' || progress === 'quotation_rejected' || progress === 'quotation_expired') return 'danger';
    return 'neutral';
};
</script>

<template>
    <AppLayout>
        <Head :title="t('quotations.title')" />
        <PageHeader :title="t('quotations.title')" :description="t('quotations.subtitle')">
            <template #actions>
                <Button v-if="can.create" as="Link" :href="route('quotations.create')" variant="default">
                    {{ t('quotations.actions.new') }}
                </Button>
            </template>
        </PageHeader>

        <div class="mt-4 flex flex-wrap items-center gap-3">
            <input
                v-model="search"
                type="text"
                :placeholder="t('quotations.searchPlaceholder')"
                class="w-full rounded-md border border-border-default bg-surface-base px-3 py-2 text-sm text-text-primary sm:w-72"
                @keyup.enter="applyFilters"
            />
            <select
                v-model="status"
                class="rounded-md border border-border-default bg-surface-base px-3 py-2 text-sm text-text-primary"
                @change="applyFilters"
            >
                <option value="">{{ t('quotations.filters.allStatuses') }}</option>
                <option v-for="s in statuses" :key="s.value" :value="s.value">{{ s.label }}</option>
            </select>
            <Button variant="secondary" @click="applyFilters">{{ t('quotations.actions.filter') }}</Button>
        </div>

        <TableViewport class="mt-4 overflow-x-auto">
            <table class="min-w-full divide-y divide-border-subtle text-sm">
                <thead class="bg-surface-subtle text-xs uppercase text-text-tertiary">
                    <tr>
                        <th class="px-4 py-3 text-start">{{ t('quotations.fields.number') }}</th>
                        <th class="px-4 py-3 text-start">{{ t('quotations.fields.customer') }}</th>
                        <th class="px-4 py-3 text-start">{{ t('quotations.fields.issueDate') }}</th>
                        <th class="px-4 py-3 text-start">{{ t('quotations.fields.validUntil') }}</th>
                        <th class="px-4 py-3 text-start">{{ t('quotations.fields.status') }}</th>
                        <th class="px-4 py-3 text-start">{{ t('quotations.fields.progress') }}</th>
                        <th class="px-4 py-3 text-start">{{ t('quotations.fields.linkedOrder') }}</th>
                        <th class="px-4 py-3 text-end">{{ t('quotations.fields.total') }}</th>
                    </tr>
                </thead>
                <tbody class="divide-y divide-border-subtle bg-surface-base">
                    <tr v-if="!quotations.data?.length">
                        <td colspan="8" class="px-4 py-8 text-center text-text-tertiary">
                            {{ t('quotations.empty') }}
                        </td>
                    </tr>
                    <tr v-for="q in quotations.data" :key="q.id" class="hover:bg-surface-subtle/50">
                        <td class="px-4 py-3 font-medium">
                            <Link :href="route('quotations.show', q.id)" class="text-brand hover:underline">
                                {{ q.quotation_number }}
                            </Link>
                            <div v-if="q.legacy_reference" class="text-xs text-text-tertiary">{{ q.legacy_reference }}</div>
                        </td>
                        <td class="px-4 py-3 text-text-primary">{{ q.customer_name || t('quotations.walkInCustomer') }}</td>
                        <td class="px-4 py-3 text-text-secondary">{{ String(q.issue_date || '').slice(0, 10) }}</td>
                        <td class="px-4 py-3 text-text-secondary">{{ q.valid_until ? String(q.valid_until).slice(0, 10) : '-' }}</td>
                        <td class="px-4 py-3"><Badge variant="neutral">{{ q.status }}</Badge></td>
                        <td class="px-4 py-3"><Badge :variant="progressVariant(q.overall_progress)">{{ q.overall_progress_label }}</Badge></td>
                        <td class="px-4 py-3">
                            <Link v-if="q.converted_order" :href="route('orders.show', q.converted_order.id)" class="text-brand hover:underline">
                                {{ q.converted_order.order_number }}
                            </Link>
                            <span v-else class="text-text-tertiary">-</span>
                        </td>
                        <td class="px-4 py-3 text-end font-semibold">{{ q.currency }} {{ Number(q.total).toFixed(2) }}</td>
                    </tr>
                </tbody>
            </table>
        </TableViewport>
    </AppLayout>
</template>
