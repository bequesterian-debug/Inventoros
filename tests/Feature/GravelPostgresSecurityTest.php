<?php

declare(strict_types=1);

namespace Tests\Feature;

use Tests\TestCase;

/**
 * Static contract checks for the Phase 3 PostgreSQL security configuration.
 * Live PostgreSQL service, firewall, listener, and role checks are performed by
 * Test-GravelPostgresSecurity.ps1 on the target Windows computer.
 */
final class GravelPostgresSecurityTest extends TestCase
{
    private function source(string $relativePath): string
    {
        $path = base_path($relativePath);
        $this->assertFileExists($path);

        return (string) file_get_contents($path);
    }

    public function test_postgresql_16_selection_and_compatibility_are_documented(): void
    {
        $docs = $this->source('deployment/windows/NETWORK-POSTGRESQL.md');
        $packageDocs = $this->source('deployment/windows/NETWORK-PACKAGE.md');

        foreach ([
            'PostgreSQL 16',
            '16.16',
            'libpq 16.15',
            'PostgreSQL 17',
            'Windows 10',
            'Core 2 Duo E7500',
            'no AVX',
            'Not verified on the E7500',
            'EDB',
            'scram-sha-256',
            'postgresql-x64-16',
            'pg_signal_backend',
            'Unresolved Risks and Decisions',
        ] as $needle) {
            $this->assertStringContainsString($needle, $docs);
        }

        $this->assertStringContainsString('16 (latest 16.x; 16.16 at review)', $packageDocs);
        $this->assertStringContainsString('libpq 16.15', $packageDocs);
        $this->assertStringNotContainsString('PostgreSQL 16 or 17', $packageDocs);
        $this->assertStringNotContainsString('16/17', $packageDocs);
    }

    public function test_managed_postgresql_config_is_loopback_only_and_scram(): void
    {
        $conf = $this->source('deployment/windows/PostgreSQL/postgresql.gravel.conf.template');

        $this->assertStringContainsString("listen_addresses = '127.0.0.1'", $conf);
        $this->assertStringContainsString('port = __GRAVEL_PORT__', $conf);
        $this->assertStringContainsString("password_encryption = 'scram-sha-256'", $conf);
        $this->assertStringNotContainsString("listen_addresses = '*'", $conf);
        $this->assertStringNotContainsString('0.0.0.0', $conf);
        $this->assertStringNotContainsString('::', $conf);
    }

    public function test_pg_hba_template_allows_only_required_loopback_scram_and_rejects_remote(): void
    {
        $hba = $this->source('deployment/windows/PostgreSQL/pg_hba.gravel.conf.template');
        $active = [];
        foreach (preg_split('/\r?\n/', $hba) ?: [] as $line) {
            $trimmed = trim($line);
            if ($trimmed === '' || str_starts_with($trimmed, '#')) {
                continue;
            }
            $active[] = (string) preg_replace('/\s+/', ' ', $trimmed);
        }

        $expected = [
            'local all all reject',
            'host __DB_NAME__ __APP_ROLE__ 127.0.0.1/32 scram-sha-256',
            'host __DB_NAME__ __BACKUP_ROLE__ 127.0.0.1/32 scram-sha-256',
            'host all __MAINT_ROLE__ 127.0.0.1/32 scram-sha-256',
            'host all postgres 127.0.0.1/32 scram-sha-256',
            'host all all 127.0.0.1/32 reject',
            'host all all ::1/128 reject',
            'host all all 0.0.0.0/0 reject',
            'host all all ::/0 reject',
        ];

        $this->assertSame($expected, $active);
        $this->assertDoesNotMatchRegularExpression('/\b(trust|md5|password|peer)\b/i', $hba);
        $this->assertStringNotContainsString('host all all 0.0.0.0/0 scram', $hba);
        $this->assertStringNotContainsString('host all all ::/0 scram', $hba);
    }

    public function test_roles_template_defines_least_privilege_roles_without_destructive_statements(): void
    {
        $sql = $this->source('deployment/windows/PostgreSQL/roles-and-privileges.sql.template');

        foreach ([
            'CREATE ROLE __APP_ROLE__ LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS',
            'CREATE ROLE __BACKUP_ROLE__ LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS',
            'CREATE ROLE __MAINT_ROLE__ LOGIN NOSUPERUSER CREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS',
            "ALTER ROLE __APP_ROLE__ WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '__APP_PASSWORD__'",
            "ALTER ROLE __BACKUP_ROLE__ WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '__BACKUP_PASSWORD__'",
            "ALTER ROLE __MAINT_ROLE__ WITH LOGIN NOSUPERUSER CREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '__MAINT_PASSWORD__'",
            'GRANT pg_signal_backend TO __MAINT_ROLE__',
            'ALTER DATABASE __DB_NAME__ OWNER TO __MAINT_ROLE__',
            'REVOKE ALL ON DATABASE __DB_NAME__ FROM PUBLIC',
            'GRANT CONNECT ON DATABASE __DB_NAME__ TO __APP_ROLE__',
            'GRANT CONNECT ON DATABASE __DB_NAME__ TO __BACKUP_ROLE__',
            'REVOKE ALL ON SCHEMA public FROM PUBLIC',
            'ALTER SCHEMA public OWNER TO __MAINT_ROLE__',
            'GRANT USAGE, CREATE ON SCHEMA public TO __MAINT_ROLE__',
            'GRANT USAGE ON SCHEMA public TO __APP_ROLE__',
            'GRANT USAGE ON SCHEMA public TO __BACKUP_ROLE__',
            'GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO __APP_ROLE__',
            'GRANT SELECT ON ALL TABLES IN SCHEMA public TO __BACKUP_ROLE__',
            'ALTER DEFAULT PRIVILEGES FOR ROLE __MAINT_ROLE__ IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO __APP_ROLE__',
            'ALTER DEFAULT PRIVILEGES FOR ROLE __MAINT_ROLE__ IN SCHEMA public GRANT SELECT ON TABLES TO __BACKUP_ROLE__',
            "SET password_encryption = 'scram-sha-256'",
            'REVOKE ALL ON DATABASE __DB_NAME__ FROM __APP_ROLE__, __BACKUP_ROLE__',
            'REVOKE ALL ON SCHEMA public FROM __APP_ROLE__, __BACKUP_ROLE__',
            'REVOKE ALL ON ALL TABLES IN SCHEMA public FROM __APP_ROLE__, __BACKUP_ROLE__',
            'REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC',
            'GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO __APP_ROLE__',
            'ALTER DEFAULT PRIVILEGES FOR ROLE __MAINT_ROLE__ IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC',
            '\\set ON_ERROR_STOP on',
            '\\gexec',
        ] as $needle) {
            $this->assertStringContainsString($needle, $sql);
        }

        $upper = strtoupper($sql);
        $this->assertStringNotContainsString('DROP DATABASE', $upper);
        $this->assertStringNotContainsString('DROP ROLE', $upper);
        $this->assertStringNotContainsString('DROP TABLE', $upper);
        $this->assertStringNotContainsString('DROP SCHEMA', $upper);
        $this->assertStringNotContainsString('TRUNCATE', $upper);
        $this->assertStringNotContainsString('SUPERUSER PASSWORD', $upper);
        $this->assertStringContainsString('__APP_PASSWORD__', $sql);
        $this->assertStringContainsString('__BACKUP_PASSWORD__', $sql);
        $this->assertStringContainsString('__MAINT_PASSWORD__', $sql);
    }

    public function test_security_configuration_script_is_safe_and_renders_managed_files(): void
    {
        $script = $this->source('deployment/windows/Set-GravelPostgresSecurity.ps1');

        foreach ([
            "[string]\$ServiceName = 'postgresql-x64-16'",
            'Get-CimInstance Win32_Service',
            'postgresql.gravel.conf',
            "include = 'postgresql.gravel.conf'",
            '.pre-gravel-',
            'Copy-Item -LiteralPath $Path -Destination $backupPath',
            'Set-Service -Name $ServiceName -StartupType Automatic',
            'sc.exe failure $ServiceName',
            'restart/5000/restart/10000/restart/60000',
            'New-NetFirewallRule',
            '-Direction Inbound -Protocol TCP -LocalPort $DatabasePort -Action Block -Profile Any',
            'postgresql.gravel.conf.template',
            'pg_hba.gravel.conf.template',
            '[switch]$ConfigOnly',
            '[switch]$RestartService',
            'Restart-Service -Name $ServiceName',
            'Assert-GravelPgIdentifier',
        ] as $needle) {
            $this->assertStringContainsString($needle, $script);
        }

        $upper = strtoupper($script);
        $this->assertStringNotContainsString('DROP DATABASE', $upper);
        $this->assertStringNotContainsString('DROP ROLE', $upper);
        $this->assertStringNotContainsString('CREATE DATABASE', $upper);
        $this->assertStringNotContainsString('INITDB', $upper);
    }

    public function test_role_provisioning_script_uses_dpapi_prompts_and_stdin_without_drops(): void
    {
        $script = $this->source('deployment/windows/Initialize-GravelPostgresRoles.ps1');

        foreach ([
            "[string]\$ServiceName = 'postgresql-x64-16'",
            'backup_database_user',
            'backup_password_file',
            'maintenance_database_user',
            'maintenance_password_file',
            'Read-Host "PostgreSQL superuser ($SuperUser) password" -AsSecureString',
            'Read-Host "PostgreSQL password for $Label ($Path)" -AsSecureString',
            'Resolve-GravelNetworkServiceAccount',
            'RepairCredentialAcls',
            'must be different',
            ".Replace(\$secret, '********')",
            'Export-Clixml -LiteralPath $Path',
            'Import-Clixml -LiteralPath $appSecretPath',
            'SecureStringToBSTR',
            'ZeroFreeBSTR',
            '$env:PGPASSWORD = $superPassword',
            'Remove-Item Env:\PGPASSWORD',
            '$sql | & $PsqlPath --host 127.0.0.1',
            '--no-password --set ON_ERROR_STOP=1',
            'roles-and-privileges.sql.template',
            'Assert-GravelPgIdentifier',
            '[switch]$ValidateOnly',
            'No database or role was dropped',
        ] as $needle) {
            $this->assertStringContainsString($needle, $script);
        }

        $this->assertStringNotContainsString('--password', $script);
        $this->assertStringNotContainsString('Set-Content', $script);
        $this->assertStringNotContainsString('WriteAllText', $script);
        $upper = strtoupper($script);
        $this->assertStringNotContainsString('DROP DATABASE', $upper);
        $this->assertStringNotContainsString('DROP ROLE', $upper);
    }

    public function test_security_test_script_checks_listener_hba_roles_service_firewall_and_drift(): void
    {
        $script = $this->source('deployment/windows/Test-GravelPostgresSecurity.ps1');
        $common = $this->source('deployment/windows/GravelNetworkCommon.ps1');

        foreach ([
            "[string]\$ServiceName = 'postgresql-x64-16'",
            "[switch]\$ConfigOnly",
            "listen_addresses must be exactly '127.0.0.1'",
            "password_encryption must be 'scram-sha-256'",
            'Configuration drift: postgresql.conf must end with the managed include line',
            'expectedHba',
            'Configuration drift: pg_hba.conf has',
            'host all all 0.0.0.0/0 reject',
            'host all all ::/0 reject',
            'Insecure pg_hba.conf authentication method',
            'Get-NetFirewallRule',
            "GRAVEL PostgreSQL Block TCP \$DatabasePort",
            "Get-NetFirewallPortFilter",
            'Get-GravelListenerAddresses',
            "listening on non-loopback address",
            "not listening on required loopback address 127.0.0.1",
            'sc.exe qfailure',
            'Get-GravelServiceFailureActions',
            "FailureActions",
            'ResetPeriod -ne 86400',
            'Assert-GravelSecretsAcl',
            'Assert-GravelServiceIdentityAllowed',
            'StartType',
            'application role',
            'NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS',
            'pg_has_role',
            'has_database_privilege',
            'has_schema_privilege',
            'import-Clixml' === 'never' ? '' : 'maintenance_password_file',
            'GRAVEL PostgreSQL security validation OK',
        ] as $needle) {
            if ($needle === '') {
                continue;
            }
            $this->assertStringContainsString($needle, $script);
        }

        $this->assertStringContainsString('AreAccessRulesProtected', $common);
        $this->assertStringContainsString('runs as LocalSystem', $common);
        $this->assertStringContainsString('function Assert-GravelSecretsAcl', $common);
        $this->assertStringNotContainsString("trust\n", strtolower($script));
    }

    public function test_start_script_waits_for_postgresql_service_and_loopback_readiness_before_web_processes(): void
    {
        $start = $this->source('deployment/windows/Start-GravelNetwork.ps1');

        foreach ([
            "[string]\$PostgresServiceName = 'postgresql-x64-16'",
            'Wait-GravelPostgresReady $PostgresServiceName',
            'Start-Service -Name $Name',
            'AddSeconds(60)',
            'did not reach Running within 60 seconds',
            "listening on non-loopback address",
            "is running but is not listening on loopback port",
            'PostgreSQL service \'$Name\' was not found',
            'Test-GravelPostgresSecurity.ps1',
        ] as $needle) {
            $this->assertStringContainsString($needle, $start);
        }

        $waitPos = strpos($start, 'Wait-GravelPostgresReady $PostgresServiceName');
        $dbCheckPos = strpos($start, "# Verify central PostgreSQL connectivity before starting web processes");
        $phpCgiPos = strpos($start, '$supervisorProc = Start-Process -FilePath $windowsPowerShell');
        $caddyPos = strpos($start, '$caddyProc = Start-Process -FilePath $CaddyPath');
        $this->assertNotFalse($waitPos);
        $this->assertNotFalse($dbCheckPos);
        $this->assertNotFalse($phpCgiPos);
        $this->assertNotFalse($caddyPos);
        $this->assertLessThan($dbCheckPos, $waitPos, 'PostgreSQL readiness must run before the PHP database check.');
        $this->assertLessThan($phpCgiPos, $dbCheckPos, 'The database check must run before the php-cgi supervisor starts.');
        $this->assertLessThan($caddyPos, $dbCheckPos, 'The database check must run before Caddy starts.');
        $this->assertStringContainsString("SESSION_SECURE_COOKIE = 'true'", $start);
        $this->assertStringContainsString("TRUSTED_PROXIES = '127.0.0.1'", $start);
    }

    public function test_service_registration_passes_postgresql_service_name_and_checks_it(): void
    {
        $register = $this->source('deployment/windows/Register-GravelNetworkService.ps1');

        $this->assertStringContainsString("[string]\$PostgresServiceName = 'postgresql-x64-16'", $register);
        $this->assertStringContainsString('Get-Service -Name $PostgresServiceName', $register);
        $this->assertStringContainsString('-PostgresServiceName `"$PostgresServiceName`"', $register);
        $this->assertStringContainsString('GRAVEL startup waits for loopback readiness', $register);
    }

    public function test_backup_and_restore_use_least_privilege_roles(): void
    {
        $backup = $this->source('deployment/windows/Backup-GravelNetwork.ps1');
        $restore = $this->source('deployment/windows/Restore-GravelNetwork.ps1');

        foreach ([
            'backup_database_user',
            'backup_password_file',
            "--username \$backupUser",
            'Run Initialize-GravelPostgresRoles.ps1',
            'Import-Clixml -LiteralPath $backupSecretFile',
        ] as $needle) {
            $this->assertStringContainsString($needle, $backup);
        }
        $this->assertStringNotContainsString('--username ([string]$network.database_user)', $backup);
        $this->assertStringContainsString("Copy-Item -LiteralPath \$secretFile -Destination (Join-Path \$backupDirectory 'postgres-password.xml')", $backup);
        $this->assertStringContainsString('Assert-GravelSupportedPostgresHost', $backup);
        $this->assertStringContainsString('Resolve-GravelNetworkServiceAccount', $backup);

        foreach ([
            'maintenance_password_file',
            'maintenance_database_user',
            "Join-Path \$DataRoot 'Secrets\\postgres-maintenance-password.xml'",
            'Encrypted maintenance PostgreSQL credential not found',
            '$dbUser = if ($network.maintenance_database_user)',
            'Assert-GravelSupportedPostgresHost',
            'Resolve-GravelNetworkServiceAccount',
            'A new database does not inherit the live database\'s grants or default privileges',
            'REVOKE ALL ON ALL TABLES IN SCHEMA public FROM "$appRole", "$backupRole"',
            'ALTER DEFAULT PRIVILEGES FOR ROLE "$dbUser" IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO "$appRole"',
        ] as $needle) {
            $this->assertStringContainsString($needle, $restore);
        }
        $this->assertStringNotContainsString('$network.password_file', $restore);
        $common = $this->source('deployment/windows/GravelNetworkCommon.ps1');
        $this->assertStringContainsString('must remain loopback-only and supported (127.0.0.1 or localhost)', $common);
        $this->assertStringContainsString('IPv6 loopback ::1 is not supported', $common);
    }

    public function test_profiles_add_backup_and_maintenance_fields_without_breaking_old_profiles(): void
    {
        $initialize = $this->source('deployment/windows/Initialize-GravelNetwork.ps1');
        $upgrade = $this->source('deployment/windows/Update-GravelNetworkProfile.ps1');

        foreach ([
            "backup_database_user = 'gravel_backup'",
            "Resolve-GravelNetworkInitializationAccount",
            "backup_password_file = (Join-Path \$secretRoot 'postgres-backup-password.xml')",
            "maintenance_database_user = 'gravel_maint'",
            "maintenance_password_file = (Join-Path \$secretRoot 'postgres-maintenance-password.xml')",
        ] as $needle) {
            $this->assertStringContainsString($needle, $initialize);
        }

        foreach ([
            "backup_database_user",
            "backup_password_file",
            "maintenance_database_user",
            "maintenance_password_file",
            "'gravel_backup'",
            "'gravel_maint'",
            "Secrets\\postgres-backup-password.xml",
            "Secrets\\postgres-maintenance-password.xml",
            'network.json.pre-upgrade-',
            'Database, password_file, public_url, and other existing settings were preserved',
            '$profile | ConvertTo-Json -Depth 5',
        ] as $needle) {
            $this->assertStringContainsString($needle, $upgrade);
        }
        $this->assertStringNotContainsString('Initialize-GravelNetwork.ps1', $upgrade);
    }

    public function test_network_docs_describe_postgresql_security_commands_and_live_checks(): void
    {
        $docs = $this->source('deployment/windows/NETWORK-EDITION.md');
        $configDocs = $this->source('deployment/windows/NETWORK-POSTGRESQL.md');

        foreach ([
            'PostgreSQL 16',
            'postgresql-x64-16',
            'NETWORK-POSTGRESQL.md',
            'Set-GravelPostgresSecurity.ps1',
            'Initialize-GravelPostgresRoles.ps1',
            'Test-GravelPostgresSecurity.ps1',
            'GRAVEL PostgreSQL Block TCP 5432',
            'gravel_backup',
            'gravel_maint',
            '-PostgresServiceName',
            'Test-NetConnection <SHOP-PC-LAN-IP> -Port 5432',
        ] as $needle) {
            $this->assertStringContainsString($needle, $docs);
        }

        foreach ([
            'Set-GravelPostgresSecurity.ps1',
            'Initialize-GravelPostgresRoles.ps1',
            'Test-GravelPostgresSecurity.ps1',
            'Backup-GravelNetwork.ps1',
            'Restore-GravelNetwork.ps1',
            'pg_hba.conf',
            'Test-NetConnection',
            'Live-Test Checklist',
            'No production password or secret',
            'This phase did not install PostgreSQL',
            'language-independent',
            'FailureActions',
            'config:cache',
            "does not inherit the live database's grants",
            'Legacy credential-file ACL repair',
            '-RepairCredentialAcls',
        ] as $needle) {
            $this->assertStringContainsString($needle, $configDocs);
        }
    }
}
