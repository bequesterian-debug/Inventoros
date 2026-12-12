<script setup>
import { usePage } from '@inertiajs/vue3';

const page = usePage();
</script>

<template>
    <img
        v-if="page.props.gravelOffline"
        src="/images/brand/gravel.svg"
        alt="GRAVEL"
        class="h-full w-full object-contain"
    />
    <img v-else src="/images/brand/inventoros_icon_transparent_512.png" alt="Inventoros" />
</template>
