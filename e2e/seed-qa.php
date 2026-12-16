<?php

declare(strict_types=1);

use App\Domains\Catalog\Models\Product;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use Illuminate\Contracts\Console\Kernel;

require dirname(__DIR__).'/vendor/autoload.php';
$app = require dirname(__DIR__).'/bootstrap/app.php';
$app->make(Kernel::class)->bootstrap();

$email = getenv('GRAVEL_E2E_EMAIL') ?: 'gravel-e2e@example.test';
$password = getenv('GRAVEL_E2E_PASSWORD') ?: 'GRAVEL-QA-Only-2026!';
$organization = Organization::query()->firstOrCreate(['slug' => 'gravel-e2e-qa'], [
    'name' => 'GRAVEL Isolated Browser QA',
    'currency' => 'KES',
    'timezone' => 'Africa/Nairobi',
    'is_active' => true,
]);

$user = User::query()->firstOrNew(['email' => $email]);
$user->fill([
    'name' => 'GRAVEL Browser QA Admin',
    'password' => $password,
    'organization_id' => $organization->id,
    'role' => 'admin',
    'email_verified_at' => now(),
]);
$user->save();

Product::query()->firstOrCreate(
    ['organization_id' => $organization->id, 'sku' => 'GRAVEL-QA-POS'],
    [
        'name' => 'GRAVEL Browser QA POS Product',
        'description' => 'Disposable browser test product',
        'price' => '100.00',
        'purchase_price' => '60.00',
        'currency' => 'KES',
        'stock' => '1000.00',
        'min_stock' => 0,
        'is_active' => true,
        'has_variants' => false,
        'allow_fractional_sales' => true,
    ],
);

fwrite(STDOUT, "QA login: {$email}\nQA password: {$password}\n");
