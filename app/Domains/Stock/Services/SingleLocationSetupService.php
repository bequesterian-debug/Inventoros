<?php

declare(strict_types=1);

namespace App\Domains\Stock\Services;

use App\Domains\Organizations\Models\User;
use App\Domains\Stock\Models\ProductLocation;
use App\Domains\Stock\Models\Warehouse;
use Illuminate\Support\Facades\DB;

/**
 * Ensures a local GRAVEL organization has one internal stock location.
 *
 * The warehouse row remains an implementation detail because existing stock
 * ledgers and receiving workflows are warehouse-aware. Local-mode screens do
 * not expose warehouse management or transfers.
 */
final class SingleLocationSetupService
{
    public function ensure(User $actor): ProductLocation
    {
        return DB::transaction(function () use ($actor): ProductLocation {
            $organizationId = (int) $actor->organization_id;

            $warehouse = Warehouse::forOrganization($organizationId)
                ->where('is_default', true)
                ->first();

            if (! $warehouse) {
                $warehouse = Warehouse::forOrganization($organizationId)
                    ->orderBy('id')
                    ->first();
            }

            if (! $warehouse) {
                $organization = $actor->organization;

                $warehouse = app(WarehouseService::class)->create($actor, [
                    'name' => 'Main Location',
                    'code' => 'MAIN',
                    'country' => $organization?->country ?: 'KE',
                    'currency' => $organization?->currency ?: config('currencies.default', 'KES'),
                    'timezone' => $organization?->timezone ?: config('app.timezone', 'Africa/Nairobi'),
                    'is_default' => true,
                    'is_active' => true,
                ]);
            } elseif (! $warehouse->is_default) {
                app(WarehouseService::class)->makeDefault($warehouse);
            }

            $location = ProductLocation::forOrganization($organizationId)
                ->where('warehouse_id', $warehouse->id)
                ->orderBy('id')
                ->first();

            if (! $location) {
                $location = ProductLocation::create([
                    'organization_id' => $organizationId,
                    'warehouse_id' => $warehouse->id,
                    'name' => 'General Stock',
                    'code' => 'MAIN',
                    'description' => 'Default stock location for this GRAVEL installation.',
                    'is_active' => true,
                ]);
            }

            return $location;
        });
    }
}
