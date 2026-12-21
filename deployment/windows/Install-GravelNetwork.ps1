[CmdletBinding()]
param(
    [string]$SourceRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$InstallRoot = (Join-Path $env:ProgramFiles 'GRAVEL\Network\Current'),
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network')
)

$ErrorActionPreference = 'Stop'
$SourceRoot = [System.IO.Path]::GetFullPath($SourceRoot)
$InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$InstallPrefix = $InstallRoot.TrimEnd('\') + '\'
if ($DataRoot.TrimEnd('\') -ieq $InstallRoot.TrimEnd('\') -or $DataRoot.StartsWith($InstallPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'GRAVEL network data must be outside the replaceable application directory.'
}
if (Test-Path -LiteralPath $InstallRoot) {
    throw "The target already exists. This first-install command will not overwrite it: $InstallRoot"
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

$publicStorage = Join-Path $InstallRoot 'public\storage'
$publicStorageTarget = Join-Path $DataRoot 'Storage\app\public'
New-Item -ItemType Directory -Force -Path $publicStorageTarget | Out-Null
if (Test-Path -LiteralPath $publicStorage) { throw "Refusing to replace an existing public storage path: $publicStorage" }
New-Item -ItemType Junction -Path $publicStorage -Target $publicStorageTarget | Out-Null

Write-Host "GRAVEL network application installed to $InstallRoot"
Write-Host "Mutable application data will live under $DataRoot"
Write-Host 'Initialize the network profile next, then configure the HTTPS reverse proxy and PostgreSQL service.'
