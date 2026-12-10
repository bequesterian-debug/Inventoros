<?php

declare(strict_types=1);

namespace Tests\Unit;

use App\Http\Middleware\EnsureWarehouseFeaturesEnabled;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Response;
use Symfony\Component\HttpKernel\Exception\NotFoundHttpException;
use Tests\TestCase;

class EnsureWarehouseFeaturesEnabledTest extends TestCase
{
    public function test_warehouse_feature_is_hidden_in_single_location_mode(): void
    {
        config(['gravel.single_location' => true]);

        $this->expectException(NotFoundHttpException::class);

        (new EnsureWarehouseFeaturesEnabled())->handle(
            Request::create('/warehouses'),
            fn () => new Response('should not be reached'),
        );
    }

    public function test_warehouse_feature_remains_available_outside_single_location_mode(): void
    {
        config(['gravel.single_location' => false]);

        $response = (new EnsureWarehouseFeaturesEnabled())->handle(
            Request::create('/warehouses'),
            fn () => new Response('allowed'),
        );

        $this->assertSame('allowed', $response->getContent());
    }
}
