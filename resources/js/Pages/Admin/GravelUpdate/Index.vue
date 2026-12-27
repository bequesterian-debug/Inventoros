<script setup>
import AppLayout from '@/Layouts/AppLayout.vue';
import PageHeader from '@/Components/ui/PageHeader.vue';
import Card from '@/Components/ui/Card.vue';
import Button from '@/Components/ui/Button.vue';
import Badge from '@/Components/ui/Badge.vue';
import { Head, Link } from '@inertiajs/vue3';
import { computed, ref } from 'vue';
import { useI18n } from 'vue-i18n';
import axios from 'axios';
import { CircleCheck, TriangleAlert, Info, RefreshCw, Download, Upload } from '@lucide/vue';

const props = defineProps({
    status: Object,
});

const { t } = useI18n();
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
        error.value = e.response?.data?.message || t('gravelUpdate.operationFailed');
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
            ? t('gravelUpdate.versionAvailable', { version: response.data.check.available.version })
            : t('gravelUpdate.noNewerRelease');
    } else {
        error.value = response.data?.check?.error || t('gravelUpdate.checkFailed');
    }
});

const downloadUpdate = () => runAction('download', async () => {
    const response = await axios.post(route('admin.gravel-update.download'), {}, { timeout: 0 });
    if (response.data?.status) {
        status.value = response.data.status;
    }
    message.value = t('gravelUpdate.downloadPrepared');
});

const importLocal = () => runAction('import', async () => {
    const response = await axios.post(route('admin.gravel-update.import'), { folder: usbFolder.value });
    if (response.data?.status) {
        status.value = response.data.status;
    }
    message.value = t('gravelUpdate.localPrepared');
});

const phaseLabel = computed(() => {
    const phase = state.value?.phase ?? 'idle';
    return String(phase).replace(/_/g, ' ');
});
</script>

<template>
    <Head :title="t('gravelUpdate.title')" />

    <AppLayout>
        <template #header>
            <div class="flex items-center gap-2 text-xs">
                <Link data-crumb-root :href="route('settings.account.index')" class="text-text-tertiary hover:text-text-primary">{{ t('gravelUpdate.workspace') }}</Link>
                <span class="text-text-tertiary">/</span>
                <Link :href="route('settings.index')" class="text-text-tertiary hover:text-text-primary">{{ t('gravelUpdate.settings') }}</Link>
                <span class="text-text-tertiary">/</span>
                <span class="font-medium text-text-primary">{{ t('gravelUpdate.title') }}</span>
            </div>
        </template>

        <PageHeader
            :title="t('gravelUpdate.pageTitle')"
            :description="isOffline ? t('gravelUpdate.descriptionOffline') : t('gravelUpdate.descriptionNetwork')"
        >
            <template #actions>
                <Button v-if="!isOffline" variant="secondary" size="sm" :loading="busy === 'check'" :disabled="!!busy" @click="checkForUpdates">
                    <RefreshCw :size="14" />
                    {{ t('gravelUpdate.checkForUpdates') }}
                </Button>
            </template>
        </PageHeader>

        <div class="mt-6 space-y-4">
            <div v-if="message" class="rounded-lg border border-status-success/20 bg-status-success-soft p-4 text-sm text-status-success">{{ message }}</div>
            <div v-if="error" class="rounded-lg border border-status-danger/20 bg-status-danger-soft p-4 text-sm text-status-danger">{{ error }}</div>

            <Card :padded="false">
                <div class="px-5 pt-5">
                    <h3 class="text-sm font-semibold text-text-primary">{{ t('gravelUpdate.installedVersion') }}</h3>
                </div>
                <div class="p-5">
                    <div class="flex flex-wrap items-center justify-between gap-4">
                        <div class="flex items-center gap-3">
                            <p class="text-3xl font-bold tabular-nums text-brand">{{ installedVersion }}</p>
                            <Badge :variant="availableVersion ? 'warning' : 'success'" size="md" dot>
                                {{ availableVersion ? t('gravelUpdate.updateAvailable') : t('gravelUpdate.noUpdateAvailable') }}
                            </Badge>
                        </div>
                        <span class="text-sm text-text-secondary">{{ t('gravelUpdate.edition', { edition }) }}</span>
                    </div>
                    <p class="mt-2 text-xs text-text-tertiary">{{ t('gravelUpdate.updateState', { phase: phaseLabel }) }}</p>
                    <p v-if="availableVersion" class="mt-1 text-sm text-text-secondary">{{ t('gravelUpdate.availableVersion', { version: availableVersion }) }}</p>
                    <p v-if="state.last_check?.error" class="mt-1 text-sm text-status-warning">{{ state.last_check.error }}</p>
                    <p v-if="!status.configured && !isOffline" class="mt-1 text-sm text-text-tertiary">{{ t('gravelUpdate.updatesDisabled') }}</p>
                </div>
            </Card>

            <Card v-if="!isOffline && availableVersion" :padded="false">
                <div class="px-5 pt-5">
                    <h3 class="text-sm font-semibold text-text-primary">{{ t('gravelUpdate.availableRelease', { version: availableVersion }) }}</h3>
                </div>
                <div class="p-5 space-y-3">
                    <p v-if="state.available?.release_notes" class="whitespace-pre-wrap rounded-lg border border-border-subtle bg-surface-canvas p-4 text-sm text-text-secondary">{{ state.available.release_notes }}</p>
                    <Button variant="default" :loading="busy === 'download'" :disabled="!!busy" @click="downloadUpdate">
                        <Download :size="14" />
                        {{ t('gravelUpdate.downloadAndVerify') }}
                    </Button>
                    <p class="text-xs text-text-tertiary">{{ t('gravelUpdate.downloadOnlyHint') }}</p>
                </div>
            </Card>

            <Card v-if="isOffline" :padded="false">
                <div class="px-5 pt-5">
                    <h3 class="text-sm font-semibold text-text-primary">{{ t('gravelUpdate.importTitle') }}</h3>
                    <p class="mt-0.5 text-xs text-text-secondary">{{ t('gravelUpdate.importHint') }}</p>
                </div>
                <div class="p-5 space-y-3">
                    <input v-model="usbFolder" type="text" class="w-full rounded-md border border-border-subtle bg-surface-raised px-3 py-2 text-sm text-text-primary" :placeholder="t('gravelUpdate.folderPlaceholder')" />
                    <Button variant="default" :loading="busy === 'import'" :disabled="!!busy || usbFolder.trim() === ''" @click="importLocal">
                        <Upload :size="14" />
                        {{ t('gravelUpdate.verifyPackage') }}
                    </Button>
                </div>
            </Card>

            <Card v-if="prepared" :padded="false">
                <div class="px-5 pt-5">
                    <h3 class="text-sm font-semibold text-text-primary">{{ t('gravelUpdate.preparedPackage') }}</h3>
                </div>
                <div class="p-5 space-y-2 text-sm text-text-secondary">
                    <div class="flex items-center gap-2 text-status-success"><CircleCheck :size="16" /> {{ t('gravelUpdate.verifiedForVersion', { version: prepared.version, edition: prepared.edition }) }}</div>
                    <p class="break-all font-mono text-xs">{{ prepared.package_path }}</p>
                    <p class="text-xs">{{ t('gravelUpdate.sha256', { hash: prepared.sha256 }) }}</p>
                    <div class="rounded-lg border border-status-warning/30 bg-status-warning-soft p-4 text-sm text-status-warning">
                        <div class="flex items-start gap-2">
                            <TriangleAlert :size="16" class="mt-0.5 shrink-0" />
                            <div>
                                <p class="font-semibold">{{ t('gravelUpdate.installationOperator') }}</p>
                                <p class="mt-1">{{ t('gravelUpdate.neverSilent') }}</p>
                                <p class="mt-1">{{ t('gravelUpdate.scriptSteps') }}</p>
                            </div>
                        </div>
                    </div>
                    <p class="text-xs text-text-tertiary">{{ t('gravelUpdate.operatorScript', { script: status.operator_script }) }}</p>
                </div>
            </Card>

            <Card v-if="state.error || state.recovery || state.phase === 'interrupted'" :padded="false">
                <div class="px-5 pt-5">
                    <h3 class="text-sm font-semibold text-text-primary">{{ t('gravelUpdate.recovery') }}</h3>
                </div>
                <div class="p-5 space-y-2 text-sm text-text-secondary">
                    <p v-if="state.error" class="text-status-danger">{{ state.error }}</p>
                    <p v-if="state.recovery">{{ state.recovery }}</p>
                    <p class="rounded-lg border border-status-warning/30 bg-status-warning-soft p-3 text-status-warning">{{ dataLossNotice }}</p>
                </div>
            </Card>

            <Card :padded="false">
                <div class="px-5 pt-5">
                    <h3 class="text-sm font-semibold text-text-primary">{{ t('gravelUpdate.updateLog') }}</h3>
                </div>
                <div class="p-5">
                    <div v-if="logLines.length" class="max-h-72 space-y-1 overflow-y-auto rounded-lg border border-border-subtle bg-surface-canvas p-3 font-mono text-xs text-text-secondary">
                        <div v-for="(line, index) in logLines" :key="index">{{ line }}</div>
                    </div>
                    <p v-else class="text-sm text-text-tertiary">{{ t('gravelUpdate.noActivity') }}</p>
                    <div class="mt-3 flex items-start gap-2 text-xs text-text-tertiary">
                        <Info :size="14" class="mt-0.5 shrink-0" />
                        <span>{{ t('gravelUpdate.logHint') }}</span>
                    </div>
                </div>
            </Card>
        </div>
    </AppLayout>
</template>
