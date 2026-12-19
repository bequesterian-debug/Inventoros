<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        Schema::table('order_payments', function (Blueprint $table): void {
            $table->string('normalized_reference', 255)->nullable()->after('reference');
            $table->unique(
                ['organization_id', 'normalized_reference'],
                'order_payments_org_normalized_ref_unique',
            );
        });
    }

    public function down(): void
    {
        Schema::table('order_payments', function (Blueprint $table): void {
            $table->dropUnique('order_payments_org_normalized_ref_unique');
            $table->dropColumn('normalized_reference');
        });
    }
};
