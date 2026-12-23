<?php

/*
| GRAVEL update configuration.
|
| The release feed URL and signing public key are intentionally unconfigured by
| default. Updates stay disabled until an operator pins an official feed URL
| and public key. Never commit a private signing key.
*/

$stateDir = env('GRAVEL_UPDATE_STATE_DIR');
if (! is_string($stateDir) || trim($stateDir) === '') {
    $dataPath = env('GRAVEL_DATA_PATH');
    $stateDir = is_string($dataPath) && trim($dataPath) !== ''
        ? rtrim($dataPath, "\\/").DIRECTORY_SEPARATOR.'Updates'
        : null;
}

return [
    // Kept for compatibility with the earlier GRAVEL update scaffold.
    'repository' => env('GRAVEL_UPDATE_REPOSITORY'),

    // HTTPS URL of the signed JSON release feed. Empty means updates are off.
    'feed_url' => (string) env('GRAVEL_UPDATE_FEED_URL', ''),

    // Base64 32-byte Ed25519 public key. Empty means updates are off.
    'public_key' => (string) env('GRAVEL_UPDATE_PUBLIC_KEY', ''),

    'edition' => env('GRAVEL_EDITION', env('GRAVEL_OFFLINE', false) ? 'offline' : null),

    'history_file' => env('GRAVEL_UPDATE_HISTORY'),

    // Update state, logs, downloads and prepared packages live outside the app.
    'updates_dir' => $stateDir,

    'feed_timeout_seconds' => (int) env('GRAVEL_UPDATE_FEED_TIMEOUT', 20),
    'max_feed_bytes' => 512 * 1024,

    'download_timeout_seconds' => (int) env('GRAVEL_UPDATE_DOWNLOAD_TIMEOUT', 300),
    'max_package_bytes' => (int) env('GRAVEL_UPDATE_MAX_PACKAGE_BYTES', 2 * 1024 * 1024 * 1024),
    'download_retries' => 3,
    'max_redirects' => 3,

    // Extra hosts allowed for feed and package redirects. The feed host is
    // always allowed. All hosts must use HTTPS.
    'allowed_hosts' => array_values(array_filter(array_map(
        'trim',
        explode(',', (string) env('GRAVEL_UPDATE_ALLOWED_HOSTS', ''))
    ))),
];
