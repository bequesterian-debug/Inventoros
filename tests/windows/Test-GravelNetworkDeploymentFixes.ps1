# Focused tests for GRAVEL Network deployment safety corrections:
# - B2 service-account identity, DataRoot access, and DPAPI credential checks.
# - B2 SeBatchLogonRight check before password-logon task registration, including group SIDs.
# - B3 Visual C++ runtime DLL source, signature, architecture, version, and hash checks.
# - DB_PASSWORD environment cleanup in Start-GravelNetwork.ps1.
# Uses temporary fixtures, the current test account, and copied signed system/repo
# DLLs. It does not register tasks, change live services, or use real credentials.

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$winDir = Join-Path $repoRoot 'deployment\windows'
. (Join-Path $winDir 'GravelNetworkCommon.ps1')

$script:passed = 0
$script:failed = 0
$script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-network-fixes-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $script:tmp | Out-Null
$script:current = Get-GravelCurrentWindowsIdentity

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

function Set-TestAcl {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [switch]$Directory,
        [string]$Rights = 'F'
    )
    $principal = '*' + $script:current.Sid
    $inherit = if ($Directory) { '(OI)(CI)' } else { '' }
    $grantSelf = $principal + ':' + $inherit + $Rights
    $grantSystem = 'SYSTEM:' + $inherit + 'F'
    & icacls.exe $Path '/inheritance:r' '/grant:r' $grantSelf $grantSystem '/Q' | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Test fixture ACL setup failed for $Path"
    }
}

function New-AccountFixture {
    param([string]$Name)
    $root = New-TestDir $Name
    $secrets = Join-Path $root 'Secrets'
    New-Item -ItemType Directory -Force -Path $secrets | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $root '.env'), "APP_ENV=production`nAPP_KEY=`"base64:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=`"`n", [System.Text.UTF8Encoding]::new($false))
    $appSecret = Join-Path $secrets 'postgres-password.xml'
    $backupSecret = Join-Path $secrets 'postgres-backup-password.xml'
    $maintSecret = Join-Path $secrets 'postgres-maintenance-password.xml'
    $fakeSecrets = @(
        @{ Path = $appSecret; Value = 'fixture-only-application-secret' },
        @{ Path = $backupSecret; Value = 'fixture-only-backup-secret' },
        @{ Path = $maintSecret; Value = 'fixture-only-maintenance-secret' }
    )
    foreach ($entry in $fakeSecrets) {
        $secure = ConvertTo-SecureString $entry.Value -AsPlainText -Force
        $secure | Export-Clixml -LiteralPath $entry.Path
        $secure = $null
    }
    $network = [ordered]@{
        database_host = '127.0.0.1'
        database_port = 5432
        database_name = 'gravel'
        database_user = 'gravel_app'
        password_file = $appSecret
        backup_database_user = 'gravel_backup'
        backup_password_file = $backupSecret
        maintenance_database_user = 'gravel_maint'
        maintenance_password_file = $maintSecret
        lan_url = 'https://gravel.home.arpa'
        tailscale_url = ''
        public_url = 'https://gravel.home.arpa'
    }
    [System.IO.File]::WriteAllText((Join-Path $root 'network.json'), ($network | ConvertTo-Json -Depth 5), [System.Text.UTF8Encoding]::new($false))
    Set-TestAcl -Path $root -Directory
    Set-TestAcl -Path $secrets -Directory
    foreach ($file in @('.env', 'network.json', 'Secrets\postgres-password.xml', 'Secrets\postgres-backup-password.xml', 'Secrets\postgres-maintenance-password.xml')) {
        Set-TestAcl -Path (Join-Path $root $file)
    }
    return [pscustomobject]@{
        DataRoot = $root
        Secrets = $secrets
        AppSecret = $appSecret
        BackupSecret = $backupSecret
        MaintSecret = $maintSecret
    }
}

function New-VcFixture {
    param(
        [string]$Name,
        [string]$SourceDirectory
    )
    $dir = New-TestDir $Name
    foreach ($dll in @($script:GravelVcRuntimeDlls)) {
        Copy-Item -LiteralPath (Join-Path $SourceDirectory $dll) -Destination (Join-Path $dir $dll) -Force
    }
    return $dir
}

$vcSource = Join-Path $repoRoot 'runtime\php'
$sys32 = Join-Path $env:SystemRoot 'System32'
$sysWow64 = Join-Path $env:SystemRoot 'SysWOW64'

try {
    Write-Host 'B2 service account and DPAPI safety:'
    $accountFixture = New-AccountFixture 'account-valid'

    $initialized = Get-GravelInitializedServiceAccount -DataRoot $accountFixture.DataRoot
    Assert-True ($initialized.Sid -eq $script:current.Sid) 'initialized service account is resolved from the protected DataRoot ACL'
    Assert-True ($initialized.Name -ieq $script:current.Name) 'initialized service account name matches the current account'

    $matched = Get-GravelInitializedServiceAccount -DataRoot $accountFixture.DataRoot -TaskAccount $script:current.Name
    Assert-True ($matched.Sid -eq $script:current.Sid) 'existing task account matching the initialized account is accepted'

    $captured = @(& { Assert-GravelRegisteringServiceAccount -DataRoot $accountFixture.DataRoot } *>&1)
    $capturedText = ($captured | ForEach-Object { [string]$_ }) -join "`n"
    $verified = @($captured | Where-Object { $_ -isnot [string] -and $_.PSObject.Properties['CredentialsVerified'] })[0]
    Assert-True ($null -ne $verified -and $verified.CredentialsVerified -eq 3) 'registering account verifies all three DPAPI PostgreSQL credentials'
    Assert-True ($capturedText -notmatch 'fixture-only-(application|backup|maintenance)-secret') 'credential verification never prints decrypted secrets'

    Assert-Throws {
        Get-GravelInitializedServiceAccount -DataRoot $accountFixture.DataRoot -TaskAccount 'NT AUTHORITY\SYSTEM'
    } 'does not match the initialized GRAVEL service account' 'existing task account mismatch is rejected safely'

    Assert-Throws {
        Assert-GravelCurrentAccountIsService -ServiceIdentity ([pscustomobject]@{ Name = 'OTHER\account'; Sid = 'S-1-5-32-545' })
    } 'Run Register-GravelNetworkService.ps1 under the initialized GRAVEL service account' 'wrong registering account is rejected safely'

    Assert-Throws {
        Assert-GravelRegisteringServiceAccount -DataRoot (Join-Path $script:tmp 'missing-data-root')
    } 'DataRoot was not found' 'missing DataRoot is rejected'

    $missingSecret = New-AccountFixture 'account-missing-secret'
    Remove-Item -LiteralPath $missingSecret.BackupSecret -Force
    Assert-Throws {
        Assert-GravelRegisteringServiceAccount -DataRoot $missingSecret.DataRoot
    } 'Encrypted backup PostgreSQL credential not found' 'missing DPAPI credential is rejected'

    $corruptSecret = New-AccountFixture 'account-corrupt-secret'
    [System.IO.File]::WriteAllText($corruptSecret.MaintSecret, '<Objs><S>not-a-dpapi-securestring</S></Objs>')
    Set-TestAcl -Path $corruptSecret.MaintSecret
    Assert-Throws {
        Assert-GravelRegisteringServiceAccount -DataRoot $corruptSecret.DataRoot
    } 'cannot decrypt the maintenance PostgreSQL credential' 'undecryptable DPAPI credential is rejected safely'

    $outsideSecret = New-AccountFixture 'account-outside-secret'
    $outsideFile = Join-Path $script:tmp 'outside-postgres-password.xml'
    [System.IO.File]::WriteAllText($outsideFile, '<Objs />')
    $outsideNetworkPath = Join-Path $outsideSecret.DataRoot 'network.json'
    $outsideNetwork = Get-Content -LiteralPath $outsideNetworkPath -Raw | ConvertFrom-Json
    $outsideNetwork.password_file = $outsideFile
    [System.IO.File]::WriteAllText($outsideNetworkPath, ($outsideNetwork | ConvertTo-Json -Depth 5), [System.Text.UTF8Encoding]::new($false))
    Set-TestAcl -Path $outsideNetworkPath
    Assert-Throws {
        Assert-GravelRegisteringServiceAccount -DataRoot $outsideSecret.DataRoot
    } 'outside DataRoot' 'DPAPI credential path outside DataRoot is rejected'

    $readOnlyRoot = New-AccountFixture 'account-readonly-root'
    Set-TestAcl -Path $readOnlyRoot.DataRoot -Directory -Rights 'RX'
    Assert-Throws {
        Assert-GravelRegisteringServiceAccount -DataRoot $readOnlyRoot.DataRoot
    } 'does not grant Modify or Full control' 'DataRoot without Modify or Full control is rejected'
    Set-TestAcl -Path $readOnlyRoot.DataRoot -Directory

    $registerText = Get-Content -LiteralPath (Join-Path $winDir 'Register-GravelNetworkService.ps1') -Raw
    $assertPos = $registerText.IndexOf('Assert-GravelRegisteringServiceAccount')
    $interactivePos = $registerText.IndexOf('if ($InteractiveOnly)')
    Assert-True ($assertPos -gt 0 -and $interactivePos -gt 0 -and $assertPos -lt $interactivePos) 'account safety check runs before the InteractiveOnly registration branch'
    Assert-True ($registerText -notmatch 'if\s*\(\s*-not\s+\$InteractiveOnly\s*\)\s*\{[^}]*Assert-GravelRegisteringServiceAccount') 'account safety check is not bypassed by InteractiveOnly'

    Write-Host 'B2 SeBatchLogonRight checks:'
    $currentGroupSids = @([System.Security.Principal.WindowsIdentity]::GetCurrent().Groups | ForEach-Object { $_.Value } | Where-Object { $_ } | Select-Object -Unique)
    $otherGroupSid = @('S-1-5-32-544','S-1-5-32-551','S-1-5-32-552','S-1-5-32-547','S-1-5-32-555','S-1-5-32-556','S-1-5-32-558','S-1-5-32-559','S-1-5-32-568','S-1-5-32-569') | Where-Object { $currentGroupSids -notcontains $_ -and $_ -ne $script:current.Sid } | Select-Object -First 1
    if (-not $otherGroupSid) { $otherGroupSid = 'S-1-5-21-4242424242-4242424242-4242424242-4242' }
    $grantGroupSid = @($currentGroupSids | Where-Object { $_ -ine $script:current.Sid }) | Select-Object -First 1
    if (-not $grantGroupSid) { throw 'Current Windows identity has no group SID for batch-logon group tests.' }
    $policyHeader = "[Unicode]`n[Version]`nsignature=`"`$CHICAGO`$`"`n[Privilege Rights]`n"
    $grantedPolicy = $policyHeader + "SeBatchLogonRight = *S-1-5-32-544,*$($script:current.Sid)`n"
    $missingPolicy = $policyHeader + "SeBatchLogonRight = *$otherGroupSid`n"
    $absentPolicy = $policyHeader + "SeServiceLogonRight = *S-1-5-18`n"
    $groupGrantedPolicy = $policyHeader + "SeBatchLogonRight = *$grantGroupSid`n"
    $groupDeniedPolicy = $policyHeader + "SeBatchLogonRight = *$grantGroupSid`nSeDenyBatchLogonRight = *$($script:current.Sid)`n"
    $directGrantedPolicy = $policyHeader + "SeBatchLogonRight = *$($script:current.Sid)`n"
    $malformedDenySidPolicy = $policyHeader + "SeBatchLogonRight = *$($script:current.Sid)`nSeDenyBatchLogonRight = *S-1-5-21-not-a-sid`n"
    $unresolvedDenyName = "$env:COMPUTERNAME\GravelMissingAccount-$([guid]::NewGuid().ToString('N'))"
    $unresolvedDenyNamePolicy = $policyHeader + "SeBatchLogonRight = *$($script:current.Sid)`nSeDenyBatchLogonRight = *$unresolvedDenyName`n"
    $malformedDenyLinePolicy = $policyHeader + "SeBatchLogonRight = *$($script:current.Sid)`nSeDenyBatchLogonRight *S-1-5-18`n"
    $groupDenyOverridesDirectAllowPolicy = $policyHeader + "SeBatchLogonRight = *$($script:current.Sid)`nSeDenyBatchLogonRight = *$grantGroupSid`n"
    $malformedAllowSidPolicy = $policyHeader + "SeBatchLogonRight = *S-1-5-21-not-a-sid`n"
    $malformedAllowLinePolicy = $policyHeader + "SeBatchLogonRight *$($script:current.Sid)`n"
    $otherTokenDirectAllowPolicy = $policyHeader + "SeBatchLogonRight = *$otherGroupSid`n"
    Assert-True (Test-GravelSeBatchLogonRightInPolicy -PolicyText $grantedPolicy -ServiceSid $script:current.Sid) 'SeBatchLogonRight granted is detected by service SID'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $missingPolicy -ServiceSid $script:current.Sid)) 'SeBatchLogonRight missing is detected when only other accounts are listed'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $absentPolicy -ServiceSid $script:current.Sid)) 'missing SeBatchLogonRight policy line is treated as not granted'
    Assert-True (Test-GravelSeBatchLogonRightInPolicy -PolicyText $groupGrantedPolicy -ServiceSid $script:current.Sid) 'SeBatchLogonRight granted through a Windows group SID is detected'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $groupDeniedPolicy -ServiceSid $script:current.Sid)) 'SeDenyBatchLogonRight for the account overrides a group-granted right'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $malformedDenySidPolicy -ServiceSid $script:current.Sid)) 'malformed SeDenyBatchLogonRight SID fails closed'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $unresolvedDenyNamePolicy -ServiceSid $script:current.Sid)) 'unresolved SeDenyBatchLogonRight account name fails closed'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $malformedDenyLinePolicy -ServiceSid $script:current.Sid)) 'malformed SeDenyBatchLogonRight policy line fails closed'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $groupDenyOverridesDirectAllowPolicy -ServiceSid $script:current.Sid)) 'group-based SeDenyBatchLogonRight overrides a direct allow'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText '' -ServiceSid $script:current.Sid)) 'empty policy data fails closed'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText "   `n" -ServiceSid $script:current.Sid)) 'blank policy data fails closed'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $malformedAllowSidPolicy -ServiceSid $script:current.Sid)) 'malformed SeBatchLogonRight SID fails closed'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $malformedAllowLinePolicy -ServiceSid $script:current.Sid)) 'malformed SeBatchLogonRight policy line fails closed'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $groupGrantedPolicy -ServiceSid $otherGroupSid)) 'group-granted right fails closed when group membership cannot be verified'
    $badGroupIdentity = [pscustomobject]@{
        User = [System.Security.Principal.SecurityIdentifier]::new($script:current.Sid)
        Groups = @('not-a-security-identifier')
    }
    $incompleteGroupInfo = ConvertTo-GravelServiceAccountGroupSidInfo -Identity $badGroupIdentity -ServiceSid $script:current.Sid
    Assert-True ($incompleteGroupInfo.IsCurrentToken -and -not $incompleteGroupInfo.Complete) 'malformed group SID makes group enumeration incomplete'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $directGrantedPolicy -ServiceSid $script:current.Sid -GroupSidInfo $incompleteGroupInfo)) 'incomplete group SID enumeration fails closed even when direct allow exists'
    $missingGroupsIdentity = [pscustomobject]@{
        User = [System.Security.Principal.SecurityIdentifier]::new($script:current.Sid)
        Groups = $null
    }
    $missingGroupInfo = ConvertTo-GravelServiceAccountGroupSidInfo -Identity $missingGroupsIdentity -ServiceSid $script:current.Sid
    Assert-True ($missingGroupInfo.IsCurrentToken -and -not $missingGroupInfo.Complete) 'missing group data makes group enumeration incomplete'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $directGrantedPolicy -ServiceSid $script:current.Sid -GroupSidInfo $missingGroupInfo)) 'missing group data fails closed even when direct allow exists'
    $otherTokenIdentity = [pscustomobject]@{
        User = [System.Security.Principal.SecurityIdentifier]::new($script:current.Sid)
        Groups = @('not-a-security-identifier')
    }
    $otherTokenInfo = ConvertTo-GravelServiceAccountGroupSidInfo -Identity $otherTokenIdentity -ServiceSid $otherGroupSid
    Assert-True (-not $otherTokenInfo.IsCurrentToken -and $otherTokenInfo.Complete -and @($otherTokenInfo.Sids).Count -eq 0) 'non-current SID keeps the direct-SID-only restriction'
    Assert-True (Test-GravelSeBatchLogonRightInPolicy -PolicyText $otherTokenDirectAllowPolicy -ServiceSid $otherGroupSid -GroupSidInfo $otherTokenInfo) 'direct allow still works for a non-current SID with trusted deny data'
    $batchGranted = Assert-GravelSeBatchLogonRight -ServiceAccount $script:current.Name -ServiceSid $script:current.Sid -PolicyText $grantedPolicy
    Assert-True ($batchGranted -eq $true) 'batch-logon check passes when SeBatchLogonRight is granted'
    $batchGroupGranted = Assert-GravelSeBatchLogonRight -ServiceAccount $script:current.Name -ServiceSid $script:current.Sid -PolicyText $groupGrantedPolicy
    Assert-True ($batchGroupGranted -eq $true) 'batch-logon check passes when SeBatchLogonRight is granted through a group SID'
    Assert-Throws {
        Assert-GravelSeBatchLogonRight -ServiceAccount $script:current.Name -ServiceSid $script:current.Sid -PolicyText $missingPolicy
    } 'SeBatchLogonRight.*Local Security Policy' 'batch-logon check stops with administrator instructions when right is missing'

    Write-Host 'DB_PASSWORD environment cleanup:'
    $fixtureSecretValue = 'fixture-db-password-value'
    $fixtureSecret = ConvertTo-SecureString $fixtureSecretValue -AsPlainText -Force
    $cmdPath = Join-Path $env:SystemRoot 'System32\cmd.exe'
    try {
        Set-GravelDbPasswordEnvironment -SecurePassword $fixtureSecret
        Assert-True ($env:DB_PASSWORD -eq $fixtureSecretValue) 'DB_PASSWORD is set in the process environment only by the scoped helper'
        $secretChild = (& $cmdPath /d /c 'if defined DB_PASSWORD (echo set) else (echo clear)' | Out-String).Trim()
        Assert-True ($secretChild -eq 'set') 'the intended child process can read DB_PASSWORD from the environment'
        Clear-GravelDbPasswordEnvironment
        Assert-True ([string]::IsNullOrEmpty($env:DB_PASSWORD) -and [string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable('DB_PASSWORD', 'Process'))) 'DB_PASSWORD is removed from the current process environment'
        $plainChild = (& $cmdPath /d /c 'if defined DB_PASSWORD (echo set) else (echo clear)' | Out-String).Trim()
        Assert-True ($plainChild -eq 'clear') 'unrelated child processes started after cleanup do not inherit DB_PASSWORD'
        [Environment]::SetEnvironmentVariable('DB_PASSWORD', 'stale-fixture-secret', 'Process')
        Clear-GravelDbPasswordEnvironment
        Assert-True ([string]::IsNullOrEmpty($env:DB_PASSWORD) -and [string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable('DB_PASSWORD', 'Process'))) 'Clear helper removes a stale DB_PASSWORD set through .NET'
        Clear-GravelDbPasswordEnvironment
        Assert-True ([string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable('DB_PASSWORD', 'Process'))) 'Clear helper succeeds when DB_PASSWORD is already unset'
    } finally {
        Clear-GravelDbPasswordEnvironment
    }

    $startScriptPath = Join-Path $winDir 'Start-GravelNetwork.ps1'
    $startText = Get-Content -LiteralPath $startScriptPath -Raw
    $startTokens = $null
    $startParseErrors = $null
    $startAst = [System.Management.Automation.Language.Parser]::ParseFile($startScriptPath, [ref]$startTokens, [ref]$startParseErrors)
    Assert-True ($null -ne $startAst -and @($startParseErrors).Count -eq 0) 'Start-GravelNetwork.ps1 parses without errors'
    $directAssignments = @($startAst.FindAll({
        param($node)
        if ($node -isnot [System.Management.Automation.Language.AssignmentStatementAst]) { return $false }
        return ($node.Left.Extent.Text -match '(?i)^\$env:DB_PASSWORD$')
    }, $true))
    Assert-True ($directAssignments.Count -eq 0) 'Start script never assigns DB_PASSWORD directly; the helper owns the environment variable'
    $commandNodes = @($startAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true))
    $setCalls = @($commandNodes | Where-Object { $_.GetCommandName() -eq 'Set-GravelDbPasswordEnvironment' })
    $clearCalls = @($commandNodes | Where-Object { $_.GetCommandName() -eq 'Clear-GravelDbPasswordEnvironment' })
    Assert-True ($setCalls.Count -eq 1) 'Start script sets DB_PASSWORD only for the database preflight check; the supervisor owns php-cgi credentials'
    $tryNodes = @($startAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.TryStatementAst] }, $true))
    $innermostScopes = @()
    $allProtected = $true
    foreach ($setCall in $setCalls) {
        $containing = @($tryNodes | Where-Object {
            $null -ne $_.Finally -and
            $_.Body.Extent.StartOffset -le $setCall.Extent.StartOffset -and
            $setCall.Extent.EndOffset -le $_.Body.Extent.EndOffset
        } | Sort-Object { $_.Body.Extent.EndOffset - $_.Body.Extent.StartOffset })
        $innermost = $containing | Select-Object -First 1
        if ($null -eq $innermost) { $allProtected = $false; continue }
        $innermostScopes += $innermost.Body.Extent.Text
        $finallyCommands = @($innermost.Finally.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true))
        if (@($finallyCommands | Where-Object { $_.GetCommandName() -eq 'Clear-GravelDbPasswordEnvironment' }).Count -lt 1) {
            $allProtected = $false
        }
    }
    Assert-True $allProtected 'each DB_PASSWORD set call has an immediate finally block that clears it'
    $scopeText = $innermostScopes -join "`n"
    Assert-True ($scopeText -match 'Set-GravelDbPasswordEnvironment' -and $scopeText -match '& \$phpCliPath \$tempCheckScript \$AppRoot') 'database preflight check receives DB_PASSWORD inside its scoped try block'
    $watchScriptPath = Join-Path $winDir 'Watch-GravelPhpCgi.ps1'
    $watchTokens = $null
    $watchParseErrors = $null
    $watchAst = [System.Management.Automation.Language.Parser]::ParseFile($watchScriptPath, [ref]$watchTokens, [ref]$watchParseErrors)
    Assert-True ($null -ne $watchAst -and @($watchParseErrors).Count -eq 0) 'Watch-GravelPhpCgi.ps1 parses without errors'
    $watchText = Get-Content -LiteralPath $watchScriptPath -Raw
    Assert-True ($watchText.Contains('$env:PHP_FCGI_MAX_REQUESTS = ''50000''')) 'supervisor uses a large supported PHP_FCGI_MAX_REQUESTS limit'
    $watchSetCalls = @($watchAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Set-GravelDbPasswordEnvironment' }, $true))
    Assert-True ($watchSetCalls.Count -eq 1) 'supervisor sets DB_PASSWORD only around the php-cgi start call'
    Assert-True ($watchText -match 'Start-Process -FilePath \$phpCgiPath') 'supervisor starts php-cgi with the scoped DPAPI credential'
    Assert-True ($watchText -match 'Set-GravelDbPasswordEnvironment' -and $watchText -match 'Clear-GravelDbPasswordEnvironment') 'supervisor clears DB_PASSWORD after launching php-cgi'
    $topLevelTry = @($startAst.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.TryStatementAst] -and $null -ne $_.Finally })
    $topLevelFinallyClears = $false
    foreach ($tryNode in $topLevelTry) {
        $finallyCommands = @($tryNode.Finally.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true))
        if (@($finallyCommands | Where-Object { $_.GetCommandName() -eq 'Clear-GravelDbPasswordEnvironment' }).Count -gt 0) { $topLevelFinallyClears = $true }
    }
    Assert-True $topLevelFinallyClears 'Start script top-level finally clears DB_PASSWORD on every failure and exit path'
    $firstClearIndex = $startText.IndexOf('Clear-GravelDbPasswordEnvironment')
    $firstChildIndex = $startText.IndexOf('& $phpCliPath -r')
    Assert-True ($firstClearIndex -ge 0 -and $firstChildIndex -gt $firstClearIndex) 'stale DB_PASSWORD is cleared before the first child process starts'

    Write-Host 'B3 Visual C++ runtime integrity:'
    $validVc = Assert-GravelVcRuntimeDirectory -Directory $vcSource
    Assert-True ($validVc.Version -eq $script:GravelVcRuntimeApprovedVersion) 'valid Microsoft-signed x64 VC++ runtime set reports approved version'
    Assert-True (@($validVc.Dlls).Count -eq 3 -and $validVc.Sha256['msvcp140.dll'] -eq $script:GravelVcRuntimePinnedSha256['msvcp140.dll']) 'valid VC++ runtime set verifies all three pinned hashes'

    $fixtureDir = New-VcFixture 'vc-valid' $vcSource
    $selected = Resolve-GravelVcRuntimeSourceDirectory -RequestedDirectory $fixtureDir -SourceRoot $repoRoot
    Assert-True ($selected -ieq $fixtureDir) 'explicit VC++ runtime source directory is selected as one trusted directory'
    $selectedDefault = Resolve-GravelVcRuntimeSourceDirectory -RequestedDirectory '' -SourceRoot $repoRoot
    Assert-True ($selectedDefault -ieq [System.IO.Path]::GetFullPath($vcSource)) 'default VC++ runtime source selects runtime\php as one directory'
    $validFixtureResult = Assert-GravelVcRuntimeDirectory -Directory $fixtureDir
    Assert-True ($validFixtureResult.Files.Count -eq 3) 'valid VC++ DLL fixture directory passes integrity validation'

    $missingFixture = New-VcFixture 'vc-missing' $vcSource
    Remove-Item -LiteralPath (Join-Path $missingFixture 'vcruntime140_1.dll') -Force
    Assert-Throws {
        Assert-GravelVcRuntimeDirectory -Directory $missingFixture
    } 'missing from the trusted source directory' 'missing VC++ DLL fixture is rejected'

    $partialSourceRoot = New-TestDir 'vc-partial-source'
    $partialRuntimePhp = Join-Path $partialSourceRoot 'runtime\php'
    New-Item -ItemType Directory -Force -Path $partialRuntimePhp | Out-Null
    Copy-Item -LiteralPath (Join-Path $vcSource 'msvcp140.dll') -Destination (Join-Path $partialRuntimePhp 'msvcp140.dll') -Force
    $partialSelected = Resolve-GravelVcRuntimeSourceDirectory -RequestedDirectory '' -SourceRoot $partialSourceRoot
    Assert-True ($partialSelected -ieq [System.IO.Path]::GetFullPath($partialRuntimePhp)) 'partial runtime\php is selected as one directory instead of mixing sources'
    Assert-Throws {
        Assert-GravelVcRuntimeDirectory -Directory $partialSelected
    } 'vcruntime140.dll.*missing from the trusted source directory' 'partial VC++ source directory fails closed without falling back to another directory'

    $unsignedFixture = New-VcFixture 'vc-unsigned' $vcSource
    [System.IO.File]::WriteAllText((Join-Path $unsignedFixture 'msvcp140.dll'), 'not a signed DLL')
    Assert-Throws {
        Assert-GravelVcRuntimeDirectory -Directory $unsignedFixture
    } 'not validly Authenticode-signed by Microsoft' 'unsigned VC++ DLL fixture is rejected'

    $x86Source = Join-Path $sysWow64 'msvcp140.dll'
    if (-not (Test-Path -LiteralPath $x86Source -PathType Leaf)) {
        $x86Source = Join-Path $sysWow64 'kernel32.dll'
    }
    $wrongArchFixture = New-VcFixture 'vc-wrong-arch' $vcSource
    Copy-Item -LiteralPath $x86Source -Destination (Join-Path $wrongArchFixture 'msvcp140.dll') -Force
    Assert-Throws {
        Assert-GravelVcRuntimeDirectory -Directory $wrongArchFixture
    } 'not x64' 'x86 Microsoft-signed VC++ DLL fixture is rejected'

    $wrongVersionFixture = New-VcFixture 'vc-wrong-version' $vcSource
    Copy-Item -LiteralPath (Join-Path $sys32 'kernel32.dll') -Destination (Join-Path $wrongVersionFixture 'msvcp140.dll') -Force
    Assert-Throws {
        Assert-GravelVcRuntimeDirectory -Directory $wrongVersionFixture
    } 'is not the approved version' 'Microsoft-signed x64 DLL with unapproved version is rejected'

    $wrongHashFixture = New-VcFixture 'vc-wrong-hash' $vcSource
    Copy-Item -LiteralPath (Join-Path $vcSource 'vcruntime140.dll') -Destination (Join-Path $wrongHashFixture 'msvcp140.dll') -Force
    Assert-Throws {
        Assert-GravelVcRuntimeDirectory -Directory $wrongHashFixture
    } 'does not match the pinned hash' 'Microsoft-signed x64 approved-version DLL with unexpected hash is rejected'
} finally {
    if (Test-Path -LiteralPath $script:tmp) {
        $accountDirs = @(Get-ChildItem -LiteralPath $script:tmp -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'account-*' })
        foreach ($dir in $accountDirs) {
            & icacls.exe $dir.FullName '/grant' ('*' + $script:current.Sid + ':(OI)(CI)F') '/Q' 2>$null | Out-Null
            foreach ($item in @(Get-ChildItem -LiteralPath $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue)) {
                & icacls.exe $item.FullName '/grant' ('*' + $script:current.Sid + ':F') '/Q' 2>$null | Out-Null
            }
        }
        Remove-Item -LiteralPath $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "Network deployment fix tests: Passed=$($script:passed), Failed=$($script:failed)"
if ($script:failed -gt 0) {
    exit 1
}
Write-Host 'ALL PASSED'
exit 0
