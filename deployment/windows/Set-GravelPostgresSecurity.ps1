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
    [switch]$ConfigOnly,
    [switch]$RestartService
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'GravelNetworkCommon.ps1')

function Assert-GravelPgIdentifier([string]$Value, [string]$Label) {
    if ($Value -notmatch '^[a-z_][a-z0-9_]*$') {
        throw "$Label must be a simple lowercase PostgreSQL identifier (letters, digits, underscore; must start with a letter or underscore): $Value"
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

function Write-GravelManagedFile([string]$Path, [string]$Content, [string]$Label, [ref]$BackedUp, [string]$Timestamp) {
    $existing = if (Test-Path -LiteralPath $Path) { [System.IO.File]::ReadAllText($Path) } else { $null }
    if ($null -ne $existing -and $existing -eq $Content) { return $false }
    if ($null -ne $existing -and -not $BackedUp.Value) {
        $backupPath = "$Path.pre-gravel-$Timestamp.bak"
        Copy-Item -LiteralPath $Path -Destination $backupPath -Force
        Write-Host "Backup created: $backupPath"
        $BackedUp.Value = $true
    }
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Content, ([System.Text.UTF8Encoding]::new($false)))
    Write-Host "Updated $Label`: $Path"
    return $true
}

if (-not $DataDirectory) {
    if ($ConfigOnly) {
        throw 'DataDirectory is required with -ConfigOnly.'
    }
    $service = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if (-not $service) {
        throw "PostgreSQL service '$ServiceName' was not found. Install the approved PostgreSQL 16 x64 Windows service first (EDB installer)."
    }
    $DataDirectory = Get-GravelPostgresDataDirectory $ServiceName
    if (-not $DataDirectory) {
        throw "Could not detect the PostgreSQL data directory from service '$ServiceName'. Pass -DataDirectory explicitly."
    }
} elseif (-not $ConfigOnly) {
    if (-not (Get-Service -Name $ServiceName -ErrorAction SilentlyContinue)) {
        throw "PostgreSQL service '$ServiceName' was not found. Install the approved PostgreSQL 16 x64 Windows service first (EDB installer)."
    }
}
$DataDirectory = [System.IO.Path]::GetFullPath($DataDirectory)
$pgConf = Join-Path $DataDirectory 'postgresql.conf'
$pgHba = Join-Path $DataDirectory 'pg_hba.conf'
foreach ($required in @($pgConf, $pgHba)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
        throw "PostgreSQL data directory is incomplete: missing $required"
    }
}

[void](Assert-GravelPostgresServiceNotLocalSystem -ServiceName $ServiceName -AllowMissing:$ConfigOnly)

$templateDir = Join-Path $PSScriptRoot 'PostgreSQL'
$confTemplatePath = Join-Path $templateDir 'postgresql.gravel.conf.template'
$hbaTemplatePath = Join-Path $templateDir 'pg_hba.gravel.conf.template'
foreach ($template in @($confTemplatePath, $hbaTemplatePath)) {
    if (-not (Test-Path -LiteralPath $template)) {
        throw "PostgreSQL template is missing: $template"
    }
}

$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$managedConfPath = Join-Path $DataDirectory 'postgresql.gravel.conf'
$managedConf = ([System.IO.File]::ReadAllText($confTemplatePath)).Replace('__GRAVEL_PORT__', [string]$DatabasePort)
$hbaContent = [System.IO.File]::ReadAllText($hbaTemplatePath)
$hbaContent = $hbaContent.Replace('__DB_NAME__', $DatabaseName)
$hbaContent = $hbaContent.Replace('__APP_ROLE__', $AppRole)
$hbaContent = $hbaContent.Replace('__BACKUP_ROLE__', $BackupRole)
$hbaContent = $hbaContent.Replace('__MAINT_ROLE__', $MaintRole)

$backedUp = $false
Write-GravelManagedFile $managedConfPath $managedConf 'managed PostgreSQL settings' ([ref]$backedUp) $timestamp | Out-Null

# Keep the managed include as the last setting in postgresql.conf so it overrides
# earlier values. Remove only the exact managed include/marker lines before appending.
$marker = '# GRAVEL Network Edition managed include (keep this line last).'
$includeLine = "include = 'postgresql.gravel.conf'"
$existingConf = [System.IO.File]::ReadAllText($pgConf)
$confLines = @($existingConf -split "`r?`n")
$filtered = @($confLines | Where-Object {
    $_ -notmatch "^\s*include\s*=\s*'postgresql\.gravel\.conf'\s*$" -and $_ -ne $marker
})
while ($filtered.Count -gt 0 -and [string]::IsNullOrWhiteSpace($filtered[$filtered.Count - 1])) {
    if ($filtered.Count -eq 1) { $filtered = @(); break }
    $filtered = @($filtered[0..($filtered.Count - 2)])
}
$newConfLines = @()
if ($filtered.Count -gt 0) { $newConfLines += $filtered }
$newConfLines += ''
$newConfLines += $marker
$newConfLines += $includeLine
$pgConfContent = (($newConfLines -join "`r`n").TrimStart("`r", "`n")) + "`r`n"
$confBackedUp = $false
Write-GravelManagedFile $pgConf $pgConfContent 'postgresql.conf include' ([ref]$confBackedUp) $timestamp | Out-Null

$hbaBackedUp = $false
Write-GravelManagedFile $pgHba $hbaContent 'pg_hba.conf' ([ref]$hbaBackedUp) $timestamp | Out-Null

if (-not $ConfigOnly) {
    Set-Service -Name $ServiceName -StartupType Automatic
    & sc.exe failure $ServiceName 'reset=' '86400' 'actions=' 'restart/5000/restart/10000/restart/60000' | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Could not configure PostgreSQL service recovery for '$ServiceName'."
    }

    $firewallName = "GRAVEL PostgreSQL Block TCP $DatabasePort"
    if (-not (Get-Command New-NetFirewallRule -ErrorAction SilentlyContinue)) {
        throw 'New-NetFirewallRule is not available. Run this script in elevated Windows PowerShell.'
    }
    $existingRule = Get-NetFirewallRule -DisplayName $firewallName -ErrorAction SilentlyContinue
    $ruleMatches = $false
    if ($existingRule) {
        try {
            $existingPort = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $existingRule -ErrorAction SilentlyContinue
            $existingPortText = (@($existingPort.LocalPort) -join ',')
            if ([string]$existingRule.Enabled -eq 'True' -and [string]$existingRule.Action -eq 'Block' -and [string]$existingRule.Direction -eq 'Inbound' -and [string]$existingRule.Profile -match 'Any' -and [string]$existingPort.Protocol -eq 'TCP' -and $existingPortText -match "(^|,)$DatabasePort($|,)") {
                $ruleMatches = $true
            }
        } catch { $ruleMatches = $false }
    }
    if (-not $ruleMatches) {
        if ($existingRule) {
            Remove-NetFirewallRule -DisplayName $firewallName -ErrorAction SilentlyContinue
        }
        New-NetFirewallRule -DisplayName $firewallName -Direction Inbound -Protocol TCP -LocalPort $DatabasePort -Action Block -Profile Any -Description 'Block remote access to GRAVEL PostgreSQL. Loopback is allowed by Windows.' | Out-Null
    }
    Write-Host "Windows Firewall block rule ready: $firewallName (all profiles, TCP $DatabasePort)."

    if ($RestartService) {
        Restart-Service -Name $ServiceName
        $deadline = (Get-Date).AddSeconds(60)
        do {
            Start-Sleep -Milliseconds 500
            $service = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
            if (-not $service) { throw "PostgreSQL service '$ServiceName' disappeared during restart." }
            if ($service.Status -eq 'Running') { break }
        } while ((Get-Date) -lt $deadline)
        if ($service.Status -ne 'Running') {
            throw "PostgreSQL service '$ServiceName' did not reach Running after restart. Current status: $($service.Status)."
        }
        Write-Host "PostgreSQL service '$ServiceName' restarted and running."
    } else {
        Write-Host "Restart service '$ServiceName' to apply the PostgreSQL configuration changes."
    }
}

Write-Host "PostgreSQL security configuration applied in $DataDirectory"
Write-Host 'Next: run Initialize-GravelPostgresRoles.ps1 to create or update the least-privilege roles, then run Test-GravelPostgresSecurity.ps1.'
