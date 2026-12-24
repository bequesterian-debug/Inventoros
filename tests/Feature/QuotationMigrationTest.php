<?php

declare(strict_types=1);

namespace Tests\Feature;

use Illuminate\Database\Schema\Blueprint;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Schema;
use Tests\TestCase;

/**
 * The quotation migration adds organizations.tax_id only when it is missing.
 * Rolling back the quotation tables must never drop tax_id: the column may
 * predate this migration and can hold organization tax IDs.
 */
final class QuotationMigrationTest extends TestCase
{
    use RefreshDatabase;

    private const MIGRATION = 'migrations/2026_12_20_000001_create_quotations_tables_and_org_tax_id.php';

    private function migration(): object
    {
        return require database_path(self::MIGRATION);
    }

    /**
     * @param  array<string, mixed>  $overrides
     */
    private function insertOrganization(array $overrides = []): int
    {
        return DB::table('organizations')->insertGetId(array_merge([
            'name' => 'Alpha Electrical Ltd',
            'slug' => 'alpha-electrical',
            'email' => 'sales@alpha.test',
            'phone' => '+254 700 111 222',
            'address' => '10 Industrial Way',
            'city' => 'Nairobi',
            'country' => 'Kenya',
            'currency' => 'KES',
            'timezone' => 'Africa/Nairobi',
            'is_active' => true,
            'created_at' => now(),
            'updated_at' => now(),
        ], $overrides));
    }

    /**
     * @return array<string, mixed>
     */
    private function organizationRow(int $id): array
    {
        return (array) DB::table('organizations')->where('id', $id)->first();
    }

    private function assertOrganizationPreserved(int $id, ?string $taxId): void
    {
        $organization = $this->organizationRow($id);

        $this->assertSame('Alpha Electrical Ltd', $organization['name']);
        $this->assertSame('alpha-electrical', $organization['slug']);
        $this->assertSame('sales@alpha.test', $organization['email']);
        $this->assertSame('+254 700 111 222', $organization['phone']);
        $this->assertSame('10 Industrial Way', $organization['address']);
        $this->assertSame('Nairobi', $organization['city']);
        $this->assertSame('Kenya', $organization['country']);
        $this->assertSame('KES', $organization['currency']);
        $this->assertSame('Africa/Nairobi', $organization['timezone']);
        $this->assertSame($taxId, $organization['tax_id']);
    }

    private function dropQuotationTables(): void
    {
        Schema::dropIfExists('quotation_items');
        Schema::dropIfExists('quotations');
    }

    public function test_fresh_migration_creates_quotation_tables_and_org_tax_id(): void
    {
        $this->dropQuotationTables();
        Schema::table('organizations', function (Blueprint $table): void {
            $table->dropColumn('tax_id');
        });

        $this->assertFalse(Schema::hasTable('quotation_items'));
        $this->assertFalse(Schema::hasTable('quotations'));
        $this->assertFalse(Schema::hasColumn('organizations', 'tax_id'));

        $organizationId = $this->insertOrganization();

        $this->migration()->up();

        $this->assertTrue(Schema::hasTable('quotation_items'));
        $this->assertTrue(Schema::hasTable('quotations'));
        $this->assertTrue(Schema::hasColumn('organizations', 'tax_id'));
        $this->assertOrganizationPreserved($organizationId, null);
    }

    public function test_existing_tax_id_and_organization_data_survive_migration(): void
    {
        $this->dropQuotationTables();
        $organizationId = $this->insertOrganization(['tax_id' => 'P051112223A']);

        $this->assertFalse(Schema::hasTable('quotations'));

        $this->migration()->up();

        $this->assertTrue(Schema::hasTable('quotation_items'));
        $this->assertTrue(Schema::hasTable('quotations'));
        $this->assertTrue(Schema::hasColumn('organizations', 'tax_id'));
        $this->assertOrganizationPreserved($organizationId, 'P051112223A');
    }

    public function test_rollback_removes_quotation_tables_but_preserves_tax_id_and_organization_data(): void
    {
        $organizationId = $this->insertOrganization(['tax_id' => 'P051112223A']);

        $this->migration()->down();

        $this->assertFalse(Schema::hasTable('quotation_items'));
        $this->assertFalse(Schema::hasTable('quotations'));
        $this->assertTrue(Schema::hasColumn('organizations', 'tax_id'));
        $this->assertOrganizationPreserved($organizationId, 'P051112223A');
    }

    public function test_migration_can_be_reapplied_after_rollback(): void
    {
        $organizationId = $this->insertOrganization(['tax_id' => 'P051112223A']);
        $migration = $this->migration();

        $migration->down();
        $migration->up();

        $this->assertTrue(Schema::hasTable('quotation_items'));
        $this->assertTrue(Schema::hasTable('quotations'));
        $this->assertTrue(Schema::hasColumn('organizations', 'tax_id'));
        $this->assertOrganizationPreserved($organizationId, 'P051112223A');
    }
}
