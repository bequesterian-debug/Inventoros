<script setup>
import AppLayout from '@/Layouts/AppLayout.vue';
import PageHeader from '@/Components/ui/PageHeader.vue';
import Card from '@/Components/ui/Card.vue';
import Button from '@/Components/ui/Button.vue';
import Badge from '@/Components/ui/Badge.vue';
import { Head, Link } from '@inertiajs/vue3';
import { computed, ref } from 'vue';
import axios from 'axios';
import { CircleCheck, TriangleAlert, Info, RefreshCw, Download, Upload } from '@lucide/vue';

const props = defineProps({
    status: Object,
});

const status = ref(props.status);
const busy = ref('');
const message = ref('');
const error = ref('');
const usbFolder = ref('');

const state = computed(() => status.value?.state ?? {});
const edition = computed(() => status.value?.edition ?? '');
const isOffline = computed(() => edition.value === 'offline');
const installedVersion = computed(() => status.value?.installed_version ?? '');
const availableVersion = computed(() => state.value?.available?.version ?? null);
const prepared = computed(() => state.value?.prepared ?? null);
const logLines = computed(() => status.value?.log ?? []);
const dataLossNotice = computed(() => status.value?.data_loss_notice ?? '');
const operatorCommand = computed(() => {
    const root = status.value?.operator_script ?? '';
    return root === '' ? '' : `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\\${root} -ManifestPath "<manifest.json>" -SignaturePath "<manifest.json.sig>" -PackagePath "<package.zip>"`;
});

const refreshStatus = async () => {
    const response = await axios.get(route('admin.gravel-update.status'));
    if (response.data?.success) {
        status.value = response.data;
    }
};

const runAction = async (name, callback) => {
    busy.value = name;
    message.value = '';
    error.value = '';
    try {
        await callback();
    } catch (e) {
        error.value = e.response?.data?.message || 'The operation failed.';
        if (e.response?.data?.status) {
            status.value = e.response.data.status;
        }
    } finally {
        busy.value = '';
    }
};

const checkForUpdates = () => runAction('check', async () => {
    const response = await axios.post(route('admin.gravel-update.check'));
    if (response.data?.status) {
        status.value = response.data.status;
    }
    if (response.data?.success) {
        message.value = response.data.check?.available?.version
            ? `Version ${response.data.check.available.version} is available and verified.`
            : 'No newer release is available.';
    } else {
        error.value = response.data?.check?.error || 'The update check failed.';
    }
});

const downloadUpdate = () => runAction('download', async () => {
    const response = await axios.post(route('admin.gravel-update.download'), {}, { timeout: 0 });
    if (response.data?.status) {
        status.value = response.data.status;
    }
    message.value = 'The package was downloaded, verified, and prepared. Installation still needs the local operator script.';
});

const importLocal = () => runAction('import', async () => {
    const response = await axios.post(route('admin.gravel-update.import'), { folder: usbFolder.value });
    if (response.data?.status) {
        status.value = response.data.status;
    }
    message.value = 'The local package was verified and prepared. Installation still needs the local operator script.';
});

const phaseLabel = computed(() => {
    const phase = state.value?.phase ?? 'idle';
    return String(phase).replace(/_/g, ' ');
});
</script>

<template>
    <Head title="Updates" />

    <AppLayout>
        <template #header>
            <div class="flex items-center gap-2 text-xs">
                <Link data-crumb-root :href="route('settings.account.index')" class="text-text-tertiary hover:text-text-primary">Workspace</Link>
                <span class="text-text-tertiary">/</span>
                <Link :href="route('settings.index')" class="text-text-tertiary hover:text-text-primary">Settings</Link>
                <span class="text-text-tertiary">/</span>
                <span class="font-medium text-text-primary">Updates</span>
            </div>
        </template>

        <PageHeader
            title="GRAVEL Updates"
            :description="isOffline ? 'Offline Edition updates are imported from a USB or local folder.' : 'Network Edition updates come from the configured signed release feed.'"
        >
            <template #actions>
                <Button v-if="!isOffline" variant="secondary" size="sm" :loading="busy === 'check'" :disabled="!!busy" @click="checkForUpdates">
                    <RefreshCw :size="14" />
                    Check for updates
                </Button>
            </template>
        </PageHeader>

        <div class="mt-6 space-y-4">
            <div v-if="message" class="rounded-lg border border-status-success/20 bg-status-success-soft p-4 text-sm text-status-success">{{ message }}</div>
            <div v-if="error" class="rounded-lg border border-status-danger/20 bg-status-danger-soft p-4 text-sm text-status-danger">{{ error }}</div>

            <Card :padded="false">
                <div class="px-5 pt-5">
                    <h3 class="text-sm font-semibold text-text-primary">Installed version</h3>
                </div>
                <div class="p-5">
                    <div class="flex flex-wrap items-center justify-between gap-4">
                        <div class="flex items-center gap-3">
                            <p class="text-3xl font-bold tabular-nums text-brand">{{ installedVersion }}</p>
                            <Badge :variant="availableVersion ? 'warning' : 'success'" size="md" dot>
                                {{ availableVersion ? 'Update available' : 'No update available' }}
                            </Badge>
                        </div>
                        <span class="text-sm text-text-secondary">Edition: {{ edition }}</span>
                    </div>
                    <p class="mt-2 text-xs text-text-tertiary">Update state: {{ phaseLabel }}</p>
                    <p v-if="availableVersion" class="mt-1 text-sm text-text-secondary">Available version: {{ availableVersion }}</p>
                    <p v-if="state.last_check?.error" class="mt-1 text-sm text-status-warning">{{ state.last_check.error }}</p>
                    <p v-if="!status.configured && !isOffline" class="mt-1 text-sm text-text-tertiary">No release feed or signing key is configured. Updates are disabled.</p>
                </div>
            </Card>

            <Card v-if="!isOffline && availableVersion" :padded="false">
                <div class="px-5 pt-5">
                    <h3 class="text-sm font-semibold text-text-primary">Available release {{ availableVersion }}</h3>
                </div>
                <div class="p-5 space-y-3">
                    <p v-if="state.available?.release_notes" class="whitespace-pre-wrap rounded-lg border border-border-subtle bg-surface-canvas p-4 text-sm text-text-secondary">{{ state.available.release_notes }}</p>
                    <Button variant="default" :loading="busy === 'download'" :disabled="!!busy" @click="downloadUpdate">
                        <Download :size="14" />
                        Download and verify
                    </Button>
                    <p class="text-xs text-text-tertiary">Downloading only prepares and verifies the package. It does not install it.</p>
                </div>
            </Card>

            <Card v-if="isOffline" :padded="false">
                <div class="px-5 pt-5">
                    <h3 class="text-sm font-semibold text-text-primary">Import from USB or local folder</h3>
                    <p class="mt-0.5 text-xs text-text-secondary">The folder must contain manifest.json, manifest.json.sig, and the signed package file.</p>
                </div>
                <div class="p-5 space-y-3">
                    <input v-model="usbFolder" type="text" class="w-full rounded-md border border-border-subtle bg-surface-raised px-3 py-2 text-sm text-text-primary" placeholder="E:\GRAVEL-Update" />
                    <Button variant="default" :loading="busy === 'import'" :disabled="!!busy || usbFolder.trim() === ''" @click="importLocal">
                        <Upload :size="14" />
                        Verify package
                    </Button>
                </div>
            </Card>

            <Card v-if="prepared" :padded="false">
                <div class="px-5 pt-5">
                    <h3 class="text-sm font-semibold text-text-primary">Prepared package</h3>
                </div>
                <div class="p-5 space-y-2 text-sm text-text-secondary">
                    <div class="flex items-center gap-2 text-status-success"><CircleCheck :size="16" /> Verified for version {{ prepared.version }} ({{ prepared.edition }})</div>
                    <p class="break-all font-mono text-xs">{{ prepared.package_path }}</p>
                    <p class="text-xs">SHA-256: {{ prepared.sha256 }}</p>
                    <div class="rounded-lg border border-status-warning/30 bg-status-warning-soft p-4 text-sm text-status-warning">
                        <div class="flex items-start gap-2">
                            <TriangleAlert :size="16" class="mt-0.5 shrink-0" />
                            <div>
                                <p class="font-semibold">Installation is done by a local operator.</p>
                                <p class="mt-1">The web screen never installs an update silently. On the shop computer, an authorized local operator must run Apply-GravelUpdate.ps1 and confirm with the typed word APPLY.</p>
                                <p class="mt-1">The script stops GRAVEL, takes and verifies a backup, applies the update, runs migrations, checks health, and rolls back on failure.</p>
                            </div>
                        </div>
                    </div>
                    <p class="text-xs text-text-tertiary">Operator script: {{ status.operator_script }}</p>
                </div>
            </Card>

            <Card v-if="state.error || state.recovery || state.phase === 'interrupted'" :padded="false">
                <div class="px-5 pt-5">
                    <h3 class="text-sm font-semibold text-text-primary">Recovery</h3>
                </div>
                <div class="p-5 space-y-2 text-sm text-text-secondary">
                    <p v-if="state.error" class="text-status-danger">{{ state.error }}</p>
                    <p v-if="state.recovery">{{ state.recovery }}</p>
                    <p class="rounded-lg border border-status-warning/30 bg-status-warning-soft p-3 text-status-warning">{{ dataLossNotice }}</p>
                </div>
            </Card>

            <Card :padded="false">
                <div class="px-5 pt-5">
                    <h3 class="text-sm font-semibold text-text-primary">Update log</h3>
                </div>
                <div class="p-5">
                    <div v-if="logLines.length" class="max-h-72 space-y-1 overflow-y-auto rounded-lg border border-border-subtle bg-surface-canvas p-3 font-mono text-xs text-text-secondary">
                        <div v-for="(line, index) in logLines" :key="index">{{ line }}</div>
                    </div>
                    <p v-else class="text-sm text-text-tertiary">No update activity yet.</p>
                    <div class="mt-3 flex items-start gap-2 text-xs text-text-tertiary">
                        <Info :size="14" class="mt-0.5 shrink-0" />
                        <span>Activity is stored under DataRoot\Updates\update.log. The application files, .env, APP_KEY, and user data are not changed by checks or downloads.</span>
                    </div>
                </div>
            </Card>
        </div>
    </AppLayout>
</template>
