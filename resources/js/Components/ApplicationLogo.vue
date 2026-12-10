<script setup>
import { usePage } from '@inertiajs/vue3';

const page = usePage();
</script>

<template>
    <div
        v-if="page.props.gravelOffline"
        class="grid h-full w-full place-items-center"
        role="img"
        aria-label="GRAVEL"
    >
        <svg viewBox="0 0 64 64" class="h-full w-full" xmlns="http://www.w3.org/2000/svg" aria-hidden="true">
            <rect x="2" y="2" width="60" height="60" rx="16" fill="#18212b" />
            <path
                d="M47 20.5C43.5 15.8 38.5 13 32 13c-11 0-19 8.2-19 19s8 19 19 19c8.8 0 15.8-5.2 18.2-13.2H32v-9h28v5c0 15.1-11.4 26.2-28 26.2C15.4 60 3 47.7 3 32S15.4 4 32 4c9.7 0 18.1 4.2 23.4 11.1L47 20.5Z"
                fill="#b7e36b"
                transform="translate(4 0) scale(.88)"
            />
            <path d="M33 28h17v8H33z" fill="#18212b" />
        </svg>
    </div>
    <img v-else src="/images/brand/inventoros_icon_transparent_512.png" alt="Inventoros" />
</template>
