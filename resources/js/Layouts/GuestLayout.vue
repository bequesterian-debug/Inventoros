<script setup>
import ApplicationLogo from '@/Components/ApplicationLogo.vue';
import LegalFooter from '@/Components/LegalFooter.vue';
import { Link } from '@inertiajs/vue3';
</script>

<template>
    <div
        class="flex min-h-screen flex-col items-center bg-surface-canvas px-4 py-6 sm:justify-center sm:py-4"
    >
        <div class="shrink-0">
            <Link href="/" class="inline-flex h-20 w-20 items-center justify-center sm:h-[104px] sm:w-[104px]">
                <ApplicationLogo class="h-full w-full" />
            </Link>
        </div>

        <div
            class="mt-4 w-full overflow-hidden border border-border-subtle bg-surface-base px-6 py-4 shadow-sm sm:max-w-md sm:rounded-lg"
        >
            <slot />
        </div>

        <LegalFooter class="mt-4 w-full px-6 flex justify-center sm:max-w-md" />
    </div>
</template>
