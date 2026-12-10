<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        Schema::table('order_payments', function (Blueprint $table): void {
            $table->string('mobile_money_reference', 255)->nullable()->after('reference');
            $table->unique(
                ['organization_id', 'mobile_money_reference'],
                'order_payments_mobile_money_reference_unique',
            );
        });
    }

    public function down(): void
    {
        Schema::table('order_payments', function (Blueprint $table): void {
            $table->dropUnique('order_payments_mobile_money_reference_unique');
            $table->dropColumn('mobile_money_reference');
        });
    }
};
