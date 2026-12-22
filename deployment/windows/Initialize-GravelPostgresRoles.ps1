[CmdletBinding()]
param(
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$ServiceName = 'postgresql-x64-16',
    [string]$PsqlPath,
    [string]$SuperUser = 'postgres',
    [switch]$ValidateOnly
)

$ErrorActionPreference = 'Stop'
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
        return Import-Clixml -LiteralPath $Path
    }
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $secure = Read-Host "PostgreSQL password for $Label ($Path)" -AsSecureString
    if ($secure.Length -lt 1) { throw "The PostgreSQL password for $Label cannot be empty." }
    $secure | Export-Clixml -LiteralPath $Path
    Write-Host "Encrypted credential created: $Path"
    return $secure
}

$network = Get-Content -LiteralPath $networkPath -Raw | ConvertFrom-Json
$databaseName = [string]$network.database_name
$appRole = [string]$network.database_user
$backupRole = if ($network.backup_database_user) { [string]$network.backup_database_user } else { 'gravel_backup' }
$maintRole = if ($network.maintenance_database_user) { [string]$network.maintenance_database_user } else { 'gravel_maint' }
$databasePort = if ($network.database_port) { [int]$network.database_port } else { 5432 }
Assert-GravelPgIdentifier $databaseName 'database_name'
Assert-GravelPgIdentifier $appRole 'database_user'
Assert-GravelPgIdentifier $backupRole 'backup_database_user'
Assert-GravelPgIdentifier $maintRole 'maintenance_database_user'

if (-not $network.backup_database_user -or -not $network.backup_password_file -or -not $network.maintenance_database_user -or -not $network.maintenance_password_file) {
    & (Join-Path $PSScriptRoot 'Update-GravelNetworkProfile.ps1') -DataRoot $DataRoot
    $network = Get-Content -LiteralPath $networkPath -Raw | ConvertFrom-Json
    $backupRole = if ($network.backup_database_user) { [string]$network.backup_database_user } else { 'gravel_backup' }
    $maintRole = if ($network.maintenance_database_user) { [string]$network.maintenance_database_user } else { 'gravel_maint' }
    Assert-GravelPgIdentifier $backupRole 'backup_database_user'
    Assert-GravelPgIdentifier $maintRole 'maintenance_database_user'
}

$appSecretPath = [string]$network.password_file
if (-not $appSecretPath -or -not (Test-Path -LiteralPath $appSecretPath)) {
    throw "Encrypted application PostgreSQL credential not found: $appSecretPath"
}
$backupSecretPath = if ($network.backup_password_file) { [string]$network.backup_password_file } else { Join-Path $DataRoot 'Secrets\postgres-backup-password.xml' }
$maintSecretPath = if ($network.maintenance_password_file) { [string]$network.maintenance_password_file } else { Join-Path $DataRoot 'Secrets\postgres-maintenance-password.xml' }

$templatePath = Join-Path (Join-Path $PSScriptRoot 'PostgreSQL') 'roles-and-privileges.sql.template'
if (-not (Test-Path -LiteralPath $templatePath)) {
    throw "PostgreSQL roles SQL template is missing: $templatePath"
}

# DPAPI encrypted files can be read only by the Windows account that created them.
# If the GRAVEL startup task exists, this script must run under that same account.
$taskName = 'GRAVEL-Network-Server'
if (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) {
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($task -and $task.Principal -and -not [string]::IsNullOrWhiteSpace([string]$task.Principal.UserId)) {
        try {
            $taskSid = ([System.Security.Principal.NTAccount]::new([string]$task.Principal.UserId)).Translate([System.Security.Principal.SecurityIdentifier]).Value
            $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            $taskAccount = ([System.Security.Principal.SecurityIdentifier]::new($taskSid)).Translate([System.Security.Principal.NTAccount]).Value
        } catch {
            throw "Could not resolve the GRAVEL service account from scheduled task '$taskName'. Run this script under the account that runs the GRAVEL-Network-Server task."
        }
        if ($currentSid -ne $taskSid) {
            throw "Run Initialize-GravelPostgresRoles.ps1 under the GRAVEL service account '$taskAccount'. DPAPI encrypted credentials are tied to that Windows account. Current account: $env:USERDOMAIN\$env:USERNAME"
        }
    }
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
$backupSecure = Get-GravelDpapiPassword $backupSecretPath "backup role $backupRole"
$maintSecure = Get-GravelDpapiPassword $maintSecretPath "maintenance role $maintRole"
$superSecure = Read-Host "PostgreSQL superuser ($SuperUser) password" -AsSecureString
if ($superSecure.Length -lt 1) { throw 'The PostgreSQL superuser password cannot be empty.' }

$appPassword = Convert-GravelSecureToText $appSecure
$backupPassword = Convert-GravelSecureToText $backupSecure
$maintPassword = Convert-GravelSecureToText $maintSecure
$superPassword = Convert-GravelSecureToText $superSecure
if ($appPassword -eq $backupPassword -or $appPassword -eq $maintPassword -or $backupPassword -eq $maintPassword) {
    throw 'The application, backup, and maintenance PostgreSQL passwords must be different.'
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
