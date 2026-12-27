# GRAVEL Phase 5 safe application update tests.
# Uses temporary fixtures, fake PHP and fake edition scripts. It never touches
# an installed GRAVEL, production data, PostgreSQL, or a live server.

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$winDir = Join-Path $repoRoot 'deployment\windows'
$applyScript = Join-Path $winDir 'Apply-GravelUpdate.ps1'
$generator = Join-Path $PSScriptRoot 'make-gravel-release-fixture.php'
$repoPhp = Join-Path $repoRoot 'runtime\php\php.exe'
. (Join-Path $winDir 'GravelBackupCommon.ps1')

$script:passed = 0
$script:failed = 0
$script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-phase5-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $script:tmp | Out-Null

$fakeEnvNames = @('GRAVEL_TEST_LOG', 'GRAVEL_FAKE_BACKUP_FAIL', 'GRAVEL_FAKE_MIGRATE_FAIL', 'GRAVEL_FAKE_VERIFY_FAIL', 'GRAVEL_FAKE_START_FAIL', 'GRAVEL_FAKE_RESTORE_FAIL')

function Clear-FakeEnv {
    foreach ($name in $fakeEnvNames) { Remove-Item "Env:\$name" -ErrorAction SilentlyContinue }
    $env:GRAVEL_TEST_LOG = Join-Path $script:tmp ('call-log-' + [guid]::NewGuid().ToString('N') + '.log')
}

function Assert-True {
    param([bool]$Condition, [string]$Name)
    if ($Condition) {
        $script:passed++
        Write-Host "  PASS: $Name"
    } else {
        $script:failed++
        Write-Host "  FAIL: $Name"
        throw "Assertion failed: $Name"
    }
}

function Assert-Throws {
    param([scriptblock]$Block, [string]$Pattern, [string]$Name)
    $threw = $false
    $message = ''
    try { & $Block | Out-Null } catch { $threw = $true; $message = $_.Exception.Message }
    if (-not $threw) {
        $script:failed++
        Write-Host "  FAIL: $Name (no error thrown)"
        throw "Assertion failed: $Name"
    }
    if ($message -notmatch $Pattern) {
        $script:failed++
        Write-Host "  FAIL: $Name (unexpected error: $message)"
        throw "Assertion failed: $Name"
    }
    $script:passed++
    Write-Host "  PASS: $Name"
}

function Get-LogText {
    if (Test-Path -LiteralPath $env:GRAVEL_TEST_LOG) { return [System.IO.File]::ReadAllText($env:GRAVEL_TEST_LOG) }
    return ''
}

function New-ReleaseFixture {
    param([string]$Root, [string]$Edition, [string]$Version, [string]$Secret, [string]$Mode = 'ok')
    $dir = Join-Path $script:tmp 'releases'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $output = & $repoPhp $generator $dir $Edition $Version $Secret $Mode
    if ($LASTEXITCODE -ne 0) { throw "Release fixture generator failed for $Edition $Version $Mode" }
    return (($output -join "`n") | ConvertFrom-Json)
}

function Write-FakeEditionScripts {
    param([string]$ScriptRoot, [string]$Edition)
    New-Item -ItemType Directory -Force -Path $ScriptRoot | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $ScriptRoot 'GravelBackupCommon.ps1'), "# fixture placeholder`n")
    $stopBody = @'
param([string]$DataRoot = '', [string]$AppRoot = '')
if ($env:GRAVEL_TEST_LOG) { Add-Content -LiteralPath $env:GRAVEL_TEST_LOG -Value "STOP|DataRoot=$DataRoot|AppRoot=$AppRoot" }
exit 0
'@
    $startBody = @'
param(
    [string]$AppRoot = '',
    [string]$DataRoot = '',
    [switch]$NoBrowser,
    [string]$PostgresServiceName = ''
)
if ($env:GRAVEL_TEST_LOG) { Add-Content -LiteralPath $env:GRAVEL_TEST_LOG -Value "START|AppRoot=$AppRoot|DataRoot=$DataRoot" }
if ($env:GRAVEL_FAKE_START_FAIL -eq '1') { Write-Error 'Simulated health check failure'; exit 1 }
exit 0
'@
    $restoreBody = @'
param(
    [string]$BackupDirectory = '',
    [string]$AppRoot = '',
    [string]$DataRoot = '',
    [switch]$Force,
    [switch]$LockHeldByUpdate,
    [string]$PgRestorePath = '',
    [string]$PgDumpPath = '',
    [string]$PsqlPath = '',
    [string]$PostgresServiceName = ''
)
$line = "RESTORE|BackupDirectory=$BackupDirectory|AppRoot=$AppRoot|DataRoot=$DataRoot|Force=$Force|LockHeldByUpdate=$LockHeldByUpdate"
if ($env:GRAVEL_TEST_LOG) { Add-Content -LiteralPath $env:GRAVEL_TEST_LOG -Value $line }
if ($env:GRAVEL_FAKE_RESTORE_FAIL -eq '1') { Write-Error 'Simulated restore failure'; exit 1 }
exit 0
'@
    if ($Edition -eq 'offline') {
        $backupBody = @'
param(
    [string]$AppRoot = '',
    [string]$DataRoot = '',
    [switch]$LockHeldByUpdate
)
if ($env:GRAVEL_TEST_LOG) { Add-Content -LiteralPath $env:GRAVEL_TEST_LOG -Value "BACKUP|AppRoot=$AppRoot|DataRoot=$DataRoot|LockHeldByUpdate=$LockHeldByUpdate" }
$version = (Get-Content -LiteralPath (Join-Path $AppRoot 'GRAVEL_VERSION') -Raw).Trim()
$backupRoot = Join-Path $DataRoot 'Backups'
$backupDir = Join-Path $backupRoot ('backup-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path (Join-Path $backupDir 'Data'), (Join-Path $backupDir 'Storage') | Out-Null
Copy-Item -LiteralPath (Join-Path $DataRoot '.env') -Destination (Join-Path $backupDir '.env') -Force
Copy-Item -LiteralPath (Join-Path $DataRoot 'Data\gravel.sqlite') -Destination (Join-Path $backupDir 'Data\gravel.sqlite') -Force
Copy-Item -Path (Join-Path $DataRoot 'Storage\*') -Destination (Join-Path $backupDir 'Storage') -Recurse -Force -ErrorAction SilentlyContinue
$dbHash = (Get-FileHash -LiteralPath (Join-Path $backupDir 'Data\gravel.sqlite') -Algorithm SHA256).Hash.ToLowerInvariant()
$envHash = (Get-FileHash -LiteralPath (Join-Path $backupDir '.env') -Algorithm SHA256).Hash.ToLowerInvariant()
$lines = @('Product=GRAVEL', "Version=$version", "DatabaseSha256=$dbHash", "EnvSha256=$envHash")
[System.IO.File]::WriteAllLines((Join-Path $backupDir 'BACKUP-MANIFEST.txt'), $lines)
if ($env:GRAVEL_FAKE_BACKUP_FAIL -eq '1') {
    Remove-Item -LiteralPath $backupDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Error 'Simulated backup failure'
    exit 1
}
Write-Output $backupDir
exit 0
'@
    } else {
        $backupBody = @'
param(
    [string]$AppRoot = '',
    [string]$DataRoot = '',
    [switch]$LockAlreadyHeld,
    [switch]$NoWebStackControl,
    [switch]$NoRetention,
    [string]$PostgresServiceName = '',
    [string]$PgDumpPath = '',
    [string]$PgRestorePath = '',
    [string]$PsqlPath = ''
)
if ($env:GRAVEL_TEST_LOG) { Add-Content -LiteralPath $env:GRAVEL_TEST_LOG -Value "BACKUP|AppRoot=$AppRoot|DataRoot=$DataRoot|LockAlreadyHeld=$LockAlreadyHeld|NoWebStackControl=$NoWebStackControl" }
$version = (Get-Content -LiteralPath (Join-Path $AppRoot 'GRAVEL_VERSION') -Raw).Trim()
$backupRoot = Join-Path $DataRoot 'Backups'
$backupDir = Join-Path $backupRoot ('backup-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path (Join-Path $backupDir 'Storage') | Out-Null
Copy-Item -LiteralPath (Join-Path $DataRoot '.env') -Destination (Join-Path $backupDir '.env') -Force
Copy-Item -LiteralPath (Join-Path $DataRoot 'network.json') -Destination (Join-Path $backupDir 'network.json') -Force
Copy-Item -LiteralPath (Join-Path $DataRoot 'Secrets\postgres-password.xml') -Destination (Join-Path $backupDir 'postgres-password.xml') -Force
Copy-Item -Path (Join-Path $DataRoot 'Storage\*') -Destination (Join-Path $backupDir 'Storage') -Recurse -Force -ErrorAction SilentlyContinue
$dump = Join-Path $backupDir 'gravel-postgres.dump'
[System.IO.File]::WriteAllText($dump, 'PGDMP-FAKE-DUMP-CONTENT')
$storageCount = @(Get-ChildItem -LiteralPath (Join-Path $backupDir 'Storage') -Recurse -File -ErrorAction SilentlyContinue).Count
$network = Get-Content -LiteralPath (Join-Path $DataRoot 'network.json') -Raw | ConvertFrom-Json
$values = [ordered]@{
    Product             = 'GRAVEL'
    Edition             = 'network-postgresql'
    ManifestVersion     = '2'
    Status              = 'complete'
    BackupId            = (Split-Path -Leaf $backupDir)
    Created             = [DateTimeOffset]::UtcNow.ToString('o')
    Version             = $version
    PostgreSQLVersion   = '16.16'
    DatabaseHost        = [string]$network.database_host
    DatabasePort        = [string]$network.database_port
    DatabaseName        = [string]$network.database_name
    Database            = ("{0}:{1}/{2}" -f $network.database_host, $network.database_port, $network.database_name)
    DatabaseDump        = 'gravel-postgres.dump'
    DumpSizeBytes       = [string](Get-Item -LiteralPath $dump).Length
    DumpSha256          = (Get-FileHash -LiteralPath $dump -Algorithm SHA256).Hash.ToLowerInvariant()
    EnvSha256           = (Get-FileHash -LiteralPath (Join-Path $backupDir '.env') -Algorithm SHA256).Hash.ToLowerInvariant()
    NetworkConfigSha256 = (Get-FileHash -LiteralPath (Join-Path $backupDir 'network.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    SecretSha256        = (Get-FileHash -LiteralPath (Join-Path $backupDir 'postgres-password.xml') -Algorithm SHA256).Hash.ToLowerInvariant()
    StorageFiles        = [string]$storageCount
    Contents            = '.env, network.json, postgres-password.xml, gravel-postgres.dump, Storage'
}
$lines = @()
foreach ($key in @('Product','Edition','ManifestVersion','Status','BackupId','Created','Version','PostgreSQLVersion','DatabaseHost','DatabasePort','DatabaseName','Database','DatabaseDump','DumpSizeBytes','DumpSha256','EnvSha256','NetworkConfigSha256','SecretSha256','StorageFiles','Contents')) {
    $lines += ($key + '=' + [string]$values[$key])
}
[System.IO.File]::WriteAllLines((Join-Path $backupDir 'BACKUP-MANIFEST.txt'), $lines)
if ($env:GRAVEL_FAKE_BACKUP_FAIL -eq '1') {
    Remove-Item -LiteralPath $backupDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Error 'Simulated backup failure'
    exit 1
}
Write-Output $backupDir
exit 0
'@
    }
    $prefix = if ($Edition -eq 'network') { 'Network' } else { '' }
    [System.IO.File]::WriteAllText((Join-Path $ScriptRoot "Stop-Gravel$prefix.ps1"), $stopBody)
    [System.IO.File]::WriteAllText((Join-Path $ScriptRoot "Start-Gravel$prefix.ps1"), $startBody)
    [System.IO.File]::WriteAllText((Join-Path $ScriptRoot "Backup-Gravel$prefix.ps1"), $backupBody)
    [System.IO.File]::WriteAllText((Join-Path $ScriptRoot "Restore-Gravel$prefix.ps1"), $restoreBody)
}

function Write-FakePhp {
    param([string]$ToolsDir)
    New-Item -ItemType Directory -Force -Path $ToolsDir | Out-Null
    $path = Join-Path $ToolsDir 'fake-php.ps1'
    $body = @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
$action = ''
foreach ($arg in $Rest) {
    if ($arg -eq 'gravel:update-verify' -or $arg -eq 'migrate' -or $arg -eq 'optimize:clear') { $action = $arg; break }
}
$line = "PHP|action=$action|args=$($Rest -join ' ')|edition=$env:GRAVEL_EDITION|db=$env:DB_CONNECTION|dbname=$env:DB_DATABASE|dbpassword_set=$([bool]$env:DB_PASSWORD)"
if ($env:GRAVEL_TEST_LOG) { Add-Content -LiteralPath $env:GRAVEL_TEST_LOG -Value $line }
if ($action -eq 'gravel:update-verify' -and $env:GRAVEL_FAKE_VERIFY_FAIL -eq '1') { Write-Error 'Simulated signature failure'; exit 1 }
if ($action -eq 'migrate' -and $env:GRAVEL_FAKE_MIGRATE_FAIL -eq '1') { Write-Error 'Simulated migration failure'; exit 1 }
exit 0
'@
    [System.IO.File]::WriteAllText($path, $body, ([System.Text.UTF8Encoding]::new($false)))
    return $path
}

function New-EditionFixture {
    param([string]$Name, [string]$Edition)
    $root = Join-Path $script:tmp $Name
    $app = Join-Path $root 'app'
    $data = Join-Path $root 'data'
    $scriptRoot = Join-Path $app 'deployment\windows'
    New-Item -ItemType Directory -Force -Path $app, (Join-Path $app 'app\Fixture'), (Join-Path $app 'public\build'), (Join-Path $app 'runtime\php'), $data, (Join-Path $data 'Backups\existing-backup'), (Join-Path $data 'Storage\receipts'), (Join-Path $data 'Data'), (Join-Path $data 'Secrets'), (Join-Path $data 'Logs') | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $app 'GRAVEL_VERSION'), "1.0.0`n")
    [System.IO.File]::WriteAllText((Join-Path $app 'artisan'), "<?php // old artisan`n")
    [System.IO.File]::WriteAllText((Join-Path $app 'composer.json'), '{"name":"old"}')
    [System.IO.File]::WriteAllText((Join-Path $app 'app\Fixture\Old.php'), "<?php // old code`n")
    [System.IO.File]::WriteAllText((Join-Path $app 'public\build\manifest.json'), '{"old":true}')
    [System.IO.File]::WriteAllText((Join-Path $data '.env'), "APP_NAME=GRAVEL`nAPP_KEY=base64:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=`nINVENTOROS_INSTALLED=`"true`"`n")
    [System.IO.File]::WriteAllText((Join-Path $data 'Storage\receipts\receipt-1.pdf'), 'customer-receipt-data')
    [System.IO.File]::WriteAllText((Join-Path $data 'Backups\existing-backup\marker.txt'), 'keep-existing-backup')
    $secretPath = Join-Path $data 'Secrets\postgres-password.xml'
    if ($Edition -eq 'offline') {
        [System.IO.File]::WriteAllText((Join-Path $data 'Data\gravel.sqlite'), 'SQLITE-CUSTOMER-DATA')
    } else {
        (ConvertTo-SecureString 'fixture-app-password' -AsPlainText -Force) | Export-Clixml -LiteralPath $secretPath
        $network = [ordered]@{
            database_host = '127.0.0.1'
            database_port = 5432
            database_name = 'gravel'
            database_user = 'gravel_app'
            password_file = $secretPath
            backup_database_user = 'gravel_backup'
            backup_password_file = (Join-Path $data 'Secrets\postgres-backup-password.xml')
            maintenance_database_user = 'gravel_maint'
            maintenance_password_file = (Join-Path $data 'Secrets\postgres-maintenance-password.xml')
            lan_url = 'https://gravel.home.arpa'
            tailscale_url = ''
            public_url = 'https://gravel.home.arpa'
        }
        [System.IO.File]::WriteAllText((Join-Path $data 'network.json'), ($network | ConvertTo-Json -Depth 4) + "`n", ([System.Text.UTF8Encoding]::new($false)))
        $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        foreach ($directory in @($data, (Join-Path $data 'Secrets'))) {
            & icacls.exe $directory '/inheritance:r' '/grant:r' "*${currentSid}:(OI)(CI)F" 'SYSTEM:(OI)(CI)F' '/Q' | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "Test fixture ACL setup failed for $directory" }
        }
    }
    Write-FakeEditionScripts -ScriptRoot $scriptRoot -Edition $Edition
    $fakePhp = Write-FakePhp -ToolsDir (Join-Path $root 'tools')
    return [pscustomobject]@{
        Root = $root; AppRoot = $app; DataRoot = $data; ScriptRoot = $scriptRoot; FakePhp = $fakePhp
        EnvPath = (Join-Path $data '.env'); DatabasePath = (Join-Path $data 'Data\gravel.sqlite')
        StoragePath = (Join-Path $data 'Storage\receipts\receipt-1.pdf'); ExistingBackupPath = (Join-Path $data 'Backups\existing-backup\marker.txt')
        SecretPath = $secretPath; NetworkPath = (Join-Path $data 'network.json')
    }
}

function Invoke-Apply {
    param($Fixture, [string]$Edition, $Release, [switch]$PreflightOnly, [switch]$Force, [switch]$RollbackLast, [string]$PublicKey, [string]$ServiceAccount)
    $args = @{
        Edition = $Edition
        InstallRoot = $Fixture.AppRoot
        DataRoot = $Fixture.DataRoot
        PhpPath = $Fixture.FakePhp
        PublicKeyBase64 = $PublicKey
    }
    if ($ServiceAccount) { $args['ServiceAccount'] = $ServiceAccount }
    if ($RollbackLast) {
        $args['RollbackLast'] = $true
    } else {
        $args['ManifestPath'] = $Release.manifest_path
        $args['SignaturePath'] = $Release.signature_path
        $args['PackagePath'] = $Release.package_path
    }
    if ($PreflightOnly) { $args['PreflightOnly'] = $true }
    if ($Force) { $args['Force'] = $true }
    return & $applyScript @args
}

function Get-UpdateState {
    param($Fixture)
    $path = Join-Path $Fixture.DataRoot 'Updates\state.json'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    return (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json)
}

function Read-SharedValue {
    param([string]$Path, [string]$Name)
    return ((Get-Content -LiteralPath $path -Raw).Trim())
}

function New-OfflineBackupFixture {
    param($Fixture, [string]$RelativePath = 'Backups\manual-backup', [string]$Version = '1.0.0')
    $backupDir = Join-Path $Fixture.DataRoot $RelativePath
    New-Item -ItemType Directory -Force -Path (Join-Path $backupDir 'Storage'), (Join-Path $backupDir 'Data') | Out-Null
    Copy-Item -LiteralPath $Fixture.EnvPath -Destination (Join-Path $backupDir '.env') -Force
    Copy-Item -LiteralPath $Fixture.DatabasePath -Destination (Join-Path $backupDir 'Data\gravel.sqlite') -Force
    $dbHash = (Get-FileHash -LiteralPath (Join-Path $backupDir 'Data\gravel.sqlite') -Algorithm SHA256).Hash.ToLowerInvariant()
    $envHash = (Get-FileHash -LiteralPath (Join-Path $backupDir '.env') -Algorithm SHA256).Hash.ToLowerInvariant()
    [System.IO.File]::WriteAllLines((Join-Path $backupDir 'BACKUP-MANIFEST.txt'), @('Product=GRAVEL', "Version=$Version", "DatabaseSha256=$dbHash", "EnvSha256=$envHash"))
    return $backupDir
}

function Write-FakePostgresTools {
    param([string]$Root)
    $dir = Join-Path $Root 'fake-pg-tools'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $psql = Join-Path $dir 'psql.ps1'
    $dump = Join-Path $dir 'pg_dump.ps1'
    $restore = Join-Path $dir 'pg_restore.ps1'
    [System.IO.File]::WriteAllText($psql, @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
$db = ''
for ($i = 0; $i -lt $Rest.Count; $i++) { if ($Rest[$i] -eq '--dbname' -and $i + 1 -lt $Rest.Count) { $db = [string]$Rest[$i + 1]; $i++ } }
Write-Output ("16.16|" + $db)
exit 0
'@, ([System.Text.UTF8Encoding]::new($false)))
    [System.IO.File]::WriteAllText($dump, @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
$file = ''
for ($i = 0; $i -lt $Rest.Count; $i++) { if ($Rest[$i] -eq '--file' -and $i + 1 -lt $Rest.Count) { $file = [string]$Rest[$i + 1]; $i++ } }
if ($file) { [System.IO.File]::WriteAllText($file, 'PGDMP-FAKE-DUMP-CONTENT') }
exit 0
'@, ([System.Text.UTF8Encoding]::new($false)))
    [System.IO.File]::WriteAllText($restore, @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
Write-Output '; Archive created at fake'
exit 0
'@, ([System.Text.UTF8Encoding]::new($false)))
    return [pscustomobject]@{ Psql = $psql; PgDump = $dump; PgRestore = $restore }
}

function Run-Test {
    param([string]$Name, [scriptblock]$Body)
    Write-Host "TEST: $Name"
    try { & $Body } catch { if ($_.Exception.Message -notmatch '^Assertion failed:') { $script:failed++; Write-Host "  ERROR: $($_.Exception.Message)" } }
}

try {
    $offlineKeys = New-ReleaseFixture -Root $script:tmp -Edition 'offline' -Version '1.1.0' -Secret '-' -Mode 'ok'
    $offlineSecret = $offlineKeys.secret
    $offlinePublic = $offlineKeys.public
    $offlineRelease = $offlineKeys
    $offlineSecond = New-ReleaseFixture -Root $script:tmp -Edition 'offline' -Version '1.2.0' -Secret $offlineSecret -Mode 'ok'
    $offlineDowngrade = New-ReleaseFixture -Root $script:tmp -Edition 'offline' -Version '0.9.0' -Secret $offlineSecret -Mode 'ok'
    $offlineBadHash = New-ReleaseFixture -Root $script:tmp -Edition 'offline' -Version '1.3.0' -Secret $offlineSecret -Mode 'bad-runtime-hash'
    $offlineIncludeEnv = New-ReleaseFixture -Root $script:tmp -Edition 'offline' -Version '1.3.1' -Secret $offlineSecret -Mode 'include-env'
    $offlineVersionMismatch = New-ReleaseFixture -Root $script:tmp -Edition 'offline' -Version '1.3.2' -Secret $offlineSecret -Mode 'version-mismatch'
    $offlineMissingManifest = New-ReleaseFixture -Root $script:tmp -Edition 'offline' -Version '1.3.3' -Secret $offlineSecret -Mode 'missing-runtime-manifest'
    $offlineUnlistedFile = New-ReleaseFixture -Root $script:tmp -Edition 'offline' -Version '1.3.4' -Secret $offlineSecret -Mode 'unlisted-file'
    $offlineDuplicateEntry = New-ReleaseFixture -Root $script:tmp -Edition 'offline' -Version '1.3.5' -Secret $offlineSecret -Mode 'duplicate-entry'
    $requiredDeploymentFiles = @('GravelNetworkCommon.ps1', 'Watch-GravelPhpCgi.ps1', 'Start-GravelNetwork.ps1', 'Stop-GravelNetwork.ps1')
    $offlineMissingDeploymentFiles = @{}
    $offlineModifiedDeploymentFiles = @{}
    for ($i = 0; $i -lt $requiredDeploymentFiles.Count; $i++) {
        $deploymentName = $requiredDeploymentFiles[$i]
        $offlineMissingDeploymentFiles[$deploymentName] = New-ReleaseFixture -Root $script:tmp -Edition 'offline' -Version ('1.3.{0}' -f (6 + $i)) -Secret $offlineSecret -Mode ("missing-deployment-file:$deploymentName")
        $offlineModifiedDeploymentFiles[$deploymentName] = New-ReleaseFixture -Root $script:tmp -Edition 'offline' -Version ('1.4.{0}' -f $i) -Secret $offlineSecret -Mode ("modified-deployment-file:$deploymentName")
    }

    $networkKeys = New-ReleaseFixture -Root $script:tmp -Edition 'network' -Version '1.1.0' -Secret '-' -Mode 'ok'
    $networkSecret = $networkKeys.secret
    $networkPublic = $networkKeys.public
    $networkRelease = $networkKeys
    $networkMissingDeploymentFiles = @{}
    $networkModifiedDeploymentFiles = @{}
    for ($i = 0; $i -lt $requiredDeploymentFiles.Count; $i++) {
        $deploymentName = $requiredDeploymentFiles[$i]
        $networkMissingDeploymentFiles[$deploymentName] = New-ReleaseFixture -Root $script:tmp -Edition 'network' -Version ('1.3.{0}' -f (6 + $i)) -Secret $networkSecret -Mode ("missing-deployment-file:$deploymentName")
        $networkModifiedDeploymentFiles[$deploymentName] = New-ReleaseFixture -Root $script:tmp -Edition 'network' -Version ('1.4.{0}' -f $i) -Secret $networkSecret -Mode ("modified-deployment-file:$deploymentName")
    }

    Run-Test 'offline preflight does not modify files' {
        Clear-FakeEnv
        $fx = New-EditionFixture 'offline-preflight' 'offline'
        $before = Get-Content -LiteralPath (Join-Path $fx.AppRoot 'composer.json') -Raw
        $out = Invoke-Apply $fx 'offline' $offlineRelease -PreflightOnly -PublicKey $offlinePublic
        Assert-True ((Read-SharedValue (Join-Path $fx.AppRoot 'GRAVEL_VERSION') '') -eq '1.0.0') 'installed version is unchanged'
        Assert-True ((Get-Content -LiteralPath (Join-Path $fx.AppRoot 'composer.json') -Raw) -eq $before) 'application files are unchanged'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fx.DataRoot 'Updates\state.json'))) 'no update state is written'
        Assert-True ((Get-LogText) -notmatch 'BACKUP\|') 'no backup is taken during preflight'
    }

    Run-Test 'offline valid update applies files, preserves customer data, and records state' {
        Clear-FakeEnv
        $fx = New-EditionFixture 'offline-valid' 'offline'
        $envBefore = Get-Content -LiteralPath $fx.EnvPath -Raw
        $dbBefore = Get-Content -LiteralPath $fx.DatabasePath -Raw
        $receiptBefore = Get-Content -LiteralPath $fx.StoragePath -Raw
        $existingBefore = Get-Content -LiteralPath $fx.ExistingBackupPath -Raw
        Invoke-Apply $fx 'offline' $offlineRelease -Force -PublicKey $offlinePublic | Out-Null
        $state = Get-UpdateState $fx
        Assert-True ((Get-Content -LiteralPath (Join-Path $fx.AppRoot 'GRAVEL_VERSION') -Raw).Trim() -eq '1.1.0') 'new version marker installed'
        Assert-True (Test-Path -LiteralPath (Join-Path $fx.AppRoot 'app\Fixture\Marker.php')) 'new package file installed'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fx.AppRoot 'app\Fixture\Old.php'))) 'removed package file was cleared'
        Assert-True ((Get-Content -LiteralPath $fx.EnvPath -Raw) -eq $envBefore) '.env was preserved'
        Assert-True ((Get-Content -LiteralPath $fx.DatabasePath -Raw) -eq $dbBefore) 'SQLite data was preserved'
        Assert-True ((Get-Content -LiteralPath $fx.StoragePath -Raw) -eq $receiptBefore) 'Storage receipt was preserved'
        Assert-True ((Get-Content -LiteralPath $fx.ExistingBackupPath -Raw) -eq $existingBefore) 'existing backup was preserved'
        Assert-True ($state.phase -eq 'success' -and $state.in_progress -eq $false) 'state records success'
        Assert-True ($state.highest_applied_version -eq '1.1.0') 'replay floor updated'
        Assert-True (@($state.applied_versions) -contains '1.1.0') 'applied version recorded'
        Assert-True ($state.backup -and (Test-Path -LiteralPath $state.backup)) 'verified backup folder recorded'
        Assert-True (-not ($state.error)) 'no error recorded'
        $log = Get-LogText
        Assert-True ($log -match 'PHP\|action=migrate') 'migration ran'
        Assert-True ($log -match 'PHP\|action=optimize:clear') 'caches cleared'
        Assert-True ($log -match 'BACKUP\|') 'backup script ran'
        Assert-True ($log -match 'START\|') 'health check start ran'
        Assert-True ($log -notmatch 'RESTORE\|') 'no restore was needed'
        $updateLog = Get-Content -LiteralPath (Join-Path $fx.DataRoot 'Updates\update.log') -Raw
        Assert-True ($updateLog -match 'Update completed successfully') 'update log records success'
    }

    Run-Test 'wrong edition, downgrade, corrupt package, bad hash, forbidden path, and version mismatch are rejected' {
        Clear-FakeEnv
        $fx = New-EditionFixture 'offline-reject' 'offline'
        Assert-Throws { Invoke-Apply $fx 'offline' $networkRelease -Force -PublicKey $networkPublic } 'edition' 'network package rejected for offline edition'
        Assert-Throws { Invoke-Apply $fx 'offline' $offlineDowngrade -Force -PublicKey $offlinePublic } 'not newer|Downgrades' 'downgrade rejected'

        $corruptDir = Join-Path $script:tmp 'corrupt-package'
        New-Item -ItemType Directory -Force -Path $corruptDir | Out-Null
        $corrupt = Join-Path $corruptDir (Split-Path -Leaf $offlineRelease.package_path)
        Copy-Item -LiteralPath $offlineRelease.package_path -Destination $corrupt -Force
        [System.IO.File]::AppendAllText($corrupt, 'tampered')
        $corruptRelease = [pscustomobject]@{ manifest_path = $offlineRelease.manifest_path; signature_path = $offlineRelease.signature_path; package_path = $corrupt }
        Assert-Throws { Invoke-Apply $fx 'offline' $corruptRelease -Force -PublicKey $offlinePublic } 'checksum' 'corrupted package rejected'

        Assert-Throws { Invoke-Apply $fx 'offline' $offlineBadHash -Force -PublicKey $offlinePublic } 'runtime/manifest.json' 'runtime manifest hash mismatch rejected'
        Assert-Throws { Invoke-Apply $fx 'offline' $offlineIncludeEnv -Force -PublicKey $offlinePublic } 'forbidden path' 'package with .env rejected'
        Assert-Throws { Invoke-Apply $fx 'offline' $offlineVersionMismatch -Force -PublicKey $offlinePublic } 'GRAVEL_VERSION' 'version marker mismatch rejected'
        Assert-Throws { Invoke-Apply $fx 'offline' $offlineMissingManifest -Force -PublicKey $offlinePublic } 'runtime\\manifest.json|runtime/manifest.json|incomplete' 'missing runtime manifest rejected'
        Assert-Throws { Invoke-Apply $fx 'offline' $offlineUnlistedFile -Force -PublicKey $offlinePublic } 'not listed in runtime/manifest.json' 'unlisted installable package file rejected'
        Assert-Throws { Invoke-Apply $fx 'offline' $offlineDuplicateEntry -Force -PublicKey $offlinePublic } 'duplicate|collision' 'duplicate ZIP entry rejected'
        foreach ($deploymentName in $requiredDeploymentFiles) {
            Assert-Throws { Invoke-Apply $fx 'offline' $offlineMissingDeploymentFiles[$deploymentName] -Force -PublicKey $offlinePublic } 'incomplete|missing' "missing required deployment file $deploymentName rejected"
            Assert-Throws { Invoke-Apply $fx 'offline' $offlineModifiedDeploymentFiles[$deploymentName] -Force -PublicKey $offlinePublic } 'runtime/manifest.json' "modified required deployment file $deploymentName rejected"
        }

        Assert-True ((Read-SharedValue (Join-Path $fx.AppRoot 'GRAVEL_VERSION') '') -eq '1.0.0') 'no rejected package changed the version'
        Assert-True ((Read-SharedValue (Join-Path $fx.AppRoot 'composer.json') '') -eq '{"name":"old"}') 'no rejected package changed application files'
        Assert-True ((Get-LogText) -notmatch 'BACKUP\||STOP\||RESTORE\|') 'no backup, stop, or restore ran for rejected packages'

        $badSig = [pscustomobject]@{ manifest_path = $offlineRelease.manifest_path; signature_path = (Join-Path $script:tmp 'bad.sig'); package_path = $offlineRelease.package_path }
        [System.IO.File]::WriteAllText($badSig.signature_path, 'invalid-signature')
        $env:GRAVEL_FAKE_VERIFY_FAIL = '1'
        try {
            Assert-Throws { Invoke-Apply $fx 'offline' $badSig -Force -PublicKey $offlinePublic } 'verification failed|signature' 'PHP signature verification failure stops the update'
        } finally {
            Remove-Item Env:\GRAVEL_FAKE_VERIFY_FAIL -ErrorAction SilentlyContinue
        }
        Assert-True ((Read-SharedValue (Join-Path $fx.AppRoot 'GRAVEL_VERSION') '') -eq '1.0.0') 'failed verification changed no files'
        Assert-True ((Get-LogText) -notmatch 'BACKUP\|') 'no backup ran after failed verification'
    }

    Run-Test 'replay history rejects an already applied version' {
        Clear-FakeEnv
        $fx = New-EditionFixture 'offline-replay' 'offline'
        $updates = Join-Path $fx.DataRoot 'Updates'
        New-Item -ItemType Directory -Force -Path $updates | Out-Null
        $state = [ordered]@{ schema = 1; product = 'GRAVEL'; phase = 'success'; in_progress = $false; highest_applied_version = '1.1.0'; applied_versions = @('1.1.0') }
        [System.IO.File]::WriteAllText((Join-Path $updates 'state.json'), ($state | ConvertTo-Json -Depth 5) + "`n")
        Assert-Throws { Invoke-Apply $fx 'offline' $offlineRelease -Force -PublicKey $offlinePublic } 'Replays are refused' 'replay of highest applied version rejected'
    }

    Run-Test 'failed backup aborts before application files change' {
        Clear-FakeEnv
        $env:GRAVEL_FAKE_BACKUP_FAIL = '1'
        $fx = New-EditionFixture 'offline-backup-fail' 'offline'
        Assert-Throws { Invoke-Apply $fx 'offline' $offlineRelease -Force -PublicKey $offlinePublic } 'backup failed|backup' 'backup failure stops the update'
        $state = Get-UpdateState $fx
        Assert-True ((Read-SharedValue (Join-Path $fx.AppRoot 'GRAVEL_VERSION') '') -eq '1.0.0') 'version unchanged after backup failure'
        Assert-True (Test-Path -LiteralPath (Join-Path $fx.AppRoot 'app\Fixture\Old.php')) 'old files untouched after backup failure'
        Assert-True ($state.phase -eq 'failed' -and $state.in_progress -eq $false) 'state records failed attempt'
        Assert-True ((Get-LogText) -notmatch 'RESTORE\|') 'restore not called when nothing changed'
    }

    Run-Test 'failed migration rolls back application files and pre-update backup with data loss notice' {
        Clear-FakeEnv
        $env:GRAVEL_FAKE_MIGRATE_FAIL = '1'
        $fx = New-EditionFixture 'offline-migrate-fail' 'offline'
        Assert-Throws { Invoke-Apply $fx 'offline' $offlineRelease -Force -PublicKey $offlinePublic } 'previous version was restored|restored from backup' 'migration failure triggers rollback'
        $state = Get-UpdateState $fx
        Assert-True ((Read-SharedValue (Join-Path $fx.AppRoot 'GRAVEL_VERSION') '') -eq '1.0.0') 'old version restored'
        Assert-True (Test-Path -LiteralPath (Join-Path $fx.AppRoot 'app\Fixture\Old.php')) 'old application files restored'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fx.AppRoot 'app\Fixture\Marker.php'))) 'failed package files removed'
        Assert-True ($state.phase -eq 'rolled_back' -and $state.in_progress -eq $false) 'state records rolled_back'
        Assert-True ($state.data_loss_notice -match 'lose transactions') 'state includes data loss disclosure'
        Assert-True ($state.recovery -match 'lose transactions') 'recovery note includes data loss disclosure'
        Assert-True ($state.backup -and (Test-Path -LiteralPath $state.backup)) 'backup kept for audit'
        $log = Get-LogText
        Assert-True ($log -match 'RESTORE\|BackupDirectory=' + [regex]::Escape($state.backup)) 'edition restore ran with recorded backup'
        Assert-True ($log -match 'LockHeldByUpdate=True') 'rollback ran under the update lock'
        Assert-True ((Get-Content -LiteralPath $fx.EnvPath -Raw) -match 'APP_KEY=base64:AAAAAAAA') '.env still present'
        $updateLog = Get-Content -LiteralPath (Join-Path $fx.DataRoot 'Updates\update.log') -Raw
        Assert-True ($updateLog -match 'lose transactions') 'log discloses data loss risk'
    }

    Run-Test 'failed health check rolls back the update' {
        Clear-FakeEnv
        $env:GRAVEL_FAKE_START_FAIL = '1'
        $fx = New-EditionFixture 'offline-health-fail' 'offline'
        Assert-Throws { Invoke-Apply $fx 'offline' $offlineRelease -Force -PublicKey $offlinePublic } 'restored from backup' 'health check failure triggers rollback'
        $state = Get-UpdateState $fx
        Assert-True ($state.phase -eq 'rolled_back') 'health failure state is rolled_back'
        Assert-True ((Read-SharedValue (Join-Path $fx.AppRoot 'GRAVEL_VERSION') '') -eq '1.0.0') 'version rolled back after health failure'
        Assert-True ((Get-LogText) -match 'RESTORE\|') 'restore script ran after health failure'
    }

    Run-Test 'failed restore is reported honestly with manual recovery details' {
        Clear-FakeEnv
        $env:GRAVEL_FAKE_MIGRATE_FAIL = '1'
        $env:GRAVEL_FAKE_RESTORE_FAIL = '1'
        $fx = New-EditionFixture 'offline-restore-fail' 'offline'
        Assert-Throws { Invoke-Apply $fx 'offline' $offlineRelease -Force -PublicKey $offlinePublic } 'automatic recovery also failed|manual' 'restore failure is reported'
        $state = Get-UpdateState $fx
        Assert-True ($state.phase -eq 'rollback_failed' -and $state.in_progress -eq $false) 'state records rollback_failed'
        Assert-True ($state.recovery -match 'manually' -and $state.recovery -match 'lose transactions') 'manual recovery instructions include data loss notice'
        Assert-True ($state.backup -and (Test-Path -LiteralPath $state.backup)) 'backup remains for manual recovery'
    }

    Run-Test 'concurrent update and backup locks are refused' {
        Clear-FakeEnv
        $fx = New-EditionFixture 'offline-locks' 'offline'
        $updates = Join-Path $fx.DataRoot 'Updates'
        New-Item -ItemType Directory -Force -Path $updates | Out-Null
        $lockPath = Join-Path $updates '.update.lock'
        [System.IO.File]::WriteAllText($lockPath, "PID=$PID`nStartedUtc=$([DateTimeOffset]::UtcNow.ToString('o'))`n")
        try {
            Assert-Throws { Invoke-Apply $fx 'offline' $offlineRelease -Force -PublicKey $offlinePublic } 'already running|in progress' 'active update lock refuses a second update'
        } finally {
            Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
        }
        $backupLock = Join-Path $fx.DataRoot 'Backups\.backup.lock'
        [System.IO.File]::WriteAllText($backupLock, "PID=$PID`nStartedUtc=$([DateTimeOffset]::UtcNow.ToString('o'))`n")
        try {
            Assert-Throws { Invoke-Apply $fx 'offline' $offlineRelease -Force -PublicKey $offlinePublic } 'backup is in progress' 'active backup lock refuses update'
        } finally {
            Remove-Item -LiteralPath $backupLock -Force -ErrorAction SilentlyContinue
        }
        Assert-True ((Get-LogText) -notmatch 'BACKUP\|') 'no backup ran under lock conflict'
    }

    Run-Test 'backup and restore scripts refuse to run while an update is in progress' {
        Clear-FakeEnv
        $fx = New-EditionFixture 'offline-script-locks' 'offline'
        $updates = Join-Path $fx.DataRoot 'Updates'
        New-Item -ItemType Directory -Force -Path $updates | Out-Null
        $lockPath = Join-Path $updates '.update.lock'
        [System.IO.File]::WriteAllText($lockPath, "PID=$PID`nStartedUtc=$([DateTimeOffset]::UtcNow.ToString('o'))`n")
        try {
            Assert-Throws { & (Join-Path $winDir 'Backup-Gravel.ps1') -AppRoot $fx.AppRoot -DataRoot $fx.DataRoot } 'update is in progress' 'offline backup refuses during update'
            Assert-Throws { & (Join-Path $winDir 'Restore-Gravel.ps1') -BackupDirectory (Join-Path $fx.DataRoot 'Backups\missing') -AppRoot $fx.AppRoot -DataRoot $fx.DataRoot -Force } 'update is in progress' 'offline restore refuses during update'
            Assert-Throws { & (Join-Path $winDir 'Restore-GravelNetwork.ps1') -BackupDirectory (Join-Path $fx.DataRoot 'Backups\missing') -AppRoot $fx.AppRoot -DataRoot $fx.DataRoot -Force } 'update is in progress' 'network restore refuses during update'
        } finally {
            Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
        }
    }

    Run-Test 'interrupted update is detected and -RollbackLast restores the recorded backup' {
        Clear-FakeEnv
        $fx = New-EditionFixture 'offline-interrupted' 'offline'
        $snapshot = Join-Path $fx.DataRoot 'Backups\AppVersions\manual-snapshot'
        New-Item -ItemType Directory -Force -Path $snapshot | Out-Null
        Copy-Item -Path (Join-Path $fx.AppRoot '*') -Destination $snapshot -Recurse -Force
        $backupDir = Join-Path $fx.DataRoot 'Backups\manual-backup'
        New-Item -ItemType Directory -Force -Path (Join-Path $backupDir 'Storage'), (Join-Path $backupDir 'Data') | Out-Null
        Copy-Item -LiteralPath $fx.EnvPath -Destination (Join-Path $backupDir '.env') -Force
        Copy-Item -LiteralPath $fx.DatabasePath -Destination (Join-Path $backupDir 'Data\gravel.sqlite') -Force
        $dbHash = (Get-FileHash -LiteralPath (Join-Path $backupDir 'Data\gravel.sqlite') -Algorithm SHA256).Hash.ToLowerInvariant()
        $envHash = (Get-FileHash -LiteralPath (Join-Path $backupDir '.env') -Algorithm SHA256).Hash.ToLowerInvariant()
        [System.IO.File]::WriteAllLines((Join-Path $backupDir 'BACKUP-MANIFEST.txt'), @('Product=GRAVEL', 'Version=1.0.0', "DatabaseSha256=$dbHash", "EnvSha256=$envHash"))
        $updates = Join-Path $fx.DataRoot 'Updates'
        New-Item -ItemType Directory -Force -Path $updates | Out-Null
        $state = [ordered]@{ schema = 1; product = 'GRAVEL'; edition = 'offline'; phase = 'applying'; in_progress = $true; from_version = '1.0.0'; to_version = '1.2.0'; backup = $backupDir; app_snapshot = $snapshot; highest_applied_version = $null; applied_versions = @() }
        [System.IO.File]::WriteAllText((Join-Path $updates 'state.json'), ($state | ConvertTo-Json -Depth 6) + "`n")

        Assert-Throws { Invoke-Apply $fx 'offline' $offlineSecond -Force -PublicKey $offlinePublic } 'interrupted|RollbackLast' 'new update refuses after interrupted run'
        $marked = Get-UpdateState $fx
        Assert-True ($marked.phase -eq 'interrupted' -and $marked.in_progress -eq $false) 'state marked interrupted'
        Invoke-Apply $fx 'offline' $null -RollbackLast -Force -PublicKey $offlinePublic | Out-Null
        $after = Get-UpdateState $fx
        Assert-True ($after.phase -eq 'rolled_back' -and $after.in_progress -eq $false) 'RollbackLast restores state'
        Assert-True ((Get-LogText) -match 'RESTORE\|BackupDirectory=' + [regex]::Escape($backupDir)) 'RollbackLast uses the recorded backup'
        Assert-True ($after.recovery -match 'lose transactions') 'RollbackLast reports data loss notice'
    }

    Run-Test 'network valid update applies files, preserves secrets and data, and records state' {
        Clear-FakeEnv
        $fx = New-EditionFixture 'network-valid' 'network'
        $envBefore = Get-Content -LiteralPath $fx.EnvPath -Raw
        $networkBefore = Get-Content -LiteralPath $fx.NetworkPath -Raw
        $secretBefore = (Get-FileHash -LiteralPath $fx.SecretPath -Algorithm SHA256).Hash
        $receiptBefore = Get-Content -LiteralPath $fx.StoragePath -Raw
        $existingBefore = Get-Content -LiteralPath $fx.ExistingBackupPath -Raw
        Invoke-Apply $fx 'network' $networkRelease -Force -PublicKey $networkPublic | Out-Null
        $state = Get-UpdateState $fx
        Assert-True ((Read-SharedValue (Join-Path $fx.AppRoot 'GRAVEL_VERSION') '') -eq '1.1.0') 'network version installed'
        Assert-True (Test-Path -LiteralPath (Join-Path $fx.AppRoot 'runtime\caddy\caddy.exe')) 'network runtime installed'
        Assert-True (Test-Path -LiteralPath (Join-Path $fx.AppRoot 'app\Fixture\Marker.php')) 'network package file installed'
        Assert-True ((Get-Content -LiteralPath $fx.EnvPath -Raw) -eq $envBefore) 'network .env preserved'
        Assert-True ((Get-Content -LiteralPath $fx.NetworkPath -Raw) -eq $networkBefore) 'network.json preserved'
        Assert-True ((Get-FileHash -LiteralPath $fx.SecretPath -Algorithm SHA256).Hash -eq $secretBefore) 'DPAPI secret file preserved'
        Assert-True ((Get-Content -LiteralPath $fx.StoragePath -Raw) -eq $receiptBefore) 'network Storage preserved'
        Assert-True ((Get-Content -LiteralPath $fx.ExistingBackupPath -Raw) -eq $existingBefore) 'existing network backup preserved'
        Assert-True ($state.phase -eq 'success' -and $state.highest_applied_version -eq '1.1.0') 'network state success'
        $log = Get-LogText
        Assert-True ($log -match 'PHP\|.*edition=network\|db=pgsql\|dbname=gravel\|dbpassword_set=True') 'network migration used pgsql and DPAPI credential'
        Assert-True ($log -match 'BACKUP\|.*LockAlreadyHeld=True.*NoWebStackControl=True') 'network backup received existing-lock authorization and did not restart the web stack'
        Assert-True ($log -match 'STOP\|' -and $log -match 'START\|') 'network server stopped and started'
        Assert-True ($log -notmatch 'RESTORE\|') 'no network restore was needed'
    }

    Run-Test 'network missing or modified required deployment file fails before stopping services or backup' {
        foreach ($deploymentName in $requiredDeploymentFiles) {
            Clear-FakeEnv
            $fx = New-EditionFixture ('network-missing-deployment-' + $deploymentName) 'network'
            Assert-Throws { Invoke-Apply $fx 'network' $networkMissingDeploymentFiles[$deploymentName] -Force -PublicKey $networkPublic } 'incomplete|missing' "network missing required deployment file $deploymentName rejected"
            Assert-True ((Read-SharedValue (Join-Path $fx.AppRoot 'composer.json') '') -eq '{"name":"old"}') "network missing deployment file $deploymentName leaves application files unchanged"
            Assert-True ((Get-LogText) -notmatch 'STOP\||BACKUP\||START\||RESTORE\|') "network missing deployment file $deploymentName fails before stopping services or taking backup"

            Clear-FakeEnv
            $fx2 = New-EditionFixture ('network-modified-deployment-' + $deploymentName) 'network'
            Assert-Throws { Invoke-Apply $fx2 'network' $networkModifiedDeploymentFiles[$deploymentName] -Force -PublicKey $networkPublic } 'runtime/manifest.json' "network modified required deployment file $deploymentName rejected"
            Assert-True ((Read-SharedValue (Join-Path $fx2.AppRoot 'composer.json') '') -eq '{"name":"old"}') "network modified deployment file $deploymentName leaves application files unchanged"
            Assert-True ((Get-LogText) -notmatch 'STOP\||BACKUP\||START\||RESTORE\|') "network modified deployment file $deploymentName fails before stopping services or taking backup"
        }
    }

    Run-Test 'network failed migration and failed health check trigger restore rollback' {
        Clear-FakeEnv
        $env:GRAVEL_FAKE_MIGRATE_FAIL = '1'
        $fx = New-EditionFixture 'network-migrate-fail' 'network'
        Assert-Throws { Invoke-Apply $fx 'network' $networkRelease -Force -PublicKey $networkPublic } 'restored from backup' 'network migration failure rolls back'
        $state = Get-UpdateState $fx
        Assert-True ($state.phase -eq 'rolled_back') 'network migration failure state'
        Assert-True ((Read-SharedValue (Join-Path $fx.AppRoot 'GRAVEL_VERSION') '') -eq '1.0.0') 'network version restored'
        Assert-True ((Get-LogText) -match 'RESTORE\|BackupDirectory=' + [regex]::Escape($state.backup)) 'network restore used recorded backup'
        Assert-True ($state.data_loss_notice -match 'lose transactions') 'network state has data loss notice'

        Clear-FakeEnv
        $env:GRAVEL_FAKE_START_FAIL = '1'
        $fx2 = New-EditionFixture 'network-health-fail' 'network'
        Assert-Throws { Invoke-Apply $fx2 'network' $networkRelease -Force -PublicKey $networkPublic } 'restored from backup' 'network health failure rolls back'
        $state2 = Get-UpdateState $fx2
        Assert-True ($state2.phase -eq 'rolled_back') 'network health failure state'
        Assert-True ((Get-LogText) -match 'RESTORE\|') 'network restore ran after health failure'
    }

    Run-Test 'real network backup refuses active update lock and honors existing-lock authorization' {
        Clear-FakeEnv
        $fx = New-EditionFixture 'network-real-backup-lock' 'network'
        (ConvertTo-SecureString 'fixture-backup-password' -AsPlainText -Force) | Export-Clixml -LiteralPath (Join-Path $fx.DataRoot 'Secrets\postgres-backup-password.xml')
        $tools = Write-FakePostgresTools $fx.Root
        $updates = Join-Path $fx.DataRoot 'Updates'
        New-Item -ItemType Directory -Force -Path $updates | Out-Null
        $lockPath = Join-Path $updates '.update.lock'
        [System.IO.File]::WriteAllText($lockPath, "PID=$PID`nStartedUtc=$([DateTimeOffset]::UtcNow.ToString('o'))`n")
        try {
            Assert-Throws {
                & (Join-Path $winDir 'Backup-GravelNetwork.ps1') -AppRoot $fx.AppRoot -DataRoot $fx.DataRoot -PgDumpPath $tools.PgDump -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -SkipServiceCheck -NoRetention -NoWebStackControl | Out-Null
            } 'update is in progress' 'real network backup refuses an active update lock'
            $bypassError = $null
            try {
                & (Join-Path $winDir 'Backup-GravelNetwork.ps1') -AppRoot $fx.AppRoot -DataRoot $fx.DataRoot -PgDumpPath $tools.PgDump -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -SkipServiceCheck -NoRetention -NoWebStackControl -LockAlreadyHeld | Out-Null
            } catch {
                $bypassError = $_.Exception.Message
            }
            Assert-True ($null -eq $bypassError -or $bypassError -notmatch 'update is in progress') 'real network backup runs past the lock check with -LockAlreadyHeld'
        } finally {
            Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
        }
    }

    Run-Test 'offline backup and restore release serialization locks on failure' {
        Clear-FakeEnv
        $fx = New-EditionFixture 'offline-lock-release' 'offline'
        Assert-Throws { & (Join-Path $winDir 'Backup-Gravel.ps1') -AppRoot $fx.AppRoot -DataRoot $fx.DataRoot } 'PHP runtime not found' 'offline backup fails without PHP runtime'
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelBackupLockPath $fx.DataRoot))) 'offline backup releases its backup lock after failure'

        New-Item -ItemType File -Force -Path (Join-Path $fx.AppRoot 'runtime\php\php.exe') | Out-Null
        $backupDir = New-OfflineBackupFixture $fx
        try {
            & (Join-Path $winDir 'Restore-Gravel.ps1') -BackupDirectory $backupDir -AppRoot $fx.AppRoot -DataRoot $fx.DataRoot -Force | Out-Null
        } catch { }
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelBackupLockPath $fx.DataRoot))) 'offline restore releases its backup lock after failure'
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelRestoreLockPath $fx.DataRoot))) 'offline restore releases its restore lock after failure'
    }

    Run-Test 'RollbackLast rejects wrong edition and unsafe state paths without restoring' {
        Clear-FakeEnv
        $fx = New-EditionFixture 'offline-rollback-unsafe' 'offline'
        $snapshot = Join-Path $fx.DataRoot 'Backups\AppVersions\rollback-snapshot'
        New-Item -ItemType Directory -Force -Path $snapshot | Out-Null
        Copy-Item -Path (Join-Path $fx.AppRoot '*') -Destination $snapshot -Recurse -Force
        $backupDir = New-OfflineBackupFixture $fx
        $updates = Join-Path $fx.DataRoot 'Updates'
        New-Item -ItemType Directory -Force -Path $updates | Out-Null
        $statePath = Join-Path $updates 'state.json'
        $baseState = [ordered]@{ schema = 1; product = 'GRAVEL'; edition = 'network'; phase = 'applying'; in_progress = $true; from_version = '1.0.0'; to_version = '1.1.0'; backup = $backupDir; app_snapshot = $snapshot }
        [System.IO.File]::WriteAllText($statePath, ($baseState | ConvertTo-Json -Depth 6) + "`n")
        Assert-Throws { Invoke-Apply $fx 'offline' $null -RollbackLast -Force -PublicKey $offlinePublic } 'does not match requested edition' 'RollbackLast rejects state for another edition'
        Assert-True ((Get-LogText) -notmatch 'RESTORE\|') 'wrong edition rollback does not restore'

        $outside = Join-Path $script:tmp 'outside-backup'
        New-Item -ItemType Directory -Force -Path $outside | Out-Null
        $unsafeState = [ordered]@{ schema = 1; product = 'GRAVEL'; edition = 'offline'; phase = 'applying'; in_progress = $true; from_version = '1.0.0'; to_version = '1.1.0'; backup = $outside; app_snapshot = $snapshot }
        [System.IO.File]::WriteAllText($statePath, ($unsafeState | ConvertTo-Json -Depth 6) + "`n")
        Assert-Throws { Invoke-Apply $fx 'offline' $null -RollbackLast -Force -PublicKey $offlinePublic } 'Rollback failed' 'RollbackLast rejects a backup path outside DataRoot\Backups'
        $afterUnsafe = Get-UpdateState $fx
        Assert-True ($afterUnsafe.recovery -match 'outside the permitted') 'unsafe rollback path is reported in recovery state'
        Assert-True ((Get-LogText) -notmatch 'RESTORE\|') 'unsafe rollback path is never sent to the restore script'
    }

    Run-Test 'RollbackLast handles a crash before backup or snapshot recording' {
        Clear-FakeEnv
        $fx = New-EditionFixture 'offline-incomplete-rollback' 'offline'
        $updates = Join-Path $fx.DataRoot 'Updates'
        New-Item -ItemType Directory -Force -Path $updates | Out-Null
        $state = [ordered]@{ schema = 1; product = 'GRAVEL'; edition = 'offline'; phase = 'backup'; in_progress = $true; from_version = '1.0.0'; to_version = '1.1.0'; backup = $null; app_snapshot = $null }
        [System.IO.File]::WriteAllText((Join-Path $updates 'state.json'), ($state | ConvertTo-Json -Depth 6) + "`n")
        Assert-Throws { Invoke-Apply $fx 'offline' $null -RollbackLast -Force -PublicKey $offlinePublic } 'may remain stopped|Start-Gravel' 'incomplete rollback reports manual server start'
        $after = Get-UpdateState $fx
        Assert-True ($after.phase -eq 'interrupted' -and $after.in_progress -eq $false) 'incomplete rollback marks state interrupted'
        Assert-True ($after.recovery -match 'Start-Gravel\.ps1' -and $after.recovery -match 'may remain stopped') 'incomplete rollback recovery includes manual start command'
        Assert-True ((Get-LogText) -notmatch 'RESTORE\|') 'incomplete rollback never restores arbitrary paths'
    }

    Run-Test 'RollbackLast verifies backup integrity and snapshot version before restore' {
        Clear-FakeEnv
        $fx = New-EditionFixture 'offline-tampered-rollback' 'offline'
        $snapshot = Join-Path $fx.DataRoot 'Backups\AppVersions\tampered-snapshot'
        New-Item -ItemType Directory -Force -Path $snapshot | Out-Null
        Copy-Item -Path (Join-Path $fx.AppRoot '*') -Destination $snapshot -Recurse -Force
        $backupDir = New-OfflineBackupFixture $fx
        [System.IO.File]::WriteAllText((Join-Path $backupDir 'Data\gravel.sqlite'), 'TAMPERED-CONTENT')
        $updates = Join-Path $fx.DataRoot 'Updates'
        New-Item -ItemType Directory -Force -Path $updates | Out-Null
        $statePath = Join-Path $updates 'state.json'
        $state = [ordered]@{ schema = 1; product = 'GRAVEL'; edition = 'offline'; phase = 'applying'; in_progress = $true; from_version = '1.0.0'; to_version = '1.1.0'; backup = $backupDir; app_snapshot = $snapshot }
        [System.IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 6) + "`n")
        Assert-Throws { Invoke-Apply $fx 'offline' $null -RollbackLast -Force -PublicKey $offlinePublic } 'Rollback failed' 'RollbackLast rejects a tampered backup'
        $afterBackup = Get-UpdateState $fx
        Assert-True ($afterBackup.recovery -match 'checksum') 'tampered backup checksum failure is reported'
        Assert-True ((Get-LogText) -notmatch 'RESTORE\|') 'tampered backup is never restored'

        $backup2 = New-OfflineBackupFixture $fx 'Backups\manual-backup-2'
        [System.IO.File]::WriteAllText((Join-Path $snapshot 'GRAVEL_VERSION'), "9.9.9`n")
        $state2 = [ordered]@{ schema = 1; product = 'GRAVEL'; edition = 'offline'; phase = 'applying'; in_progress = $true; from_version = '1.0.0'; to_version = '1.1.0'; backup = $backup2; app_snapshot = $snapshot }
        [System.IO.File]::WriteAllText($statePath, ($state2 | ConvertTo-Json -Depth 6) + "`n")
        Assert-Throws { Invoke-Apply $fx 'offline' $null -RollbackLast -Force -PublicKey $offlinePublic } 'Rollback failed' 'RollbackLast rejects a snapshot with the wrong version'
        $afterSnapshot = Get-UpdateState $fx
        Assert-True ($afterSnapshot.recovery -match 'snapshot version') 'snapshot version mismatch is reported'
        Assert-True ((Get-LogText) -notmatch 'RESTORE\|') 'snapshot version mismatch is never restored'
    }

    Run-Test 'network operator account mismatch fails before stopping services or taking backup' {
        Clear-FakeEnv
        $fx = New-EditionFixture 'network-operator-context' 'network'
        Assert-Throws { Invoke-Apply $fx 'network' $networkRelease -Force -PublicKey $networkPublic -ServiceAccount 'NT AUTHORITY\LOCAL SERVICE' } 'service account|elevated' 'network update rejects wrong operator account'
        Assert-True ((Get-LogText) -notmatch 'STOP\||BACKUP\|') 'operator context failure stops nothing and backs up nothing'
        Assert-True ((Read-SharedValue (Join-Path $fx.AppRoot 'GRAVEL_VERSION') '') -eq '1.0.0') 'operator context failure leaves version unchanged'
    }

    Run-Test 'backup failure plus restart failure reports that the server may remain stopped' {
        Clear-FakeEnv
        $env:GRAVEL_FAKE_BACKUP_FAIL = '1'
        $env:GRAVEL_FAKE_START_FAIL = '1'
        $fx = New-EditionFixture 'offline-restart-failure' 'offline'
        Assert-Throws { Invoke-Apply $fx 'offline' $offlineRelease -Force -PublicKey $offlinePublic } 'may remain stopped|Start-Gravel' 'restart failure is included in the update failure'
        $state = Get-UpdateState $fx
        Assert-True ($state.phase -eq 'failed' -and $state.in_progress -eq $false) 'restart failure still records failed state'
        Assert-True ($state.error -match 'may remain stopped' -and $state.recovery -match 'Start-Gravel\.ps1') 'state includes server may remain stopped and manual start command'
        Assert-True ($state.recovery -match 'Start-Gravel\.ps1') 'recovery names the edition start script'
    }

    Write-Host ''
    Write-Host "GRAVEL Phase 5 update tests: Passed=$script:passed Failed=$script:failed"
    if ($script:failed -gt 0) { exit 1 }
    Write-Host 'ALL PASSED'
    exit 0
} finally {
    Clear-FakeEnv
    Remove-Item -LiteralPath $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
}
