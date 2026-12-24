<?php

declare(strict_types=1);

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        Schema::table('variant_replenishment_policies', function (Blueprint $table): void {
            $table->foreignId('warehouse_id')->nullable()->change();
            $table->unique(['organization_id', 'product_variant_id', 'location_id'], 'variant_replenishment_variant_location_unique');
        });

        // Existing GRAVEL Network installs created before the default location
        // existed have no place to receive replenishment stock. Give each shop
        // without any location the same standalone location a fresh install gets.
        $isGravel = (bool) config('gravel.offline')
            || in_array(config('gravel.edition'), ['offline', 'network'], true);

        if (! $isGravel) {
            return;
        }

        DB::table('organizations')
            ->whereNull('deleted_at')
            ->whereNotExists(function ($query): void {
                $query->selectRaw('1')->from('product_locations')
                    ->whereColumn('product_locations.organization_id', 'organizations.id')
                    ->whereNull('product_locations.deleted_at');
            })
            ->orderBy('id')
            ->chunkById(100, function ($organizations): void {
                $now = now();
                $rows = [];
                foreach ($organizations as $organization) {
                    $rows[] = [
                        'organization_id' => $organization->id,
                        'name' => (string) config('gravel.default_location_name', 'Main Stock'),
                        'code' => 'MAIN',
                        'is_active' => true,
                        'created_at' => $now,
                        'updated_at' => $now,
                    ];
                }
                DB::table('product_locations')->insert($rows);
            });
    }

    public function down(): void
    {
        $standalonePolicies = DB::table('variant_replenishment_policies')->whereNull('warehouse_id')->count();
        if ($standalonePolicies > 0) {
            throw new \RuntimeException(sprintf(
                'Cannot roll back standalone variant replenishment while %d policy row(s) have no warehouse. Reassign or remove those policies before rolling back. No business data was changed.',
                $standalonePolicies,
            ));
        }

        Schema::table('variant_replenishment_policies', function (Blueprint $table): void {
            $table->dropUnique('variant_replenishment_variant_location_unique');
            $table->foreignId('warehouse_id')->nullable(false)->change();
        });
    }
};
