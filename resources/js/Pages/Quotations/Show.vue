<script setup>
import AppLayout from '@/Layouts/AppLayout.vue';
import PageHeader from '@/Components/ui/PageHeader.vue';
import Button from '@/Components/ui/Button.vue';
import Badge from '@/Components/ui/Badge.vue';
import TableViewport from '@/Components/ui/TableViewport.vue';
import { Head, Link, router } from '@inertiajs/vue3';
import { useI18n } from 'vue-i18n';

const { t } = useI18n();
const props = defineProps({
    quotation: Object,
    can: { type: Object, default: () => ({}) },
});

const postAction = (name) => router.post(route(name, props.quotation.id), {}, { preserveScroll: true });
const remove = () => router.delete(route('quotations.destroy', props.quotation.id));
</script>

<template>
    <AppLayout>
        <Head :title="quotation.quotation_number" />
        <PageHeader
            :title="quotation.quotation_number"
            :description="`${t('quotations.fields.progress')}: ${quotation.overall_progress_label}`"
        >
            <template #actions>
                <a :href="route('quotations.pdf.preview', quotation.id)" target="_blank" rel="noopener" class="inline-flex items-center rounded-md border border-border-default px-3 py-2 text-sm text-text-primary hover:bg-surface-subtle">
                    {{ t('quotations.actions.previewPdf') }}
                </a>
                <a :href="route('quotations.pdf.download', quotation.id)" class="inline-flex items-center rounded-md border border-border-default px-3 py-2 text-sm text-text-primary hover:bg-surface-subtle">
                    {{ t('quotations.actions.downloadPdf') }}
                </a>
                <Button v-if="can.edit && quotation.status === 'draft'" as="Link" :href="route('quotations.edit', quotation.id)" variant="secondary">
                    {{ t('quotations.actions.edit') }}
                </Button>
                <Button v-if="can.edit && ['draft', 'issued'].includes(quotation.status)" variant="secondary" @click="postAction('quotations.issue')">
                    {{ quotation.status === 'issued' ? t('quotations.actions.reissue') : t('quotations.actions.issue') }}
                </Button>
                <Button v-if="can.create" variant="secondary" @click="postAction('quotations.duplicate')">
                    {{ t('quotations.actions.duplicate') }}
                </Button>
                <Button
                    v-if="can.convert && ['draft', 'issued', 'accepted'].includes(quotation.status)"
                    variant="default"
                    @click="postAction('quotations.convert')"
                >
                    {{ t('quotations.actions.convertToOrder') }}
                </Button>
            </template>
        </PageHeader>

        <div class="mt-4 grid grid-cols-1 gap-4 md:grid-cols-3">
            <div class="rounded-lg border border-border-subtle bg-surface-base p-4">
                <div class="text-xs uppercase text-text-tertiary">{{ t('quotations.fields.customer') }}</div>
                <div class="mt-1 font-semibold">{{ quotation.customer_name || t('quotations.walkInCustomer') }}</div>
                <div v-if="quotation.customer_phone" class="text-sm text-text-secondary">{{ quotation.customer_phone }}</div>
                <div v-if="quotation.customer_email" class="text-sm text-text-secondary">{{ quotation.customer_email }}</div>
            </div>
            <div class="rounded-lg border border-border-subtle bg-surface-base p-4">
                <div class="text-xs uppercase text-text-tertiary">{{ t('quotations.fields.status') }}</div>
                <div class="mt-1 flex items-center gap-2">
                    <Badge variant="neutral">{{ quotation.status }}</Badge>
                    <Badge variant="info">{{ quotation.overall_progress_label }}</Badge>
                </div>
                <div class="mt-2 text-xs text-text-secondary">
                    {{ t('quotations.fields.issueDate') }}: {{ String(quotation.issue_date || '').slice(0, 10) }}
                    <span v-if="quotation.valid_until"> · {{ t('quotations.fields.validUntil') }}: {{ String(quotation.valid_until).slice(0, 10) }}</span>
                </div>
            </div>
            <div class="rounded-lg border border-border-subtle bg-surface-base p-4">
                <div class="text-xs uppercase text-text-tertiary">{{ t('quotations.fields.linkedOrder') }}</div>
                <div v-if="quotation.converted_order" class="mt-1">
                    <Link v-if="can.viewOrders" :href="route('orders.show', quotation.converted_order.id)" class="font-semibold text-brand hover:underline">
                        {{ quotation.converted_order.order_number }}
                    </Link>
                    <span v-else class="font-semibold">{{ quotation.converted_order.order_number }}</span>
                    <div class="text-xs text-text-secondary">
                        {{ t('quotations.fields.orderLabel') }}: {{ quotation.converted_order.order_number }} · {{ t('quotations.fields.paymentLabel') }}: {{ quotation.converted_order.payment_status }}
                    </div>
                </div>
                <div v-else class="mt-1 text-sm text-text-tertiary">{{ t('quotations.noLinkedOrder') }}</div>
            </div>
        </div>

        <div v-if="quotation.has_unmapped_custom_items && !quotation.converted_order" class="mt-4 rounded-md border border-status-warning/40 bg-status-warning-soft p-3 text-sm text-text-primary">
            {{ t('quotations.customItemsConvertWarning') }}
        </div>

        <TableViewport class="mt-4 overflow-x-auto">
            <table class="min-w-full divide-y divide-border-subtle text-sm">
                <thead class="bg-surface-subtle text-xs uppercase text-text-tertiary">
                    <tr>
                        <th class="px-4 py-3 text-start">{{ t('quotations.fields.description') }}</th>
                        <th class="px-4 py-3 text-start">{{ t('quotations.fields.unit') }}</th>
                        <th class="px-4 py-3 text-end">{{ t('quotations.fields.quantity') }}</th>
                        <th class="px-4 py-3 text-end">{{ t('quotations.fields.unitPrice') }}</th>
                        <th class="px-4 py-3 text-end">{{ t('quotations.fields.total') }}</th>
                    </tr>
                </thead>
                <tbody class="divide-y divide-border-subtle bg-surface-base">
                    <tr v-for="item in quotation.items" :key="item.id">
                        <td class="px-4 py-3">
                            <div class="font-medium">{{ item.description }}</div>
                            <div class="text-xs text-text-tertiary">
                                <span v-if="item.sku">SKU: {{ item.sku }}</span>
                                <span v-if="item.is_custom"> · {{ t('quotations.fields.customTag') }}</span>
                            </div>
                        </td>
                        <td class="px-4 py-3">{{ item.unit_abbreviation || item.unit_name || t('quotations.fields.defaultUnit') }}</td>
                        <td class="px-4 py-3 text-end">{{ item.quantity }}</td>
                        <td class="px-4 py-3 text-end">{{ quotation.currency }} {{ Number(item.unit_price).toFixed(2) }}</td>
                        <td class="px-4 py-3 text-end font-semibold">{{ quotation.currency }} {{ Number(item.total).toFixed(2) }}</td>
                    </tr>
                </tbody>
            </table>
        </TableViewport>

        <div class="mt-4 flex flex-wrap items-center justify-between gap-4">
            <div class="flex gap-2">
                <Button v-if="can.edit && !['converted', 'rejected', 'cancelled', 'expired'].includes(quotation.status)" variant="secondary" @click="postAction('quotations.reject')">
                    {{ t('quotations.actions.reject') }}
                </Button>
                <Button v-if="can.edit && !['converted', 'rejected', 'cancelled', 'expired'].includes(quotation.status)" variant="secondary" @click="postAction('quotations.cancel')">
                    {{ t('quotations.actions.cancel') }}
                </Button>
                <Button v-if="can.delete && quotation.status !== 'converted'" variant="secondary" @click="remove">
                    {{ t('common.delete') }}
                </Button>
            </div>
            <div class="rounded-lg border border-border-subtle bg-surface-base px-5 py-3 text-end text-sm">
                <div>{{ t('quotations.fields.subtotal') }}: {{ quotation.currency }} {{ Number(quotation.subtotal).toFixed(2) }}</div>
                <div v-if="Number(quotation.discount_amount) > 0">{{ t('quotations.fields.discount') }}: -{{ quotation.currency }} {{ Number(quotation.discount_amount).toFixed(2) }}</div>
                <div v-if="Number(quotation.tax) > 0">{{ t('quotations.fields.tax') }}: {{ quotation.currency }} {{ Number(quotation.tax).toFixed(2) }}</div>
                <div class="mt-1 text-base font-bold">{{ t('quotations.fields.total') }}: {{ quotation.currency }} {{ Number(quotation.total).toFixed(2) }}</div>
            </div>
        </div>
    </AppLayout>
</template>
