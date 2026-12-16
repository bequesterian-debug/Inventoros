<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Catalog\Exports\ElectroManagerProductsExport;
use App\Domains\Catalog\Imports\ElectroManagerWorkbook;
use App\Domains\Catalog\Models\Product;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Maatwebsite\Excel\Facades\Excel;
use PhpOffice\PhpSpreadsheet\Spreadsheet;
use PhpOffice\PhpSpreadsheet\Writer\Xlsx;
use Tests\TestCase;

final class ElectroManagerWorkbookTest extends TestCase
{
    use RefreshDatabase;

    /** @var array<int, string> */
    private array $temporaryFiles = [];

    protected function tearDown(): void
    {
        foreach ($this->temporaryFiles as $path) {
            if (is_file($path)) {
                @unlink($path);
            }
        }

        parent::tearDown();
    }

    public function test_preview_reads_all_seven_sheets_and_repeated_variable_headers(): void
    {
        $preview = app(ElectroManagerWorkbook::class)->preview($this->fixture());

        $this->assertTrue($preview['valid']);
        $this->assertCount(7, $preview['worksheets']);
        $this->assertSame(22, array_sum(array_column($preview['worksheets'], 'header_sections')));
        $this->assertSame(22, array_sum(array_column($preview['worksheets'], 'category_rows')));
        $this->assertGreaterThan(0, array_sum(array_column($preview['worksheets'], 'blank_rows')));
        $this->assertCount(44, $preview['rows']);
        $this->assertSame('0.00', $preview['rows'][0]['purchase_price']);
        $this->assertSame('1.50', $preview['rows'][0]['price']);
        $this->assertSame('1.25', $preview['rows'][0]['quantity']);
        $this->assertStringStartsWith('EM-', $preview['rows'][0]['sku']);
        $this->assertSame(7, count(array_unique(array_column($preview['rows'], 'worksheet'))));
    }

    public function test_invalid_quantity_is_reported_with_sheet_and_physical_row_and_is_not_committed(): void
    {
        $preview = app(ElectroManagerWorkbook::class)->preview($this->fixture(invalidLastQuantity: true));

        $this->assertFalse($preview['valid']);
        $this->assertCount(1, $preview['errors']);
        $this->assertSame('PHONE ACCESSORIES', $preview['errors'][0]['worksheet']);
        $this->assertSame(6, $preview['errors'][0]['row']);

        $organization = Organization::create([
            'name' => 'ElectroManager Test',
            'slug' => 'electromanager-test',
            'currency' => 'KES',
            'timezone' => 'Africa/Nairobi',
            'is_active' => true,
        ]);
        $actor = User::create([
            'name' => 'Test Admin',
            'email' => 'electromanager@example.test',
            'password' => bcrypt('test-password'),
            'organization_id' => $organization->id,
            'role' => 'admin',
        ]);

        try {
            app(ElectroManagerWorkbook::class)->import($preview, $actor);
            $this->fail('Invalid rows must stop the whole import.');
        } catch (\Illuminate\Validation\ValidationException) {
            $this->assertSame(0, Product::query()->where('organization_id', $organization->id)->count());
        }
    }

    public function test_fractional_import_and_four_column_xlsx_export_round_trip(): void
    {
        $organization = Organization::create([
            'name' => 'ElectroManager Round Trip',
            'slug' => 'electromanager-round-trip',
            'currency' => 'KES',
            'timezone' => 'Africa/Nairobi',
            'is_active' => true,
        ]);
        $actor = User::create([
            'name' => 'Test Admin',
            'email' => 'electromanager-roundtrip@example.test',
            'password' => bcrypt('test-password'),
            'organization_id' => $organization->id,
            'role' => 'admin',
        ]);

        $importer = app(ElectroManagerWorkbook::class);
        $preview = $importer->preview($this->fixture());
        $result = $importer->import($preview, $actor);
        $this->assertSame(44, $result['created']);
        $this->assertSame(1.25, (float) Product::query()->where('organization_id', $organization->id)->orderBy('id')->firstOrFail()->stock);

        $export = new ElectroManagerProductsExport((int) $organization->id);
        $this->assertSame(ElectroManagerWorkbook::HEADERS, $export->headings());
        $path = $this->temporaryPath();
        file_put_contents($path, Excel::raw($export, \Maatwebsite\Excel\Excel::XLSX));

        $roundTrip = $importer->preview($path);
        $this->assertTrue($roundTrip['valid']);
        $this->assertCount(44, $roundTrip['rows']);
        $this->assertSame('1.25', $roundTrip['rows'][0]['quantity']);
    }

    private function fixture(bool $invalidLastQuantity = false): string
    {
        $book = new Spreadsheet();
        $layouts = [
            [' SWITCHES', 6, 3, 8],
            [' BULBS & LIGHTS', 5, 3, 5],
            ['CIRCUIT BREAKERS & CONSUMERS', 5, 4, 2],
            [' CONDUIT, FITTINGS & SHOWERS', 5, 4, 2],
            ['ADAPTER & GALV METER BOX', 5, 4, 2],
            ['EXTENSIONS & CABLES', 5, 2, 2],
            ['PHONE ACCESSORIES', 5, 2, 1],
        ];

        foreach ($layouts as $sheetIndex => [$title, $firstHeader, $firstColumn, $sections]) {
            $sheet = $sheetIndex === 0 ? $book->getActiveSheet() : $book->createSheet();
            $sheet->setTitle($title);

            for ($section = 0; $section < $sections; $section++) {
                $headerRow = $firstHeader + $section * 5;
                $sheet->setCellValue([1, $headerRow - 1], 'Category '.($section + 1));
                $headers = ElectroManagerWorkbook::HEADERS;
                if ($sheetIndex === 0 && $section === 0) {
                    $headers[0] .= '  ';
                }
                foreach ($headers as $offset => $header) {
                    $sheet->setCellValue([$firstColumn + $offset, $headerRow], $header);
                }

                $productRow = $headerRow + 1;
                $quantity = $invalidLastQuantity && $sheetIndex === 6 ? 0.001 : 1.25;
                foreach (['Item '.($sheetIndex + 1).'-'.($section + 1), 0, 1.5, $quantity] as $offset => $value) {
                    $sheet->setCellValue([$firstColumn + $offset, $productRow], $value);
                }
                foreach (['Zero item '.($sheetIndex + 1).'-'.($section + 1), 0, 0, 0] as $offset => $value) {
                    $sheet->setCellValue([$firstColumn + $offset, $productRow + 1], $value);
                }
            }
        }

        $path = $this->temporaryPath();
        (new Xlsx($book))->save($path);

        return $path;
    }

    private function temporaryPath(): string
    {
        $path = tempnam(sys_get_temp_dir(), 'gravel-electromanager-');
        if ($path === false) {
            throw new \RuntimeException('Could not create the workbook fixture.');
        }
        $this->temporaryFiles[] = $path;

        return $path;
    }
}
