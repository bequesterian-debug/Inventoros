<script setup>
import { useI18n } from 'vue-i18n';
const { t } = useI18n();
const props = defineProps({
    modelValue: { type: Array, default: () => [] },
    currencySymbol: { type: String, default: 'KES' },
});
const emit = defineEmits(['update:modelValue']);

const update = (index, key, value) => {
    const rows = props.modelValue.map((row, i) => i === index ? { ...row, [key]: value } : { ...row });
    emit('update:modelValue', rows);
};
const addUnit = () => {
    emit('update:modelValue', [...props.modelValue, {
        name: '', abbreviation: '', conversion_factor: '1.000',
        price: '', wholesale_price: '', is_base: false, is_active: true,
    }]);
};
const removeUnit = (index) => {
    if (props.modelValue[index]?.is_base) return;
    emit('update:modelValue', props.modelValue.filter((_, i) => i !== index));
};
</script>

<template>
    <div class="space-y-4">
        <div class="rounded-lg border border-status-info/20 bg-status-info-soft p-3 text-sm text-status-info">
            {{ t('productUnits.help') }}
        </div>
        <div v-for="(unit, index) in modelValue" :key="unit.id || index" class="rounded-lg border border-border-subtle p-4">
            <div class="mb-3 flex items-center justify-between gap-3">
                <div class="flex items-center gap-2">
                    <span class="text-sm font-medium text-text-primary">{{ unit.is_base ? t('productUnits.base') : t('productUnits.alternate') }}</span>
                    <span v-if="unit.is_base" class="rounded bg-surface-subtle px-2 py-0.5 text-xs text-text-secondary">{{ t('productUnits.storedIn') }}</span>
                </div>
                <button v-if="!unit.is_base" type="button" class="text-xs text-status-danger hover:underline" @click="removeUnit(index)">{{ t('productUnits.remove') }}</button>
            </div>
            <div class="grid grid-cols-1 gap-3 sm:grid-cols-2 xl:grid-cols-5">
                <label class="text-xs text-text-secondary">
                    {{ t('productUnits.name') }}
                    <input :value="unit.name" required maxlength="80" class="mt-1 h-9 w-full rounded-md border border-border-subtle bg-surface-canvas px-3 text-sm text-text-primary" placeholder="{{ t('productUnits.namePlaceholder') }}" @input="update(index, 'name', $event.target.value)" />
                </label>
                <label class="text-xs text-text-secondary">
                    {{ t('productUnits.abbreviation') }}
                    <input :value="unit.abbreviation" maxlength="24" class="mt-1 h-9 w-full rounded-md border border-border-subtle bg-surface-canvas px-3 text-sm text-text-primary" placeholder="{{ t('productUnits.abbreviationPlaceholder') }}" @input="update(index, 'abbreviation', $event.target.value)" />
                </label>
                <label class="text-xs text-text-secondary">
                    {{ t('productUnits.factor') }}
                    <input :value="unit.conversion_factor" :disabled="unit.is_base" type="number" min="0.001" step="0.001" required class="mt-1 h-9 w-full rounded-md border border-border-subtle bg-surface-canvas px-3 text-sm text-text-primary disabled:opacity-60" @input="update(index, 'conversion_factor', $event.target.value)" />
                </label>
                <label class="text-xs text-text-secondary">
                    {{ t('productUnits.price') }} ({{ currencySymbol }})
                    <input :value="unit.price" type="number" min="0" step="0.01" class="mt-1 h-9 w-full rounded-md border border-border-subtle bg-surface-canvas px-3 text-sm text-text-primary" placeholder="{{ t('productUnits.pricePlaceholder') }}" @input="update(index, 'price', $event.target.value)" />
                </label>
                <label class="text-xs text-text-secondary">
                    {{ t('productUnits.wholesalePrice') }} ({{ currencySymbol }})
                    <input :value="unit.wholesale_price" type="number" min="0" step="0.01" class="mt-1 h-9 w-full rounded-md border border-border-subtle bg-surface-canvas px-3 text-sm text-text-primary" placeholder="{{ t('productUnits.wholesalePlaceholder') }}" @input="update(index, 'wholesale_price', $event.target.value)" />
                </label>
            </div>
        </div>
        <button type="button" class="inline-flex items-center rounded-md border border-border-subtle px-3 py-2 text-sm font-medium text-text-primary hover:bg-surface-subtle" @click="addUnit">{{ t('productUnits.add') }}</button>
    </div>
</template>
