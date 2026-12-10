<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use App\Domains\Stock\Models\ProductLocation;
use App\Domains\Stock\Models\Warehouse;
use App\Domains\Stock\Services\SingleLocationSetupService;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Tests\TestCase;

class SingleLocationSetupTest extends TestCase
{
    use RefreshDatabase;

    public function test_local_install_creates_one_default_stock_location_and_is_idempotent(): void
    {
        $organization = Organization::factory()->create([
            'currency' => 'KES',
            'timezone' => 'Africa/Nairobi',
            'country' => 'KE',
        ]);
        $admin = User::factory()->create([
            'organization_id' => $organization->id,
            'role' => 'admin',
        ]);

        $service = app(SingleLocationSetupService::class);
        $first = $service->ensure($admin);
        $second = $service->ensure($admin);

        $this->assertSame($first->id, $second->id);
        $this->assertSame('General Stock', $first->name);
        $this->assertSame(1, Warehouse::forOrganization($organization->id)->count());
        $this->assertSame(1, ProductLocation::forOrganization($organization->id)->count());

        $warehouse = $first->warehouse()->firstOrFail();
        $this->assertTrue($warehouse->is_default);
        $this->assertSame('KES', $warehouse->currency);
        $this->assertSame('Africa/Nairobi', $warehouse->timezone);
    }
}
