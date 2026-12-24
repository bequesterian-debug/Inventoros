<?php

declare(strict_types=1);

use Illuminate\Contracts\Console\Kernel;
use Illuminate\Support\ConfigurationUrlParser;

$fail = static function (string $message): never {
    fwrite(STDERR, "QA database check failed: {$message}\n");
    exit(1);
};

$normalizePath = static function (string $path): ?string {
    $resolved = realpath($path);

    if ($resolved === false) {
        return null;
    }

    $normalized = rtrim(str_replace('\\', '/', $resolved), '/');

    return DIRECTORY_SEPARATOR === '\\' ? strtolower($normalized) : $normalized;
};

try {
    $expectedPath = dirname(__DIR__).DIRECTORY_SEPARATOR.'work'.DIRECTORY_SEPARATOR.'qa-browser'.DIRECTORY_SEPARATOR.'Data'.DIRECTORY_SEPARATOR.'gravel.sqlite';
    $resolvedExpected = realpath($expectedPath);

    if ($resolvedExpected === false) {
        $fail("The QA database is missing: {$expectedPath}");
    }

    require dirname(__DIR__).'/vendor/autoload.php';
    $app = require dirname(__DIR__).'/bootstrap/app.php';

    if ($app->configurationIsCached()) {
        $fail('A cached application configuration is not allowed for QA.');
    }

    $app->make(Kernel::class)->bootstrap();

    if ($app->configurationIsCached()) {
        $fail('A cached application configuration is not allowed for QA.');
    }

    $config = $app->make('config');
    $default = $config->get('database.default');

    if ($default !== 'sqlite') {
        $fail('The default database connection must be sqlite, not '.var_export($default, true).'.');
    }

    $connectionConfig = $config->get('database.connections.sqlite');

    if (! is_array($connectionConfig)) {
        $fail('The sqlite connection configuration is missing.');
    }

    $url = $connectionConfig['url'] ?? null;

    if ($url !== null && $url !== '') {
        $fail('DB_URL must be empty for QA.');
    }

    $effective = (new ConfigurationUrlParser)->parseConfiguration($connectionConfig);

    if (($effective['driver'] ?? null) !== 'sqlite') {
        $fail('The effective database driver is not sqlite.');
    }

    $configuredPath = $effective['database'] ?? null;

    if (! is_string($configuredPath) || $configuredPath === '') {
        $fail('The effective SQLite database path is missing.');
    }

    $expectedNormalized = $normalizePath($resolvedExpected);
    $configuredNormalized = $normalizePath($configuredPath);

    if ($configuredNormalized === null || $configuredNormalized !== $expectedNormalized) {
        $fail('The effective SQLite database is not the isolated QA database.');
    }

    $connection = $app->make('db')->connection($default);

    if ($connection->getDriverName() !== 'sqlite') {
        $fail('The active database driver is not sqlite.');
    }

    $mainFile = null;

    foreach ($connection->select('PRAGMA database_list') as $row) {
        if (($row->name ?? null) === 'main') {
            $mainFile = $row->file ?? null;
            break;
        }
    }

    if (! is_string($mainFile) || $normalizePath($mainFile) !== $expectedNormalized) {
        $fail('The active SQLite connection does not use the isolated QA database.');
    }

    fwrite(STDOUT, "QA database verified: {$resolvedExpected}\n");
} catch (Throwable $exception) {
    $fail($exception->getMessage());
}
