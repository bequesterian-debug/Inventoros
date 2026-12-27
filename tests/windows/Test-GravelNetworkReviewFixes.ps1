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
using System.Net;
using System.Net.Sockets;
using System.Threading;
public static class GravelFakeRuntime
{
    private static TcpListener StartListener(string[] args)
    {
        string bind = null;
        int port = 0;
        for (int i = 0; i < args.Length - 1; i++)
        {
            if (string.Equals(args[i], "-b", StringComparison.OrdinalIgnoreCase))
            {
                string value = args[i + 1];
                int separator = value.LastIndexOf(':');
                if (separator > 0)
                {
                    bind = value.Substring(0, separator);
                    int.TryParse(value.Substring(separator + 1), out port);
                }
            }
        }
        if (string.IsNullOrEmpty(bind) || port <= 0) return null;
        try
        {
            TcpListener listener = new TcpListener(IPAddress.Parse(bind), port);
            listener.Start();
            return listener;
        }
        catch { return null; }
    }

    public static int Main(string[] args)
    {
        string exeName = Path.GetFileNameWithoutExtension(System.Reflection.Assembly.GetExecutingAssembly().Location).ToLowerInvariant();
        if (exeName == "php-cgi")
        {
            int currentPid = System.Diagnostics.Process.GetCurrentProcess().Id;
            try { File.WriteAllText(Path.Combine(Environment.CurrentDirectory, "fake-php-cgi.started"), currentPid.ToString()); } catch { }
            try { File.AppendAllText(Path.Combine(Environment.CurrentDirectory, "fake-php-cgi.starts.log"), currentPid.ToString() + Environment.NewLine); } catch { }
            try
            {
                string envText = string.IsNullOrEmpty(Environment.GetEnvironmentVariable("DB_PASSWORD")) ? "db_password_present=false" : "db_password_present=true";
                File.WriteAllText(Path.Combine(Environment.CurrentDirectory, "fake-php-cgi.env"), envText);
            }
            catch { }
            string planPath = Path.Combine(Environment.CurrentDirectory, "fake-php-cgi.plan");
            string action = null;
            if (File.Exists(planPath))
            {
                lock (typeof(GravelFakeRuntime))
                {
                    string[] lines = File.ReadAllLines(planPath);
                    if (lines.Length > 0)
                    {
                        action = lines[0].Trim();
                        string[] rest = new string[lines.Length - 1];
                        Array.Copy(lines, 1, rest, 0, rest.Length);
                        File.WriteAllLines(planPath, rest);
                    }
                }
            }
            TcpListener listener = null;
            try
            {
                if (string.IsNullOrEmpty(action))
                {
                    listener = StartListener(args);
                    Thread.Sleep(60000);
                    return 0;
                }
                string[] parts = action.Split(':');
                string mode = parts[0];
                int value = 0;
                if (parts.Length > 1) int.TryParse(parts[1], out value);
                if (string.Equals(mode, "quick", StringComparison.OrdinalIgnoreCase)) return value;
                if (string.Equals(mode, "nolisten", StringComparison.OrdinalIgnoreCase))
                {
                    Thread.Sleep(value * 1000);
                    return 0;
                }
                if (string.Equals(mode, "sleep", StringComparison.OrdinalIgnoreCase))
                {
                    listener = StartListener(args);
                    Thread.Sleep(value * 1000);
                    return 0;
                }
                if (string.Equals(mode, "listenquick", StringComparison.OrdinalIgnoreCase))
                {
                    listener = StartListener(args);
                    int code = 0;
                    if (parts.Length > 2) int.TryParse(parts[2], out code);
                    Thread.Sleep(value);
                    return code;
                }
                if (string.Equals(mode, "drop", StringComparison.OrdinalIgnoreCase))
                {
                    listener = StartListener(args);
                    int remainingSeconds = 0;
                    if (parts.Length > 2) int.TryParse(parts[2], out remainingSeconds);
                    Thread.Sleep(value * 1000);
                    if (listener != null)
                    {
                        try { listener.Stop(); } catch { }
                        listener = null;
                    }
                    Thread.Sleep(remainingSeconds * 1000);
                    return 0;
                }
                return 0;
            }
            finally
            {
                if (listener != null) { try { listener.Stop(); } catch { } }
            }
        }
        if (exeName == "caddy")
        {
            if (args.Length > 0 && string.Equals(args[0], "sleep", StringComparison.OrdinalIgnoreCase))
            {
                int seconds = 30;
                if (args.Length > 1) int.TryParse(args[1], out seconds);
                Thread.Sleep(seconds * 1000);
                return 0;
            }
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
        if ($ClassName -eq 'Win32_Process') {
            if ([string]::IsNullOrEmpty($Filter)) { return CimCmdlets\Get-CimInstance -ClassName Win32_Process }
            return CimCmdlets\Get-CimInstance -ClassName Win32_Process -Filter $Filter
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

    Write-Host 'Final review: PHP-CGI supervisor restart backoff and healthy runtime reset:'
    $supervisorScript = Join-Path $winDir 'Watch-GravelPhpCgi.ps1'
    $stopScript = Join-Path $winDir 'Stop-GravelNetwork.ps1'
    $supervisorTokens = $null
    $supervisorParseErrors = $null
    $supervisorAst = [System.Management.Automation.Language.Parser]::ParseFile($supervisorScript, [ref]$supervisorTokens, [ref]$supervisorParseErrors)
    Assert-True ($null -ne $supervisorAst -and @($supervisorParseErrors).Count -eq 0) 'supervisor script parses without errors'
    $supervisorText = [System.IO.File]::ReadAllText($supervisorScript)
    Assert-True ($supervisorText -match '\[int\]\$MaxRestartDelaySeconds\s*=\s*60') 'supervisor defaults the maximum restart delay to 60 seconds'
    Assert-True ($supervisorText -match '\[int\]\$HealthyRuntimeSeconds\s*=\s*60') 'supervisor defaults the healthy runtime threshold to 60 seconds'
    $failureResets = @($supervisorAst.FindAll({
        param($node)
        if ($node -isnot [System.Management.Automation.Language.AssignmentStatementAst]) { return $false }
        return $node.Left.Extent.Text -eq '$consecutiveFailures' -and $node.Right.Extent.Text -eq '0'
    }, $true))
    Assert-True ($failureResets.Count -eq 3) 'failure counter is reset only at initialization and at the two healthy-runtime checks'
    $guardedResets = 0
    foreach ($reset in $failureResets) {
        $parent = $reset.Parent
        while ($null -ne $parent) {
            if ($parent -is [System.Management.Automation.Language.IfStatementAst] -and $parent.Clauses.Count -gt 0) {
                if ($parent.Clauses[0].Item1.Extent.Text -match '-ge\s+\$HealthyRuntimeSeconds') {
                    $guardedResets++
                    break
                }
            }
            $parent = $parent.Parent
        }
    }
    Assert-True ($guardedResets -eq 2) 'every non-initial failure counter reset requires at least HealthyRuntimeSeconds of continuous uptime'
    Assert-True ($supervisorText -match '\[ValidateRange\(2,\s*3600\)\]\s*\r?\n\s*\[int\]\$MaxRestartDelaySeconds\s*=\s*60') 'supervisor enforces a minimum 2-second maximum restart delay'
    Assert-True ($supervisorText -match '\[switch\]\$Guardian') 'supervisor exposes the crash guardian mode switch'
    $startTextForSupervisor = [System.IO.File]::ReadAllText((Join-Path $winDir 'Start-GravelNetwork.ps1'))
    Assert-True ($startTextForSupervisor -match "'-Guardian'") 'Start script launches the PHP-CGI supervisor crash guardian'
    Assert-True ($startTextForSupervisor -match '\$supervisorLaunched\s*=\s*\$false' -and $startTextForSupervisor -match '\$supervisorLaunched\s*=\s*\$true' -and $startTextForSupervisor -match 'if \(\$supervisorLaunched\)') 'Start script stops the supervisor stack only when this invocation launched it'

    $psExe = (Get-Process -Id $PID).Path
    function Start-SupervisorOnFixture {
        param(
            $Fixture,
            [int]$Port,
            [string[]]$Plan,
            [int]$PollSeconds = 1,
            [int]$MaxRestartDelaySeconds = 60,
            [int]$HealthyRuntimeSeconds = 60,
            [int]$StartupTimeoutSeconds = 30,
            [int]$ListenerFailureSeconds = 10,
            [switch]$Guardian,
            [int]$GuardianRestartDelaySeconds = 2,
            [switch]$StopMarkerBeforeStart,
            [switch]$BrokenPhpCgi,
            [string]$StdOutPath = '',
            [scriptblock]$BeforeStart = $null
        )
        $phpCgiExe = Join-Path $Fixture.AppRoot 'runtime\php\php-cgi.exe'
        if ($BrokenPhpCgi) { [System.IO.File]::WriteAllText($phpCgiExe, 'not an executable fixture', $utf8) }
        if ($null -ne $Plan) { [System.IO.File]::WriteAllLines((Join-Path $Fixture.AppRoot 'fake-php-cgi.plan'), $Plan, $utf8) }
        if ($StopMarkerBeforeStart) { [System.IO.File]::WriteAllText((Join-Path $Fixture.DataRoot 'php-cgi-supervisor.stop'), 'stop', $utf8) }
        if ($null -ne $BeforeStart) { & $BeforeStart $Fixture }
        $supervisorArgs = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $supervisorScript,
            '-AppRoot', $Fixture.AppRoot, '-DataRoot', $Fixture.DataRoot, '-FastCgiPort', [string]$Port,
            '-PollSeconds', [string]$PollSeconds, '-MaxRestartDelaySeconds', [string]$MaxRestartDelaySeconds,
            '-HealthyRuntimeSeconds', [string]$HealthyRuntimeSeconds, '-StartupTimeoutSeconds', [string]$StartupTimeoutSeconds,
            '-ListenerFailureSeconds', [string]$ListenerFailureSeconds
        )
        if ($Guardian) { $supervisorArgs += @('-Guardian', '-GuardianRestartDelaySeconds', [string]$GuardianRestartDelaySeconds) }
        if ($StdOutPath) {
            $supervisorProcess = Start-Process -FilePath $psExe -ArgumentList $supervisorArgs -PassThru -WindowStyle Hidden -RedirectStandardOutput $StdOutPath -RedirectStandardError ($StdOutPath + '.err')
        } else {
            $supervisorProcess = Start-Process -FilePath $psExe -ArgumentList $supervisorArgs -PassThru -WindowStyle Hidden
        }
        try { [void]$supervisorProcess.Handle } catch { }
        return [pscustomobject]@{
            Fixture = $Fixture
            Process = $supervisorProcess
            Port = $Port
            Log = (Join-Path $Fixture.DataRoot 'Logs\php-cgi-supervisor.log')
            StdOutPath = $StdOutPath
            PhpCgiPath = $phpCgiExe
        }
    }
    function Start-PhpCgiSupervisorFixture {
        param(
            [string]$Name,
            [string[]]$Plan,
            [int]$MaxRestartDelaySeconds = 60,
            [int]$HealthyRuntimeSeconds = 60,
            [int]$StartupTimeoutSeconds = 30,
            [int]$ListenerFailureSeconds = 10,
            [switch]$Guardian,
            [int]$GuardianRestartDelaySeconds = 2,
            [switch]$StopMarkerBeforeStart,
            [switch]$BrokenPhpCgi,
            [string]$StdOutPath = '',
            [scriptblock]$BeforeStart = $null
        )
        $supervisorFixture = New-Fixture $Name
        $phpDir = Join-Path $supervisorFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $phpDir | Out-Null
        New-FakeRuntimeExecutable -Destination (Join-Path $phpDir 'php-cgi.exe')
        $port = Get-FreeTcpPort
        return Start-SupervisorOnFixture -Fixture $supervisorFixture -Port $port -Plan $Plan -PollSeconds 1 -MaxRestartDelaySeconds $MaxRestartDelaySeconds -HealthyRuntimeSeconds $HealthyRuntimeSeconds -StartupTimeoutSeconds $StartupTimeoutSeconds -ListenerFailureSeconds $ListenerFailureSeconds -Guardian:$Guardian -GuardianRestartDelaySeconds $GuardianRestartDelaySeconds -StopMarkerBeforeStart:$StopMarkerBeforeStart -BrokenPhpCgi:$BrokenPhpCgi -StdOutPath $StdOutPath -BeforeStart $BeforeStart
    }
    function Get-SupervisorLogText {
        param([string]$Path)
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
        $stream = $null
        $reader = $null
        try {
            $stream = [System.IO.FileStream]::new($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
            $reader = [System.IO.StreamReader]::new($stream, $utf8)
            return $reader.ReadToEnd()
        } catch {
            return ''
        } finally {
            if ($null -ne $reader) { $reader.Dispose() } elseif ($null -ne $stream) { $stream.Dispose() }
        }
    }
    function Wait-Until {
        param([scriptblock]$Condition, [int]$TimeoutSeconds = 10, [int]$IntervalMs = 100)
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        while ([DateTime]::UtcNow -lt $deadline) {
            try { if (& $Condition) { return $true } } catch { }
            Start-Sleep -Milliseconds $IntervalMs
        }
        try { return [bool](& $Condition) } catch { return $false }
    }
    function Wait-SupervisorLog {
        param([string]$Path, [string]$Pattern, [int]$TimeoutSeconds, [System.Diagnostics.Process]$Process)
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        while ([DateTime]::UtcNow -lt $deadline) {
            if (Test-Path -LiteralPath $Path -PathType Leaf) {
                $logText = Get-SupervisorLogText $Path
                if ($logText -match $Pattern) { return $logText }
            }
            if ($null -ne $Process) {
                $processExited = $false
                try { $processExited = $Process.HasExited } catch { $processExited = $true }
                if ($processExited) { break }
            }
            Start-Sleep -Milliseconds 200
        }
        return Get-SupervisorLogText $Path
    }
    function Start-ExternalFakePhpCgi {
        param(
            [Parameter(Mandatory = $true)][string]$ExePath,
            [int]$Port,
            [Parameter(Mandatory = $true)][string]$WorkingDirectory,
            [string[]]$Plan,
            [string]$BindAddress = '127.0.0.1'
        )
        New-Item -ItemType Directory -Force -Path $WorkingDirectory | Out-Null
        if ($null -ne $Plan) { [System.IO.File]::WriteAllLines((Join-Path $WorkingDirectory 'fake-php-cgi.plan'), $Plan, $utf8) }
        $proc = Start-Process -FilePath $ExePath -ArgumentList @('-b', "$BindAddress`:$Port") -WorkingDirectory $WorkingDirectory -PassThru -WindowStyle Hidden
        return [pscustomobject]@{
            Process = $proc
            WorkingDirectory = $WorkingDirectory
            Marker = (Join-Path $WorkingDirectory 'fake-php-cgi.started')
        }
    }
    function New-StartAppFixture {
        param([string]$Name)
        $appFixture = New-Fixture $Name
        $appRoot = $appFixture.AppRoot
        New-Item -ItemType Directory -Force -Path (Join-Path $appRoot 'runtime\php'), (Join-Path $appRoot 'runtime\caddy'), (Join-Path $appRoot 'vendor'), (Join-Path $appRoot 'public\build') | Out-Null
        New-FakeRuntimeExecutable -Destination (Join-Path $appRoot 'runtime\php\php.exe')
        New-FakeRuntimeExecutable -Destination (Join-Path $appRoot 'runtime\php\php-cgi.exe')
        $fakeCaddy = Join-Path $appRoot 'runtime\caddy\caddy.exe'
        New-FakeRuntimeExecutable -Destination $fakeCaddy
        foreach ($dll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
            [System.IO.File]::WriteAllText((Join-Path $appRoot "runtime\php\$dll"), 'fixture-runtime-dll', $utf8)
        }
        [System.IO.File]::WriteAllText((Join-Path $appRoot 'artisan'), 'fixture-artisan', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $appRoot 'vendor\autoload.php'), '<?php', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $appRoot 'public\build\manifest.json'), '{}', $utf8)
        return [pscustomobject]@{ Fixture = $appFixture; AppRoot = $appRoot; DataRoot = $appFixture.DataRoot; CaddyPath = $fakeCaddy }
    }
    function Stop-SupervisorFixture {
        param($Supervisor)
        if ($null -eq $Supervisor) { return }
        $stopped = $false
        try { $stopped = Stop-GravelPhpCgiSupervisor -DataRoot $Supervisor.Fixture.DataRoot -TimeoutSeconds 10 } catch { $stopped = $false }
        if (-not $stopped) {
            try { [System.IO.File]::WriteAllText((Join-Path $Supervisor.Fixture.DataRoot 'php-cgi-supervisor.stop'), 'stop', $utf8) } catch { }
            try {
                if ($Supervisor.Process -and -not $Supervisor.Process.HasExited) {
                    if (-not $Supervisor.Process.WaitForExit(10000)) { Stop-Process -Id $Supervisor.Process.Id -Force -ErrorAction SilentlyContinue }
                }
            } catch { }
        }
        foreach ($pidFile in @('php-cgi.pid', 'php-cgi-supervisor.pid')) {
            $pidPath = Join-Path $Supervisor.Fixture.DataRoot $pidFile
            if (Test-Path -LiteralPath $pidPath -PathType Leaf) {
                $runningPid = 0
                if ([int]::TryParse((Get-Content -LiteralPath $pidPath -Raw -ErrorAction SilentlyContinue).Trim(), [ref]$runningPid) -and $runningPid -gt 0) {
                    $runningProcess = Get-Process -Id $runningPid -ErrorAction SilentlyContinue
                    if ($runningProcess -and $runningProcess.ProcessName -ieq 'php-cgi') { Stop-Process -Id $runningPid -Force -ErrorAction SilentlyContinue }
                    if ($runningProcess -and $runningProcess.ProcessName -ieq 'powershell') { Stop-Process -Id $runningPid -Force -ErrorAction SilentlyContinue }
                }
            }
        }
        try { [System.IO.File]::Delete((Join-Path $Supervisor.Fixture.DataRoot 'php-cgi-supervisor.stop')) } catch { }
    }
    function New-SupervisorFaultWrapperScript {
        param([string]$Name)
        $path = Join-Path $script:tmp ($Name + '.ps1')
        $body = @'
param(
    [Parameter(Mandatory = $true)][string]$SupervisorScript,
    [Parameter(Mandatory = $true)][string]$AppRoot,
    [Parameter(Mandatory = $true)][string]$DataRoot,
    [Parameter(Mandatory = $true)][int]$FastCgiPort,
    [int]$PollSeconds = 1,
    [int]$MaxRestartDelaySeconds = 2,
    [int]$HealthyRuntimeSeconds = 60,
    [int]$StartupTimeoutSeconds = 1,
    [int]$ListenerFailureSeconds = 1
)
$env:GRAVEL_TEST_WRAPPER_APP_ROOT = $AppRoot
function global:Get-Process {
    [CmdletBinding()]
    param([Parameter(Position = 0)][int]$Id = 0)
    $targetPid = 0
    $identityMarker = $env:GRAVEL_TEST_IDENTITY_UNAVAILABLE_PID_FILE
    if ($identityMarker -and (Test-Path -LiteralPath $identityMarker)) {
        try { [void][int]::TryParse((Get-Content -LiteralPath $identityMarker -Raw).Trim(), [ref]$targetPid) } catch { $targetPid = 0 }
    }
    if ($targetPid -gt 0 -and $Id -eq $targetPid) {
        return [pscustomobject]@{ Id = $Id; ProcessName = 'php-cgi'; HasExited = $false }
    }
    if ($Id -gt 0) { return Microsoft.PowerShell.Management\Get-Process -Id $Id -ErrorAction SilentlyContinue }
    return Microsoft.PowerShell.Management\Get-Process
}
function global:Get-CimInstance {
    [CmdletBinding()]
    param([Parameter(Position = 0)][string]$ClassName = '', [string]$Filter = '')
    $targetPid = 0
    $identityMarker = $env:GRAVEL_TEST_IDENTITY_UNAVAILABLE_PID_FILE
    if ($identityMarker -and (Test-Path -LiteralPath $identityMarker)) {
        try { [void][int]::TryParse((Get-Content -LiteralPath $identityMarker -Raw).Trim(), [ref]$targetPid) } catch { $targetPid = 0 }
    }
    if ($targetPid -gt 0 -and $ClassName -eq 'Win32_Process' -and $Filter -match 'ProcessId\s*=\s*(\d+)' -and [int]$Matches[1] -eq $targetPid) {
        return [pscustomobject]@{ ProcessId = $targetPid; Name = 'php-cgi.exe'; ExecutablePath = $null; CommandLine = $null; CreationDate = $null }
    }
    if ($Filter) { return CimCmdlets\Get-CimInstance -ClassName $ClassName -Filter $Filter -ErrorAction SilentlyContinue }
    return CimCmdlets\Get-CimInstance -ClassName $ClassName -ErrorAction SilentlyContinue
}
function global:Move-Item {
    [CmdletBinding()]
    param([string]$LiteralPath, [string]$Path, [string]$Destination, [switch]$Force)
    $trackingMarker = $env:GRAVEL_TEST_TRACKING_FAIL_MARKER
    if ($trackingMarker -and (Test-Path -LiteralPath $trackingMarker) -and $Destination -and ((Split-Path -Leaf $Destination) -ieq 'php-cgi.identity.json')) {
        throw 'Simulated tracking file write failure.'
    }
    $pidMarker = $env:GRAVEL_TEST_PID_FAIL_MARKER
    if ($pidMarker -and (Test-Path -LiteralPath $pidMarker) -and $Destination -and ((Split-Path -Leaf $Destination) -ieq 'php-cgi.pid')) {
        throw 'Simulated PID tracking file write failure.'
    }
    Microsoft.PowerShell.Management\Move-Item @PSBoundParameters
}
function global:Stop-Process {
    [CmdletBinding()]
    param([Parameter(Position = 0)][int]$Id, [switch]$Force)
    $marker = $env:GRAVEL_TEST_STOP_FAIL_MARKER
    if ($marker -and (Test-Path -LiteralPath $marker)) { throw 'Simulated termination failure.' }
    Microsoft.PowerShell.Management\Stop-Process -Id $Id -Force
}
function global:Start-Sleep {
    [CmdletBinding()]
    param([int]$Milliseconds = 0, [int]$Seconds = 0)
    $fatalMarker = $env:GRAVEL_TEST_FATAL_AFTER_CHILD_MARKER
    if ($fatalMarker -and (Test-Path -LiteralPath $fatalMarker) -and (Test-Path -LiteralPath (Join-Path $env:GRAVEL_TEST_WRAPPER_APP_ROOT 'fake-php-cgi.started')) -and -not (Test-Path -LiteralPath $env:GRAVEL_TEST_FATAL_TRIGGERED_MARKER)) {
        Set-Content -LiteralPath $env:GRAVEL_TEST_FATAL_TRIGGERED_MARKER -Value 'triggered'
        throw 'Simulated fatal supervisor failure.'
    }
    if ($PSBoundParameters.ContainsKey('Milliseconds')) { Microsoft.PowerShell.Utility\Start-Sleep -Milliseconds $Milliseconds }
    elseif ($PSBoundParameters.ContainsKey('Seconds')) { Microsoft.PowerShell.Utility\Start-Sleep -Seconds $Seconds }
}
& $SupervisorScript -AppRoot $AppRoot -DataRoot $DataRoot -FastCgiPort $FastCgiPort -PollSeconds $PollSeconds -MaxRestartDelaySeconds $MaxRestartDelaySeconds -HealthyRuntimeSeconds $HealthyRuntimeSeconds -StartupTimeoutSeconds $StartupTimeoutSeconds -ListenerFailureSeconds $ListenerFailureSeconds
'@
        [System.IO.File]::WriteAllText($path, $body, $utf8)
        return $path
    }
    function Start-WrappedPhpCgiSupervisor {
        param(
            [string]$Name,
            [string[]]$Plan,
            [AllowEmptyString()][string]$StopFailMarker = '',
            [string]$FatalAfterChildMarker = '',
            [string]$FatalTriggeredMarker = '',
            [string]$IdentityUnavailablePidFile = '',
            [string]$TrackingFailMarker = '',
            [string]$PidFailMarker = ''
        )
        $fixture = New-Fixture $Name
        $phpDir = Join-Path $fixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $phpDir | Out-Null
        $phpCgiExe = Join-Path $phpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $phpCgiExe
        $port = Get-FreeTcpPort
        if ($null -ne $Plan) { [System.IO.File]::WriteAllLines((Join-Path $fixture.AppRoot 'fake-php-cgi.plan'), $Plan, $utf8) }
        $wrapper = New-SupervisorFaultWrapperScript -Name $Name
        $envNames = @('GRAVEL_TEST_STOP_FAIL_MARKER', 'GRAVEL_TEST_FATAL_AFTER_CHILD_MARKER', 'GRAVEL_TEST_FATAL_TRIGGERED_MARKER', 'GRAVEL_TEST_IDENTITY_UNAVAILABLE_PID_FILE', 'GRAVEL_TEST_TRACKING_FAIL_MARKER', 'GRAVEL_TEST_PID_FAIL_MARKER')
        $savedEnv = @{}
        foreach ($envName in $envNames) { $savedEnv[$envName] = [Environment]::GetEnvironmentVariable($envName, 'Process') }
        $env:GRAVEL_TEST_STOP_FAIL_MARKER = $StopFailMarker
        $env:GRAVEL_TEST_FATAL_AFTER_CHILD_MARKER = $FatalAfterChildMarker
        $env:GRAVEL_TEST_FATAL_TRIGGERED_MARKER = $FatalTriggeredMarker
        $env:GRAVEL_TEST_IDENTITY_UNAVAILABLE_PID_FILE = $IdentityUnavailablePidFile
        $env:GRAVEL_TEST_TRACKING_FAIL_MARKER = $TrackingFailMarker
        $env:GRAVEL_TEST_PID_FAIL_MARKER = $PidFailMarker
        try {
            $process = Start-Process -FilePath $psExe -ArgumentList @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $wrapper,
                '-SupervisorScript', $supervisorScript, '-AppRoot', $fixture.AppRoot, '-DataRoot', $fixture.DataRoot,
                '-FastCgiPort', [string]$port, '-PollSeconds', '1', '-MaxRestartDelaySeconds', '2',
                '-HealthyRuntimeSeconds', '60', '-StartupTimeoutSeconds', '1', '-ListenerFailureSeconds', '1'
            ) -PassThru -WindowStyle Hidden
        } finally {
            foreach ($envName in $envNames) {
                [Environment]::SetEnvironmentVariable($envName, $savedEnv[$envName], 'Process')
            }
        }
        try { [void]$process.Handle } catch { }
        return [pscustomobject]@{
            Fixture = $fixture
            Process = $process
            Port = $port
            Log = (Join-Path $fixture.DataRoot 'Logs\php-cgi-supervisor.log')
            PhpCgiPath = $phpCgiExe
            StopFailMarker = $StopFailMarker
            FatalTriggeredMarker = $FatalTriggeredMarker
            IdentityUnavailablePidFile = $IdentityUnavailablePidFile
            TrackingFailMarker = $TrackingFailMarker
            PidFailMarker = $PidFailMarker
        }
    }
    function Stop-WrappedSupervisorFixture {
        param($Supervisor)
        if ($null -eq $Supervisor) { return }
        $processRunning = $false
        try { $processRunning = ($null -ne $Supervisor.Process -and -not $Supervisor.Process.HasExited) } catch { $processRunning = $false }
        if ($processRunning) {
            try { [System.IO.File]::WriteAllText((Join-Path $Supervisor.Fixture.DataRoot 'php-cgi-supervisor.stop'), 'stop', $utf8) } catch { }
            try {
                if (-not $Supervisor.Process.WaitForExit(10000)) { Stop-Process -Id $Supervisor.Process.Id -Force -ErrorAction SilentlyContinue }
            } catch { }
        }
        try { if ($Supervisor.StopFailMarker) { Remove-Item -LiteralPath $Supervisor.StopFailMarker -Force -ErrorAction SilentlyContinue } } catch { }
        try { if ($Supervisor.IdentityUnavailablePidFile) { Remove-Item -LiteralPath $Supervisor.IdentityUnavailablePidFile -Force -ErrorAction SilentlyContinue } } catch { }
        try { if ($Supervisor.TrackingFailMarker) { Remove-Item -LiteralPath $Supervisor.TrackingFailMarker -Force -ErrorAction SilentlyContinue } } catch { }
        try { if ($Supervisor.PidFailMarker) { Remove-Item -LiteralPath $Supervisor.PidFailMarker -Force -ErrorAction SilentlyContinue } } catch { }
        $pidPath = Join-Path $Supervisor.Fixture.DataRoot 'php-cgi.pid'
        $identityPath = Join-Path $Supervisor.Fixture.DataRoot 'php-cgi.identity.json'
        if (Test-Path -LiteralPath $pidPath -PathType Leaf) {
            try { [void](Stop-GravelProcessFromIdentityFiles -PidFile $pidPath -IdentityFile $identityPath -ExpectedName 'php-cgi' -ExpectedPath $Supervisor.PhpCgiPath -Label 'PHP FastCGI' -TimeoutSeconds 5) } catch { }
        }
        if (Test-Path -LiteralPath $pidPath -PathType Leaf) {
            $runningPid = 0
            if ([int]::TryParse((Get-Content -LiteralPath $pidPath -Raw -ErrorAction SilentlyContinue).Trim(), [ref]$runningPid) -and $runningPid -gt 0) {
                $runningProcess = Get-Process -Id $runningPid -ErrorAction SilentlyContinue
                if ($runningProcess -and $runningProcess.ProcessName -ieq 'php-cgi') { Stop-Process -Id $runningPid -Force -ErrorAction SilentlyContinue }
            }
        }
        try { Remove-Item -LiteralPath (Join-Path $Supervisor.Fixture.DataRoot 'php-cgi-supervisor.stop') -Force -ErrorAction SilentlyContinue } catch { }
    }
    $quickSupervisor = $null
    $healthySupervisor = $null
    try {
        $quickSupervisor = Start-PhpCgiSupervisorFixture 'supervisor-backoff' @('quick:3', 'quick:3', 'quick:3', 'quick:3', 'quick:3', 'quick:3', 'quick:3')
        $healthySupervisor = Start-PhpCgiSupervisorFixture 'supervisor-healthy-reset' @('quick:3', 'quick:3', 'quick:3', 'sleep:63', 'quick:3')
        [void](Wait-SupervisorLog -Path $quickSupervisor.Log -Pattern 'Scheduling php-cgi restart in 60 second\(s\) \(consecutive quick exits: 6,' -TimeoutSeconds 150 -Process $quickSupervisor.Process)
        $quickLog = Get-SupervisorLogText $quickSupervisor.Log
        $quickDelays = @([regex]::Matches($quickLog, 'Scheduling php-cgi restart in (\d+) second\(s\) \(consecutive quick exits: (\d+), maximum delay: (\d+)s\)') | ForEach-Object { [int]$_.Groups[1].Value })
        Assert-True ($quickDelays.Count -ge 6 -and (($quickDelays[0..4]) -join ',') -eq '2,4,8,16,32') ('repeated short-lived php-cgi exits increase the restart delay 2, 4, 8, 16, 32 seconds (actual: ' + ($quickDelays -join ',') + ')')
        Assert-True ($quickDelays.Count -ge 6 -and $quickDelays[5] -eq 60) 'restart delay reaches the 60-second maximum after repeated quick exits'
        Assert-True ($quickLog -match 'Scheduling php-cgi restart in 60 second\(s\) \(consecutive quick exits: 6, maximum delay: 60s\)') 'restart delay stays capped at the 60-second maximum'
        $quickStopLog = Wait-SupervisorLog -Path $quickSupervisor.Log -Pattern 'Scheduling php-cgi restart in 60 second\(s\) \(consecutive quick exits: 6,' -TimeoutSeconds 1 -Process $quickSupervisor.Process
        Assert-True ($quickStopLog -notmatch 'consecutive quick exits: 7') 'quick-exit fixture stops before an unbounded restart loop continues'
        [void](Wait-SupervisorLog -Path $healthySupervisor.Log -Pattern 'stayed healthy for \d+s; restart backoff reset' -TimeoutSeconds 150 -Process $healthySupervisor.Process)
        [void](Wait-SupervisorLog -Path $healthySupervisor.Log -Pattern 'stayed healthy for \d+s; restart backoff reset[\s\S]*Scheduling php-cgi restart in 2 second\(s\) \(consecutive quick exits: 0,' -TimeoutSeconds 40 -Process $healthySupervisor.Process)
        $healthyLog = Get-SupervisorLogText $healthySupervisor.Log
        Assert-True ($healthyLog -match 'Scheduling php-cgi restart in 2 second\(s\) \(consecutive quick exits: 1,') 'healthy fixture first builds a non-zero failure counter with a 2-second delay'
        Assert-True ($healthyLog -match 'stayed healthy for \d+s; restart backoff reset') 'supervisor resets the failure counter after the configured healthy runtime'
        Assert-True ($healthyLog -match 'stayed healthy for (?:6[0-9]|[7-9][0-9]|[1-9][0-9]{2,})s; restart backoff reset') 'healthy counter reset happens only after at least 60 continuous seconds'
        Assert-True ($healthyLog -match 'Scheduling php-cgi restart in 2 second\(s\) \(consecutive quick exits: 0,') 'genuinely healthy php-cgi runtime resets the restart delay to 2 seconds'
    } finally {
        if ($null -ne $quickSupervisor) { Stop-SupervisorFixture $quickSupervisor }
        if ($null -ne $healthySupervisor) { Stop-SupervisorFixture $healthySupervisor }
    }

    Write-Host 'Final review: PHP-CGI supervision validation cleanup, reliable stop and listener health checks:'
    $createdSupervisors = New-Object System.Collections.Generic.List[object]
    $extraProcesses = New-Object System.Collections.Generic.List[object]
    $lockHelperProcess = $null
    try {
        $earlySupervisor = Start-PhpCgiSupervisorFixture 'supervisor-early-validation-cleanup' @('sleep:30') -BeforeStart {
            param($fixtureToMutate)
            $networkPath = Join-Path $fixtureToMutate.DataRoot 'network.json'
            $networkData = Get-Content -LiteralPath $networkPath -Raw | ConvertFrom-Json
            $networkData.public_url = 'http://invalid-not-https.invalid'
            $networkData.lan_url = ''
            [System.IO.File]::WriteAllText($networkPath, ($networkData | ConvertTo-Json -Depth 4) + "`n", $utf8)
        }
        $createdSupervisors.Add($earlySupervisor)
        [void](Wait-Until { $earlySupervisor.Process.HasExited } 8)
        if ($earlySupervisor.Process.HasExited) { [void]$earlySupervisor.Process.WaitForExit(5000) }
        $earlyExitCode = if ($earlySupervisor.Process.HasExited) { $earlySupervisor.Process.ExitCode } else { $null }
        Assert-True ($earlySupervisor.Process.HasExited) 'supervisor exits after an early network validation failure'
        Assert-True ($null -ne $earlyExitCode -and [int]$earlyExitCode -ne 0) 'early supervisor validation failure returns a non-zero exit code'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $earlySupervisor.Fixture.DataRoot 'php-cgi-supervisor.pid'))) 'early validation failure removes its own supervisor PID file'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $earlySupervisor.Fixture.AppRoot 'fake-php-cgi.started'))) 'early validation failure does not start php-cgi'
        Assert-True (Test-GravelPhpCgiSupervisorLockFree -DataRoot $earlySupervisor.Fixture.DataRoot) 'early validation failure releases the supervisor lock'

        $markerSupervisor = Start-PhpCgiSupervisorFixture 'supervisor-stop-marker-before-start' @('sleep:30') -StopMarkerBeforeStart
        $createdSupervisors.Add($markerSupervisor)
        [void](Wait-Until { $markerSupervisor.Process.HasExited } 8)
        if ($markerSupervisor.Process.HasExited) { [void]$markerSupervisor.Process.WaitForExit(5000) }
        Assert-True ($markerSupervisor.Process.HasExited -and $markerSupervisor.Process.ExitCode -eq 0) 'supervisor honors a stop marker that already exists at startup'
        $markerLog = Get-SupervisorLogText $markerSupervisor.Log
        Assert-True ($markerLog -match 'Stop requested by stop marker\.') 'pre-existing stop marker is logged by the supervisor'
        Assert-True ($markerLog -notmatch 'Started php-cgi') 'pre-existing stop marker prevents php-cgi from starting'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $markerSupervisor.Fixture.AppRoot 'fake-php-cgi.started'))) 'pre-existing stop marker leaves no php-cgi started marker'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $markerSupervisor.Fixture.DataRoot 'php-cgi-supervisor.stop'))) 'supervisor removes its stop marker when it exits on startup'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $markerSupervisor.Fixture.DataRoot 'php-cgi-supervisor.pid'))) 'supervisor removes its PID file after stopping on the startup marker'

        $missingPidSupervisor = Start-PhpCgiSupervisorFixture 'supervisor-stop-missing-pid-file' @('sleep:30')
        $createdSupervisors.Add($missingPidSupervisor)
        [void](Wait-SupervisorLog -Path $missingPidSupervisor.Log -Pattern 'is listening on 127\.0\.0\.1:' -TimeoutSeconds 30 -Process $missingPidSupervisor.Process)
        $missingPidChildPath = Join-Path $missingPidSupervisor.Fixture.DataRoot 'php-cgi.pid'
        $missingPidSupervisorPath = Join-Path $missingPidSupervisor.Fixture.DataRoot 'php-cgi-supervisor.pid'
        $missingPidChild = 0
        [void][int]::TryParse((Get-Content -LiteralPath $missingPidChildPath -Raw).Trim(), [ref]$missingPidChild)
        Assert-True ($missingPidChild -gt 0 -and (Test-Path -LiteralPath $missingPidSupervisorPath -PathType Leaf)) 'stop fixture has running supervisor and php-cgi PID files'
        Remove-Item -LiteralPath $missingPidSupervisorPath -Force
        & $stopScript -DataRoot $missingPidSupervisor.Fixture.DataRoot | Out-Null
        Assert-True ($missingPidSupervisor.Process.HasExited) 'Stop-GravelNetwork stops a supervisor whose PID file is missing'
        Assert-True ($null -eq (Get-Process -Id $missingPidChild -ErrorAction SilentlyContinue)) 'Stop-GravelNetwork stops the php-cgi child when the supervisor PID file is missing'
        Assert-True (-not (Test-Path -LiteralPath $missingPidChildPath) -and -not (Test-Path -LiteralPath $missingPidSupervisorPath)) 'stop removes PID files after confirmed termination with a missing supervisor PID file'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $missingPidSupervisor.Fixture.DataRoot 'php-cgi-supervisor.stop'))) 'stop removes the stop marker after confirmed termination'
        Assert-True (Test-GravelPhpCgiSupervisorLockFree -DataRoot $missingPidSupervisor.Fixture.DataRoot) 'stop releases the supervisor lock when the PID file is missing'
        $missingPidLog = Get-SupervisorLogText $missingPidSupervisor.Log
        Assert-True ($missingPidLog -match 'Stop requested by stop marker\.' -and $missingPidLog -match 'Supervisor stopped\.') 'supervisor logs a graceful stop initiated without a PID file'

        $stalePidSupervisor = Start-PhpCgiSupervisorFixture 'supervisor-stop-stale-pid-file' @('sleep:30')
        $createdSupervisors.Add($stalePidSupervisor)
        [void](Wait-SupervisorLog -Path $stalePidSupervisor.Log -Pattern 'is listening on 127\.0\.0\.1:' -TimeoutSeconds 30 -Process $stalePidSupervisor.Process)
        $staleChildPath = Join-Path $stalePidSupervisor.Fixture.DataRoot 'php-cgi.pid'
        $staleSupervisorPath = Join-Path $stalePidSupervisor.Fixture.DataRoot 'php-cgi-supervisor.pid'
        $staleChild = 0
        [void][int]::TryParse((Get-Content -LiteralPath $staleChildPath -Raw).Trim(), [ref]$staleChild)
        [System.IO.File]::WriteAllText($staleSupervisorPath, [string]$PID, $utf8)
        $staleResult = Stop-GravelPhpCgiSupervisor -DataRoot $stalePidSupervisor.Fixture.DataRoot -TimeoutSeconds 5
        Assert-True ($staleResult) 'stop helper succeeds when the supervisor PID file contains a stale PID'
        Assert-True ($null -ne (Get-Process -Id $PID -ErrorAction SilentlyContinue)) 'stop helper never terminates the unrelated process named by a stale PID file'
        Assert-True ($null -eq (Get-Process -Id $stalePidSupervisor.Process.Id -ErrorAction SilentlyContinue)) 'stop helper finds and stops the actual supervisor after PID-file reuse'
        Assert-True ($null -eq (Get-Process -Id $staleChild -ErrorAction SilentlyContinue)) 'stop helper stops the managed php-cgi after stale supervisor PID cleanup'
        Assert-True (-not (Test-Path -LiteralPath $staleSupervisorPath) -and -not (Test-Path -LiteralPath $staleChildPath)) 'stop helper removes stale supervisor PID and child PID files after verification'
        Assert-True (Test-GravelPhpCgiSupervisorLockFree -DataRoot $stalePidSupervisor.Fixture.DataRoot) 'stop helper confirms the supervisor lock is free after stale PID cleanup'

        $lockFixture = New-Fixture 'supervisor-stop-lock-held'
        $lockPath = Join-Path $lockFixture.DataRoot 'php-cgi-supervisor.lock'
        $lockHelperScript = Join-Path $lockFixture.Root 'hold-supervisor-lock.ps1'
        $lockBody = "`$stream = [System.IO.File]::Open('" + $lockPath + "', [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)" + [Environment]::NewLine + 'Start-Sleep -Seconds 30' + [Environment]::NewLine + "`$stream.Dispose()" + [Environment]::NewLine
        [System.IO.File]::WriteAllText($lockHelperScript, $lockBody, $utf8)
        $lockHelperProcess = Start-Process -FilePath $psExe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $lockHelperScript) -PassThru -WindowStyle Hidden
        $extraProcesses.Add($lockHelperProcess)
        [void](Wait-Until { -not (Test-GravelPhpCgiSupervisorLockFree -DataRoot $lockFixture.DataRoot) } 5)
        Assert-True (-not (Test-GravelPhpCgiSupervisorLockFree -DataRoot $lockFixture.DataRoot)) 'lock fixture holds the supervisor lock exclusively'
        Assert-Throws { Stop-GravelPhpCgiSupervisor -DataRoot $lockFixture.DataRoot -TimeoutSeconds 1 } 'Could not confirm PHP FastCGI supervisor termination.*stop marker was not removed' 'stop helper fails when no supervisor can be verified and the lock stays held'
        Assert-True (Test-Path -LiteralPath (Join-Path $lockFixture.DataRoot 'php-cgi-supervisor.stop') -PathType Leaf) 'stop helper keeps the stop marker when termination is unconfirmed'
        try { Stop-Process -Id $lockHelperProcess.Id -Force -ErrorAction SilentlyContinue } catch { }
        [void](Wait-Until { Test-GravelPhpCgiSupervisorLockFree -DataRoot $lockFixture.DataRoot } 5)
        $lockReleaseResult = Stop-GravelPhpCgiSupervisor -DataRoot $lockFixture.DataRoot -TimeoutSeconds 2
        Assert-True ($lockReleaseResult) 'stop helper succeeds after the supervisor lock is released'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $lockFixture.DataRoot 'php-cgi-supervisor.stop'))) 'stop helper removes the stop marker only after the lock is free'

        $missingListenerSupervisor = Start-PhpCgiSupervisorFixture 'supervisor-missing-listener-recovery' @('nolisten:30', 'sleep:30') -StartupTimeoutSeconds 2 -ListenerFailureSeconds 1 -MaxRestartDelaySeconds 4
        $createdSupervisors.Add($missingListenerSupervisor)
        $missingListenerLog = Wait-SupervisorLog -Path $missingListenerSupervisor.Log -Pattern 'Restarting unhealthy php-cgi[\s\S]*Started php-cgi PID \d+\.[\s\S]*is listening on 127\.0\.0\.1:' -TimeoutSeconds 30 -Process $missingListenerSupervisor.Process
        Assert-True ($missingListenerLog -match 'is running but its FastCGI listener on 127\.0\.0\.1:\d+ is not ready \(Absent\)\. Restarting unhealthy php-cgi\.') 'supervisor detects a live php-cgi with no FastCGI listener and restarts it'
        Assert-True ($missingListenerLog -match 'Scheduling php-cgi restart in 2 second\(s\) \(consecutive quick exits: 1,') ('missing-listener restart uses the bounded failure backoff (schedules: ' + ((@([regex]::Matches($missingListenerLog, 'Scheduling[^\r\n]*') | ForEach-Object { $_.Value })) -join ' | ') + '; errors: ' + ((@([regex]::Matches($missingListenerLog, 'Could not[^\r\n]*') | ForEach-Object { $_.Value })) -join ' | ') + ')')
        $missingListenerStarts = @([regex]::Matches($missingListenerLog, 'Started php-cgi PID (\d+)\.') | ForEach-Object { [int]$_.Groups[1].Value })
        Assert-True ($missingListenerStarts.Count -ge 2 -and $missingListenerStarts[0] -ne $missingListenerStarts[$missingListenerStarts.Count - 1]) 'missing-listener recovery starts a replacement php-cgi process'
        $missingListenerFirstPid = $missingListenerStarts[0]
        $missingListenerSecondPid = $missingListenerStarts[$missingListenerStarts.Count - 1]
        Assert-True ($null -eq (Get-Process -Id $missingListenerFirstPid -ErrorAction SilentlyContinue)) 'supervisor terminates the unhealthy php-cgi that had no listener'
        $missingListenerReady = Get-GravelListenerReadiness -Port $missingListenerSupervisor.Port -ExpectedProcessId $missingListenerSecondPid
        Assert-True ($missingListenerReady.Ready) 'replacement php-cgi owns the loopback FastCGI listener after missing-listener recovery'

        $dropSupervisor = Start-PhpCgiSupervisorFixture 'supervisor-listener-loss-recovery' @('drop:2:30', 'sleep:30') -StartupTimeoutSeconds 5 -ListenerFailureSeconds 1 -HealthyRuntimeSeconds 1 -MaxRestartDelaySeconds 4
        $createdSupervisors.Add($dropSupervisor)
        [void](Wait-SupervisorLog -Path $dropSupervisor.Log -Pattern 'is listening on 127\.0\.0\.1:' -TimeoutSeconds 30 -Process $dropSupervisor.Process)
        $dropLog = Wait-SupervisorLog -Path $dropSupervisor.Log -Pattern 'Restarting unhealthy php-cgi[\s\S]*Started php-cgi PID \d+\.[\s\S]*is listening on 127\.0\.0\.1:' -TimeoutSeconds 30 -Process $dropSupervisor.Process
        Assert-True ($dropLog -match 'is running but its FastCGI listener on 127\.0\.0\.1:\d+ is not ready \(Absent\)\. Restarting unhealthy php-cgi\.') 'supervisor detects loss of a previously working FastCGI listener'
        $dropStarts = @([regex]::Matches($dropLog, 'Started php-cgi PID (\d+)\.') | ForEach-Object { [int]$_.Groups[1].Value })
        Assert-True ($dropStarts.Count -ge 2 -and $dropStarts[0] -ne $dropStarts[$dropStarts.Count - 1]) 'listener-loss recovery replaces the live php-cgi process'
        $dropFirstPid = $dropStarts[0]
        $dropSecondPid = $dropStarts[$dropStarts.Count - 1]
        Assert-True ($null -eq (Get-Process -Id $dropFirstPid -ErrorAction SilentlyContinue)) 'supervisor stops the live php-cgi after its listener fails'
        $dropReady = Get-GravelListenerReadiness -Port $dropSupervisor.Port -ExpectedProcessId $dropSecondPid
        Assert-True ($dropReady.Ready) 'replacement php-cgi restores the loopback FastCGI listener after listener loss'
    } finally {
        foreach ($extra in $extraProcesses) {
            try { if ($extra -and -not $extra.HasExited) { Stop-Process -Id $extra.Id -Force -ErrorAction SilentlyContinue } } catch { }
        }
        foreach ($created in $createdSupervisors) { Stop-SupervisorFixture $created }
    }

    Write-Host 'Final review: PHP-CGI process identity, adoption, guardian, preflight and startup failure paths:'
    $createdSupervisors = New-Object System.Collections.Generic.List[object]
    $extraProcesses = New-Object System.Collections.Generic.List[object]
    try {
        $identityFixture = New-Fixture 'supervisor-process-identity'
        $identityPhpDir = Join-Path $identityFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $identityPhpDir | Out-Null
        $identityExe = Join-Path $identityPhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $identityExe
        $identityPort = Get-FreeTcpPort
        $identityRun = Start-ExternalFakePhpCgi -ExePath $identityExe -Port $identityPort -WorkingDirectory (Join-Path $identityFixture.Root 'identity-run') -Plan @('sleep:20')
        $extraProcesses.Add($identityRun.Process)
        $identityReady = Wait-Until { (Get-Process -Id $identityRun.Process.Id -ErrorAction SilentlyContinue) -and (Get-GravelListenerReadiness -Port $identityPort -ExpectedProcessId $identityRun.Process.Id).Ready } 8
        Assert-True ($identityReady) 'identity fixture php-cgi process owns its loopback listener'
        $identityProcess = Get-Process -Id $identityRun.Process.Id
        $identityStartedAt = $identityProcess.StartTime.ToUniversalTime()
        $identityGood = Get-GravelPhpCgiProcessIdentity -ProcessId $identityProcess.Id -ExpectedPath $identityExe -ExpectedStartedAtUtc $identityStartedAt -ExpectedOwnerSid $script:current.Sid
        Assert-True ($identityGood.Valid) 'process identity validation accepts the expected php-cgi path, start time and owner'
        $identityWrongPath = Join-Path $identityFixture.Root 'foreign\php-cgi.exe'
        $identityBadPath = Get-GravelPhpCgiProcessIdentity -ProcessId $identityProcess.Id -ExpectedPath $identityWrongPath -ExpectedStartedAtUtc $identityStartedAt -ExpectedOwnerSid $script:current.Sid
        Assert-True (-not $identityBadPath.Valid -and $identityBadPath.Reason -match 'executable path mismatch') 'process identity validation rejects a different executable path'
        $identityBadStart = Get-GravelPhpCgiProcessIdentity -ProcessId $identityProcess.Id -ExpectedPath $identityExe -ExpectedStartedAtUtc $identityStartedAt.AddMinutes(10) -ExpectedOwnerSid $script:current.Sid
        Assert-True (-not $identityBadStart.Valid -and $identityBadStart.Reason -match 'start time mismatch') 'process identity validation rejects PID reuse with a different start time'
        $identityBadOwner = Get-GravelPhpCgiProcessIdentity -ProcessId $identityProcess.Id -ExpectedPath $identityExe -ExpectedStartedAtUtc $identityStartedAt -ExpectedOwnerSid 'S-1-5-32-544'
        Assert-True (-not $identityBadOwner.Valid -and $identityBadOwner.Reason -match 'owner mismatch') 'process identity validation rejects a different process owner'
        $identityBadCommand = Get-GravelPhpCgiProcessIdentity -ProcessId $identityProcess.Id -ExpectedPath $identityExe -ExpectedStartedAtUtc $identityStartedAt -ExpectedOwnerSid $script:current.Sid -ExpectedCommandLinePattern '-b\s+127\.0\.0\.1:1(?:\s|$)'
        Assert-True (-not $identityBadCommand.Valid -and $identityBadCommand.Reason -match 'command line mismatch') 'process identity validation rejects a different loopback command line'
        $identityStopWrong = Stop-GravelVerifiedPhpCgiProcess -ProcessId $identityProcess.Id -ExpectedPath $identityWrongPath -ExpectedStartedAtUtc $identityStartedAt -ExpectedOwnerSid $script:current.Sid
        Assert-True (-not $identityStopWrong -and $null -ne (Get-Process -Id $identityProcess.Id -ErrorAction SilentlyContinue)) 'verified stop refuses a process with the wrong executable path'
        $identityStopWrongStart = Stop-GravelVerifiedPhpCgiProcess -ProcessId $identityProcess.Id -ExpectedPath $identityExe -ExpectedStartedAtUtc $identityStartedAt.AddMinutes(10) -ExpectedOwnerSid $script:current.Sid
        Assert-True (-not $identityStopWrongStart -and $null -ne (Get-Process -Id $identityProcess.Id -ErrorAction SilentlyContinue)) 'verified stop refuses a process whose start time does not match'
        $identityStopGood = Stop-GravelVerifiedPhpCgiProcess -ProcessId $identityProcess.Id -ExpectedPath $identityExe -ExpectedStartedAtUtc $identityStartedAt -ExpectedOwnerSid $script:current.Sid
        Assert-True ($identityStopGood) 'verified stop terminates a fully validated php-cgi process'
        [void](Wait-Until { $null -eq (Get-Process -Id $identityProcess.Id -ErrorAction SilentlyContinue) } 5)
        Assert-True ($null -eq (Get-Process -Id $identityProcess.Id -ErrorAction SilentlyContinue)) 'verified stop confirmation observes the process exit'

        $adoptSupervisor = Start-PhpCgiSupervisorFixture 'supervisor-adoption-backoff' @('quick:3', 'quick:3', 'sleep:30') -MaxRestartDelaySeconds 16 -HealthyRuntimeSeconds 60 -StartupTimeoutSeconds 5
        $createdSupervisors.Add($adoptSupervisor)
        [void](Wait-SupervisorLog -Path $adoptSupervisor.Log -Pattern 'Scheduling php-cgi restart in 4 second\(s\) \(consecutive quick exits: 2,' -TimeoutSeconds 30 -Process $adoptSupervisor.Process)
        $adoptBeforeLog = Get-SupervisorLogText $adoptSupervisor.Log
        Assert-True ($adoptBeforeLog -match 'Scheduling php-cgi restart in 4 second\(s\) \(consecutive quick exits: 2,') 'adoption fixture first builds a non-zero restart failure counter'
        $adoptExternal = Start-ExternalFakePhpCgi -ExePath $adoptSupervisor.PhpCgiPath -Port $adoptSupervisor.Port -WorkingDirectory (Join-Path $adoptSupervisor.Fixture.Root 'adoption-run') -Plan @('listenquick:7000:3')
        $extraProcesses.Add($adoptExternal.Process)
        $adoptListenerReady = Wait-Until { (Get-GravelListenerReadiness -Port $adoptSupervisor.Port -ExpectedProcessId $adoptExternal.Process.Id).Ready } 10
        Assert-True ($adoptListenerReady) 'adoption fixture php-cgi is listening during the supervisor retry delay'
        $adoptPattern = 'Adopted existing php-cgi PID ' + $adoptExternal.Process.Id + ' listening on 127\.0\.0\.1:' + $adoptSupervisor.Port + '\.[\s\S]*Scheduling php-cgi restart in 8 second\(s\) \(consecutive quick exits: 3,'
        $adoptLog = Wait-SupervisorLog -Path $adoptSupervisor.Log -Pattern $adoptPattern -TimeoutSeconds 30 -Process $adoptSupervisor.Process
        Assert-True ($adoptLog -match ('Adopted existing php-cgi PID ' + $adoptExternal.Process.Id + ' listening on 127\.0\.0\.1:' + $adoptSupervisor.Port + '\.')) 'supervisor adopts an already-listening php-cgi with the expected path, owner and loopback command line'
        Assert-True ($adoptLog -match 'Scheduling php-cgi restart in 8 second\(s\) \(consecutive quick exits: 3,') 'adoption keeps the existing failure counter instead of resetting restart backoff'
        Assert-True ($adoptLog -notmatch 'restart backoff reset') 'adopted short-lived php-cgi does not reset restart backoff'
        Stop-SupervisorFixture $adoptSupervisor

        $foreignFixture = New-Fixture 'supervisor-reject-foreign-path'
        $foreignPhpDir = Join-Path $foreignFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $foreignPhpDir | Out-Null
        $foreignExpectedExe = Join-Path $foreignPhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $foreignExpectedExe
        $foreignExe = Join-Path $foreignFixture.Root 'foreign\php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $foreignExe
        $foreignPort = Get-FreeTcpPort
        $foreignRun = Start-ExternalFakePhpCgi -ExePath $foreignExe -Port $foreignPort -WorkingDirectory (Join-Path $foreignFixture.Root 'foreign-run') -Plan @('sleep:20')
        $extraProcesses.Add($foreignRun.Process)
        $foreignReady = Wait-Until { (Get-GravelListenerReadiness -Port $foreignPort -ExpectedProcessId $foreignRun.Process.Id).Ready } 8
        Assert-True ($foreignReady) 'foreign-path php-cgi fixture is listening on the FastCGI port'
        $foreignSupervisor = Start-SupervisorOnFixture -Fixture $foreignFixture -Port $foreignPort -Plan @('sleep:30') -PollSeconds 1 -MaxRestartDelaySeconds 4 -StartupTimeoutSeconds 5 -ListenerFailureSeconds 1
        $createdSupervisors.Add($foreignSupervisor)
        $foreignConflictLog = Wait-SupervisorLog -Path $foreignSupervisor.Log -Pattern 'not the expected loopback php-cgi \(executable path mismatch\)' -TimeoutSeconds 30 -Process $foreignSupervisor.Process
        Assert-True ($foreignConflictLog -match 'retrying in 2 second\(s\) \(port conflicts: 1, maximum delay: 4s\)') 'port-conflict retry logs the reason, backoff delay and conflict count'
        Assert-True ($foreignConflictLog -notmatch 'Adopted existing php-cgi') 'supervisor refuses to adopt a php-cgi executable from a foreign path'
        Start-Sleep -Milliseconds 1000
        $foreignConflictLater = Get-SupervisorLogText $foreignSupervisor.Log
        Assert-True ([regex]::Matches($foreignConflictLater, 'port conflicts: 1, maximum delay: 4s').Count -eq 1 -and $foreignConflictLater -notmatch 'port conflicts: 2') 'port-conflict retry waits for the backoff delay instead of logging a tight loop'
        Stop-Process -Id $foreignRun.Process.Id -Force -ErrorAction SilentlyContinue
        [void](Wait-Until { $null -eq (Get-Process -Id $foreignRun.Process.Id -ErrorAction SilentlyContinue) } 5)
        $foreignRecoveredLog = Wait-SupervisorLog -Path $foreignSupervisor.Log -Pattern 'Started php-cgi PID \d+\.[\s\S]*is listening on 127\.0\.0\.1:' -TimeoutSeconds 30 -Process $foreignSupervisor.Process
        $foreignSupervisorStarts = @([regex]::Matches($foreignRecoveredLog, 'Started php-cgi PID (\d+)\.') | ForEach-Object { [int]$_.Groups[1].Value })
        Assert-True ($foreignSupervisorStarts.Count -ge 1 -and $foreignSupervisorStarts[$foreignSupervisorStarts.Count - 1] -ne $foreignRun.Process.Id) 'supervisor starts its own php-cgi after the foreign-path listener exits'
        $foreignOwnPid = $foreignSupervisorStarts[$foreignSupervisorStarts.Count - 1]
        $foreignOwnReady = Get-GravelListenerReadiness -Port $foreignPort -ExpectedProcessId $foreignOwnPid
        Assert-True ($foreignOwnReady.Ready) 'supervisor-owned php-cgi owns the listener after the foreign-path conflict clears'
        Stop-SupervisorFixture $foreignSupervisor

        $nonLoopFixture = New-Fixture 'supervisor-reject-non-loopback'
        $nonLoopPhpDir = Join-Path $nonLoopFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $nonLoopPhpDir | Out-Null
        $nonLoopExe = Join-Path $nonLoopPhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $nonLoopExe
        $nonLoopPort = Get-FreeTcpPort
        $nonLoopRun = Start-ExternalFakePhpCgi -ExePath $nonLoopExe -Port $nonLoopPort -WorkingDirectory (Join-Path $nonLoopFixture.Root 'non-loopback-run') -Plan @('sleep:20') -BindAddress '0.0.0.0'
        $extraProcesses.Add($nonLoopRun.Process)
        $nonLoopReady = Wait-Until { @(Get-GravelTcpListenerEntries -Port $nonLoopPort | Where-Object { [int]$_.OwningProcess -eq $nonLoopRun.Process.Id }).Count -gt 0 } 8
        Assert-True ($nonLoopReady) 'non-loopback listener fixture is listening on all interfaces'
        $nonLoopSupervisor = Start-SupervisorOnFixture -Fixture $nonLoopFixture -Port $nonLoopPort -Plan @('sleep:30') -PollSeconds 1 -MaxRestartDelaySeconds 4 -StartupTimeoutSeconds 5 -ListenerFailureSeconds 1
        $createdSupervisors.Add($nonLoopSupervisor)
        $nonLoopLog = Wait-SupervisorLog -Path $nonLoopSupervisor.Log -Pattern ('0\.0\.0\.0:' + $nonLoopPort) -TimeoutSeconds 30 -Process $nonLoopSupervisor.Process
        Assert-True ($nonLoopLog -match 'not the expected loopback php-cgi' -and $nonLoopLog -match ('0\.0\.0\.0:' + $nonLoopPort)) 'supervisor refuses to adopt a non-loopback FastCGI listener'
        Assert-True ($nonLoopLog -notmatch 'Adopted existing php-cgi') 'non-loopback listener is never adopted'
        Stop-Process -Id $nonLoopRun.Process.Id -Force -ErrorAction SilentlyContinue
        [void](Wait-Until { $null -eq (Get-Process -Id $nonLoopRun.Process.Id -ErrorAction SilentlyContinue) } 5)
        $nonLoopRecoveredLog = Wait-SupervisorLog -Path $nonLoopSupervisor.Log -Pattern 'Started php-cgi PID \d+\.[\s\S]*is listening on 127\.0\.0\.1:' -TimeoutSeconds 30 -Process $nonLoopSupervisor.Process
        $nonLoopStarts = @([regex]::Matches($nonLoopRecoveredLog, 'Started php-cgi PID (\d+)\.') | ForEach-Object { [int]$_.Groups[1].Value })
        Assert-True ($nonLoopStarts.Count -ge 1 -and $nonLoopStarts[$nonLoopStarts.Count - 1] -ne $nonLoopRun.Process.Id) 'supervisor starts its own loopback php-cgi after the non-loopback listener exits'
        $nonLoopOwnPid = $nonLoopStarts[$nonLoopStarts.Count - 1]
        Assert-True ((Get-GravelListenerReadiness -Port $nonLoopPort -ExpectedProcessId $nonLoopOwnPid).Ready) 'supervisor-owned loopback php-cgi owns the listener after the non-loopback conflict clears'
        Stop-SupervisorFixture $nonLoopSupervisor

        $lockSupervisor = Start-PhpCgiSupervisorFixture 'supervisor-single-instance-lock' @('sleep:30')
        $createdSupervisors.Add($lockSupervisor)
        [void](Wait-SupervisorLog -Path $lockSupervisor.Log -Pattern 'is listening on 127\.0\.0\.1:' -TimeoutSeconds 30 -Process $lockSupervisor.Process)
        $lockSupervisorPidPath = Join-Path $lockSupervisor.Fixture.DataRoot 'php-cgi-supervisor.pid'
        $lockChildPidPath = Join-Path $lockSupervisor.Fixture.DataRoot 'php-cgi.pid'
        $lockSupervisorPid = [int](Get-Content -LiteralPath $lockSupervisorPidPath -Raw).Trim()
        $lockChildPid = [int](Get-Content -LiteralPath $lockChildPidPath -Raw).Trim()
        $secondStdOut = Join-Path $lockSupervisor.Fixture.Root 'second-supervisor.out.txt'
        $secondSupervisor = Start-SupervisorOnFixture -Fixture $lockSupervisor.Fixture -Port $lockSupervisor.Port -Plan @('sleep:30') -StdOutPath $secondStdOut
        $extraProcesses.Add($secondSupervisor.Process)
        [void](Wait-Until { $secondSupervisor.Process.HasExited } 8)
        if ($secondSupervisor.Process.HasExited) { [void]$secondSupervisor.Process.WaitForExit(5000) }
        Assert-True ($secondSupervisor.Process.HasExited -and $secondSupervisor.Process.ExitCode -eq 0) 'a second supervisor exits cleanly without taking the lock'
        $secondOutText = ''
        if (Test-Path -LiteralPath $secondStdOut -PathType Leaf) { $secondOutText = Get-Content -LiteralPath $secondStdOut -Raw }
        Assert-True ($secondOutText -match 'already running') 'a second supervisor reports that the existing supervisor is already running'
        Assert-True ($null -ne (Get-Process -Id $lockSupervisorPid -ErrorAction SilentlyContinue) -and (Get-Content -LiteralPath $lockSupervisorPidPath -Raw).Trim() -eq [string]$lockSupervisorPid) 'the running supervisor and its PID file are unchanged after a second launch'
        Assert-True ($null -ne (Get-Process -Id $lockChildPid -ErrorAction SilentlyContinue)) 'the running supervisor keeps its php-cgi child after a second launch'
        Assert-True ((Get-GravelListenerReadiness -Port $lockSupervisor.Port -ExpectedProcessId $lockChildPid).Ready) 'the original php-cgi keeps the listener after a second supervisor launch'
        Stop-SupervisorFixture $lockSupervisor

        $startGuard = New-StartAppFixture 'supervisor-start-preflight-guard'
        $startGuardPort = Get-FreeTcpPort
        $startGuardSupervisor = Start-SupervisorOnFixture -Fixture $startGuard.Fixture -Port $startGuardPort -Plan @('sleep:30') -PollSeconds 1 -MaxRestartDelaySeconds 8 -StartupTimeoutSeconds 5 -ListenerFailureSeconds 1
        $createdSupervisors.Add($startGuardSupervisor)
        [void](Wait-SupervisorLog -Path $startGuardSupervisor.Log -Pattern 'is listening on 127\.0\.0\.1:' -TimeoutSeconds 30 -Process $startGuardSupervisor.Process)
        $startGuardPidPath = Join-Path $startGuard.DataRoot 'php-cgi-supervisor.pid'
        $startGuardChildPath = Join-Path $startGuard.DataRoot 'php-cgi.pid'
        $startGuardPid = [int](Get-Content -LiteralPath $startGuardPidPath -Raw).Trim()
        $startGuardChildPid = [int](Get-Content -LiteralPath $startGuardChildPath -Raw).Trim()
        $startGuardLogBefore = Get-SupervisorLogText $startGuardSupervisor.Log
        $startGuardTailscalePort = Get-FreeTcpPort
        $savedProcessEnv = @{}
        foreach ($envName in @('GRAVEL_DATA_PATH', 'GRAVEL_OFFLINE', 'GRAVEL_EDITION', 'APP_ENV', 'APP_DEBUG', 'DB_CONNECTION', 'DB_HOST', 'DB_PORT', 'DB_DATABASE', 'DB_USERNAME', 'APP_URL', 'SESSION_SECURE_COOKIE', 'TRUSTED_PROXIES')) {
            $savedProcessEnv[$envName] = [Environment]::GetEnvironmentVariable($envName, 'Process')
        }
        function global:Get-Service { [CmdletBinding()] param([string]$Name) return $null }
        $startPreflightError = ''
        try {
            try {
                & $startScript -AppRoot $startGuard.AppRoot -DataRoot $startGuard.DataRoot -CaddyPath $startGuard.CaddyPath -FastCgiPort $startGuardPort -TailscalePort $startGuardTailscalePort | Out-Null
            } catch {
                $startPreflightError = $_.Exception.Message
            }
        } finally {
            Remove-Item Function:\Get-Service -Force -ErrorAction SilentlyContinue
            foreach ($envName in $savedProcessEnv.Keys) {
                if ($null -eq $savedProcessEnv[$envName]) {
                    Remove-Item ("Env:\" + $envName) -ErrorAction SilentlyContinue
                } else {
                    Set-Item ("Env:\" + $envName) -Value $savedProcessEnv[$envName]
                }
            }
        }
        Assert-True ($startPreflightError -match "PostgreSQL service 'postgresql-x64-16' was not found") 'Start-GravelNetwork fails during the preflight service check as configured by the fixture'
        Assert-True ($null -ne (Get-Process -Id $startGuardPid -ErrorAction SilentlyContinue)) 'failed Start-GravelNetwork preflight does not stop an already-running healthy supervisor'
        Assert-True ($null -ne (Get-Process -Id $startGuardChildPid -ErrorAction SilentlyContinue)) 'failed Start-GravelNetwork preflight does not stop the existing php-cgi child'
        Assert-True ((Get-Content -LiteralPath $startGuardPidPath -Raw).Trim() -eq [string]$startGuardPid) 'failed Start-GravelNetwork preflight preserves the existing supervisor PID file'
        Assert-True ((Get-GravelListenerReadiness -Port $startGuardPort -ExpectedProcessId $startGuardChildPid).Ready) 'failed Start-GravelNetwork preflight preserves the existing FastCGI listener'
        $startGuardLogAfter = Get-SupervisorLogText $startGuardSupervisor.Log
        Assert-True ($startGuardLogAfter -eq $startGuardLogBefore -and $startGuardLogAfter -notmatch 'Stop requested by stop marker') 'failed Start-GravelNetwork preflight sends no stop request to the existing supervisor'
        Stop-SupervisorFixture $startGuardSupervisor

        $guardianSupervisor = Start-PhpCgiSupervisorFixture 'supervisor-crash-guardian-recovery' @('sleep:30') -Guardian -GuardianRestartDelaySeconds 2 -MaxRestartDelaySeconds 8 -StartupTimeoutSeconds 5 -ListenerFailureSeconds 1
        $createdSupervisors.Add($guardianSupervisor)
        $guardianInitialLog = Wait-SupervisorLog -Path $guardianSupervisor.Log -Pattern 'Crash guardian started[\s\S]*Started supervisor process PID \d+\.[\s\S]*php-cgi PID \d+ is listening on 127\.0\.0\.1:' -TimeoutSeconds 30 -Process $guardianSupervisor.Process
        Assert-True ($guardianInitialLog -match 'Crash guardian started') 'guardian mode starts the crash guardian supervisor wrapper'
        $guardianSupervisorStarts = @([regex]::Matches($guardianInitialLog, 'Started supervisor process PID (\d+)\.') | ForEach-Object { [int]$_.Groups[1].Value })
        $guardianPhpCgiMatches = @([regex]::Matches($guardianInitialLog, 'php-cgi PID (\d+) is listening on 127\.0\.0\.1:') | ForEach-Object { [int]$_.Groups[1].Value })
        Assert-True ($guardianSupervisorStarts.Count -ge 1 -and $guardianPhpCgiMatches.Count -ge 1) 'guardian fixture reports supervisor and php-cgi PIDs'
        $guardianOldSupervisorPid = $guardianSupervisorStarts[$guardianSupervisorStarts.Count - 1]
        $guardianPhpCgiPid = $guardianPhpCgiMatches[$guardianPhpCgiMatches.Count - 1]
        Assert-True ($null -ne (Get-Process -Id $guardianOldSupervisorPid -ErrorAction SilentlyContinue) -and $null -ne (Get-Process -Id $guardianPhpCgiPid -ErrorAction SilentlyContinue)) 'guardian fixture supervisor and php-cgi are running before the crash'
        Stop-Process -Id $guardianOldSupervisorPid -Force -ErrorAction Stop
        $guardianRecovered = Wait-Until {
            $guardianText = Get-SupervisorLogText $guardianSupervisor.Log
            $guardianMatches = @([regex]::Matches($guardianText, 'Started supervisor process PID (\d+)\.') | ForEach-Object { [int]$_.Groups[1].Value })
            return ($guardianMatches.Count -ge 2 -and $guardianText -match ('Adopted existing php-cgi PID ' + $guardianPhpCgiPid + ' listening'))
        } 18
        Assert-True ($guardianRecovered) 'guardian restarts the supervisor after an unexpected supervisor crash'
        $guardianRecoveredLog = Get-SupervisorLogText $guardianSupervisor.Log
        $guardianRecoveredStarts = @([regex]::Matches($guardianRecoveredLog, 'Started supervisor process PID (\d+)\.') | ForEach-Object { [int]$_.Groups[1].Value })
        $guardianNewSupervisorPid = $guardianRecoveredStarts[$guardianRecoveredStarts.Count - 1]
        Assert-True ($guardianNewSupervisorPid -ne $guardianOldSupervisorPid -and $null -ne (Get-Process -Id $guardianNewSupervisorPid -ErrorAction SilentlyContinue)) 'guardian starts a new supervisor process with a different PID after the crash'
        Assert-True ($guardianRecoveredLog -match ('Adopted existing php-cgi PID ' + $guardianPhpCgiPid + ' listening')) 'replacement supervisor adopts the surviving verified php-cgi process'
        Assert-True ($null -ne (Get-Process -Id $guardianPhpCgiPid -ErrorAction SilentlyContinue)) 'surviving php-cgi stays running across the supervisor crash recovery'
        Assert-True ((Get-GravelListenerReadiness -Port $guardianSupervisor.Port -ExpectedProcessId $guardianPhpCgiPid).Ready) 'FastCGI listener remains available after guardian recovery'
        Assert-True ($null -ne (Get-Process -Id $guardianSupervisor.Process.Id -ErrorAction SilentlyContinue)) 'guardian process stays alive after restarting the supervisor'
        $guardianStopResult = Stop-GravelPhpCgiSupervisor -DataRoot $guardianSupervisor.Fixture.DataRoot -TimeoutSeconds 10
        Assert-True ($guardianStopResult) 'stop helper stops both the guardian and its supervisor'
        [void](Wait-Until { $guardianSupervisor.Process.HasExited } 5)
        Assert-True ($guardianSupervisor.Process.HasExited) 'guardian exits after the stop marker is processed'
        Assert-True ($null -eq (Get-Process -Id $guardianNewSupervisorPid -ErrorAction SilentlyContinue) -and $null -eq (Get-Process -Id $guardianPhpCgiPid -ErrorAction SilentlyContinue)) 'guardian stop removes both supervisor and php-cgi processes'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $guardianSupervisor.Fixture.DataRoot 'php-cgi-supervisor.pid')) -and -not (Test-Path -LiteralPath (Join-Path $guardianSupervisor.Fixture.DataRoot 'php-cgi.pid'))) 'guardian stop removes supervisor and php-cgi PID files'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $guardianSupervisor.Fixture.DataRoot 'php-cgi-supervisor.stop')) -and (Test-GravelPhpCgiSupervisorLockFree -DataRoot $guardianSupervisor.Fixture.DataRoot)) 'guardian stop removes the stop marker and leaves the lock free'
        $guardianStoppedLog = Get-SupervisorLogText $guardianSupervisor.Log
        Assert-True ($guardianStoppedLog -match 'Crash guardian stopped\.') 'guardian logs its clean shutdown'

        $brokenSupervisor = Start-PhpCgiSupervisorFixture 'supervisor-start-failure-backoff' @('sleep:30') -BrokenPhpCgi -MaxRestartDelaySeconds 4 -StartupTimeoutSeconds 5
        $createdSupervisors.Add($brokenSupervisor)
        $brokenLog = Wait-SupervisorLog -Path $brokenSupervisor.Log -Pattern 'Could not start php-cgi\.exe:[\s\S]*Retrying in 2 second\(s\) \(consecutive start failures: 1, maximum delay: 4s\)\.' -TimeoutSeconds 30 -Process $brokenSupervisor.Process
        Assert-True ($brokenLog -match 'Could not start php-cgi\.exe:') 'supervisor logs the php-cgi start failure reason'
        Assert-True ($brokenLog -match 'Retrying in 2 second\(s\) \(consecutive start failures: 1, maximum delay: 4s\)\.') 'first php-cgi start failure retries after 2 seconds with failure count and maximum delay'
        $brokenSecondLog = Wait-SupervisorLog -Path $brokenSupervisor.Log -Pattern 'Retrying in 4 second\(s\) \(consecutive start failures: 2, maximum delay: 4s\)\.' -TimeoutSeconds 30 -Process $brokenSupervisor.Process
        Assert-True ($brokenSecondLog -match 'Retrying in 4 second\(s\) \(consecutive start failures: 2, maximum delay: 4s\)\.') 'repeated php-cgi start failure backs off to the configured maximum delay'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $brokenSupervisor.Fixture.AppRoot 'fake-php-cgi.started'))) 'broken php-cgi fixture never launches a child process'
        Assert-True ($null -ne (Get-Process -Id $brokenSupervisor.Process.Id -ErrorAction SilentlyContinue)) 'supervisor stays alive while retrying a failed php-cgi start'
        Stop-SupervisorFixture $brokenSupervisor

        $exitSupervisor = Start-PhpCgiSupervisorFixture 'supervisor-exit-code-and-credentials' @('quick:7', 'sleep:30') -MaxRestartDelaySeconds 4 -StartupTimeoutSeconds 5
        $createdSupervisors.Add($exitSupervisor)
        $exitLog = Wait-SupervisorLog -Path $exitSupervisor.Log -Pattern 'php-cgi PID \d+ exited unexpectedly \(exit code 7, uptime \d+s\)[\s\S]*Scheduling php-cgi restart in 2 second\(s\) \(consecutive quick exits: 1,' -TimeoutSeconds 30 -Process $exitSupervisor.Process
        Assert-True ($exitLog -match 'php-cgi PID \d+ exited unexpectedly \(exit code 7, uptime \d+s\)') 'supervisor logs the php-cgi exit code and uptime'
        Assert-True ($exitLog -notmatch 'exit code \(unknown\)') 'supervisor exit logging reports the real exit code when available'
        $exitEnvPath = Join-Path $exitSupervisor.Fixture.AppRoot 'fake-php-cgi.env'
        $exitEnvPresent = Wait-Until { (Test-Path -LiteralPath $exitEnvPath -PathType Leaf) } 5
        Assert-True ($exitEnvPresent -and ((Get-Content -LiteralPath $exitEnvPath -Raw) -match 'db_password_present=true')) 'supervisor passes the scoped DPAPI database credential to php-cgi'
        $exitStartedLog = Join-Path $exitSupervisor.Fixture.AppRoot 'fake-php-cgi.starts.log'
        $exitSecondStart = Wait-Until { (Test-Path -LiteralPath $exitStartedLog -PathType Leaf) -and @(Get-Content -LiteralPath $exitStartedLog | Where-Object { $_.Trim() }).Count -ge 2 } 10
        Assert-True ($exitSecondStart) 'supervisor restarts php-cgi after logging an unexpected exit'
        Assert-True ($exitLog -notmatch [regex]::Escape('fixture-app-password')) 'supervisor log does not expose the scoped database credential'
        Stop-SupervisorFixture $exitSupervisor
    } finally {
        foreach ($extra in $extraProcesses) {
            try { if ($extra -and -not $extra.HasExited) { Stop-Process -Id $extra.Id -Force -ErrorAction SilentlyContinue } } catch { }
        }
        foreach ($created in $createdSupervisors) { Stop-SupervisorFixture $created }
    }

    Write-Host 'Final audit: strict identity-file termination, tracking cleanup, running-state detection and deployment updater requirements:'
    $auditProcesses = New-Object System.Collections.Generic.List[object]
    $auditSupervisors = New-Object System.Collections.Generic.List[object]
    try {
        $auditFixture = New-Fixture 'strict-identity-stop'
        $auditPhpDir = Join-Path $auditFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $auditPhpDir | Out-Null
        $auditPhpExe = Join-Path $auditPhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $auditPhpExe
        $auditPort = Get-FreeTcpPort
        $auditRun = Start-ExternalFakePhpCgi -ExePath $auditPhpExe -Port $auditPort -WorkingDirectory (Join-Path $auditFixture.Root 'strict-run') -Plan @('sleep:40')
        $auditProcesses.Add($auditRun.Process)
        [void](Wait-Until { $null -ne (Get-Process -Id $auditRun.Process.Id -ErrorAction SilentlyContinue) } 5)
        $auditPid = $auditRun.Process.Id
        $auditPidFile = Join-Path $auditFixture.DataRoot 'php-cgi.pid'
        $auditIdentityFile = Join-Path $auditFixture.DataRoot 'php-cgi.identity.json'
        Set-Content -LiteralPath $auditPidFile -Value $auditPid -NoNewline -Encoding Ascii
        Write-GravelProcessIdentityFile -Path $auditIdentityFile -ProcessId $auditPid -ExpectedPath $auditPhpExe -OwnerSid $script:current.Sid
        $auditRecord = Get-GravelProcessIdentityFileData -Path $auditIdentityFile
        Assert-True ($null -ne $auditRecord -and $auditRecord.ProcessId -eq $auditPid -and $auditRecord.ExecutablePath -ieq [System.IO.Path]::GetFullPath($auditPhpExe) -and $auditRecord.StartedAtUtc -ne [datetime]::MinValue) 'process identity file records PID, executable path and start time'
        $auditValidStart = $auditRecord.StartedAtUtc
        Assert-True (-not (Remove-GravelPhpCgiTrackingFilesIfStopped -PidFile $auditPidFile -IdentityFile $auditIdentityFile -ProcessId $auditPid -ExpectedPath $auditPhpExe -StartedAtUtc $auditValidStart -ExpectedOwnerSid $script:current.Sid)) 'tracking cleanup keeps php-cgi PID and identity while the process is alive'
        Assert-True ((Test-Path -LiteralPath $auditPidFile) -and (Test-Path -LiteralPath $auditIdentityFile)) 'live tracking cleanup leaves php-cgi.pid and identity file in place'

        $auditWrongPath = Join-Path $auditFixture.Root 'foreign\php-cgi.exe'
        Write-GravelProcessIdentityFile -Path $auditIdentityFile -ProcessId $auditPid -ExpectedPath $auditWrongPath -OwnerSid $script:current.Sid
        Assert-Throws { Stop-GravelProcessFromIdentityFiles -PidFile $auditPidFile -IdentityFile $auditIdentityFile -ExpectedName 'php-cgi' -Label 'PHP FastCGI' -TimeoutSeconds 2 } 'identity validation failed|executable path mismatch' 'strict stop refuses an identity record with a different executable path'
        Assert-True ((Test-Path -LiteralPath $auditPidFile) -and (Test-Path -LiteralPath $auditIdentityFile) -and $null -ne (Get-Process -Id $auditPid -ErrorAction SilentlyContinue)) 'refused php-cgi stop keeps PID, identity and process'

        Write-GravelProcessIdentityFile -Path $auditIdentityFile -ProcessId $auditPid -ExpectedPath $auditPhpExe -OwnerSid $script:current.Sid
        $tamperedRecord = Get-Content -LiteralPath $auditIdentityFile -Raw | ConvertFrom-Json
        $tamperedRecord.start_time_utc = ([datetime]$tamperedRecord.start_time_utc).AddMinutes(10).ToString('o')
        [System.IO.File]::WriteAllText($auditIdentityFile, (($tamperedRecord | ConvertTo-Json -Depth 4) + [Environment]::NewLine), $utf8)
        Assert-Throws { Stop-GravelProcessFromIdentityFiles -PidFile $auditPidFile -IdentityFile $auditIdentityFile -ExpectedName 'php-cgi' -Label 'PHP FastCGI' -TimeoutSeconds 2 } 'identity validation failed.*start time mismatch' 'strict stop refuses an identity record with a different start time'
        Assert-True ((Test-Path -LiteralPath $auditPidFile) -and (Test-Path -LiteralPath $auditIdentityFile) -and $null -ne (Get-Process -Id $auditPid -ErrorAction SilentlyContinue)) 'start-time mismatch refusal keeps PID, identity and process'

        Remove-Item -LiteralPath $auditIdentityFile -Force
        Assert-Throws { Stop-GravelProcessFromIdentityFiles -PidFile $auditPidFile -IdentityFile $auditIdentityFile -ExpectedName 'php-cgi' -Label 'PHP FastCGI' -TimeoutSeconds 2 } 'identity record.*missing|PID file was kept' 'strict stop refuses when the identity record is missing'
        Assert-True ((Test-Path -LiteralPath $auditPidFile) -and $null -ne (Get-Process -Id $auditPid -ErrorAction SilentlyContinue)) 'missing identity refusal keeps PID and process'

        Write-GravelProcessIdentityFile -Path $auditIdentityFile -ProcessId $auditPid -ExpectedPath $auditPhpExe -OwnerSid $script:current.Sid
        Stop-Process -Id $auditPid -Force -ErrorAction SilentlyContinue
        [void](Wait-Until { $null -eq (Get-Process -Id $auditPid -ErrorAction SilentlyContinue) } 5)
        $cleanupGone = Remove-GravelPhpCgiTrackingFilesIfStopped -PidFile $auditPidFile -IdentityFile $auditIdentityFile -ProcessId $auditPid -ExpectedPath $auditPhpExe -StartedAtUtc $auditValidStart -ExpectedOwnerSid $script:current.Sid
        Assert-True ($cleanupGone -and -not (Test-Path -LiteralPath $auditPidFile) -and -not (Test-Path -LiteralPath $auditIdentityFile)) 'tracking cleanup removes php-cgi PID and identity only after process exit is confirmed'

        $stopPort = Get-FreeTcpPort
        $stopPhpRun = Start-ExternalFakePhpCgi -ExePath $auditPhpExe -Port $stopPort -WorkingDirectory (Join-Path $auditFixture.Root 'strict-stop-run') -Plan @('sleep:40')
        $auditProcesses.Add($stopPhpRun.Process)
        [void](Wait-Until { $null -ne (Get-Process -Id $stopPhpRun.Process.Id -ErrorAction SilentlyContinue) } 5)
        Set-Content -LiteralPath $auditPidFile -Value $stopPhpRun.Process.Id -NoNewline -Encoding Ascii
        Write-GravelProcessIdentityFile -Path $auditIdentityFile -ProcessId $stopPhpRun.Process.Id -ExpectedPath $auditPhpExe -OwnerSid $script:current.Sid
        $strictPhpStopped = Stop-GravelProcessFromIdentityFiles -PidFile $auditPidFile -IdentityFile $auditIdentityFile -ExpectedName 'php-cgi' -ExpectedPath $auditPhpExe -Label 'PHP FastCGI' -TimeoutSeconds 5
        Assert-True ($strictPhpStopped -and -not (Test-Path -LiteralPath $auditPidFile) -and -not (Test-Path -LiteralPath $auditIdentityFile)) 'strict stop removes a validated php-cgi and its PID and identity files'
        [void](Wait-Until { $null -eq (Get-Process -Id $stopPhpRun.Process.Id -ErrorAction SilentlyContinue) } 5)
        Assert-True ($null -eq (Get-Process -Id $stopPhpRun.Process.Id -ErrorAction SilentlyContinue)) 'strict php-cgi stop confirms process termination before removing tracking files'

        $caddyDir = Join-Path $auditFixture.AppRoot 'runtime\caddy'
        New-Item -ItemType Directory -Force -Path $caddyDir, (Join-Path $auditFixture.Root 'caddy-run') | Out-Null
        $caddyExe = Join-Path $caddyDir 'caddy.exe'
        New-FakeRuntimeExecutable -Destination $caddyExe
        $caddyProcess = Start-Process -FilePath $caddyExe -ArgumentList @('sleep', '30') -WorkingDirectory (Join-Path $auditFixture.Root 'caddy-run') -PassThru -WindowStyle Hidden
        $auditProcesses.Add($caddyProcess)
        [void](Wait-Until { $null -ne (Get-Process -Id $caddyProcess.Id -ErrorAction SilentlyContinue) } 5)
        $caddyPidFile = Join-Path $auditFixture.DataRoot 'caddy.pid'
        $caddyIdentityFile = Join-Path $auditFixture.DataRoot 'caddy.identity.json'
        Set-Content -LiteralPath $caddyPidFile -Value $caddyProcess.Id -NoNewline -Encoding Ascii
        Write-GravelProcessIdentityFile -Path $caddyIdentityFile -ProcessId $caddyProcess.Id -ExpectedPath (Join-Path $auditFixture.Root 'foreign\caddy.exe') -OwnerSid $script:current.Sid
        Assert-Throws { Stop-GravelProcessFromIdentityFiles -PidFile $caddyPidFile -IdentityFile $caddyIdentityFile -ExpectedName 'caddy' -Label 'Caddy' -TimeoutSeconds 2 } 'identity validation failed|executable path mismatch' 'strict stop refuses a Caddy identity path mismatch'
        Assert-True ((Test-Path -LiteralPath $caddyPidFile) -and (Test-Path -LiteralPath $caddyIdentityFile) -and $null -ne (Get-Process -Id $caddyProcess.Id -ErrorAction SilentlyContinue)) 'refused Caddy stop keeps PID, identity and process'
        Write-GravelProcessIdentityFile -Path $caddyIdentityFile -ProcessId $caddyProcess.Id -ExpectedPath $caddyExe -OwnerSid $script:current.Sid
        $strictCaddyStopped = Stop-GravelProcessFromIdentityFiles -PidFile $caddyPidFile -IdentityFile $caddyIdentityFile -ExpectedName 'caddy' -ExpectedPath $caddyExe -Label 'Caddy' -TimeoutSeconds 5
        Assert-True ($strictCaddyStopped -and -not (Test-Path -LiteralPath $caddyPidFile) -and -not (Test-Path -LiteralPath $caddyIdentityFile)) 'strict stop removes a validated Caddy process and its PID and identity files'
        [void](Wait-Until { $null -eq (Get-Process -Id $caddyProcess.Id -ErrorAction SilentlyContinue) } 5)
        Assert-True ($null -eq (Get-Process -Id $caddyProcess.Id -ErrorAction SilentlyContinue)) 'strict Caddy stop confirms termination before removing tracking files'

        $stopFailureFixture = New-Fixture 'stop-network-failure'
        $failureCaddyDir = Join-Path $stopFailureFixture.AppRoot 'runtime\caddy'
        New-Item -ItemType Directory -Force -Path $failureCaddyDir, (Join-Path $stopFailureFixture.Root 'caddy-run') | Out-Null
        $failureCaddyExe = Join-Path $failureCaddyDir 'caddy.exe'
        New-FakeRuntimeExecutable -Destination $failureCaddyExe
        $failureCaddyProcess = Start-Process -FilePath $failureCaddyExe -ArgumentList @('sleep', '30') -WorkingDirectory (Join-Path $stopFailureFixture.Root 'caddy-run') -PassThru -WindowStyle Hidden
        $auditProcesses.Add($failureCaddyProcess)
        [void](Wait-Until { $null -ne (Get-Process -Id $failureCaddyProcess.Id -ErrorAction SilentlyContinue) } 5)
        $failureCaddyPid = Join-Path $stopFailureFixture.DataRoot 'caddy.pid'
        $failureCaddyIdentity = Join-Path $stopFailureFixture.DataRoot 'caddy.identity.json'
        Set-Content -LiteralPath $failureCaddyPid -Value $failureCaddyProcess.Id -NoNewline -Encoding Ascii
        Write-GravelProcessIdentityFile -Path $failureCaddyIdentity -ProcessId $failureCaddyProcess.Id -ExpectedPath (Join-Path $stopFailureFixture.Root 'foreign\caddy.exe') -OwnerSid $script:current.Sid
        Assert-Throws { & (Join-Path $winDir 'Stop-GravelNetwork.ps1') -DataRoot $stopFailureFixture.DataRoot } 'could not be stopped safely|identity validation failed' 'Stop-GravelNetwork reports strict identity stop failure safely'
        Assert-True ((Test-Path -LiteralPath $failureCaddyPid) -and (Test-Path -LiteralPath $failureCaddyIdentity) -and (Test-Path -LiteralPath (Join-Path $stopFailureFixture.DataRoot 'php-cgi-supervisor.stop')) -and $null -ne (Get-Process -Id $failureCaddyProcess.Id -ErrorAction SilentlyContinue)) 'failed Stop-GravelNetwork keeps PID, identity, stop marker and process'

        $stopSuccessFixture = New-Fixture 'stop-network-success'
        $successCaddyDir = Join-Path $stopSuccessFixture.AppRoot 'runtime\caddy'
        $successPhpDir = Join-Path $stopSuccessFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $successCaddyDir, $successPhpDir, (Join-Path $stopSuccessFixture.Root 'caddy-run'), (Join-Path $stopSuccessFixture.Root 'php-run') | Out-Null
        $successCaddyExe = Join-Path $successCaddyDir 'caddy.exe'
        $successPhpExe = Join-Path $successPhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $successCaddyExe
        New-FakeRuntimeExecutable -Destination $successPhpExe
        $successCaddyProcess = Start-Process -FilePath $successCaddyExe -ArgumentList @('sleep', '30') -WorkingDirectory (Join-Path $stopSuccessFixture.Root 'caddy-run') -PassThru -WindowStyle Hidden
        $auditProcesses.Add($successCaddyProcess)
        $successPhpProcess = Start-Process -FilePath $successPhpExe -WorkingDirectory (Join-Path $stopSuccessFixture.Root 'php-run') -PassThru -WindowStyle Hidden
        $auditProcesses.Add($successPhpProcess)
        [void](Wait-Until { ($null -ne (Get-Process -Id $successCaddyProcess.Id -ErrorAction SilentlyContinue)) -and ($null -ne (Get-Process -Id $successPhpProcess.Id -ErrorAction SilentlyContinue)) } 5)
        Set-Content -LiteralPath (Join-Path $stopSuccessFixture.DataRoot 'caddy.pid') -Value $successCaddyProcess.Id -NoNewline -Encoding Ascii
        Write-GravelProcessIdentityFile -Path (Join-Path $stopSuccessFixture.DataRoot 'caddy.identity.json') -ProcessId $successCaddyProcess.Id -ExpectedPath $successCaddyExe -OwnerSid $script:current.Sid
        Set-Content -LiteralPath (Join-Path $stopSuccessFixture.DataRoot 'php-cgi.pid') -Value $successPhpProcess.Id -NoNewline -Encoding Ascii
        Write-GravelProcessIdentityFile -Path (Join-Path $stopSuccessFixture.DataRoot 'php-cgi.identity.json') -ProcessId $successPhpProcess.Id -ExpectedPath $successPhpExe -OwnerSid $script:current.Sid
        & (Join-Path $winDir 'Stop-GravelNetwork.ps1') -DataRoot $stopSuccessFixture.DataRoot | Out-Null
        [void](Wait-Until { ($null -eq (Get-Process -Id $successCaddyProcess.Id -ErrorAction SilentlyContinue)) -and ($null -eq (Get-Process -Id $successPhpProcess.Id -ErrorAction SilentlyContinue)) } 5)
        $successTrackingCleared = $true
        foreach ($name in @('caddy.pid', 'caddy.identity.json', 'php-cgi.pid', 'php-cgi.identity.json', 'php-cgi-supervisor.stop')) {
            if (Test-Path -LiteralPath (Join-Path $stopSuccessFixture.DataRoot $name)) { $successTrackingCleared = $false }
        }
        Assert-True ($successTrackingCleared) 'successful Stop-GravelNetwork removes PID, identity and stop marker files'
        Assert-True (($null -eq (Get-Process -Id $successCaddyProcess.Id -ErrorAction SilentlyContinue)) -and ($null -eq (Get-Process -Id $successPhpProcess.Id -ErrorAction SilentlyContinue))) 'successful Stop-GravelNetwork stops validated Caddy and php-cgi processes'

        $detectFixture = New-Fixture 'webstack-detection-files'
        $detectData = $detectFixture.DataRoot
        Assert-True (-not (Test-GravelNetworkWebStackRunning -DataRoot $detectData)) 'empty data root is not reported as a running web stack'
        [System.IO.File]::WriteAllText((Join-Path $detectData 'php-cgi-supervisor.stop'), 'stop', $utf8)
        Assert-True (Test-GravelNetworkWebStackRunning -DataRoot $detectData) 'pending supervisor stop marker counts as a running web stack'
        Remove-Item -LiteralPath (Join-Path $detectData 'php-cgi-supervisor.stop') -Force
        [System.IO.File]::WriteAllText((Join-Path $detectData 'caddy.pid'), '999999', $utf8)
        Assert-True (Test-GravelNetworkWebStackRunning -DataRoot $detectData) 'Caddy PID file counts as a running web stack'
        Remove-Item -LiteralPath (Join-Path $detectData 'caddy.pid') -Force
        [System.IO.File]::WriteAllText((Join-Path $detectData 'php-cgi.identity.json'), '{}', $utf8)
        Assert-True (Test-GravelNetworkWebStackRunning -DataRoot $detectData) 'orphan process identity file counts as a running web stack'
        Remove-Item -LiteralPath (Join-Path $detectData 'php-cgi.identity.json') -Force
        [System.IO.File]::WriteAllText((Join-Path $detectData 'php-cgi-supervisor.pid'), '999999', $utf8)
        Assert-True (Test-GravelNetworkWebStackRunning -DataRoot $detectData) 'supervisor PID file counts as a running web stack'
        Remove-Item -LiteralPath (Join-Path $detectData 'php-cgi-supervisor.pid') -Force
        [System.IO.File]::WriteAllText((Join-Path $detectData 'php-cgi-supervisor.lock'), 'stale', $utf8)
        Assert-True (-not (Test-GravelNetworkWebStackRunning -DataRoot $detectData)) 'stale unlocked supervisor lock file does not report a running stack'
        Remove-Item -LiteralPath (Join-Path $detectData 'php-cgi-supervisor.lock') -Force

        $detectSupervisor = Start-PhpCgiSupervisorFixture 'webstack-detection-supervisor' @('sleep:30') -StartupTimeoutSeconds 5
        $auditSupervisors.Add($detectSupervisor)
        $detectSupervisorData = $detectSupervisor.Fixture.DataRoot
        $detectIdentityPath = Join-Path $detectSupervisorData 'php-cgi.identity.json'
        $detectChildPidPath = Join-Path $detectSupervisorData 'php-cgi.pid'
        $detectTrackingReady = Wait-Until { (Test-Path -LiteralPath $detectIdentityPath) -and (Test-Path -LiteralPath $detectChildPidPath) } 30
        Assert-True $detectTrackingReady 'supervisor writes matching php-cgi PID and identity tracking files'
        $detectChildPid = [int]((Get-Content -LiteralPath $detectChildPidPath -Raw).Trim())
        $detectIdentity = Get-GravelProcessIdentityFileData -Path $detectIdentityPath
        Assert-True ($null -ne $detectIdentity -and $detectIdentity.ProcessId -eq $detectChildPid -and $detectIdentity.ExecutablePath -ieq [System.IO.Path]::GetFullPath($detectSupervisor.PhpCgiPath)) 'supervisor writes a matching php-cgi identity record'
        Assert-True (Test-GravelNetworkWebStackRunning -DataRoot $detectSupervisorData) 'running-state detection reports a supervised web stack'
        Remove-Item -LiteralPath $detectChildPidPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Join-Path $detectSupervisorData 'php-cgi-supervisor.pid') -Force -ErrorAction SilentlyContinue
        Assert-True (Test-GravelNetworkWebStackRunning -DataRoot $detectSupervisorData) 'running-state detection finds a live supervisor without PID files'
        Stop-SupervisorFixture $detectSupervisor
        Assert-True (-not (Test-Path -LiteralPath $detectIdentityPath) -and -not (Test-Path -LiteralPath $detectChildPidPath) -and -not (Test-Path -LiteralPath (Join-Path $detectSupervisorData 'php-cgi-supervisor.stop'))) 'clean supervisor stop removes php-cgi identity, PID and stop marker files'

        $backupSource = [System.IO.File]::ReadAllText((Join-Path $winDir 'Backup-GravelNetwork.ps1'))
        $restoreSource = [System.IO.File]::ReadAllText((Join-Path $winDir 'Restore-GravelNetwork.ps1'))
        Assert-True ($backupSource -match 'Test-GravelNetworkWebStackRunning\s+-DataRoot\s+\$DataRoot') 'backup running-state detection includes supervisor and guardian state'
        Assert-True ($restoreSource -match 'Test-GravelNetworkWebStackRunning\s+-DataRoot\s+\$DataRoot') 'restore running-state detection includes supervisor and guardian state'
    } finally {
        foreach ($extra in $auditProcesses) {
            try { if ($extra -and -not $extra.HasExited) { Stop-Process -Id $extra.Id -Force -ErrorAction SilentlyContinue } } catch { }
        }
        foreach ($created in $auditSupervisors) { Stop-SupervisorFixture $created }
    }

    Write-Host 'Final reliability corrections: narrowed supervisor discovery, strict shutdown identity, guardian detection and child termination failures:'
    $reliabilityProcesses = New-Object System.Collections.Generic.List[object]
    $reliabilitySupervisors = New-Object System.Collections.Generic.List[object]
    $reliabilityWrappers = New-Object System.Collections.Generic.List[object]
    try {
        $discoveryFixture = New-Fixture 'reliability-discovery-matching'
        $discoveryData = $discoveryFixture.DataRoot
        $goodSupervisorCommand = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' + $supervisorScript + '" -AppRoot "' + $discoveryFixture.AppRoot + '" -DataRoot "' + $discoveryData + '" -FastCgiPort 9000 -Guardian'
        Assert-True (Test-GravelSupervisorCommandLine -CommandLine $goodSupervisorCommand -DataRoot $discoveryData) 'supervisor command line matching accepts the exact script path and DataRoot'
        $spaceScriptPath = Join-Path $script:tmp 'path with spaces\Watch-GravelPhpCgi.ps1'
        $spaceDataRoot = Join-Path $script:tmp 'data with spaces'
        $spaceCommand = 'powershell.exe -NoProfile -File "' + $spaceScriptPath + '" -DataRoot "' + $spaceDataRoot + '"'
        Assert-True (Test-GravelSupervisorCommandLine -CommandLine $spaceCommand -DataRoot $spaceDataRoot -ScriptPath $spaceScriptPath) 'supervisor command line matching accepts quoted script and DataRoot paths with spaces'
        $mentionedNotInvoked = 'powershell.exe -NoProfile -Command "Write-Output Watch-GravelPhpCgi.ps1 -DataRoot ' + $discoveryData + '"'
        Assert-True (-not (Test-GravelSupervisorCommandLine -CommandLine $mentionedNotInvoked -DataRoot $discoveryData)) 'supervisor command line matching rejects a PowerShell command that only mentions the script and DataRoot'
        $fileInsideCommand = 'powershell.exe -NoProfile -Command "Write-Output -File ' + $supervisorScript + ' -DataRoot ' + $discoveryData + '"'
        Assert-True (-not (Test-GravelSupervisorCommandLine -CommandLine $fileInsideCommand -DataRoot $discoveryData)) 'supervisor command line matching rejects -File text inside a -Command string'
        $commandBeforeFile = 'powershell.exe -NoProfile -Command Write-Output -File "' + $supervisorScript + '" -DataRoot "' + $discoveryData + '"'
        Assert-True (-not (Test-GravelSupervisorCommandLine -CommandLine $commandBeforeFile -DataRoot $discoveryData)) 'supervisor command line matching rejects -File after -Command even without quotes'
        $wrongScriptPathCommand = 'powershell.exe -NoProfile -File "' + (Join-Path $script:tmp 'other\Watch-GravelPhpCgi.ps1') + '" -DataRoot "' + $discoveryData + '"'
        Assert-True (-not (Test-GravelSupervisorCommandLine -CommandLine $wrongScriptPathCommand -DataRoot $discoveryData)) 'supervisor command line matching rejects a different script path'
        $wrongDataRootCommand = 'powershell.exe -NoProfile -File "' + $supervisorScript + '" -DataRoot "' + (Join-Path $discoveryData 'other') + '"'
        Assert-True (-not (Test-GravelSupervisorCommandLine -CommandLine $wrongDataRootCommand -DataRoot $discoveryData)) 'supervisor command line matching rejects a different DataRoot value'
        $relativeScriptCommand = 'powershell.exe -NoProfile -File deployment\windows\Watch-GravelPhpCgi.ps1 -DataRoot "' + $discoveryData + '"'
        Assert-True (-not (Test-GravelSupervisorCommandLine -CommandLine $relativeScriptCommand -DataRoot $discoveryData)) 'supervisor command line matching rejects a relative script path'
        $suffixScriptCommand = 'powershell.exe -NoProfile -File "' + $supervisorScript + '.bak" -DataRoot "' + $discoveryData + '"'
        Assert-True (-not (Test-GravelSupervisorCommandLine -CommandLine $suffixScriptCommand -DataRoot $discoveryData)) 'supervisor command line matching rejects a script name with an extra suffix'

        $unrelatedWorkScript = Join-Path $script:tmp 'unrelated-work.ps1'
        [System.IO.File]::WriteAllText($unrelatedWorkScript, 'Start-Sleep -Seconds 30' + [Environment]::NewLine, $utf8)
        $unrelatedWorkProcess = Start-Process -FilePath $psExe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $unrelatedWorkScript, '-Note', 'Watch-GravelPhpCgi.ps1', '-DataRoot', $discoveryData) -PassThru -WindowStyle Hidden
        $reliabilityProcesses.Add($unrelatedWorkProcess)
        [void](Wait-Until { $null -ne (Get-Process -Id $unrelatedWorkProcess.Id -ErrorAction SilentlyContinue) } 5)
        Start-Sleep -Milliseconds 500
        $discoveredIds = @(Get-GravelPhpCgiSupervisorProcessIds -DataRoot $discoveryData)
        Assert-True ($discoveredIds -notcontains $unrelatedWorkProcess.Id) 'supervisor discovery ignores an unrelated PowerShell process that only mentions the script name and DataRoot'
        Assert-True (Stop-GravelPhpCgiSupervisor -DataRoot $discoveryData -TimeoutSeconds 2) 'supervisor stop helper confirms no supervisor when only an unrelated PowerShell process mentions the script'
        Assert-True ($null -ne (Get-Process -Id $unrelatedWorkProcess.Id -ErrorAction SilentlyContinue)) 'supervisor stop helper does not terminate an unrelated PowerShell process'

        $staleFixture = New-Fixture 'reliability-stop-stale-pid'
        $stalePhpDir = Join-Path $staleFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $stalePhpDir, (Join-Path $staleFixture.Root 'run') | Out-Null
        $stalePhpExe = Join-Path $stalePhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $stalePhpExe
        $staleProcess = Start-Process -FilePath $stalePhpExe -WorkingDirectory (Join-Path $staleFixture.Root 'run') -PassThru -WindowStyle Hidden
        $reliabilityProcesses.Add($staleProcess)
        [void](Wait-Until { $null -ne (Get-Process -Id $staleProcess.Id -ErrorAction SilentlyContinue) } 5)
        $stalePidFile = Join-Path $staleFixture.DataRoot 'php-cgi.pid'
        $staleIdentityFile = Join-Path $staleFixture.DataRoot 'php-cgi.identity.json'
        Set-Content -LiteralPath $stalePidFile -Value $staleProcess.Id -NoNewline -Encoding Ascii
        Write-GravelProcessIdentityFile -Path $staleIdentityFile -ProcessId $staleProcess.Id -ExpectedPath $stalePhpExe -OwnerSid $script:current.Sid
        Stop-Process -Id $staleProcess.Id -Force -ErrorAction SilentlyContinue
        [void](Wait-Until { $null -eq (Get-Process -Id $staleProcess.Id -ErrorAction SilentlyContinue) } 5)
        & $stopScript -DataRoot $staleFixture.DataRoot | Out-Null
        Assert-True (-not (Test-Path -LiteralPath $stalePidFile) -and -not (Test-Path -LiteralPath $staleIdentityFile) -and -not (Test-Path -LiteralPath (Join-Path $staleFixture.DataRoot 'php-cgi-supervisor.stop'))) 'Stop-GravelNetwork removes stale php-cgi tracking files after the process is positively gone'

        $reuseFixture = New-Fixture 'reliability-stop-pid-reuse'
        $reusePhpDir = Join-Path $reuseFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $reusePhpDir, (Join-Path $reuseFixture.Root 'run') | Out-Null
        $reusePhpExe = Join-Path $reusePhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $reusePhpExe
        $reuseProcess = Start-Process -FilePath $reusePhpExe -WorkingDirectory (Join-Path $reuseFixture.Root 'run') -PassThru -WindowStyle Hidden
        $reliabilityProcesses.Add($reuseProcess)
        [void](Wait-Until { $null -ne (Get-Process -Id $reuseProcess.Id -ErrorAction SilentlyContinue) } 5)
        $reusePidFile = Join-Path $reuseFixture.DataRoot 'php-cgi.pid'
        $reuseIdentityFile = Join-Path $reuseFixture.DataRoot 'php-cgi.identity.json'
        Set-Content -LiteralPath $reusePidFile -Value $reuseProcess.Id -NoNewline -Encoding Ascii
        Write-GravelProcessIdentityFile -Path $reuseIdentityFile -ProcessId $reuseProcess.Id -ExpectedPath $reusePhpExe -OwnerSid $script:current.Sid
        $reuseRecord = Get-Content -LiteralPath $reuseIdentityFile -Raw | ConvertFrom-Json
        $reuseRecord.start_time_utc = ([datetime]$reuseRecord.start_time_utc).AddMinutes(10).ToString('o')
        [System.IO.File]::WriteAllText($reuseIdentityFile, (($reuseRecord | ConvertTo-Json -Depth 4) + [Environment]::NewLine), $utf8)
        Assert-Throws { & $stopScript -DataRoot $reuseFixture.DataRoot } 'identity validation failed.*start time mismatch' 'Stop-GravelNetwork refuses a reused PID with a different start time'
        Assert-True ((Test-Path -LiteralPath $reusePidFile) -and (Test-Path -LiteralPath $reuseIdentityFile) -and (Test-Path -LiteralPath (Join-Path $reuseFixture.DataRoot 'php-cgi-supervisor.stop')) -and $null -ne (Get-Process -Id $reuseProcess.Id -ErrorAction SilentlyContinue)) 'reused PID refusal keeps tracking files and the process'
        try { Stop-Process -Id $reuseProcess.Id -Force -ErrorAction SilentlyContinue } catch { }
        [void](Wait-Until { $null -eq (Get-Process -Id $reuseProcess.Id -ErrorAction SilentlyContinue) } 5)

        $foreignFixture = New-Fixture 'reliability-stop-foreign-executable'
        $foreignPhpDir = Join-Path $foreignFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $foreignPhpDir, (Join-Path $foreignFixture.Root 'run') | Out-Null
        $foreignPhpExe = Join-Path $foreignPhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $foreignPhpExe
        $foreignProcess = Start-Process -FilePath $foreignPhpExe -WorkingDirectory (Join-Path $foreignFixture.Root 'run') -PassThru -WindowStyle Hidden
        $reliabilityProcesses.Add($foreignProcess)
        [void](Wait-Until { $null -ne (Get-Process -Id $foreignProcess.Id -ErrorAction SilentlyContinue) } 5)
        $foreignPidFile = Join-Path $foreignFixture.DataRoot 'php-cgi.pid'
        $foreignIdentityFile = Join-Path $foreignFixture.DataRoot 'php-cgi.identity.json'
        Set-Content -LiteralPath $foreignPidFile -Value $foreignProcess.Id -NoNewline -Encoding Ascii
        Write-GravelProcessIdentityFile -Path $foreignIdentityFile -ProcessId $foreignProcess.Id -ExpectedPath (Join-Path $foreignFixture.Root 'foreign\php-cgi.exe') -OwnerSid $script:current.Sid
        Assert-Throws { & $stopScript -DataRoot $foreignFixture.DataRoot } 'identity validation failed.*executable path mismatch' 'Stop-GravelNetwork refuses a foreign executable path'
        Assert-True ((Test-Path -LiteralPath $foreignPidFile) -and (Test-Path -LiteralPath $foreignIdentityFile) -and (Test-Path -LiteralPath (Join-Path $foreignFixture.DataRoot 'php-cgi-supervisor.stop')) -and $null -ne (Get-Process -Id $foreignProcess.Id -ErrorAction SilentlyContinue)) 'foreign executable refusal keeps tracking files and the process'
        try { Stop-Process -Id $foreignProcess.Id -Force -ErrorAction SilentlyContinue } catch { }
        [void](Wait-Until { $null -eq (Get-Process -Id $foreignProcess.Id -ErrorAction SilentlyContinue) } 5)

        $missingIdentityFixture = New-Fixture 'reliability-stop-missing-identity'
        $missingIdentityPhpDir = Join-Path $missingIdentityFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $missingIdentityPhpDir, (Join-Path $missingIdentityFixture.Root 'run') | Out-Null
        $missingIdentityPhpExe = Join-Path $missingIdentityPhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $missingIdentityPhpExe
        $missingIdentityProcess = Start-Process -FilePath $missingIdentityPhpExe -WorkingDirectory (Join-Path $missingIdentityFixture.Root 'run') -PassThru -WindowStyle Hidden
        $reliabilityProcesses.Add($missingIdentityProcess)
        [void](Wait-Until { $null -ne (Get-Process -Id $missingIdentityProcess.Id -ErrorAction SilentlyContinue) } 5)
        $missingIdentityPidFile = Join-Path $missingIdentityFixture.DataRoot 'php-cgi.pid'
        Set-Content -LiteralPath $missingIdentityPidFile -Value $missingIdentityProcess.Id -NoNewline -Encoding Ascii
        Assert-Throws { & $stopScript -DataRoot $missingIdentityFixture.DataRoot } 'identity record.*missing|PID file was kept' 'Stop-GravelNetwork refuses to stop when the identity record is unavailable'
        Assert-True ((Test-Path -LiteralPath $missingIdentityPidFile) -and (Test-Path -LiteralPath (Join-Path $missingIdentityFixture.DataRoot 'php-cgi-supervisor.stop')) -and $null -ne (Get-Process -Id $missingIdentityProcess.Id -ErrorAction SilentlyContinue)) 'unavailable identity refusal keeps the PID file, stop marker and process'
        try { Stop-Process -Id $missingIdentityProcess.Id -Force -ErrorAction SilentlyContinue } catch { }
        [void](Wait-Until { $null -eq (Get-Process -Id $missingIdentityProcess.Id -ErrorAction SilentlyContinue) } 5)

        $ownerFixture = New-Fixture 'reliability-stop-owner-mismatch'
        $ownerPhpDir = Join-Path $ownerFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $ownerPhpDir, (Join-Path $ownerFixture.Root 'run') | Out-Null
        $ownerPhpExe = Join-Path $ownerPhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $ownerPhpExe
        $ownerProcess = Start-Process -FilePath $ownerPhpExe -WorkingDirectory (Join-Path $ownerFixture.Root 'run') -PassThru -WindowStyle Hidden
        $reliabilityProcesses.Add($ownerProcess)
        [void](Wait-Until { $null -ne (Get-Process -Id $ownerProcess.Id -ErrorAction SilentlyContinue) } 5)
        $ownerPidFile = Join-Path $ownerFixture.DataRoot 'php-cgi.pid'
        $ownerIdentityFile = Join-Path $ownerFixture.DataRoot 'php-cgi.identity.json'
        Set-Content -LiteralPath $ownerPidFile -Value $ownerProcess.Id -NoNewline -Encoding Ascii
        Write-GravelProcessIdentityFile -Path $ownerIdentityFile -ProcessId $ownerProcess.Id -ExpectedPath $ownerPhpExe -OwnerSid $script:current.Sid
        $ownerRecord = Get-Content -LiteralPath $ownerIdentityFile -Raw | ConvertFrom-Json
        $ownerRecord.owner_sid = 'S-1-5-32-544'
        [System.IO.File]::WriteAllText($ownerIdentityFile, (($ownerRecord | ConvertTo-Json -Depth 4) + [Environment]::NewLine), $utf8)
        Assert-Throws { & $stopScript -DataRoot $ownerFixture.DataRoot } 'identity validation failed.*owner mismatch' 'Stop-GravelNetwork verifies the recorded owner SID when available'
        Assert-True ((Test-Path -LiteralPath $ownerPidFile) -and (Test-Path -LiteralPath $ownerIdentityFile) -and $null -ne (Get-Process -Id $ownerProcess.Id -ErrorAction SilentlyContinue)) 'owner mismatch refusal keeps tracking files and the process'
        try { Stop-Process -Id $ownerProcess.Id -Force -ErrorAction SilentlyContinue } catch { }
        [void](Wait-Until { $null -eq (Get-Process -Id $ownerProcess.Id -ErrorAction SilentlyContinue) } 5)

        $lookupFixture = New-Fixture 'reliability-lookup-unavailable'
        $lookupPhpDir = Join-Path $lookupFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $lookupPhpDir, (Join-Path $lookupFixture.Root 'run') | Out-Null
        $lookupPhpExe = Join-Path $lookupPhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $lookupPhpExe
        $lookupProcess = Start-Process -FilePath $lookupPhpExe -WorkingDirectory (Join-Path $lookupFixture.Root 'run') -PassThru -WindowStyle Hidden
        $reliabilityProcesses.Add($lookupProcess)
        [void](Wait-Until { $null -ne (Get-Process -Id $lookupProcess.Id -ErrorAction SilentlyContinue) } 5)
        $lookupPidFile = Join-Path $lookupFixture.DataRoot 'php-cgi.pid'
        $lookupIdentityFile = Join-Path $lookupFixture.DataRoot 'php-cgi.identity.json'
        Set-Content -LiteralPath $lookupPidFile -Value $lookupProcess.Id -NoNewline -Encoding Ascii
        Write-GravelProcessIdentityFile -Path $lookupIdentityFile -ProcessId $lookupProcess.Id -ExpectedPath $lookupPhpExe -OwnerSid $script:current.Sid
        $lookupStartedAt = (Get-GravelProcessIdentityFileData -Path $lookupIdentityFile).StartedAtUtc
        $realExecutablePathFunction = (Get-Command Get-GravelProcessExecutablePath -CommandType Function).ScriptBlock
        Set-Item -Path Function:Get-GravelProcessExecutablePath -Value { param([Parameter(Mandatory = $true)][int]$ProcessId) return $null }
        try {
            $unavailableIdentity = Get-GravelPhpCgiProcessIdentity -ProcessId $lookupProcess.Id -ExpectedPath $lookupPhpExe -ExpectedStartedAtUtc $lookupStartedAt -ExpectedOwnerSid $script:current.Sid
            Assert-True (-not $unavailableIdentity.Valid -and $unavailableIdentity.Reason -eq 'executable path unavailable' -and -not $unavailableIdentity.ConfirmedGone) 'unavailable executable path identity is not treated as a confirmed process exit'
            $cleanupUnavailable = Remove-GravelPhpCgiTrackingFilesIfStopped -PidFile $lookupPidFile -IdentityFile $lookupIdentityFile -ProcessId $lookupProcess.Id -ExpectedPath $lookupPhpExe -StartedAtUtc $lookupStartedAt -ExpectedOwnerSid $script:current.Sid
            Assert-True (-not $cleanupUnavailable -and (Test-Path -LiteralPath $lookupPidFile) -and (Test-Path -LiteralPath $lookupIdentityFile)) 'tracking cleanup keeps PID and identity files when identity lookup is unavailable'
            Assert-Throws { Stop-GravelProcessFromIdentityFiles -PidFile $lookupPidFile -IdentityFile $lookupIdentityFile -ExpectedName 'php-cgi' -ExpectedPath $lookupPhpExe -Label 'PHP FastCGI' -TimeoutSeconds 2 } 'identity validation failed.*executable path unavailable' 'strict stop refuses termination when executable path identity is unavailable'
            Assert-True ((Test-Path -LiteralPath $lookupPidFile) -and (Test-Path -LiteralPath $lookupIdentityFile) -and $null -ne (Get-Process -Id $lookupProcess.Id -ErrorAction SilentlyContinue)) 'unavailable identity lookup keeps tracking files and the process'
        } finally {
            Set-Item -Path Function:Get-GravelProcessExecutablePath -Value $realExecutablePathFunction
        }
        $lookupStopped = Stop-GravelProcessFromIdentityFiles -PidFile $lookupPidFile -IdentityFile $lookupIdentityFile -ExpectedName 'php-cgi' -ExpectedPath $lookupPhpExe -Label 'PHP FastCGI' -TimeoutSeconds 5
        Assert-True ($lookupStopped -and -not (Test-Path -LiteralPath $lookupPidFile) -and -not (Test-Path -LiteralPath $lookupIdentityFile)) 'strict stop recovers and removes tracking files after identity lookup is available again'

        $detectionGuardian = Start-PhpCgiSupervisorFixture 'reliability-guardian-detection' @('sleep:30') -Guardian -GuardianRestartDelaySeconds 2 -MaxRestartDelaySeconds 8 -StartupTimeoutSeconds 5 -ListenerFailureSeconds 1
        $reliabilitySupervisors.Add($detectionGuardian)
        $guardianDetectionLog = Wait-SupervisorLog -Path $detectionGuardian.Log -Pattern 'Crash guardian started[\s\S]*Started supervisor process PID \d+\.[\s\S]*php-cgi PID \d+ is listening on 127\.0\.0\.1:' -TimeoutSeconds 30 -Process $detectionGuardian.Process
        $guardianSupervisorPids = @([regex]::Matches($guardianDetectionLog, 'Started supervisor process PID (\d+)\.') | ForEach-Object { [int]$_.Groups[1].Value })
        Assert-True ($guardianSupervisorPids.Count -ge 1) 'guardian detection fixture reports its supervisor PID'
        $guardianSupervisorPid = $guardianSupervisorPids[$guardianSupervisorPids.Count - 1]
        $guardianDiscoveredIds = @(Get-GravelPhpCgiSupervisorProcessIds -DataRoot $detectionGuardian.Fixture.DataRoot)
        Assert-True ($guardianDiscoveredIds -contains $detectionGuardian.Process.Id -and $guardianDiscoveredIds -contains $guardianSupervisorPid) 'supervisor discovery includes both the guardian and supervisor processes'
        Assert-True (Test-GravelNetworkWebStackRunning -DataRoot $detectionGuardian.Fixture.DataRoot) 'running-state detection reports a guardian and supervised web stack'
        $processOnlyFixture = New-Fixture 'reliability-detection-process-only'
        $realSupervisorIdsFunction = (Get-Command Get-GravelPhpCgiSupervisorProcessIds -CommandType Function).ScriptBlock
        Set-Item -Path Function:Get-GravelPhpCgiSupervisorProcessIds -Value { param([Parameter(Mandatory = $true)][string]$DataRoot, [string]$ScriptPath = '') return @(4242) }
        try {
            Assert-True (Test-GravelNetworkWebStackRunning -DataRoot $processOnlyFixture.DataRoot) 'running-state detection reports live guardian or supervisor processes without tracking files'
        } finally {
            Set-Item -Path Function:Get-GravelPhpCgiSupervisorProcessIds -Value $realSupervisorIdsFunction
        }
        Stop-SupervisorFixture $detectionGuardian

        $watchStopFailMarker = Join-Path $script:tmp 'reliability-stop-fail.marker'
        [System.IO.File]::WriteAllText($watchStopFailMarker, 'fail', $utf8)
        $listenerFailureWrapper = Start-WrappedPhpCgiSupervisor -Name 'reliability-listener-stop-failure' -Plan @('nolisten:30', 'sleep:30') -StopFailMarker $watchStopFailMarker
        $reliabilityWrappers.Add($listenerFailureWrapper)
        $listenerFailureLog = Wait-SupervisorLog -Path $listenerFailureWrapper.Log -Pattern 'Could not stop unhealthy php-cgi PID \d+\. Kept its PID file and identity record; retrying after the listener failure interval\.' -TimeoutSeconds 40 -Process $listenerFailureWrapper.Process
        Assert-True ($listenerFailureLog -match 'Could not stop unhealthy php-cgi PID \d+\. Kept its PID file and identity record; retrying after the listener failure interval\.') 'supervisor reports a failed unhealthy-child termination and keeps tracking files'
        $listenerStartPids = @([regex]::Matches($listenerFailureLog, 'Started php-cgi PID (\d+)\.') | ForEach-Object { [int]$_.Groups[1].Value })
        Assert-True ($listenerStartPids.Count -ge 1) ('failed termination fixture started a php-cgi child (log: ' + ($listenerFailureLog -replace "`r?`n", ' | ') + ')')
        $firstListenerPid = $listenerStartPids[$listenerStartPids.Count - 1]
        $listenerPidFile = Join-Path $listenerFailureWrapper.Fixture.DataRoot 'php-cgi.pid'
        $listenerIdentityFile = Join-Path $listenerFailureWrapper.Fixture.DataRoot 'php-cgi.identity.json'
        Assert-True ((Test-Path -LiteralPath $listenerPidFile) -and (Test-Path -LiteralPath $listenerIdentityFile) -and ((Get-Content -LiteralPath $listenerPidFile -Raw).Trim() -eq [string]$firstListenerPid) -and $null -ne (Get-Process -Id $firstListenerPid -ErrorAction SilentlyContinue)) 'failed unhealthy-child termination keeps the PID file, identity record and live process'
        Remove-Item -LiteralPath $watchStopFailMarker -Force -ErrorAction SilentlyContinue
        $listenerRecovered = Wait-Until {
            $text = Get-SupervisorLogText $listenerFailureWrapper.Log
            $starts = @([regex]::Matches($text, 'Started php-cgi PID (\d+)\.') | ForEach-Object { [int]$_.Groups[1].Value })
            return ($text -match 'is listening on 127\.0\.0\.1:' -and $starts.Count -ge 2 -and $starts[$starts.Count - 1] -ne $firstListenerPid)
        } 30
        Assert-True $listenerRecovered 'supervisor recovers after termination becomes available and starts a replacement php-cgi'
        $listenerRecoveredLog = Get-SupervisorLogText $listenerFailureWrapper.Log
        $recoveredPids = @([regex]::Matches($listenerRecoveredLog, 'Started php-cgi PID (\d+)\.') | ForEach-Object { [int]$_.Groups[1].Value })
        $secondListenerPid = $recoveredPids[$recoveredPids.Count - 1]
        [void](Wait-Until { $null -eq (Get-Process -Id $firstListenerPid -ErrorAction SilentlyContinue) } 5)
        Assert-True ($null -eq (Get-Process -Id $firstListenerPid -ErrorAction SilentlyContinue)) 'recovered supervisor terminates the old unhealthy child after termination succeeds'
        $listenerRecoveredIdentity = Get-GravelProcessIdentityFileData -Path $listenerIdentityFile
        Assert-True (((Get-Content -LiteralPath $listenerPidFile -Raw).Trim() -eq [string]$secondListenerPid) -and $null -ne $listenerRecoveredIdentity -and $listenerRecoveredIdentity.ProcessId -eq $secondListenerPid) 'recovered supervisor updates php-cgi PID and identity tracking to the replacement child'
        Assert-True (Get-GravelListenerReadiness -Port $listenerFailureWrapper.Port -ExpectedProcessId $secondListenerPid).Ready 'recovered php-cgi owns the loopback FastCGI listener'

        $cleanStopFailMarker = Join-Path $script:tmp 'reliability-clean-stop-fail.marker'
        [System.IO.File]::WriteAllText($cleanStopFailMarker, 'fail', $utf8)
        $cleanWrapper = Start-WrappedPhpCgiSupervisor -Name 'reliability-clean-shutdown-failure' -Plan @('sleep:30') -StopFailMarker $cleanStopFailMarker
        $reliabilityWrappers.Add($cleanWrapper)
        [void](Wait-SupervisorLog -Path $cleanWrapper.Log -Pattern 'is listening on 127\.0\.0\.1:' -TimeoutSeconds 30 -Process $cleanWrapper.Process)
        $cleanPidFile = Join-Path $cleanWrapper.Fixture.DataRoot 'php-cgi.pid'
        $cleanIdentityFile = Join-Path $cleanWrapper.Fixture.DataRoot 'php-cgi.identity.json'
        $cleanChildPid = [int]((Get-Content -LiteralPath $cleanPidFile -Raw).Trim())
        [System.IO.File]::WriteAllText((Join-Path $cleanWrapper.Fixture.DataRoot 'php-cgi-supervisor.stop'), 'stop', $utf8)
        [void](Wait-Until { $cleanWrapper.Process.HasExited } 30)
        Assert-True ($cleanWrapper.Process.HasExited) 'supervisor exits cleanly after a failed child termination on shutdown'
        $cleanFailureLog = Get-SupervisorLogText $cleanWrapper.Log
        Assert-True ($cleanFailureLog -match ('Could not confirm termination of php-cgi PID ' + $cleanChildPid + '\. Kept its PID file, identity record, and stop marker\.')) 'clean shutdown reports failed child termination and keeps tracking files'
        Assert-True ((Test-Path -LiteralPath $cleanPidFile) -and (Test-Path -LiteralPath $cleanIdentityFile) -and (Test-Path -LiteralPath (Join-Path $cleanWrapper.Fixture.DataRoot 'php-cgi-supervisor.stop')) -and $null -ne (Get-Process -Id $cleanChildPid -ErrorAction SilentlyContinue)) 'clean shutdown failure keeps PID, identity, stop marker and live php-cgi'
        Remove-Item -LiteralPath $cleanStopFailMarker -Force -ErrorAction SilentlyContinue
        & $stopScript -DataRoot $cleanWrapper.Fixture.DataRoot | Out-Null
        [void](Wait-Until { $null -eq (Get-Process -Id $cleanChildPid -ErrorAction SilentlyContinue) } 8)
        Assert-True ($null -eq (Get-Process -Id $cleanChildPid -ErrorAction SilentlyContinue)) 'Stop-GravelNetwork recovers and stops the child preserved by failed clean shutdown'
        Assert-True (-not (Test-Path -LiteralPath $cleanPidFile) -and -not (Test-Path -LiteralPath $cleanIdentityFile) -and -not (Test-Path -LiteralPath (Join-Path $cleanWrapper.Fixture.DataRoot 'php-cgi-supervisor.stop'))) 'recovery removes PID, identity and stop marker files after confirmed termination'

        $fatalStopMarker = Join-Path $script:tmp 'reliability-fatal-stop-fail.marker'
        $fatalAfterChildMarker = Join-Path $script:tmp 'reliability-fatal-after-child.marker'
        $fatalTriggeredMarker = Join-Path $script:tmp 'reliability-fatal-triggered.marker'
        [System.IO.File]::WriteAllText($fatalStopMarker, 'fail', $utf8)
        [System.IO.File]::WriteAllText($fatalAfterChildMarker, 'fail', $utf8)
        $fatalWrapper = Start-WrappedPhpCgiSupervisor -Name 'reliability-fatal-cleanup-failure' -Plan @('sleep:30') -StopFailMarker $fatalStopMarker -FatalAfterChildMarker $fatalAfterChildMarker -FatalTriggeredMarker $fatalTriggeredMarker
        $reliabilityWrappers.Add($fatalWrapper)
        [void](Wait-Until { $fatalWrapper.Process.HasExited } 30)
        Assert-True ($fatalWrapper.Process.HasExited -and (Test-Path -LiteralPath $fatalTriggeredMarker)) 'fatal supervisor failure fixture runs after starting its php-cgi child'
        $fatalLog = Get-SupervisorLogText $fatalWrapper.Log
        $fatalPidFile = Join-Path $fatalWrapper.Fixture.DataRoot 'php-cgi.pid'
        $fatalIdentityFile = Join-Path $fatalWrapper.Fixture.DataRoot 'php-cgi.identity.json'
        $fatalChildPid = [int]((Get-Content -LiteralPath $fatalPidFile -Raw).Trim())
        Assert-True ($fatalLog -match 'Supervisor failed: Simulated fatal supervisor failure\.' -and $fatalLog -match ('Could not confirm termination of php-cgi PID ' + $fatalChildPid + ' after supervisor failure\. Kept its PID file, identity record, and stop marker\.')) 'fatal cleanup reports failed child termination and preserves the stop marker'
        Assert-True ((Test-Path -LiteralPath $fatalPidFile) -and (Test-Path -LiteralPath $fatalIdentityFile) -and (Test-Path -LiteralPath (Join-Path $fatalWrapper.Fixture.DataRoot 'php-cgi-supervisor.stop')) -and $null -ne (Get-Process -Id $fatalChildPid -ErrorAction SilentlyContinue)) 'fatal cleanup failure keeps PID, identity, stop marker and live php-cgi'
        Remove-Item -LiteralPath $fatalStopMarker -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $fatalAfterChildMarker -Force -ErrorAction SilentlyContinue
        & $stopScript -DataRoot $fatalWrapper.Fixture.DataRoot | Out-Null
        [void](Wait-Until { $null -eq (Get-Process -Id $fatalChildPid -ErrorAction SilentlyContinue) } 8)
        Assert-True ($null -eq (Get-Process -Id $fatalChildPid -ErrorAction SilentlyContinue)) 'Stop-GravelNetwork recovers and stops the child preserved by fatal cleanup failure'
        Assert-True (-not (Test-Path -LiteralPath $fatalPidFile) -and -not (Test-Path -LiteralPath $fatalIdentityFile) -and -not (Test-Path -LiteralPath (Join-Path $fatalWrapper.Fixture.DataRoot 'php-cgi-supervisor.stop'))) 'fatal failure recovery removes PID, identity and stop marker files after confirmed termination'

        $identityMonitorMarker = Join-Path $script:tmp 'reliability-identity-monitor.pid'
        $identityMonitorWrapper = Start-WrappedPhpCgiSupervisor -Name 'reliability-identity-monitor' -Plan @('sleep:30') -IdentityUnavailablePidFile $identityMonitorMarker
        $reliabilityWrappers.Add($identityMonitorWrapper)
        [void](Wait-SupervisorLog -Path $identityMonitorWrapper.Log -Pattern 'is listening on 127\.0\.0\.1:' -TimeoutSeconds 30 -Process $identityMonitorWrapper.Process)
        $identityMonitorPidFile = Join-Path $identityMonitorWrapper.Fixture.DataRoot 'php-cgi.pid'
        $identityMonitorIdentityFile = Join-Path $identityMonitorWrapper.Fixture.DataRoot 'php-cgi.identity.json'
        $identityMonitorPid = [int]((Get-Content -LiteralPath $identityMonitorPidFile -Raw).Trim())
        $identityMonitorIdentityBefore = [System.IO.File]::ReadAllText($identityMonitorIdentityFile)
        [System.IO.File]::WriteAllText($identityMonitorMarker, [string]$identityMonitorPid, $utf8)
        [void](Wait-SupervisorLog -Path $identityMonitorWrapper.Log -Pattern ('Could not verify php-cgi PID ' + $identityMonitorPid + ' identity \(executable path unavailable\)\. Keeping the current child and its tracking files; no replacement php-cgi will be started\.') -TimeoutSeconds 30 -Process $identityMonitorWrapper.Process)
        Start-Sleep -Seconds 3
        $identityMonitorLog = Get-SupervisorLogText $identityMonitorWrapper.Log
        Assert-True ($identityMonitorLog -match ('Could not verify php-cgi PID ' + $identityMonitorPid + ' identity \(executable path unavailable\)\.')) 'supervisor logs an unavailable identity lookup during monitoring'
        $identityMonitorStarts = @([regex]::Matches($identityMonitorLog, 'Started php-cgi PID (\d+)\.') | ForEach-Object { [int]$_.Groups[1].Value })
        Assert-True ($identityMonitorStarts.Count -eq 1 -and $identityMonitorStarts[0] -eq $identityMonitorPid) 'supervisor does not launch a replacement php-cgi while identity lookup is unavailable'
        Assert-True (((Get-Content -LiteralPath $identityMonitorPidFile -Raw).Trim() -eq [string]$identityMonitorPid) -and ([System.IO.File]::ReadAllText($identityMonitorIdentityFile) -eq $identityMonitorIdentityBefore) -and $null -ne (Get-Process -Id $identityMonitorPid -ErrorAction SilentlyContinue)) 'unavailable identity lookup keeps the original child, PID file and identity record'
        Assert-True (-not $identityMonitorWrapper.Process.HasExited) 'supervisor remains active while identity lookup is unavailable'
        Remove-Item -LiteralPath $identityMonitorMarker -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        [System.IO.File]::WriteAllText((Join-Path $identityMonitorWrapper.Fixture.DataRoot 'php-cgi-supervisor.stop'), 'stop', $utf8)
        [void](Wait-Until { $identityMonitorWrapper.Process.HasExited } 30)
        Assert-True ($identityMonitorWrapper.Process.HasExited -and $null -eq (Get-Process -Id $identityMonitorPid -ErrorAction SilentlyContinue)) 'supervisor stops the original child cleanly after identity lookup recovers'
        Assert-True (-not (Test-Path -LiteralPath $identityMonitorPidFile) -and -not (Test-Path -LiteralPath $identityMonitorIdentityFile)) 'clean stop after identity recovery removes tracking files'

        $identityStopMarker = Join-Path $script:tmp 'reliability-identity-stop.pid'
        $identityStopWrapper = Start-WrappedPhpCgiSupervisor -Name 'reliability-identity-stop' -Plan @('sleep:30') -IdentityUnavailablePidFile $identityStopMarker
        $reliabilityWrappers.Add($identityStopWrapper)
        [void](Wait-SupervisorLog -Path $identityStopWrapper.Log -Pattern 'is listening on 127\.0\.0\.1:' -TimeoutSeconds 30 -Process $identityStopWrapper.Process)
        $identityStopPidFile = Join-Path $identityStopWrapper.Fixture.DataRoot 'php-cgi.pid'
        $identityStopIdentityFile = Join-Path $identityStopWrapper.Fixture.DataRoot 'php-cgi.identity.json'
        $identityStopDataMarker = Join-Path $identityStopWrapper.Fixture.DataRoot 'php-cgi-supervisor.stop'
        $identityStopPid = [int]((Get-Content -LiteralPath $identityStopPidFile -Raw).Trim())
        $identityStopIdentityBefore = [System.IO.File]::ReadAllText($identityStopIdentityFile)
        [System.IO.File]::WriteAllText($identityStopMarker, [string]$identityStopPid, $utf8)
        [void](Wait-SupervisorLog -Path $identityStopWrapper.Log -Pattern ('Could not verify php-cgi PID ' + $identityStopPid + ' identity \(executable path unavailable\)\.') -TimeoutSeconds 30 -Process $identityStopWrapper.Process)
        [System.IO.File]::WriteAllText($identityStopDataMarker, 'stop', $utf8)
        [void](Wait-Until { $identityStopWrapper.Process.HasExited } 30)
        Assert-True ($identityStopWrapper.Process.HasExited) 'supervisor exits when shutdown is requested while child identity is unresolved'
        $identityStopLog = Get-SupervisorLogText $identityStopWrapper.Log
        Assert-True ($identityStopLog -match ('Could not stop php-cgi PID ' + $identityStopPid + ' because its process identity could not be verified \(executable path unavailable\)\. The PID file and identity record were kept\.')) 'unresolved identity shutdown reports that the child could not be verified'
        Assert-True ($identityStopLog -match ('Could not confirm termination of php-cgi PID ' + $identityStopPid + '\. Kept its PID file, identity record, and stop marker\.')) 'unresolved identity shutdown keeps the stop marker and recovery files'
        Assert-True ((Test-Path -LiteralPath $identityStopPidFile) -and (Test-Path -LiteralPath $identityStopIdentityFile) -and (Test-Path -LiteralPath $identityStopDataMarker) -and ([System.IO.File]::ReadAllText($identityStopIdentityFile) -eq $identityStopIdentityBefore) -and $null -ne (Get-Process -Id $identityStopPid -ErrorAction SilentlyContinue)) 'unresolved identity shutdown keeps PID file, identity record, stop marker and live php-cgi'
        Remove-Item -LiteralPath $identityStopMarker -Force -ErrorAction SilentlyContinue
        & $stopScript -DataRoot $identityStopWrapper.Fixture.DataRoot | Out-Null
        [void](Wait-Until { $null -eq (Get-Process -Id $identityStopPid -ErrorAction SilentlyContinue) } 8)
        Assert-True ($null -eq (Get-Process -Id $identityStopPid -ErrorAction SilentlyContinue)) 'Stop-GravelNetwork recovers after identity lookup becomes available'
        Assert-True (-not (Test-Path -LiteralPath $identityStopPidFile) -and -not (Test-Path -LiteralPath $identityStopIdentityFile) -and -not (Test-Path -LiteralPath $identityStopDataMarker)) 'recovery after unresolved identity stop removes tracking files and stop marker'

        $trackingFailMarker = Join-Path $script:tmp 'reliability-tracking-fail.marker'
        $trackingStopFailMarker = Join-Path $script:tmp 'reliability-tracking-stop-fail.marker'
        [System.IO.File]::WriteAllText($trackingFailMarker, 'fail', $utf8)
        [System.IO.File]::WriteAllText($trackingStopFailMarker, 'fail', $utf8)
        $trackingWrapper = Start-WrappedPhpCgiSupervisor -Name 'reliability-tracking-write-and-stop-failure' -Plan @('sleep:30') -StopFailMarker $trackingStopFailMarker -TrackingFailMarker $trackingFailMarker
        $reliabilityWrappers.Add($trackingWrapper)
        [void](Wait-Until { $trackingWrapper.Process.HasExited } 40)
        Assert-True ($trackingWrapper.Process.HasExited) 'supervisor exits when tracking write and child termination both fail'
        $trackingLog = Get-SupervisorLogText $trackingWrapper.Log
        $trackingPidFile = Join-Path $trackingWrapper.Fixture.DataRoot 'php-cgi.pid'
        $trackingIdentityFile = Join-Path $trackingWrapper.Fixture.DataRoot 'php-cgi.identity.json'
        $trackingDataStopMarker = Join-Path $trackingWrapper.Fixture.DataRoot 'php-cgi-supervisor.stop'
        $trackingChildPid = [int]((Get-Content -LiteralPath $trackingPidFile -Raw).Trim())
        $trackingStartsLog = Join-Path $trackingWrapper.Fixture.AppRoot 'fake-php-cgi.starts.log'
        $trackingStartPids = @(Get-Content -LiteralPath $trackingStartsLog | Where-Object { $_.Trim() } | ForEach-Object { [int]$_.Trim() })
        Assert-True ($trackingStartPids.Count -eq 1 -and $trackingStartPids[0] -eq $trackingChildPid) 'tracking write failure with failed termination does not launch a replacement php-cgi'
        Assert-True ((Test-Path -LiteralPath $trackingPidFile) -and -not (Test-Path -LiteralPath $trackingIdentityFile) -and (Test-Path -LiteralPath $trackingDataStopMarker) -and $null -ne (Get-Process -Id $trackingChildPid -ErrorAction SilentlyContinue)) 'tracking write failure with failed termination keeps the existing PID file, stop marker and child process'
        Assert-True ($trackingLog -match 'Supervisor failed: Simulated tracking file write failure\.' -and $trackingLog -match ('Could not confirm termination of php-cgi PID ' + $trackingChildPid + ' after tracking file write failure\.') -and $trackingLog -match ('Could not confirm termination of php-cgi PID ' + $trackingChildPid + ' after supervisor failure\. Kept its PID file, identity record, and stop marker\.')) 'tracking write failure with failed termination reports both failures and blocks replacement starts'
        Remove-Item -LiteralPath $trackingFailMarker -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $trackingStopFailMarker -Force -ErrorAction SilentlyContinue
        try { Stop-Process -Id $trackingChildPid -Force -ErrorAction SilentlyContinue } catch { }
        [void](Wait-Until { $null -eq (Get-Process -Id $trackingChildPid -ErrorAction SilentlyContinue) } 5)
        Remove-Item -LiteralPath $trackingPidFile, $trackingIdentityFile, $trackingDataStopMarker -Force -ErrorAction SilentlyContinue

        $startCleanupFixture = New-Fixture 'reliability-start-cleanup-child-stop-failure'
        $startCleanupApp = $startCleanupFixture.AppRoot
        $startCleanupScriptRoot = Join-Path $startCleanupApp 'deployment\windows'
        New-Item -ItemType Directory -Force -Path $startCleanupScriptRoot, (Join-Path $startCleanupApp 'runtime\php'), (Join-Path $startCleanupApp 'runtime\caddy'), (Join-Path $startCleanupApp 'vendor'), (Join-Path $startCleanupApp 'public\build') | Out-Null
        New-FakeRuntimeExecutable -Destination (Join-Path $startCleanupApp 'runtime\php\php.exe')
        New-FakeRuntimeExecutable -Destination (Join-Path $startCleanupApp 'runtime\php\php-cgi.exe')
        $startCleanupCaddy = Join-Path $startCleanupApp 'runtime\caddy\caddy.exe'
        New-FakeRuntimeExecutable -Destination $startCleanupCaddy
        foreach ($dll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
            [System.IO.File]::WriteAllText((Join-Path $startCleanupApp "runtime\php\$dll"), 'fixture-runtime-dll', $utf8)
        }
        [System.IO.File]::WriteAllText((Join-Path $startCleanupApp 'artisan'), 'fixture-artisan', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $startCleanupApp 'vendor\autoload.php'), '<?php', $utf8)
        [System.IO.File]::WriteAllText((Join-Path $startCleanupApp 'public\build\manifest.json'), '{}', $utf8)
        foreach ($copiedName in @('Start-GravelNetwork.ps1', 'Stop-GravelNetwork.ps1', 'GravelNetworkCommon.ps1', 'Update-GravelNetworkProfile.ps1', 'Protect-GravelCaddyData.ps1', 'Caddyfile.network.template')) {
            Copy-Item -LiteralPath (Join-Path $winDir $copiedName) -Destination (Join-Path $startCleanupScriptRoot $copiedName) -Force
        }
        $copiedWatchScript = Join-Path $startCleanupScriptRoot 'Watch-GravelPhpCgi.ps1'
        [System.IO.File]::WriteAllText($copiedWatchScript, @'
param(
    [Parameter(Mandatory = $true)][string]$AppRoot,
    [Parameter(Mandatory = $true)][string]$DataRoot,
    [int]$FastCgiPort = 9000,
    [switch]$Guardian
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'GravelNetworkCommon.ps1')
$logsDir = Join-Path $DataRoot 'Logs'
New-Item -ItemType Directory -Force -Path $logsDir | Out-Null
$phpCgiPath = Join-Path $AppRoot 'runtime\php\php-cgi.exe'
$process = Start-Process -FilePath $phpCgiPath -ArgumentList @('-b', "127.0.0.1:$FastCgiPort") -WorkingDirectory $AppRoot -PassThru -WindowStyle Hidden -RedirectStandardOutput (Join-Path $logsDir 'fixture-watch-php.out.log') -RedirectStandardError (Join-Path $logsDir 'fixture-watch-php.err.log')
try { [void]$process.Handle } catch { }
Set-Content -LiteralPath (Join-Path $DataRoot 'php-cgi.pid') -Value $process.Id -NoNewline -Encoding Ascii
Write-GravelProcessIdentityFile -Path (Join-Path $DataRoot 'php-cgi.identity.json') -ProcessId $process.Id -ExpectedPath (Join-Path $AppRoot 'runtime\php\foreign-php-cgi.exe') -OwnerSid ''
Set-Content -LiteralPath (Join-Path $DataRoot 'php-cgi-supervisor.pid') -Value $PID -NoNewline -Encoding Ascii
while (-not (Test-Path -LiteralPath (Join-Path $DataRoot 'php-cgi-supervisor.stop'))) { Start-Sleep -Milliseconds 100 }
# Simulate a supervisor that exits on the stop marker without stopping its child.
exit 0
'@, $utf8)
        $startCleanupPort = Get-FreeTcpPort
        $startCleanupTailscalePort = Get-FreeTcpPort
        $startCleanupError = ''
        $previousStartDbHost = [Environment]::GetEnvironmentVariable('DB_HOST', 'Process')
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
            if ($ClassName -eq 'Win32_Process') {
                if ([string]::IsNullOrEmpty($Filter)) { return CimCmdlets\Get-CimInstance -ClassName Win32_Process }
                return CimCmdlets\Get-CimInstance -ClassName Win32_Process -Filter $Filter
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
                & (Join-Path $startCleanupScriptRoot 'Start-GravelNetwork.ps1') -AppRoot $startCleanupApp -DataRoot $startCleanupFixture.DataRoot -CaddyPath $startCleanupCaddy -FastCgiPort $startCleanupPort -TailscalePort $startCleanupTailscalePort | Out-Null
            } catch {
                $startCleanupError = $_.Exception.Message
            }
        } finally {
            Remove-Item Function:\Get-Service -Force -ErrorAction SilentlyContinue
            Remove-Item Function:\Get-CimInstance -Force -ErrorAction SilentlyContinue
            Remove-Item Function:\Get-NetTCPConnection -Force -ErrorAction SilentlyContinue
            [Environment]::SetEnvironmentVariable('DB_HOST', $previousStartDbHost, 'Process')
        }
        $startCleanupPidFile = Join-Path $startCleanupFixture.DataRoot 'php-cgi.pid'
        $startCleanupIdentityFile = Join-Path $startCleanupFixture.DataRoot 'php-cgi.identity.json'
        $startCleanupStopMarker = Join-Path $startCleanupFixture.DataRoot 'php-cgi-supervisor.stop'
        $startCleanupChildPid = 0
        if (Test-Path -LiteralPath $startCleanupPidFile -PathType Leaf) { [void][int]::TryParse((Get-Content -LiteralPath $startCleanupPidFile -Raw).Trim(), [ref]$startCleanupChildPid) }
        $startCleanupChildProcess = if ($startCleanupChildPid -gt 0) { Get-Process -Id $startCleanupChildPid -ErrorAction SilentlyContinue } else { $null }
        if ($null -ne $startCleanupChildProcess) { $reliabilityProcesses.Add($startCleanupChildProcess) }
        Assert-True ($startCleanupError -match 'root CA certificate' -and $startCleanupError -match 'Cleanup also failed') 'Start failure cleanup reports the original startup failure and cleanup failure together'
        Assert-True ($startCleanupError -match 'Failed to stop PHP FastCGI php-cgi: Refusing to stop PHP FastCGI PID \d+ because the recorded executable path does not match the expected path\. The PID and identity files were kept\.') 'Start failure cleanup reports the strict php-cgi termination failure'
        Assert-True ((Test-Path -LiteralPath $startCleanupPidFile) -and (Test-Path -LiteralPath $startCleanupIdentityFile) -and (Test-Path -LiteralPath $startCleanupStopMarker)) 'Start failure cleanup keeps PID file, identity record and stop marker when php-cgi termination is unconfirmed'
        Assert-True ($startCleanupChildPid -gt 0 -and $null -ne $startCleanupChildProcess) 'Start failure cleanup does not report success while the supervised php-cgi may still be running'
        try { Stop-Process -Id $startCleanupChildPid -Force -ErrorAction SilentlyContinue } catch { }
        [void](Wait-Until { $null -eq (Get-Process -Id $startCleanupChildPid -ErrorAction SilentlyContinue) } 5)

        Write-Host 'Final audit corrections: missing tracking files, untracked processes, preserved tracking and fail-safe detection:'
        $identityOnlyFixture = New-Fixture 'identity-only-strict-stop'
        $identityOnlyPhpDir = Join-Path $identityOnlyFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $identityOnlyPhpDir, (Join-Path $identityOnlyFixture.Root 'run') | Out-Null
        $identityOnlyExe = Join-Path $identityOnlyPhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $identityOnlyExe
        $identityOnlyProcess = Start-Process -FilePath $identityOnlyExe -WorkingDirectory (Join-Path $identityOnlyFixture.Root 'run') -PassThru -WindowStyle Hidden
        $reliabilityProcesses.Add($identityOnlyProcess)
        [void](Wait-Until { $null -ne (Get-Process -Id $identityOnlyProcess.Id -ErrorAction SilentlyContinue) } 5)
        $identityOnlyFile = Join-Path $identityOnlyFixture.DataRoot 'php-cgi.identity.json'
        Write-GravelProcessIdentityFile -Path $identityOnlyFile -ProcessId $identityOnlyProcess.Id -ExpectedPath $identityOnlyExe -OwnerSid $script:current.Sid
        $identityOnlyStopped = Stop-GravelProcessFromIdentityFiles -PidFile (Join-Path $identityOnlyFixture.DataRoot 'php-cgi.pid') -IdentityFile $identityOnlyFile -ExpectedName 'php-cgi' -ExpectedPath $identityOnlyExe -Label 'PHP FastCGI' -TimeoutSeconds 5
        Assert-True ($identityOnlyStopped -and -not (Test-Path -LiteralPath $identityOnlyFile) -and $null -eq (Get-Process -Id $identityOnlyProcess.Id -ErrorAction SilentlyContinue)) 'strict stop recovers a verified process from an identity record when its PID file is missing'

        $caddyTimeoutFixture = New-Fixture 'caddy-exit-confirmation-timeout'
        $caddyTimeoutDir = Join-Path $caddyTimeoutFixture.AppRoot 'runtime\caddy'
        New-Item -ItemType Directory -Force -Path $caddyTimeoutDir, (Join-Path $caddyTimeoutFixture.Root 'caddy-run') | Out-Null
        $caddyTimeoutExe = Join-Path $caddyTimeoutDir 'caddy.exe'
        New-FakeRuntimeExecutable -Destination $caddyTimeoutExe
        $caddyTimeoutProcess = Start-Process -FilePath $caddyTimeoutExe -ArgumentList @('sleep', '30') -WorkingDirectory (Join-Path $caddyTimeoutFixture.Root 'caddy-run') -PassThru -WindowStyle Hidden
        $reliabilityProcesses.Add($caddyTimeoutProcess)
        [void](Wait-Until { $null -ne (Get-Process -Id $caddyTimeoutProcess.Id -ErrorAction SilentlyContinue) } 5)
        $caddyTimeoutPid = Join-Path $caddyTimeoutFixture.DataRoot 'caddy.pid'
        $caddyTimeoutIdentity = Join-Path $caddyTimeoutFixture.DataRoot 'caddy.identity.json'
        Write-GravelPidFile -Path $caddyTimeoutPid -ProcessId $caddyTimeoutProcess.Id
        Write-GravelProcessIdentityFile -Path $caddyTimeoutIdentity -ProcessId $caddyTimeoutProcess.Id -ExpectedPath $caddyTimeoutExe -OwnerSid $script:current.Sid
        $caddyTimeoutStarted = $caddyTimeoutProcess.StartTime.ToUniversalTime()
        function global:Stop-Process { [CmdletBinding()] param([Parameter(Position = 0)][int]$Id, [switch]$Force) }
        try {
            $caddyTimeoutResult = Stop-GravelLaunchedProcess -ProcessId $caddyTimeoutProcess.Id -ExpectedName 'caddy' -StartedAtUtc $caddyTimeoutStarted -PidFile $caddyTimeoutPid -IdentityFile $caddyTimeoutIdentity
        } finally {
            Remove-Item Function:\Stop-Process -Force -ErrorAction SilentlyContinue
        }
        Assert-True ($caddyTimeoutResult -eq $false -and (Test-Path -LiteralPath $caddyTimeoutPid) -and (Test-Path -LiteralPath $caddyTimeoutIdentity) -and $null -ne (Get-Process -Id $caddyTimeoutProcess.Id -ErrorAction SilentlyContinue)) 'Caddy termination timeout keeps PID, identity and process when exit is not confirmed'
        try { Stop-Process -Id $caddyTimeoutProcess.Id -Force -ErrorAction SilentlyContinue } catch { }
        [void](Wait-Until { $null -eq (Get-Process -Id $caddyTimeoutProcess.Id -ErrorAction SilentlyContinue) } 5)

        $untrackedFixture = New-Fixture 'untracked-webstack-processes'
        $untrackedCaddyDir = Join-Path $untrackedFixture.AppRoot 'runtime\caddy'
        $untrackedPhpDir = Join-Path $untrackedFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $untrackedCaddyDir, $untrackedPhpDir, (Join-Path $untrackedFixture.Root 'caddy-run'), (Join-Path $untrackedFixture.Root 'php-run') | Out-Null
        $untrackedCaddyExe = Join-Path $untrackedCaddyDir 'caddy.exe'
        $untrackedPhpExe = Join-Path $untrackedPhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $untrackedCaddyExe
        New-FakeRuntimeExecutable -Destination $untrackedPhpExe
        $untrackedCaddy = Start-Process -FilePath $untrackedCaddyExe -ArgumentList @('sleep', '30') -WorkingDirectory (Join-Path $untrackedFixture.Root 'caddy-run') -PassThru -WindowStyle Hidden
        $reliabilityProcesses.Add($untrackedCaddy)
        $untrackedPhpPort = Get-FreeTcpPort
        $untrackedPhp = Start-Process -FilePath $untrackedPhpExe -ArgumentList @('-b', "127.0.0.1:$untrackedPhpPort") -WorkingDirectory (Join-Path $untrackedFixture.Root 'php-run') -PassThru -WindowStyle Hidden
        $reliabilityProcesses.Add($untrackedPhp)
        $unrelatedProcess = Start-Process -FilePath $psExe -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 30') -PassThru -WindowStyle Hidden
        $reliabilityProcesses.Add($unrelatedProcess)
        [void](Wait-Until { ($null -ne (Get-Process -Id $untrackedCaddy.Id -ErrorAction SilentlyContinue)) -and ($null -ne (Get-Process -Id $untrackedPhp.Id -ErrorAction SilentlyContinue)) } 5)
        $untrackedOwned = Get-GravelOwnedWebStackProcesses -DataRoot $untrackedFixture.DataRoot -AppRoot $untrackedFixture.AppRoot
        $untrackedKinds = @($untrackedOwned.Processes | ForEach-Object { $_.Kind } | Select-Object -Unique)
        Assert-True ($untrackedOwned.Available -and ($untrackedKinds -contains 'caddy') -and ($untrackedKinds -contains 'php-cgi')) 'process scan finds untracked GRAVEL Caddy and php-cgi without PID or identity files'
        Assert-True (Test-GravelNetworkWebStackRunning -DataRoot $untrackedFixture.DataRoot -AppRoot $untrackedFixture.AppRoot) 'running-state detection reports untracked GRAVEL Caddy and php-cgi processes'
        $incompleteOwnership = Test-GravelWebStackProcessOwnership -Kind 'caddy' -ExecutablePath '' -CommandLine '' -DataRoot $untrackedFixture.DataRoot -AppRoot $untrackedFixture.AppRoot
        Assert-True ($incompleteOwnership.PossiblyOwned -and -not $incompleteOwnership.Certain) 'incomplete process details are treated as possibly owned rather than stopped safely'
        $cimFailureFixture = New-Fixture 'process-enumeration-unavailable'
        function global:Get-CimInstance { [CmdletBinding()] param([Parameter(Position = 0)][string]$ClassName, [string]$Filter) throw 'Simulated process enumeration failure.' }
        try {
            Assert-True (Test-GravelNetworkWebStackRunning -DataRoot $cimFailureFixture.DataRoot -AppRoot $cimFailureFixture.AppRoot) 'running-state detection fails safe when process enumeration is unavailable'
            Assert-Throws { Stop-GravelPhpCgiSupervisor -DataRoot $cimFailureFixture.DataRoot -TimeoutSeconds 1 } 'enumeration failed|Could not confirm' 'supervisor stop refuses to declare stopped when process enumeration is unavailable'
            Assert-True (Test-Path -LiteralPath (Join-Path $cimFailureFixture.DataRoot 'php-cgi-supervisor.stop')) 'failed process enumeration keeps the supervisor stop marker'
        } finally {
            Remove-Item Function:\Get-CimInstance -Force -ErrorAction SilentlyContinue
        }
        & $stopScript -DataRoot $untrackedFixture.DataRoot -AppRoot $untrackedFixture.AppRoot | Out-Null
        [void](Wait-Until { ($null -eq (Get-Process -Id $untrackedCaddy.Id -ErrorAction SilentlyContinue)) -and ($null -eq (Get-Process -Id $untrackedPhp.Id -ErrorAction SilentlyContinue)) } 8)
        Assert-True (($null -eq (Get-Process -Id $untrackedCaddy.Id -ErrorAction SilentlyContinue)) -and ($null -eq (Get-Process -Id $untrackedPhp.Id -ErrorAction SilentlyContinue))) 'Stop-GravelNetwork stops verified untracked GRAVEL Caddy and php-cgi processes'
        Assert-True ($null -ne (Get-Process -Id $unrelatedProcess.Id -ErrorAction SilentlyContinue)) 'Stop-GravelNetwork does not terminate an unrelated process'
        try { Stop-Process -Id $unrelatedProcess.Id -Force -ErrorAction SilentlyContinue } catch { }
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $untrackedFixture.DataRoot 'php-cgi-supervisor.stop'))) 'Stop-GravelNetwork removes its marker after untracked process termination is confirmed'

        $preservedFixture = New-Fixture 'preserved-live-nonlistening-child'
        $preservedPhpDir = Join-Path $preservedFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $preservedPhpDir | Out-Null
        $preservedExe = Join-Path $preservedPhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $preservedExe
        $preservedPort = Get-FreeTcpPort
        $preservedRun = Start-ExternalFakePhpCgi -ExePath $preservedExe -Port $preservedPort -WorkingDirectory (Join-Path $preservedFixture.Root 'preserved-run') -Plan @('nolisten:30')
        $reliabilityProcesses.Add($preservedRun.Process)
        [void](Wait-Until { $null -ne (Get-Process -Id $preservedRun.Process.Id -ErrorAction SilentlyContinue) } 5)
        $preservedPidFile = Join-Path $preservedFixture.DataRoot 'php-cgi.pid'
        $preservedIdentityFile = Join-Path $preservedFixture.DataRoot 'php-cgi.identity.json'
        Write-GravelPidFile -Path $preservedPidFile -ProcessId $preservedRun.Process.Id
        Write-GravelProcessIdentityFile -Path $preservedIdentityFile -ProcessId $preservedRun.Process.Id -ExpectedPath $preservedExe -OwnerSid $script:current.Sid
        $preservedIdentityBefore = [System.IO.File]::ReadAllText($preservedIdentityFile)
        $preservedSupervisor = Start-SupervisorOnFixture -Fixture $preservedFixture -Port $preservedPort -Plan @('sleep:30') -PollSeconds 1 -MaxRestartDelaySeconds 4 -StartupTimeoutSeconds 10 -ListenerFailureSeconds 1
        $reliabilitySupervisors.Add($preservedSupervisor)
        $preservedLog = Wait-SupervisorLog -Path $preservedSupervisor.Log -Pattern ('Adopted existing php-cgi PID ' + $preservedRun.Process.Id + '; FastCGI listener') -TimeoutSeconds 30 -Process $preservedSupervisor.Process
        Assert-True ($preservedLog -match ('Adopted existing php-cgi PID ' + $preservedRun.Process.Id + '; FastCGI listener')) 'supervisor adopts a preserved live non-listening child instead of launching another'
        Start-Sleep -Milliseconds 1200
        $preservedLogAfter = Get-SupervisorLogText $preservedSupervisor.Log
        Assert-True ($preservedLogAfter -notmatch 'Started php-cgi PID' -and -not (Test-Path -LiteralPath (Join-Path $preservedFixture.AppRoot 'fake-php-cgi.started'))) 'supervisor does not launch a second php-cgi when preserved tracking describes a live child'
        Assert-True (((Get-Content -LiteralPath $preservedPidFile -Raw).Trim() -eq [string]$preservedRun.Process.Id) -and ([System.IO.File]::ReadAllText($preservedIdentityFile) -eq $preservedIdentityBefore) -and $null -ne (Get-Process -Id $preservedRun.Process.Id -ErrorAction SilentlyContinue)) 'preserved tracking files and live child are unchanged during adoption'
        Stop-SupervisorFixture $preservedSupervisor
        [void](Wait-Until { $null -eq (Get-Process -Id $preservedRun.Process.Id -ErrorAction SilentlyContinue) } 8)
        Assert-True ($null -eq (Get-Process -Id $preservedRun.Process.Id -ErrorAction SilentlyContinue)) 'clean supervisor stop terminates the adopted preserved child'

        $unresolvedFixture = New-Fixture 'unresolved-preserved-tracking'
        $unresolvedPhpDir = Join-Path $unresolvedFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $unresolvedPhpDir | Out-Null
        $unresolvedExe = Join-Path $unresolvedPhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $unresolvedExe
        $unresolvedPort = Get-FreeTcpPort
        $unresolvedRun = Start-ExternalFakePhpCgi -ExePath $unresolvedExe -Port $unresolvedPort -WorkingDirectory (Join-Path $unresolvedFixture.Root 'unresolved-run') -Plan @('nolisten:30')
        $reliabilityProcesses.Add($unresolvedRun.Process)
        [void](Wait-Until { $null -ne (Get-Process -Id $unresolvedRun.Process.Id -ErrorAction SilentlyContinue) } 5)
        $realOwnerLookup = (Get-Command Get-GravelProcessOwnerSid -CommandType Function).ScriptBlock
        Set-Item -Path Function:Get-GravelProcessOwnerSid -Value { param([Parameter(Mandatory = $true)][int]$ProcessId) return $null }
        try {
            $ownerUnavailable = Get-GravelPhpCgiProcessIdentity -ProcessId $unresolvedRun.Process.Id -ExpectedPath $unresolvedExe -ExpectedOwnerSid $script:current.Sid
            Assert-True (-not $ownerUnavailable.Valid -and $ownerUnavailable.Reason -eq 'owner identity unavailable' -and -not $ownerUnavailable.ConfirmedGone) 'unavailable process owner identity fails closed and is not treated as exited'
        } finally {
            Set-Item -Path Function:Get-GravelProcessOwnerSid -Value $realOwnerLookup
        }
        $unresolvedPidFile = Join-Path $unresolvedFixture.DataRoot 'php-cgi.pid'
        Write-GravelPidFile -Path $unresolvedPidFile -ProcessId $unresolvedRun.Process.Id
        $unresolvedSupervisor = Start-SupervisorOnFixture -Fixture $unresolvedFixture -Port $unresolvedPort -Plan @('sleep:30') -PollSeconds 1 -MaxRestartDelaySeconds 4 -StartupTimeoutSeconds 10 -ListenerFailureSeconds 1
        $reliabilitySupervisors.Add($unresolvedSupervisor)
        $unresolvedLog = Wait-SupervisorLog -Path $unresolvedSupervisor.Log -Pattern 'Existing PHP-CGI tracking files could not be verified \(identity record is missing while the PID file exists\)\. Not starting a replacement php-cgi' -TimeoutSeconds 30 -Process $unresolvedSupervisor.Process
        Assert-True ($unresolvedLog -match 'Existing PHP-CGI tracking files could not be verified') 'supervisor refuses to launch a replacement when preserved tracking cannot be verified'
        Start-Sleep -Milliseconds 1200
        Assert-True ((Get-SupervisorLogText $unresolvedSupervisor.Log) -notmatch 'Started php-cgi PID' -and -not (Test-Path -LiteralPath (Join-Path $unresolvedFixture.AppRoot 'fake-php-cgi.started'))) 'unresolved preserved tracking prevents a duplicate php-cgi launch'
        $unresolvedMarker = Join-Path $unresolvedFixture.DataRoot 'php-cgi-supervisor.stop'
        [System.IO.File]::WriteAllText($unresolvedMarker, 'stop', $utf8)
        [void](Wait-Until { $unresolvedSupervisor.Process.HasExited } 30)
        Assert-True ($unresolvedSupervisor.Process.HasExited -and (Test-Path -LiteralPath $unresolvedMarker) -and (Test-Path -LiteralPath $unresolvedPidFile) -and $null -ne (Get-Process -Id $unresolvedRun.Process.Id -ErrorAction SilentlyContinue)) 'shutdown with unresolved tracking keeps the stop marker, PID file and live child'
        Stop-SupervisorFixture $unresolvedSupervisor
        try { Stop-Process -Id $unresolvedRun.Process.Id -Force -ErrorAction SilentlyContinue } catch { }
        [void](Wait-Until { $null -eq (Get-Process -Id $unresolvedRun.Process.Id -ErrorAction SilentlyContinue) } 5)

        $untrackedAdoptFixture = New-Fixture 'untracked-child-adoption'
        $untrackedAdoptPhpDir = Join-Path $untrackedAdoptFixture.AppRoot 'runtime\php'
        New-Item -ItemType Directory -Force -Path $untrackedAdoptPhpDir | Out-Null
        $untrackedAdoptExe = Join-Path $untrackedAdoptPhpDir 'php-cgi.exe'
        New-FakeRuntimeExecutable -Destination $untrackedAdoptExe
        $untrackedAdoptPort = Get-FreeTcpPort
        $untrackedAdoptRun = Start-ExternalFakePhpCgi -ExePath $untrackedAdoptExe -Port $untrackedAdoptPort -WorkingDirectory (Join-Path $untrackedAdoptFixture.Root 'adopt-run') -Plan @('sleep:30')
        $reliabilityProcesses.Add($untrackedAdoptRun.Process)
        [void](Wait-Until { (Get-GravelListenerReadiness -Port $untrackedAdoptPort -ExpectedProcessId $untrackedAdoptRun.Process.Id).Ready } 8)
        $untrackedAdoptSupervisor = Start-SupervisorOnFixture -Fixture $untrackedAdoptFixture -Port $untrackedAdoptPort -Plan @('sleep:30') -PollSeconds 1 -MaxRestartDelaySeconds 4 -StartupTimeoutSeconds 5 -ListenerFailureSeconds 1
        $reliabilitySupervisors.Add($untrackedAdoptSupervisor)
        $untrackedAdoptLog = Wait-SupervisorLog -Path $untrackedAdoptSupervisor.Log -Pattern ('Adopted existing php-cgi PID ' + $untrackedAdoptRun.Process.Id + ' listening') -TimeoutSeconds 30 -Process $untrackedAdoptSupervisor.Process
        Assert-True ($untrackedAdoptLog -match ('Adopted existing php-cgi PID ' + $untrackedAdoptRun.Process.Id + ' listening')) 'supervisor adopts a verified untracked php-cgi and writes tracking files'
        Assert-True ((Test-Path -LiteralPath (Join-Path $untrackedAdoptFixture.DataRoot 'php-cgi.pid')) -and (Test-Path -LiteralPath (Join-Path $untrackedAdoptFixture.DataRoot 'php-cgi.identity.json')) -and (Get-SupervisorLogText $untrackedAdoptSupervisor.Log) -notmatch 'Started php-cgi PID') 'untracked child adoption creates tracking without launching a duplicate'
        Stop-SupervisorFixture $untrackedAdoptSupervisor
        [void](Wait-Until { $null -eq (Get-Process -Id $untrackedAdoptRun.Process.Id -ErrorAction SilentlyContinue) } 8)

        $pidFailMarker = Join-Path $script:tmp 'reliability-pid-fail.marker'
        $pidStopFailMarker = Join-Path $script:tmp 'reliability-pid-stop-fail.marker'
        [System.IO.File]::WriteAllText($pidFailMarker, 'fail', $utf8)
        [System.IO.File]::WriteAllText($pidStopFailMarker, 'fail', $utf8)
        $pidFailWrapper = Start-WrappedPhpCgiSupervisor -Name 'reliability-pid-write-and-stop-failure' -Plan @('sleep:30') -StopFailMarker $pidStopFailMarker -PidFailMarker $pidFailMarker
        $reliabilityWrappers.Add($pidFailWrapper)
        [void](Wait-Until { $pidFailWrapper.Process.HasExited } 40)
        Assert-True ($pidFailWrapper.Process.HasExited) 'supervisor exits when PID tracking write and child termination both fail'
        $pidFailLog = Get-SupervisorLogText $pidFailWrapper.Log
        $pidFailStartPid = 0
        $pidFailStartedPath = Join-Path $pidFailWrapper.Fixture.AppRoot 'fake-php-cgi.started'
        if (Test-Path -LiteralPath $pidFailStartedPath) { [void][int]::TryParse((Get-Content -LiteralPath $pidFailStartedPath -Raw).Trim(), [ref]$pidFailStartPid) }
        $pidFailChild = if ($pidFailStartPid -gt 0) { Get-Process -Id $pidFailStartPid -ErrorAction SilentlyContinue } else { $null }
        if ($null -ne $pidFailChild) { $reliabilityProcesses.Add($pidFailChild) }
        Assert-True ($pidFailLog -match 'after tracking file write failure' -and $pidFailLog -match 'after supervisor failure' -and (Test-Path -LiteralPath (Join-Path $pidFailWrapper.Fixture.DataRoot 'php-cgi-supervisor.stop')) -and -not (Test-Path -LiteralPath (Join-Path $pidFailWrapper.Fixture.DataRoot 'php-cgi.pid')) -and -not (Test-Path -LiteralPath (Join-Path $pidFailWrapper.Fixture.DataRoot 'php-cgi.identity.json')) -and $null -ne $pidFailChild) 'PID tracking write failure with failed termination blocks replacement and keeps marker and child'
        $pidFailStarts = if (Test-Path -LiteralPath (Join-Path $pidFailWrapper.Fixture.AppRoot 'fake-php-cgi.starts.log')) { @(Get-Content -LiteralPath (Join-Path $pidFailWrapper.Fixture.AppRoot 'fake-php-cgi.starts.log') | Where-Object { $_.Trim() }) } else { @() }
        Assert-True ($pidFailStarts.Count -eq 1) 'PID tracking write failure launches no replacement php-cgi'
        Remove-Item -LiteralPath $pidFailMarker, $pidStopFailMarker -Force -ErrorAction SilentlyContinue
        if ($null -ne $pidFailChild) { try { Stop-Process -Id $pidFailChild.Id -Force -ErrorAction SilentlyContinue } catch { } }

        function Start-MissingTrackingCleanupCase {
            param([string]$Name, [bool]$BlockStop)
            $fixture = New-Fixture $Name
            $app = $fixture.AppRoot
            $scriptRoot = Join-Path $app 'deployment\windows'
            New-Item -ItemType Directory -Force -Path $scriptRoot, (Join-Path $app 'runtime\php'), (Join-Path $app 'runtime\caddy'), (Join-Path $app 'vendor'), (Join-Path $app 'public\build') | Out-Null
            New-FakeRuntimeExecutable -Destination (Join-Path $app 'runtime\php\php.exe')
            New-FakeRuntimeExecutable -Destination (Join-Path $app 'runtime\php\php-cgi.exe')
            $fixtureCaddy = Join-Path $app 'runtime\caddy\caddy.exe'
            New-FakeRuntimeExecutable -Destination $fixtureCaddy
            foreach ($dll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) { [System.IO.File]::WriteAllText((Join-Path $app "runtime\php\$dll"), 'fixture', $utf8) }
            [System.IO.File]::WriteAllText((Join-Path $app 'artisan'), 'fixture', $utf8)
            [System.IO.File]::WriteAllText((Join-Path $app 'vendor\autoload.php'), '<?php', $utf8)
            [System.IO.File]::WriteAllText((Join-Path $app 'public\build\manifest.json'), '{}', $utf8)
            foreach ($copiedName in @('Start-GravelNetwork.ps1', 'Stop-GravelNetwork.ps1', 'GravelNetworkCommon.ps1', 'Update-GravelNetworkProfile.ps1', 'Protect-GravelCaddyData.ps1', 'Caddyfile.network.template')) {
                Copy-Item -LiteralPath (Join-Path $winDir $copiedName) -Destination (Join-Path $scriptRoot $copiedName) -Force
            }
            $fakeWatch = Join-Path $scriptRoot 'Watch-GravelPhpCgi.ps1'
            [System.IO.File]::WriteAllText($fakeWatch, @'
param([string]$AppRoot, [string]$DataRoot, [int]$FastCgiPort = 9000, [switch]$Guardian)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'GravelNetworkCommon.ps1')
$logs = Join-Path $DataRoot 'Logs'; New-Item -ItemType Directory -Force -Path $logs | Out-Null
$child = Start-Process -FilePath (Join-Path $AppRoot 'runtime\php\php-cgi.exe') -ArgumentList @('-b', "127.0.0.1:$FastCgiPort") -WorkingDirectory $AppRoot -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 300
exit 0
'@, $utf8)
            $port = Get-FreeTcpPort
            $tailscalePort = Get-FreeTcpPort
            $previousDbHost = [Environment]::GetEnvironmentVariable('DB_HOST', 'Process')
            function global:Get-Service { [CmdletBinding()] param([string]$Name); $svc = [pscustomobject]@{ Name = $Name; Status = 'Running' }; $svc | Add-Member -MemberType ScriptMethod -Name Refresh -Value { }; return $svc }
            function global:Get-CimInstance {
                [CmdletBinding()]
                param([Parameter(Position = 0)][string]$ClassName, [string]$Filter)
                if ($ClassName -eq 'Win32_Service' -and $Filter -match 'postgresql-x64-16') { return [pscustomobject]@{ Name = 'postgresql-x64-16'; PathName = '"C:\fake\postgres.exe" -D "C:\fake\data"'; StartName = 'NT AUTHORITY\NetworkService' } }
                if ($ClassName -eq 'Win32_Process') { if ([string]::IsNullOrEmpty($Filter)) { return CimCmdlets\Get-CimInstance -ClassName Win32_Process }; return CimCmdlets\Get-CimInstance -ClassName Win32_Process -Filter $Filter }
                return $null
            }
            function global:Get-NetTCPConnection { [CmdletBinding()] param([string]$State, [int]$LocalPort); if ($LocalPort -eq 5432) { return [pscustomobject]@{ LocalAddress = '127.0.0.1'; LocalPort = 5432; State = 'Listen'; OwningProcess = 4242 } }; return @() }
            if ($BlockStop) { function global:Stop-Process { [CmdletBinding()] param([Parameter(Position = 0)][int]$Id, [switch]$Force) throw 'Simulated stop failure.' } }
            $startError = ''
            try {
                try { & (Join-Path $scriptRoot 'Start-GravelNetwork.ps1') -AppRoot $app -DataRoot $fixture.DataRoot -CaddyPath $fixtureCaddy -FastCgiPort $port -TailscalePort $tailscalePort | Out-Null } catch { $startError = $_.Exception.Message }
            } finally {
                Remove-Item Function:\Get-Service -Force -ErrorAction SilentlyContinue
                Remove-Item Function:\Get-CimInstance -Force -ErrorAction SilentlyContinue
                Remove-Item Function:\Get-NetTCPConnection -Force -ErrorAction SilentlyContinue
                Remove-Item Function:\Stop-Process -Force -ErrorAction SilentlyContinue
                [Environment]::SetEnvironmentVariable('DB_HOST', $previousDbHost, 'Process')
            }
            $startedPath = Join-Path $app 'fake-php-cgi.started'
            $childPid = 0
            if (Test-Path -LiteralPath $startedPath) { [void][int]::TryParse((Get-Content -LiteralPath $startedPath -Raw).Trim(), [ref]$childPid) }
            $childProcess = if ($childPid -gt 0) { Get-Process -Id $childPid -ErrorAction SilentlyContinue } else { $null }
            if ($null -ne $childProcess) { $reliabilityProcesses.Add($childProcess) }
            return [pscustomobject]@{ Fixture = $fixture; Error = $startError; ChildPid = $childPid; ChildProcess = $childProcess }
        }
        $missingTrackingSuccess = Start-MissingTrackingCleanupCase -Name 'start-missing-tracking-cleanup-success' -BlockStop $false
        Assert-True ($missingTrackingSuccess.Error -notmatch 'Cleanup also failed' -and $missingTrackingSuccess.ChildPid -gt 0 -and $null -eq $missingTrackingSuccess.ChildProcess -and -not (Test-Path -LiteralPath (Join-Path $missingTrackingSuccess.Fixture.DataRoot 'php-cgi-supervisor.stop'))) 'Start failure cleanup finds and stops an untracked php-cgi before removing the marker and reporting original failure only'
        $missingTrackingFailure = Start-MissingTrackingCleanupCase -Name 'start-missing-tracking-cleanup-failure' -BlockStop $true
        Assert-True ($missingTrackingFailure.Error -match 'Cleanup also failed' -and $missingTrackingFailure.Error -match 'untracked php-cgi|Could not confirm termination' -and $missingTrackingFailure.ChildPid -gt 0 -and $null -ne $missingTrackingFailure.ChildProcess -and (Test-Path -LiteralPath (Join-Path $missingTrackingFailure.Fixture.DataRoot 'php-cgi-supervisor.stop'))) 'Start failure cleanup keeps the marker and reports failure when an untracked php-cgi cannot be stopped'
        if ($null -ne $missingTrackingFailure.ChildProcess) { try { Stop-Process -Id $missingTrackingFailure.ChildProcess.Id -Force -ErrorAction SilentlyContinue } catch { } }
    } finally {
        foreach ($extra in $reliabilityProcesses) {
            try { if ($extra -and -not $extra.HasExited) { Stop-Process -Id $extra.Id -Force -ErrorAction SilentlyContinue } } catch { }
        }
        foreach ($wrapper in $reliabilityWrappers) { Stop-WrappedSupervisorFixture $wrapper }
        foreach ($supervisor in $reliabilitySupervisors) { Stop-SupervisorFixture $supervisor }
    }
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
