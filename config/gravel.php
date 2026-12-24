<?php

return [
    /*
    |--------------------------------------------------------------------------
    | GRAVEL Windows offline profile
    |--------------------------------------------------------------------------
    |
    | This profile is enabled only by the packaged Windows launcher. It keeps
    | customer configuration and mutable state outside the versioned app tree.
    | The standard self-hosted Inventoros deployment remains unchanged.
    |
    */
    'offline' => (bool) env('GRAVEL_OFFLINE', false),

    // `offline` and `network` are both GRAVEL editions; an unset edition
    // preserves the standard Inventoros application profile.
    'edition' => env('GRAVEL_EDITION', env('GRAVEL_OFFLINE', false) ? 'offline' : null),

    'data_path' => env('GRAVEL_DATA_PATH'),

    'default_currency' => env('DEFAULT_CURRENCY', env('GRAVEL_OFFLINE', false) ? 'KES' : 'USD'),

    'default_timezone' => env('APP_TIMEZONE', env('GRAVEL_OFFLINE', false) ? 'Africa/Nairobi' : 'UTC'),

    'default_location_name' => env('GRAVEL_DEFAULT_LOCATION', 'Main Stock'),

    // The offline client profile is deliberately a focused single-business
    // application. These modules remain available in the hosted product.
    'features' => [
        'multi_organization' => false,
        'warehouses' => false,
        'stock_transfers' => false,
        'returns' => false,
        'plugins' => false,
        'online_updates' => false,
        'work_orders' => false,
        'reservations' => false,
        // Network Edition exposes variant replenishment without exposing the
        // wider warehouse, transfer or work-order modules.
        'variant_replenishment' => true,
        'email' => false,
        'webhooks' => false,
        'shipping' => false,
        'storage' => false,
    ],
];
