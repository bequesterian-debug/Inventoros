<?php

declare(strict_types=1);

namespace Tests\Feature;

use Illuminate\Support\Facades\Route;
use Tests\TestCase;

final class GravelOfflineFeaturePolicyTest extends TestCase
{
    public function test_disabled_warehouse_feature_is_blocked_only_in_gravel_profile(): void
    {
        Route::get('/__gravel-feature-policy-test', fn () => response('available'))
            ->middleware('gravel.feature:warehouses');

        config([
            'gravel.offline' => true,
            'gravel.features.warehouses' => false,
        ]);

        $this->get('/__gravel-feature-policy-test')->assertNotFound();

        config(['gravel.offline' => false]);

        $this->get('/__gravel-feature-policy-test')->assertOk()->assertSeeText('available');
    }
}
