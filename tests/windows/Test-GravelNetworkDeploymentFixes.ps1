# Focused tests for GRAVEL Network deployment safety corrections:
# - B2 service-account identity, DataRoot access, and DPAPI credential checks.
# - B2 SeBatchLogonRight check before password-logon task registration.
# - B3 Visual C++ runtime DLL source, signature, architecture, version, and hash checks.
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
    $grantedPolicy = "[Unicode]`n[Version]`nsignature=`"`$CHICAGO`$`"`n[Privilege Rights]`nSeBatchLogonRight = *S-1-5-32-544,*$($script:current.Sid)`n"
    $missingPolicy = "[Unicode]`n[Version]`nsignature=`"`$CHICAGO`$`"`n[Privilege Rights]`nSeBatchLogonRight = *S-1-5-32-544,*S-1-5-32-551`n"
    $absentPolicy = "[Unicode]`n[Version]`nsignature=`"`$CHICAGO`$`"`n[Privilege Rights]`nSeServiceLogonRight = *S-1-5-18`n"
    Assert-True (Test-GravelSeBatchLogonRightInPolicy -PolicyText $grantedPolicy -ServiceSid $script:current.Sid) 'SeBatchLogonRight granted is detected by service SID'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $missingPolicy -ServiceSid $script:current.Sid)) 'SeBatchLogonRight missing is detected when only other accounts are listed'
    Assert-True (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $absentPolicy -ServiceSid $script:current.Sid)) 'missing SeBatchLogonRight policy line is treated as not granted'
    $batchGranted = Assert-GravelSeBatchLogonRight -ServiceAccount $script:current.Name -ServiceSid $script:current.Sid -PolicyText $grantedPolicy
    Assert-True ($batchGranted -eq $true) 'batch-logon check passes when SeBatchLogonRight is granted'
    Assert-Throws {
        Assert-GravelSeBatchLogonRight -ServiceAccount $script:current.Name -ServiceSid $script:current.Sid -PolicyText $missingPolicy
    } 'SeBatchLogonRight.*Local Security Policy' 'batch-logon check stops with administrator instructions when right is missing'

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
