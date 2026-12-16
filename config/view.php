<?php

return [
    'paths' => [resource_path('views')],
    // The directory may not exist until the Windows data profile is
    // initialized. Keep the configured fallback path usable in that case.
    'compiled' => env(
        'VIEW_COMPILED_PATH',
        realpath(storage_path('framework/views')) ?: storage_path('framework/views'),
    ),
    'relative_hash' => false,
    'cache' => true,
    'compiled_extension' => 'php',
    'check_cache_timestamps' => true,
];
