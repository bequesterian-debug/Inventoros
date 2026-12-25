# GRAVEL Phase 4 backup, restore, retention, and path safety tests.
# Uses temporary fixtures and fake PostgreSQL tools. It does not touch a live
# database, install PostgreSQL, or use real credentials.

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$winDir = Join-Path $repoRoot 'deployment\windows'
. (Join-Path $winDir 'GravelBackupCommon.ps1')
$backupScript = Join-Path $winDir 'Backup-GravelNetwork.ps1'
$restoreScript = Join-Path $winDir 'Restore-GravelNetwork.ps1'
$diagnosticScript = Join-Path $winDir 'Test-GravelBackup.ps1'
$registerScript = Join-Path $winDir 'Register-GravelBackupTask.ps1'
$replacementScript = Join-Path $winDir 'Restore-GravelReplacement.ps1'

$script:passed = 0
$script:failed = 0
$script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-phase4-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $script:tmp | Out-Null

$envNames = @(
    'GRAVEL_FAKE_LOG', 'GRAVEL_FAKE_PGDUMP_FAIL', 'GRAVEL_FAKE_PGRESTORE_LIST_FAIL',
    'GRAVEL_FAKE_PGRESTORE_FAIL', 'GRAVEL_FAKE_CREATE_FAIL', 'GRAVEL_FAKE_PROMOTE_FAIL',
    'GRAVEL_FAKE_GRANT_FAIL', 'GRAVEL_FAKE_APP_ACCESS_FAIL', 'GRAVEL_FAKE_PRIV_BAD',
    'GRAVEL_FAKE_VERSION_FAIL', 'GRAVEL_FAKE_TABLE_COUNT', 'GRAVEL_FAKE_ROLLBACK_RENAME_FAIL'
)

function Clear-FakeEnv {
    param([string]$LogPath)
    foreach ($name in $envNames) {
        Remove-Item "Env:\$name" -ErrorAction SilentlyContinue
    }
    if (-not [string]::IsNullOrWhiteSpace($LogPath)) {
        $env:GRAVEL_FAKE_LOG = $LogPath
        if (Test-Path -LiteralPath $LogPath) { Remove-Item -LiteralPath $LogPath -Force }
    }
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

function New-TestDir {
    param([string]$Name)
    $path = Join-Path $script:tmp $Name
    New-Item -ItemType Directory -Force -Path $path | Out-Null
    return $path
}

function New-FakeTools {
    param([string]$Root)
    $dir = Join-Path $Root 'faketools'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $psql = Join-Path $dir 'fake-psql.ps1'
    $pgDump = Join-Path $dir 'fake-pg_dump.ps1'
    $pgRestore = Join-Path $dir 'fake-pg_restore.ps1'
    $psqlText = @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
$command = $null
$username = ''
$dbname = ''
for ($i = 0; $i -lt $Rest.Count; $i++) {
    switch ($Rest[$i]) {
        '--command' { if ($i + 1 -lt $Rest.Count) { $command = $Rest[$i + 1]; $i++ } }
        '--username' { if ($i + 1 -lt $Rest.Count) { $username = $Rest[$i + 1]; $i++ } }
        '--dbname' { if ($i + 1 -lt $Rest.Count) { $dbname = $Rest[$i + 1]; $i++ } }
    }
}
$cmdText = if ($null -eq $command) { '' } else { ([string]$command) -replace "`r?`n", ' ' }
if ($env:GRAVEL_FAKE_LOG) {
    $line = "PSQL|user=$username|db=$dbname|cmd=$cmdText"
    Add-Content -LiteralPath $env:GRAVEL_FAKE_LOG -Value $line
}
if ($cmdText.Contains("current_setting('server_version')")) {
    if ($env:GRAVEL_FAKE_VERSION_FAIL -eq '1') { exit 1 }
    Write-Output ("16.16|" + $dbname)
    exit 0
}
if ($cmdText.Contains('information_schema.tables')) {
    $count = if ($env:GRAVEL_FAKE_TABLE_COUNT) { $env:GRAVEL_FAKE_TABLE_COUNT } else { '5' }
    Write-Output $count
    exit 0
}
if ($cmdText.Contains('has_database_privilege')) {
    if ($env:GRAVEL_FAKE_PRIV_BAD -eq '1') { Write-Output 'true|true|false|true|false' }
    else { Write-Output 'true|false|false|true|false' }
    exit 0
}
if ($cmdText.Contains('CREATE DATABASE')) {
    if ($env:GRAVEL_FAKE_CREATE_FAIL -eq '1') { exit 1 }
    exit 0
}
if ($cmdText.Contains('ALTER DATABASE') -and $cmdText.Contains('RENAME TO')) {
    if ($env:GRAVEL_FAKE_PROMOTE_FAIL -eq '1' -and $cmdText.Contains('_staging_') -and $cmdText -match 'RENAME TO "gravel"') { exit 1 }
    if ($env:GRAVEL_FAKE_ROLLBACK_RENAME_FAIL -eq '1' -and $cmdText -match 'ALTER DATABASE "gravel_prerestore_[^"]+" RENAME TO "gravel"') { exit 1 }
    exit 0
}
if ($cmdText.Contains('SELECT 1 FROM public.users LIMIT 0')) {
    if ($env:GRAVEL_FAKE_APP_ACCESS_FAIL -eq '1') { exit 1 }
    exit 0
}
if ($cmdText.Contains('GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES')) {
    if ($env:GRAVEL_FAKE_GRANT_FAIL -eq '1') { exit 1 }
    exit 0
}
exit 0
'@
    $pgDumpText = @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
$file = $null
for ($i = 0; $i -lt $Rest.Count; $i++) {
    if ($Rest[$i] -eq '--file' -and $i + 1 -lt $Rest.Count) { $file = $Rest[$i + 1]; $i++ }
}
if ($env:GRAVEL_FAKE_LOG) { Add-Content -LiteralPath $env:GRAVEL_FAKE_LOG -Value ("PGDUMP|file=$file") }
if (-not $file) { exit 2 }
if ($env:GRAVEL_FAKE_PGDUMP_FAIL -eq '1') {
    [System.IO.File]::WriteAllText($file, 'PARTIAL-DUMP')
    exit 1
}
[System.IO.File]::WriteAllText($file, 'PGDMP-FAKE-DUMP-CONTENT')
exit 0
'@
    $pgRestoreText = @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
$listMode = $false
$dbname = ''
$file = ''
for ($i = 0; $i -lt $Rest.Count; $i++) {
    $arg = [string]$Rest[$i]
    if ($arg -eq '--list') { $listMode = $true; if ($i + 1 -lt $Rest.Count) { $file = [string]$Rest[$i + 1]; $i++ }; continue }
    if ($arg -eq '--dbname' -and $i + 1 -lt $Rest.Count) { $dbname = [string]$Rest[$i + 1]; $i++; continue }
    if ($arg -notmatch '^-' -and $arg -notmatch '^--') { $file = $arg }
}
if ($env:GRAVEL_FAKE_LOG) {
    $mode = if ($listMode) { 'LIST' } else { 'RESTORE' }
    Add-Content -LiteralPath $env:GRAVEL_FAKE_LOG -Value ("PGRESTORE|$mode|db=$dbname|file=$file")
}
if ($listMode) {
    if ($env:GRAVEL_FAKE_PGRESTORE_LIST_FAIL -eq '1') { exit 1 }
    Write-Output '; Archive created at fake'
    exit 0
}
if ($env:GRAVEL_FAKE_PGRESTORE_FAIL -eq '1') { exit 1 }
exit 0
'@
    [System.IO.File]::WriteAllText($psql, $psqlText, ([System.Text.UTF8Encoding]::new($false)))
    [System.IO.File]::WriteAllText($pgDump, $pgDumpText, ([System.Text.UTF8Encoding]::new($false)))
    [System.IO.File]::WriteAllText($pgRestore, $pgRestoreText, ([System.Text.UTF8Encoding]::new($false)))
    return [pscustomobject]@{ Psql = $psql; PgDump = $pgDump; PgRestore = $pgRestore }
}

function New-BackupFixture {
    param(
        [string]$BackupRoot,
        [string]$Name,
        [DateTimeOffset]$Created = [DateTimeOffset]::UtcNow,
        [string]$Version = '1.0.0-test',
        [string]$DatabaseName = 'gravel',
        [string]$DatabaseHost = '127.0.0.1',
        [string]$DatabasePort = '5432',
        [string]$DumpContent = 'PGDMP-FAKE-DUMP-CONTENT',
        [string]$StorageContent = 'fixture-storage-file'
    )
    $dir = Join-Path $BackupRoot $Name
    New-Item -ItemType Directory -Force -Path (Join-Path $dir 'Storage') | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $dir '.env'), "APP_ENV=production`nAPP_KEY=base64:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=`n")
    $networkValues = [ordered]@{
        database_host             = $DatabaseHost
        database_port             = [int]$DatabasePort
        database_name             = $DatabaseName
        database_user             = 'gravel_app'
        backup_database_user      = 'gravel_backup'
        maintenance_database_user = 'gravel_maint'
        lan_url                   = 'https://gravel.home.arpa'
        tailscale_url             = ''
        public_url                = 'https://gravel.home.arpa'
    }
    [System.IO.File]::WriteAllText((Join-Path $dir 'network.json'), ($networkValues | ConvertTo-Json -Depth 4) + "`n", ([System.Text.UTF8Encoding]::new($false)))
    [System.IO.File]::WriteAllText((Join-Path $dir 'postgres-password.xml'), 'fixture-secret-xml')
    [System.IO.File]::WriteAllText((Join-Path $dir 'Storage\receipt.txt'), $StorageContent)
    $dumpFile = Join-Path $dir 'gravel-postgres.dump'
    [System.IO.File]::WriteAllText($dumpFile, $DumpContent)
    $storageCount = @(Get-ChildItem -LiteralPath (Join-Path $dir 'Storage') -Recurse -File).Count
    $values = [ordered]@{
        Product             = 'GRAVEL'
        Edition             = 'network-postgresql'
        ManifestVersion     = '2'
        Status              = 'complete'
        BackupId            = $Name
        Created             = $Created.ToUniversalTime().ToString('o')
        Version             = $Version
        PostgreSQLVersion   = '16.16'
        DatabaseHost        = $DatabaseHost
        DatabasePort        = $DatabasePort
        DatabaseName        = $DatabaseName
        Database            = "${DatabaseHost}:${DatabasePort}/${DatabaseName}"
        DatabaseDump        = 'gravel-postgres.dump'
        DumpSizeBytes       = [string](Get-Item -LiteralPath $dumpFile).Length
        DumpSha256          = Get-GravelFileSha256 $dumpFile
        EnvSha256           = Get-GravelFileSha256 (Join-Path $dir '.env')
        NetworkConfigSha256 = Get-GravelFileSha256 (Join-Path $dir 'network.json')
        SecretSha256        = Get-GravelFileSha256 (Join-Path $dir 'postgres-password.xml')
        StorageFiles        = [string]$storageCount
        Contents            = '.env, network.json, postgres-password.xml, gravel-postgres.dump, Storage'
    }
    [void](Write-GravelBackupManifest -BackupDirectory $dir -Values $values)
    return $dir
}

function New-StandardFixture {
    param([string]$Root, [switch]$WithLiveStorage)
    $app = Join-Path $Root 'app'
    $data = Join-Path $Root 'data'
    New-Item -ItemType Directory -Force -Path $app, (Join-Path $data 'Secrets'), (Join-Path $data 'Storage'), (Join-Path $data 'Backups'), (Join-Path $data 'Logs') | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $app 'GRAVEL_VERSION'), "1.0.0-test`n")
    [System.IO.File]::WriteAllText((Join-Path $data '.env'), "APP_ENV=production`nAPP_KEY=fixture-app-key-secret`n")
    [System.IO.File]::WriteAllText((Join-Path $data 'Storage\live.txt'), 'live-storage-file')
    $appSecret = Join-Path $data 'Secrets\postgres-password.xml'
    $backupSecret = Join-Path $data 'Secrets\postgres-backup-password.xml'
    $maintSecret = Join-Path $data 'Secrets\postgres-maintenance-password.xml'
    (ConvertTo-SecureString 'fixture-app-password' -AsPlainText -Force) | Export-Clixml -LiteralPath $appSecret
    (ConvertTo-SecureString 'fixture-backup-password' -AsPlainText -Force) | Export-Clixml -LiteralPath $backupSecret
    (ConvertTo-SecureString 'fixture-maint-password' -AsPlainText -Force) | Export-Clixml -LiteralPath $maintSecret
    $network = [ordered]@{
        database_host               = '127.0.0.1'
        database_port               = 5432
        database_name               = 'gravel'
        database_user               = 'gravel_app'
        password_file               = $appSecret
        backup_database_user        = 'gravel_backup'
        backup_password_file        = $backupSecret
        maintenance_database_user   = 'gravel_maint'
        maintenance_password_file   = $maintSecret
        lan_url                     = 'https://gravel.home.arpa'
        tailscale_url               = ''
        public_url                  = 'https://gravel.home.arpa'
    }
    [System.IO.File]::WriteAllText((Join-Path $data 'network.json'), ($network | ConvertTo-Json -Depth 4) + "`n", ([System.Text.UTF8Encoding]::new($false)))
    $current = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $sid = $current.User.Value
    foreach ($directory in @($data, (Join-Path $data 'Secrets'))) {
        & icacls.exe $directory '/inheritance:r' '/grant:r' "*${sid}:(OI)(CI)F" 'SYSTEM:(OI)(CI)F' '/Q' | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Test fixture ACL setup failed for $directory" }
    }
    return [pscustomobject]@{ Root = $Root; AppRoot = $app; DataRoot = $data; AppSecret = $appSecret; BackupSecret = $backupSecret; MaintSecret = $maintSecret }
}

function Run-Test {
    param([string]$Name, [scriptblock]$Body)
    Write-Host "TEST: $Name"
    try { & $Body } catch { if ($_.Exception.Message -notmatch '^Assertion failed:') { $script:failed++; Write-Host "  ERROR: $($_.Exception.Message)" } }
}

function Invoke-WithMoveItemFault {
    param([scriptblock]$FaultWhen, [scriptblock]$Body)
    $global:gravelRealMoveItem = Get-Command -Name Move-Item -CommandType Cmdlet
    $global:gravelMoveFault = $FaultWhen
    function global:Move-Item {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory = $true)][string]$LiteralPath,
            [Parameter(Mandatory = $true)][string]$Destination,
            [switch]$Force
        )
        if (& $global:gravelMoveFault $LiteralPath $Destination) {
            throw 'Simulated storage move failure'
        }
        if ($Force) {
            & $global:gravelRealMoveItem -LiteralPath $LiteralPath -Destination $Destination -Force
        } else {
            & $global:gravelRealMoveItem -LiteralPath $LiteralPath -Destination $Destination
        }
    }
    try {
        & $Body
    } finally {
        Remove-Item Function:\Move-Item -Force -ErrorAction SilentlyContinue
        $global:gravelRealMoveItem = $null
        $global:gravelMoveFault = $null
    }
}

try {
    $tools = New-FakeTools (New-TestDir 'tools')

    Run-Test 'safe backup roots and path containment' {
        Assert-True (Test-GravelPathWithin 'C:\Temp\broot\x' 'C:\Temp\broot') 'child path is within root'
        Assert-True (-not (Test-GravelPathWithin 'C:\Temp\broot2\x' 'C:\Temp\broot')) 'similar prefix is not within root'
        Assert-Throws { Assert-GravelSafeBackupRoot 'C:\' 'Root' } 'drive or filesystem root' 'drive root rejected'
        Assert-Throws { Assert-GravelSafeBackupRoot 'C:\Temp\..\outside' 'Root' } 'must not contain' 'path traversal rejected'
        Assert-Throws { Assert-GravelSafeBackupRoot 'relative\path' 'Root' } 'absolute path' 'relative backup root rejected'
        Assert-Throws { Assert-GravelSafeBackupRoot 'C:\Temp\sub\backup' 'Root' -ForbiddenRoot 'C:\Temp\sub' } 'protected folder' 'forbidden root rejected'
        Assert-True (Test-GravelDiskSpace 100 50 50) 'disk space exact reserve passes'
        Assert-True (-not (Test-GravelDiskSpace 99 50 50)) 'disk space below reserve fails'

        $junctionBase = New-TestDir 'junction-base'
        $junctionTarget = New-TestDir 'junction-target'
        $junctionPath = Join-Path $junctionBase 'backup-link'
        cmd /c mklink /J "$junctionPath" "$junctionTarget" | Out-Null
        Assert-True ($LASTEXITCODE -eq 0) 'test junction created'
        Assert-Throws { Assert-GravelSafeBackupRoot $junctionPath 'Root' } 'reparse point|junction' 'backup root junction rejected'
        $jRoot = Join-Path $junctionBase 'root'
        New-Item -ItemType Directory -Force -Path $jRoot | Out-Null
        [void](New-BackupFixture -BackupRoot $jRoot -Name 'newest' -Created ([DateTimeOffset]::UtcNow))
        [void](New-BackupFixture -BackupRoot $junctionTarget -Name 'old-target' -Created ([DateTimeOffset]::UtcNow.AddDays(-300)))
        $jLink = Join-Path $jRoot 'linked-backup'
        cmd /c mklink /J "$jLink" "$junctionTarget" | Out-Null
        Assert-Throws { Remove-GravelBackupDirectory -BackupDirectory $jLink -BackupRoot $jRoot } 'reparse point' 'retention deletion refuses junction child'
        [void](Invoke-GravelRetention -BackupRoot $jRoot -DataRoot (Join-Path $junctionBase 'data') -KeepCount 1 -KeepDays 0 -KeepWeekly 0 -PgRestorePath $tools.PgRestore)
        Assert-True (Test-Path -LiteralPath (Join-Path $junctionTarget 'old-target')) 'retention skips junction and keeps target data'
        Assert-True (Test-Path -LiteralPath (Join-Path $junctionTarget 'old-target\gravel-postgres.dump')) 'junction target files are untouched'
        cmd /c rmdir "$jLink" | Out-Null
        cmd /c rmdir "$junctionPath" | Out-Null
    }

    Run-Test 'manifest validation, checksum, corrupt and incomplete dumps' {
        $root = New-TestDir 'manifest\backups'
        $dir = New-BackupFixture -BackupRoot $root -Name '20260101-010101'
        $result = Test-GravelBackupSet -BackupDirectory $dir -PgRestorePath $tools.PgRestore
        Assert-True $result.IsValid 'valid backup set passes strict validation'

        $missingDir = New-BackupFixture -BackupRoot $root -Name '20260101-010102'
        $manifestPath = Join-Path $missingDir 'BACKUP-MANIFEST.txt'
        $text = [System.IO.File]::ReadAllText($manifestPath)
        [System.IO.File]::WriteAllText($manifestPath, ($text -replace "Status=complete\r?\n", ''))
        Assert-True (-not (Test-GravelBackupSet -BackupDirectory $missingDir).IsValid) 'missing required manifest key fails'

        $dupDir = New-BackupFixture -BackupRoot $root -Name '20260101-010103'
        $dupManifest = Join-Path $dupDir 'BACKUP-MANIFEST.txt'
        [System.IO.File]::AppendAllText($dupManifest, "Status=complete`n")
        Assert-True (-not (Test-GravelBackupSet -BackupDirectory $dupDir).IsValid) 'duplicate manifest key fails'

        $badIdDir = New-BackupFixture -BackupRoot $root -Name '20260101-010104'
        $badIdManifest = Join-Path $badIdDir 'BACKUP-MANIFEST.txt'
        [System.IO.File]::WriteAllText($badIdManifest, ([System.IO.File]::ReadAllText($badIdManifest) -replace 'BackupId=20260101-010104', 'BackupId=other-folder'))
        Assert-True (-not (Test-GravelBackupSet -BackupDirectory $badIdDir).IsValid) 'manifest BackupId mismatch fails'

        $traversalDir = New-BackupFixture -BackupRoot $root -Name '20260101-010105'
        $traversalManifest = Join-Path $traversalDir 'BACKUP-MANIFEST.txt'
        [System.IO.File]::WriteAllText($traversalManifest, ([System.IO.File]::ReadAllText($traversalManifest) -replace 'DatabaseDump=gravel-postgres.dump', 'DatabaseDump=..\evil.dump'))
        Assert-True (-not (Test-GravelBackupSet -BackupDirectory $traversalDir).IsValid) 'manifest dump path traversal fails'

        $hostDir = New-BackupFixture -BackupRoot $root -Name '20260101-010106'
        $hostManifest = Join-Path $hostDir 'BACKUP-MANIFEST.txt'
        [System.IO.File]::WriteAllText($hostManifest, ([System.IO.File]::ReadAllText($hostManifest) -replace 'DatabaseHost=127.0.0.1', 'DatabaseHost=0.0.0.0' -replace 'Database=127.0.0.1:', 'Database=0.0.0.0:'))
        Assert-True (-not (Test-GravelBackupSet -BackupDirectory $hostDir).IsValid) 'non-loopback manifest database identity fails'

        $checksumDir = New-BackupFixture -BackupRoot $root -Name '20260101-010107'
        [System.IO.File]::WriteAllText((Join-Path $checksumDir 'gravel-postgres.dump'), 'PGDMP-FAKE-DUMP-CONTENT-TAMPERED')
        $checksumResult = Test-GravelBackupSet -BackupDirectory $checksumDir -PgRestorePath $tools.PgRestore
        Assert-True (-not $checksumResult.IsValid) 'checksum mismatch rejected'
        Assert-True (($checksumResult.Errors -join '; ') -match 'checksum mismatch') 'checksum mismatch reported'

        $sizeDir = New-BackupFixture -BackupRoot $root -Name '20260101-010108'
        $sizeManifest = Join-Path $sizeDir 'BACKUP-MANIFEST.txt'
        [System.IO.File]::WriteAllText($sizeManifest, ([System.IO.File]::ReadAllText($sizeManifest) -replace 'DumpSizeBytes=\d+', 'DumpSizeBytes=999999'))
        Assert-True (-not (Test-GravelBackupSet -BackupDirectory $sizeDir).IsValid) 'dump size mismatch rejected'

        $missingDump = New-BackupFixture -BackupRoot $root -Name '20260101-010109'
        Remove-Item -LiteralPath (Join-Path $missingDump 'gravel-postgres.dump') -Force
        Assert-True (-not (Test-GravelBackupSet -BackupDirectory $missingDump).IsValid) 'missing dump rejected'

        $emptyDump = New-BackupFixture -BackupRoot $root -Name '20260101-010110'
        [System.IO.File]::WriteAllText((Join-Path $emptyDump 'gravel-postgres.dump'), '')
        Assert-True (-not (Test-GravelBackupSet -BackupDirectory $emptyDump).IsValid) 'empty dump rejected'

        Clear-FakeEnv
        $env:GRAVEL_FAKE_PGRESTORE_LIST_FAIL = '1'
        $listResult = Test-GravelBackupSet -BackupDirectory $dir -PgRestorePath $tools.PgRestore -RequirePgRestore
        Clear-FakeEnv
        Assert-True (-not $listResult.IsValid) 'pg_restore --list failure rejects corrupt dump'
        Assert-True (($listResult.Errors -join '; ') -match 'pg_restore') 'corrupt dump error mentions pg_restore'

        $missingStorage = New-BackupFixture -BackupRoot $root -Name '20260101-010111'
        Remove-Item -LiteralPath (Join-Path $missingStorage 'Storage') -Recurse -Force
        Assert-True (-not (Test-GravelBackupSet -BackupDirectory $missingStorage).IsValid) 'missing Storage rejected'
    }

    Run-Test 'retention rules, restore lock protection, and safe deletion' {
        $base = New-TestDir 'retention1'
        $dataRoot = Join-Path $base 'data'
        $root = Join-Path $dataRoot 'Backups'
        New-Item -ItemType Directory -Force -Path $root, (Join-Path $dataRoot 'Logs') | Out-Null
        [void](New-BackupFixture -BackupRoot $root -Name 'b0' -Created ([DateTimeOffset]::UtcNow))
        [void](New-BackupFixture -BackupRoot $root -Name 'b1' -Created ([DateTimeOffset]::UtcNow.AddDays(-1)))
        [void](New-BackupFixture -BackupRoot $root -Name 'b5' -Created ([DateTimeOffset]::UtcNow.AddDays(-5)))
        [void](New-BackupFixture -BackupRoot $root -Name 'b20' -Created ([DateTimeOffset]::UtcNow.AddDays(-20)))
        [void](New-BackupFixture -BackupRoot $root -Name 'b100' -Created ([DateTimeOffset]::UtcNow.AddDays(-100)))
        $result = Invoke-GravelRetention -BackupRoot $root -DataRoot $dataRoot -KeepCount 2 -KeepDays 10 -KeepWeekly 0 -PgRestorePath $tools.PgRestore
        Assert-True (Test-Path (Join-Path $root 'b0')) 'retention keeps newest verified backup'
        Assert-True (Test-Path (Join-Path $root 'b1')) 'retention keeps second backup by count'
        Assert-True (Test-Path (Join-Path $root 'b5')) 'retention keeps backup inside keep days'
        Assert-True (-not (Test-Path (Join-Path $root 'b20'))) 'retention deletes old backup beyond rules'
        Assert-True (-not (Test-Path (Join-Path $root 'b100'))) 'retention deletes very old backup'
        $logText = [System.IO.File]::ReadAllText((Join-Path $dataRoot 'Logs\backup.log'))
        Assert-True ($logText -match 'Retention deleted old verified backup') 'retention logs deletions'
        Assert-True ($result.Removed.Count -eq 2) 'retention result reports removed count'

        # Never delete newest even when count is one and everything else is old.
        $base2 = New-TestDir 'retention2'
        $data2 = Join-Path $base2 'data'
        $root2 = Join-Path $data2 'Backups'
        New-Item -ItemType Directory -Force -Path $root2, (Join-Path $data2 'Logs') | Out-Null
        [void](New-BackupFixture -BackupRoot $root2 -Name 'only-new' -Created ([DateTimeOffset]::UtcNow))
        [void](New-BackupFixture -BackupRoot $root2 -Name 'old-locked' -Created ([DateTimeOffset]::UtcNow.AddDays(-200)))
        [void](New-BackupFixture -BackupRoot $root2 -Name 'old-delete' -Created ([DateTimeOffset]::UtcNow.AddDays(-190)))
        [System.IO.File]::WriteAllText((Join-Path $root2 'old-locked\.restore-in-progress'), 'restore in progress')
        $invalidDir = Join-Path $root2 'old-invalid'
        New-Item -ItemType Directory -Force -Path $invalidDir | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $invalidDir 'BACKUP-MANIFEST.txt'), 'bad')
        [void](Invoke-GravelRetention -BackupRoot $root2 -DataRoot $data2 -KeepCount 1 -KeepDays 0 -KeepWeekly 0 -PgRestorePath $tools.PgRestore)
        Assert-True (Test-Path (Join-Path $root2 'only-new')) 'retention always keeps newest verified backup'
        Assert-True (Test-Path (Join-Path $root2 'old-locked')) 'retention skips backup marked restore in progress'
        Assert-True (-not (Test-Path (Join-Path $root2 'old-delete'))) 'retention deletes other old verified backup'
        Assert-True (Test-Path $invalidDir) 'retention keeps invalid backup for manual review'

        # Global restore lock protects an external-old backup too.
        $base3 = New-TestDir 'retention3'
        $data3 = Join-Path $base3 'data'
        $root3 = Join-Path $data3 'Backups'
        New-Item -ItemType Directory -Force -Path $root3, (Join-Path $data3 'Logs') | Out-Null
        [void](New-BackupFixture -BackupRoot $root3 -Name 'newest' -Created ([DateTimeOffset]::UtcNow))
        $locked = New-BackupFixture -BackupRoot $root3 -Name 'locked-global' -Created ([DateTimeOffset]::UtcNow.AddDays(-300))
        [void](New-BackupFixture -BackupRoot $root3 -Name 'old-remove' -Created ([DateTimeOffset]::UtcNow.AddDays(-250)))
        $restoreLock = Set-GravelRestoreLock -DataRoot $data3 -BackupDirectory $locked
        Assert-Throws { Invoke-GravelRetention -BackupRoot $root3 -DataRoot $data3 -KeepCount 1 -KeepDays 0 -KeepWeekly 0 -PgRestorePath $tools.PgRestore } 'A GRAVEL restore is in progress' 'retention aborts while restore lock is active'
        Assert-True (Test-Path $locked) 'restore-locked backup remains after retention abort'
        Assert-True (Test-Path (Join-Path $root3 'old-remove')) 'retention deletes nothing during active restore'
        $logText3 = [System.IO.File]::ReadAllText((Join-Path $data3 'Logs\backup.log'))
        Assert-True ($logText3 -match 'Retention aborted: a GRAVEL restore is in progress') 'retention logs abort during restore'
        Clear-GravelRestoreLock -DataRoot $data3 -BackupDirectory $locked
        [void](Invoke-GravelRetention -BackupRoot $root3 -DataRoot $data3 -KeepCount 1 -KeepDays 0 -KeepWeekly 0 -PgRestorePath $tools.PgRestore)
        Assert-True (-not (Test-Path (Join-Path $root3 'old-remove'))) 'retention resumes after restore lock is cleared'
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelBackupLockPath $data3))) 'retention releases backup lock after success'

        $baseLock = New-TestDir 'retention-lock'
        $dataLock = Join-Path $baseLock 'data'
        $rootLock = Join-Path $dataLock 'Backups'
        New-Item -ItemType Directory -Force -Path $rootLock, (Join-Path $dataLock 'Logs') | Out-Null
        [void](New-BackupFixture -BackupRoot $rootLock -Name 'keep' -Created ([DateTimeOffset]::UtcNow))
        $activeLock = Enter-GravelBackupLock $dataLock
        try {
            Assert-Throws { Invoke-GravelRetention -BackupRoot $rootLock -DataRoot $dataLock -KeepCount 1 -KeepDays 0 -KeepWeekly 0 -PgRestorePath $tools.PgRestore } 'already running' 'retention cannot overlap an active backup or restore lock'
        } finally {
            Exit-GravelBackupLock $activeLock
        }
        Assert-True (Test-Path (Join-Path $rootLock 'keep')) 'backup remains when retention is blocked by active lock'

        $outside = New-TestDir 'outside'
        Assert-Throws { Remove-GravelBackupDirectory -BackupDirectory $outside -BackupRoot $root2 -DataRoot $data2 } 'outside the designated backup root' 'deletion outside backup root rejected'
        Assert-Throws { Remove-GravelBackupDirectory -BackupDirectory $root2 -BackupRoot $root2 } 'backup root itself' 'deletion of backup root rejected'
        $nested = Join-Path $root2 'only-new\storage'
        Assert-Throws { Remove-GravelBackupDirectory -BackupDirectory $nested -BackupRoot $root2 } 'direct child' 'deletion of nested folder rejected'
    }

    Run-Test 'concurrent backup prevention and stale lock recovery' {
        $fixture = New-StandardFixture (New-TestDir 'concurrency')
        Clear-FakeEnv (Join-Path $fixture.Root 'ops.log')
        $lock = Enter-GravelBackupLock $fixture.DataRoot
        Assert-Throws { Enter-GravelBackupLock $fixture.DataRoot } 'already running' 'second backup lock is rejected'
        try {
            & $backupScript -AppRoot $fixture.AppRoot -DataRoot $fixture.DataRoot -PgDumpPath $tools.PgDump -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -SkipServiceCheck | Out-Null
            Assert-True $false 'backup with active lock should have thrown'
        } catch {
            Assert-True ($_.Exception.Message -match 'already running') 'backup script refuses to overlap active backup'
        }
        $backupDirs = @(Get-ChildItem -LiteralPath (Join-Path $fixture.DataRoot 'Backups') -Directory -ErrorAction SilentlyContinue)
        Assert-True ($backupDirs.Count -eq 0) 'blocked backup creates no partial folder'
        Exit-GravelBackupLock $lock
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelBackupLockPath $fixture.DataRoot))) 'released backup lock file is removed'
        $restoreFixture = New-StandardFixture (New-TestDir 'concurrency-restore')
        $someBackup = New-BackupFixture -BackupRoot (Join-Path $restoreFixture.DataRoot 'Backups') -Name 'active-restore'
        $restoreLock = Set-GravelRestoreLock -DataRoot $restoreFixture.DataRoot -BackupDirectory $someBackup
        try {
            Assert-Throws {
                & $backupScript -AppRoot $restoreFixture.AppRoot -DataRoot $restoreFixture.DataRoot -PgDumpPath $tools.PgDump -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -SkipServiceCheck | Out-Null
            } 'A GRAVEL restore is in progress' 'backup refuses to run while restore lock is active'
        } finally {
            Clear-GravelRestoreLock -DataRoot $restoreFixture.DataRoot -BackupDirectory $someBackup
        }
        Assert-True (@(Get-ChildItem -LiteralPath (Join-Path $restoreFixture.DataRoot 'Backups') -Directory).Count -eq 1) 'blocked backup during restore creates no backup folder'
        $stalePath = Get-GravelBackupLockPath $fixture.DataRoot
        [System.IO.File]::WriteAllText($stalePath, "PID=999999`nStartedUtc=$([DateTimeOffset]::UtcNow.ToString('o'))`n")
        $staleLock = Enter-GravelBackupLock $fixture.DataRoot
        Exit-GravelBackupLock $staleLock
        Assert-True $true 'stale backup lock is recovered'
    }

    Run-Test 'backup success with external and offsite copies' {
        $fixture = New-StandardFixture (New-TestDir 'backup-success')
        Clear-FakeEnv (Join-Path $fixture.Root 'ops.log')
        $external = New-TestDir 'backup-success-external'
        $offsite = New-TestDir 'backup-success-offsite'
        $output = & $backupScript -AppRoot $fixture.AppRoot -DataRoot $fixture.DataRoot -PgDumpPath $tools.PgDump -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -ExternalBackupRoot $external -OffsiteBackupRoot $offsite -SkipServiceCheck
        $backupDir = @($output | Where-Object { $_ -is [string] -and $_ -match 'Backups' })[-1]
        Assert-True (Test-Path -LiteralPath $backupDir) 'backup script creates local backup folder'
        $set = Test-GravelBackupSet -BackupDirectory $backupDir -PgRestorePath $tools.PgRestore -RequirePgRestore
        Assert-True $set.IsValid 'backup script output passes strict validation'
        Assert-True ($set.Manifest['PostgreSQLVersion'] -eq '16.16') 'manifest includes PostgreSQL server version'
        Assert-True ($set.Manifest['Version'] -eq '1.0.0-test') 'manifest includes GRAVEL version'
        Assert-True ([long]$set.Manifest['DumpSizeBytes'] -gt 0) 'manifest includes dump file size'
        Assert-True ($set.Manifest['DumpSha256'] -match '^[a-f0-9]{64}$') 'manifest includes dump SHA-256'
        Assert-True ($set.Manifest['Database'] -eq '127.0.0.1:5432/gravel') 'manifest includes database identity'
        Assert-True (Test-Path (Join-Path $external (Split-Path -Leaf $backupDir))) 'external backup copy exists'
        Assert-True (Test-Path (Join-Path $offsite (Split-Path -Leaf $backupDir))) 'offsite backup copy exists'
        $copySet = Test-GravelBackupSet -BackupDirectory (Join-Path $external (Split-Path -Leaf $backupDir)) -PgRestorePath $tools.PgRestore -RequirePgRestore
        Assert-True $copySet.IsValid 'external copy passes strict validation'
        [void](Assert-GravelBackupAcl $backupDir)
        [void](Assert-GravelBackupAcl (Join-Path $external (Split-Path -Leaf $backupDir)))
        [void](Assert-GravelBackupAcl (Join-Path $offsite (Split-Path -Leaf $backupDir)))
        Assert-True $true 'local, external, and offsite backup folders have restrictive ACLs'
        $aclCheck = Get-Acl -LiteralPath (Join-Path $backupDir 'Storage')
        $unexpectedAcl = @($aclCheck.Access | Where-Object {
            $sidText = $_.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
            $sidText -notin @(([System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value), 'S-1-5-18')
        })
        Assert-True ($aclCheck.AreAccessRulesProtected -and $unexpectedAcl.Count -eq 0) 'backup subfolder ACL removes inherited and external accounts'
        Assert-True ([System.IO.File]::ReadAllText((Join-Path $backupDir '.env')) -match 'fixture-app-key-secret') 'backup contains the protected .env copy'
        $manifestText = [System.IO.File]::ReadAllText((Join-Path $backupDir 'BACKUP-MANIFEST.txt'))
        Assert-True ($manifestText -notmatch 'fixture-app-key-secret|fixture-secret-xml|fixture-app-password') 'manifest does not contain secret values'
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelBackupLockPath $fixture.DataRoot))) 'backup lock released after success'
        $logText = [System.IO.File]::ReadAllText((Join-Path $fixture.DataRoot 'Logs\backup.log'))
        Assert-True ($logText -match 'Backup started') 'backup log records start'
        Assert-True ($logText -match 'Backup completed and verified') 'backup log records completion'
        Assert-True ($logText -match 'External backup root copy verified') 'backup log records external copy'
        Assert-True ($logText -notmatch 'fixture-app-password|fixture-backup-password|fixture-maint-password|fixture-app-key-secret') 'backup log contains no passwords or app keys'
    }

    Run-Test 'insufficient disk space and interrupted backup' {
        $fixture = New-StandardFixture (New-TestDir 'backup-disk')
        Clear-FakeEnv (Join-Path $fixture.Root 'ops.log')
        $policy = Get-GravelBackupPolicy -DataRoot $fixture.DataRoot
        $policy.MinimumFreeSpaceMB = 500000
        $policyPath = Join-Path $fixture.DataRoot 'backup-policy.json'
        [void](Save-GravelBackupPolicy -DataRoot $fixture.DataRoot -Policy $policy -PolicyPath $policyPath)
        Assert-Throws {
            & $backupScript -AppRoot $fixture.AppRoot -DataRoot $fixture.DataRoot -PgDumpPath $tools.PgDump -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -SkipServiceCheck | Out-Null
        } 'enough free disk space' 'backup aborts on insufficient disk space'
        Assert-True (@(Get-ChildItem -LiteralPath (Join-Path $fixture.DataRoot 'Backups') -Directory -ErrorAction SilentlyContinue).Count -eq 0) 'disk space failure creates no backup folder'
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelBackupLockPath $fixture.DataRoot))) 'disk space failure releases lock'

        $fixture2 = New-StandardFixture (New-TestDir 'backup-interrupt')
        Clear-FakeEnv (Join-Path $fixture2.Root 'ops.log')
        Remove-Item -LiteralPath (Join-Path $fixture2.DataRoot 'backup-policy.json') -ErrorAction SilentlyContinue
        $existing = New-BackupFixture -BackupRoot (Join-Path $fixture2.DataRoot 'Backups') -Name 'existing-valid'
        $env:GRAVEL_FAKE_PGDUMP_FAIL = '1'
        Assert-Throws {
            & $backupScript -AppRoot $fixture2.AppRoot -DataRoot $fixture2.DataRoot -PgDumpPath $tools.PgDump -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -SkipServiceCheck | Out-Null
        } 'pg_dump failed' 'interrupted pg_dump fails backup'
        Clear-FakeEnv
        $remaining = @(Get-ChildItem -LiteralPath (Join-Path $fixture2.DataRoot 'Backups') -Directory)
        Assert-True ($remaining.Count -eq 1 -and $remaining[0].Name -eq 'existing-valid') 'interrupted backup leaves no partial folder and keeps old backups'
        Assert-True (Test-Path -LiteralPath $existing) 'existing verified backup remains after interrupted backup'
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelBackupLockPath $fixture2.DataRoot))) 'interrupted backup releases lock'
        $failLog = [System.IO.File]::ReadAllText((Join-Path $fixture2.DataRoot 'Logs\backup.log'))
        Assert-True ($failLog -match 'Backup failed') 'interrupted backup logs failure'
        Assert-True ($failLog -notmatch 'fixture-app-password|fixture-backup-password|fixture-maint-password') 'failure log contains no passwords'
    }

    Run-Test 'restore staging, permission restoration, and successful cutover' {
        $fixture = New-StandardFixture (New-TestDir 'restore-ok')
        $opsLog = Join-Path $fixture.Root 'ops.log'
        Clear-FakeEnv $opsLog
        $backupDir = New-BackupFixture -BackupRoot (Join-Path $fixture.DataRoot 'Backups') -Name 'restore-source' -StorageContent 'restored-storage-file'
        $secretPaths = @((Join-Path $fixture.DataRoot '.env'), (Join-Path $fixture.DataRoot 'network.json'), $fixture.AppSecret, $fixture.BackupSecret, $fixture.MaintSecret)
        $beforeSecretHashes = @($secretPaths | ForEach-Object { Get-GravelFileSha256 $_ })
        & $restoreScript -BackupDirectory $backupDir -AppRoot $fixture.AppRoot -DataRoot $fixture.DataRoot -PsqlPath $tools.Psql -PgRestorePath $tools.PgRestore -PgDumpPath $tools.PgDump -SkipServiceCheck -Force
        $afterSecretHashes = @($secretPaths | ForEach-Object { Get-GravelFileSha256 $_ })
        Assert-True (($beforeSecretHashes -join ',') -eq ($afterSecretHashes -join ',')) 'restore preserves current .env, network.json, and DPAPI secret files intact'
        $appSecureAfter = Import-Clixml -LiteralPath $fixture.AppSecret
        $backupSecureAfter = Import-Clixml -LiteralPath $fixture.BackupSecret
        Assert-True (($appSecureAfter -is [System.Security.SecureString]) -and ($backupSecureAfter -is [System.Security.SecureString])) 'DPAPI credentials still decrypt under the service account after restore'
        $appSecureAfter = $null
        $backupSecureAfter = $null
        $ops = if (Test-Path -LiteralPath $opsLog) { [System.IO.File]::ReadAllText($opsLog) } else { '' }
        Assert-True ($ops -match 'CREATE DATABASE "gravel_staging_') 'restore creates a staging database'
        Assert-True ($ops -match 'PGRESTORE\|RESTORE\|db=gravel_staging_') 'restore loads dump into staging database'
        Assert-True ($ops -match 'GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO "gravel_app"') 'restore reapplies table grants'
        Assert-True ($ops -match 'ALTER DEFAULT PRIVILEGES FOR ROLE "gravel_maint" IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO "gravel_app"') 'restore reapplies default privileges'
        Assert-True ($ops -match 'has_database_privilege\(''gravel_app''') 'restore verifies application privileges'
        Assert-True ($ops -match 'PSQL\|user=gravel_app\|db=gravel_staging_.*SELECT 1 FROM public.users LIMIT 0') 'restore tests application role access on staging'
        Assert-True ($ops -match 'ALTER DATABASE "gravel" RENAME TO "gravel_prerestore_') 'restore renames live database to preserved old name'
        Assert-True ($ops -match 'ALTER DATABASE "gravel_staging_[^"]+" RENAME TO "gravel";') 'restore promotes staging database to live name'
        Assert-True (([System.IO.File]::ReadAllText((Join-Path $fixture.DataRoot 'Storage\receipt.txt'))) -eq 'restored-storage-file') 'restore swaps Storage from backup'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture.DataRoot 'Storage\live.txt'))) 'restore replaces old live Storage files'
        $oldStorage = @(Get-ChildItem -LiteralPath $fixture.DataRoot -Directory -Filter 'Storage.pre-restore-*')
        Assert-True ($oldStorage.Count -eq 1) 'old Storage is preserved'
        Assert-True (Test-Path -LiteralPath (Join-Path $oldStorage[0].FullName 'live.txt')) 'old Storage contains previous live files'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $backupDir '.restore-in-progress'))) 'restore marker is removed'
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelRestoreLockPath $fixture.DataRoot))) 'restore lock is removed'
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelBackupLockPath $fixture.DataRoot))) 'restore releases backup lock'
        Assert-True (@(Get-ChildItem -LiteralPath (Join-Path $fixture.DataRoot 'Backups') -Directory | Where-Object { $_.Name -ne 'restore-source' }).Count -ge 1) 'pre-restore safety backup was created'
        $logText = [System.IO.File]::ReadAllText((Join-Path $fixture.DataRoot 'Logs\backup.log'))
        Assert-True ($logText -match 'Pre-restore safety backup completed') 'restore log records pre-restore backup'
        Assert-True ($logText -match 'Restore completed') 'restore log records completion'
        Assert-True ($logText -notmatch 'fixture-app-password|fixture-backup-password|fixture-maint-password') 'restore log contains no passwords'
    }

    Run-Test 'restore rollback on failed cutover' {
        $fixture = New-StandardFixture (New-TestDir 'restore-rollback')
        $opsLog = Join-Path $fixture.Root 'ops.log'
        Clear-FakeEnv $opsLog
        $backupDir = New-BackupFixture -BackupRoot (Join-Path $fixture.DataRoot 'Backups') -Name 'rollback-source' -StorageContent 'should-not-stay'
        $env:GRAVEL_FAKE_PROMOTE_FAIL = '1'
        Assert-Throws {
            & $restoreScript -BackupDirectory $backupDir -AppRoot $fixture.AppRoot -DataRoot $fixture.DataRoot -PsqlPath $tools.Psql -PgRestorePath $tools.PgRestore -PgDumpPath $tools.PgDump -SkipServiceCheck -Force
        } 'Failed to promote staging' 'failed cutover throws restore error'
        Clear-FakeEnv
        $ops = [System.IO.File]::ReadAllText($opsLog)
        Assert-True ($ops -match 'ALTER DATABASE "gravel_prerestore_[^"]+" RENAME TO "gravel";') 'rollback restores old live database name'
        Assert-True ($ops -match 'DROP DATABASE IF EXISTS "gravel_staging_') 'rollback cleans up staging database'
        Assert-True (([System.IO.File]::ReadAllText((Join-Path $fixture.DataRoot 'Storage\live.txt'))) -eq 'live-storage-file') 'rollback keeps original Storage'
        Assert-True (@(Get-ChildItem -LiteralPath $fixture.DataRoot -Directory -Filter 'Storage.pre-restore-*').Count -eq 0) 'failed restore leaves no swapped storage folder'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $backupDir '.restore-in-progress'))) 'rollback removes restore marker'
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelRestoreLockPath $fixture.DataRoot))) 'rollback removes restore lock'
        $logText = [System.IO.File]::ReadAllText((Join-Path $fixture.DataRoot 'Logs\backup.log'))
        Assert-True ($logText -match 'Rolled back database') 'rollback is logged'
    }

    Run-Test 'restore rollback on storage switch failure, rename failure, and pre-restore backup failure' {
        $fixture = New-StandardFixture (New-TestDir 'restore-storage-fail2')
        $opsLog = Join-Path $fixture.Root 'ops.log'
        Clear-FakeEnv $opsLog
        $backupDir = New-BackupFixture -BackupRoot (Join-Path $fixture.DataRoot 'Backups') -Name 'storage-fail-source' -StorageContent 'new-storage-content'
        $thrown = $false
        $message = ''
        try {
            Invoke-WithMoveItemFault -FaultWhen { param($src, $dst) ($src -like '*Storage.restore-*') -and ($dst -like '*\Storage') } -Body {
                & $restoreScript -BackupDirectory $backupDir -AppRoot $fixture.AppRoot -DataRoot $fixture.DataRoot -PsqlPath $tools.Psql -PgRestorePath $tools.PgRestore -PgDumpPath $tools.PgDump -SkipServiceCheck -Force
            }
        } catch {
            $thrown = $true
            $message = $_.Exception.Message
        }
        Assert-True $thrown 'storage switch failure aborts restore after database promote'
        Assert-True ($message -match 'Simulated storage move failure') 'storage switch failure reports the move error'
        Assert-True (([System.IO.File]::ReadAllText((Join-Path $fixture.DataRoot 'Storage\live.txt'))) -eq 'live-storage-file') 'failed storage switch restores original live Storage'
        Assert-True (@(Get-ChildItem -LiteralPath $fixture.DataRoot -Directory | Where-Object { $_.Name -like 'Storage.*' }).Count -eq 0) 'failed storage switch leaves no staged or old Storage folders'
        $ops = if (Test-Path -LiteralPath $opsLog) { [System.IO.File]::ReadAllText($opsLog) } else { '' }
        Assert-True ($ops -match 'ALTER DATABASE "gravel" RENAME TO "gravel_prerestore_') 'storage failure happens after database rename'
        Assert-True ($ops -match 'ALTER DATABASE "gravel_prerestore_[^"]+" RENAME TO "gravel";') 'storage failure rolls back database name'
        Assert-True ($ops -match 'DROP DATABASE IF EXISTS "gravel_staging_') 'storage failure drops failed staging database'
        $logText = [System.IO.File]::ReadAllText((Join-Path $fixture.DataRoot 'Logs\backup.log'))
        Assert-True ($logText -match 'Rolled back Storage to the previous live folder') 'storage rollback is logged'
        Assert-True ($logText -match 'Rolled back database cutover to gravel') 'database cutover rollback is logged after storage failure'
        Assert-True (Test-Path -LiteralPath $backupDir) 'source backup remains after failed restore'
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelRestoreLockPath $fixture.DataRoot))) 'failed storage restore releases restore lock'

        $fixture2 = New-StandardFixture (New-TestDir 'restore-storage-first-fail')
        $opsLog2 = Join-Path $fixture2.Root 'ops.log'
        Clear-FakeEnv $opsLog2
        $backupDir2 = New-BackupFixture -BackupRoot (Join-Path $fixture2.DataRoot 'Backups') -Name 'storage-first-fail-source' -StorageContent 'new-storage-content'
        $thrown2 = $false
        try {
            Invoke-WithMoveItemFault -FaultWhen { param($src, $dst) ((Split-Path -Leaf $src) -eq 'Storage') -and ((Split-Path -Leaf $dst) -like 'Storage.pre-restore-*') } -Body {
                & $restoreScript -BackupDirectory $backupDir2 -AppRoot $fixture2.AppRoot -DataRoot $fixture2.DataRoot -PsqlPath $tools.Psql -PgRestorePath $tools.PgRestore -PgDumpPath $tools.PgDump -SkipServiceCheck -Force
            }
        } catch {
            $thrown2 = $true
        }
        Assert-True $thrown2 'failure of the first Storage move aborts restore after database promote'
        Assert-True (([System.IO.File]::ReadAllText((Join-Path $fixture2.DataRoot 'Storage\live.txt'))) -eq 'live-storage-file') 'first Storage move failure keeps live Storage in place'
        Assert-True (@(Get-ChildItem -LiteralPath $fixture2.DataRoot -Directory | Where-Object { $_.Name -like 'Storage.*' }).Count -eq 0) 'first Storage move failure leaves no extra Storage folders'
        $ops2 = [System.IO.File]::ReadAllText($opsLog2)
        Assert-True ($ops2 -match 'ALTER DATABASE "gravel_prerestore_[^"]+" RENAME TO "gravel";') 'first Storage move failure rolls back database name'

        $fixture3 = New-StandardFixture (New-TestDir 'restore-rename-rollback-fail')
        $opsLog3 = Join-Path $fixture3.Root 'ops.log'
        Clear-FakeEnv $opsLog3
        $backupDir3 = New-BackupFixture -BackupRoot (Join-Path $fixture3.DataRoot 'Backups') -Name 'rename-fail-source'
        $env:GRAVEL_FAKE_PROMOTE_FAIL = '1'
        $env:GRAVEL_FAKE_ROLLBACK_RENAME_FAIL = '1'
        Assert-Throws {
            & $restoreScript -BackupDirectory $backupDir3 -AppRoot $fixture3.AppRoot -DataRoot $fixture3.DataRoot -PsqlPath $tools.Psql -PgRestorePath $tools.PgRestore -PgDumpPath $tools.PgDump -SkipServiceCheck -Force
        } 'Failed to promote staging' 'failed promote throws even when rollback rename fails'
        Clear-FakeEnv
        $ops3 = [System.IO.File]::ReadAllText($opsLog3)
        Assert-True ($ops3 -match 'DROP DATABASE IF EXISTS "gravel_staging_') 'failed staging database is dropped after failed promote'
        Assert-True ($ops3 -notmatch 'DROP DATABASE IF EXISTS "gravel_prerestore_') 'rollback never drops the old database'
        $log3 = [System.IO.File]::ReadAllText((Join-Path $fixture3.DataRoot 'Logs\backup.log'))
        Assert-True ($log3 -match 'Previous database remains as gravel_prerestore_') 'failed rollback rename is logged with old database name'
        Assert-True (Test-Path -LiteralPath $backupDir3) 'source backup remains when rollback rename fails'
        $preBackup3 = @(Get-ChildItem -LiteralPath (Join-Path $fixture3.DataRoot 'Backups') -Directory | Where-Object { $_.Name -ne 'rename-fail-source' })
        Assert-True ($preBackup3.Count -ge 1 -and (Test-GravelBackupSet -BackupDirectory $preBackup3[0].FullName -PgRestorePath $tools.PgRestore -RequirePgRestore).IsValid) 'pre-restore safety backup remains valid after rollback rename failure'

        $fixture4 = New-StandardFixture (New-TestDir 'restore-prebackup-fail')
        Clear-FakeEnv (Join-Path $fixture4.Root 'ops.log')
        $existingBackup = New-BackupFixture -BackupRoot (Join-Path $fixture4.DataRoot 'Backups') -Name 'existing-valid'
        $sourceBackup = New-BackupFixture -BackupRoot (Join-Path $fixture4.DataRoot 'Backups') -Name 'restore-source-prebackup-fail'
        $env:GRAVEL_FAKE_PGDUMP_FAIL = '1'
        Assert-Throws {
            & $restoreScript -BackupDirectory $sourceBackup -AppRoot $fixture4.AppRoot -DataRoot $fixture4.DataRoot -PsqlPath $tools.Psql -PgRestorePath $tools.PgRestore -PgDumpPath $tools.PgDump -SkipServiceCheck -Force
        } 'pg_dump failed' 'restore aborts when pre-restore safety backup fails'
        Clear-FakeEnv
        $remainingDirs = @(Get-ChildItem -LiteralPath (Join-Path $fixture4.DataRoot 'Backups') -Directory | Sort-Object Name | ForEach-Object { $_.Name })
        Assert-True (($remainingDirs -join ',') -eq 'existing-valid,restore-source-prebackup-fail') 'failed pre-restore backup removes only its partial folder'
        Assert-True (Test-Path -LiteralPath $existingBackup) 'existing backup remains after pre-restore backup failure'
        Assert-True (([System.IO.File]::ReadAllText((Join-Path $fixture4.DataRoot 'Storage\live.txt'))) -eq 'live-storage-file') 'failed pre-restore backup leaves live Storage untouched'
        $ops4 = if (Test-Path -LiteralPath (Join-Path $fixture4.Root 'ops.log')) { [System.IO.File]::ReadAllText((Join-Path $fixture4.Root 'ops.log')) } else { '' }
        Assert-True ($ops4 -notmatch 'CREATE DATABASE') 'failed pre-restore backup never creates a staging database'
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelRestoreLockPath $fixture4.DataRoot))) 'failed pre-restore backup releases restore lock'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $sourceBackup '.restore-in-progress'))) 'failed pre-restore backup clears restore marker'
    }

    Run-Test 'restore rejects bad backup, wrong identity, unsafe path, and failed staging checks' {
        $fixture = New-StandardFixture (New-TestDir 'restore-reject')
        Clear-FakeEnv (Join-Path $fixture.Root 'ops.log')
        $backupDir = New-BackupFixture -BackupRoot (Join-Path $fixture.DataRoot 'Backups') -Name 'reject-source'
        $tampered = Join-Path $fixture.DataRoot 'Backups\tampered-source'
        [void](New-BackupFixture -BackupRoot (Join-Path $fixture.DataRoot 'Backups') -Name 'tampered-source')
        [System.IO.File]::WriteAllText((Join-Path $tampered 'gravel-postgres.dump'), 'TAMPERED')
        Assert-Throws { & $restoreScript -BackupDirectory $tampered -AppRoot $fixture.AppRoot -DataRoot $fixture.DataRoot -PsqlPath $tools.Psql -PgRestorePath $tools.PgRestore -PgDumpPath $tools.PgDump -SkipServiceCheck -Force } 'checksum mismatch' 'restore rejects checksum mismatch before work'
        Assert-Throws { & $restoreScript -BackupDirectory (Join-Path $backupDir '..\reject-source') -AppRoot $fixture.AppRoot -DataRoot $fixture.DataRoot -PsqlPath $tools.Psql -PgRestorePath $tools.PgRestore -PgDumpPath $tools.PgDump -SkipServiceCheck -Force } 'path traversal' 'restore rejects path traversal input'
        $wrongDb = New-BackupFixture -BackupRoot (Join-Path $fixture.DataRoot 'Backups') -Name 'wrong-db' -DatabaseName 'otherdb'
        Assert-Throws { & $restoreScript -BackupDirectory $wrongDb -AppRoot $fixture.AppRoot -DataRoot $fixture.DataRoot -PsqlPath $tools.Psql -PgRestorePath $tools.PgRestore -PgDumpPath $tools.PgDump -SkipServiceCheck -Force } 'does not match the live network profile' 'restore rejects wrong database identity'
        $wrongVersion = New-BackupFixture -BackupRoot (Join-Path $fixture.DataRoot 'Backups') -Name 'wrong-version' -Version '9.9.9'
        Assert-Throws { & $restoreScript -BackupDirectory $wrongVersion -AppRoot $fixture.AppRoot -DataRoot $fixture.DataRoot -PsqlPath $tools.Psql -PgRestorePath $tools.PgRestore -PgDumpPath $tools.PgDump -SkipServiceCheck -Force } 'does not match installed GRAVEL version' 'restore rejects version mismatch'
        $opsLog = Join-Path $fixture.Root 'ops.log'
        Clear-FakeEnv $opsLog
        $env:GRAVEL_FAKE_APP_ACCESS_FAIL = '1'
        Assert-Throws { & $restoreScript -BackupDirectory $backupDir -AppRoot $fixture.AppRoot -DataRoot $fixture.DataRoot -PsqlPath $tools.Psql -PgRestorePath $tools.PgRestore -PgDumpPath $tools.PgDump -SkipServiceCheck -Force } 'Application role access check failed' 'restore aborts when app role cannot access staging'
        Clear-FakeEnv
        $ops = [System.IO.File]::ReadAllText($opsLog)
        Assert-True ($ops -notmatch 'ALTER DATABASE "gravel" RENAME TO "gravel_prerestore_') 'failed app access leaves live database untouched'
        Assert-True ($ops -match 'DROP DATABASE IF EXISTS "gravel_staging_') 'failed app access drops staging database'
        Assert-True (([System.IO.File]::ReadAllText((Join-Path $fixture.DataRoot 'Storage\live.txt'))) -eq 'live-storage-file') 'failed app access leaves live Storage untouched'
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelRestoreLockPath $fixture.DataRoot))) 'failed pre-cutover restore releases restore lock'
        $env:GRAVEL_FAKE_PRIV_BAD = '1'
        Assert-Throws { & $restoreScript -BackupDirectory $backupDir -AppRoot $fixture.AppRoot -DataRoot $fixture.DataRoot -PsqlPath $tools.Psql -PgRestorePath $tools.PgRestore -PgDumpPath $tools.PgDump -SkipServiceCheck -Force } 'Staging privilege verification failed' 'restore rejects staging privilege drift'
        Clear-FakeEnv
    }

    Run-Test 'backup copy failure, drive loss, and Storage junction safety' {
        $fixture = New-StandardFixture (New-TestDir 'copy-failure')
        Clear-FakeEnv (Join-Path $fixture.Root 'ops.log')
        $oldLocal = New-BackupFixture -BackupRoot (Join-Path $fixture.DataRoot 'Backups') -Name 'existing-local' -Created ([DateTimeOffset]::UtcNow.AddHours(-1))
        $badExternal = Join-Path $fixture.Root 'bad-external-file'
        $badOffsite = Join-Path $fixture.Root 'bad-offsite-file'
        [System.IO.File]::WriteAllText($badExternal, 'file blocks folder creation')
        [System.IO.File]::WriteAllText($badOffsite, 'file blocks folder creation')
        $output = & $backupScript -AppRoot $fixture.AppRoot -DataRoot $fixture.DataRoot -PgDumpPath $tools.PgDump -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -ExternalBackupRoot $badExternal -OffsiteBackupRoot $badOffsite -SkipServiceCheck
        $newLocal = @($output | Where-Object { $_ -is [string] -and $_ -match 'Backups' })[-1]
        Assert-True (Test-Path -LiteralPath $newLocal) 'backup succeeds locally when external copy fails'
        Assert-True ((Test-GravelBackupSet -BackupDirectory $newLocal -PgRestorePath $tools.PgRestore -RequirePgRestore).IsValid) 'local backup stays verified after copy failures'
        Assert-True (Test-Path -LiteralPath $oldLocal) 'existing local backup is not deleted by external copy failure'
        $failureLog = [System.IO.File]::ReadAllText((Join-Path $fixture.DataRoot 'Logs\backup.log'))
        Assert-True ($failureLog -match 'External backup root copy failed') 'external copy failure is logged'
        Assert-True ($failureLog -match 'Offsite backup root copy failed') 'offsite copy failure is logged'
        Assert-True ($failureLog -match 'The local verified backup is still available') 'local backup availability is logged on copy failure'

        $driveFixture = New-StandardFixture (New-TestDir 'drive-disappears')
        Clear-FakeEnv (Join-Path $driveFixture.Root 'ops.log')
        $external = New-TestDir 'vanishing-external'
        $out1 = & $backupScript -AppRoot $driveFixture.AppRoot -DataRoot $driveFixture.DataRoot -PgDumpPath $tools.PgDump -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -ExternalBackupRoot $external -SkipServiceCheck
        $firstLocal = @($out1 | Where-Object { $_ -is [string] -and $_ -match 'Backups' })[-1]
        $firstLeaf = Split-Path -Leaf $firstLocal
        Assert-True (Test-Path -LiteralPath (Join-Path $external $firstLeaf)) 'external copy exists before drive loss'
        Remove-Item -LiteralPath $external -Recurse -Force
        [System.IO.File]::WriteAllText($external, 'drive is offline')
        $out2 = & $backupScript -AppRoot $driveFixture.AppRoot -DataRoot $driveFixture.DataRoot -PgDumpPath $tools.PgDump -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -ExternalBackupRoot $external -SkipServiceCheck
        $secondLocal = @($out2 | Where-Object { $_ -is [string] -and $_ -match 'Backups' })[-1]
        Assert-True ((Test-GravelBackupSet -BackupDirectory $secondLocal -PgRestorePath $tools.PgRestore -RequirePgRestore).IsValid) 'new local backup is valid after external drive disappears'
        Assert-True (Test-Path -LiteralPath $firstLocal) 'earlier local backup remains after external drive disappears'
        $driveLog = [System.IO.File]::ReadAllText((Join-Path $driveFixture.DataRoot 'Logs\backup.log'))
        Assert-True ($driveLog -match 'External backup root copy failed') 'disappeared external drive is logged'

        $copySrcRoot = New-TestDir 'copy-cleanup'
        $copySrc = New-BackupFixture -BackupRoot $copySrcRoot -Name 'copy-source'
        $destRoot = New-TestDir 'copy-cleanup-dest'
        Clear-FakeEnv
        $env:GRAVEL_FAKE_PGRESTORE_LIST_FAIL = '1'
        Assert-Throws { Copy-GravelBackupToRoot -BackupDirectory $copySrc -DestinationRoot $destRoot -Label 'Offsite backup root' -PgRestorePath $tools.PgRestore } 'failed verification' 'copy verification failure throws'
        Clear-FakeEnv
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $destRoot 'copy-source'))) 'failed copy target is removed from destination'
        Assert-True (Test-Path -LiteralPath (Join-Path $copySrc 'gravel-postgres.dump')) 'source backup remains after failed copy'

        $jFixture = New-StandardFixture (New-TestDir 'backup-storage-junction')
        Clear-FakeEnv (Join-Path $jFixture.Root 'ops.log')
        $jTarget = New-TestDir 'backup-storage-junction-target'
        $jLink = Join-Path $jFixture.DataRoot 'Storage\linked-storage'
        cmd /c mklink /J "$jLink" "$jTarget" | Out-Null
        Assert-Throws {
            & $backupScript -AppRoot $jFixture.AppRoot -DataRoot $jFixture.DataRoot -PgDumpPath $tools.PgDump -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -SkipServiceCheck | Out-Null
        } 'reparse point|junction' 'backup rejects a Storage junction before copying'
        Assert-True (@(Get-ChildItem -LiteralPath (Join-Path $jFixture.DataRoot 'Backups') -Directory -ErrorAction SilentlyContinue).Count -eq 0) 'Storage junction failure leaves no backup folder'
        Assert-True (-not (Test-Path -LiteralPath (Get-GravelBackupLockPath $jFixture.DataRoot))) 'Storage junction failure releases backup lock'
        cmd /c rmdir "$jLink" | Out-Null
    }

    Run-Test 'recovery diagnostics' {
        $fixture = New-StandardFixture (New-TestDir 'diagnostics')
        Clear-FakeEnv (Join-Path $fixture.Root 'ops.log')
        & $backupScript -AppRoot $fixture.AppRoot -DataRoot $fixture.DataRoot -PgDumpPath $tools.PgDump -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -SkipServiceCheck | Out-Null
        & $diagnosticScript -DataRoot $fixture.DataRoot -PgRestorePath $tools.PgRestore -SkipScheduledTaskCheck
        Assert-True $true 'diagnostics pass for a fresh verified backup'

        $oldFixture = New-StandardFixture (New-TestDir 'diagnostics-old')
        [void](New-BackupFixture -BackupRoot (Join-Path $oldFixture.DataRoot 'Backups') -Name 'old-only' -Created ([DateTimeOffset]::UtcNow.AddHours(-100)))
        Assert-Throws { & $diagnosticScript -DataRoot $oldFixture.DataRoot -PgRestorePath $tools.PgRestore -SkipScheduledTaskCheck } 'hours old' 'diagnostics fail on stale backup'

        $emptyFixture = New-StandardFixture (New-TestDir 'diagnostics-empty')
        Assert-Throws { & $diagnosticScript -DataRoot $emptyFixture.DataRoot -PgRestorePath $tools.PgRestore -SkipScheduledTaskCheck } 'No verified backup' 'diagnostics fail on missing backup'

        $badFixture = New-StandardFixture (New-TestDir 'diagnostics-bad')
        $badDir = New-BackupFixture -BackupRoot (Join-Path $badFixture.DataRoot 'Backups') -Name 'corrupt' -Created ([DateTimeOffset]::UtcNow)
        [System.IO.File]::WriteAllText((Join-Path $badDir 'gravel-postgres.dump'), 'CORRUPT')
        Assert-Throws { & $diagnosticScript -DataRoot $badFixture.DataRoot -PgRestorePath $tools.PgRestore -SkipScheduledTaskCheck } 'Invalid backup folder|No verified backup' 'diagnostics fail on corrupt backup'

        $destFixture = New-StandardFixture (New-TestDir 'diagnostics-dest')
        Clear-FakeEnv (Join-Path $destFixture.Root 'ops.log')
        & $backupScript -AppRoot $destFixture.AppRoot -DataRoot $destFixture.DataRoot -PgDumpPath $tools.PgDump -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -SkipServiceCheck | Out-Null
        $missingExternal = Join-Path $destFixture.Root 'missing-drive'
        Assert-Throws { & $diagnosticScript -DataRoot $destFixture.DataRoot -ExternalBackupRoot $missingExternal -PgRestorePath $tools.PgRestore -SkipScheduledTaskCheck } 'not accessible' 'diagnostics fail on inaccessible external destination'
    }

    Run-Test 'backup policy configuration and unsafe destination rejection' {
        $fixture = New-StandardFixture (New-TestDir 'policy')
        $external = New-TestDir 'policy-external'
        & $registerScript -DataRoot $fixture.DataRoot -PolicyOnly -BackupTime '03:15' -KeepCount 5 -KeepDays 20 -KeepWeekly 4 -MinimumFreeSpaceMB 100 -EstimatedBackupSizeMB 200 -MaximumBackupAgeHours 24 -ExternalBackupRoot $external | Out-Null
        $policy = Get-GravelBackupPolicy -DataRoot $fixture.DataRoot
        Assert-True ($policy.ScheduleTime -eq '03:15') 'policy stores daily backup time'
        Assert-True ($policy.RetentionKeepCount -eq 5 -and $policy.RetentionKeepDays -eq 20 -and $policy.RetentionKeepWeekly -eq 4) 'policy stores retention settings'
        Assert-True ($policy.MinimumFreeSpaceMB -eq 100 -and $policy.EstimatedBackupSizeMB -eq 200) 'policy stores disk space settings'
        Assert-True ($policy.MaximumBackupAgeHours -eq 24) 'policy stores maximum backup age'
        Assert-True ($policy.ExternalBackupRoot -ieq $external) 'policy stores external backup root'
        Assert-Throws { & $registerScript -DataRoot $fixture.DataRoot -PolicyOnly -BackupTime '25:00' | Out-Null } 'HH:mm' 'invalid daily backup time rejected'
        Assert-Throws { & $registerScript -DataRoot $fixture.DataRoot -PolicyOnly -ExternalBackupRoot '..\escape' | Out-Null } 'must not contain' 'path traversal external destination rejected'
        Assert-Throws { & $registerScript -DataRoot $fixture.DataRoot -PolicyOnly -ExternalBackupRoot (Join-Path $fixture.DataRoot 'inside') | Out-Null } 'protected folder' 'external destination inside DataRoot rejected'
        Assert-Throws { & $registerScript -DataRoot $fixture.DataRoot -PolicyOnly -ExternalBackupRoot 'relative\dest' | Out-Null } 'absolute path' 'relative external destination rejected'
    }
    Run-Test 'replacement computer recovery preflight, APP_KEY validation, and fresh credential helpers' {
        $root = New-TestDir 'replacement'
        $app = Join-Path $root 'app'
        New-Item -ItemType Directory -Force -Path $app | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $app 'GRAVEL_VERSION'), "1.0.0-test`n")
        $backupRoot = Join-Path $root 'backup-root'
        New-Item -ItemType Directory -Force -Path $backupRoot | Out-Null
        $backupDir = New-BackupFixture -BackupRoot $backupRoot -Name '20260101-120000'
        $newData = Join-Path $root 'new-data'
        $output = & $replacementScript -BackupDirectory $backupDir -AppRoot $app -DataRoot $newData -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -PreflightOnly 6>&1
        $preflightText = ($output -join "`n")
        Assert-True ($preflightText -match 'replacement recovery preflight OK') 'replacement preflight accepts a valid backup and new DataRoot'
        Assert-True (-not (Test-Path -LiteralPath $newData)) 'replacement preflight writes nothing to DataRoot'
        Assert-True ($preflightText -match 'APP_KEY') 'replacement preflight reports that APP_KEY is preserved'
        Assert-True ($preflightText -match 'not reused') 'replacement preflight reports that backed-up DPAPI XML is not reused'
        Assert-True ((Test-Path -LiteralPath (Join-Path $backupDir 'postgres-password.xml'))) 'source backup DPAPI XML remains untouched in backup'

        $existingFixture = New-StandardFixture (New-TestDir 'replacement-existing')
        Assert-Throws {
            & $replacementScript -BackupDirectory $backupDir -AppRoot $existingFixture.AppRoot -DataRoot $existingFixture.DataRoot -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -PreflightOnly
        } 'already contains a GRAVEL profile' 'replacement recovery refuses an existing DataRoot profile'

        $wrongVersionApp = Join-Path $root 'wrong-version-app'
        New-Item -ItemType Directory -Force -Path $wrongVersionApp | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $wrongVersionApp 'GRAVEL_VERSION'), "9.9.9`n")
        Assert-Throws {
            & $replacementScript -BackupDirectory $backupDir -AppRoot $wrongVersionApp -DataRoot (Join-Path $root 'other-data') -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -PreflightOnly
        } 'does not match installed GRAVEL version' 'replacement recovery rejects an installed version mismatch'

        $badKeyRoot = Join-Path $root 'bad-key-root'
        New-Item -ItemType Directory -Force -Path $badKeyRoot | Out-Null
        $badKeyBackup = New-BackupFixture -BackupRoot $badKeyRoot -Name 'bad-key'
        [System.IO.File]::WriteAllText((Join-Path $badKeyBackup '.env'), "APP_ENV=production`n")
        $badManifest = Join-Path $badKeyBackup 'BACKUP-MANIFEST.txt'
        $oldEnvHash = Get-GravelFileSha256 ($badKeyBackup + '\.env')
        $manifestText = [System.IO.File]::ReadAllText($badManifest)
        $manifestText = [regex]::Replace($manifestText, '(?m)^EnvSha256=.*$', "EnvSha256=$oldEnvHash")
        [System.IO.File]::WriteAllText($badManifest, $manifestText, ([System.Text.UTF8Encoding]::new($false)))
        Assert-Throws {
            & $replacementScript -BackupDirectory $badKeyBackup -AppRoot $app -DataRoot (Join-Path $root 'bad-key-data') -PgRestorePath $tools.PgRestore -PsqlPath $tools.Psql -PreflightOnly
        } 'missing APP_KEY' 'replacement recovery rejects a backup without APP_KEY'

        $validKeyDir = New-TestDir 'app-key-valid'
        [System.IO.File]::WriteAllText((Join-Path $validKeyDir '.env'), "APP_KEY=`"base64:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=`"`n")
        Assert-True (Assert-GravelBackupAppKey -BackupDirectory $validKeyDir) 'valid quoted base64 32-byte APP_KEY is accepted'
        $badKeyDir = New-TestDir 'app-key-bad'
        [System.IO.File]::WriteAllText((Join-Path $badKeyDir '.env'), "APP_KEY=plain-text-key`n")
        Assert-Throws { Assert-GravelBackupAppKey -BackupDirectory $badKeyDir } 'base64' 'non-base64 APP_KEY is rejected'
        $shortKeyDir = New-TestDir 'app-key-short'
        [System.IO.File]::WriteAllText((Join-Path $shortKeyDir '.env'), "APP_KEY=base64:AAAAAAAAAAAAAAAAAAAAAA==`n")
        Assert-Throws { Assert-GravelBackupAppKey -BackupDirectory $shortKeyDir } '32 bytes' 'APP_KEY with the wrong decoded length is rejected'

        $random1 = New-GravelRandomSecureString -Length 32
        $random2 = New-GravelRandomSecureString -Length 32
        $ptr1 = [IntPtr]::Zero; $ptr2 = [IntPtr]::Zero
        try {
            $ptr1 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($random1)
            $ptr2 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($random2)
            $plain1 = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr1)
            $plain2 = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr2)
        } finally {
            if ($ptr1 -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr1) }
            if ($ptr2 -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr2) }
        }
        Assert-True ($random1 -is [System.Security.SecureString]) 'fresh role credential is a SecureString'
        Assert-True ($random1.Length -eq 32 -and $plain1.Length -eq 32) 'fresh role credential has the requested length'
        Assert-True ($plain1 -ne $plain2) 'fresh role credentials are random and different'
        $random1 = $null; $random2 = $null; $plain1 = $null; $plain2 = $null

        $grantSql = Get-GravelPrivilegeGrantSql -DatabaseName 'gravel' -AppRole 'gravel_app' -BackupRole 'gravel_backup' -MaintRole 'gravel_maint'
        Assert-True ($grantSql -match 'REVOKE ALL ON DATABASE "gravel" FROM PUBLIC') 'replacement grant SQL revokes public database access'
        Assert-True ($grantSql -match 'GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO "gravel_app"') 'replacement grant SQL keeps application DML least privilege'
        Assert-True ($grantSql -match 'GRANT SELECT ON ALL TABLES IN SCHEMA public TO "gravel_backup"') 'replacement grant SQL keeps backup role read-only'
        Assert-True ($grantSql -match 'GRANT EXECUTE ON FUNCTIONS TO "gravel_app"') 'replacement grant SQL restores default function grants'
    }
} finally {
    Clear-FakeEnv
    if (Test-Path -LiteralPath $script:tmp) {
        Remove-Item -LiteralPath $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host "Phase 4 backup/restore tests: Passed=$($script:passed), Failed=$($script:failed)"
if ($script:failed -gt 0) {
    exit 1
}
Write-Host 'ALL PASSED'
exit 0
