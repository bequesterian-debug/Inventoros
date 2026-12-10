<?php

declare(strict_types=1);

return [
    /*
    |--------------------------------------------------------------------------
    | GRAVEL local deployment profile
    |--------------------------------------------------------------------------
    |
    | The source application can still be developed with its upstream
    | multi-location features enabled. The Windows customer package enables
    | local_mode and single_location for an offline, one-business installation.
    |
    */
    'local_mode' => env('GRAVEL_LOCAL_MODE', false),
    'single_location' => env('GRAVEL_SINGLE_LOCATION', env('GRAVEL_LOCAL_MODE', false)),
    'update_repository' => env('GRAVEL_UPDATE_REPOSITORY'),
];
