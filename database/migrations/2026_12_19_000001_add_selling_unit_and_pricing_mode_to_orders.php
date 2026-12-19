<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        Schema::table('orders', function (Blueprint $table): void {
            $table->string('pricing_mode', 20)->default('retail')->after('currency');
        });

        Schema::table('order_items', function (Blueprint $table): void {
            $table->foreignId('product_unit_id')
                ->nullable()
                ->after('product_variant_id')
                ->constrained('product_units')
                ->nullOnDelete();
            $table->string('unit_name', 80)->nullable()->after('product_unit_id');
            $table->string('unit_abbreviation', 24)->nullable()->after('unit_name');
            $table->decimal('unit_conversion_factor', 14, 3)->default('1.000')->after('unit_abbreviation');
            $table->decimal('base_quantity', 14, 3)->nullable()->after('quantity_backordered');
            $table->string('pricing_mode', 20)->nullable()->after('unit_price');
        });
    }

    public function down(): void
    {
        Schema::table('order_items', function (Blueprint $table): void {
            $table->dropConstrainedForeignId('product_unit_id');
            $table->dropColumn([
                'unit_name',
                'unit_abbreviation',
                'unit_conversion_factor',
                'base_quantity',
                'pricing_mode',
            ]);
        });

        Schema::table('orders', function (Blueprint $table): void {
            $table->dropColumn('pricing_mode');
        });
    }
};
