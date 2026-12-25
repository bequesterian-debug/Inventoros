<?php

declare(strict_types=1);

namespace Tests\Feature;

use Tests\TestCase;

/**
 * Static contract checks for the Phase 2 Windows network package.
 * Runtime execution is checked by Test-GravelNetworkPackage.ps1 on a package.
 */
final class GravelNetworkPackageTest extends TestCase
{
    private function source(string $relativePath): string
    {
        $path = base_path($relativePath);
        $this->assertFileExists($path);

        return (string) file_get_contents($path);
    }

    public function test_network_php_config_enables_required_extensions_without_machine_paths(): void
    {
        $ini = $this->source('deployment/windows/php.network.ini');

        foreach ([
            'extension=curl',
            'extension=fileinfo',
            'extension=gd',
            'extension=intl',
            'extension=mbstring',
            'extension=openssl',
            'extension=pdo_pgsql',
            'extension=pgsql',
            'extension=pdo_sqlite',
            'extension=sqlite3',
            'extension=sodium',
            'extension=zip',
            'zend_extension=php_opcache.dll',
            'extension_dir = "ext"',
            'expose_php = Off',
        ] as $line) {
            $this->assertStringContainsString($line, $ini);
        }

        $this->assertStringNotContainsString('C:\\', $ini);
        $this->assertStringNotContainsString('openssl.cafile=', $ini);
    }

    public function test_package_builder_copies_runtime_and_writes_manifest_checksums(): void
    {
        $build = $this->source('deployment/windows/Build-GravelNetworkPackage.ps1');

        foreach ([
            "'php.exe', 'php-cgi.exe', 'php8.dll'",
            'php_pdo_pgsql.dll',
            'runtime\caddy',
            'caddy.exe',
            'runtime\manifest.json',
            'ConvertTo-Json -Depth 8',
            'GravelPackageHash',
            'Parallel.For(0, paths.Length',
            'sha.ComputeHash(stream)',
            '$packageVersion = Read-GravelVersionFile -Path $versionFile',
            'Staged package GRAVEL_VERSION',
            'Checksums cover every file the update applier can install',
            'Test-GravelNetworkPackage.ps1',
            'robocopy',
            'Package output already exists',
            'PostgreSQL 16 (64-bit), native Windows service',
            "bundled          = \$false",
            'php-8.4.28-nts-Win32-vs17-x64.zip',
            'c1f9280588b7b6ad7b518969022f0b0175f106fab9d0639ad0e4ce7cd47ac1ed',
            'caddy_2.11.9_windows_amd64.zip',
            'ad93112d335ee687100c4c9f11bced16ca590377976b7fe7883882b9e797e472',
            '98753d5d42650383d00619ac70917a217141f9e92314185bf6c1b8b439cfcfdf8393da0ebb4675c8cb3b23d29a19aabe99dc5aca64fa1bfc3a1ba22509b06871',
            'Assert-GravelArchive $PhpArchivePath',
            'Assert-GravelArchive $CaddyArchivePath',
            'Extraction was not started',
            'Expand-Archive -LiteralPath $PhpArchivePath',
            'Expand-Archive -LiteralPath $CaddyArchivePath',
            'source_sha256',
            'source_sha512',
        ] as $needle) {
            $this->assertStringContainsString($needle, $build);
        }

        $hashCheck = strpos($build, 'Assert-GravelArchive $PhpArchivePath');
        $firstExtract = strpos($build, 'Expand-Archive -LiteralPath $PhpArchivePath');
        $this->assertNotFalse($hashCheck);
        $this->assertNotFalse($firstExtract);
        $this->assertLessThan($firstExtract, $hashCheck, 'Archive hashes must be checked before extraction.');

        $this->assertStringNotContainsString('Invoke-WebRequest', $build);
        $this->assertStringNotContainsString('Invoke-RestMethod', $build);
        $this->assertStringNotContainsString('CaddyPath', $build);
        $this->assertStringNotContainsString('PhpRuntimePath', $build);
        $this->assertStringNotContainsString('0.0.0-unknown', $build);
    }

    public function test_package_validator_checks_missing_files_extensions_versions_checksums_and_paths(): void
    {
        $validator = $this->source('deployment/windows/Test-GravelNetworkPackage.ps1');

        foreach ([
            'Package is incomplete: missing file',
            'runtime\php\php.exe',
            'runtime\php\php-cgi.exe',
            'runtime\php\ext\php_pdo_pgsql.dll',
            'runtime\caddy\caddy.exe',
            'runtime\manifest.json',
            'Assert-GravelPackageVersion -VersionFilePath $versionFile -Manifest $manifest',
            'Bundled PHP is missing required extension',
            'Bundled PHP version',
            'Bundled PHP must be Non-Thread-Safe (NTS) x64',
            'Bundled Caddy version does not match manifest',
            'Checksum mismatch for',
            'Installable package file is not listed in runtime/manifest.json',
            'Manifest contains an unsafe path',
            'Package must not contain',
            'runtime\php\php.ini contains an absolute Windows path',
            'PostgreSQL must remain a separately installed native Windows service',
            'Bundled Caddy rejected the shipped Caddyfile template',
            'Package must not contain PHP source ZIP archives',
        ] as $needle) {
            $this->assertStringContainsString($needle, $validator);
        }
    }

    public function test_package_version_rejects_missing_empty_malformed_and_mismatched_versions(): void
    {
        $common = $this->source('deployment/windows/GravelNetworkCommon.ps1');
        $validator = $this->source('deployment/windows/Test-GravelNetworkPackage.ps1');
        $build = $this->source('deployment/windows/Build-GravelNetworkPackage.ps1');
        $version = trim($this->source('GRAVEL_VERSION'));

        $this->assertMatchesRegularExpression('/^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/', $version);
        $this->assertSame('0.1.0-alpha.4', $version);

        foreach ([
            'function Assert-GravelVersionString',
            'function Read-GravelVersionFile',
            'function Assert-GravelPackageVersion',
            'GRAVEL_VERSION file is missing',
            'is empty.',
            'is not a valid version',
            'Package manifest is missing package_version',
            'Package manifest package_version is empty',
            'does not match GRAVEL_VERSION',
            '$Version -cnotmatch',
            '$manifestVersion -cne $version',
        ] as $needle) {
            $this->assertStringContainsString($needle, $common);
        }

        $this->assertStringContainsString("\$versionFile = Join-Path \$PackageRoot 'GRAVEL_VERSION'", $validator);
        $this->assertStringContainsString('$packageVersion = Assert-GravelPackageVersion -VersionFilePath $versionFile -Manifest $manifest', $validator);
        $this->assertStringContainsString('$packageVersion = Read-GravelVersionFile -Path $versionFile', $build);
        $this->assertStringContainsString('Staged package GRAVEL_VERSION', $build);
        $this->assertStringNotContainsString('0.0.0-unknown', $build);
    }

    public function test_network_install_requires_valid_package_layout(): void
    {
        $install = $this->source('deployment/windows/Install-GravelNetwork.ps1');

        foreach ([
            'runtime\manifest.json',
            'runtime\php\php-cgi.exe',
            'runtime\php\php.ini',
            'runtime\caddy\caddy.exe',
            'Test-GravelNetworkPackage.ps1',
            '& $validator -PackageRoot $SourceRoot',
        ] as $needle) {
            $this->assertStringContainsString($needle, $install);
        }
    }

    public function test_network_resume_install_clears_stale_files_and_preserves_rollback_and_protected_data(): void
    {
        $install = $this->source('deployment/windows/Install-GravelNetwork.ps1');
        $common = $this->source('deployment/windows/GravelNetworkCommon.ps1');

        foreach ([
            'GravelNetworkCommon.ps1',
            '$resuming = Test-Path -LiteralPath $InstallRoot',
            'Install-GravelNetworkFiles -SourceRoot $SourceRoot -InstallRoot $InstallRoot -ValidatorPath $validator -Resume:$resuming',
            '$publicStorageExisted',
            'Test-GravelNetworkStorageJunction',
            '-StorageJunctionPath $publicStorage -StorageJunctionTarget $publicStorageTarget',
            'Refusing to replace an existing public storage path that is not the GRAVEL network junction',
        ] as $needle) {
            $this->assertStringContainsString($needle, $install);
        }
        $this->assertStringNotContainsString('robocopy', $install);

        foreach ([
            'function Test-GravelNetworkProtectedInstallPath',
            'function Remove-GravelNetworkStaleFiles',
            'function Copy-GravelNetworkInstallSnapshot',
            'function Restore-GravelNetworkInstallSnapshot',
            'function Assert-GravelNetworkInstallSnapshotComplete',
            'function Test-GravelNetworkStorageJunction',
            'function Install-GravelNetworkStorageJunction',
            'function Install-GravelNetworkFiles',
            'Rollback snapshot verification failed',
            'Assert-GravelNetworkInstallSnapshotComplete -Snapshot $rollbackRoot -InstallRoot $InstallRoot',
            'Install-GravelNetworkStorageJunction -JunctionPath $StorageJunctionPath -TargetPath $StorageJunctionTarget',
            "-Mode '/E'",
            "-Mode '/MIR'",
            "'storage', 'Secrets', 'Backups'",
            "'.env', '.env.*'",
            "'*.sqlite', '*.sqlite3', '*.sqlite-wal'",
            'ReparsePoint',
            'runtime\manifest.json',
            'Remove-GravelNetworkStaleFiles -InstallRoot $InstallRoot -ManifestPath',
            'previous application files were restored',
            'Snapshot kept at',
        ] as $needle) {
            $this->assertStringContainsString($needle, $common);
        }
    }

    public function test_package_documentation_lists_versions_layout_installation_and_limits(): void
    {
        $docs = $this->source('deployment/windows/NETWORK-PACKAGE.md');
        $networkDocs = $this->source('deployment/windows/NETWORK-EDITION.md');

        foreach ([
            'Package Layout',
            'Runtime Versions and Sources',
            'PHP CLI + CGI',
            '8.4.28',
            'v2.11.9',
            'PostgreSQL 16',
            'NETWORK-POSTGRESQL.md',
            'Set-GravelPostgresSecurity.ps1',
            'Initialize-GravelPostgresRoles.ps1',
            'Test-GravelPostgresSecurity.ps1',
            'pdo_pgsql',
            'Build-GravelNetworkPackage.ps1',
            'Test-GravelNetworkPackage.ps1',
            'Install-GravelNetwork.ps1',
            'CaddyArchivePath',
            'PhpArchivePath',
            'c1f9280588b7b6ad7b518969022f0b0175f106fab9d0639ad0e4ce7cd47ac1ed',
            'ad93112d335ee687100c4c9f11bced16ca590377976b7fe7883882b9e797e472',
            '98753d5d42650383d00619ac70917a217141f9e92314185bf6c1b8b439cfcfdf8393da0ebb4675c8cb3b23d29a19aabe99dc5aca64fa1bfc3a1ba22509b06871',
            'before extraction',
            'Core 2 Duo E7500',
            'Unverified on this CPU',
            'No global PHP, Composer, Git, Node.js',
            'separately',
            'offline SQLite edition',
            'runtime/manifest.json',
        ] as $needle) {
            $this->assertStringContainsString($needle, $docs);
        }

        $this->assertStringContainsString('NETWORK-PACKAGE.md', $networkDocs);
    }
}
