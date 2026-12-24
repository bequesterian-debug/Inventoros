[CmdletBinding()]
param(
    [string]$SourceRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$InstallRoot = (Join-Path $env:ProgramFiles 'GRAVEL\Network\Current'),
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [switch]$Resume
)

$ErrorActionPreference = 'Stop'
$SourceRoot = [System.IO.Path]::GetFullPath($SourceRoot)
$InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$InstallPrefix = $InstallRoot.TrimEnd('\') + '\'
$DataRootPrefix = $DataRoot.TrimEnd('\') + '\'
if ($DataRoot.TrimEnd('\') -ieq $InstallRoot.TrimEnd('\') -or $DataRoot.StartsWith($InstallPrefix, [System.StringComparison]::OrdinalIgnoreCase) -or $InstallRoot.StartsWith($DataRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'GRAVEL network data and the replaceable application directory must not contain each other.'
}
$commonScript = Join-Path $PSScriptRoot 'GravelNetworkCommon.ps1'
if (-not (Test-Path -LiteralPath $commonScript -PathType Leaf)) {
    throw "Source installation scripts are incomplete: missing GravelNetworkCommon.ps1"
}
. $commonScript
$principal = New-Object System.Security.Principal.WindowsPrincipal([System.Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run Install-GravelNetwork.ps1 from an elevated PowerShell window (Run as Administrator).'
}
try {
    $driveRoot = [System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($InstallRoot))
    $drive = New-Object System.IO.DriveInfo($driveRoot)
    if ($drive.AvailableFreeSpace -lt 1GB) {
        throw "GRAVEL network preflight failed: less than 1 GB free on $driveRoot."
    }
} catch {
    if ($_.Exception.Message -match 'GRAVEL network preflight failed') { throw }
}
$resuming = Test-Path -LiteralPath $InstallRoot
if ($resuming) {
    if (-not $Resume) {
        throw "The target already exists. This first-install command will not overwrite it: $InstallRoot. Pass -Resume to repair or complete a partial GRAVEL network installation."
    }
    $existingManifestPath = Join-Path $InstallRoot 'runtime\manifest.json'
    if (-not (Test-Path -LiteralPath $existingManifestPath -PathType Leaf)) {
        throw "The existing target is not a GRAVEL network package (missing runtime\manifest.json): $InstallRoot"
    }
    try {
        $existingManifest = Get-Content -LiteralPath $existingManifestPath -Raw | ConvertFrom-Json
    } catch {
        throw "The existing target has an invalid runtime\manifest.json: $InstallRoot"
    }
    if ($existingManifest.product -ne 'GRAVEL' -or $existingManifest.edition -ne 'network' -or $existingManifest.platform -ne 'windows-x64') {
        throw "The existing target is not a GRAVEL Network Edition x64 installation: $InstallRoot"
    }
}
foreach ($required in @('artisan', 'vendor\autoload.php', 'public\build\manifest.json', 'runtime\manifest.json', 'runtime\php\php.exe', 'runtime\php\php-cgi.exe', 'runtime\php\php.ini', 'runtime\caddy\caddy.exe')) {
    if (-not (Test-Path -LiteralPath (Join-Path $SourceRoot $required))) { throw "Source package is incomplete: missing $required" }
}

$validator = Join-Path $PSScriptRoot 'Test-GravelNetworkPackage.ps1'
if (-not (Test-Path -LiteralPath $validator)) { throw "Source package is incomplete: missing $validator" }
& $validator -PackageRoot $SourceRoot

$publicStorage = Join-Path $InstallRoot 'public\storage'
$publicStorageTarget = Join-Path $DataRoot 'Storage\app\public'
$publicStorageState = Test-GravelNetworkStorageJunction -JunctionPath $publicStorage -ExpectedTarget $publicStorageTarget
if ($publicStorageState.State -eq 'Unexpected') {
    throw "Refusing to replace an existing public storage path that is not the GRAVEL network junction: $publicStorage"
}
$publicStorageExisted = $publicStorageState.Valid

Install-GravelNetworkFiles -SourceRoot $SourceRoot -InstallRoot $InstallRoot -ValidatorPath $validator -Resume:$resuming -StorageJunctionPath $publicStorage -StorageJunctionTarget $publicStorageTarget

if ($publicStorageExisted) {
    Write-Host "Preserved existing storage junction: $publicStorage"
}

Write-Host "GRAVEL network application installed to $InstallRoot"
Write-Host "Mutable application data will live under $DataRoot"
Write-Host 'Initialize the network profile next, then configure the HTTPS reverse proxy and PostgreSQL service.'
