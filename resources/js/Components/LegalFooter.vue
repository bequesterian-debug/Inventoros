<script setup>
defineProps({ singleLine: { type: Boolean, default: false } });
const year = new Date().getFullYear();
</script>

<template>
    <footer class="text-xs text-text-tertiary" :class="{ 'min-w-0 max-w-full shrink-0 overflow-x-auto overscroll-x-contain ds-scroll ds-focus-ring': singleLine }" :tabindex="singleLine ? 0 : undefined">
        <p class="flex items-center gap-x-2 gap-y-1" :class="singleLine ? 'w-max min-w-full flex-nowrap whitespace-nowrap' : 'flex-wrap'">
            <img src="/images/brand/gravel-icon.png" alt="GRAVEL" class="h-5 w-5 rounded object-contain" />
            <span>&copy; {{ year }} GRAVEL</span>
            <span aria-hidden="true">&middot;</span>
            <a href="https://www.gnu.org/licenses/agpl-3.0.html" target="_blank" rel="noopener" class="hover:underline">GNU AGPL v3</a>
        </p>
    </footer>
</template>
