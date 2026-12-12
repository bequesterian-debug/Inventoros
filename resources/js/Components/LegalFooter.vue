<script setup>
import { computed } from 'vue';
import { usePage } from '@inertiajs/vue3';

defineProps({ singleLine: { type: Boolean, default: false } });
const year = new Date().getFullYear();
const page = usePage();
const isGravel = computed(() => page.props.gravelOffline === true);
</script>

<template>
    <footer class="text-xs text-text-tertiary" :class="{ 'min-w-0 max-w-full shrink-0 overflow-x-auto overscroll-x-contain ds-scroll ds-focus-ring': singleLine }" :tabindex="singleLine ? 0 : undefined">
        <p class="flex items-center gap-x-2 gap-y-1" :class="singleLine ? 'w-max min-w-full flex-nowrap whitespace-nowrap' : 'flex-wrap'">
            <img :src="isGravel ? '/images/brand/gravel.svg' : '/images/brand/inventoros_icon_transparent_512.png'" alt="" class="h-5 w-5" />
            <span>&copy; {{ year }} {{ isGravel ? 'GRAVEL' : 'Inventoros' }}</span>
            <template v-if="isGravel">
                <span aria-hidden="true">&middot;</span>
                <span>GNU AGPL v3</span>
            </template>
            <template v-else>
                <span aria-hidden="true">&middot;</span>
                <a href="https://inventoros.com" target="_blank" rel="noopener noreferrer" class="hover:text-text-secondary">inventoros.com</a>
                <span aria-hidden="true">&middot;</span>
                <i18n-t keypath="legal.licensedUnder" tag="span">
                    <template #license>
                        <a href="https://www.gnu.org/licenses/agpl-3.0.html" target="_blank" rel="noopener noreferrer" class="underline hover:text-text-secondary">GNU AGPL v3</a>
                    </template>
                </i18n-t>
                <span aria-hidden="true">&middot;</span>
                <a href="https://github.com/Inventoros/Inventoros" target="_blank" rel="noopener noreferrer" class="hover:text-text-secondary">{{ $t('legal.sourceCode') }}</a>
            </template>
        </p>
    </footer>
</template>
