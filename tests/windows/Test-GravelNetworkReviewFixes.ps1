# Regression tests for the completed deployment review findings M1-M3 and L1-L3.
# Uses temporary fixtures, fake PostgreSQL tools, and the current Windows test
# account. It never registers tasks, changes live services, or uses real secrets.

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$winDir = Join-Path $repoRoot 'deployment\windows'
. (Join-Path $winDir 'GravelNetworkCommon.ps1')
. (Join-Path $winDir 'GravelBackupCommon.ps1')

$script:passed = 0
$script:failed = 0
$script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-review-fixes-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $script:tmp | Out-Null
$script:current = Get-GravelCurrentWindowsIdentity
$utf8 = [System.Text.UTF8Encoding]::new($false)
$script:listeners = New-Object System.Collections.Generic.List[object]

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

function Set-TestProtectedAcl {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Sid = $script:current.Sid,
        [switch]$Directory,
        [string]$Rights = 'F'
    )
    $inherit = if ($Directory) { '(OI)(CI)' } else { '' }
    $selfGrant = "*${Sid}:${inherit}${Rights}"
    $systemGrant = "SYSTEM:${inherit}F"
    & icacls.exe $Path '/inheritance:r' '/grant:r' $selfGrant $systemGrant '/Q' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Test fixture ACL setup failed for $Path" }
}

function Get-AllowRuleSids {
    param([string]$Path)
    $acl = Get-Acl -LiteralPath $Path
    $sids = @()
    foreach ($rule in $acl.Access) {
        if ($rule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Deny) { continue }
        $sids += $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
    }
    return [pscustomobject]@{ Protected = $acl.AreAccessRulesProtected; Sids = @($sids | Select-Object -Unique) }
}

function Get-FreeTcpPort {
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
    $listener.Stop()
    return $port
}

function New-Fixture {
    param(
        [string]$Name,
        [string]$DatabaseHost = '127.0.0.1',
        [string]$AclSid = $script:current.Sid,
        [switch]$NoBackupSecret,
        [switch]$NoMaintSecret
    )
    $root = New-TestDir $Name
    $app = Join-Path $root 'app'
    $data = Join-Path $root 'data'
    $secrets = Join-Path $data 'Secrets'
    New-Item -ItemType Directory -Force -Path $app, $data, $secrets, (Join-Path $data 'Logs'), (Join-Path $data 'Storage') | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $app 'GRAVEL_VERSION'), "1.0.0-test`n", $utf8)
    [System.IO.File]::WriteAllText((Join-Path $data '.env'), "APP_ENV=production`nDB_PASSWORD=`"`"`n", $utf8)
    $appSecret = Join-Path $secrets 'postgres-password.xml'
    $backupSecret = Join-Path $secrets 'postgres-backup-password.xml'
    $maintSecret = Join-Path $secrets 'postgres-maintenance-password.xml'
    (ConvertTo-SecureString 'fixture-app-password' -AsPlainText -Force) | Export-Clixml -LiteralPath $appSecret
    if (-not $NoBackupSecret) {
        (ConvertTo-SecureString 'fixture-backup-password' -AsPlainText -Force) | Export-Clixml -LiteralPath $backupSecret
    }
    if (-not $NoMaintSecret) {
        (ConvertTo-SecureString 'fixture-maint-password' -AsPlainText -Force) | Export-Clixml -LiteralPath $maintSecret
    }
    $network = [ordered]@{
        database_host               = $DatabaseHost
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
    [System.IO.File]::WriteAllText((Join-Path $data 'network.json'), ($network | ConvertTo-Json -Depth 4) + "`n", $utf8)
    Set-TestProtectedAcl -Path $root -Sid $AclSid -Directory
    Set-TestProtectedAcl -Path $data -Sid $AclSid -Directory
    Set-TestProtectedAcl -Path $secrets -Sid $AclSid -Directory
    $protectedFiles = @((Join-Path $data '.env'), (Join-Path $data 'network.json'), $appSecret)
    if (-not $NoBackupSecret) { $protectedFiles += $backupSecret }
    if (-not $NoMaintSecret) { $protectedFiles += $maintSecret }
    foreach ($file in $protectedFiles) { Set-TestProtectedAcl -Path $file -Sid $AclSid }
    return [pscustomobject]@{
        Root = $root
        AppRoot = $app
        DataRoot = $data
        Secrets = $secrets
        AppSecret = $appSecret
        BackupSecret = $backupSecret
        MaintSecret = $maintSecret
    }
}

function New-FakePsqlTool {
    param([string]$Name = 'fake-psql')
    $dir = New-TestDir ("tools-" + $Name + '-' + [guid]::NewGuid().ToString('N'))
    $path = Join-Path $dir ($Name + '.ps1')
    [System.IO.File]::WriteAllText($path, @'
$null = $args
$input | Out-Null
exit 0
'@, $utf8)
    return $path
}

function New-FakePgRestoreTool {
    param([string]$Name = 'fake-pg_restore')
    $dir = New-TestDir ("tools-" + $Name + '-' + [guid]::NewGuid().ToString('N'))
    $path = Join-Path $dir ($Name + '.ps1')
    [System.IO.File]::WriteAllText($path, @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
Write-Output '; Archive created at fake'
exit 0
'@, $utf8)
    return $path
}

function Set-FixtureAclOwner {
    param($Fixture, [string]$Sid)
    $files = @()
    foreach ($file in @(
        (Join-Path $Fixture.DataRoot '.env'),
        (Join-Path $Fixture.DataRoot 'network.json'),
        $Fixture.AppSecret,
        $Fixture.BackupSecret,
        $Fixture.MaintSecret
    )) {
        if (Test-Path -LiteralPath $file -PathType Leaf) { $files += $file }
    }
    foreach ($file in $files) { Set-TestProtectedAcl -Path $file -Sid $Sid }
    Set-TestProtectedAcl -Path $Fixture.Secrets -Sid $Sid -Directory
    Set-TestProtectedAcl -Path $Fixture.DataRoot -Sid $Sid -Directory
    Set-TestProtectedAcl -Path $Fixture.Root -Sid $Sid -Directory
    foreach ($path in (@($files) + @($Fixture.Secrets, $Fixture.DataRoot, $Fixture.Root))) {
        & icacls.exe $path '/remove' "*$($script:current.Sid)" '/Q' | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Test fixture ACL ownership update failed for $path" }
    }
}

function Set-FakeScheduledTaskAccount {
    param([string]$Account)
    $global:gravelFakeTaskAccount = $Account
    function global:Get-ScheduledTask {
        [CmdletBinding()]
        param([Parameter(Position = 0)][string]$TaskName)
        return [pscustomobject]@{
            TaskName = $TaskName
            Principal = [pscustomobject]@{ UserId = $global:gravelFakeTaskAccount }
        }
    }
}

function New-FakeRuntimeExecutable {
    param([Parameter(Mandatory = $true)][string]$Destination)
    if (-not $script:fakeRuntimeExe) {
        $exePath = Join-Path $script:tmp 'gravel-fake-runtime.exe'
        $source = @'
using System;
using System.IO;
using System.Threading;
public static class GravelFakeRuntime
{
    public static int Main(string[] args)
    {
        string exeName = Path.GetFileNameWithoutExtension(System.Reflection.Assembly.GetExecutingAssembly().Location).ToLowerInvariant();
        if (exeName == "php-cgi")
        {
            try { File.WriteAllText(Path.Combine(Environment.CurrentDirectory, "fake-php-cgi.started"), System.Diagnostics.Process.GetCurrentProcess().Id.ToString()); } catch { }
            Thread.Sleep(60000);
            return 0;
        }
        if (exeName == "caddy")
        {
            if (args.Length > 0 && string.Equals(args[0], "validate", StringComparison.OrdinalIgnoreCase)) return 0;
            if (args.Length > 0 && string.Equals(args[0], "run", StringComparison.OrdinalIgnoreCase))
            {
                Console.Error.WriteLine("fixture Caddy: missing local CA and exiting before certificate validation");
                Console.Error.Flush();
                return 17;
            }
            return 1;
        }
        return 0;
    }
}
'@
        Add-Type -TypeDefinition $source -Language CSharp -OutputAssembly $exePath -OutputType ConsoleApplication -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $exePath -PathType Leaf)) { throw 'Could not compile fake runtime executable.' }
        $script:fakeRuntimeExe = $exePath
    }
    $parent = Split-Path -Parent $Destination
    if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    Copy-Item -LiteralPath $script:fakeRuntimeExe -Destination $Destination -Force
}

function New-FakeBackupToolSet {
    $dir = New-TestDir ('backup-tools-' + [guid]::NewGuid().ToString('N'))
    $psqlPath = Join-Path $dir 'psql.ps1'
    $pgDumpPath = Join-Path $dir 'pg_dump.ps1'
    $pgRestorePath = Join-Path $dir 'pg_restore.ps1'
    [System.IO.File]::WriteAllText($psqlPath, @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
if ($env:GRAVEL_REVIEW_TOOL_LOG) { Add-Content -LiteralPath $env:GRAVEL_REVIEW_TOOL_LOG -Value ("PSQL|" + ($Rest -join ' ')) }
$command = ''
$dbname = ''
for ($i = 0; $i -lt $Rest.Count; $i++) {
    if ($Rest[$i] -eq '--command' -and $i + 1 -lt $Rest.Count) { $command = [string]$Rest[$i + 1]; $i++ }
    elseif ($Rest[$i] -eq '--dbname' -and $i + 1 -lt $Rest.Count) { $dbname = [string]$Rest[$i + 1]; $i++ }
}
if ($command -match "current_setting\('server_version'\)") { Write-Output ("16.16|" + $dbname); exit 0 }
exit 0
'@, $utf8)
    [System.IO.File]::WriteAllText($pgDumpPath, @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
if ($env:GRAVEL_REVIEW_TOOL_LOG) { Add-Content -LiteralPath $env:GRAVEL_REVIEW_TOOL_LOG -Value ("PGDUMP|" + ($Rest -join ' ')) }
$file = ''
for ($i = 0; $i -lt $Rest.Count; $i++) {
    if ($Rest[$i] -eq '--file' -and $i + 1 -lt $Rest.Count) { $file = [string]$Rest[$i + 1]; $i++ }
}
if (-not $file) { exit 2 }
[System.IO.File]::WriteAllText($file, 'PGDMP-FAKE-DUMP-CONTENT')
exit 0
'@, $utf8)
    [System.IO.File]::WriteAllText($pgRestorePath, @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
if ($env:GRAVEL_REVIEW_TOOL_LOG) { Add-Content -LiteralPath $env:GRAVEL_REVIEW_TOOL_LOG -Value ("PGRESTORE|" + ($Rest -join ' ')) }
Write-Output '; Archive created at fake'
exit 0
'@, $utf8)
    return [pscustomobject]@{ Psql = $psqlPath; PgDump = $pgDumpPath; PgRestore = $pgRestorePath }
}

function New-MinimalBackupSet {
    param(
        [string]$Root,
        [string]$Name = '20260101-010101',
        [string]$DatabaseHost = '127.0.0.1',
        [string]$Version = '1.0.0-test'
    )
    $dir = Join-Path $Root $Name
    New-Item -ItemType Directory -Force -Path (Join-Path $dir 'Storage') | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $dir '.env'), "APP_ENV=production`nAPP_KEY=base64:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=`n", $utf8)
    $network = [ordered]@{
        database_host             = $DatabaseHost
        database_port             = 5432
        database_name             = 'gravel'
        database_user             = 'gravel_app'
        backup_database_user      = 'gravel_backup'
        maintenance_database_user = 'gravel_maint'
        lan_url                   = 'https://gravel.home.arpa'
        tailscale_url             = ''
        public_url                = 'https://gravel.home.arpa'
    }
    [System.IO.File]::WriteAllText((Join-Path $dir 'network.json'), ($network | ConvertTo-Json -Depth 4) + "`n", $utf8)
    [System.IO.File]::WriteAllText((Join-Path $dir 'postgres-password.xml'), 'fixture-secret-xml', $utf8)
    $dumpFile = Join-Path $dir 'gravel-postgres.dump'
    [System.IO.File]::WriteAllText($dumpFile, 'PGDMP-FAKE-DUMP-CONTENT', $utf8)
    [System.IO.File]::WriteAllText((Join-Path $dir 'Storage\receipt.txt'), 'fixture-storage', $utf8)
    $storageCount = @(Get-ChildItem -LiteralPath (Join-Path $dir 'Storage') -Recurse -File).Count
    $values = [ordered]@{
        Product             = 'GRAVEL'
        Edition             = 'network-postgresql'
        ManifestVersion     = '2'
        Status              = 'complete'
        BackupId            = $Name
        Created             = [DateTimeOffset]::UtcNow.ToString('o')
        Version             = $Version
        PostgreSQLVersion   = '16.16'
        DatabaseHost        = $DatabaseHost
        DatabasePort        = '5432'
        DatabaseName        = 'gravel'
        Database            = "${DatabaseHost}:5432/gravel"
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

$rolesScript = Join-Path $winDir 'Initialize-GravelPostgresRoles.ps1'
$setSecurityScript = Join-Path $winDir 'Set-GravelPostgresSecurity.ps1'
$startScript = Join-Path $winDir 'Start-GravelNetwork.ps1'
$backupScript = Join-Path $winDir 'Backup-GravelNetwork.ps1'
$restoreScript = Join-Path $winDir 'Restore-GravelNetwork.ps1'
$protectScript = Join-Path $winDir 'Protect-GravelCaddyData.ps1'
$migrationScript = Join-Path $winDir 'Invoke-GravelNetworkMigration.ps1'
$registerBackupScript = Join-Path $winDir 'Register-GravelBackupTask.ps1'
$applyUpdateScript = Join-Path $winDir 'Apply-GravelUpdate.ps1'
$dummyCaddy = Join-Path $script:tmp 'dummy-caddy.exe'
[System.IO.File]::WriteAllText($dummyCaddy, 'fixture-caddy-binary', $utf8)

try {
    Write-Host 'M1 protected credentials created after initial directory ACL:'
    $m1Fixture = New-Fixture 'm1-credentials' -NoBackupSecret -NoMaintSecret
    Assert-True (-not (Test-Path -LiteralPath $m1Fixture.BackupSecret)) 'backup credential does not exist after initial directory ACL setup'
    Assert-True (-not (Test-Path -LiteralPath $m1Fixture.MaintSecret)) 'maintenance credential does not exist after initial directory ACL setup'
    $fakeRolesPsql = New-FakePsqlTool 'roles-psql'
    $global:gravelPromptAnswers = @(
        (ConvertTo-SecureString 'fixture-backup-pass-one' -AsPlainText -Force),
        (ConvertTo-SecureString 'fixture-maint-pass-two' -AsPlainText -Force),
        (ConvertTo-SecureString 'fixture-super-pass-three' -AsPlainText -Force)
    )
    $global:gravelPromptIndex = 0
    function global:Read-Host {
        [CmdletBinding()]
        param([Parameter(Position = 0)][string]$Prompt, [switch]$AsSecureString)
        if ($global:gravelPromptIndex -ge $global:gravelPromptAnswers.Count) { throw 'Unexpected Read-Host prompt in test.' }
        $answer = $global:gravelPromptAnswers[$global:gravelPromptIndex]
        $global:gravelPromptIndex++
        return $answer
    }
    try {
        & $rolesScript -DataRoot $m1Fixture.DataRoot -PsqlPath $fakeRolesPsql -ServiceName 'postgresql-x64-16' | Out-Null
    } finally {
        Remove-Item Function:\Read-Host -Force -ErrorAction SilentlyContinue
        $global:gravelPromptAnswers = $null
    }
    Assert-True ((Test-Path -LiteralPath $m1Fixture.BackupSecret) -and (Test-Path -LiteralPath $m1Fixture.MaintSecret)) 'role provisioning creates both missing DPAPI credential files'
    foreach ($secretPath in @($m1Fixture.BackupSecret, $m1Fixture.MaintSecret)) {
        $aclInfo = Get-AllowRuleSids $secretPath
        Assert-True $aclInfo.Protected "credential file has a protected ACL: $(Split-Path -Leaf $secretPath)"
        Assert-True ($aclInfo.Sids.Count -eq 2 -and $aclInfo.Sids -contains $script:current.Sid -and $aclInfo.Sids -contains 'S-1-5-18') "credential file allows only the service account and SYSTEM: $(Split-Path -Leaf $secretPath)"
    }
    $validatedSid = $null
    $validationError = $null
    try { $validatedSid = Assert-GravelSecretsAcl $m1Fixture.Secrets $null } catch { $validationError = $_.Exception.Message }
    Assert-True ($null -eq $validationError -and $validatedSid -eq $script:current.Sid) 'fresh installation satisfies the PostgreSQL security Secrets ACL validation'
    $global:gravelPromptAnswers = @(
        (ConvertTo-SecureString 'fixture-super-pass-six' -AsPlainText -Force)
    )
    $global:gravelPromptIndex = 0
    function global:Read-Host {
        [CmdletBinding()]
        param([Parameter(Position = 0)][string]$Prompt, [switch]$AsSecureString)
        if ($global:gravelPromptIndex -ge $global:gravelPromptAnswers.Count) { throw 'Unexpected Read-Host prompt in test.' }
        $answer = $global:gravelPromptAnswers[$global:gravelPromptIndex]
        $global:gravelPromptIndex++
        return $answer
    }
    try {
        & $rolesScript -DataRoot $m1Fixture.DataRoot -PsqlPath $fakeRolesPsql -ServiceName 'postgresql-x64-16' | Out-Null
    } finally {
        Remove-Item Function:\Read-Host -Force -ErrorAction SilentlyContinue
        $global:gravelPromptAnswers = $null
    }
    Assert-True ($global:gravelPromptIndex -eq 1) 'role provisioning reuses protected credentials without regenerating them'

    Write-Host 'M2 service account resolution and CaddyData preservation:'
    $m2Fixture = New-Fixture 'm2-valid'
    $resolved = Resolve-GravelNetworkServiceAccount -DataRoot $m2Fixture.DataRoot -Caller 'test' -RequireCurrentAccount
    Assert-True ($resolved.Sid -eq $script:current.Sid) 'service account resolves from the protected DataRoot ACL'
    $caddyKey = Join-Path $m2Fixture.DataRoot 'CaddyData\pki\authorities\local\root.key'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $caddyKey) | Out-Null
    [System.IO.File]::WriteAllText($caddyKey, 'fixture-key-material', $utf8)
    & $protectScript -DataRoot $m2Fixture.DataRoot -ServiceAccount $resolved.Name | Out-Null
    $protectVerifyError = $null
    try { & $protectScript -DataRoot $m2Fixture.DataRoot -ServiceAccount $resolved.Name -VerifyOnly | Out-Null } catch { $protectVerifyError = $_.Exception.Message }
    Assert-True ($null -eq $protectVerifyError) 'CaddyData permissions verify for the resolved service account'
    $caddyAcl = Get-AllowRuleSids $caddyKey
    Assert-True ($caddyAcl.Protected -and $caddyAcl.Sids -contains $script:current.Sid -and $caddyAcl.Sids -contains 'S-1-5-18') 'Caddy private key remains accessible to the service account and SYSTEM'

    $otherSid = 'S-1-5-32-545'
    $wrongFixture = New-Fixture 'm2-wrong-account' -AclSid $otherSid
    $wrongCaddyKey = Join-Path $wrongFixture.DataRoot 'CaddyData\pki\authorities\local\root.key'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $wrongCaddyKey) | Out-Null
    [System.IO.File]::WriteAllText($wrongCaddyKey, 'fixture-key-material', $utf8)
    foreach ($dir in @(
        (Join-Path $wrongFixture.DataRoot 'CaddyData'),
        (Join-Path $wrongFixture.DataRoot 'CaddyData\pki'),
        (Join-Path $wrongFixture.DataRoot 'CaddyData\pki\authorities'),
        (Join-Path $wrongFixture.DataRoot 'CaddyData\pki\authorities\local')
    )) { Set-TestProtectedAcl -Path $dir -Sid $otherSid -Directory }
    Set-TestProtectedAcl -Path $wrongCaddyKey -Sid $otherSid
    $beforeCaddyAcl = Get-AllowRuleSids $wrongCaddyKey
    Assert-True ($beforeCaddyAcl.Sids -contains $otherSid -and $beforeCaddyAcl.Sids -notcontains $script:current.Sid) 'fixture CaddyData belongs to the simulated scheduled-task account'

    Assert-Throws {
        Resolve-GravelNetworkServiceAccount -DataRoot $wrongFixture.DataRoot -Caller 'test' -RequireCurrentAccount
    } 'under the initialized GRAVEL service account' 'service account resolution rejects a different current account'

    $backupBefore = @(Get-ChildItem -LiteralPath $wrongFixture.DataRoot -Force -ErrorAction SilentlyContinue).Count
    Assert-Throws {
        & $backupScript -AppRoot $wrongFixture.AppRoot -DataRoot $wrongFixture.DataRoot -SkipServiceCheck -NoWebStackControl -NoRetention
    } 'Run Backup-GravelNetwork\.ps1 under the initialized GRAVEL service account' 'backup fails clearly under an administrator different from the service account'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $wrongFixture.DataRoot 'Backups'))) 'failed backup under the wrong account creates no backup folder'
    Assert-True (@(Get-ChildItem -LiteralPath $wrongFixture.DataRoot -Force -ErrorAction SilentlyContinue).Count -eq $backupBefore) 'failed backup under the wrong account changes no DataRoot entries'

    Assert-Throws {
        & $restoreScript -BackupDirectory (Join-Path $wrongFixture.Root 'missing-backup') -AppRoot $wrongFixture.AppRoot -DataRoot $wrongFixture.DataRoot -Force -SkipServiceCheck
    } 'Run Restore-GravelNetwork\.ps1 under the initialized GRAVEL service account' 'restore fails clearly under an administrator different from the service account'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $wrongFixture.DataRoot 'Logs\backup.log'))) 'failed restore under the wrong account writes no restore log or lock changes'

    Assert-Throws {
        & $startScript -AppRoot $repoRoot -DataRoot $wrongFixture.DataRoot -CaddyPath $dummyCaddy
    } 'Run Start-GravelNetwork\.ps1 under the initialized GRAVEL service account' 'startup fails clearly under an administrator different from the service account'
    $afterCaddyAcl = Get-AllowRuleSids $wrongCaddyKey
    Assert-True (($afterCaddyAcl.Sids -join ',') -eq ($beforeCaddyAcl.Sids -join ',')) 'failed startup under the wrong account does not reassign CaddyData permissions'
    Assert-True (Test-Path -LiteralPath $wrongCaddyKey) 'failed startup under the wrong account leaves Caddy private key intact'

    Write-Host 'M3 supported PostgreSQL host validation:'
    Assert-True ((Assert-GravelSupportedPostgresHost -Value '127.0.0.1') -eq '127.0.0.1') '127.0.0.1 is accepted as database_host'
    Assert-True ((Assert-GravelSupportedPostgresHost -Value 'localhost') -eq 'localhost') 'localhost is accepted as database_host'
    Assert-Throws { Assert-GravelSupportedPostgresHost -Value '::1' -Label 'PostgreSQL host' } '::1 is not supported' '::1 is rejected with an explicit IPv6 unsupported error'
    foreach ($badHost in @('0.0.0.0', '127.0.0.2', '192.168.1.50', '::')) {
        Assert-Throws { Assert-GravelSupportedPostgresHost -Value $badHost -Label 'PostgreSQL host' } 'loopback-only and supported' "unsupported host '$badHost' is rejected"
    }

    $m3InitRoot = New-TestDir 'm3-init-ipv6'
    $m3InitDataRoot = Join-Path $m3InitRoot 'data'
    Assert-Throws {
        & (Join-Path $repoRoot 'deployment\windows\Initialize-GravelNetwork.ps1') -DataRoot $m3InitDataRoot -DatabaseHost '::1'
    } '::1 is not supported' 'initialization rejects DatabaseHost ::1'
    Assert-True (-not (Test-Path -LiteralPath $m3InitDataRoot)) 'rejected ::1 initialization creates no data profile'

    $m3RolesFixture = New-Fixture 'm3-roles-ipv6' -DatabaseHost '::1'
    Assert-Throws {
        & $rolesScript -DataRoot $m3RolesFixture.DataRoot -PsqlPath $fakeRolesPsql
    } '::1 is not supported' 'role provisioning rejects database_host ::1'

    $m3BackupFixture = New-Fixture 'm3-backup-ipv6' -DatabaseHost '::1'
    Assert-Throws {
        & $backupScript -AppRoot $m3BackupFixture.AppRoot -DataRoot $m3BackupFixture.DataRoot -SkipServiceCheck -NoWebStackControl -NoRetention
    } '::1 is not supported' 'backup rejects database_host ::1'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $m3BackupFixture.DataRoot 'Backups'))) 'rejected ::1 backup creates no backup folder'

    $m3StartIpv6Fixture = New-Fixture 'm3-start-ipv6' -DatabaseHost '::1'
    Assert-Throws {
        & $startScript -AppRoot $repoRoot -DataRoot $m3StartIpv6Fixture.DataRoot -CaddyPath $dummyCaddy
    } '::1 is not supported' 'startup rejects database_host ::1'

    $m3StartLocalhostFixture = New-Fixture 'm3-start-localhost' -DatabaseHost 'localhost'
    function global:Get-Service {
        [CmdletBinding()]
        param([string]$Name)
        return $null
    }
    try {
        Assert-Throws {
            & $startScript -AppRoot $repoRoot -DataRoot $m3StartLocalhostFixture.DataRoot -CaddyPath $dummyCaddy
        } 'PostgreSQL service .* was not found' 'startup accepts localhost and continues to PostgreSQL service readiness'
    } finally {
        Remove-Item Function:\Get-Service -Force -ErrorAction SilentlyContinue
    }

    $m3RestoreFixture = New-Fixture 'm3-restore-ipv6' -DatabaseHost '::1'
    $m3RestoreBackupRoot = New-TestDir 'm3-restore-backup-root'
    $m3RestoreBackup = New-MinimalBackupSet -Root $m3RestoreBackupRoot -DatabaseHost '127.0.0.1' -Version '1.0.0-test'
    $fakeRestore = New-FakePgRestoreTool
    $fakeDump = New-FakePsqlTool 'fake-pg_dump'
    $fakePsql = New-FakePsqlTool 'fake-psql'
    Assert-Throws {
        & $restoreScript -BackupDirectory $m3RestoreBackup -AppRoot $m3RestoreFixture.AppRoot -DataRoot $m3RestoreFixture.DataRoot -PsqlPath $fakePsql -PgRestorePath $fakeRestore -PgDumpPath $fakeDump -SkipServiceCheck -Force
    } '::1 is not supported' 'restore rejects database_host ::1'

    Write-Host 'L1 missing Caddy CA certificate diagnostics:'
    $missingCaPath = Join-Path $script:tmp 'missing-ca\root.crt'
    $caMessage = Get-GravelMissingCaCertificateFailure -Path $missingCaPath
    Assert-True ($caMessage -match 'root CA certificate' -and $caMessage -match 'missing' -and $caMessage.Contains($missingCaPath)) 'missing CA failure names the certificate path and reason'
    $failureLogPath = Join-Path $script:tmp 'l1-logs\startup-failure.log'
    $reportText = "Listener state: fixture`nCaddy root CA certificate: $caMessage"
    $writtenPath = Write-GravelStartupFailureLog -Path $failureLogPath -Report $reportText
    Assert-True ((Test-Path -LiteralPath $failureLogPath) -and $writtenPath -eq $failureLogPath) 'startup failure diagnostics write the expected log file'
    $logText = Get-Content -LiteralPath $failureLogPath -Raw
    Assert-True ($logText.Contains($caMessage) -and $logText.Contains('-----')) 'startup failure log records the exact missing CA failure'
    $caError = Get-GravelStartupFailureError -CaCertificateFailure $caMessage -LoopbackOk $true -ListenerStateText 'fixture listeners' -ReadinessMessages '' -HttpsHealthLog (Join-Path $script:tmp 'https.log') -LastHttpsHealthDiagnostic '' -LanHostname 'gravel.home.arpa' -LanHttpsPort 443 -StartupFailureLog $failureLogPath
    Assert-True ($caError -match 'root CA certificate' -and $caError.Contains($missingCaPath) -and $caError.Contains($failureLogPath)) 'startup error includes the missing CA failure and diagnostics log path'
    $caLoopbackError = Get-GravelStartupFailureError -CaCertificateFailure $caMessage -LoopbackOk $false -ListenerStateText 'fixture listeners' -ReadinessMessages 'listener not ready' -HttpsHealthLog (Join-Path $script:tmp 'https.log') -LastHttpsHealthDiagnostic '' -LanHostname 'gravel.home.arpa' -LanHttpsPort 443 -StartupFailureLog $failureLogPath
    Assert-True ($caLoopbackError.Contains($caMessage)) 'listener failure error also includes the missing CA failure'

    Write-Host 'L2 shared localized listener parsing:'
    $localizedLines = @(
        '  TCP    127.0.0.1:5432         0.0.0.0:0              ABHOEREN        4242',
        '  TCP    [::]:8081               [::]:0                 ABHOEREN        4243',
        '  TCP    [::ffff:127.0.0.1]:8082  [::]:0                LISTENING       4244'
    )
    $localizedEntries = @(ConvertFrom-GravelNetstatListenerLines -Port 5432 -Lines $localizedLines)
    Assert-True ($localizedEntries.Count -eq 1 -and $localizedEntries[0].Address -eq '127.0.0.1' -and [int]$localizedEntries[0].OwningProcess -eq 4242) 'localized netstat output parses an IPv4 loopback listener'
    $localizedV6 = @(ConvertFrom-GravelNetstatListenerLines -Port 8081 -Lines $localizedLines)
    Assert-True ($localizedV6.Count -eq 1 -and $localizedV6[0].Address -eq '::' -and [int]$localizedV6[0].OwningProcess -eq 4243) 'localized netstat output parses an IPv6 wildcard listener'
    $localizedState = Get-GravelListenerReadiness -Port 5432 -ExpectedProcessId 4242 -Listeners $localizedEntries
    Assert-True ($localizedState.Ready) 'localized listener entries satisfy readiness validation'

    $fallbackPort = Get-FreeTcpPort
    $fallbackListener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $fallbackPort)
    $fallbackListener.Start()
    [void]$script:listeners.Add($fallbackListener)
    function global:Get-NetTCPConnection {
        throw 'Simulated missing Get-NetTCPConnection cmdlet'
    }
    try {
        $fallbackAddresses = @(Get-GravelListenerAddresses -Port $fallbackPort)
        Assert-True ($fallbackAddresses -contains '127.0.0.1') 'shared listener helper falls back to localized netstat parsing when Get-NetTCPConnection fails'
    } finally {
        Remove-Item Function:\Get-NetTCPConnection -Force -ErrorAction SilentlyContinue
        try { $fallbackListener.Stop() } catch { }
    }

    Write-Host 'L3 PostgreSQL LocalSystem rejection:'
    foreach ($badIdentity in @('LocalSystem', 'Local System', 'NT AUTHORITY\SYSTEM', 'S-1-5-18', '.')) {
        Assert-Throws {
            Assert-GravelServiceIdentityAllowed -Identity $badIdentity -ServiceName "PostgreSQL service 'postgresql-x64-16'"
        } 'runs as LocalSystem' "LocalSystem service identity '$badIdentity' is rejected"
    }
    Assert-True ((Assert-GravelServiceIdentityAllowed -Identity 'NT AUTHORITY\NetworkService') -eq 'NT AUTHORITY\NetworkService') 'NetworkService service identity is accepted'
    Assert-True ((Assert-GravelServiceIdentityAllowed -Identity 'DOMAIN\gravelsvc') -eq 'DOMAIN\gravelsvc') 'dedicated service account identity is accepted'
    Assert-True ($null -eq (Assert-GravelPostgresServiceNotLocalSystem -ServiceName 'missing-gravel-service' -AllowMissing)) 'missing service is allowed only when explicitly requested'
    Assert-Throws { Assert-GravelPostgresServiceNotLocalSystem -ServiceName 'missing-gravel-service' } 'was not found' 'missing PostgreSQL service is rejected when required'

    function global:Get-Service {
        [CmdletBinding()]
        param([string]$Name)
        return [pscustomobject]@{ Name = $Name; Status = 'Running'; Refresh = { } }
    }
    function global:Get-CimInstance {
        [CmdletBinding()]
        param([Parameter(Position = 0)][string]$ClassName, [string]$Filter)
        if ($Filter -match 'postgresql-x64-16') {
            return [pscustomobject]@{
                Name = 'postgresql-x64-16'
                PathName = '"C:\fake\postgres.exe" -D "C:\fake\data"'
                StartName = 'LocalSystem'
            }
        }
        return $null
    }
    try {
        Assert-Throws {
            Assert-GravelPostgresServiceNotLocalSystem -ServiceName 'postgresql-x64-16'
        } 'runs as LocalSystem' 'service identity query rejects a LocalSystem PostgreSQL service'
    } finally {
        Remove-Item Function:\Get-CimInstance -Force -ErrorAction SilentlyContinue
        Remove-Item Function:\Get-Service -Force -ErrorAction SilentlyContinue
    }

    $pgConfigDir = New-TestDir 'l3-pgdata'
    [System.IO.File]::WriteAllText((Join-Path $pgConfigDir 'postgresql.conf'), "# fixture config`n", $utf8)
    [System.IO.File]::WriteAllText((Join-Path $pgConfigDir 'pg_hba.conf'), "# fixture hba`n", $utf8)
    function global:Get-Service {
        [CmdletBinding()]
        param([string]$Name)
        return [pscustomobject]@{ Name = $Name; Status = 'Running'; Refresh = { } }
    }
    function global:Get-CimInstance {
        [CmdletBinding()]
        param([Parameter(Position = 0)][string]$ClassName, [string]$Filter)
        if ($Filter -match 'postgresql-x64-16') {
            return [pscustomobject]@{
                Name = 'postgresql-x64-16'
                PathName = '"C:\fake\postgres.exe" -D "C:\fake\data"'
                StartName = 'LocalSystem'
            }
        }
        return $null
    }
    try {
        Assert-Throws {
            & $setSecurityScript -ConfigOnly -DataDirectory $pgConfigDir -ServiceName 'postgresql-x64-16' -DatabaseName 'gravel' -AppRole 'gravel_app' -BackupRole 'gravel_backup' -MaintRole 'gravel_maint'
        } 'runs as LocalSystem' 'PostgreSQL security configuration rejects a LocalSystem service before changing files'
    } finally {
        Remove-Item Function:\Get-CimInstance -Force -ErrorAction SilentlyContinue
        Remove-Item Function:\Get-Service -Force -ErrorAction SilentlyContinue
    }
    Assert-True ((Get-Content -LiteralPath (Join-Path $pgConfigDir 'postgresql.conf') -Raw) -eq "# fixture config`n") 'rejected LocalSystem security configuration leaves postgresql.conf unchanged'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $pgConfigDir 'postgresql.gravel.conf'))) 'rejected LocalSystem security configuration writes no managed settings file'

    $l3StartFixture = New-Fixture 'l3-start'
    function global:Get-Service {
        [CmdletBinding()]
        param([string]$Name)
        return [pscustomobject]@{ Name = $Name; Status = 'Running'; Refresh = { } }
    }
    function global:Get-CimInstance {
        [CmdletBinding()]
        param([Parameter(Position = 0)][string]$ClassName, [string]$Filter)
        if ($Filter -match 'postgresql-x64-16') {
            return [pscustomobject]@{
                Name = 'postgresql-x64-16'
                PathName = '"C:\fake\postgres.exe" -D "C:\fake\data"'
                StartName = 'LocalSystem'
            }
        }
        return $null
    }
    try {
        Assert-Throws {
            & $startScript -AppRoot $repoRoot -DataRoot $l3StartFixture.DataRoot -CaddyPath $dummyCaddy
        } 'runs as LocalSystem' 'startup rejects a LocalSystem PostgreSQL service'
    } finally {
        Remove-Item Function:\Get-Service -Force -ErrorAction SilentlyContinue
        Remove-Item Function:\Get-CimInstance -Force -ErrorAction SilentlyContinue
    }
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $l3StartFixture.DataRoot 'php-cgi.pid')) -and -not (Test-Path -LiteralPath (Join-Path $l3StartFixture.DataRoot 'caddy.pid'))) 'rejected LocalSystem startup launches no web processes'

    Write-Host 'Final review: operation-neutral account errors and whitespace host normalization:'
    Assert-True ((Assert-GravelSupportedPostgresHost -Value '  localhost  ') -eq 'localhost') 'whitespace-padded localhost normalizes to lowercase localhost'
    Assert-True ((Assert-GravelSupportedPostgresHost -Value ' 127.0.0.1 ') -eq '127.0.0.1') 'whitespace-padded 127.0.0.1 normalizes to 127.0.0.1'
    Assert-True ((Assert-GravelSupportedPostgresHost -Value "`tLOCALHOST`r`n") -eq 'localhost') 'mixed-case padded localhost normalizes to lowercase localhost'

    $neutralFixture = New-Fixture 'neutral-errors'
    Set-FakeScheduledTaskAccount 'NT AUTHORITY\LOCAL SERVICE'
    try {
        $taskMismatchMessage = ''
        try { Resolve-GravelNetworkServiceAccount -DataRoot $neutralFixture.DataRoot -Caller 'Test-Workflow.ps1' -RequireCurrentAccount | Out-Null } catch { $taskMismatchMessage = $_.Exception.Message }
        Assert-True ($taskMismatchMessage -match 'does not match the initialized GRAVEL service account') 'task/Secrets ACL mismatch is rejected by shared resolver'
        Assert-True ($taskMismatchMessage -notmatch '(?i)register|Nothing was registered|Refusing to replace the task') 'shared account-resolution error has no registration-specific wording'
    } finally {
        Remove-Item Function:\Get-ScheduledTask -Force -ErrorAction SilentlyContinue
    }
    $missingProfileFixture = New-Fixture 'neutral-missing-profile'
    Remove-Item -LiteralPath (Join-Path $missingProfileFixture.DataRoot 'network.json') -Force
    $missingProfileMessage = ''
    try { Resolve-GravelNetworkServiceAccount -DataRoot $missingProfileFixture.DataRoot -Caller 'Test-Workflow.ps1' -RequireCurrentAccount | Out-Null } catch { $missingProfileMessage = $_.Exception.Message }
    Assert-True ($missingProfileMessage -match 'network profile is missing' -and $missingProfileMessage -notmatch '(?i)register') 'missing-profile account-resolution error is operation-neutral'

    Write-Host 'Final review: Protect-GravelCaddyData requires a verified explicit account:'
    $protectDirectFixture = New-Fixture 'protect-direct'
    $protectDirectKey = Join-Path $protectDirectFixture.DataRoot 'CaddyData\pki\authorities\local\root.key'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $protectDirectKey) | Out-Null
    [System.IO.File]::WriteAllText($protectDirectKey, 'fixture-key-material', $utf8)
    Set-TestProtectedAcl -Path $protectDirectKey -Sid $script:current.Sid
    $directBefore = Get-AllowRuleSids $protectDirectKey
    Assert-Throws { & $protectScript -DataRoot $protectDirectFixture.DataRoot } 'requires an explicit -ServiceAccount' 'direct Protect invocation without an account is rejected'
    Assert-Throws { & $protectScript -DataRoot $protectDirectFixture.DataRoot -ServiceAccount 'NT AUTHORITY\LOCAL SERVICE' } 'does not match the initialized GRAVEL service account' 'direct Protect invocation rejects an account that does not own the profile'
    $directAfter = Get-AllowRuleSids $protectDirectKey
    Assert-True (($directAfter.Sids -join ',') -eq ($directBefore.Sids -join ',') -and $directAfter.Protected -eq $directBefore.Protected) 'failed direct Protect invocation leaves Caddy private-key ACL unchanged'

    Write-Host 'Final review: initialization account validation:'
    $initValidFixture = New-Fixture 'init-account-valid'
    $initConflictError = ''
    try { Resolve-GravelNetworkInitializationAccount -DataRoot $initValidFixture.DataRoot -TaskName 'GRAVEL-Network-Server' -RequestedAccount 'NT AUTHORITY\LOCAL SERVICE' -Caller 'Initialize-GravelNetwork.ps1' | Out-Null } catch { $initConflictError = $_.Exception.Message }
    Assert-True ($initConflictError -match 'does not match the initialized GRAVEL service account') 'network initialization rejects an explicit account that conflicts with the protected profile ACL'
    $initFreshRoot = Join-Path $script:tmp 'init-fresh-other-account'
    $initFreshError = ''
    try { Resolve-GravelNetworkInitializationAccount -DataRoot $initFreshRoot -TaskName 'GRAVEL-Network-Server' -RequestedAccount 'NT AUTHORITY\LOCAL SERVICE' -Caller 'Initialize-GravelNetwork.ps1' | Out-Null } catch { $initFreshError = $_.Exception.Message }
    Assert-True ($initFreshError -match 'Run Initialize-GravelNetwork\.ps1 under the GRAVEL service account') 'network initialization rejects a requested account different from the current account'
    Assert-True (-not (Test-Path -LiteralPath $initFreshRoot)) 'rejected initialization account validation creates no DataRoot'
    $initSame = Resolve-GravelNetworkInitializationAccount -DataRoot $initValidFixture.DataRoot -TaskName 'GRAVEL-Network-Server' -Caller 'Initialize-GravelNetwork.ps1'
    Assert-True ($initSame.Sid -eq $script:current.Sid) 'network initialization resolves the protected profile owner for the current service account'

    Write-Host 'Final review: validation happens before profile changes:'
    $startBadHostFixture = New-Fixture 'zero-start-badhost' -DatabaseHost '127.0.0.2'
    $startBadHostNet = Join-Path $startBadHostFixture.DataRoot 'network.json'
    $netObj = Get-Content -LiteralPath $startBadHostNet -Raw | ConvertFrom-Json
    $netObj.PSObject.Properties.Remove('lan_url')
    [System.IO.File]::WriteAllText($startBadHostNet, ($netObj | ConvertTo-Json -Depth 4) + "`n", $utf8)
    $startBadHostBefore = [System.IO.File]::ReadAllText($startBadHostNet)
    Assert-Throws { & $startScript -AppRoot $repoRoot -DataRoot $startBadHostFixture.DataRoot -CaddyPath $dummyCaddy } 'loopback-only and supported' 'startup rejects an unsupported host before any profile upgrade'
    Assert-True ([System.IO.File]::ReadAllText($startBadHostNet) -eq $startBadHostBefore) 'invalid host startup leaves network.json unchanged'
    Assert-True (@(Get-ChildItem -LiteralPath $startBadHostFixture.DataRoot -Force -Filter 'network.json.pre-upgrade-*' -ErrorAction SilentlyContinue).Count -eq 0) 'invalid host startup creates no network.json upgrade backup'

    $startBadAccountFixture = New-Fixture 'zero-start-badaccount'
    $startBadAccountNet = Join-Path $startBadAccountFixture.DataRoot 'network.json'
    $netObj = Get-Content -LiteralPath $startBadAccountNet -Raw | ConvertFrom-Json
    $netObj.PSObject.Properties.Remove('lan_url')
    [System.IO.File]::WriteAllText($startBadAccountNet, ($netObj | ConvertTo-Json -Depth 4) + "`n", $utf8)
    $startBadAccountBefore = [System.IO.File]::ReadAllText($startBadAccountNet)
    Set-FixtureAclOwner -Fixture $startBadAccountFixture -Sid 'S-1-5-32-545'
    Assert-Throws { & $startScript -AppRoot $repoRoot -DataRoot $startBadAccountFixture.DataRoot -CaddyPath $dummyCaddy } 'under the initialized GRAVEL service account' 'startup rejects an unauthorized account before any profile upgrade'
    Assert-True ([System.IO.File]::ReadAllText($startBadAccountNet) -eq $startBadAccountBefore) 'invalid account startup leaves network.json unchanged'
    Assert-True (@(Get-ChildItem -LiteralPath $startBadAccountFixture.DataRoot -Force -Filter 'network.json.pre-upgrade-*' -ErrorAction SilentlyContinue).Count -eq 0) 'invalid account startup creates no network.json upgrade backup'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $startBadAccountFixture.DataRoot 'CaddyData'))) 'invalid account startup creates no CaddyData directory'

    $rolesBadHostFixture = New-Fixture 'zero-roles-badhost' -DatabaseHost '127.0.0.2'
    $rolesBadHostNet = Join-Path $rolesBadHostFixture.DataRoot 'network.json'
    $netObj = Get-Content -LiteralPath $rolesBadHostNet -Raw | ConvertFrom-Json
    foreach ($prop in @('backup_database_user', 'backup_password_file', 'maintenance_database_user', 'maintenance_password_file')) { $netObj.PSObject.Properties.Remove($prop) }
    [System.IO.File]::WriteAllText($rolesBadHostNet, ($netObj | ConvertTo-Json -Depth 4) + "`n", $utf8)
    $rolesBadHostBefore = [System.IO.File]::ReadAllText($rolesBadHostNet)
    Assert-Throws { & $rolesScript -DataRoot $rolesBadHostFixture.DataRoot -PsqlPath $fakeRolesPsql } 'loopback-only and supported' 'role provisioning rejects an unsupported host before updating the profile'
    Assert-True ([System.IO.File]::ReadAllText($rolesBadHostNet) -eq $rolesBadHostBefore) 'invalid host role provisioning leaves network.json unchanged'
    Assert-True (@(Get-ChildItem -LiteralPath $rolesBadHostFixture.DataRoot -Force -Filter 'network.json.pre-upgrade-*' -ErrorAction SilentlyContinue).Count -eq 0) 'invalid host role provisioning creates no profile backup'

    $rolesBadAccountFixture = New-Fixture 'zero-roles-badaccount'
    $rolesBadAccountNet = Join-Path $rolesBadAccountFixture.DataRoot 'network.json'
    $netObj = Get-Content -LiteralPath $rolesBadAccountNet -Raw | ConvertFrom-Json
    foreach ($prop in @('backup_database_user', 'backup_password_file', 'maintenance_database_user', 'maintenance_password_file')) { $netObj.PSObject.Properties.Remove($prop) }
    [System.IO.File]::WriteAllText($rolesBadAccountNet, ($netObj | ConvertTo-Json -Depth 4) + "`n", $utf8)
    $rolesBadAccountBefore = [System.IO.File]::ReadAllText($rolesBadAccountNet)
    Set-FixtureAclOwner -Fixture $rolesBadAccountFixture -Sid 'S-1-5-32-545'
    Assert-Throws { & $rolesScript -DataRoot $rolesBadAccountFixture.DataRoot -PsqlPath $fakeRolesPsql } 'under the initialized GRAVEL service account' 'role provisioning rejects an unauthorized account before updating the profile'
    Assert-True ([System.IO.File]::ReadAllText($rolesBadAccountNet) -eq $rolesBadAccountBefore) 'invalid account role provisioning leaves network.json unchanged'
    Assert-True (@(Get-ChildItem -LiteralPath $rolesBadAccountFixture.DataRoot -Force -Filter 'network.json.pre-upgrade-*' -ErrorAction SilentlyContinue).Count -eq 0) 'invalid account role provisioning creates no profile backup'

    Write-Host 'Final review: scheduled-task versus Secrets ACL mismatch across workflows:'
    $taskMismatchFixture = New-Fixture 'task-mismatch'
    $taskMismatchNet = Join-Path $taskMismatchFixture.DataRoot 'network.json'
    $taskMismatchBefore = [System.IO.File]::ReadAllText($taskMismatchNet)
    Set-FakeScheduledTaskAccount 'NT AUTHORITY\LOCAL SERVICE'
    try {
        Assert-Throws { & $startScript -AppRoot $repoRoot -DataRoot $taskMismatchFixture.DataRoot -CaddyPath $dummyCaddy } 'does not match the initialized GRAVEL service account' 'startup rejects a task/Secrets ACL mismatch'
        Assert-Throws { & $backupScript -AppRoot $taskMismatchFixture.AppRoot -DataRoot $taskMismatchFixture.DataRoot -SkipServiceCheck -NoWebStackControl -NoRetention } 'does not match the initialized GRAVEL service account' 'backup rejects a task/Secrets ACL mismatch'
        Assert-Throws { & $restoreScript -BackupDirectory (Join-Path $taskMismatchFixture.Root 'missing-backup') -AppRoot $taskMismatchFixture.AppRoot -DataRoot $taskMismatchFixture.DataRoot -Force -SkipServiceCheck } 'does not match the initialized GRAVEL service account' 'restore rejects a task/Secrets ACL mismatch'
        Assert-Throws { & $migrationScript -AppRoot $repoRoot -DataRoot $taskMismatchFixture.DataRoot -ValidateOnly } 'does not match the initialized GRAVEL service account' 'migration rejects a task/Secrets ACL mismatch'
        Assert-Throws { & $rolesScript -DataRoot $taskMismatchFixture.DataRoot -PsqlPath $fakeRolesPsql } 'does not match the initialized GRAVEL service account' 'role provisioning rejects a task/Secrets ACL mismatch'
        Assert-Throws { & $protectScript -DataRoot $taskMismatchFixture.DataRoot -ServiceAccount $script:current.Name } 'does not match the initialized GRAVEL service account' 'CaddyData protection rejects a task/Secrets ACL mismatch'
        Assert-Throws { & $registerBackupScript -DataRoot $taskMismatchFixture.DataRoot -AppRoot $repoRoot -PolicyOnly } 'does not match the initialized GRAVEL service account' 'backup task registration rejects a task/Secrets ACL mismatch'
        Assert-Throws { Resolve-GravelNetworkInitializationAccount -DataRoot $taskMismatchFixture.DataRoot -TaskName 'GRAVEL-Network-Server' -Caller 'Initialize-GravelNetwork.ps1' } 'does not match the initialized GRAVEL service account' 'network initialization rejects a task/Secrets ACL mismatch'
        $applyMismatchFixture = New-Fixture 'task-mismatch-apply'
        New-Item -ItemType Directory -Force -Path (Join-Path $applyMismatchFixture.AppRoot 'runtime\php') | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $applyMismatchFixture.AppRoot 'runtime\php\php.exe'), 'fixture-php', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $applyMismatchFixture.AppRoot 'artisan'), 'fixture-artisan', $utf8)
        Assert-Throws { & $applyUpdateScript -Edition network -InstallRoot $applyMismatchFixture.AppRoot -DataRoot $applyMismatchFixture.DataRoot -RollbackLast -Force } 'does not match the initialized GRAVEL service account' 'network update rejects a task/Secrets ACL mismatch'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $applyMismatchFixture.DataRoot 'Updates'))) 'rejected update creates no Updates state folder'
        Assert-True ([System.IO.File]::ReadAllText($taskMismatchNet) -eq $taskMismatchBefore) 'task mismatch workflows leave network.json unchanged'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $taskMismatchFixture.DataRoot 'Backups'))) 'rejected task mismatch backup creates no backup folder'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $taskMismatchFixture.DataRoot 'backup-policy.json'))) 'rejected task mismatch registration writes no backup policy'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $taskMismatchFixture.DataRoot 'CaddyData')) -and -not (Test-Path -LiteralPath (Join-Path $taskMismatchFixture.DataRoot 'php-cgi.pid'))) 'rejected task mismatch startup creates no CaddyData or PID files'
    } finally {
        Remove-Item Function:\Get-ScheduledTask -Force -ErrorAction SilentlyContinue
    }

    Write-Host 'Final review: legacy credential-file ACL repair without database access:'
    $legacyRepairFixture = New-Fixture 'legacy-acl-repair'
    & icacls.exe $legacyRepairFixture.AppSecret '/inheritance:e' '/grant' '*S-1-5-32-545:R' '/Q' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not create legacy credential ACL fixture.' }
    Set-TestProtectedAcl -Path $legacyRepairFixture.BackupSecret -Sid 'S-1-5-32-545'
    & icacls.exe $legacyRepairFixture.MaintSecret '/inheritance:r' '/grant' '*S-1-5-32-545:F' '/Q' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not create legacy credential ACL fixture.' }
    $legacyPrecheckError = $null
    try { Assert-GravelSecretsAcl $legacyRepairFixture.Secrets $null | Out-Null } catch { $legacyPrecheckError = $_.Exception.Message }
    Assert-True ($null -ne $legacyPrecheckError -and $legacyPrecheckError -match 'Secrets ACL error') 'legacy credential file ACLs fail the normal Secrets ACL check'
    $legacySecretsDirBefore = Get-AllowRuleSids $legacyRepairFixture.Secrets
    $legacyNetworkBefore = [System.IO.File]::ReadAllText((Join-Path $legacyRepairFixture.DataRoot 'network.json'))
    $global:gravelRepairPrompts = 0
    function global:Read-Host {
        [CmdletBinding()]
        param([Parameter(Position = 0)][string]$Prompt, [switch]$AsSecureString)
        $global:gravelRepairPrompts++
        throw 'Repair mode must never prompt for a password.'
    }
    try {
        & $rolesScript -DataRoot $legacyRepairFixture.DataRoot -RepairCredentialAcls -PsqlPath (Join-Path $script:tmp 'missing-psql.exe') -ServiceName 'missing-gravel-service' | Out-Null
    } finally {
        Remove-Item Function:\Read-Host -Force -ErrorAction SilentlyContinue
    }
    Assert-True ($global:gravelRepairPrompts -eq 0) 'legacy ACL repair performs no password prompt'
    foreach ($secretPath in @($legacyRepairFixture.AppSecret, $legacyRepairFixture.BackupSecret, $legacyRepairFixture.MaintSecret)) {
        $aclInfo = Get-AllowRuleSids $secretPath
        Assert-True ($aclInfo.Protected -and $aclInfo.Sids.Count -eq 2 -and $aclInfo.Sids -contains $script:current.Sid -and $aclInfo.Sids -contains 'S-1-5-18') "legacy ACL repair restores the exact protected ACL: $(Split-Path -Leaf $secretPath)"
    }
    Assert-True ($null -ne (Assert-GravelSecretsAcl $legacyRepairFixture.Secrets $null)) 'legacy ACL repair result passes full Secrets ACL validation'
    $legacySecretsDirAfter = Get-AllowRuleSids $legacyRepairFixture.Secrets
    Assert-True ($legacySecretsDirAfter.Protected -and (($legacySecretsDirAfter.Sids -join ',') -eq ($legacySecretsDirBefore.Sids -join ','))) 'legacy ACL repair does not weaken the Secrets directory ACL'
    Assert-True ([System.IO.File]::ReadAllText((Join-Path $legacyRepairFixture.DataRoot 'network.json')) -eq $legacyNetworkBefore) 'legacy ACL repair does not modify network.json'
    Assert-True (@(Get-ChildItem -LiteralPath $legacyRepairFixture.DataRoot -Force -Filter 'network.json.pre-upgrade-*' -ErrorAction SilentlyContinue).Count -eq 0) 'legacy ACL repair performs no profile upgrade'

    $legacyBadDirFixture = New-Fixture 'legacy-repair-bad-dir'
    & icacls.exe $legacyBadDirFixture.Secrets '/inheritance:e' '/grant' '*S-1-5-32-545:R' '/Q' | Out-Null
    $badDirFileBefore = @($legacyBadDirFixture.AppSecret, $legacyBadDirFixture.BackupSecret, $legacyBadDirFixture.MaintSecret) | ForEach-Object { $i = Get-AllowRuleSids $_; "$($i.Protected)|$($i.Sids -join ',')" }
    $badDirNetworkBefore = [System.IO.File]::ReadAllText((Join-Path $legacyBadDirFixture.DataRoot 'network.json'))
    Assert-Throws { & $rolesScript -DataRoot $legacyBadDirFixture.DataRoot -RepairCredentialAcls } 'inheritance|ACL' 'legacy ACL repair refuses when the Secrets directory ACL is weakened'
    $badDirFileAfter = @($legacyBadDirFixture.AppSecret, $legacyBadDirFixture.BackupSecret, $legacyBadDirFixture.MaintSecret) | ForEach-Object { $i = Get-AllowRuleSids $_; "$($i.Protected)|$($i.Sids -join ',')" }
    Assert-True (($badDirFileAfter -join ';') -eq ($badDirFileBefore -join ';')) 'refused legacy ACL repair leaves credential file ACLs unchanged'
    Assert-True ([System.IO.File]::ReadAllText((Join-Path $legacyBadDirFixture.DataRoot 'network.json')) -eq $badDirNetworkBefore) 'refused legacy ACL repair leaves network.json unchanged'

    Write-Host 'Final review: single authoritative account check and credential ACL point:'
    $rolesSource = [System.IO.File]::ReadAllText($rolesScript)
    Assert-True ([regex]::Matches($rolesSource, 'Resolve-GravelNetworkServiceAccount').Count -eq 1) 'role provisioning calls the shared account resolver exactly once'
    Assert-True ([regex]::Matches($rolesSource, 'Set-GravelProtectedFileAcl').Count -eq 1) 'role provisioning has exactly one credential-file ACL application point'
    Assert-True ($rolesSource -notmatch 'Get-ScheduledTask') 'role provisioning has no duplicate scheduled-task account check'
    $protectSource = [System.IO.File]::ReadAllText($protectScript)
    Assert-True ($protectSource -notmatch 'Get-ScheduledTask' -and $protectSource -match 'Resolve-GravelNetworkServiceAccount') 'CaddyData protection uses the shared resolver without local task fallback'
    $initializeSource = [System.IO.File]::ReadAllText((Join-Path $winDir 'Initialize-GravelNetwork.ps1'))
    Assert-True ([regex]::Matches($initializeSource, 'Resolve-GravelNetworkInitializationAccount').Count -eq 1 -and $initializeSource -notmatch 'Get-ScheduledTask') 'network initialization uses the shared initialization account resolver only'
    $applySource = [System.IO.File]::ReadAllText($applyUpdateScript)
    Assert-True ($applySource -match 'Resolve-GravelNetworkServiceAccount' -and $applySource -notmatch 'function Resolve-GravelAccountSid') 'updates use the shared account resolver instead of a local resolver'

    Write-Host 'Final review: WMI identity query failure versus genuinely missing service:'
    function global:Get-Service { [CmdletBinding()] param([string]$Name) return $null }
    try {
        Assert-True ($null -eq (Assert-GravelPostgresServiceNotLocalSystem -ServiceName 'missing-gravel-service' -AllowMissing)) 'absent service is allowed only with AllowMissing'
        Assert-Throws { Assert-GravelPostgresServiceNotLocalSystem -ServiceName 'missing-gravel-service' } 'was not found' 'absent service is rejected when required'
    } finally {
        Remove-Item Function:\Get-Service -Force -ErrorAction SilentlyContinue
    }
    function global:Get-Service { [CmdletBinding()] param([string]$Name) throw 'Simulated service query failure' }
    try {
        Assert-Throws { Assert-GravelPostgresServiceNotLocalSystem -ServiceName 'postgresql-x64-16' -AllowMissing } 'Could not query Windows service' 'Get-Service failure is not treated as a missing service'
    } finally {
        Remove-Item Function:\Get-Service -Force -ErrorAction SilentlyContinue
    }
    function global:Get-Service { [CmdletBinding()] param([string]$Name) return [pscustomobject]@{ Name = $Name; Status = 'Running'; Refresh = { } } }
    function global:Get-CimInstance { [CmdletBinding()] param([Parameter(Position = 0)][string]$ClassName, [string]$Filter) throw 'Simulated WMI query failure' }
    try {
        Assert-Throws { Assert-GravelPostgresServiceNotLocalSystem -ServiceName 'postgresql-x64-16' -AllowMissing } 'Could not query the Windows service identity.*WMI' 'existing service with failed WMI identity query fails closed'
    } finally {
        Remove-Item Function:\Get-CimInstance -Force -ErrorAction SilentlyContinue
    }
    function global:Get-CimInstance { [CmdletBinding()] param([Parameter(Position = 0)][string]$ClassName, [string]$Filter) return $null }
    try {
        Assert-Throws { Assert-GravelPostgresServiceNotLocalSystem -ServiceName 'postgresql-x64-16' -AllowMissing } 'exists, but its Windows service identity could not be determined' 'existing service with empty WMI result fails closed'
    } finally {
        Remove-Item Function:\Get-CimInstance -Force -ErrorAction SilentlyContinue
    }
    function global:Get-CimInstance { [CmdletBinding()] param([Parameter(Position = 0)][string]$ClassName, [string]$Filter) return [pscustomobject]@{ Name = 'postgresql-x64-16'; PathName = '"C:\fake\postgres.exe" -D "C:\fake\data"'; StartName = '' } }
    try {
        Assert-Throws { Assert-GravelPostgresServiceNotLocalSystem -ServiceName 'postgresql-x64-16' -AllowMissing } 'exists, but its Windows service identity could not be determined' 'existing service with blank WMI StartName fails closed'
    } finally {
        Remove-Item Function:\Get-CimInstance -Force -ErrorAction SilentlyContinue
    }
    $wmiConfigDir = New-TestDir 'final-wmi-config'
    [System.IO.File]::WriteAllText((Join-Path $wmiConfigDir 'postgresql.conf'), "# original config`n", $utf8)
    [System.IO.File]::WriteAllText((Join-Path $wmiConfigDir 'pg_hba.conf'), "# original hba`n", $utf8)
    function global:Get-Service { [CmdletBinding()] param([string]$Name) return [pscustomobject]@{ Name = $Name; Status = 'Running'; Refresh = { } } }
    function global:Get-CimInstance { [CmdletBinding()] param([Parameter(Position = 0)][string]$ClassName, [string]$Filter) throw 'Simulated WMI query failure' }
    try {
        Assert-Throws { & $setSecurityScript -ConfigOnly -DataDirectory $wmiConfigDir -ServiceName 'postgresql-x64-16' -DatabaseName 'gravel' -AppRole 'gravel_app' -BackupRole 'gravel_backup' -MaintRole 'gravel_maint' } 'Could not query the Windows service identity.*WMI' 'PostgreSQL security configuration fails closed on WMI identity query failure'
    } finally {
        Remove-Item Function:\Get-CimInstance -Force -ErrorAction SilentlyContinue
        Remove-Item Function:\Get-Service -Force -ErrorAction SilentlyContinue
    }
    Assert-True ((Get-Content -LiteralPath (Join-Path $wmiConfigDir 'postgresql.conf') -Raw) -eq "# original config`n") 'WMI failure leaves postgresql.conf unchanged'
    Assert-True ((Get-Content -LiteralPath (Join-Path $wmiConfigDir 'pg_hba.conf') -Raw) -eq "# original hba`n") 'WMI failure leaves pg_hba.conf unchanged'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $wmiConfigDir 'postgresql.gravel.conf'))) 'WMI failure writes no managed settings file'
    $wmiAbsentDir = New-TestDir 'final-wmi-absent'
    [System.IO.File]::WriteAllText((Join-Path $wmiAbsentDir 'postgresql.conf'), "# absent config`n", $utf8)
    [System.IO.File]::WriteAllText((Join-Path $wmiAbsentDir 'pg_hba.conf'), "# absent hba`n", $utf8)
    function global:Get-Service { [CmdletBinding()] param([string]$Name) return $null }
    function global:Get-CimInstance { [CmdletBinding()] param([Parameter(Position = 0)][string]$ClassName, [string]$Filter) throw 'WMI must not be queried for an absent service' }
    try {
        & $setSecurityScript -ConfigOnly -DataDirectory $wmiAbsentDir -ServiceName 'postgresql-x64-16' -DatabaseName 'gravel' -AppRole 'gravel_app' -BackupRole 'gravel_backup' -MaintRole 'gravel_maint' | Out-Null
    } finally {
        Remove-Item Function:\Get-CimInstance -Force -ErrorAction SilentlyContinue
        Remove-Item Function:\Get-Service -Force -ErrorAction SilentlyContinue
    }
    Assert-True (Test-Path -LiteralPath (Join-Path $wmiAbsentDir 'postgresql.gravel.conf')) 'genuinely absent service remains allowed with ConfigOnly and does not query WMI'

    Write-Host 'Final review: actual startup missing-CA failure path and process cleanup:'
    $caFixture = New-Fixture 'l1-actual-startup-missing-ca' -DatabaseHost ' 127.0.0.1 '
    $caApp = $caFixture.AppRoot
    New-Item -ItemType Directory -Force -Path (Join-Path $caApp 'runtime\php'), (Join-Path $caApp 'runtime\caddy'), (Join-Path $caApp 'vendor'), (Join-Path $caApp 'public\build') | Out-Null
    New-FakeRuntimeExecutable -Destination (Join-Path $caApp 'runtime\php\php.exe')
    New-FakeRuntimeExecutable -Destination (Join-Path $caApp 'runtime\php\php-cgi.exe')
    $caFakeCaddy = Join-Path $caApp 'runtime\caddy\caddy.exe'
    New-FakeRuntimeExecutable -Destination $caFakeCaddy
    foreach ($dll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
        [System.IO.File]::WriteAllText((Join-Path $caApp "runtime\php\$dll"), 'fixture-runtime-dll', $utf8)
    }
    [System.IO.File]::WriteAllText((Join-Path $caApp 'artisan'), 'fixture-artisan', $utf8)
    [System.IO.File]::WriteAllText((Join-Path $caApp 'vendor\autoload.php'), '<?php', $utf8)
    [System.IO.File]::WriteAllText((Join-Path $caApp 'public\build\manifest.json'), '{}', $utf8)
    $caFastCgiPort = Get-FreeTcpPort
    $caTailscalePort = Get-FreeTcpPort
    $caExpectedCert = Join-Path $caFixture.DataRoot 'CaddyData\pki\authorities\local\root.crt'
    $caError = ''
    $previousDbHost = [Environment]::GetEnvironmentVariable('DB_HOST', 'Process')
    function global:Get-Service {
        [CmdletBinding()]
        param([string]$Name)
        $svc = [pscustomobject]@{ Name = $Name; Status = 'Running' }
        $svc | Add-Member -MemberType ScriptMethod -Name Refresh -Value { }
        return $svc
    }
    function global:Get-CimInstance {
        [CmdletBinding()]
        param([Parameter(Position = 0)][string]$ClassName, [string]$Filter)
        if ($ClassName -eq 'Win32_Service' -and $Filter -match 'postgresql-x64-16') {
            return [pscustomobject]@{ Name = 'postgresql-x64-16'; PathName = '"C:\fake\postgres.exe" -D "C:\fake\data"'; StartName = 'NT AUTHORITY\NetworkService' }
        }
        return $null
    }
    function global:Get-NetTCPConnection {
        [CmdletBinding()]
        param([string]$State, [int]$LocalPort)
        if ($LocalPort -eq 5432) {
            return [pscustomobject]@{ LocalAddress = '127.0.0.1'; LocalPort = 5432; State = 'Listen'; OwningProcess = 4242 }
        }
        return @()
    }
    try {
        try {
            & $startScript -AppRoot $caApp -DataRoot $caFixture.DataRoot -CaddyPath $caFakeCaddy -FastCgiPort $caFastCgiPort -TailscalePort $caTailscalePort | Out-Null
        } catch {
            $caError = $_.Exception.Message
        }
        Assert-True ($caError -match 'root CA certificate' -and $caError -match 'missing' -and $caError.Contains($caExpectedCert)) 'actual startup missing-CA error names the missing certificate path and reason'
        Assert-True ($caError -match 'Caddy process state: Caddy process.*exited') 'actual startup missing-CA error records the Caddy exit state'
        Assert-True ($caError -notmatch 'certificate present') 'actual startup missing-CA error never reports the certificate as present'
        Assert-True ($env:DB_HOST -eq '127.0.0.1') 'startup normalizes a whitespace-padded supported host before setting DB_HOST'
        $caLogPath = Join-Path $caFixture.DataRoot 'Logs\startup-failure.log'
        Assert-True (Test-Path -LiteralPath $caLogPath -PathType Leaf) 'actual startup missing-CA failure writes startup-failure.log'
        $caLogText = [System.IO.File]::ReadAllText($caLogPath)
        Assert-True ($caLogText.Contains($caExpectedCert) -and $caLogText -match 'root CA certificate is missing') 'startup failure log records the missing certificate path and reason'
        Assert-True ($caLogText -match 'Caddy process exit state: Caddy process.*exited') 'startup failure log records the Caddy exit state'
        Assert-True ($caLogText -notmatch 'Caddy root CA certificate present') 'startup failure log never says the missing certificate is present'
        Assert-True ($caLogText -match 'fixture Caddy: missing local CA' -or $caLogText -match 'Caddy stderr tail') 'startup failure log includes Caddy stderr diagnostics'
        $markerPath = Join-Path $caApp 'fake-php-cgi.started'
        Assert-True (Test-Path -LiteralPath $markerPath -PathType Leaf) 'startup launched the isolated fake php-cgi fixture process'
        $markerPid = 0
        [void][int]::TryParse((Get-Content -LiteralPath $markerPath -Raw).Trim(), [ref]$markerPid)
        $deadline = [DateTime]::UtcNow.AddSeconds(3)
        while ($markerPid -gt 0 -and (Get-Process -Id $markerPid -ErrorAction SilentlyContinue) -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
        Assert-True ($markerPid -gt 0 -and $null -eq (Get-Process -Id $markerPid -ErrorAction SilentlyContinue)) 'startup failure cleans up the launched php-cgi fixture process'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $caFixture.DataRoot 'php-cgi.pid')) -and -not (Test-Path -LiteralPath (Join-Path $caFixture.DataRoot 'caddy.pid'))) 'startup failure removes both PID files'
        Assert-True (-not (Test-Path -LiteralPath $caExpectedCert)) 'missing root certificate remains absent after startup failure'
    } finally {
        Remove-Item Function:\Get-Service -Force -ErrorAction SilentlyContinue
        Remove-Item Function:\Get-CimInstance -Force -ErrorAction SilentlyContinue
        Remove-Item Function:\Get-NetTCPConnection -Force -ErrorAction SilentlyContinue
        [Environment]::SetEnvironmentVariable('DB_HOST', $previousDbHost, 'Process')
    }

    Write-Host 'Final review: backup normalizes whitespace-padded host in tools and manifest:'
    $backupHostFixture = New-Fixture 'l7-backup-whitespace' -DatabaseHost '  localhost  '
    $backupEnvPath = Join-Path $backupHostFixture.DataRoot '.env'
    [System.IO.File]::AppendAllText($backupEnvPath, "APP_KEY=base64:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=`n", $utf8)
    $backupTools = New-FakeBackupToolSet
    $toolLog = Join-Path $script:tmp 'backup-host-tools.log'
    $env:GRAVEL_REVIEW_TOOL_LOG = $toolLog
    try {
        & $backupScript -AppRoot $backupHostFixture.AppRoot -DataRoot $backupHostFixture.DataRoot -PgDumpPath $backupTools.PgDump -PgRestorePath $backupTools.PgRestore -PsqlPath $backupTools.Psql -SkipServiceCheck -NoWebStackControl -NoRetention | Out-Null
    } finally {
        Remove-Item Env:\GRAVEL_REVIEW_TOOL_LOG -ErrorAction SilentlyContinue
    }
    $toolLogText = [System.IO.File]::ReadAllText($toolLog)
    Assert-True ($toolLogText -match 'PSQL\|.*--host localhost(?:\s|$)' -and $toolLogText -match 'PGDUMP\|.*--host localhost(?:\s|$)') 'backup passes the normalized host to psql and pg_dump'
    Assert-True ($toolLogText -notmatch '  localhost') 'backup never passes a whitespace-padded host to PostgreSQL tools'
    $backupSetDir = @(Get-ChildItem -LiteralPath (Join-Path $backupHostFixture.DataRoot 'Backups') -Directory)[0].FullName
    $manifestText = [System.IO.File]::ReadAllText((Join-Path $backupSetDir 'BACKUP-MANIFEST.txt'))
    Assert-True ($manifestText -match '(?m)^DatabaseHost=localhost\r?$') 'backup manifest records normalized DatabaseHost=localhost'
    Assert-True ($manifestText -match '(?m)^Database=localhost:5432/gravel\r?$') 'backup manifest records normalized Database identity'
    Assert-True ($manifestText -notmatch '  localhost') 'backup manifest contains no whitespace-padded host'
} finally {
    foreach ($listener in $script:listeners) {
        try { $listener.Stop() } catch { }
    }
    foreach ($fn in @('Read-Host', 'Get-Service', 'Get-CimInstance', 'Get-NetTCPConnection', 'Get-ScheduledTask')) {
        Remove-Item ("Function:\$fn") -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $script:tmp) {
        & icacls.exe $script:tmp '/grant' ("*$($script:current.Sid):(OI)(CI)F") '/T' '/C' '/Q' 2>$null | Out-Null
        Remove-Item -LiteralPath $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "Review fix tests: Passed=$($script:passed), Failed=$($script:failed)"
if ($script:failed -gt 0) { exit 1 }
Write-Host 'ALL PASSED'
exit 0
