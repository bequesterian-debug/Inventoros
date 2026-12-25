<?php

declare(strict_types=1);

namespace Tests\Feature;

use Tests\TestCase;

/**
 * Phase 4 backup, restore, retention, and disaster recovery contract tests.
 * Behavior tests run on Windows through tests/windows/Test-GravelPhase4BackupRestore.ps1
 * with temporary fixtures and fake PostgreSQL tools. They never touch a live database.
 */
final class GravelBackupRecoveryTest extends TestCase
{
    private function source(string $relativePath): string
    {
        $path = base_path($relativePath);
        $this->assertFileExists($path);

        return (string) file_get_contents($path);
    }

    public function test_backup_common_module_provides_strict_manifest_lock_retention_and_path_helpers(): void
    {
        $common = $this->source('deployment/windows/GravelBackupCommon.ps1');

        foreach ([
            'Test-GravelBackupSet',
            'Assert-GravelBackupSet',
            'Write-GravelBackupManifest',
            'Read-GravelKeyValueFile',
            'Invoke-GravelRetention',
            'Remove-GravelBackupDirectory',
            'Enter-GravelBackupLock',
            'Exit-GravelBackupLock',
            'Set-GravelRestoreLock',
            'Clear-GravelRestoreLock',
            'Get-GravelActiveRestorePaths',
            'Assert-GravelSafeBackupRoot',
            'Test-GravelPathWithin',
            'Test-GravelDiskSpace',
            'Assert-GravelDiskSpace',
            'Get-GravelFreeBytes',
            'Copy-GravelBackupToRoot',
            'Get-GravelBackupPolicy',
            'Save-GravelBackupPolicy',
            'Write-GravelBackupLog',
            'ManifestVersion',
            'Status',
            'PostgreSQLVersion',
            'DumpSizeBytes',
            'DumpSha256',
            'newest verified backup',
            'Refusing to delete backup outside the designated backup root',
            'Refusing to delete a backup that is currently being restored',
            'Refusing to delete a backup folder that is a reparse point',
            'Protect-GravelBackupAcl',
            'Assert-GravelBackupAcl',
            'Assert-GravelNoReparsePoints',
            'reparse point or junction',
            'Retention aborted: a GRAVEL restore is in progress',
            'LockAlreadyHeld',
            'unexpected account',
            'Assert-GravelBackupAppKey',
            'New-GravelRandomSecureString',
            'Get-GravelPrivilegeGrantSql',
            'missing APP_KEY',
            'must decode to 32 bytes',
            'GRANT SELECT ON ALL TABLES IN SCHEMA public TO "$BackupRole"',
        ] as $needle) {
            $this->assertStringContainsString($needle, $common);
        }

    }

    public function test_backup_script_uses_backup_role_integrity_checks_destinations_and_retention(): void
    {
        $backup = $this->source('deployment/windows/Backup-GravelNetwork.ps1');

        foreach ([
            'GravelBackupCommon.ps1',
            'backup_database_user',
            'backup_password_file',
            'Find-GravelPgTool',
            'Get-GravelBackupPolicy',
            'Assert-GravelSafeBackupRoot',
            'Enter-GravelBackupLock',
            'Test-GravelRestoreInProgress',
            'Assert-GravelDiskSpace',
            'PostgresServiceName',
            'gravel-postgres.dump.partial',
            'pg_restore could not read the database dump',
            "current_setting('server_version')",
            'Write-GravelBackupManifest',
            'PostgreSQLVersion',
            'DumpSizeBytes',
            'Assert-GravelBackupSet',
            'Copy-GravelBackupToRoot',
            'External backup root',
            'Offsite backup root',
            'Invoke-GravelRetention',
            'Write-GravelBackupLog',
            'The local verified backup is still available',
            'LockAlreadyHeld',
            'NoWebStackControl',
            'SkipServiceCheck',
            'Backup aborted before changing any files',
            'restoreInProgress',
            'Assert-GravelNoReparsePoints',
            'Protect-GravelBackupAcl',
            'Assert-GravelBackupAcl',
            'Invoke-GravelRetention -BackupRoot $rootEntry.Path -DataRoot $DataRoot -KeepCount $policy.RetentionKeepCount -KeepDays $policy.RetentionKeepDays -KeepWeekly $policy.RetentionKeepWeekly -PgRestorePath $PgRestorePath -LockAlreadyHeld',
            'The local verified backup is still available',
        ] as $needle) {
            $this->assertStringContainsString($needle, $backup);
        }

        $this->assertStringNotContainsString('--password', $backup);
        $this->assertStringNotContainsString('postgres-password.xml -', $backup);
        $this->assertStringContainsString('Import-Clixml -LiteralPath $backupSecretFile', $backup);
        $this->assertStringNotContainsString('--username ([string]$network.database_user)', $backup);
    }

    public function test_restore_script_enforces_strict_validation_locks_privileges_and_rollback(): void
    {
        $restore = $this->source('deployment/windows/Restore-GravelNetwork.ps1');

        foreach ([
            'GravelBackupCommon.ps1',
            'path traversal (..)',
            'Assert-GravelBackupSet -BackupDirectory $BackupDirectory -PgRestorePath $PgRestorePath -RequirePgRestore',
            'does not match the live network profile',
            'Read-Host',
            'Type RESTORE to continue',
            'Enter-GravelBackupLock',
            'Set-GravelRestoreLock',
            'Clear-GravelRestoreLock',
            'Pre-restore safety backup',
            'CREATE DATABASE',
            'gravel-postgres.dump',
            'Staging privilege verification failed',
            'Application role access check failed',
            'SELECT 1 FROM public.users LIMIT 0',
            'ALTER DATABASE',
            'RENAME TO',
            'Rolled back database name to',
            'Rolled back database cutover to',
            'Rolled back Storage to the previous live folder',
            'Previous database remains as $oldDb',
            '-NoWebStackControl',
            'DROP DATABASE IF EXISTS',
            'Write-GravelBackupLog',
            'REVOKE ALL ON ALL TABLES IN SCHEMA public FROM "$appRole", "$backupRole"',
            'ALTER DEFAULT PRIVILEGES FOR ROLE "$dbUser" IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO "$appRole"',
        ] as $needle) {
            $this->assertStringContainsString($needle, $restore);
        }

        $this->assertStringNotContainsString('--password', $restore);
        $this->assertStringNotContainsString('$network.password_file', $restore);
        $this->assertStringContainsString('Current installation secrets (.env, network.json, DPAPI secret) were preserved intact.', $restore);
    }

    public function test_replacement_recovery_preserves_app_key_and_reprovisions_dpapi(): void
    {
        $script = $this->source('deployment/windows/Restore-GravelReplacement.ps1');

        foreach ([
            'Assert-GravelBackupSet -BackupDirectory $BackupDirectory -PgRestorePath $PgRestorePath -RequirePgRestore',
            'Assert-GravelBackupAppKey -BackupDirectory $BackupDirectory',
            'does not match installed GRAVEL version',
            'DataRoot already contains a GRAVEL profile',
            'Backed-up DPAPI XML was not reused',
            'The backed-up postgres-password.xml is not reused',
            'Copy-Item -LiteralPath (Join-Path $BackupDirectory \'.env\') -Destination $liveEnvPath',
            'New-GravelRandomSecureString',
            'Export-Clixml -LiteralPath $appSecretPath',
            'Export-Clixml -LiteralPath $backupSecretPath',
            'Export-Clixml -LiteralPath $maintSecretPath',
            'Initialize-GravelPostgresRoles.ps1',
            'Target database $dbName is not empty',
            'pg_restore',
            'Get-GravelPrivilegeGrantSql',
            'Restored privilege verification failed',
            'Application role access check failed',
            'Storage.recovery-',
            'Application validation failed',
            'Protect-GravelCaddyData.ps1',
            'GRAVEL services and scheduled tasks were NOT started or registered',
            'GRAVEL services were not enabled',
            'PreflightOnly',
            'Type RECOVER to continue',
            'New-Item -ItemType Directory -Force -Path $directory',
            'Remove-Item Env:\\DB_PASSWORD',
            'Remove-Item Env:\\PGPASSWORD',
        ] as $needle) {
            $this->assertStringContainsString($needle, $script);
        }

        $this->assertStringNotContainsString('Copy-Item -LiteralPath (Join-Path $BackupDirectory \'postgres-password.xml\')', $script);
        $this->assertStringNotContainsString('--password', $script);
        $this->assertStringNotContainsString('Start-GravelNetwork.ps1', $script);
        $this->assertStringNotContainsString('Register-GravelNetworkService.ps1', $script);
        $this->assertStringNotContainsString('Register-GravelBackupTask.ps1', $script);
        $this->assertDoesNotMatchRegularExpression('/Write-Host[^\n]*(?:Password|APP_KEY=)/i', $script);
        $this->assertStringContainsString('Import-Clixml -LiteralPath $maintSecretPath', $script);
        $this->assertStringContainsString('Import-Clixml -LiteralPath $appSecretPath', $script);
    }

    public function test_scheduled_backup_registration_and_recovery_diagnostics_are_safe(): void
    {
        $register = $this->source('deployment/windows/Register-GravelBackupTask.ps1');
        $diagnostics = $this->source('deployment/windows/Test-GravelBackup.ps1');

        foreach ([
            'GravelBackupCommon.ps1',
            'Save-GravelBackupPolicy',
            'backup-policy.json',
            'New-ScheduledTaskTrigger -Daily -At $policy.ScheduleTime',
            '-MultipleInstances IgnoreNew',
            'GravelNetworkCommon.ps1',
            'Resolve-GravelNetworkServiceAccount',
            'Backup-GravelNetwork.ps1',
            'PolicyOnly',
            'InteractiveOnly',
            'Assert-GravelSafeBackupRoot',
            'Read-Host',
            '-AsSecureString',
            '-Password $plainPassword',
            '$plainPassword = $null',
            'with password logon',
            'when the account is logged off',
        ] as $needle) {
            $this->assertStringContainsString($needle, $register);
        }
        $this->assertStringContainsString('GRAVEL service account', $register);
        $this->assertStringNotContainsString('Write-Host $plainPassword', $register);
        $this->assertDoesNotMatchRegularExpression('/-Password\s+["\'][^"\']+["\']/i', $register);

        foreach ([
            'GravelBackupCommon.ps1',
            'Get-GravelBackupPolicy',
            'MaximumBackupAgeHours',
            'No verified backup found',
            'Invalid backup folder',
            'Get-GravelFreeBytes',
            'Test-GravelDiskSpace',
            'is not accessible',
            'Test-GravelRestoreInProgress',
            'Get-ScheduledTask',
            'LogonType',
            'logon type',
            'when the account is logged off',
            'GRAVEL backup diagnostics OK',
            'GRAVEL backup diagnostics found',
        ] as $needle) {
            $this->assertStringContainsString($needle, $diagnostics);
        }
    }

    public function test_recovery_documentation_covers_manifest_retention_destinations_and_procedures(): void
    {
        $docs = $this->source('deployment/windows/NETWORK-RECOVERY.md');
        $edition = $this->source('deployment/windows/NETWORK-EDITION.md');
        $package = $this->source('deployment/windows/NETWORK-PACKAGE.md');
        $packageValidator = $this->source('deployment/windows/Test-GravelNetworkPackage.ps1');

        foreach ([
            'Backup Architecture',
            'Backup Policy File',
            'Scheduled Daily Backups',
            'Backup Destinations',
            'Strict Backup Manifest',
            'Retention Behaviour',
            'Restore Safety',
            'Recovery Diagnostics',
            'Recovery Procedures',
            'Failed PostgreSQL Service',
            'Damaged Database',
            'Failed Application Update',
            'Credential Handling',
            'Automated Test Evidence vs Live Verification',
            'Backup Confidentiality',
            'Restrictive backup ACL',
            'NTFS',
            'password logon',
            'logged off',
            'external_backup_root',
            'offsite_backup_root',
            'rclone',
            'Replacement Computer Recovery',
            'Restore-GravelReplacement.ps1',
            'same computer, same Windows account',
            'same computer, recreated account',
            'replacement computer, same account name',
            'replacement computer, different account',
            'APP_KEY',
            'Preserve',
            'Regenerate',
            'Re-provision',
            'backed-up postgres-password.xml',
            'no plaintext password',
        ] as $needle) {
            $this->assertStringContainsString($needle, $docs);
        }

        foreach ([
            'NETWORK-RECOVERY.md',
            'Register-GravelBackupTask.ps1',
            'Test-GravelBackup.ps1',
            'gravel-postgres.dump.partial',
            'maximum_backup_age_hours',
            'password logon',
            'restrictive ACL',
        ] as $needle) {
            $this->assertStringContainsString($needle, $edition);
        }

        foreach (['GravelBackupCommon.ps1', 'Register-GravelBackupTask.ps1', 'Test-GravelBackup.ps1', 'Restore-GravelReplacement.ps1', 'NETWORK-RECOVERY.md'] as $needle) {
            $this->assertStringContainsString($needle, $package);
            $this->assertStringContainsString($needle, $packageValidator);
        }
    }

    public function test_phase4_behavior_tests_pass_on_windows(): void
    {
        if (PHP_OS_FAMILY !== 'Windows') {
            $this->markTestSkipped('Phase 4 PowerShell behavior tests require Windows.');
        }
        $script = base_path('tests/windows/Test-GravelPhase4BackupRestore.ps1');
        $this->assertFileExists($script);
        $command = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File ' . escapeshellarg($script) . ' 2>&1';
        $output = [];
        $exitCode = 0;
        exec($command, $output, $exitCode);
        $text = implode("\n", $output);
        $this->assertSame(0, $exitCode, $text);
        $this->assertStringContainsString('ALL PASSED', $text);
    }
}
