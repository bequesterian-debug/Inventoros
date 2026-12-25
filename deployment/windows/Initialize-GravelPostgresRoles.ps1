[CmdletBinding()]
param(
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$ServiceName = 'postgresql-x64-16',
    [string]$PsqlPath,
    [string]$SuperUser = 'postgres',
    [switch]$ValidateOnly,
    [switch]$RepairCredentialAcls
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'GravelNetworkCommon.ps1')
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$networkPath = Join-Path $DataRoot 'network.json'
if (-not (Test-Path -LiteralPath $networkPath)) {
    throw "GRAVEL network profile not found at $networkPath. Run Initialize-GravelNetwork.ps1 first."
}

function Assert-GravelPgIdentifier([string]$Value, [string]$Label) {
    if ($Value -notmatch '^[a-z_][a-z0-9_]*$') {
        throw "$Label must be a simple lowercase PostgreSQL identifier (letters, digits, underscore; must start with a letter or underscore): $Value"
    }
}

function Convert-GravelSecureToText([System.Security.SecureString]$Secure) {
    $pointer = [IntPtr]::Zero
    try {
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    } finally {
        if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
    }
}

function ConvertTo-GravelSqlLiteral([string]$Value) {
    return $Value.Replace("'", "''")
}

function Get-GravelDpapiPassword([string]$Path, [string]$Label) {
    if (Test-Path -LiteralPath $Path) {
        $existing = Import-Clixml -LiteralPath $Path
        if ($existing -isnot [System.Security.SecureString] -or $existing.Length -lt 1) {
            throw "Encrypted PostgreSQL credential for $Label is not a valid non-empty DPAPI SecureString: $Path"
        }
        return [pscustomobject]@{ Secure = $existing; Persist = $false }
    }
    $secure = Read-Host "PostgreSQL password for $Label ($Path)" -AsSecureString
    if ($secure.Length -lt 1) { throw "The PostgreSQL password for $Label cannot be empty." }
    return [pscustomobject]@{ Secure = $secure; Persist = $true }
}

function Protect-GravelCredentialFileAcl([string]$Path, $ServiceIdentity) {
    [void](Set-GravelProtectedFileAcl -Path $Path -Account $ServiceIdentity.Name)
}

$network = Get-Content -LiteralPath $networkPath -Raw | ConvertFrom-Json
$databaseHost = Assert-GravelSupportedPostgresHost -Value ([string]$network.database_host) -Label 'PostgreSQL host'
$databaseName = [string]$network.database_name
$appRole = [string]$network.database_user
$backupRole = if ($network.backup_database_user) { [string]$network.backup_database_user } else { 'gravel_backup' }
$maintRole = if ($network.maintenance_database_user) { [string]$network.maintenance_database_user } else { 'gravel_maint' }
$databasePort = if ($network.database_port) { [int]$network.database_port } else { 5432 }
Assert-GravelPgIdentifier $databaseName 'database_name'
Assert-GravelPgIdentifier $appRole 'database_user'
Assert-GravelPgIdentifier $backupRole 'backup_database_user'
Assert-GravelPgIdentifier $maintRole 'maintenance_database_user'

# Authoritative service-account check. This validates the current account,
# the protected DataRoot/Secrets ACL, and any existing server task identity
# before profile changes, credential prompts, or PostgreSQL access.
$serviceIdentity = Resolve-GravelNetworkServiceAccount -DataRoot $DataRoot -Caller 'Initialize-GravelPostgresRoles.ps1' -RequireCurrentAccount

$secretsRoot = Join-Path $DataRoot 'Secrets'
$appSecretPath = if ($network.password_file) { [string]$network.password_file } else { Join-Path $secretsRoot 'postgres-password.xml' }
$backupSecretPath = if ($network.backup_password_file) { [string]$network.backup_password_file } else { Join-Path $secretsRoot 'postgres-backup-password.xml' }
$maintSecretPath = if ($network.maintenance_password_file) { [string]$network.maintenance_password_file } else { Join-Path $secretsRoot 'postgres-maintenance-password.xml' }

if ($RepairCredentialAcls) {
    if ($ValidateOnly) {
        throw 'RepairCredentialAcls cannot be combined with ValidateOnly.'
    }
    if (-not (Test-Path -LiteralPath $secretsRoot -PathType Container)) {
        throw "GRAVEL Secrets directory was not found: $secretsRoot. Run Initialize-GravelNetwork.ps1 -Resume under the GRAVEL service account first. No credential file ACL was changed."
    }
    # The Secrets directory itself must already satisfy the restricted ACL
    # requirement. This repair never weakens the directory permissions.
    [void](Assert-GravelSecretsAcl -SecretsPath $secretsRoot -ServiceAccount $serviceIdentity.Name -SkipCredentialFiles)
    $secretsRootPrefix = [System.IO.Path]::GetFullPath($secretsRoot).TrimEnd('\') + '\'
    $repairPaths = @()
    foreach ($candidate in @($appSecretPath, $backupSecretPath, $maintSecretPath)) {
        if ([string]::IsNullOrWhiteSpace($candidate) -or -not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
        $fullPath = [System.IO.Path]::GetFullPath($candidate)
        if (-not $fullPath.StartsWith($secretsRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Refusing to change the ACL of credential file '$fullPath' because it is outside the protected Secrets directory '$secretsRoot'."
        }
        if ($repairPaths -notcontains $fullPath) { $repairPaths += $fullPath }
    }
    if ($repairPaths.Count -eq 0) {
        throw "No PostgreSQL credential files were found under '$secretsRoot'. No credential file ACL was changed."
    }
    foreach ($Path in $repairPaths) {
        Protect-GravelCredentialFileAcl -Path $Path -ServiceIdentity $serviceIdentity
    }
    [void](Assert-GravelSecretsAcl -SecretsPath $secretsRoot -ServiceAccount $serviceIdentity.Name)
    Write-Host "Repaired protected ACLs for $($repairPaths.Count) PostgreSQL credential file(s) without database access or DPAPI decryption."
    return
}

if (-not $network.backup_database_user -or -not $network.backup_password_file -or -not $network.maintenance_database_user -or -not $network.maintenance_password_file) {
    & (Join-Path $PSScriptRoot 'Update-GravelNetworkProfile.ps1') -DataRoot $DataRoot
    $network = Get-Content -LiteralPath $networkPath -Raw | ConvertFrom-Json
    $databaseHost = Assert-GravelSupportedPostgresHost -Value ([string]$network.database_host) -Label 'PostgreSQL host'
    $backupRole = if ($network.backup_database_user) { [string]$network.backup_database_user } else { 'gravel_backup' }
    $maintRole = if ($network.maintenance_database_user) { [string]$network.maintenance_database_user } else { 'gravel_maint' }
    Assert-GravelPgIdentifier $backupRole 'backup_database_user'
    Assert-GravelPgIdentifier $maintRole 'maintenance_database_user'
    $appSecretPath = if ($network.password_file) { [string]$network.password_file } else { Join-Path $secretsRoot 'postgres-password.xml' }
    $backupSecretPath = if ($network.backup_password_file) { [string]$network.backup_password_file } else { Join-Path $secretsRoot 'postgres-backup-password.xml' }
    $maintSecretPath = if ($network.maintenance_password_file) { [string]$network.maintenance_password_file } else { Join-Path $secretsRoot 'postgres-maintenance-password.xml' }
}

if (-not $appSecretPath -or -not (Test-Path -LiteralPath $appSecretPath)) {
    throw "Encrypted application PostgreSQL credential not found: $appSecretPath"
}

$templatePath = Join-Path (Join-Path $PSScriptRoot 'PostgreSQL') 'roles-and-privileges.sql.template'
if (-not (Test-Path -LiteralPath $templatePath)) {
    throw "PostgreSQL roles SQL template is missing: $templatePath"
}

if (-not $PsqlPath) {
    $service = Get-CimInstance Win32_Service -Filter ("Name='" + $ServiceName.Replace("'", "''") + "'") -ErrorAction SilentlyContinue
    if ($service -and $service.PathName -match '^"([^"]+)"') {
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
    throw 'psql.exe was not found. Install the approved PostgreSQL 16 x64 Windows service or pass -PsqlPath from its bin directory.'
}

if ($ValidateOnly) {
    Write-Host "GRAVEL PostgreSQL role provisioning inputs are valid for database '$databaseName'."
    Write-Host "Roles: $appRole (runtime), $backupRole (backup), $maintRole (maintenance/migrations)."
    Write-Host "psql: $PsqlPath"
    return
}

$appSecure = Import-Clixml -LiteralPath $appSecretPath
if ($appSecure -isnot [System.Security.SecureString] -or $appSecure.Length -lt 1) {
    throw "Encrypted application PostgreSQL credential is not a valid non-empty DPAPI SecureString: $appSecretPath"
}
$backupCredential = Get-GravelDpapiPassword $backupSecretPath "backup role $backupRole"
$maintCredential = Get-GravelDpapiPassword $maintSecretPath "maintenance role $maintRole"
$superSecure = Read-Host "PostgreSQL superuser ($SuperUser) password" -AsSecureString
if ($superSecure.Length -lt 1) { throw 'The PostgreSQL superuser password cannot be empty.' }

$appPassword = Convert-GravelSecureToText $appSecure
$backupPassword = Convert-GravelSecureToText $backupCredential.Secure
$maintPassword = Convert-GravelSecureToText $maintCredential.Secure
$superPassword = Convert-GravelSecureToText $superSecure
if ($appPassword -eq $backupPassword -or $appPassword -eq $maintPassword -or $backupPassword -eq $maintPassword) {
    throw 'The application, backup, and maintenance PostgreSQL passwords must be different.'
}

# One credential-file ACL application point: persist any new DPAPI file and
# immediately restrict every credential file to the verified service account
# and SYSTEM before any PostgreSQL connection is attempted.
$credentialEntries = @(
    [pscustomobject]@{ Path = $appSecretPath; Secure = $appSecure; Persist = $false },
    [pscustomobject]@{ Path = $backupSecretPath; Secure = $backupCredential.Secure; Persist = $backupCredential.Persist },
    [pscustomobject]@{ Path = $maintSecretPath; Secure = $maintCredential.Secure; Persist = $maintCredential.Persist }
)
foreach ($credential in $credentialEntries) {
    $Path = $credential.Path
    if ($credential.Persist) {
        $parent = Split-Path -Parent $Path
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Force -Path $parent | Out-Null
        }
        $credential.Secure | Export-Clixml -LiteralPath $Path
        Write-Host "Encrypted credential created: $Path"
    }
    Protect-GravelCredentialFileAcl -Path $Path -ServiceIdentity $serviceIdentity
}

$sql = [System.IO.File]::ReadAllText($templatePath)
$sql = $sql.Replace('__DB_NAME__', $databaseName)
$sql = $sql.Replace('__APP_ROLE__', $appRole)
$sql = $sql.Replace('__BACKUP_ROLE__', $backupRole)
$sql = $sql.Replace('__MAINT_ROLE__', $maintRole)
$sql = $sql.Replace('__APP_PASSWORD__', (ConvertTo-GravelSqlLiteral $appPassword))
$sql = $sql.Replace('__BACKUP_PASSWORD__', (ConvertTo-GravelSqlLiteral $backupPassword))
$sql = $sql.Replace('__MAINT_PASSWORD__', (ConvertTo-GravelSqlLiteral $maintPassword))

try {
    $env:PGPASSWORD = $superPassword
    $psqlOutput = @($sql | & $PsqlPath --host 127.0.0.1 --port $databasePort --username $SuperUser --dbname postgres --no-password --set ON_ERROR_STOP=1 2>&1 | ForEach-Object { [string]$_ })
    if ($LASTEXITCODE -ne 0) {
        # Never print a password literal if psql echoes a failed statement.
        $diagnostic = ($psqlOutput -join "`n")
        foreach ($secret in @($appPassword, $backupPassword, $maintPassword, $superPassword)) {
            if ($secret) { $diagnostic = $diagnostic.Replace($secret, '********') }
        }
        if ($diagnostic.Length -gt 2000) { $diagnostic = $diagnostic.Substring(0, 2000) + '...' }
        throw "PostgreSQL role provisioning failed. No database or role was dropped. Fix the error and run the script again. Details: $diagnostic"
    }
} finally {
    Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
    $appPassword = $null; $backupPassword = $null; $maintPassword = $null; $superPassword = $null
}

Write-Host "GRAVEL PostgreSQL roles are ready in database '$databaseName'."
Write-Host "Runtime role:    $appRole (DML only, no superuser, no DDL)"
Write-Host "Backup role:     $backupRole (SELECT only)"
Write-Host "Maintenance:     $maintRole (database/schema owner, CREATEDB for staging restore, no superuser)"
Write-Host 'Run Test-GravelPostgresSecurity.ps1 to verify configuration, service, firewall, roles, and readiness.'
