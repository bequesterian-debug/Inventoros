[CmdletBinding()]
param(
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$ServiceAccount,
    [string]$TaskName = 'GRAVEL-Network-Server',
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$caddyData = Join-Path $DataRoot 'CaddyData'

function Resolve-GravelServiceIdentity([string]$Account) {
    if ([string]::IsNullOrWhiteSpace($Account)) {
        $task = $null
        if (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) {
            $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        }
        if ($task -and $task.Principal -and -not [string]::IsNullOrWhiteSpace([string]$task.Principal.UserId)) {
            $Account = [string]$task.Principal.UserId
        } else {
            $Account = "$env:USERDOMAIN\$env:USERNAME"
        }
    }
    try {
        if ($Account -match '^S-1-') {
            $sid = [System.Security.Principal.SecurityIdentifier]::new($Account)
        } else {
            $sid = [System.Security.Principal.NTAccount]::new($Account).Translate([System.Security.Principal.SecurityIdentifier])
        }
        $resolvedName = $sid.Translate([System.Security.Principal.NTAccount]).Value
    } catch {
        throw "Could not resolve the GRAVEL service account '$Account'. Pass -ServiceAccount with the Windows account that runs the GRAVEL-Network-Server task."
    }
    return [pscustomobject]@{ Name = $resolvedName; Sid = $sid.Value }
}

$serviceIdentity = Resolve-GravelServiceIdentity $ServiceAccount
$identity = $serviceIdentity.Name
$systemSid = [System.Security.Principal.SecurityIdentifier]::new(
    [System.Security.Principal.WellKnownSidType]::LocalSystemSid,
    $null
).Value
$allowedSids = @($serviceIdentity.Sid, $systemSid)

if (-not $VerifyOnly) {
    if (-not (Test-Path -LiteralPath $caddyData)) {
        New-Item -ItemType Directory -Force -Path $caddyData | Out-Null
    }
    # Directories need container/object inheritance. Files must not get (OI)(CI):
    # icacls treats that as invalid on files and can leave them with an empty ACL.
    $directories = @($caddyData) + @(Get-ChildItem -LiteralPath $caddyData -Recurse -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    foreach ($directory in $directories) {
        & icacls.exe $directory '/inheritance:r' '/grant:r' "${identity}:(OI)(CI)F" 'SYSTEM:(OI)(CI)F' '/Q' | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Could not restrict the GRAVEL Caddy data directory to the service account '$identity' and SYSTEM: $directory"
        }
    }
    $files = @(Get-ChildItem -LiteralPath $caddyData -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    foreach ($file in $files) {
        & icacls.exe $file '/inheritance:r' '/grant:r' "${identity}:F" 'SYSTEM:F' '/Q' | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Could not restrict the GRAVEL Caddy data file to the service account '$identity' and SYSTEM: $file"
        }
    }
}

if (-not (Test-Path -LiteralPath $caddyData)) {
    throw "GRAVEL Caddy data directory not found: $caddyData"
}

function Assert-GravelPrivateAcl([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $acl = Get-Acl -LiteralPath $Path
    if (-not $acl.AreAccessRulesProtected) {
        throw "GRAVEL private data still inherits permissions: $Path"
    }
    $allowRules = @($acl.Access | Where-Object { $_.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Allow })
    if ($allowRules.Count -eq 0) {
        throw "GRAVEL private data has no allow rules: $Path"
    }
    foreach ($rule in $acl.Access) {
        if ($rule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Deny) { continue }
        $ruleSid = $null
        try {
            $ruleSid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
        } catch {
            throw "GRAVEL private data has an unresolved permission entry at $Path : $($rule.IdentityReference.Value)"
        }
        if ($allowedSids -notcontains $ruleSid) {
            throw "GRAVEL private data has an unexpected permission for $($rule.IdentityReference.Value) at $Path. Only the service account '$identity' and SYSTEM may have access."
        }
    }
}

Assert-GravelPrivateAcl $caddyData

$pki = Join-Path $caddyData 'pki'
if (Test-Path -LiteralPath $pki) {
    Assert-GravelPrivateAcl $pki
    foreach ($entry in @(Get-ChildItem -LiteralPath $caddyData -Recurse -Force -ErrorAction SilentlyContinue)) {
        if ($entry.PSIsContainer -or $entry.Extension -ieq '.key') {
            Assert-GravelPrivateAcl $entry.FullName
        }
    }
}

Write-Host "GRAVEL Caddy data permissions verified: $caddyData (service account '$identity' and SYSTEM only; no inherited or broad user access)."
