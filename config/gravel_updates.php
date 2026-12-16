<?php

return [
    // Intentionally empty until GRAVEL publishes its own signed release feed.
    'repository' => env('GRAVEL_UPDATE_REPOSITORY'),
    'public_key' => env('GRAVEL_UPDATE_PUBLIC_KEY'),
    'edition' => env('GRAVEL_EDITION', env('GRAVEL_OFFLINE', false) ? 'offline' : 'network'),
    'history_file' => env('GRAVEL_UPDATE_HISTORY'),
];
