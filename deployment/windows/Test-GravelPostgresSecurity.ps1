[CmdletBinding()]
param(
    [string]$ServiceName = 'postgresql-x64-16',
    [string]$DataDirectory,
    [ValidateRange(1, 65535)]
    [int]$DatabasePort = 5432,
    [string]$DatabaseName = 'gravel',
    [string]$AppRole = 'gravel_app',
    [string]$BackupRole = 'gravel_backup',
    [string]$MaintRole = 'gravel_maint',
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$PsqlPath,
    [switch]$ConfigOnly
)

$ErrorActionPreference = 'Stop'

function Assert-GravelPgIdentifier([string]$Value, [string]$Label) {
    if ($Value -notmatch '^[a-z_][a-z0-9_]*$') {
        throw "$Label is not a simple lowercase PostgreSQL identifier: $Value"
    }
}
Assert-GravelPgIdentifier $DatabaseName 'DatabaseName'
Assert-GravelPgIdentifier $AppRole 'AppRole'
Assert-GravelPgIdentifier $BackupRole 'BackupRole'
Assert-GravelPgIdentifier $MaintRole 'MaintRole'

function Get-GravelPostgresDataDirectory([string]$Name) {
    $wmi = Get-CimInstance Win32_Service -Filter ("Name='" + $Name.Replace("'", "''") + "'") -ErrorAction SilentlyContinue
    if (-not $wmi) { return $null }
    if ($wmi.PathName -match '(?i)(?:^|\s)-D\s+"([^"]+)"') { return $Matches[1] }
    if ($wmi.PathName -match '(?i)(?:^|\s)-D\s+(\S+)') { return $Matches[1] }
    return $null
}

function Get-GravelListenerAddresses([int]$Port) {
    $addresses = @()
    $connectionCmd = Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue
    if ($connectionCmd) {
        $addresses = @(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue | ForEach-Object { [string]$_.LocalAddress })
    } else {
        $pattern = '^\s*TCP\s+(?<addr>\S+):' + $Port + '\s+\S+\s+LISTENING\s+'
        foreach ($line in (& netstat.exe -ano -p tcp 2>$null)) {
            if ($line -match $pattern) {
                $addr = $Matches['addr']
                $addresses += $addr.Substring(0, $addr.LastIndexOf(':')).Trim('[', ']')
            }
        }
    }
    return @($addresses | Where-Object { $_ } | Select-Object -Unique)
}

function Get-GravelServiceFailureActions([string]$Name) {
    $key = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
    $props = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
    if (-not $props -or -not ($props.PSObject.Properties.Name -contains 'FailureActions')) { return $null }
    $bytes = [byte[]]$props.FailureActions
    if (-not $bytes -or $bytes.Length -lt 20) { return $null }
    # Layout: reset period (0), message/command offsets (4, 8), action count (12),
    # offset to the first SC_ACTION entry (16), then 8 bytes per action (type, delay).
    $reset = [BitConverter]::ToUInt32($bytes, 0)
    $count = [BitConverter]::ToUInt32($bytes, 12)
    $start = [BitConverter]::ToUInt32($bytes, 16)
    if ($start -lt 20 -or $start -gt $bytes.Length) { $start = 20 }
    $actions = @()
    for ($i = 0; $i -lt $count -and ($start + ($i * 8) + 8) -le $bytes.Length; $i++) {
        $offset = $start + ($i * 8)
        $actions += [pscustomobject]@{
            Type = [BitConverter]::ToUInt32($bytes, $offset)
            Delay = [BitConverter]::ToUInt32($bytes, $offset + 4)
        }
    }
    return [pscustomobject]@{ ResetPeriod = $reset; Actions = $actions }
}

function Assert-GravelSecretsAcl([string]$SecretsPath, [string]$ServiceAccount) {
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
            $ruleSid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
        } catch {
            throw "Secrets ACL error: unresolved permission entry '$($rule.IdentityReference.Value)' at $SecretsPath."
        }
        if ($ruleSid -ne $serviceSid -and $ruleSid -ne $systemSid) {
            throw "Secrets ACL error: unexpected permission for '$($rule.IdentityReference.Value)' at $SecretsPath. Only the GRAVEL service account and SYSTEM may have access."
        }
    }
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
            $ruleSid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
            if ($ruleSid -ne $serviceSid -and $ruleSid -ne $systemSid) {
                throw "Secrets ACL error: unexpected permission for '$($rule.IdentityReference.Value)' at $($secret.FullName)."
            }
        }
    }
    return $serviceSid
}

function Get-GravelPgSetting([string]$Path, [string]$Key) {
    $pattern = '^\s*' + [regex]::Escape($Key) + '\s*=\s*(?<value>.+?)\s*(?:#.*)?$'
    $value = $null
    foreach ($line in (Get-Content -LiteralPath $Path)) {
        if ($line -match $pattern) {
            $value = $Matches['value'].Trim().Trim("'").Trim('"')
        }
    }
    return $value
}

$checks = New-Object System.Collections.Generic.List[string]
if (-not $DataDirectory) {
    if ($ConfigOnly) { throw 'DataDirectory is required with -ConfigOnly.' }
    $DataDirectory = Get-GravelPostgresDataDirectory $ServiceName
    if (-not $DataDirectory) {
        throw "PostgreSQL service '$ServiceName' was not found or its data directory could not be detected. Pass -DataDirectory or install the approved PostgreSQL 16 x64 service."
    }
}
$DataDirectory = [System.IO.Path]::GetFullPath($DataDirectory)
$pgConf = Join-Path $DataDirectory 'postgresql.conf'
$managedConf = Join-Path $DataDirectory 'postgresql.gravel.conf'
$pgHba = Join-Path $DataDirectory 'pg_hba.conf'
foreach ($required in @($pgConf, $managedConf, $pgHba)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
        throw "PostgreSQL security configuration is incomplete: missing $required. Run Set-GravelPostgresSecurity.ps1."
    }
}

# 1. postgresql.conf must include the managed file last so it overrides earlier settings.
$includeLine = "include = 'postgresql.gravel.conf'"
$activeConfLines = @(Get-Content -LiteralPath $pgConf | Where-Object { $_ -notmatch '^\s*(#|$)' })
if ($activeConfLines.Count -eq 0 -or $activeConfLines[$activeConfLines.Count - 1].Trim() -ne $includeLine) {
    throw "Configuration drift: postgresql.conf must end with the managed include line: $includeLine"
}
$checks.Add('postgresql.conf includes managed settings last')

# 2. Loopback-only listen_addresses, expected port, SCRAM password encryption.
$listen = Get-GravelPgSetting $managedConf 'listen_addresses'
if ($listen -ne '127.0.0.1') {
    throw "Configuration drift: listen_addresses must be exactly '127.0.0.1' (loopback only). Found: '$listen'"
}
$port = Get-GravelPgSetting $managedConf 'port'
if ([string]$port -ne [string]$DatabasePort) {
    throw "Configuration drift: managed PostgreSQL port must be $DatabasePort. Found: '$port'"
}
$encryption = Get-GravelPgSetting $managedConf 'password_encryption'
if ($encryption -ne 'scram-sha-256') {
    throw "Configuration drift: password_encryption must be 'scram-sha-256'. Found: '$encryption'"
}
$checks.Add("Loopback-only listener 127.0.0.1:$DatabasePort with SCRAM-SHA-256")

# 3. pg_hba.conf must match the managed allow/reject rules exactly.
$expectedHba = @(
    'local all all reject',
    "host $DatabaseName $AppRole 127.0.0.1/32 scram-sha-256",
    "host $DatabaseName $BackupRole 127.0.0.1/32 scram-sha-256",
    "host all $MaintRole 127.0.0.1/32 scram-sha-256",
    'host all postgres 127.0.0.1/32 scram-sha-256',
    'host all all 127.0.0.1/32 reject',
    'host all all ::1/128 reject',
    'host all all 0.0.0.0/0 reject',
    'host all all ::/0 reject'
)
$actualHba = @()
foreach ($line in (Get-Content -LiteralPath $pgHba)) {
    $trimmed = $line.Trim()
    if ($trimmed -eq '' -or $trimmed.StartsWith('#')) { continue }
    $actualHba += (($trimmed -replace '\s+', ' '))
}
if ($actualHba.Count -ne $expectedHba.Count) {
    throw "Configuration drift: pg_hba.conf has $($actualHba.Count) active rules; expected $($expectedHba.Count). Run Set-GravelPostgresSecurity.ps1."
}
for ($i = 0; $i -lt $expectedHba.Count; $i++) {
    if ($actualHba[$i] -cne $expectedHba[$i]) {
        throw "Configuration drift: pg_hba.conf rule $($i + 1) is '$($actualHba[$i])'; expected '$($expectedHba[$i])'."
    }
}
foreach ($rule in $actualHba) {
    if ($rule -match '(?i)\b(trust|md5|password|peer)\b') {
        throw "Insecure pg_hba.conf authentication method found: $rule"
    }
}
$checks.Add('pg_hba.conf permits only required loopback SCRAM rules and rejects all remote access')

if ($ConfigOnly) {
    Write-Host 'GRAVEL PostgreSQL configuration validation OK (config-only).'
    foreach ($check in $checks) { Write-Host "  [OK] $check" }
    return
}

# 4. Service detection, running state, startup mode, and recovery actions.
$service = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if (-not $service) {
    throw "PostgreSQL service '$ServiceName' was not found. Install the approved PostgreSQL 16 x64 Windows service."
}
if ($service.Status -ne 'Running') {
    throw "PostgreSQL service '$ServiceName' is not running (status: $($service.Status)). Start it and check the PostgreSQL log under $DataDirectory\log."
}
if ([string]$service.StartType -ne 'Automatic') {
    throw "Configuration drift: PostgreSQL service '$ServiceName' startup type is '$($service.StartType)'; expected Automatic."
}
$serviceWmi = Get-CimInstance Win32_Service -Filter ("Name='" + $ServiceName.Replace("'", "''") + "'") -ErrorAction SilentlyContinue
if (-not $serviceWmi) {
    throw "PostgreSQL service '$ServiceName' could not be queried as a native Windows service."
}
$serviceIdentity = [string]$serviceWmi.StartName
if ($serviceIdentity -match '(?i)^(LocalSystem|NT AUTHORITY\\SYSTEM|S-1-5-18|\.)$') {
    throw "Service security drift: PostgreSQL service '$ServiceName' runs as LocalSystem. Configure it with a lower-privilege service account (for example NT AUTHORITY\NetworkService or a dedicated account) before deployment."
}
# sc.exe qfailure text is localized. The registry FailureActions value is language independent.
$recoveryOutput = (& sc.exe qfailure $ServiceName 2>&1) -join "`n"
$failureActions = Get-GravelServiceFailureActions $ServiceName
if (-not $failureActions -or $failureActions.ResetPeriod -ne 86400 -or $failureActions.Actions.Count -lt 3) {
    throw "Configuration drift: PostgreSQL service '$ServiceName' has missing or unexpected recovery settings (reset period 86400 and 3 restart actions expected). Run Set-GravelPostgresSecurity.ps1."
}
for ($i = 0; $i -lt 3; $i++) {
    $action = $failureActions.Actions[$i]
    $expectedDelay = @(5000, 10000, 60000)[$i]
    if ($action.Type -ne 1 -or $action.Delay -ne $expectedDelay) {
        throw "Configuration drift: PostgreSQL service '$ServiceName' recovery action $($i + 1) must be RESTART after $expectedDelay ms. Run Set-GravelPostgresSecurity.ps1. sc.exe qfailure output: $recoveryOutput"
    }
}
$checks.Add("Service $ServiceName is Running, Automatic, recovery configured, identity '$serviceIdentity'")

# 5. Windows Firewall inbound block rule for PostgreSQL TCP port.
$firewallName = "GRAVEL PostgreSQL Block TCP $DatabasePort"
$rule = Get-NetFirewallRule -DisplayName $firewallName -ErrorAction SilentlyContinue
if (-not $rule) {
    throw "Configuration drift: Windows Firewall rule '$firewallName' is missing. Run Set-GravelPostgresSecurity.ps1."
}
if ([string]$rule.Enabled -ne 'True' -or [string]$rule.Action -ne 'Block' -or [string]$rule.Direction -ne 'Inbound') {
    throw "Configuration drift: Windows Firewall rule '$firewallName' must be enabled, inbound, and Block."
}
$profileText = [string]$rule.Profile
if ($profileText -notmatch 'Any' -and ($profileText -notmatch 'Domain' -or $profileText -notmatch 'Private' -or $profileText -notmatch 'Public')) {
    throw "Configuration drift: Windows Firewall rule '$firewallName' must cover all profiles (Domain, Private, Public)."
}
$portFilter = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $rule
$localPortText = (@($portFilter.LocalPort) -join ',')
if ([string]$portFilter.Protocol -ne 'TCP' -or $localPortText -notmatch "(^|,)$DatabasePort($|,)") {
    throw "Configuration drift: Windows Firewall rule '$firewallName' must block TCP port $DatabasePort."
}
$checks.Add("Firewall blocks inbound TCP $DatabasePort on all profiles")

# 6. PostgreSQL must listen on loopback only; readiness check.
$addresses = @(Get-GravelListenerAddresses $DatabasePort)
if ($addresses.Count -eq 0) {
    throw "PostgreSQL service '$ServiceName' is running but is not listening on port $DatabasePort. Check listen_addresses, port, and the PostgreSQL log under $DataDirectory\log."
}
foreach ($address in $addresses) {
    if ($address -ne '127.0.0.1' -and $address -ne '::1') {
        throw "Configuration drift: PostgreSQL is listening on non-loopback address '$address' (port $DatabasePort). Refusing to accept this configuration; fix listen_addresses and restart the service."
    }
}
if ($addresses -notcontains '127.0.0.1') {
    throw "PostgreSQL is not listening on required loopback address 127.0.0.1:$DatabasePort. Found: $($addresses -join ', ')"
}
$checks.Add("PostgreSQL listens only on loopback ($($addresses -join ', '))")

# 6b. DataRoot\Secrets ACL must allow only the service account and SYSTEM.
$secretsPath = Join-Path ([System.IO.Path]::GetFullPath($DataRoot)) 'Secrets'
$serviceSid = Assert-GravelSecretsAcl $secretsPath $null
$checks.Add("Secrets directory ACL is restricted to the service account and SYSTEM")

# 7. Role attributes and privileges, checked with the maintenance role DPAPI credential.
if (-not $PsqlPath) {
    $wmi = Get-CimInstance Win32_Service -Filter ("Name='" + $ServiceName.Replace("'", "''") + "'") -ErrorAction SilentlyContinue
    if ($wmi -and $wmi.PathName -match '^"([^"]+)"') {
        $candidate = Join-Path (Split-Path -Parent $Matches[1]) 'psql.exe'
        if (Test-Path -LiteralPath $candidate) { $PsqlPath = $candidate }
    }
    if (-not $PsqlPath) {
        $candidate = Join-Path $env:ProgramFiles 'PostgreSQL\16\bin\psql.exe'
        if (Test-Path -LiteralPath $candidate) { $PsqlPath = $candidate }
    }
    if (-not $PsqlPath) {
        $command = Get-Command psql.exe -ErrorAction SilentlyContinue
        if ($command) { $PsqlPath = $command.Source }
    }
}
if (-not $PsqlPath -or -not (Test-Path -LiteralPath $PsqlPath)) {
    throw "psql.exe was not found for role validation. Pass -PsqlPath from the approved PostgreSQL 16 installation."
}
$networkPath = Join-Path ([System.IO.Path]::GetFullPath($DataRoot)) 'network.json'
if (-not (Test-Path -LiteralPath $networkPath)) {
    throw "GRAVEL network profile not found at $networkPath; cannot locate the maintenance role credential for role validation."
}
$network = Get-Content -LiteralPath $networkPath -Raw | ConvertFrom-Json
$liveMaintRole = if ($network.maintenance_database_user) { [string]$network.maintenance_database_user } else { $MaintRole }
$maintSecretPath = if ($network.maintenance_password_file) { [string]$network.maintenance_password_file } else { Join-Path ([System.IO.Path]::GetFullPath($DataRoot)) 'Secrets\postgres-maintenance-password.xml' }
if (-not (Test-Path -LiteralPath $maintSecretPath)) {
    throw "Encrypted maintenance credential not found: $maintSecretPath. Run Initialize-GravelPostgresRoles.ps1."
}
$maintSecure = Import-Clixml -LiteralPath $maintSecretPath
$pointer = [IntPtr]::Zero
try {
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($maintSecure)
    $env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)

    $roleSql = "SELECT rolname, rolsuper::text, rolcreatedb::text, rolcreaterole::text, rolreplication::text, rolbypassrls::text FROM pg_roles WHERE rolname IN ('$AppRole','$BackupRole','$liveMaintRole') ORDER BY rolname;"
    $roleRows = @(& $PsqlPath --host 127.0.0.1 --port $DatabasePort --username $liveMaintRole --dbname $DatabaseName --no-password --tuples-only --no-align --field-separator '|' --command $roleSql)
    if ($LASTEXITCODE -ne 0) {
        throw "Could not validate PostgreSQL roles using maintenance role '$liveMaintRole' (readiness/connection check failed)."
    }
    $roles = @{}
    foreach ($row in $roleRows) {
        $line = $row.Trim()
        if ($line -eq '') { continue }
        $fields = @($line -split '\|')
        if ($fields.Count -eq 6) { $roles[$fields[0]] = $fields }
    }
    foreach ($requiredRole in @($AppRole, $BackupRole, $liveMaintRole)) {
        if (-not $roles.ContainsKey($requiredRole)) {
            throw "Required PostgreSQL role '$requiredRole' is missing. Run Initialize-GravelPostgresRoles.ps1."
        }
    }
    $appRoleRow = $roles[$AppRole]
    if ($appRoleRow[1] -ne 'false' -or $appRoleRow[2] -ne 'false' -or $appRoleRow[3] -ne 'false' -or $appRoleRow[4] -ne 'false' -or $appRoleRow[5] -ne 'false') {
        throw "Role drift: application role '$AppRole' must be NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS."
    }
    $backupRoleRow = $roles[$BackupRole]
    if ($backupRoleRow[1] -ne 'false' -or $backupRoleRow[2] -ne 'false' -or $backupRoleRow[3] -ne 'false' -or $backupRoleRow[4] -ne 'false' -or $backupRoleRow[5] -ne 'false') {
        throw "Role drift: backup role '$BackupRole' must be NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS."
    }
    $maintRoleRow = $roles[$liveMaintRole]
    if ($maintRoleRow[1] -ne 'false' -or $maintRoleRow[2] -ne 'true' -or $maintRoleRow[3] -ne 'false' -or $maintRoleRow[4] -ne 'false' -or $maintRoleRow[5] -ne 'false') {
        throw "Role drift: maintenance role '$liveMaintRole' must be NOSUPERUSER CREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS."
    }

    $privSql = "SELECT has_database_privilege('$AppRole','$DatabaseName','CONNECT')::text, has_database_privilege('$AppRole','$DatabaseName','CREATE')::text, has_database_privilege('$AppRole','$DatabaseName','TEMP')::text, has_schema_privilege('$AppRole','public','USAGE')::text, has_schema_privilege('$AppRole','public','CREATE')::text, has_database_privilege('$BackupRole','$DatabaseName','CONNECT')::text, has_schema_privilege('$BackupRole','public','USAGE')::text, has_schema_privilege('$BackupRole','public','CREATE')::text, pg_has_role('$liveMaintRole','pg_signal_backend','MEMBER')::text;"
    $privOutput = @(& $PsqlPath --host 127.0.0.1 --port $DatabasePort --username $liveMaintRole --dbname $DatabaseName --no-password --tuples-only --no-align --field-separator '|' --command $privSql)
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not validate PostgreSQL role privileges using the maintenance role.'
    }
    $privParts = @((@($privOutput | Where-Object { $_.Trim() -ne '' })[0]).Trim() -split '\|')
    if ($privParts.Count -ne 9) {
        throw 'Unexpected result while validating PostgreSQL role privileges.'
    }
    if ($privParts[0] -ne 'true' -or $privParts[1] -ne 'false' -or $privParts[2] -ne 'false' -or $privParts[3] -ne 'true' -or $privParts[4] -ne 'false') {
        throw "Privilege drift: application role '$AppRole' must have CONNECT/USAGE but must not have CREATE or TEMP on database '$DatabaseName' or schema public."
    }
    if ($privParts[5] -ne 'true' -or $privParts[6] -ne 'true' -or $privParts[7] -ne 'false') {
        throw "Privilege drift: backup role '$BackupRole' must have CONNECT/USAGE and must not have CREATE on database '$DatabaseName' or schema public."
    }
    if ($privParts[8] -ne 'true') {
        throw "Privilege drift: maintenance role '$liveMaintRole' must be a member of pg_signal_backend for safe restore cutover."
    }
    $checks.Add("Roles verified: $AppRole (DML runtime), $BackupRole (SELECT backup), $liveMaintRole (maintenance, no superuser)")
    $checks.Add('Database connection readiness verified (SELECT 1 query path as maintenance role)')
} finally {
    Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
    if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
}

Write-Host 'GRAVEL PostgreSQL security validation OK.'
foreach ($check in $checks) { Write-Host "  [OK] $check" }
