# Shared safety checks for GRAVEL Network deployment scripts.
# This file is dot-sourced by Register-GravelNetworkService.ps1,
# Build-GravelNetworkPackage.ps1, and Test-GravelNetworkPackage.ps1.

$script:GravelVcRuntimeDlls = @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')
$script:GravelVcRuntimeApprovedVersion = '14.52.37029.0'
$script:GravelVcRuntimePinnedSha256 = @{
    'msvcp140.dll'        = '59d325227321d52b9a523ea401ce6787a5d59f78229a0ff3a6f124e5d3445685'
    'vcruntime140.dll'    = 'eb1ee979bf02324712346e5bdbfc59c785388bc50d18cc2688aae4b0734915a0'
    'vcruntime140_1.dll'  = 'a14b4a42a2c6df04d6d53a8340816023d953406f7f3d94996c7cab30c414ff63'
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
        throw "GRAVEL DataRoot was not found: $DataRoot. Run Initialize-GravelNetwork.ps1 under the GRAVEL service account before registering the server task."
    }
    $networkConfigPath = Join-Path $DataRoot 'network.json'
    if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
        throw "GRAVEL network profile is missing: $networkConfigPath. Run Initialize-GravelNetwork.ps1 under the GRAVEL service account before registering the server task."
    }
    $secretsPath = Join-Path $DataRoot 'Secrets'
    $aclPath = if (Test-Path -LiteralPath $secretsPath -PathType Container) { $secretsPath } else { $DataRoot }
    try {
        $acl = Get-Acl -LiteralPath $aclPath
    } catch {
        $current = Get-GravelCurrentWindowsIdentity
        throw "Cannot read the GRAVEL data ACL at '$aclPath' as '$($current.Name)'. Run Register-GravelNetworkService.ps1 under the initialized GRAVEL service account. Nothing was registered."
    }
    if (-not $acl.AreAccessRulesProtected) {
        throw "GRAVEL data ACL inheritance is enabled at '$aclPath'. Run Initialize-GravelNetwork.ps1 -Resume under the GRAVEL service account to restore the restricted ACL before registering the server task."
    }
    $systemSid = [System.Security.Principal.SecurityIdentifier]::new([System.Security.Principal.WellKnownSidType]::LocalSystemSid, $null).Value
    $serviceSids = New-Object System.Collections.Generic.List[string]
    foreach ($rule in @($acl.Access)) {
        if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { continue }
        if ($rule.IsInherited) { continue }
        try {
            $ruleSid = ConvertTo-GravelSidValue $rule.IdentityReference
        } catch {
            throw "Could not resolve an ACL entry on '$aclPath'. Repair the GRAVEL data ACL with Initialize-GravelNetwork.ps1 -Resume before registering the server task."
        }
        if ($ruleSid -eq $systemSid) { continue }
        if (-not $serviceSids.Contains($ruleSid)) { $serviceSids.Add($ruleSid) }
    }
    if ($serviceSids.Count -ne 1) {
        throw "Cannot establish the initialized GRAVEL service account from '$aclPath'. Expected exactly one non-SYSTEM account, but found $($serviceSids.Count). Repair the DataRoot ACL with Initialize-GravelNetwork.ps1 -Resume under the GRAVEL service account before registering the server task."
    }
    $serviceIdentity = Resolve-GravelAccountIdentity -Account $serviceSids[0] -Label 'initialized GRAVEL service account'
    if (-not [string]::IsNullOrWhiteSpace($TaskAccount)) {
        $taskIdentity = Resolve-GravelAccountIdentity -Account $TaskAccount -Label 'existing server task account'
        if ($taskIdentity.Sid -ne $serviceIdentity.Sid) {
            throw "Existing server task account '$($taskIdentity.Name)' does not match the initialized GRAVEL service account '$($serviceIdentity.Name)' that owns DataRoot and the DPAPI secrets. Refusing to replace the task. Run Register-GravelNetworkService.ps1 under '$($serviceIdentity.Name)' or repair the profile with Initialize-GravelNetwork.ps1 -Resume."
        }
    }
    return $serviceIdentity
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
        [string]$PidFile
    )
    $stopped = $false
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
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($PidFile) -and (Test-Path -LiteralPath $PidFile -PathType Leaf)) {
        try {
            $text = (Get-Content -LiteralPath $PidFile -Raw -ErrorAction Stop).Trim()
            if ($text -eq [string]$ProcessId) {
                Remove-Item -LiteralPath $PidFile -Force -ErrorAction SilentlyContinue
            }
        } catch { }
    }
    return $stopped
}
