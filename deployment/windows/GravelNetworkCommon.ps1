# Shared safety checks for GRAVEL Network deployment scripts.
# This file is dot-sourced by Register-GravelNetworkService.ps1,
# Build-GravelNetworkPackage.ps1, and Test-GravelNetworkPackage.ps1.

$script:GravelNetworkCommonDirectory = $PSScriptRoot
$script:GravelVcRuntimeDlls = @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')
$script:GravelVcRuntimeApprovedVersion = '14.52.37029.0'
$script:GravelVcRuntimePinnedSha256 = @{
    'msvcp140.dll'        = '59d325227321d52b9a523ea401ce6787a5d59f78229a0ff3a6f124e5d3445685'
    'vcruntime140.dll'    = 'eb1ee979bf02324712346e5bdbfc59c785388bc50d18cc2688aae4b0734915a0'
    'vcruntime140_1.dll'  = 'a14b4a42a2c6df04d6d53a8340816023d953406f7f3d94996c7cab30c414ff63'
}

function Assert-GravelVersionString {
    param(
        [AllowNull()][AllowEmptyString()][string]$Version,
        [string]$Label = 'GRAVEL version'
    )
    if ([string]::IsNullOrWhiteSpace($Version)) {
        throw "$Label is empty."
    }
    if ($Version -cnotmatch '^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$') {
        throw "$Label is not a valid version: '$Version'."
    }
    return $Version
}

function Read-GravelVersionFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "GRAVEL_VERSION file is missing: $Path"
    }
    try {
        $text = [System.IO.File]::ReadAllText($Path)
    } catch {
        throw "Could not read GRAVEL_VERSION file: $Path"
    }
    return (Assert-GravelVersionString -Version $text.Trim() -Label 'GRAVEL_VERSION file')
}

function Assert-GravelPackageVersion {
    param(
        [Parameter(Mandatory = $true)][string]$VersionFilePath,
        [AllowNull()]$Manifest
    )
    $version = Read-GravelVersionFile -Path $VersionFilePath
    if ($null -eq $Manifest) {
        throw 'Package manifest is missing.'
    }
    $property = $Manifest.PSObject.Properties['package_version']
    if ($null -eq $property) {
        throw 'Package manifest is missing package_version.'
    }
    $value = $property.Value
    if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string]$value)) {
        throw 'Package manifest package_version is empty.'
    }
    $manifestVersion = Assert-GravelVersionString -Version ([string]$value) -Label 'Package manifest package_version'
    if ($manifestVersion -cne $version) {
        throw "Package manifest package_version '$manifestVersion' does not match GRAVEL_VERSION '$version'."
    }
    return $version
}

function Set-GravelDbPasswordEnvironment {
    param([Parameter(Mandatory = $true)][System.Security.SecureString]$SecurePassword)
    Clear-GravelDbPasswordEnvironment
    $pointer = [IntPtr]::Zero
    try {
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($SecurePassword)
        $env:DB_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    } finally {
        if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
    }
}

function Clear-GravelDbPasswordEnvironment {
    try {
        [Environment]::SetEnvironmentVariable('DB_PASSWORD', $null, 'Process')
    } finally {
        Remove-Item Env:\DB_PASSWORD -ErrorAction SilentlyContinue
    }
}

function ConvertTo-GravelSidValue {
    param([Parameter(Mandatory = $true)]$IdentityReference)
    if ($IdentityReference -is [System.Security.Principal.SecurityIdentifier]) {
        return $IdentityReference.Value
    }
    return $IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
}

function Resolve-GravelAccountIdentity {
    param(
        [Parameter(Mandatory = $true)][string]$Account,
        [string]$Label = 'GRAVEL service account'
    )
    if ([string]::IsNullOrWhiteSpace($Account)) {
        throw "Could not resolve $Label because the account name is empty."
    }
    try {
        if ($Account -match '^S-1-') {
            $sid = [System.Security.Principal.SecurityIdentifier]::new($Account)
            $name = $sid.Translate([System.Security.Principal.NTAccount]).Value
        } else {
            $sid = [System.Security.Principal.NTAccount]::new($Account).Translate([System.Security.Principal.SecurityIdentifier])
            $name = $sid.Translate([System.Security.Principal.NTAccount]).Value
        }
    } catch {
        throw "Could not resolve $Label '$Account'."
    }
    return [pscustomobject]@{ Name = $name; Sid = $sid.Value }
}

function Get-GravelCurrentWindowsIdentity {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    return [pscustomobject]@{ Name = $identity.Name; Sid = $identity.User.Value }
}

function Get-GravelScheduledTaskAccount {
    param([string]$TaskName)
    if ([string]::IsNullOrWhiteSpace($TaskName)) { return '' }
    if (-not (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue)) { return '' }
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($task -and $task.Principal -and -not [string]::IsNullOrWhiteSpace([string]$task.Principal.UserId)) {
        return [string]$task.Principal.UserId
    }
    return ''
}

function Get-GravelInitializedServiceAccount {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [string]$TaskAccount
    )
    $DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
    if (-not (Test-Path -LiteralPath $DataRoot -PathType Container)) {
        throw "GRAVEL DataRoot was not found: $DataRoot. Run Initialize-GravelNetwork.ps1 under the GRAVEL service account to initialize the network profile."
    }
    $networkConfigPath = Join-Path $DataRoot 'network.json'
    if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
        throw "GRAVEL network profile is missing: $networkConfigPath. Run Initialize-GravelNetwork.ps1 under the GRAVEL service account to initialize the network profile."
    }
    $secretsPath = Join-Path $DataRoot 'Secrets'
    $aclPath = if (Test-Path -LiteralPath $secretsPath -PathType Container) { $secretsPath } else { $DataRoot }
    try {
        $acl = Get-Acl -LiteralPath $aclPath
    } catch {
        $current = Get-GravelCurrentWindowsIdentity
        throw "Cannot read the GRAVEL data ACL at '$aclPath' as '$($current.Name)'. Run the GRAVEL workflow under the initialized GRAVEL service account."
    }
    if (-not $acl.AreAccessRulesProtected) {
        throw "GRAVEL data ACL inheritance is enabled at '$aclPath'. Run Initialize-GravelNetwork.ps1 -Resume under the GRAVEL service account to restore the restricted ACL."
    }
    $systemSid = [System.Security.Principal.SecurityIdentifier]::new([System.Security.Principal.WellKnownSidType]::LocalSystemSid, $null).Value
    $serviceSids = New-Object System.Collections.Generic.List[string]
    foreach ($rule in @($acl.Access)) {
        if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { continue }
        if ($rule.IsInherited) { continue }
        try {
            $ruleSid = ConvertTo-GravelSidValue $rule.IdentityReference
        } catch {
            throw "Could not resolve an ACL entry on '$aclPath'. Repair the GRAVEL data ACL with Initialize-GravelNetwork.ps1 -Resume under the GRAVEL service account."
        }
        if ($ruleSid -eq $systemSid) { continue }
        if (-not $serviceSids.Contains($ruleSid)) { $serviceSids.Add($ruleSid) }
    }
    if ($serviceSids.Count -ne 1) {
        throw "Cannot establish the initialized GRAVEL service account from '$aclPath'. Expected exactly one non-SYSTEM account, but found $($serviceSids.Count). Repair the DataRoot ACL with Initialize-GravelNetwork.ps1 -Resume under the GRAVEL service account."
    }
    $serviceIdentity = Resolve-GravelAccountIdentity -Account $serviceSids[0] -Label 'initialized GRAVEL service account'
    if (-not [string]::IsNullOrWhiteSpace($TaskAccount)) {
        $taskIdentity = Resolve-GravelAccountIdentity -Account $TaskAccount -Label 'existing server task account'
        if ($taskIdentity.Sid -ne $serviceIdentity.Sid) {
            throw "Existing server task account '$($taskIdentity.Name)' does not match the initialized GRAVEL service account '$($serviceIdentity.Name)' that owns DataRoot and the DPAPI secrets. Refusing to continue. Run the workflow under '$($serviceIdentity.Name)', update the task account, or repair the profile with Initialize-GravelNetwork.ps1 -Resume."
        }
    }
    return $serviceIdentity
}

function Get-GravelAclServiceIdentity {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try { $acl = Get-Acl -LiteralPath $Path } catch { return $null }
    if (-not $acl.AreAccessRulesProtected) { return $null }
    $systemSid = [System.Security.Principal.SecurityIdentifier]::new([System.Security.Principal.WellKnownSidType]::LocalSystemSid, $null).Value
    $sids = New-Object System.Collections.Generic.List[string]
    foreach ($rule in @($acl.Access)) {
        if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { continue }
        if ($rule.IsInherited) { return $null }
        try { $ruleSid = ConvertTo-GravelSidValue $rule.IdentityReference } catch { return $null }
        if ($ruleSid -eq $systemSid) { continue }
        if (-not $sids.Contains($ruleSid)) { $sids.Add($ruleSid) }
    }
    if ($sids.Count -ne 1) { return $null }
    try { return (Resolve-GravelAccountIdentity -Account $sids[0] -Label 'initialized GRAVEL service account') } catch { return $null }
}

function Resolve-GravelNetworkInitializationAccount {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [string]$TaskName = 'GRAVEL-Network-Server',
        [string]$RequestedAccount,
        [string]$Caller = 'Initialize-GravelNetwork.ps1'
    )
    $DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
    $taskAccount = Get-GravelScheduledTaskAccount -TaskName $TaskName
    $secretsPath = Join-Path $DataRoot 'Secrets'
    $aclAnchor = if (Test-Path -LiteralPath $secretsPath -PathType Container) {
        $secretsPath
    } elseif (Test-Path -LiteralPath $DataRoot -PathType Container) {
        $DataRoot
    } else {
        $null
    }
    $existingAclIdentity = if ($aclAnchor) { Get-GravelAclServiceIdentity -Path $aclAnchor } else { $null }
    $requestedIdentity = $null
    if (-not [string]::IsNullOrWhiteSpace($RequestedAccount)) {
        $requestedIdentity = Resolve-GravelAccountIdentity -Account $RequestedAccount -Label 'requested GRAVEL service account'
    }
    $targetIdentity = $null
    if (-not [string]::IsNullOrWhiteSpace($taskAccount)) {
        $taskIdentity = Resolve-GravelAccountIdentity -Account $taskAccount -Label 'existing server task account'
        if ($existingAclIdentity -and $existingAclIdentity.Sid -ne $taskIdentity.Sid) {
            throw "Existing server task account '$($taskIdentity.Name)' does not match the initialized GRAVEL service account '$($existingAclIdentity.Name)' that owns DataRoot and the DPAPI secrets. Refusing to continue. Nothing was changed."
        }
        if ($requestedIdentity -and $requestedIdentity.Sid -ne $taskIdentity.Sid) {
            throw "Requested GRAVEL service account '$($requestedIdentity.Name)' does not match the existing server task account '$($taskIdentity.Name)'. Refusing to change DataRoot or DPAPI ownership. Nothing was changed."
        }
        $targetIdentity = $taskIdentity
    } elseif ($existingAclIdentity) {
        if ($requestedIdentity -and $requestedIdentity.Sid -ne $existingAclIdentity.Sid) {
            throw "Requested GRAVEL service account '$($requestedIdentity.Name)' does not match the initialized GRAVEL service account '$($existingAclIdentity.Name)' that owns DataRoot and the DPAPI secrets. Refusing to change DataRoot or DPAPI ownership. Nothing was changed."
        }
        $targetIdentity = $existingAclIdentity
    } elseif ($requestedIdentity) {
        $targetIdentity = $requestedIdentity
    } else {
        $targetIdentity = Get-GravelCurrentWindowsIdentity
    }
    $current = Get-GravelCurrentWindowsIdentity
    if ($current.Sid -ne $targetIdentity.Sid) {
        throw "Run $Caller under the GRAVEL service account '$($targetIdentity.Name)'. DPAPI encrypted credentials are tied to the Windows account that creates them, and DataRoot is granted only to that account and SYSTEM. Current account: '$($current.Name)'. Nothing was changed."
    }
    return $targetIdentity
}

function Assert-GravelCurrentAccountIsService {
    param([Parameter(Mandatory = $true)]$ServiceIdentity)
    $current = Get-GravelCurrentWindowsIdentity
    if ($current.Sid -ne $ServiceIdentity.Sid) {
        throw "Run Register-GravelNetworkService.ps1 under the initialized GRAVEL service account '$($ServiceIdentity.Name)'. Current account: '$($current.Name)'. DPAPI encrypted PostgreSQL credentials and DataRoot belong to that Windows account. Nothing was registered."
    }
    return $current
}

function Assert-GravelAclGrantsServiceAccess {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$ServiceSid,
        [Parameter(Mandatory = $true)][string]$Label
    )
    $acl = Get-Acl -LiteralPath $Path
    if (-not $acl.AreAccessRulesProtected) {
        throw "$Label ACL at '$Path' allows permission inheritance. Run Initialize-GravelNetwork.ps1 -Resume under the GRAVEL service account before registering the server task."
    }
    $modify = [System.Security.AccessControl.FileSystemRights]::Modify
    foreach ($rule in @($acl.Access)) {
        if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { continue }
        if ($rule.IsInherited) { continue }
        try {
            $ruleSid = ConvertTo-GravelSidValue $rule.IdentityReference
        } catch {
            continue
        }
        if ($ruleSid -ne $ServiceSid) { continue }
        if (($rule.FileSystemRights -band $modify) -eq $modify) {
            return $true
        }
    }
    throw "$Label ACL at '$Path' does not grant Modify or Full control to the GRAVEL service account. Run Initialize-GravelNetwork.ps1 -Resume under the GRAVEL service account before registering the server task."
}

function Assert-GravelDataRootAccess {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [Parameter(Mandatory = $true)]$ServiceIdentity
    )
    $DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
    if (-not (Test-Path -LiteralPath $DataRoot -PathType Container)) {
        throw "GRAVEL DataRoot was not found: $DataRoot. Nothing was registered."
    }
    [void](Assert-GravelAclGrantsServiceAccess -Path $DataRoot -ServiceSid $ServiceIdentity.Sid -Label 'DataRoot')
    $secretsPath = Join-Path $DataRoot 'Secrets'
    if (-not (Test-Path -LiteralPath $secretsPath -PathType Container)) {
        throw "GRAVEL Secrets folder was not found: $secretsPath. Run Initialize-GravelNetwork.ps1 under the GRAVEL service account before registering the server task."
    }
    [void](Assert-GravelAclGrantsServiceAccess -Path $secretsPath -ServiceSid $ServiceIdentity.Sid -Label 'Secrets')
    try {
        [void](Get-ChildItem -LiteralPath $DataRoot -Force -ErrorAction Stop)
        [void](Get-Content -LiteralPath (Join-Path $DataRoot 'network.json') -Raw -ErrorAction Stop)
        if (Test-Path -LiteralPath (Join-Path $DataRoot '.env') -PathType Leaf) {
            [void](Get-Content -LiteralPath (Join-Path $DataRoot '.env') -Raw -ErrorAction Stop)
        }
    } catch {
        throw "The current account cannot access DataRoot '$DataRoot' or its GRAVEL profile files. Run Register-GravelNetworkService.ps1 under the initialized GRAVEL service account. Nothing was registered."
    }
    return $true
}

function Assert-GravelPostgresCredentialsDecryptable {
    param([Parameter(Mandatory = $true)][string]$DataRoot)
    $DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
    $rootPrefix = $DataRoot.TrimEnd('\') + '\'
    $networkConfigPath = Join-Path $DataRoot 'network.json'
    try {
        $network = Get-Content -LiteralPath $networkConfigPath -Raw -ErrorAction Stop | ConvertFrom-Json
    } catch {
        throw "GRAVEL network profile could not be read: $networkConfigPath. Run Register-GravelNetworkService.ps1 under the GRAVEL service account. Nothing was registered."
    }
    if ($null -eq $network) {
        throw "GRAVEL network profile is empty: $networkConfigPath. Nothing was registered."
    }
    $secretDefinitions = @(
        @{ Label = 'application PostgreSQL'; Property = 'password_file'; Default = 'Secrets\postgres-password.xml' },
        @{ Label = 'backup PostgreSQL'; Property = 'backup_password_file'; Default = 'Secrets\postgres-backup-password.xml' },
        @{ Label = 'maintenance PostgreSQL'; Property = 'maintenance_password_file'; Default = 'Secrets\postgres-maintenance-password.xml' }
    )
    $verified = 0
    $current = Get-GravelCurrentWindowsIdentity
    foreach ($definition in $secretDefinitions) {
        $configured = ''
        if ($network.PSObject.Properties[$definition.Property]) {
            $configured = [string]$network.($definition.Property)
        }
        if ([string]::IsNullOrWhiteSpace($configured)) {
            $configured = Join-Path $DataRoot $definition.Default
        }
        $credentialPath = [System.IO.Path]::GetFullPath($configured)
        if (-not $credentialPath.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "The $($definition.Label) credential path is outside DataRoot: $credentialPath. Nothing was registered."
        }
        if (-not (Test-Path -LiteralPath $credentialPath -PathType Leaf)) {
            throw "Encrypted $($definition.Label) credential not found: $credentialPath. Run the GRAVEL setup and role scripts under the service account before registering the server task."
        }
        try {
            $secret = Import-Clixml -LiteralPath $credentialPath -ErrorAction Stop
        } catch {
            throw "Current account '$($current.Name)' cannot decrypt the $($definition.Label) credential '$credentialPath'. Run Register-GravelNetworkService.ps1 under the initialized GRAVEL service account that owns the DPAPI secret. Nothing was registered."
        }
        if ($secret -isnot [System.Security.SecureString]) {
            throw "The $($definition.Label) credential '$credentialPath' is not a DPAPI protected SecureString. Repair it under the GRAVEL service account before registering the server task."
        }
        if ($secret.Length -lt 1) {
            throw "The $($definition.Label) credential '$credentialPath' is empty. Repair it under the GRAVEL service account before registering the server task."
        }
        $secret = $null
        $verified++
    }
    return $verified
}

function Assert-GravelRegisteringServiceAccount {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [string]$TaskAccount
    )
    $serviceIdentity = Get-GravelInitializedServiceAccount -DataRoot $DataRoot -TaskAccount $TaskAccount
    [void](Assert-GravelCurrentAccountIsService -ServiceIdentity $serviceIdentity)
    [void](Assert-GravelDataRootAccess -DataRoot $DataRoot -ServiceIdentity $serviceIdentity)
    $credentialCount = Assert-GravelPostgresCredentialsDecryptable -DataRoot $DataRoot
    return [pscustomobject]@{
        Name = $serviceIdentity.Name
        Sid = $serviceIdentity.Sid
        CredentialsVerified = $credentialCount
    }
}

function Get-GravelBatchLogonRightPolicyText {
    $tempFile = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-user-rights-' + [guid]::NewGuid().ToString('N') + '.inf')
    try {
        $secedit = Join-Path $env:SystemRoot 'System32\secedit.exe'
        $output = @(& $secedit /export /cfg $tempFile /areas USER_RIGHTS 2>&1)
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tempFile -PathType Leaf)) {
            throw "Could not read the local user-rights policy with secedit.exe. Run Register-GravelNetworkService.ps1 from elevated PowerShell so SeBatchLogonRight can be verified before the server task is registered. $($output -join ' ')"
        }
        return (Get-Content -LiteralPath $tempFile -Raw)
    } finally {
        if (Test-Path -LiteralPath $tempFile) {
            Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
        }
    }
}

function ConvertTo-GravelServiceAccountGroupSidInfo {
    param(
        $Identity,
        [Parameter(Mandatory = $true)][string]$ServiceSid
    )
    $info = [pscustomobject]@{
        IsCurrentToken = $false
        Complete = $false
        Sids = [string[]]@()
    }
    if ($null -eq $Identity -or $null -eq $Identity.User -or [string]::IsNullOrWhiteSpace([string]$Identity.User.Value)) {
        # The current logon token is unavailable, so group trust cannot be evaluated.
        return $info
    }
    if ([string]$Identity.User.Value -ine $ServiceSid) {
        # Group membership can only be proven for the current logon token.
        # Preserve the direct-SID-only restriction for every other SID.
        $info.IsCurrentToken = $false
        $info.Complete = $true
        return $info
    }
    $info.IsCurrentToken = $true
    $sids = New-Object System.Collections.Generic.List[string]
    $complete = $true
    try {
        if ($null -eq $Identity.Groups) {
            $complete = $false
        } else {
            foreach ($group in @($Identity.Groups)) {
                if ($null -eq $group) { $complete = $false; continue }
                try {
                    $sid = ConvertTo-GravelSidValue $group
                } catch {
                    $complete = $false
                    continue
                }
                if ([string]::IsNullOrWhiteSpace($sid)) { $complete = $false; continue }
                if (-not $sids.Contains($sid)) { $sids.Add($sid) }
            }
        }
    } catch {
        $complete = $false
    }
    $info.Complete = $complete
    $info.Sids = [string[]]$sids.ToArray()
    return $info
}

function Get-GravelServiceAccountGroupSidInfo {
    param([Parameter(Mandatory = $true)][string]$ServiceSid)
    $identity = $null
    try {
        $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    } catch {
        $identity = $null
    }
    return ConvertTo-GravelServiceAccountGroupSidInfo -Identity $identity -ServiceSid $ServiceSid
}

function Get-GravelServiceAccountGroupSids {
    param([Parameter(Mandatory = $true)][string]$ServiceSid)
    $info = Get-GravelServiceAccountGroupSidInfo -ServiceSid $ServiceSid
    if (-not $info.IsCurrentToken -or -not $info.Complete) { return [string[]]@() }
    return [string[]]$info.Sids
}

function Get-GravelPolicySidEntries {
    param(
        [string]$PolicyText,
        [Parameter(Mandatory = $true)][string]$RightName
    )
    $sids = New-Object System.Collections.Generic.List[string]
    $complete = $true
    if ([string]::IsNullOrWhiteSpace($PolicyText)) {
        return [pscustomobject]@{ Sids = [string[]]@(); Complete = $true }
    }
    $assignmentPattern = '^\s*' + [regex]::Escape($RightName) + '\s*=\s*(?<value>.*)$'
    $mentionPattern = '\b' + [regex]::Escape($RightName) + '\b'
    foreach ($line in ($PolicyText -split '\r?\n')) {
        if ($line -match $assignmentPattern) {
            $value = $Matches['value']
            foreach ($entry in $value.Split(',')) {
                $raw = $entry.Trim()
                if ([string]::IsNullOrWhiteSpace($raw)) { continue }
                $token = $raw
                if ($token.StartsWith('*')) { $token = $token.Substring(1).Trim() }
                if ([string]::IsNullOrWhiteSpace($token)) {
                    $complete = $false
                    continue
                }
                try {
                    if ($token -match '^S-1-') {
                        $entrySid = [System.Security.Principal.SecurityIdentifier]::new($token).Value
                    } else {
                        $entrySid = [System.Security.Principal.NTAccount]::new($token).Translate([System.Security.Principal.SecurityIdentifier]).Value
                    }
                } catch {
                    $complete = $false
                    continue
                }
                if ([string]::IsNullOrWhiteSpace($entrySid)) {
                    $complete = $false
                    continue
                }
                if (-not $sids.Contains($entrySid)) {
                    $sids.Add($entrySid)
                }
            }
        } elseif ($line -match $mentionPattern) {
            # A line that names the right but is not a well-formed "Right = value" entry is malformed.
            $complete = $false
        }
    }
    return [pscustomobject]@{ Sids = [string[]]$sids.ToArray(); Complete = $complete }
}

function Test-GravelSeBatchLogonRightInPolicy {
    param(
        [string]$PolicyText,
        [Parameter(Mandatory = $true)][string]$ServiceSid,
        $GroupSidInfo
    )
    if ([string]::IsNullOrWhiteSpace($PolicyText)) { return $false }
    $expectedSid = $ServiceSid
    try {
        if ($expectedSid -match '^S-1-') {
            $expectedSid = [System.Security.Principal.SecurityIdentifier]::new($expectedSid).Value
        } else {
            $expectedSid = [System.Security.Principal.NTAccount]::new($expectedSid).Translate([System.Security.Principal.SecurityIdentifier]).Value
        }
    } catch {
        return $false
    }
    if ([string]::IsNullOrWhiteSpace($expectedSid)) { return $false }
    if ($null -eq $GroupSidInfo) {
        $GroupSidInfo = Get-GravelServiceAccountGroupSidInfo -ServiceSid $expectedSid
    }
    if ($null -eq $GroupSidInfo -or -not $GroupSidInfo.Complete) {
        # Incomplete group enumeration makes deny evaluation untrustworthy: fail closed.
        return $false
    }
    $effectiveSids = New-Object System.Collections.Generic.List[string]
    $effectiveSids.Add($expectedSid)
    foreach ($groupSid in @($GroupSidInfo.Sids)) {
        if (-not [string]::IsNullOrWhiteSpace($groupSid) -and -not $effectiveSids.Contains($groupSid)) {
            $effectiveSids.Add($groupSid)
        }
    }
    $denyEntries = Get-GravelPolicySidEntries -PolicyText $PolicyText -RightName 'SeDenyBatchLogonRight'
    if (-not $denyEntries.Complete) { return $false }
    foreach ($denySid in @($denyEntries.Sids)) {
        foreach ($sid in $effectiveSids) {
            if ($denySid -ieq $sid) { return $false }
        }
    }
    $allowEntries = Get-GravelPolicySidEntries -PolicyText $PolicyText -RightName 'SeBatchLogonRight'
    if (-not $allowEntries.Complete) { return $false }
    foreach ($allowSid in @($allowEntries.Sids)) {
        foreach ($sid in $effectiveSids) {
            if ($allowSid -ieq $sid) { return $true }
        }
    }
    return $false
}

function Assert-GravelSeBatchLogonRight {
    param(
        [string]$ServiceAccount,
        [string]$ServiceSid,
        [string]$PolicyText
    )
    if ([string]::IsNullOrWhiteSpace($ServiceSid)) {
        $identity = Resolve-GravelAccountIdentity -Account $ServiceAccount -Label 'GRAVEL service account'
        $ServiceSid = $identity.Sid
        if ([string]::IsNullOrWhiteSpace($ServiceAccount)) { $ServiceAccount = $identity.Name }
    }
    if ([string]::IsNullOrWhiteSpace($ServiceAccount)) {
        $identity = Resolve-GravelAccountIdentity -Account $ServiceSid
        $ServiceAccount = $identity.Name
    }
    if ([string]::IsNullOrWhiteSpace($PolicyText)) {
        $PolicyText = Get-GravelBatchLogonRightPolicyText
    }
    if (-not (Test-GravelSeBatchLogonRightInPolicy -PolicyText $PolicyText -ServiceSid $ServiceSid)) {
        throw "Windows account '$ServiceAccount' does not have the 'Log on as a batch job' user right (SeBatchLogonRight), directly or through a Windows group membership. The password-logon server task requires this right, and GRAVEL will not weaken the task to interactive logon. An administrator must grant SeBatchLogonRight to '$ServiceAccount' in Local Security Policy (Local Policies > User Rights Assignment > Log on as a batch job) or with secedit.exe on the shop computer. Sign out and back in (or reboot) if the right was just granted, then re-run Register-GravelNetworkService.ps1 elevated without -InteractiveOnly. Nothing was registered."
    }
    return $true
}

function Get-GravelPeMachine {
    param([Parameter(Mandatory = $true)][string]$Path)
    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    try {
        $reader = New-Object System.IO.BinaryReader($stream)
        try {
            if ($stream.Length -lt 64) { throw "PE file is too small: $Path" }
            if ($reader.ReadUInt16() -ne 0x5A4D) { throw "PE file is missing the MZ header: $Path" }
            $stream.Position = 0x3C
            $peOffset = $reader.ReadUInt32()
            if (($peOffset + 6) -gt $stream.Length) { throw "PE header offset is outside the file: $Path" }
            $stream.Position = $peOffset
            if ($reader.ReadUInt32() -ne 0x00004550) { throw "PE file is missing the PE signature: $Path" }
            return [uint16]$reader.ReadUInt16()
        } finally {
            $reader.Dispose()
        }
    } finally {
        $stream.Dispose()
    }
}

function Assert-GravelVcRuntimeDll {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$DllName
    )
    $Path = [System.IO.Path]::GetFullPath($Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Visual C++ runtime DLL '$DllName' is missing: $Path. All three DLLs must come from one trusted directory."
    }
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.Name -ine $DllName) {
        throw "Visual C++ runtime DLL path '$Path' does not have the expected file name '$DllName'."
    }
    try {
        $signature = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
    } catch {
        throw "Could not read the Authenticode signature of Visual C++ runtime DLL '$DllName' at '$Path'."
    }
    if ($signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
        throw "Visual C++ runtime DLL '$DllName' is not validly Authenticode-signed by Microsoft (status: $($signature.Status))."
    }
    if ($null -eq $signature.SignerCertificate) {
        throw "Visual C++ runtime DLL '$DllName' has no signer certificate."
    }
    if ($signature.SignerCertificate.Subject -notmatch '(?i)(^|,\s*)O=Microsoft Corporation(,|$)') {
        throw "Visual C++ runtime DLL '$DllName' is not signed by Microsoft Corporation. Signer: $($signature.SignerCertificate.Subject)"
    }
    try {
        $machine = Get-GravelPeMachine -Path $Path
    } catch {
        throw "Visual C++ runtime DLL '$DllName' is not a valid PE file: $($_.Exception.Message)"
    }
    if ($machine -ne 0x8664) {
        throw "Visual C++ runtime DLL '$DllName' is not x64 (PE machine 0x$($machine.ToString('X4')))."
    }
    $versionInfo = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
    $version = '{0}.{1}.{2}.{3}' -f $versionInfo.FileMajorPart, $versionInfo.FileMinorPart, $versionInfo.FileBuildPart, $versionInfo.FilePrivatePart
    if ($version -ne $script:GravelVcRuntimeApprovedVersion) {
        throw "Visual C++ runtime DLL '$DllName' version $version is not the approved version $($script:GravelVcRuntimeApprovedVersion)."
    }
    $actualHash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    $expectedHash = [string]$script:GravelVcRuntimePinnedSha256[$DllName]
    if ([string]::IsNullOrWhiteSpace($expectedHash)) {
        throw "No pinned SHA-256 hash is configured for Visual C++ runtime DLL '$DllName'."
    }
    if ($actualHash -ne $expectedHash) {
        throw "Visual C++ runtime DLL '$DllName' SHA-256 $actualHash does not match the pinned hash $expectedHash."
    }
    return [pscustomobject]@{
        Name = $DllName
        Path = $Path
        Version = $version
        Machine = $machine
        Sha256 = $actualHash
        SignerSubject = $signature.SignerCertificate.Subject
    }
}

function Resolve-GravelVcRuntimeSourceDirectory {
    param(
        [string]$RequestedDirectory,
        [Parameter(Mandatory = $true)][string]$SourceRoot
    )
    if (-not [string]::IsNullOrWhiteSpace($RequestedDirectory)) {
        $requested = [System.IO.Path]::GetFullPath($RequestedDirectory)
        if (-not (Test-Path -LiteralPath $requested -PathType Container)) {
            throw "Visual C++ runtime directory was not found: $requested"
        }
        return $requested
    }
    $runtimePhp = [System.IO.Path]::GetFullPath((Join-Path $SourceRoot 'runtime\php'))
    $hasAny = $false
    foreach ($dll in $script:GravelVcRuntimeDlls) {
        if (Test-Path -LiteralPath (Join-Path $runtimePhp $dll) -PathType Leaf) { $hasAny = $true; break }
    }
    if ($hasAny) {
        return $runtimePhp
    }
    $system32 = [System.IO.Path]::GetFullPath((Join-Path $env:SystemRoot 'System32'))
    if (-not (Test-Path -LiteralPath $system32 -PathType Container)) {
        throw "Visual C++ runtime directory was not found: $system32"
    }
    return $system32
}

function Assert-GravelVcRuntimeDirectory {
    param([Parameter(Mandatory = $true)][string]$Directory)
    $Directory = [System.IO.Path]::GetFullPath($Directory)
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        throw "Visual C++ runtime source directory was not found: $Directory. All three DLLs must come from one trusted directory."
    }
    $hashes = [ordered]@{}
    $files = @()
    foreach ($dll in $script:GravelVcRuntimeDlls) {
        $path = Join-Path $Directory $dll
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "Visual C++ runtime DLL '$dll' is missing from the trusted source directory: $Directory. All three DLLs must come from this one directory; do not mix DLLs from different directories."
        }
        $info = Assert-GravelVcRuntimeDll -Path $path -DllName $dll
        $hashes[$dll] = $info.Sha256
        $files += $info
    }
    return [pscustomobject]@{
        Directory = $Directory
        Version = $script:GravelVcRuntimeApprovedVersion
        Dlls = @($script:GravelVcRuntimeDlls)
        Sha256 = $hashes
        Files = $files
    }
}

function Test-GravelNetworkProtectedInstallPath {
    param([Parameter(Mandatory = $true)][string]$RelativePath)
    $normalized = $RelativePath.Replace('\', '/').Trim('/')
    if ([string]::IsNullOrWhiteSpace($normalized)) { return $false }
    $segments = @($normalized.Split('/'))
    foreach ($segment in $segments) {
        if ($segment -ieq 'storage' -or $segment -ieq 'Secrets' -or $segment -ieq 'Backups') { return $true }
        if ($segment -imatch '^\.env(\.|$)') { return $true }
    }
    $leaf = $segments[$segments.Length - 1]
    if ($leaf -imatch '\.sqlite3?(-wal|-shm|-journal)?$') { return $true }
    if ($leaf -imatch '^postgres(-[A-Za-z0-9_-]+)?-password\.xml$') { return $true }
    return $false
}

function Invoke-GravelNetworkRobocopy {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)][string]$Mode,
        [Parameter(Mandatory = $true)][string]$Label
    )
    $robocopy = (Get-Command robocopy.exe -ErrorAction Stop).Source
    $excludeDirs = @('.git', 'node_modules', 'tests', 'e2e', 'storage', 'Secrets', 'Backups')
    $excludeFiles = @('.env', '.env.*', '*.sqlite', '*.sqlite3', '*.sqlite-wal', '*.sqlite-shm', '*.sqlite-journal', 'postgres-password.xml', 'postgres-*-password.xml')
    $args = @($Source, $Destination, $Mode, '/XJ', '/R:2', '/W:1', '/XD') + $excludeDirs + @('/XF') + $excludeFiles + @('/NFL', '/NDL', '/NJH', '/NJS', '/NP')
    & $robocopy @args | Out-Null
    if ($LASTEXITCODE -ge 8) {
        throw "$Label failed with robocopy exit code $LASTEXITCODE."
    }
}

function Test-GravelNetworkSnapshotExcludedPath {
    param([Parameter(Mandatory = $true)][string]$RelativePath)
    $normalized = $RelativePath.Replace('\', '/').Trim('/')
    if ([string]::IsNullOrWhiteSpace($normalized)) { return $true }
    if (Test-GravelNetworkProtectedInstallPath -RelativePath $normalized) { return $true }
    foreach ($segment in @($normalized.Split('/'))) {
        if ($segment -ieq '.git' -or $segment -ieq 'node_modules' -or $segment -ieq 'tests' -or $segment -ieq 'e2e') { return $true }
    }
    return $false
}

function Get-GravelNetworkApplicationFileHashes {
    param([Parameter(Mandatory = $true)][string]$Root)
    $root = [System.IO.Path]::GetFullPath($Root).TrimEnd('\')
    if (-not (Test-Path -LiteralPath $root -PathType Container)) {
        throw "Application folder was not found: $root"
    }
    $prefix = $root + '\'
    $hashes = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($root)
    while ($stack.Count -gt 0) {
        $current = $stack.Pop()
        foreach ($item in @(Get-ChildItem -LiteralPath $current -Force -ErrorAction Stop)) {
            if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            $relative = $item.FullName.Substring($prefix.Length).Replace('\', '/')
            if (Test-GravelNetworkSnapshotExcludedPath -RelativePath $relative) { continue }
            if ($item.PSIsContainer) { $stack.Push($item.FullName); continue }
            $hash = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
            $hashes[$relative] = $hash
        }
    }
    return [pscustomobject]@{ Root = $root; Files = $hashes }
}

function Assert-GravelNetworkInstallSnapshotComplete {
    param(
        [Parameter(Mandatory = $true)][string]$Snapshot,
        [Parameter(Mandatory = $true)][string]$InstallRoot
    )
    $Snapshot = [System.IO.Path]::GetFullPath($Snapshot)
    if (-not (Test-Path -LiteralPath $Snapshot -PathType Container)) {
        throw 'Rollback snapshot verification failed: snapshot folder is missing.'
    }
    $snapshotHashes = (Get-GravelNetworkApplicationFileHashes -Root $Snapshot).Files
    $installHashes = (Get-GravelNetworkApplicationFileHashes -Root $InstallRoot).Files
    foreach ($entry in $installHashes.GetEnumerator()) {
        if (-not $snapshotHashes.ContainsKey($entry.Key)) {
            throw "Rollback snapshot verification failed: snapshot is incomplete and is missing '$($entry.Key)'."
        }
        if ($snapshotHashes[$entry.Key] -ne $entry.Value) {
            throw "Rollback snapshot verification failed: hash mismatch for '$($entry.Key)'."
        }
    }
    foreach ($entry in $snapshotHashes.GetEnumerator()) {
        if (-not $installHashes.ContainsKey($entry.Key)) {
            throw "Rollback snapshot verification failed: snapshot contains unexpected file '$($entry.Key)'."
        }
        if ($installHashes[$entry.Key] -ne $entry.Value) {
            throw "Rollback snapshot verification failed: hash mismatch for '$($entry.Key)'."
        }
    }
    return $true
}

function Test-GravelNetworkStorageJunction {
    param(
        [Parameter(Mandatory = $true)][string]$JunctionPath,
        [Parameter(Mandatory = $true)][string]$ExpectedTarget
    )
    $junctionPath = [System.IO.Path]::GetFullPath($JunctionPath)
    $expectedTarget = [System.IO.Path]::GetFullPath($ExpectedTarget)
    $item = Get-Item -LiteralPath $junctionPath -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) {
        $parent = Split-Path -Parent $junctionPath
        $leaf = Split-Path -Leaf $junctionPath
        if ($parent -and (Test-Path -LiteralPath $parent -PathType Container)) {
            $existing = @(Get-ChildItem -LiteralPath $parent -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ieq $leaf })
            if ($existing.Count -gt 0) { $item = $existing[0] }
        }
    }
    if ($null -eq $item) {
        return [pscustomobject]@{ State = 'Missing'; Exists = $false; Valid = $false }
    }
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0 -or -not $item.LinkType -or $item.LinkType -ine 'Junction') {
        return [pscustomobject]@{ State = 'Unexpected'; Exists = $true; Valid = $false }
    }
    $targets = @($item.Target | ForEach-Object { [System.IO.Path]::GetFullPath([string]$_) })
    if ($targets -notcontains $expectedTarget) {
        return [pscustomobject]@{ State = 'Unexpected'; Exists = $true; Valid = $false }
    }
    return [pscustomobject]@{ State = 'Valid'; Exists = $true; Valid = $true }
}

function Install-GravelNetworkStorageJunction {
    param(
        [Parameter(Mandatory = $true)][string]$JunctionPath,
        [Parameter(Mandatory = $true)][string]$TargetPath
    )
    $junctionPath = [System.IO.Path]::GetFullPath($JunctionPath)
    $targetPath = [System.IO.Path]::GetFullPath($TargetPath)
    $state = Test-GravelNetworkStorageJunction -JunctionPath $junctionPath -ExpectedTarget $targetPath
    if ($state.State -eq 'Unexpected') {
        throw "Refusing to replace an existing public storage path that is not the GRAVEL network junction: $junctionPath"
    }
    New-Item -ItemType Directory -Force -Path $targetPath | Out-Null
    if ($state.Valid) { return $false }
    try {
        New-Item -ItemType Junction -Path $junctionPath -Target $targetPath -ErrorAction Stop | Out-Null
    } catch {
        $after = Test-GravelNetworkStorageJunction -JunctionPath $junctionPath -ExpectedTarget $targetPath
        if ($after.Valid) {
            try { [System.IO.Directory]::Delete($junctionPath, $false) } catch { }
        }
        throw
    }
    return $true
}

function Copy-GravelNetworkInstallSnapshot {
    param(
        [Parameter(Mandatory = $true)][string]$InstallRoot,
        [Parameter(Mandatory = $true)][string]$Destination
    )
    $InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot)
    $Destination = [System.IO.Path]::GetFullPath($Destination)
    if (Test-Path -LiteralPath $Destination) {
        throw "Rollback snapshot folder already exists: $Destination"
    }
    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    Invoke-GravelNetworkRobocopy -Source $InstallRoot -Destination $Destination -Mode '/E' -Label 'Rollback snapshot copy'
    return $Destination
}

function Restore-GravelNetworkInstallSnapshot {
    param(
        [Parameter(Mandatory = $true)][string]$Snapshot,
        [Parameter(Mandatory = $true)][string]$InstallRoot
    )
    if ([string]::IsNullOrWhiteSpace($Snapshot) -or -not (Test-Path -LiteralPath $Snapshot -PathType Container)) {
        throw "Rollback snapshot is missing: $Snapshot"
    }
    Invoke-GravelNetworkRobocopy -Source $Snapshot -Destination $InstallRoot -Mode '/MIR' -Label 'Rollback snapshot restore'
    return $true
}

function Remove-GravelNetworkStaleFiles {
    param(
        [Parameter(Mandatory = $true)][string]$InstallRoot,
        [Parameter(Mandatory = $true)][string]$ManifestPath
    )
    $installRoot = [System.IO.Path]::GetFullPath($InstallRoot).TrimEnd('\')
    $prefix = $installRoot + '\'
    if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
        throw "Installed runtime manifest is missing: $ManifestPath"
    }
    $manifest = Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json
    if ($null -eq $manifest -or $null -eq $manifest.files) {
        throw "Installed runtime manifest is invalid: $ManifestPath"
    }
    $allowedPaths = @{}
    $allowedPaths['runtime/manifest.json'] = $true
    foreach ($entry in @($manifest.files)) {
        if ($null -eq $entry -or -not $entry.path) { continue }
        $relative = ([string]$entry.path).Replace('\', '/').TrimStart('/')
        if ([string]::IsNullOrWhiteSpace($relative)) { continue }
        $allowedPaths[$relative.ToLowerInvariant()] = $true
    }
    $installableDirs = @('app', 'bootstrap', 'config', 'database', 'deployment', 'lang', 'plugins', 'public', 'resources', 'routes', 'runtime', 'vendor')
    $removed = New-Object System.Collections.Generic.List[string]
    foreach ($dir in $installableDirs) {
        $top = Join-Path $installRoot $dir
        if (-not (Test-Path -LiteralPath $top -PathType Container)) { continue }
        $topItem = Get-Item -LiteralPath $top -Force
        if (($topItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
        if (Test-GravelNetworkProtectedInstallPath $dir) { continue }
        $stack = New-Object System.Collections.Generic.Stack[string]
        $stack.Push($top)
        while ($stack.Count -gt 0) {
            $current = $stack.Pop()
            foreach ($item in @(Get-ChildItem -LiteralPath $current -Force -ErrorAction Stop)) {
                $relative = $item.FullName.Substring($prefix.Length).Replace('\', '/')
                if (Test-GravelNetworkProtectedInstallPath $relative) { continue }
                if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                if ($item.PSIsContainer) {
                    $stack.Push($item.FullName)
                    continue
                }
                if ($allowedPaths.ContainsKey($relative.ToLowerInvariant())) { continue }
                Remove-Item -LiteralPath $item.FullName -Force -ErrorAction Stop
                $removed.Add($relative)
            }
        }
    }
    return [string[]]$removed.ToArray()
}

function Install-GravelNetworkFiles {
    param(
        [Parameter(Mandatory = $true)][string]$SourceRoot,
        [Parameter(Mandatory = $true)][string]$InstallRoot,
        [Parameter(Mandatory = $true)][string]$ValidatorPath,
        [switch]$Resume,
        [string]$StorageJunctionPath,
        [string]$StorageJunctionTarget
    )
    $SourceRoot = [System.IO.Path]::GetFullPath($SourceRoot)
    $InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot)
    $ValidatorPath = [System.IO.Path]::GetFullPath($ValidatorPath)
    if (-not (Test-Path -LiteralPath $ValidatorPath -PathType Leaf)) {
        throw "Package validator not found: $ValidatorPath"
    }
    $manageStorageJunction = $false
    if (-not [string]::IsNullOrWhiteSpace($StorageJunctionPath) -or -not [string]::IsNullOrWhiteSpace($StorageJunctionTarget)) {
        if ([string]::IsNullOrWhiteSpace($StorageJunctionPath) -or [string]::IsNullOrWhiteSpace($StorageJunctionTarget)) {
            throw 'Both StorageJunctionPath and StorageJunctionTarget must be supplied together.'
        }
        $StorageJunctionPath = [System.IO.Path]::GetFullPath($StorageJunctionPath)
        $StorageJunctionTarget = [System.IO.Path]::GetFullPath($StorageJunctionTarget)
        $storageJunctionState = Test-GravelNetworkStorageJunction -JunctionPath $StorageJunctionPath -ExpectedTarget $StorageJunctionTarget
        if ($storageJunctionState.State -eq 'Unexpected') {
            throw "Refusing to replace an existing public storage path that is not the GRAVEL network junction: $StorageJunctionPath"
        }
        $manageStorageJunction = $true
    }
    New-Item -ItemType Directory -Force -Path $InstallRoot | Out-Null
    if (-not $Resume) {
        Invoke-GravelNetworkRobocopy -Source $SourceRoot -Destination $InstallRoot -Mode '/E' -Label 'GRAVEL network package copy'
        & $ValidatorPath -PackageRoot $InstallRoot
        if ($manageStorageJunction) {
            [void](Install-GravelNetworkStorageJunction -JunctionPath $StorageJunctionPath -TargetPath $StorageJunctionTarget)
        }
        return
    }
    $rollbackRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-network-rollback-' + [guid]::NewGuid().ToString('N'))
    $keepRollback = $false
    try {
        [void](Copy-GravelNetworkInstallSnapshot -InstallRoot $InstallRoot -Destination $rollbackRoot)
        [void](Assert-GravelNetworkInstallSnapshotComplete -Snapshot $rollbackRoot -InstallRoot $InstallRoot)
        try {
            Invoke-GravelNetworkRobocopy -Source $SourceRoot -Destination $InstallRoot -Mode '/E' -Label 'GRAVEL network package copy'
            [void](Remove-GravelNetworkStaleFiles -InstallRoot $InstallRoot -ManifestPath (Join-Path $InstallRoot 'runtime\manifest.json'))
            & $ValidatorPath -PackageRoot $InstallRoot
            if ($manageStorageJunction) {
                [void](Install-GravelNetworkStorageJunction -JunctionPath $StorageJunctionPath -TargetPath $StorageJunctionTarget)
            }
        } catch {
            $failure = $_.Exception.Message
            try {
                [void](Restore-GravelNetworkInstallSnapshot -Snapshot $rollbackRoot -InstallRoot $InstallRoot)
            } catch {
                $restoreFailure = $_.Exception.Message
                $keepRollback = $true
                throw "GRAVEL network package update failed and previous application files could not be restored: $failure Snapshot kept at '$rollbackRoot' for manual recovery. Restore error: $restoreFailure"
            }
            throw "GRAVEL network package update failed; previous application files were restored: $failure"
        }
    } finally {
        if (-not $keepRollback -and (Test-Path -LiteralPath $rollbackRoot)) {
            Remove-Item -LiteralPath $rollbackRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function ConvertTo-GravelCanonicalListenerAddress {
    param([string]$Address)
    $value = ([string]$Address).Trim()
    if ($value.StartsWith('[') -and $value.EndsWith(']')) {
        $value = $value.Substring(1, $value.Length - 2)
    }
    if ($value -match '(?i)^::ffff:(127\.0\.0\.1)$') {
        return $Matches[1]
    }
    return $value
}

function ConvertFrom-GravelNetstatListenerLines {
    param(
        [Parameter(Mandatory = $true)][int]$Port,
        [AllowEmptyCollection()][string[]]$Lines = @()
    )
    $entries = New-Object System.Collections.Generic.List[object]
    foreach ($line in @($Lines)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line -notmatch '(?i)^\s*TCP\s+(?<local>\S+)\s+(?<foreign>\S+)\s+(?<state>\S+)\s+(?<pid>\d+)\s*$') { continue }
        $local = $Matches['local']
        $foreign = $Matches['foreign']
        $state = $Matches['state']
        $owningProcess = 0
        if (-not [int]::TryParse($Matches['pid'], [ref]$owningProcess)) { continue }
        # The Windows state word is localized. A listening socket has no foreign peer.
        $isListening = ($state -ieq 'LISTENING') -or ($foreign -match '^(?:0\.0\.0\.0|\[::\]|\[::ffff:0\.0\.0\.0\]|::):0$')
        if (-not $isListening) { continue }
        $rawAddress = ''
        $localPort = 0
        if ($local.StartsWith('[')) {
            $separator = $local.LastIndexOf(']:')
            if ($separator -lt 1) { continue }
            $rawAddress = $local.Substring(1, $separator - 1)
            if (-not [int]::TryParse($local.Substring($separator + 2), [ref]$localPort)) { continue }
        } else {
            $separator = $local.LastIndexOf(':')
            if ($separator -lt 1) { continue }
            $rawAddress = $local.Substring(0, $separator)
            if (-not [int]::TryParse($local.Substring($separator + 1), [ref]$localPort)) { continue }
        }
        if ($localPort -ne $Port) { continue }
        $entries.Add([pscustomobject]@{
            Port = $Port
            Address = (ConvertTo-GravelCanonicalListenerAddress $rawAddress)
            RawAddress = $rawAddress
            OwningProcess = $owningProcess
        })
    }
    return @($entries.ToArray())
}

function Get-GravelTcpListenerEntries {
    param([Parameter(Mandatory = $true)][int]$Port)
    $entries = New-Object System.Collections.Generic.List[object]
    $useFallback = $true
    if (Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue) {
        try {
            foreach ($connection in @(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction Stop)) {
                $rawAddress = [string]$connection.LocalAddress
                $entries.Add([pscustomobject]@{
                    Port = $Port
                    Address = (ConvertTo-GravelCanonicalListenerAddress $rawAddress)
                    RawAddress = $rawAddress
                    OwningProcess = [int]$connection.OwningProcess
                })
            }
            $useFallback = $false
        } catch {
            $useFallback = $true
        }
    }
    if ($useFallback) {
        $lines = @()
        foreach ($protocol in @('tcp', 'tcpv6')) {
            try { $lines += @(& netstat.exe -ano -p $protocol 2>$null) } catch { }
        }
        foreach ($entry in @(ConvertFrom-GravelNetstatListenerLines -Port $Port -Lines $lines)) {
            $entries.Add($entry)
        }
    }
    return @($entries.ToArray())
}

function Get-GravelListenerReadiness {
    param(
        [Parameter(Mandatory = $true)][int]$Port,
        [int]$ExpectedProcessId = 0,
        [AllowNull()][object[]]$Listeners
    )
    if (-not $PSBoundParameters.ContainsKey('Listeners')) {
        $Listeners = @(Get-GravelTcpListenerEntries -Port $Port)
    }
    $entries = @($Listeners | Where-Object {
        if ($null -eq $_) { return $false }
        if ($_.PSObject.Properties['Port'] -and [int]$_.Port -ne $Port) { return $false }
        return $true
    })
    if ($entries.Count -eq 0) {
        return [pscustomobject]@{
            Ready = $false
            Reason = 'Absent'
            Port = $Port
            ExpectedProcessId = $ExpectedProcessId
            Listeners = @()
            Message = "No TCP listener is bound on port $Port (expected 127.0.0.1:$Port)."
        }
    }
    $nonLoopback = @($entries | Where-Object {
        $address = ConvertTo-GravelCanonicalListenerAddress ([string]$_.Address)
        return ($address -ne '127.0.0.1')
    })
    if ($nonLoopback.Count -gt 0) {
        $observed = ($nonLoopback | ForEach-Object { "$($_.Address):$Port (PID $($_.OwningProcess))" }) -join ', '
        return [pscustomobject]@{
            Ready = $false
            Reason = 'NonLoopback'
            Port = $Port
            ExpectedProcessId = $ExpectedProcessId
            Listeners = $entries
            Message = "Port $Port has a listener that is not bound exclusively to 127.0.0.1: $observed."
        }
    }
    if ($ExpectedProcessId -gt 0) {
        $wrongOwner = @($entries | Where-Object { [int]$_.OwningProcess -ne $ExpectedProcessId })
        if ($wrongOwner.Count -gt 0) {
            $observed = ($wrongOwner | ForEach-Object { "$($_.Address):$Port (PID $($_.OwningProcess))" }) -join ', '
            return [pscustomobject]@{
                Ready = $false
                Reason = 'WrongOwner'
                Port = $Port
                ExpectedProcessId = $ExpectedProcessId
                Listeners = $entries
                Message = "Port $Port is owned by a different process than the launched PID ${ExpectedProcessId}: $observed."
            }
        }
    }
    return [pscustomobject]@{
        Ready = $true
        Reason = 'Ready'
        Port = $Port
        ExpectedProcessId = $ExpectedProcessId
        Listeners = $entries
        Message = "Port $Port is bound exclusively to 127.0.0.1 and owned by PID $ExpectedProcessId."
    }
}

function Format-GravelListenerState {
    param(
        [Parameter(Mandatory = $true)][int]$Port,
        [int]$ExpectedProcessId = 0,
        [AllowNull()][object[]]$Listeners
    )
    if ($null -eq $Listeners) {
        $Listeners = @(Get-GravelTcpListenerEntries -Port $Port)
    }
    $entries = @($Listeners | Where-Object { $null -ne $_ })
    if ($entries.Count -eq 0) {
        return "port ${Port}: no listener observed (expected 127.0.0.1:$Port, PID $ExpectedProcessId)"
    }
    $observed = ($entries | ForEach-Object { "$($_.Address):$Port (PID $($_.OwningProcess))" }) -join ', '
    return "port ${Port}: $observed (expected 127.0.0.1:$Port, PID $ExpectedProcessId)"
}

function Wait-GravelListenerReady {
    param(
        [Parameter(Mandatory = $true)][int]$Port,
        [int]$ExpectedProcessId = 0,
        [ValidateRange(1, 600)][int]$TimeoutSeconds = 60,
        [ValidateRange(50, 5000)][int]$PollMilliseconds = 500,
        [scriptblock]$ListenerProvider
    )
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $last = $null
    while ($true) {
        if ($ListenerProvider) {
            $listeners = @(& $ListenerProvider)
        } else {
            $listeners = @(Get-GravelTcpListenerEntries -Port $Port)
        }
        $last = Get-GravelListenerReadiness -Port $Port -ExpectedProcessId $ExpectedProcessId -Listeners $listeners
        if ($last.Ready -or $last.Reason -in @('NonLoopback', 'WrongOwner')) {
            return $last
        }
        $remaining = ($deadline - [DateTime]::UtcNow).TotalMilliseconds
        if ($remaining -le 0) { break }
        $sleep = [int][Math]::Min([double]$PollMilliseconds, $remaining)
        if ($sleep -lt 1) { $sleep = 1 }
        Start-Sleep -Milliseconds $sleep
    }
    return $last
}

function Stop-GravelLaunchedProcess {
    param(
        [Parameter(Mandatory = $true)][int]$ProcessId,
        [string]$ExpectedName,
        [datetime]$StartedAtUtc = [datetime]::MinValue,
        [string]$PidFile,
        [string]$IdentityFile = ''
    )
    $stopped = $false
    $confirmedGone = ($ProcessId -le 0)
    if ($ProcessId -gt 0) {
        $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
        if ($process) {
            $nameMatches = $true
            if (-not [string]::IsNullOrWhiteSpace($ExpectedName)) {
                $expectedProcessName = [System.IO.Path]::GetFileNameWithoutExtension($ExpectedName.Trim())
                $nameMatches = ($process.ProcessName -ieq $expectedProcessName)
            }
            $timeMatches = $true
            if ($StartedAtUtc -ne [datetime]::MinValue) {
                try {
                    $actualStart = $process.StartTime.ToUniversalTime()
                    $timeMatches = ([Math]::Abs(($actualStart - $StartedAtUtc).TotalSeconds) -le 2)
                } catch {
                    $timeMatches = $false
                }
            }
            if (-not $nameMatches -or -not $timeMatches) {
                Write-Warning "Refusing to stop PID $ProcessId because it is not the process launched by this startup invocation."
                return $false
            }
            try {
                Stop-Process -Id $ProcessId -Force -ErrorAction Stop
                $stopped = $true
            } catch {
                Write-Warning "Could not stop PID $ProcessId : $($_.Exception.Message)"
                return $false
            }
            $deadline = [DateTime]::UtcNow.AddSeconds(5)
            while ([DateTime]::UtcNow -lt $deadline) {
                if ($null -eq (Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)) {
                    $confirmedGone = $true
                    break
                }
                Start-Sleep -Milliseconds 100
            }
            if (-not $confirmedGone) {
                Write-Warning "Could not confirm termination of PID $ProcessId. Its PID and identity files were kept."
                return $false
            }
        } else {
            $confirmedGone = $true
        }
    }
    if ($confirmedGone -and -not [string]::IsNullOrWhiteSpace($PidFile) -and (Test-Path -LiteralPath $PidFile -PathType Leaf)) {
        try {
            $text = (Get-Content -LiteralPath $PidFile -Raw -ErrorAction Stop).Trim()
            if ($text -eq [string]$ProcessId) {
                Remove-Item -LiteralPath $PidFile -Force -ErrorAction SilentlyContinue
            }
        } catch { }
    }
    if ($confirmedGone -and -not [string]::IsNullOrWhiteSpace($IdentityFile)) {
        Remove-GravelProcessIdentityFile -Path $IdentityFile -ExpectedPid $ProcessId
    }
    return $stopped
}

function Get-GravelProcessCommandLine {
    param([Parameter(Mandatory = $true)][int]$ProcessId)
    try {
        $cim = Get-CimInstance Win32_Process -Filter "ProcessId = $ProcessId" -ErrorAction Stop
        if ($cim -and $null -ne $cim.CommandLine) { return [string]$cim.CommandLine }
    } catch { }
    return $null
}

function Get-GravelProcessExecutablePath {
    param([Parameter(Mandatory = $true)][int]$ProcessId)
    $proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($proc) {
        try {
            if (-not [string]::IsNullOrWhiteSpace([string]$proc.Path)) {
                return [System.IO.Path]::GetFullPath([string]$proc.Path)
            }
        } catch { }
    }
    try {
        $cim = Get-CimInstance Win32_Process -Filter "ProcessId = $ProcessId" -ErrorAction Stop
        if ($cim -and -not [string]::IsNullOrWhiteSpace([string]$cim.ExecutablePath)) {
            return [System.IO.Path]::GetFullPath([string]$cim.ExecutablePath)
        }
    } catch { }
    return $null
}

function Get-GravelProcessOwnerSid {
    param([Parameter(Mandatory = $true)][int]$ProcessId)
    try {
        $cim = Get-CimInstance Win32_Process -Filter "ProcessId = $ProcessId" -ErrorAction Stop
        if (-not $cim) { return $null }
        $owner = Invoke-CimMethod -InputObject $cim -MethodName GetOwner -ErrorAction Stop
        if (-not $owner -or [string]::IsNullOrWhiteSpace([string]$owner.User)) { return $null }
        $account = if (-not [string]::IsNullOrWhiteSpace([string]$owner.Domain)) { "$($owner.Domain)\$($owner.User)" } else { [string]$owner.User }
        return (Resolve-GravelAccountIdentity -Account $account -Label 'process owner').Sid
    } catch { return $null }
}

function Get-GravelProcessStartTimeUtc {
    param([Parameter(Mandatory = $true)][int]$ProcessId)
    $proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($proc) {
        try {
            $startedAtUtc = $proc.StartTime.ToUniversalTime()
            if ($startedAtUtc -ne [datetime]::MinValue) { return $startedAtUtc }
        } catch { }
    }
    try {
        $cim = Get-CimInstance Win32_Process -Filter "ProcessId = $ProcessId" -ErrorAction Stop
        if ($cim -and $cim.CreationDate) {
            return [System.Management.ManagementDateTimeConverter]::ToDateTime([string]$cim.CreationDate).ToUniversalTime()
        }
    } catch { }
    return [datetime]::MinValue
}

function Get-GravelProcessIdentity {
    param(
        [Parameter(Mandatory = $true)][int]$ProcessId,
        [Parameter(Mandatory = $true)][string]$ExpectedName,
        [Parameter(Mandatory = $true)][string]$ExpectedPath,
        [datetime]$ExpectedStartedAtUtc = [datetime]::MinValue,
        [string]$ExpectedOwnerSid = '',
        [string]$ExpectedCommandLinePattern = ''
    )
    $result = [pscustomobject]@{
        Valid = $false
        Exists = $false
        ConfirmedGone = $false
        Process = $null
        ProcessName = ''
        ExecutablePath = ''
        StartedAtUtc = [datetime]::MinValue
        OwnerSid = ''
        CommandLine = ''
        Reason = ''
    }
    $proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if (-not $proc) {
        $result.Reason = 'process not found'
        $result.ConfirmedGone = $true
        return $result
    }
    try { [void]$proc.Handle } catch { }
    $result.Exists = $true
    $result.Process = $proc
    $result.ProcessName = $proc.ProcessName
    if ($proc.ProcessName -ine $ExpectedName) {
        $result.Reason = "process name is not $ExpectedName"
        $result.ConfirmedGone = $true
        return $result
    }
    $actualPath = Get-GravelProcessExecutablePath -ProcessId $ProcessId
    $result.ExecutablePath = if ($actualPath) { $actualPath } else { '' }
    if (-not $actualPath) { $result.Reason = 'executable path unavailable'; return $result }
    $expectedFull = [System.IO.Path]::GetFullPath($ExpectedPath)
    if ($actualPath -ine $expectedFull) {
        $result.Reason = 'executable path mismatch'
        $result.ConfirmedGone = $true
        return $result
    }
    $startedAtUtc = Get-GravelProcessStartTimeUtc -ProcessId $ProcessId
    if ($startedAtUtc -eq [datetime]::MinValue) { $result.Reason = 'start time unavailable'; return $result }
    $result.StartedAtUtc = $startedAtUtc
    if ($ExpectedStartedAtUtc -ne [datetime]::MinValue) {
        if ([Math]::Abs(($startedAtUtc - $ExpectedStartedAtUtc).TotalSeconds) -gt 2) {
            $result.Reason = 'start time mismatch'
            $result.ConfirmedGone = $true
            return $result
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedOwnerSid)) {
        $ownerSid = Get-GravelProcessOwnerSid -ProcessId $ProcessId
        $result.OwnerSid = if ($ownerSid) { $ownerSid } else { '' }
        if ([string]::IsNullOrWhiteSpace($ownerSid)) {
            $result.Reason = 'owner identity unavailable'
            return $result
        }
        if ($ownerSid -ne $ExpectedOwnerSid) {
            $result.Reason = 'owner mismatch'
            $result.ConfirmedGone = $true
            return $result
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedCommandLinePattern)) {
        $commandLine = Get-GravelProcessCommandLine -ProcessId $ProcessId
        if ($null -ne $commandLine) { $result.CommandLine = $commandLine }
        if ([string]::IsNullOrWhiteSpace($commandLine)) {
            $result.Reason = 'command line unavailable'
            return $result
        }
        if ($commandLine -notmatch $ExpectedCommandLinePattern) {
            $result.Reason = 'command line mismatch'
            $result.ConfirmedGone = $true
            return $result
        }
    }
    $result.Valid = $true
    $result.Reason = 'ok'
    return $result
}

function Get-GravelPhpCgiProcessIdentity {
    param(
        [Parameter(Mandatory = $true)][int]$ProcessId,
        [Parameter(Mandatory = $true)][string]$ExpectedPath,
        [datetime]$ExpectedStartedAtUtc = [datetime]::MinValue,
        [string]$ExpectedOwnerSid = '',
        [string]$ExpectedCommandLinePattern = ''
    )
    return (Get-GravelProcessIdentity -ProcessId $ProcessId -ExpectedName 'php-cgi' -ExpectedPath $ExpectedPath -ExpectedStartedAtUtc $ExpectedStartedAtUtc -ExpectedOwnerSid $ExpectedOwnerSid -ExpectedCommandLinePattern $ExpectedCommandLinePattern)
}

function Write-GravelPidFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][int]$ProcessId
    )
    if ($ProcessId -le 0) { throw 'Cannot write an invalid PID.' }
    $temp = $Path + '.tmp-' + [guid]::NewGuid().ToString('N')
    try {
        [System.IO.File]::WriteAllText($temp, [string]$ProcessId, ([System.Text.UTF8Encoding]::new($false)))
        Move-Item -LiteralPath $temp -Destination $Path -Force
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
}

function Write-GravelProcessIdentityFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][int]$ProcessId,
        [Parameter(Mandatory = $true)][string]$ExpectedPath,
        [string]$OwnerSid = '',
        [datetime]$StartedAtUtc = [datetime]::MinValue
    )
    if ($ProcessId -le 0) { throw 'Cannot write a process identity record for an invalid PID.' }
    $startedAtUtc = $StartedAtUtc
    if ($startedAtUtc -eq [datetime]::MinValue) {
        $startedAtUtc = Get-GravelProcessStartTimeUtc -ProcessId $ProcessId
    }
    if ($startedAtUtc -eq [datetime]::MinValue) { throw "Could not record the start time for process PID $ProcessId." }
    $fullPath = [System.IO.Path]::GetFullPath($ExpectedPath)
    $record = [ordered]@{
        schema          = 1
        pid             = $ProcessId
        executable_path = $fullPath
        start_time_utc  = $startedAtUtc.ToString('o')
        owner_sid       = $OwnerSid
    }
    $json = ($record | ConvertTo-Json -Depth 4) + [Environment]::NewLine
    $temp = $Path + '.tmp-' + [guid]::NewGuid().ToString('N')
    try {
        [System.IO.File]::WriteAllText($temp, $json, ([System.Text.UTF8Encoding]::new($false)))
        Move-Item -LiteralPath $temp -Destination $Path -Force
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
}

function Get-GravelProcessIdentityFileData {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        $raw = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json
        if ($null -eq $raw -or $raw.schema -ne 1 -or -not $raw.pid -or -not $raw.executable_path -or -not $raw.start_time_utc) { return $null }
        [int]$recordPid = 0
        if (-not [int]::TryParse([string]$raw.pid, [ref]$recordPid) -or $recordPid -le 0) { return $null }
        [datetime]$started = [datetime]::MinValue
        if (-not [datetime]::TryParse([string]$raw.start_time_utc, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$started)) { return $null }
        $startedUtc = if ($started.Kind -eq [DateTimeKind]::Utc) { $started } else { $started.ToUniversalTime() }
        if ($startedUtc -eq [datetime]::MinValue) { return $null }
        $ownerSid = if ($raw.PSObject.Properties['owner_sid'] -and $raw.owner_sid) { [string]$raw.owner_sid } else { '' }
        return [pscustomobject]@{
            ProcessId      = $recordPid
            ExecutablePath = [System.IO.Path]::GetFullPath([string]$raw.executable_path)
            StartedAtUtc   = $startedUtc
            OwnerSid       = $ownerSid
        }
    } catch { return $null }
}

function Remove-GravelProcessIdentityFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][int]$ExpectedPid
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $record = Get-GravelProcessIdentityFileData -Path $Path
    if ($null -eq $record) { return }
    if ($record.ProcessId -eq $ExpectedPid) { Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue }
}

function Remove-GravelPhpCgiTrackingFilesIfStopped {
    param(
        [Parameter(Mandatory = $true)][string]$PidFile,
        [Parameter(Mandatory = $true)][string]$IdentityFile,
        [Parameter(Mandatory = $true)][int]$ProcessId,
        [Parameter(Mandatory = $true)][string]$ExpectedPath,
        [datetime]$StartedAtUtc = [datetime]::MinValue,
        [string]$ExpectedOwnerSid = ''
    )
    if ($ProcessId -le 0) { return $false }
    $identity = Get-GravelPhpCgiProcessIdentity -ProcessId $ProcessId -ExpectedPath $ExpectedPath -ExpectedStartedAtUtc $StartedAtUtc -ExpectedOwnerSid $ExpectedOwnerSid
    if (-not $identity.ConfirmedGone) { return $false }
    if (Test-Path -LiteralPath $PidFile -PathType Leaf) {
        try {
            [int]$filePid = 0
            if ([int]::TryParse((Get-Content -LiteralPath $PidFile -Raw -ErrorAction Stop).Trim(), [ref]$filePid) -and $filePid -eq $ProcessId) {
                Remove-Item -LiteralPath $PidFile -Force -ErrorAction SilentlyContinue
            }
        } catch { }
    }
    Remove-GravelProcessIdentityFile -Path $IdentityFile -ExpectedPid $ProcessId
    return $true
}

function Stop-GravelProcessFromIdentityFiles {
    param(
        [Parameter(Mandatory = $true)][string]$PidFile,
        [Parameter(Mandatory = $true)][string]$IdentityFile,
        [Parameter(Mandatory = $true)][string]$ExpectedName,
        [string]$ExpectedPath = '',
        [Parameter(Mandatory = $true)][string]$Label,
        [ValidateRange(1, 120)][int]$TimeoutSeconds = 10
    )
    $hasPidFile = Test-Path -LiteralPath $PidFile -PathType Leaf
    $hasIdentityFile = Test-Path -LiteralPath $IdentityFile -PathType Leaf
    if (-not $hasPidFile -and -not $hasIdentityFile) { return $true }
    if (-not $hasPidFile) {
        # Recovery from a failed PID-file write: the identity record has the PID,
        # executable path, start time and owner needed for strict verification.
        $identityOnly = Get-GravelProcessIdentityFileData -Path $IdentityFile
        if ($null -eq $identityOnly) {
            throw "Refusing to stop ${Label}: PID file '$PidFile' is missing and identity file '$IdentityFile' is unreadable. The identity file was kept."
        }
        if (-not [string]::IsNullOrWhiteSpace($ExpectedPath)) {
            try { $expectedFull = [System.IO.Path]::GetFullPath($ExpectedPath) } catch { throw "Refusing to stop ${Label}: the expected executable path is invalid. The identity file was kept." }
            if ($identityOnly.ExecutablePath -ine $expectedFull) {
                throw "Refusing to stop ${Label}: the identity record executable path does not match the expected path. The identity file was kept."
            }
        }
        $identityPid = $identityOnly.ProcessId
        $identityOnlyState = Get-GravelProcessIdentity -ProcessId $identityPid -ExpectedName $ExpectedName -ExpectedPath $identityOnly.ExecutablePath -ExpectedStartedAtUtc $identityOnly.StartedAtUtc -ExpectedOwnerSid $identityOnly.OwnerSid
        if ($identityOnlyState.ConfirmedGone) {
            Remove-GravelProcessIdentityFile -Path $IdentityFile -ExpectedPid $identityPid
            Write-Host "$Label PID $identityPid is no longer running. Removed stale identity file."
            return $true
        }
        if (-not $identityOnlyState.Valid) {
            throw "Refusing to stop ${Label} PID $identityPid because process identity validation failed ($($identityOnlyState.Reason)). The identity file was kept."
        }
        try {
            Stop-Process -Id $identityPid -Force -ErrorAction Stop
        } catch {
            throw "Could not stop ${Label} PID $identityPid : $($_.Exception.Message). The identity file was kept."
        }
        $identityDeadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        $identityConfirmed = $false
        while ([DateTime]::UtcNow -lt $identityDeadline) {
            $remainingIdentity = Get-GravelProcessIdentity -ProcessId $identityPid -ExpectedName $ExpectedName -ExpectedPath $identityOnly.ExecutablePath -ExpectedStartedAtUtc $identityOnly.StartedAtUtc -ExpectedOwnerSid $identityOnly.OwnerSid
            if ($remainingIdentity.ConfirmedGone) { $identityConfirmed = $true; break }
            Start-Sleep -Milliseconds 100
        }
        if (-not $identityConfirmed) {
            throw "Could not confirm termination of ${Label} PID $identityPid. The identity file was kept."
        }
        Remove-GravelProcessIdentityFile -Path $IdentityFile -ExpectedPid $identityPid
        Write-Host "Stopped $Label (PID $identityPid)."
        return $true
    }
    [int]$filePid = 0
    $pidText = ''
    try {
        $pidText = (Get-Content -LiteralPath $PidFile -Raw -ErrorAction Stop).Trim()
        if (-not [int]::TryParse($pidText, [ref]$filePid) -or $filePid -le 0) { throw 'invalid PID' }
    } catch {
        throw "Refusing to stop ${Label}: PID file '$PidFile' is not valid. The PID file was kept."
    }
    $proc = Get-Process -Id $filePid -ErrorAction SilentlyContinue
    if (-not $proc) {
        Remove-Item -LiteralPath $PidFile -Force -ErrorAction SilentlyContinue
        if ($hasIdentityFile) { Remove-GravelProcessIdentityFile -Path $IdentityFile -ExpectedPid $filePid }
        Write-Host "$Label PID $filePid is no longer running. Removed stale PID file."
        return $true
    }
    if (-not $hasIdentityFile) {
        throw "Refusing to stop $Label PID $filePid because its process identity record '$IdentityFile' is missing. The PID file was kept."
    }
    $record = Get-GravelProcessIdentityFileData -Path $IdentityFile
    if ($null -eq $record) {
        throw "Refusing to stop $Label PID $filePid because its process identity record '$IdentityFile' is unreadable. The PID and identity files were kept."
    }
    if ($record.ProcessId -ne $filePid) {
        throw "Refusing to stop $Label PID $filePid because the identity record '$IdentityFile' belongs to PID $($record.ProcessId). The PID and identity files were kept."
    }
    $recordedPath = $record.ExecutablePath
    if (-not [string]::IsNullOrWhiteSpace($ExpectedPath)) {
        $expectedFull = [System.IO.Path]::GetFullPath($ExpectedPath)
        if ($recordedPath -ine $expectedFull) {
            throw "Refusing to stop $Label PID $filePid because the recorded executable path does not match the expected path. The PID and identity files were kept."
        }
    }
    $identity = Get-GravelProcessIdentity -ProcessId $filePid -ExpectedName $ExpectedName -ExpectedPath $recordedPath -ExpectedStartedAtUtc $record.StartedAtUtc -ExpectedOwnerSid $record.OwnerSid
    if (-not $identity.Valid) {
        throw "Refusing to stop $Label PID $filePid because process identity validation failed ($($identity.Reason)). The PID and identity files were kept."
    }
    try {
        Stop-Process -Id $filePid -Force -ErrorAction Stop
    } catch {
        throw "Could not stop $Label PID $filePid : $($_.Exception.Message). The PID and identity files were kept."
    }
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $confirmed = $false
    while ([DateTime]::UtcNow -lt $deadline) {
        $remaining = Get-GravelProcessIdentity -ProcessId $filePid -ExpectedName $ExpectedName -ExpectedPath $recordedPath -ExpectedStartedAtUtc $record.StartedAtUtc -ExpectedOwnerSid $record.OwnerSid
        if ($remaining.ConfirmedGone) { $confirmed = $true; break }
        Start-Sleep -Milliseconds 100
    }
    if (-not $confirmed) {
        throw "Could not confirm termination of $Label PID $filePid. The PID and identity files were kept."
    }
    try {
        $stillPid = (Get-Content -LiteralPath $PidFile -Raw -ErrorAction Stop).Trim()
        if ($stillPid -eq [string]$filePid) { Remove-Item -LiteralPath $PidFile -Force -ErrorAction SilentlyContinue }
    } catch { }
    Remove-GravelProcessIdentityFile -Path $IdentityFile -ExpectedPid $filePid
    Write-Host "Stopped $Label (PID $filePid)."
    return $true
}

function Stop-GravelVerifiedPhpCgiProcess {
    param(
        [Parameter(Mandatory = $true)][int]$ProcessId,
        [Parameter(Mandatory = $true)][string]$ExpectedPath,
        [datetime]$ExpectedStartedAtUtc = [datetime]::MinValue,
        [string]$ExpectedOwnerSid = '',
        [string]$ExpectedCommandLinePattern = ''
    )
    $identity = Get-GravelPhpCgiProcessIdentity -ProcessId $ProcessId -ExpectedPath $ExpectedPath -ExpectedStartedAtUtc $ExpectedStartedAtUtc -ExpectedOwnerSid $ExpectedOwnerSid -ExpectedCommandLinePattern $ExpectedCommandLinePattern
    if (-not $identity.Valid) { return $false }
    try {
        Stop-Process -Id $ProcessId -Force -ErrorAction Stop
        return $true
    } catch { return $false }
}

function ConvertFrom-GravelCommandLineTokens {
    param([AllowEmptyString()][string]$CommandLine)
    $tokens = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrWhiteSpace($CommandLine)) { return @() }
    $current = New-Object System.Text.StringBuilder
    $inQuotes = $false
    $hasToken = $false
    foreach ($character in $CommandLine.ToCharArray()) {
        if ($character -eq '"') {
            $inQuotes = -not $inQuotes
            $hasToken = $true
            continue
        }
        if (-not $inQuotes -and [char]::IsWhiteSpace($character)) {
            if ($hasToken) {
                $tokens.Add($current.ToString())
                [void]$current.Clear()
                $hasToken = $false
            }
            continue
        }
        [void]$current.Append($character)
        $hasToken = $true
    }
    if ($hasToken) { $tokens.Add($current.ToString()) }
    return @($tokens.ToArray())
}

function Test-GravelSupervisorCommandLine {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$CommandLine,
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [string]$ScriptName = 'Watch-GravelPhpCgi.ps1',
        [string]$ScriptPath = ''
    )
    if ([string]::IsNullOrWhiteSpace($CommandLine)) { return $false }
    if ([string]::IsNullOrWhiteSpace($ScriptPath)) {
        $scriptDirectory = if (-not [string]::IsNullOrWhiteSpace($script:GravelNetworkCommonDirectory)) { $script:GravelNetworkCommonDirectory } else { $PSScriptRoot }
        $ScriptPath = Join-Path $scriptDirectory $ScriptName
    }
    try {
        $expectedScript = [System.IO.Path]::GetFullPath($ScriptPath)
        $expectedRoot = [System.IO.Path]::GetFullPath($DataRoot).TrimEnd('\', '/')
    } catch { return $false }
    $tokens = @(ConvertFrom-GravelCommandLineTokens -CommandLine $CommandLine)
    if ($tokens.Count -lt 3) { return $false }
    $fileIndex = -1
    for ($index = 0; $index -lt $tokens.Count; $index++) {
        $token = [string]$tokens[$index]
        if ($token -ieq '-File') { $fileIndex = $index; break }
        # -Command and -EncodedCommand swallow following arguments. Any -File
        # text after one of them is command text, not a PowerShell script launch.
        if ($token -in @('-Command', '-c', '-EncodedCommand', '-ec', '-e', '-enc')) { return $false }
    }
    if ($fileIndex -lt 0 -or $fileIndex + 1 -ge $tokens.Count) { return $false }
    $fileValue = [string]$tokens[$fileIndex + 1]
    if ([string]::IsNullOrWhiteSpace($fileValue) -or -not [System.IO.Path]::IsPathRooted($fileValue)) { return $false }
    try { $actualScript = [System.IO.Path]::GetFullPath($fileValue) } catch { return $false }
    if ($actualScript -ine $expectedScript) { return $false }
    $rootValue = $null
    for ($index = $fileIndex + 2; $index -lt $tokens.Count - 1; $index++) {
        if (([string]$tokens[$index]) -ieq '-DataRoot') {
            $rootValue = [string]$tokens[$index + 1]
            break
        }
    }
    if ([string]::IsNullOrWhiteSpace($rootValue) -or -not [System.IO.Path]::IsPathRooted($rootValue)) { return $false }
    try { $actualRoot = [System.IO.Path]::GetFullPath($rootValue).TrimEnd('\', '/') } catch { return $false }
    return ($actualRoot -ieq $expectedRoot)
}

function Get-GravelCimProcessInventory {
    try {
        $processes = @(Get-CimInstance Win32_Process -ErrorAction Stop)
        return [pscustomobject]@{ Available = $true; Processes = $processes; Error = '' }
    } catch {
        return [pscustomobject]@{ Available = $false; Processes = @(); Error = $_.Exception.Message }
    }
}

function Get-GravelPhpCgiSupervisorDiscovery {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [string]$ScriptPath = ''
    )
    $ids = New-Object System.Collections.Generic.List[int]
    $inventory = Get-GravelCimProcessInventory
    if (-not $inventory.Available) {
        return [pscustomobject]@{ Available = $false; ProcessIds = @(); Error = $inventory.Error }
    }
    foreach ($process in @($inventory.Processes)) {
        $name = [string]$process.Name
        if ($name -ine 'powershell.exe' -and $name -ine 'pwsh.exe') { continue }
        $candidateId = [int]$process.ProcessId
        if ($candidateId -le 0 -or $candidateId -eq $PID) { continue }
        $commandLine = [string]$process.CommandLine
        if (-not (Test-GravelSupervisorCommandLine -CommandLine $commandLine -DataRoot $DataRoot -ScriptPath $ScriptPath)) { continue }
        if (-not $ids.Contains($candidateId)) { $ids.Add($candidateId) }
    }
    return [pscustomobject]@{ Available = $true; ProcessIds = @($ids.ToArray()); Error = '' }
}

function Get-GravelPhpCgiSupervisorProcessIds {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [string]$ScriptPath = ''
    )
    $discovery = Get-GravelPhpCgiSupervisorDiscovery -DataRoot $DataRoot -ScriptPath $ScriptPath
    if (-not $discovery.Available) { return @() }
    return @($discovery.ProcessIds)
}

function Test-GravelWebStackProcessOwnership {
    param(
        [Parameter(Mandatory = $true)][string]$Kind,
        [AllowEmptyString()][string]$ExecutablePath = '',
        [AllowEmptyString()][string]$CommandLine = '',
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [string]$AppRoot = '',
        [string]$CaddyPath = ''
    )
    $result = [pscustomobject]@{ Certain = $false; PossiblyOwned = $false; Reason = '' }
    $caddyFile = [System.IO.Path]::GetFullPath((Join-Path $DataRoot 'Caddyfile'))
    $fullExe = ''
    if (-not [string]::IsNullOrWhiteSpace($ExecutablePath)) {
        try { $fullExe = [System.IO.Path]::GetFullPath($ExecutablePath) } catch { $fullExe = '' }
    }
    $tokens = @(ConvertFrom-GravelCommandLineTokens -CommandLine $CommandLine)
    if ($Kind -eq 'caddy') {
        if ($fullExe) {
            foreach ($expected in @($CaddyPath, $(if ($AppRoot) { Join-Path $AppRoot 'runtime\caddy\caddy.exe' } else { '' }))) {
                if ([string]::IsNullOrWhiteSpace($expected)) { continue }
                try { if ($fullExe -ieq [System.IO.Path]::GetFullPath($expected)) { $result.Certain = $true; $result.PossiblyOwned = $true; $result.Reason = 'expected Caddy executable path'; return $result } } catch { }
            }
        }
        for ($index = 0; $index -lt $tokens.Count - 1; $index++) {
            if (([string]$tokens[$index]) -ieq '--config') {
                $configValue = [string]$tokens[$index + 1]
                if (-not [string]::IsNullOrWhiteSpace($configValue) -and [System.IO.Path]::IsPathRooted($configValue)) {
                    try {
                        if ([System.IO.Path]::GetFullPath($configValue) -ieq $caddyFile) { $result.Certain = $true; $result.PossiblyOwned = $true; $result.Reason = 'GRAVEL Caddyfile command line'; return $result }
                    } catch { }
                }
            }
        }
        if ([string]::IsNullOrWhiteSpace($fullExe) -or [string]::IsNullOrWhiteSpace($CommandLine)) {
            $result.PossiblyOwned = $true
            $result.Reason = 'Caddy process details are incomplete'
        }
        return $result
    }
    if ($Kind -eq 'php-cgi') {
        $expectedPhp = if ($AppRoot) { [System.IO.Path]::GetFullPath((Join-Path $AppRoot 'runtime\php\php-cgi.exe')) } else { '' }
        if ($fullExe -and $expectedPhp -and $fullExe -ieq $expectedPhp) {
            $result.Certain = $true; $result.PossiblyOwned = $true; $result.Reason = 'expected php-cgi executable path'; return $result
        }
        if (-not $fullExe -and $tokens.Count -gt 0 -and $expectedPhp) {
            $tokenPath = [string]$tokens[0]
            if ([System.IO.Path]::IsPathRooted($tokenPath)) {
                try { if ([System.IO.Path]::GetFullPath($tokenPath) -ieq $expectedPhp) { $result.Certain = $true; $result.PossiblyOwned = $true; $result.Reason = 'expected php-cgi executable path'; return $result } } catch { }
            }
        }
        if ([string]::IsNullOrWhiteSpace($fullExe) -and [string]::IsNullOrWhiteSpace($CommandLine)) {
            $result.PossiblyOwned = $true
            $result.Reason = 'php-cgi process details are incomplete'
        }
        return $result
    }
    return $result
}

function Get-GravelOwnedWebStackProcesses {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [string]$AppRoot = '',
        [string]$CaddyPath = ''
    )
    $DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
    if ($AppRoot) { $AppRoot = [System.IO.Path]::GetFullPath($AppRoot) }
    $inventory = Get-GravelCimProcessInventory
    if (-not $inventory.Available) {
        return [pscustomobject]@{ Available = $false; Processes = @(); Uncertain = @(); Error = $inventory.Error }
    }
    $owned = New-Object System.Collections.Generic.List[object]
    $uncertain = New-Object System.Collections.Generic.List[object]
    foreach ($process in @($inventory.Processes)) {
        $baseName = [System.IO.Path]::GetFileNameWithoutExtension([string]$process.Name)
        $kind = if ($baseName -ieq 'caddy') { 'caddy' } elseif ($baseName -ieq 'php-cgi') { 'php-cgi' } else { '' }
        if (-not $kind) { continue }
        $assessment = Test-GravelWebStackProcessOwnership -Kind $kind -ExecutablePath ([string]$process.ExecutablePath) -CommandLine ([string]$process.CommandLine) -DataRoot $DataRoot -AppRoot $AppRoot -CaddyPath $CaddyPath
        if (-not $assessment.Certain -and -not $assessment.PossiblyOwned) { continue }
        $entry = [pscustomobject]@{
            ProcessId = [int]$process.ProcessId
            Kind = $kind
            Name = [string]$process.Name
            ExecutablePath = [string]$process.ExecutablePath
            CommandLine = [string]$process.CommandLine
            Certain = [bool]$assessment.Certain
            Reason = $assessment.Reason
        }
        if ($assessment.Certain) { $owned.Add($entry) } else { $uncertain.Add($entry) }
    }
    return [pscustomobject]@{ Available = $true; Processes = @($owned.ToArray()); Uncertain = @($uncertain.ToArray()); Error = '' }
}

function Get-GravelTrackedWebStackProcessIds {
    param([Parameter(Mandatory = $true)][string]$DataRoot)
    $ids = New-Object System.Collections.Generic.List[int]
    foreach ($pair in @(
        @{ Pid = 'caddy.pid'; Identity = 'caddy.identity.json' },
        @{ Pid = 'php-cgi.pid'; Identity = 'php-cgi.identity.json' }
    )) {
        $pidPath = Join-Path $DataRoot $pair.Pid
        if (Test-Path -LiteralPath $pidPath -PathType Leaf) {
            try {
                [int]$filePid = 0
                if ([int]::TryParse((Get-Content -LiteralPath $pidPath -Raw -ErrorAction Stop).Trim(), [ref]$filePid) -and $filePid -gt 0 -and -not $ids.Contains($filePid)) { $ids.Add($filePid) }
            } catch { }
        }
        $identityPath = Join-Path $DataRoot $pair.Identity
        $record = Get-GravelProcessIdentityFileData -Path $identityPath
        if ($null -ne $record -and $record.ProcessId -gt 0 -and -not $ids.Contains($record.ProcessId)) { $ids.Add($record.ProcessId) }
    }
    return @($ids.ToArray())
}

function Stop-GravelOwnedWebStackProcess {
    param(
        [Parameter(Mandatory = $true)][int]$ProcessId,
        [Parameter(Mandatory = $true)][ValidateSet('caddy', 'php-cgi')][string]$Kind,
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [string]$AppRoot = '',
        [string]$CaddyPath = ''
    )
    if ($ProcessId -le 0) { return $false }
    $inventory = Get-GravelCimProcessInventory
    if (-not $inventory.Available) { return $false }
    $target = $null
    foreach ($process in @($inventory.Processes)) {
        if ([int]$process.ProcessId -eq $ProcessId) { $target = $process; break }
    }
    if ($null -eq $target) { return $true }
    $baseName = [System.IO.Path]::GetFileNameWithoutExtension([string]$target.Name)
    if ($baseName -ine $Kind) { return $false }
    $assessment = Test-GravelWebStackProcessOwnership -Kind $Kind -ExecutablePath ([string]$target.ExecutablePath) -CommandLine ([string]$target.CommandLine) -DataRoot $DataRoot -AppRoot $AppRoot -CaddyPath $CaddyPath
    if (-not $assessment.Certain) { return $false }
    try {
        Stop-Process -Id $ProcessId -Force -ErrorAction Stop
    } catch {
        # The process can exit between process enumeration and Stop-Process.
        if ($null -eq (Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)) { return $true }
        return $false
    }
    $deadline = [DateTime]::UtcNow.AddSeconds(5)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ($null -eq (Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return ($null -eq (Get-Process -Id $ProcessId -ErrorAction SilentlyContinue))
}

function Get-GravelTrackedPhpCgiState {
    param(
        [Parameter(Mandatory = $true)][string]$PidFile,
        [Parameter(Mandatory = $true)][string]$IdentityFile,
        [Parameter(Mandatory = $true)][string]$ExpectedPath,
        [string]$ExpectedOwnerSid = ''
    )
    $result = [pscustomobject]@{ State = 'Absent'; Reason = ''; Process = $null; ProcessId = 0; StartedAtUtc = [datetime]::MinValue; Record = $null }
    $hasPid = Test-Path -LiteralPath $PidFile -PathType Leaf
    $hasIdentity = Test-Path -LiteralPath $IdentityFile -PathType Leaf
    if (-not $hasPid -and -not $hasIdentity) { return $result }
    $record = if ($hasIdentity) { Get-GravelProcessIdentityFileData -Path $IdentityFile } else { $null }
    if ($hasIdentity -and $null -eq $record) {
        $result.State = 'Unresolved'; $result.Reason = 'identity record is unreadable'; return $result
    }
    $pidFromFile = 0
    if ($hasPid) {
        try {
            if (-not [int]::TryParse((Get-Content -LiteralPath $PidFile -Raw -ErrorAction Stop).Trim(), [ref]$pidFromFile) -or $pidFromFile -le 0) {
                $result.State = 'Unresolved'; $result.Reason = 'PID file is invalid'; return $result
            }
        } catch { $result.State = 'Unresolved'; $result.Reason = 'PID file is unreadable'; return $result }
        if (-not $hasIdentity) {
            $result.State = 'Unresolved'; $result.Reason = 'identity record is missing while the PID file exists'; return $result
        }
        if ($record.ProcessId -ne $pidFromFile) {
            $result.State = 'Unresolved'; $result.Reason = "PID file PID $pidFromFile does not match identity record PID $($record.ProcessId)"; return $result
        }
        if (-not [string]::IsNullOrWhiteSpace($ExpectedOwnerSid) -and $record.OwnerSid -and $record.OwnerSid -ne $ExpectedOwnerSid) {
            $result.State = 'Unresolved'; $result.Reason = 'identity record owner does not match the service account'; return $result
        }
    } else {
        $pidFromFile = $record.ProcessId
    }
    try {
        $expectedFullPath = [System.IO.Path]::GetFullPath($ExpectedPath)
        if ($record.ExecutablePath -ine $expectedFullPath) {
            $result.State = 'Unresolved'; $result.Reason = 'identity record executable path does not match the expected php-cgi path'; return $result
        }
    } catch {
        $result.State = 'Unresolved'; $result.Reason = 'identity record executable path is invalid'; return $result
    }
    $identity = Get-GravelPhpCgiProcessIdentity -ProcessId $pidFromFile -ExpectedPath $record.ExecutablePath -ExpectedStartedAtUtc $record.StartedAtUtc -ExpectedOwnerSid $(if ($record.OwnerSid) { $record.OwnerSid } else { $ExpectedOwnerSid })
    $result.ProcessId = $pidFromFile
    $result.StartedAtUtc = $record.StartedAtUtc
    $result.Record = $record
    if ($identity.Valid) {
        $result.State = 'Live'; $result.Process = $identity.Process; $result.Reason = 'verified live php-cgi'; return $result
    }
    if ($identity.ConfirmedGone) {
        $result.State = 'Gone'; $result.Reason = $identity.Reason; return $result
    }
    $result.State = 'Unresolved'; $result.Reason = $identity.Reason; return $result
}

function Test-GravelPhpCgiSupervisorLockFree {
    param([Parameter(Mandatory = $true)][string]$DataRoot)
    $lockFile = Join-Path ([System.IO.Path]::GetFullPath($DataRoot)) 'php-cgi-supervisor.lock'
    if (-not (Test-Path -LiteralPath $lockFile -PathType Leaf)) { return $true }
    $stream = $null
    try {
        $stream = [System.IO.File]::Open($lockFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        return $true
    } catch [System.IO.IOException] {
        return $false
    } catch {
        return $false
    } finally {
        if ($null -ne $stream) { try { $stream.Dispose() } catch { } }
    }
}

function Test-GravelNetworkWebStackRunning {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [string]$AppRoot = '',
        [string]$CaddyPath = ''
    )
    $DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
    foreach ($name in @('caddy.pid', 'caddy.identity.json', 'php-cgi.pid', 'php-cgi.identity.json', 'php-cgi-supervisor.pid', 'php-cgi-supervisor.stop', 'php-cgi-supervisor.lock')) {
        if (Test-Path -LiteralPath (Join-Path $DataRoot $name) -PathType Leaf) {
            if ($name -ne 'php-cgi-supervisor.lock') { return $true }
            try {
                if (-not (Test-GravelPhpCgiSupervisorLockFree -DataRoot $DataRoot)) { return $true }
            } catch { }
        }
    }
    try {
        if (@(Get-GravelPhpCgiSupervisorProcessIds -DataRoot $DataRoot).Count -gt 0) { return $true }
    } catch {
        return $true
    }
    # Fail safe: if process enumeration is unavailable, the caller cannot prove
    # that no web-stack process is running, so report running.
    $owned = Get-GravelOwnedWebStackProcesses -DataRoot $DataRoot -AppRoot $AppRoot -CaddyPath $CaddyPath
    if (-not $owned.Available) { return $true }
    if (@($owned.Processes).Count -gt 0 -or @($owned.Uncertain).Count -gt 0) { return $true }
    return $false
}

function Stop-GravelPhpCgiSupervisor {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [ValidateRange(1, 120)][int]$TimeoutSeconds = 10,
        [switch]$KeepStopMarker
    )
    $DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
    $stopMarkerFile = Join-Path $DataRoot 'php-cgi-supervisor.stop'
    $supervisorPidFile = Join-Path $DataRoot 'php-cgi-supervisor.pid'
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    try {
        [System.IO.File]::WriteAllText($stopMarkerFile, 'stop', $utf8)
    } catch {
        throw "Could not write PHP FastCGI supervisor stop marker '$stopMarkerFile': $($_.Exception.Message)"
    }
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $confirmedStopped = $false
    while ([DateTime]::UtcNow -lt $deadline) {
        $liveVerified = New-Object System.Collections.Generic.List[int]
        $liveUnverified = New-Object System.Collections.Generic.List[int]
        $candidates = New-Object System.Collections.Generic.List[int]
        $discovery = Get-GravelPhpCgiSupervisorDiscovery -DataRoot $DataRoot
        if (-not $discovery.Available) { Start-Sleep -Milliseconds 250; continue }
        foreach ($id in @($discovery.ProcessIds)) {
            if (-not $candidates.Contains([int]$id)) { $candidates.Add([int]$id) }
        }
        $pidFromFile = 0
        if (Test-Path -LiteralPath $supervisorPidFile -PathType Leaf) {
            try {
                [void][int]::TryParse((Get-Content -LiteralPath $supervisorPidFile -Raw -ErrorAction Stop).Trim(), [ref]$pidFromFile)
            } catch { $pidFromFile = 0 }
            if ($pidFromFile -gt 0 -and -not $candidates.Contains($pidFromFile)) { $candidates.Add($pidFromFile) }
        }
        foreach ($candidateId in @($candidates.ToArray())) {
            $proc = Get-Process -Id $candidateId -ErrorAction SilentlyContinue
            if (-not $proc) { continue }
            $commandLine = Get-GravelProcessCommandLine -ProcessId $candidateId
            if ($null -ne $commandLine -and -not [string]::IsNullOrWhiteSpace($commandLine)) {
                if (Test-GravelSupervisorCommandLine -CommandLine $commandLine -DataRoot $DataRoot) { $liveVerified.Add($candidateId) }
            } elseif ($candidateId -eq $pidFromFile) {
                $liveUnverified.Add($candidateId)
            }
        }
        if ($liveVerified.Count -eq 0 -and $liveUnverified.Count -eq 0 -and (Test-GravelPhpCgiSupervisorLockFree -DataRoot $DataRoot)) {
            $confirmedStopped = $true
            break
        }
        Start-Sleep -Milliseconds 250
    }
    if (-not $confirmedStopped) {
        $discovery = Get-GravelPhpCgiSupervisorDiscovery -DataRoot $DataRoot
        if (-not $discovery.Available) {
            throw "Could not confirm PHP FastCGI supervisor termination for '$DataRoot' because process enumeration failed. The stop marker was not removed."
        }
        $remainingVerified = New-Object System.Collections.Generic.List[int]
        $remainingUnverified = New-Object System.Collections.Generic.List[int]
        $pidFromFile = 0
        if (Test-Path -LiteralPath $supervisorPidFile -PathType Leaf) {
            try { [void][int]::TryParse((Get-Content -LiteralPath $supervisorPidFile -Raw -ErrorAction Stop).Trim(), [ref]$pidFromFile) } catch { $pidFromFile = 0 }
        }
        $candidates = New-Object System.Collections.Generic.List[int]
        foreach ($id in @($discovery.ProcessIds)) {
            if (-not $candidates.Contains([int]$id)) { $candidates.Add([int]$id) }
        }
        if ($pidFromFile -gt 0 -and -not $candidates.Contains($pidFromFile)) { $candidates.Add($pidFromFile) }
        foreach ($candidateId in @($candidates.ToArray())) {
            $proc = Get-Process -Id $candidateId -ErrorAction SilentlyContinue
            if (-not $proc) { continue }
            $commandLine = Get-GravelProcessCommandLine -ProcessId $candidateId
            if ($null -ne $commandLine -and -not [string]::IsNullOrWhiteSpace($commandLine)) {
                if (Test-GravelSupervisorCommandLine -CommandLine $commandLine -DataRoot $DataRoot) {
                    $remainingVerified.Add($candidateId)
                    try { Stop-Process -Id $candidateId -Force -ErrorAction Stop } catch { }
                }
            } elseif ($candidateId -eq $pidFromFile) {
                $remainingUnverified.Add($candidateId)
            }
        }
        if ($remainingVerified.Count -eq 0 -and $remainingUnverified.Count -eq 0) {
            if (Test-GravelPhpCgiSupervisorLockFree -DataRoot $DataRoot) {
                $confirmedStopped = $true
            } else {
                throw "Could not confirm PHP FastCGI supervisor termination for '$DataRoot'. The stop marker was not removed."
            }
        }
        if (-not $confirmedStopped) {
            $forceDeadline = [DateTime]::UtcNow.AddSeconds(5)
            $forceConfirmed = $false
            while ([DateTime]::UtcNow -lt $forceDeadline) {
                $stillLive = $false
                foreach ($candidateId in @($remainingVerified.ToArray())) {
                    if ($null -ne (Get-Process -Id $candidateId -ErrorAction SilentlyContinue)) { $stillLive = $true }
                }
                foreach ($candidateId in @($remainingUnverified.ToArray())) {
                    if ($null -ne (Get-Process -Id $candidateId -ErrorAction SilentlyContinue)) { $stillLive = $true }
                }
                if (-not $stillLive -and (Test-GravelPhpCgiSupervisorLockFree -DataRoot $DataRoot)) {
                    $forceConfirmed = $true
                    break
                }
                Start-Sleep -Milliseconds 250
            }
            if (-not $forceConfirmed) {
                throw "Could not confirm PHP FastCGI supervisor termination for '$DataRoot'. The stop marker was not removed."
            }
            $confirmedStopped = $true
        }
    }
    if ($confirmedStopped) {
        Remove-Item -LiteralPath $supervisorPidFile -Force -ErrorAction SilentlyContinue
        if (-not $KeepStopMarker) {
            Remove-Item -LiteralPath $stopMarkerFile -Force -ErrorAction SilentlyContinue
        }
    }
    return $confirmedStopped
}

function Get-GravelListenerAddresses {
    param([Parameter(Mandatory = $true)][int]$Port)
    return @(Get-GravelTcpListenerEntries -Port $Port | ForEach-Object { [string]$_.Address } | Where-Object { $_ } | Select-Object -Unique)
}

function Set-GravelProtectedFileAcl {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Account
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "GRAVEL credential file not found: $Path"
    }
    if ([string]::IsNullOrWhiteSpace($Account)) {
        throw "Set-GravelProtectedFileAcl requires an explicit GRAVEL service account."
    }
    $identity = Resolve-GravelAccountIdentity -Account $Account -Label 'GRAVEL service account'
    $systemSid = [System.Security.Principal.SecurityIdentifier]::new([System.Security.Principal.WellKnownSidType]::LocalSystemSid, $null).Value
    $acl = Get-Acl -LiteralPath $Path
    $unwantedSids = @()
    $hasServiceDeny = $false
    $hasSystemDeny = $false
    foreach ($rule in @($acl.Access)) {
        try {
            $ruleSid = ConvertTo-GravelSidValue $rule.IdentityReference
        } catch {
            throw "GRAVEL credential file has an unresolved permission entry '$($rule.IdentityReference.Value)' at $Path"
        }
        if ($rule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Deny) {
            if ($ruleSid -eq $identity.Sid) { $hasServiceDeny = $true }
            elseif ($ruleSid -eq $systemSid) { $hasSystemDeny = $true }
            elseif ($unwantedSids -notcontains $ruleSid) { $unwantedSids += $ruleSid }
            continue
        }
        if ($ruleSid -ne $identity.Sid -and $ruleSid -ne $systemSid -and $unwantedSids -notcontains $ruleSid) {
            $unwantedSids += $ruleSid
        }
    }
    try {
        & icacls.exe $Path '/inheritance:r' '/Q' | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "icacls could not remove ACL inheritance." }
        foreach ($sid in $unwantedSids) {
            & icacls.exe $Path '/remove' "*$sid" '/Q' | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "icacls could not remove permission entry '*$sid'." }
        }
        if ($hasServiceDeny) {
            & icacls.exe $Path '/remove:d' "*$($identity.Sid)" '/Q' | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "icacls could not remove a deny entry for the service account." }
        }
        if ($hasSystemDeny) {
            & icacls.exe $Path '/remove:d' "*$systemSid" '/Q' | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "icacls could not remove a deny entry for SYSTEM." }
        }
        & icacls.exe $Path '/grant:r' "$($identity.Name):F" 'SYSTEM:F' '/Q' | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "icacls could not grant the service account and SYSTEM full control." }
    } catch {
        throw "Could not restrict the GRAVEL credential file to the service account '$($identity.Name)' and SYSTEM: $Path. $($_.Exception.Message)"
    }
    $acl = Get-Acl -LiteralPath $Path
    if (-not $acl.AreAccessRulesProtected) {
        throw "GRAVEL credential file still inherits permissions: $Path"
    }
    foreach ($rule in $acl.Access) {
        if ($rule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Deny) {
            throw "GRAVEL credential file has an unexpected deny entry at $Path."
        }
        try {
            $ruleSid = ConvertTo-GravelSidValue $rule.IdentityReference
        } catch {
            throw "GRAVEL credential file has an unresolved permission entry '$($rule.IdentityReference.Value)' at $Path"
        }
        if ($ruleSid -ne $identity.Sid -and $ruleSid -ne $systemSid) {
            throw "GRAVEL credential file has an unexpected permission for '$($rule.IdentityReference.Value)' at $Path. Only the service account '$($identity.Name)' and SYSTEM may have access."
        }
    }
}

function Assert-GravelSecretsAcl {
    param(
        [Parameter(Mandatory = $true)][string]$SecretsPath,
        [string]$ServiceAccount,
        [switch]$SkipCredentialFiles
    )
    if (-not (Test-Path -LiteralPath $SecretsPath)) {
        throw "Secrets directory not found: $SecretsPath"
    }
    $serviceSid = $null
    if ([string]::IsNullOrWhiteSpace($ServiceAccount)) {
        $task = $null
        if (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) {
            $task = Get-ScheduledTask -TaskName 'GRAVEL-Network-Server' -ErrorAction SilentlyContinue
        }
        if ($task -and $task.Principal -and -not [string]::IsNullOrWhiteSpace([string]$task.Principal.UserId)) {
            $ServiceAccount = [string]$task.Principal.UserId
        } else {
            $ServiceAccount = "$env:USERDOMAIN\$env:USERNAME"
        }
    }
    try {
        if ($ServiceAccount -match '^S-1-') { $sid = [System.Security.Principal.SecurityIdentifier]::new($ServiceAccount) }
        else { $sid = [System.Security.Principal.NTAccount]::new($ServiceAccount).Translate([System.Security.Principal.SecurityIdentifier]) }
        $serviceSid = $sid.Value
    } catch {
        throw "Could not resolve the GRAVEL service account '$ServiceAccount' for the Secrets ACL check."
    }
    $systemSid = [System.Security.Principal.SecurityIdentifier]::new([System.Security.Principal.WellKnownSidType]::LocalSystemSid, $null).Value
    $acl = Get-Acl -LiteralPath $SecretsPath
    if (-not $acl.AreAccessRulesProtected) {
        throw "Secrets ACL error: $SecretsPath still inherits permissions."
    }
    foreach ($rule in $acl.Access) {
        if ($rule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Deny) { continue }
        try {
            $ruleSid = ConvertTo-GravelSidValue $rule.IdentityReference
        } catch {
            throw "Secrets ACL error: unresolved permission entry '$($rule.IdentityReference.Value)' at $SecretsPath."
        }
        if ($ruleSid -ne $serviceSid -and $ruleSid -ne $systemSid) {
            throw "Secrets ACL error: unexpected permission for '$($rule.IdentityReference.Value)' at $SecretsPath. Only the GRAVEL service account and SYSTEM may have access."
        }
    }
    if ($SkipCredentialFiles) { return $serviceSid }
    $secrets = @(Get-ChildItem -LiteralPath $SecretsPath -File -Force -ErrorAction SilentlyContinue)
    if ($secrets.Count -eq 0) {
        throw "Secrets directory has no credential files: $SecretsPath"
    }
    foreach ($secret in $secrets) {
        $fileAcl = Get-Acl -LiteralPath $secret.FullName
        if (-not $fileAcl.AreAccessRulesProtected) {
            throw "Secrets ACL error: $($secret.FullName) still inherits permissions."
        }
        foreach ($rule in $fileAcl.Access) {
            if ($rule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Deny) { continue }
            try {
                $ruleSid = ConvertTo-GravelSidValue $rule.IdentityReference
            } catch {
                throw "Secrets ACL error: unresolved permission entry '$($rule.IdentityReference.Value)' at $($secret.FullName)."
            }
            if ($ruleSid -ne $serviceSid -and $ruleSid -ne $systemSid) {
                throw "Secrets ACL error: unexpected permission for '$($rule.IdentityReference.Value)' at $($secret.FullName)."
            }
        }
    }
    return $serviceSid
}

function Test-GravelSupportedPostgresHost {
    param([string]$Value)
    $trimmed = ([string]$Value).Trim()
    return ($trimmed -eq '127.0.0.1' -or $trimmed -ieq 'localhost')
}

function Assert-GravelSupportedPostgresHost {
    param(
        [string]$Value,
        [string]$Label = 'PostgreSQL host'
    )
    $trimmed = ([string]$Value).Trim()
    if ($trimmed -eq '127.0.0.1') { return '127.0.0.1' }
    if ($trimmed -ieq 'localhost') { return 'localhost' }
    $hint = if (([string]$Value).Trim() -eq '::1') {
        ' IPv6 loopback ::1 is not supported by the managed PostgreSQL configuration.'
    } else {
        ''
    }
    throw "$Label must remain loopback-only and supported (127.0.0.1 or localhost).$hint Got: $Value"
}

function Resolve-GravelNetworkServiceAccount {
    param(
        [Parameter(Mandatory = $true)][string]$DataRoot,
        [string]$TaskName = 'GRAVEL-Network-Server',
        [string]$Caller = 'GRAVEL network script',
        [switch]$RequireCurrentAccount
    )
    $DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
    $taskAccount = Get-GravelScheduledTaskAccount -TaskName $TaskName
    try {
        $identity = Get-GravelInitializedServiceAccount -DataRoot $DataRoot -TaskAccount $taskAccount
    } catch {
        $current = Get-GravelCurrentWindowsIdentity
        throw "Cannot establish the GRAVEL service account for '$DataRoot' ($Caller) as '$($current.Name)': $($_.Exception.Message)"
    }
    if ($RequireCurrentAccount) {
        $current = Get-GravelCurrentWindowsIdentity
        if ($current.Sid -ne $identity.Sid) {
            throw "Run $Caller under the initialized GRAVEL service account '$($identity.Name)'. Current account: '$($current.Name)'. DPAPI credentials and DataRoot belong to the service account, and workflow permissions must not be reassigned to '$($current.Name)'."
        }
    }
    return $identity
}

function Assert-GravelServiceIdentityAllowed {
    param(
        [Parameter(Mandatory = $true)][string]$Identity,
        [string]$ServiceName = 'PostgreSQL service'
    )
    if ($Identity -match '(?i)^(LocalSystem|Local System|NT AUTHORITY\\SYSTEM|S-1-5-18|\.)$') {
        throw "Service security drift: $ServiceName runs as LocalSystem. Configure it with a lower-privilege service account (for example NT AUTHORITY\NetworkService or a dedicated account) before deployment."
    }
    return $Identity
}

function Get-GravelWindowsServiceIdentity {
    param(
        [Parameter(Mandatory = $true)][string]$ServiceName,
        [switch]$AllowMissing
    )
    $service = $null
    try {
        $service = Get-Service -Name $ServiceName -ErrorAction Stop
    } catch {
        if ($_.CategoryInfo.Category -ne [System.Management.Automation.ErrorCategory]::ObjectNotFound) {
            throw "Could not query Windows service '$ServiceName': $($_.Exception.Message). Refusing to continue without confirming whether the service exists."
        }
    }
    if (-not $service) {
        if ($AllowMissing) { return $null }
        throw "PostgreSQL service '$ServiceName' was not found. Install the approved PostgreSQL 16 x64 Windows service first."
    }
    try {
        $wmi = Get-CimInstance Win32_Service -Filter ("Name='" + $ServiceName.Replace("'", "''") + "'") -ErrorAction Stop
    } catch {
        throw "Could not query the Windows service identity for PostgreSQL service '$ServiceName' with WMI: $($_.Exception.Message). Refusing to continue without confirming the service account."
    }
    if (-not $wmi -or [string]::IsNullOrWhiteSpace([string]$wmi.StartName)) {
        throw "PostgreSQL service '$ServiceName' exists, but its Windows service identity could not be determined. Refusing to continue without confirming the service account."
    }
    return [string]$wmi.StartName
}

function Assert-GravelPostgresServiceNotLocalSystem {
    param(
        [Parameter(Mandatory = $true)][string]$ServiceName,
        [switch]$AllowMissing
    )
    $identity = Get-GravelWindowsServiceIdentity -ServiceName $ServiceName -AllowMissing:$AllowMissing
    if ($null -eq $identity) { return $null }
    [void](Assert-GravelServiceIdentityAllowed -Identity $identity -ServiceName "PostgreSQL service '$ServiceName'")
    return $identity
}

function Get-GravelMissingCaCertificateFailure {
    param([Parameter(Mandatory = $true)][string]$Path)
    return "Caddy root CA certificate is missing: $Path. Caddy did not create its internal CA certificate. Check the Caddy log and CaddyData permissions, then restart GRAVEL."
}

function Write-GravelStartupFailureLog {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Report
    )
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    [System.IO.File]::AppendAllText($Path, $Report + [Environment]::NewLine + '-----' + [Environment]::NewLine, ([System.Text.UTF8Encoding]::new($false)))
    return $Path
}

function Get-GravelStartupFailureError {
    param(
        [string]$AclFailure,
        [string]$CaCertificateFailure,
        [bool]$LoopbackOk,
        [string]$ListenerStateText,
        [string]$ReadinessMessages,
        [string]$HttpsHealthLog,
        [string]$LastHttpsHealthDiagnostic,
        [string]$LanHostname,
        [int]$LanHttpsPort,
        [string]$StartupFailureLog,
        [string]$ProcessStateText
    )
    $caDetail = if ($CaCertificateFailure) { " CA certificate failure: $CaCertificateFailure" } else { '' }
    $processDetail = if ($ProcessStateText) { " Caddy process state: $ProcessStateText" } else { '' }
    if ($AclFailure) {
        return "GRAVEL Caddy CA private-key permission check failed: $AclFailure$processDetail See $StartupFailureLog"
    }
    if ($CaCertificateFailure) {
        return "GRAVEL network server did not start: $CaCertificateFailure$processDetail Diagnostics: $StartupFailureLog"
    }
    if (-not $LoopbackOk) {
        return "GRAVEL network server did not confirm loopback-only FastCGI and Tailscale listeners. Observed: $ListenerStateText Reason: $ReadinessMessages$processDetail$caDetail Diagnostics: $StartupFailureLog"
    }
    return "GRAVEL network server (Caddy + php-cgi) did not pass the HTTPS health check for https://${LanHostname}:${LanHttpsPort}/up with hostname and certificate validation. PHP diagnostics: $HttpsHealthLog. Last failure: $LastHttpsHealthDiagnostic$processDetail$caDetail Listener state: $ListenerStateText Diagnostics: $StartupFailureLog"
}
