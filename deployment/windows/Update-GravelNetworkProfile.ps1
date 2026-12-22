[CmdletBinding()]
param(
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$LanUrl,
    [string]$TailscaleUrl
)

$ErrorActionPreference = 'Stop'
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$networkConfigPath = Join-Path $DataRoot 'network.json'
if (-not (Test-Path -LiteralPath $networkConfigPath)) {
    throw "GRAVEL network profile not found at $networkConfigPath. Nothing was changed."
}

function Resolve-GravelHttpsUrl([string]$Value, [string]$Label, [switch]$Optional) {
    if ([string]::IsNullOrWhiteSpace($Value)) {
        if ($Optional) { return '' }
        throw "$Label is required."
    }
    $trimmed = $Value.Trim().TrimEnd('/')
    $uri = $null
    if (-not [Uri]::TryCreate($trimmed, [UriKind]::Absolute, [ref]$uri)) {
        throw "$Label must be an absolute https:// URL."
    }
    if ($uri.Scheme -ne 'https') {
        throw "$Label must use https://. Plain HTTP is not allowed for the network edition."
    }
    if ($uri.UserInfo -or $uri.Query -or $uri.Fragment -or ($uri.AbsolutePath -ne '/' -and $uri.AbsolutePath -ne '')) {
        throw "$Label must contain only scheme, hostname, and optional port."
    }
    if ($uri.Host -notmatch '^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$') {
        throw "$Label has an invalid hostname: $($uri.Host)"
    }
    if ($uri.Port -lt 1 -or $uri.Port -gt 65535) {
        throw "$Label has an invalid port."
    }
    return $uri.GetLeftPart([UriPartial]::Authority)
}

$profile = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
if ($null -eq $profile -or $profile -isnot [System.Management.Automation.PSCustomObject]) {
    throw "GRAVEL network profile is not a valid JSON object: $networkConfigPath"
}
$propertyNames = @($profile.PSObject.Properties | ForEach-Object { $_.Name })
$originalHash = (Get-FileHash -LiteralPath $networkConfigPath -Algorithm SHA256).Hash
$changed = $false

# LAN URL: keep an existing valid value. If missing, use an explicit -LanUrl,
# else the existing https public_url (legacy profiles always had one), else
# the documented default LAN hostname.
if ($PSBoundParameters.ContainsKey('LanUrl')) {
    $targetLanUrl = Resolve-GravelHttpsUrl $LanUrl 'LanUrl'
} elseif ($propertyNames -contains 'lan_url') {
    $targetLanUrl = Resolve-GravelHttpsUrl ([string]$profile.lan_url) 'network.json lan_url'
} elseif (-not [string]::IsNullOrWhiteSpace([string]$profile.public_url)) {
    $targetLanUrl = Resolve-GravelHttpsUrl ([string]$profile.public_url) 'network.json public_url'
} else {
    $targetLanUrl = 'https://gravel.home.arpa'
}

# Tailscale URL: optional. Keep an existing value unless -TailscaleUrl is given.
if ($PSBoundParameters.ContainsKey('TailscaleUrl')) {
    $targetTailscaleUrl = Resolve-GravelHttpsUrl $TailscaleUrl 'TailscaleUrl' -Optional
} elseif ($propertyNames -contains 'tailscale_url') {
    $targetTailscaleUrl = Resolve-GravelHttpsUrl ([string]$profile.tailscale_url) 'network.json tailscale_url' -Optional
} else {
    $targetTailscaleUrl = ''
}

$targetPublicUrl = $null
if ($propertyNames -contains 'public_url') {
    $targetPublicUrl = Resolve-GravelHttpsUrl ([string]$profile.public_url) 'network.json public_url'
} else {
    $targetPublicUrl = $targetLanUrl
}

if (-not ($propertyNames -contains 'lan_url')) {
    $profile | Add-Member -NotePropertyName 'lan_url' -NotePropertyValue $targetLanUrl
    $changed = $true
} elseif ([string]$profile.lan_url -ne $targetLanUrl) {
    $profile.lan_url = $targetLanUrl
    $changed = $true
}

if (-not ($propertyNames -contains 'tailscale_url')) {
    $profile | Add-Member -NotePropertyName 'tailscale_url' -NotePropertyValue $targetTailscaleUrl
    $changed = $true
} elseif ([string]$profile.tailscale_url -ne $targetTailscaleUrl) {
    $profile.tailscale_url = $targetTailscaleUrl
    $changed = $true
}

if (-not ($propertyNames -contains 'public_url')) {
    $profile | Add-Member -NotePropertyName 'public_url' -NotePropertyValue $targetPublicUrl
    $changed = $true
}

# Least-privilege PostgreSQL role fields: add only when missing; keep existing values.
if (-not ($propertyNames -contains 'backup_database_user')) {
    $profile | Add-Member -NotePropertyName 'backup_database_user' -NotePropertyValue 'gravel_backup'
    $changed = $true
}
if (-not ($propertyNames -contains 'backup_password_file')) {
    $profile | Add-Member -NotePropertyName 'backup_password_file' -NotePropertyValue (Join-Path $DataRoot 'Secrets\postgres-backup-password.xml')
    $changed = $true
}
if (-not ($propertyNames -contains 'maintenance_database_user')) {
    $profile | Add-Member -NotePropertyName 'maintenance_database_user' -NotePropertyValue 'gravel_maint'
    $changed = $true
}
if (-not ($propertyNames -contains 'maintenance_password_file')) {
    $profile | Add-Member -NotePropertyName 'maintenance_password_file' -NotePropertyValue (Join-Path $DataRoot 'Secrets\postgres-maintenance-password.xml')
    $changed = $true
}

if (-not $changed) {
    Write-Host "GRAVEL network profile already has HTTPS URL settings. No changes were made: $networkConfigPath"
    return
}

$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backupPath = Join-Path $DataRoot "network.json.pre-upgrade-$timestamp.bak"
$suffix = 1
while (Test-Path -LiteralPath $backupPath) {
    $backupPath = Join-Path $DataRoot "network.json.pre-upgrade-$timestamp-$suffix.bak"
    $suffix++
}
Copy-Item -LiteralPath $networkConfigPath -Destination $backupPath -Force

$tempPath = Join-Path $DataRoot ("network.json.tmp-" + [guid]::NewGuid().ToString('N'))
$swapBackupPath = Join-Path $DataRoot ("network.json.swap-" + [guid]::NewGuid().ToString('N'))
try {
    $json = $profile | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($tempPath, $json + [Environment]::NewLine, ([System.Text.UTF8Encoding]::new($false)))
    [System.IO.File]::Replace($tempPath, $networkConfigPath, $swapBackupPath)
} finally {
    foreach ($stale in @($tempPath, $swapBackupPath)) {
        if (Test-Path -LiteralPath $stale) {
            Remove-Item -LiteralPath $stale -Force -ErrorAction SilentlyContinue
        }
    }
}

Write-Host "Upgraded GRAVEL network profile: $networkConfigPath"
Write-Host "Original profile backup: $backupPath"
Write-Host "LAN HTTPS URL: $targetLanUrl"
if ($targetTailscaleUrl) { Write-Host "Tailscale HTTPS URL: $targetTailscaleUrl" }
Write-Host 'Database, password_file, public_url, and other existing settings were preserved. .env, secrets, and database files were not changed.'
Write-Host 'Least-privilege role fields (backup/maintenance) are present; run Initialize-GravelPostgresRoles.ps1 to create missing role credentials.'
