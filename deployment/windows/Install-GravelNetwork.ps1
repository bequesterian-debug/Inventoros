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
if ($DataRoot.TrimEnd('\') -ieq $InstallRoot.TrimEnd('\') -or $DataRoot.StartsWith($InstallPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'GRAVEL network data must be outside the replaceable application directory.'
}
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
if (Test-Path -LiteralPath $InstallRoot) {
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

New-Item -ItemType Directory -Force -Path (Split-Path -Parent $InstallRoot), $InstallRoot | Out-Null
$robocopy = Get-Command robocopy.exe -ErrorAction Stop
& $robocopy.Source $SourceRoot $InstallRoot /E /R:2 /W:1 /XD '.git' 'node_modules' 'tests' 'e2e' 'storage' /XF '.env' 'database.sqlite' 'gravel.sqlite'
if ($LASTEXITCODE -ge 8) { throw "GRAVEL network package copy failed with robocopy exit code $LASTEXITCODE." }
& $validator -PackageRoot $InstallRoot

$publicStorage = Join-Path $InstallRoot 'public\storage'
$publicStorageTarget = Join-Path $DataRoot 'Storage\app\public'
New-Item -ItemType Directory -Force -Path $publicStorageTarget | Out-Null
if (Test-Path -LiteralPath $publicStorage) {
    $link = Get-Item -LiteralPath $publicStorage -Force
    $targets = @($link.Target | ForEach-Object { [System.IO.Path]::GetFullPath([string]$_) })
    if (-not $link.LinkType -or -not ($targets -contains [System.IO.Path]::GetFullPath($publicStorageTarget))) {
        throw "Refusing to replace an existing public storage path that is not the GRAVEL network junction: $publicStorage"
    }
    Write-Host "Preserved existing storage junction: $publicStorage"
} else {
    New-Item -ItemType Junction -Path $publicStorage -Target $publicStorageTarget | Out-Null
}

Write-Host "GRAVEL network application installed to $InstallRoot"
Write-Host "Mutable application data will live under $DataRoot"
Write-Host 'Initialize the network profile next, then configure the HTTPS reverse proxy and PostgreSQL service.'
