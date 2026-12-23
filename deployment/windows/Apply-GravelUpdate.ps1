[CmdletBinding()]
param(
    [string]$ManifestPath,
    [string]$SignaturePath,
    [string]$PackagePath,
    [ValidateSet('offline', 'network')]
    [string]$Edition = 'offline',
    [string]$InstallRoot,
    [string]$DataRoot,
    [string]$PublicKeyBase64 = $env:GRAVEL_UPDATE_PUBLIC_KEY,
    [string]$PhpPath,
    [string]$PgRestorePath,
    [string]$PgDumpPath,
    [string]$PsqlPath,
    [string]$PostgresServiceName = 'postgresql-x64-16',
    [string]$ServiceAccount,
    [switch]$PreflightOnly,
    [switch]$Force,
    [switch]$RollbackLast
)

<#
GRAVEL operator update applier for Offline and Network Editions.

Rules:
- Only a local operator runs this script. It requires the typed word APPLY
  unless -Force is supplied for controlled automation.
- Verifies the signed manifest, SHA-256 checksum, edition/version rules,
  replay history, runtime/manifest.json, and every listed package file before
  any live file or database is changed.
- Coordinates update, backup, and restore locks. Concurrent operations are refused.
- Stops the edition server, takes and verifies the existing edition backup and
  an application snapshot, applies only allowlisted package paths, runs
  migrations, records the new version, and checks health.
- On failure, restores the previous application snapshot and the pre-update
  backup with the edition restore script. Restoring a pre-update database
  backup can lose transactions entered after that backup was taken.
- Crash detection: an in-progress state without a live lock is reported as
  interrupted. Use -RollbackLast to restore the recorded snapshot and backup.
#>

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'GravelBackupCommon.ps1')

if (-not $InstallRoot) {
    $InstallRoot = if ($Edition -eq 'network') {
        Join-Path $env:ProgramFiles 'GRAVEL\Network\Current'
    } else {
        Join-Path $env:LOCALAPPDATA 'Programs\GRAVEL'
    }
}
if (-not $DataRoot) {
    $DataRoot = if ($Edition -eq 'network') {
        Join-Path $env:ProgramData 'GRAVEL\Network'
    } else {
        Join-Path $env:LOCALAPPDATA 'GRAVEL'
    }
}

$InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$DataRootPrefix = $DataRoot.TrimEnd('\') + '\'
if ($DataRoot.TrimEnd('\') -ieq $InstallRoot.TrimEnd('\') -or $DataRoot.StartsWith($InstallRoot.TrimEnd('\') + '\', [System.StringComparison]::OrdinalIgnoreCase) -or $InstallRoot.StartsWith($DataRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'GRAVEL application files and business data must be stored in separate directories.'
}
if (-not (Test-Path -LiteralPath $InstallRoot -PathType Container)) {
    throw "GRAVEL installation not found: $InstallRoot"
}
if (-not (Test-Path -LiteralPath $DataRoot -PathType Container)) {
    throw "GRAVEL data folder not found: $DataRoot"
}
if (-not $PhpPath) {
    $PhpPath = Join-Path $InstallRoot 'runtime\php\php.exe'
}
if (-not (Test-Path -LiteralPath $PhpPath -PathType Leaf)) {
    throw "Bundled PHP runtime not found: $PhpPath"
}
$artisanPath = Join-Path $InstallRoot 'artisan'
if (-not (Test-Path -LiteralPath $artisanPath -PathType Leaf)) {
    throw "GRAVEL installation is incomplete: missing $artisanPath"
}

$script:UpdateDir = Join-Path $DataRoot 'Updates'
$script:StatePath = Join-Path $script:UpdateDir 'state.json'
$script:LogPath = Join-Path $script:UpdateDir 'update.log'
$script:DataLossNotice = 'Restoring a pre-update database backup can lose transactions entered after that backup was taken. Those transactions are not preserved.'
$script:AllowedTopLevelDirectories = @('app', 'bootstrap', 'config', 'database', 'deployment', 'lang', 'plugins', 'public', 'resources', 'routes', 'runtime', 'vendor')
$script:AllowedTopLevelFiles = @('artisan', 'composer.json', 'composer.lock', 'GRAVEL_VERSION')
$script:ForbiddenPackagePrefixes = @('.git/', 'node_modules/', 'tests/', 'e2e/', 'storage/', '.env', 'database/database.sqlite', 'database/gravel.sqlite')

function Ensure-GravelUpdateDirectory {
    if (-not (Test-Path -LiteralPath $script:UpdateDir)) {
        New-Item -ItemType Directory -Force -Path $script:UpdateDir | Out-Null
    }
}

function Write-GravelUpdateLog {
    param([string]$Message, [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO')
    Ensure-GravelUpdateDirectory
    $line = ("{0} [{1}] {2}" -f [DateTimeOffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'), $Level, ($Message -replace "[\r\n]+", ' '))
    try { Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8 } catch {}
    Write-Host $Message
}

function New-GravelUpdateState {
    return [pscustomobject][ordered]@{
        schema                   = 1
        product                  = 'GRAVEL'
        installed_version        = ''
        edition                  = ''
        phase                    = 'idle'
        in_progress              = $false
        progress                 = $null
        last_check               = $null
        available                = $null
        prepared                 = $null
        backup                   = $null
        app_snapshot             = $null
        from_version             = $null
        to_version               = $null
        error                    = $null
        recovery                 = $null
        data_loss_notice         = $script:DataLossNotice
        highest_applied_version  = $null
        applied_versions         = @()
        updated_at               = $null
    }
}

function Set-GravelStateValue {
    param($State, [string]$Name, $Value)
    if ($State.PSObject.Properties[$Name]) {
        $State.$Name = $Value
    } else {
        $State | Add-Member -NotePropertyName $Name -NotePropertyValue $Value
    }
}

function Read-GravelUpdateState {
    $state = New-GravelUpdateState
    $stateFile = $script:StatePath
    if (-not (Test-Path -LiteralPath $stateFile -PathType Leaf) -and (Test-Path -LiteralPath ($script:StatePath + '.bak') -PathType Leaf)) {
        $stateFile = $script:StatePath + '.bak'
    }
    if (Test-Path -LiteralPath $stateFile -PathType Leaf) {
        try {
            $raw = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json
            if ($null -ne $raw -and $raw -is [System.Management.Automation.PSCustomObject]) {
                foreach ($property in $raw.PSObject.Properties) {
                    Set-GravelStateValue $state $property.Name $property.Value
                }
            }
        } catch {
            Write-GravelUpdateLog "Existing update state file is unreadable. It will be replaced: $($_.Exception.Message)" 'WARN'
        }
    }
    return $state
}

function Write-GravelUpdateState {
    param($State)
    Ensure-GravelUpdateDirectory
    Set-GravelStateValue $State 'data_loss_notice' $script:DataLossNotice
    Set-GravelStateValue $State 'updated_at' ([DateTimeOffset]::UtcNow.ToString('o'))
    $temp = $script:StatePath + '.tmp-' + [guid]::NewGuid().ToString('N')
    $backup = $script:StatePath + '.bak'
    try {
        $json = ($State | ConvertTo-Json -Depth 10) + [Environment]::NewLine
        [System.IO.File]::WriteAllText($temp, $json, ([System.Text.UTF8Encoding]::new($false)))
        if (Test-Path -LiteralPath $script:StatePath) {
            if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue }
            Move-Item -LiteralPath $script:StatePath -Destination $backup -Force
            try {
                Move-Item -LiteralPath $temp -Destination $script:StatePath -Force
            } catch {
                if (Test-Path -LiteralPath $backup) { Move-Item -LiteralPath $backup -Destination $script:StatePath -Force -ErrorAction SilentlyContinue }
                throw
            }
            Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue
        } else {
            Move-Item -LiteralPath $temp -Destination $script:StatePath -Force
            if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue }
        }
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
}

function Compare-GravelVersion {
    param([string]$Left, [string]$Right)
    $parse = {
        param([string]$Value)
        $clean = $Value.Trim().TrimStart('v', 'V')
        $core = $clean
        $pre = ''
        $dash = $clean.IndexOf('-')
        if ($dash -ge 0) {
            $core = $clean.Substring(0, $dash)
            $pre = $clean.Substring($dash + 1)
        }
        $plus = $pre.IndexOf('+')
        if ($plus -ge 0) { $pre = $pre.Substring(0, $plus) }
        $parts = @($core.Split('.') | ForEach-Object { [int]$_ })
        while ($parts.Count -lt 3) { $parts += 0 }
        return [pscustomobject]@{ Core = $parts; Pre = $pre }
    }
    $a = & $parse $Left
    $b = & $parse $Right
    for ($i = 0; $i -lt 3; $i++) {
        if ($a.Core[$i] -lt $b.Core[$i]) { return -1 }
        if ($a.Core[$i] -gt $b.Core[$i]) { return 1 }
    }
    if ($a.Pre -eq $b.Pre) { return 0 }
    if ($a.Pre -eq '') { return 1 }
    if ($b.Pre -eq '') { return -1 }
    $aParts = $a.Pre.Split('.')
    $bParts = $b.Pre.Split('.')
    $count = [Math]::Max($aParts.Count, $bParts.Count)
    for ($i = 0; $i -lt $count; $i++) {
        $x = if ($i -lt $aParts.Count) { $aParts[$i] } else { '' }
        $y = if ($i -lt $bParts.Count) { $bParts[$i] } else { '' }
        if ($x -eq $y) { continue }
        if ($x -eq '') { return -1 }
        if ($y -eq '') { return 1 }
        $xn = 0; $yn = 0
        $xNum = [int]::TryParse($x, [ref]$xn)
        $yNum = [int]::TryParse($y, [ref]$yn)
        if ($xNum -and $yNum) { if ($xn -lt $yn) { return -1 } else { return 1 } }
        if ($xNum -and -not $yNum) { return -1 }
        if (-not $xNum -and $yNum) { return 1 }
        return [string]::CompareOrdinal($x, $y)
    }
    return 0
}

function Get-GravelInstalledVersion {
    $versionFile = Join-Path $InstallRoot 'GRAVEL_VERSION'
    if (-not (Test-Path -LiteralPath $versionFile -PathType Leaf)) {
        throw 'The GRAVEL installation has no GRAVEL_VERSION marker.'
    }
    $version = (Get-Content -LiteralPath $versionFile -Raw).Trim()
    if ($version -notmatch '^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$') {
        throw "The installed GRAVEL version marker is not valid: '$version'"
    }
    return $version
}

function Get-GravelHighestApplied {
    param($State)
    $highest = $null
    $values = @()
    if ($State.highest_applied_version) { $values += [string]$State.highest_applied_version }
    foreach ($item in @($State.applied_versions)) {
        if ($item) { $values += [string]$item }
    }
    foreach ($value in $values) {
        if ($value -notmatch '^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$') { continue }
        if ($null -eq $highest -or ((Compare-GravelVersion $value $highest) -gt 0)) { $highest = $value }
    }
    return $highest
}

function Invoke-GravelPhp {
    param([string[]]$Arguments)
    & $PhpPath $artisanPath @Arguments
    return $LASTEXITCODE
}

function Set-GravelPhpEnvironment {
    param([string]$Action)
    if ($Edition -eq 'offline') {
        $env:GRAVEL_DATA_PATH = $DataRoot
        $env:GRAVEL_OFFLINE = 'true'
        $env:GRAVEL_EDITION = 'offline'
        $env:APP_ENV = 'production'
        $env:APP_DEBUG = 'false'
        $env:DB_CONNECTION = 'sqlite'
        $env:DB_DATABASE = Join-Path (Join-Path $DataRoot 'Data') 'gravel.sqlite'
        $env:SESSION_DRIVER = 'file'
        $env:CACHE_STORE = 'file'
        $env:QUEUE_CONNECTION = 'sync'
        $env:MAIL_MAILER = 'log'
        $env:FILESYSTEM_DISK = 'local'
        return
    }

    $networkConfigPath = Join-Path $DataRoot 'network.json'
    if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
        throw "GRAVEL network profile is missing: $networkConfigPath"
    }
    $network = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
    $secretFile = Join-Path $DataRoot 'Secrets\postgres-password.xml'
    if ($network.PSObject.Properties['password_file'] -and $network.password_file) {
        $secretFile = [string]$network.password_file
    }
    if (-not (Test-Path -LiteralPath $secretFile -PathType Leaf)) {
        throw "Encrypted PostgreSQL credential not found: $secretFile. Run this update as the GRAVEL service account that can decrypt it."
    }
    $secure = Import-Clixml -LiteralPath $secretFile
    $pointer = [IntPtr]::Zero
    try {
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
        $env:DB_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    } finally {
        if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
    }
    $env:GRAVEL_DATA_PATH = $DataRoot
    $env:GRAVEL_OFFLINE = 'false'
    $env:GRAVEL_EDITION = 'network'
    $env:APP_ENV = 'production'
    $env:APP_DEBUG = 'false'
    $env:DB_CONNECTION = 'pgsql'
    $env:DB_HOST = [string]$network.database_host
    $env:DB_PORT = [string]$network.database_port
    $env:DB_DATABASE = [string]$network.database_name
    $env:DB_USERNAME = [string]$network.database_user
    $env:SESSION_DRIVER = 'file'
    $env:CACHE_STORE = 'file'
    $env:QUEUE_CONNECTION = 'sync'
    $env:MAIL_MAILER = 'log'
    $env:FILESYSTEM_DISK = 'local'
    $env:TRUSTED_PROXIES = '127.0.0.1'
    $env:SESSION_SECURE_COOKIE = 'true'
}

function Clear-GravelPhpEnvironment {
    foreach ($name in @('GRAVEL_DATA_PATH', 'GRAVEL_OFFLINE', 'GRAVEL_EDITION', 'DB_CONNECTION', 'DB_DATABASE', 'DB_HOST', 'DB_PORT', 'DB_USERNAME', 'DB_PASSWORD', 'TRUSTED_PROXIES', 'SESSION_SECURE_COOKIE')) {
        Remove-Item "Env:\$name" -ErrorAction SilentlyContinue
    }
}

function Get-GravelPackageTempRoot {
    return (Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-update-stage-' + [guid]::NewGuid().ToString('N')))
}

function Test-GravelForbiddenPackagePath {
    param([string]$RelativePath)
    $normalized = $RelativePath.Replace('\', '/')
    foreach ($prefix in $script:ForbiddenPackagePrefixes) {
        if ($prefix.EndsWith('/')) {
            if ($normalized.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
        } elseif ($normalized.Equals($prefix, [System.StringComparison]::OrdinalIgnoreCase) -or $normalized.StartsWith($prefix + '.', [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    if ($normalized -match '(^|/)\.\.(/|$)' -or $normalized.StartsWith('/') -or $normalized -match '^[A-Za-z]:') { return $true }
    if ($normalized -match '\.sqlite3?$' -or $normalized -match '\.sqlite-(wal|shm|journal)$') { return $true }
    return $false
}

function Assert-GravelZipEntriesUnique {
    param([string]$ZipPath)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        $entries = @{}
        $files = @{}
        foreach ($entry in $archive.Entries) {
            $name = [string]$entry.FullName
            if ([string]::IsNullOrEmpty($name)) { throw 'Update package contains an empty ZIP entry name.' }
            $isDirectory = $name.EndsWith('/')
            $normalized = $name.TrimEnd('/')
            if ([string]::IsNullOrEmpty($normalized) -or $normalized.Contains('\') -or $normalized.StartsWith('/') -or $normalized -match '^[A-Za-z]:' -or $normalized -match '(^|/)\.\.(/|$)') {
                throw "Update package contains an unsafe ZIP entry: $name"
            }
            if ($entries.ContainsKey($normalized)) {
                throw "Update package contains a duplicate ZIP entry: $name"
            }
            $entries[$normalized] = $isDirectory
            if (-not $isDirectory) { $files[$normalized] = $true }
        }
        foreach ($file in @($files.Keys)) {
            $parts = $file.Split('/')
            $prefix = ''
            foreach ($part in $parts) {
                if ($prefix -and $files.ContainsKey($prefix)) {
                    throw "Update package contains a file and directory name collision: $prefix / $file"
                }
                $prefix = if ($prefix) { $prefix + '/' + $part } else { $part }
            }
        }
    } finally {
        $archive.Dispose()
    }
}

function Test-GravelInstallablePackagePath {
    param([string]$RelativePath)
    $normalized = $RelativePath.Replace('\', '/')
    if ($script:AllowedTopLevelFiles -contains $normalized) { return $true }
    $slash = $normalized.IndexOf('/')
    if ($slash -lt 1) { return $false }
    return ($script:AllowedTopLevelDirectories -contains $normalized.Substring(0, $slash))
}

function Test-GravelStagedPackage {
    param(
        [string]$StageRoot,
        [string]$ExpectedEdition,
        [string]$ExpectedVersion
    )
    foreach ($required in @('artisan', 'GRAVEL_VERSION', 'vendor\autoload.php', 'public\build\manifest.json', 'runtime\manifest.json', 'runtime\php\php.exe')) {
        if (-not (Test-Path -LiteralPath (Join-Path $StageRoot $required) -PathType Leaf)) {
            throw "Update package is incomplete: missing $required"
        }
    }
    if ($ExpectedEdition -eq 'network') {
        foreach ($required in @('runtime\php\php-cgi.exe', 'runtime\caddy\caddy.exe')) {
            if (-not (Test-Path -LiteralPath (Join-Path $StageRoot $required) -PathType Leaf)) {
                throw "Network update package is incomplete: missing $required"
            }
        }
    }
    $stagedVersion = (Get-Content -LiteralPath (Join-Path $StageRoot 'GRAVEL_VERSION') -Raw).Trim()
    if ($stagedVersion -ne $ExpectedVersion) {
        throw "Update package GRAVEL_VERSION '$stagedVersion' does not match the signed manifest version '$ExpectedVersion'."
    }

    $stageFull = [System.IO.Path]::GetFullPath($StageRoot).TrimEnd('\') + '\'
    foreach ($item in @(Get-ChildItem -LiteralPath $StageRoot -Recurse -Force)) {
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Update package contains a reparse point or junction: $($item.FullName)"
        }
        $relative = $item.FullName.Substring($stageFull.Length).Replace('\', '/')
        if (Test-GravelForbiddenPackagePath $relative) {
            throw "Update package contains a forbidden path: $relative"
        }
    }

    $runtimeManifestPath = Join-Path $StageRoot 'runtime\manifest.json'
    try {
        $runtimeManifest = Get-Content -LiteralPath $runtimeManifestPath -Raw | ConvertFrom-Json
    } catch {
        throw 'Update package runtime/manifest.json is not valid JSON.'
    }
    if ($null -eq $runtimeManifest -or $runtimeManifest.schema -ne 1 -or $runtimeManifest.product -ne 'GRAVEL' -or $runtimeManifest.edition -ne $ExpectedEdition -or [string]$runtimeManifest.package_version -ne $ExpectedVersion) {
        throw 'Update package runtime/manifest.json has an unexpected product, edition, or version.'
    }
    $files = @($runtimeManifest.files)
    if ($files.Count -lt 10) {
        throw 'Update package runtime/manifest.json lists too few files to verify.'
    }
    $seen = @{}
    $hashEntries = New-Object System.Collections.Generic.List[object]
    foreach ($entry in $files) {
        if ($null -eq $entry -or -not $entry.path -or -not $entry.sha256) {
            throw 'Update package runtime/manifest.json has a malformed file entry.'
        }
        $relative = ([string]$entry.path).Replace('/', '\')
        if (Test-GravelForbiddenPackagePath ([string]$entry.path)) {
            throw "Update package runtime/manifest.json contains an unsafe path: $($entry.path)"
        }
        if ($seen.ContainsKey([string]$entry.path)) {
            throw "Update package runtime/manifest.json lists a file twice: $($entry.path)"
        }
        $seen[[string]$entry.path] = $true
        $full = Join-Path $StageRoot $relative
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
            throw "Update package is missing a file listed in runtime/manifest.json: $($entry.path)"
        }
        if ($null -ne $entry.bytes -and (Get-Item -LiteralPath $full).Length -ne [long]$entry.bytes) {
            throw "Update package file size does not match runtime/manifest.json: $($entry.path)"
        }
        [void]$hashEntries.Add([pscustomobject]@{ Entry = $entry; Full = $full })
    }
    if ($hashEntries.Count -gt 0) {
        if (-not ([System.Management.Automation.PSTypeName]'GravelUpdateHash').Type) {
            Add-Type -TypeDefinition @"
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Threading.Tasks;
public static class GravelUpdateHash {
    public static string[] Compute(string[] paths) {
        var hashes = new string[paths.Length];
        var errors = new ConcurrentQueue<string>();
        Parallel.For(0, paths.Length, i => {
            try {
                using (var sha = SHA256.Create())
                using (var stream = File.OpenRead(paths[i])) {
                    hashes[i] = BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "").ToLowerInvariant();
                }
            } catch (Exception ex) {
                errors.Enqueue(paths[i] + " :: " + ex.GetType().Name + ": " + ex.Message);
            }
        });
        if (!errors.IsEmpty) {
            var list = new List<string>();
            string item;
            while (list.Count < 5 && errors.TryDequeue(out item)) { list.Add(item); }
            throw new IOException("Hash computation failed: " + string.Join(" | ", list.ToArray()));
        }
        return hashes;
    }
}
"@
        }
        $hashPaths = [string[]]@($hashEntries | ForEach-Object { $_.Full })
        $hashValues = [GravelUpdateHash]::Compute($hashPaths)
        for ($index = 0; $index -lt $hashEntries.Count; $index++) {
            $entry = $hashEntries[$index].Entry
            if ($hashValues[$index] -ne ([string]$entry.sha256).ToLowerInvariant()) {
                throw "Update package file checksum does not match runtime/manifest.json: $($entry.path)"
            }
        }
    }
    foreach ($item in @(Get-ChildItem -LiteralPath $StageRoot -Recurse -File -Force)) {
        $relative = $item.FullName.Substring($stageFull.Length).Replace('\', '/')
        if ($relative -eq 'runtime/manifest.json') { continue }
        if (-not (Test-GravelInstallablePackagePath $relative)) { continue }
        if (-not $seen.ContainsKey($relative)) {
            throw "Update package contains a file not listed in runtime/manifest.json: $relative"
        }
    }
    return $true
}

function Invoke-GravelPackageVerify {
    param(
        [string]$ManifestPath,
        [string]$SignaturePath,
        [string]$PackagePath
    )
    if (-not $PublicKeyBase64 -or [string]::IsNullOrWhiteSpace($PublicKeyBase64)) {
        throw 'GRAVEL_UPDATE_PUBLIC_KEY is not configured. Updates are refused until an official Ed25519 signing key is pinned.'
    }
    $env:GRAVEL_UPDATE_PUBLIC_KEY = $PublicKeyBase64.Trim()
    $env:GRAVEL_EDITION = $Edition
    $env:GRAVEL_OFFLINE = if ($Edition -eq 'offline') { 'true' } else { 'false' }
    $verifyArgs = @('gravel:update-verify', $ManifestPath, $SignaturePath, $PackagePath)
    & $PhpPath $artisanPath @verifyArgs
    if ($LASTEXITCODE -ne 0) {
        throw 'Signed update verification failed. No files or business data were modified.'
    }
}

function Get-GravelManifestInfo {
    param([string]$ManifestPath, [string]$PackagePath, [string]$CurrentVersion)
    $rawManifest = [System.IO.File]::ReadAllText($ManifestPath, [System.Text.Encoding]::UTF8)
    try { $manifest = $rawManifest | ConvertFrom-Json } catch { throw 'Release manifest is not valid JSON.' }
    if ($null -eq $manifest -or $manifest.product -ne 'GRAVEL') { throw 'Release manifest is not for GRAVEL.' }
    if ($manifest.edition -ne $Edition) { throw "Release manifest targets the '$($manifest.edition)' edition, not '$Edition'." }
    if ([string]$manifest.version -notmatch '^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$') { throw 'Release manifest version is not valid.' }
    if ([string]$manifest.package -ne ("gravel-{0}-{1}.zip" -f $Edition, $manifest.version)) { throw 'Release package name does not match its signed manifest.' }
    if ((Split-Path -Leaf $PackagePath) -ne [string]$manifest.package) { throw 'Package filename does not match its signed manifest.' }
    if ([string]$manifest.sha256 -notmatch '^[a-fA-F0-9]{64}$') { throw 'Release manifest checksum is not valid.' }
    $actualHash = (Get-FileHash -LiteralPath $PackagePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualHash -ne ([string]$manifest.sha256).ToLowerInvariant()) { throw 'Update package checksum does not match its signed manifest.' }
    if ((Compare-GravelVersion ([string]$manifest.version) $CurrentVersion) -le 0) {
        throw 'Update version is not newer than the installed version. Downgrades and replays are refused.'
    }
    if ($manifest.PSObject.Properties['minimum_version'] -and $manifest.minimum_version) {
        if ((Compare-GravelVersion $CurrentVersion ([string]$manifest.minimum_version)) -lt 0) {
            throw 'This update requires an intermediate version before it can be installed.'
        }
    }
    return $manifest
}

function Stop-GravelEditionServer {
    param([string]$ScriptRoot)
    if ($Edition -eq 'network') {
        $stopScript = Join-Path $ScriptRoot 'Stop-GravelNetwork.ps1'
        if (Test-Path -LiteralPath $stopScript) {
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $stopScript -DataRoot $DataRoot | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'Could not stop the GRAVEL network server.' }
        }
        return
    }
    $offlineStop = Join-Path $ScriptRoot 'Stop-Gravel.ps1'
    if (Test-Path -LiteralPath $offlineStop) {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $offlineStop -DataRoot $DataRoot | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Could not stop the GRAVEL local server.' }
    }
}

function Start-GravelEditionServer {
    param([string]$ScriptRoot)
    if ($Edition -eq 'network') {
        $startScript = Join-Path $ScriptRoot 'Start-GravelNetwork.ps1'
        if (-not (Test-Path -LiteralPath $startScript)) { throw "Missing network start script: $startScript" }
        $startArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $startScript, '-AppRoot', $InstallRoot, '-DataRoot', $DataRoot)
        if ($PostgresServiceName) { $startArgs += @('-PostgresServiceName', $PostgresServiceName) }
        & powershell.exe @startArgs | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'GRAVEL network server failed its health check after the update.' }
        return
    }
    $offlineStart = Join-Path $ScriptRoot 'Start-Gravel.ps1'
    if (-not (Test-Path -LiteralPath $offlineStart)) { throw "Missing offline start script: $offlineStart" }
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $offlineStart -AppRoot $InstallRoot -DataRoot $DataRoot -NoBrowser | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'GRAVEL local server failed its health check after the update.' }
}

function Assert-GravelOfflineBackup {
    param([string]$BackupDirectory, [string]$ExpectedVersion)
    if ([string]::IsNullOrWhiteSpace($BackupDirectory) -or -not (Test-Path -LiteralPath $BackupDirectory -PathType Container)) {
        throw 'Pre-update backup did not return a backup folder.'
    }
    $manifestPath = Join-Path $BackupDirectory 'BACKUP-MANIFEST.txt'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw 'Pre-update backup is missing BACKUP-MANIFEST.txt.'
    }
    $values = @{}
    foreach ($line in [System.IO.File]::ReadAllLines($manifestPath, [System.Text.Encoding]::UTF8)) {
        if ($line -match '^([^=]+)=(.*)$') { $values[$Matches[1]] = $Matches[2] }
    }
    if ($values['Product'] -ne 'GRAVEL') { throw 'Pre-update backup manifest is not for GRAVEL.' }
    if ($values['Version'] -ne $ExpectedVersion) { throw "Pre-update backup version '$($values['Version'])' does not match installed version '$ExpectedVersion'." }
    foreach ($key in @('DatabaseSha256', 'EnvSha256')) {
        if (-not $values.ContainsKey($key) -or $values[$key] -notmatch '^[a-fA-F0-9]{64}$') { throw "Pre-update backup manifest is missing $key." }
    }
    $envFile = Join-Path $BackupDirectory '.env'
    $dbFile = Join-Path $BackupDirectory 'Data\gravel.sqlite'
    $storage = Join-Path $BackupDirectory 'Storage'
    foreach ($required in @($envFile, $dbFile)) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw "Pre-update backup is incomplete: missing $required" }
    }
    if (-not (Test-Path -LiteralPath $storage -PathType Container)) { throw 'Pre-update backup is missing Storage.' }
    if ((Get-FileHash -LiteralPath $dbFile -Algorithm SHA256).Hash.ToLowerInvariant() -ne $values['DatabaseSha256'].ToLowerInvariant()) {
        throw 'Pre-update backup database checksum does not match its manifest.'
    }
    if ((Get-FileHash -LiteralPath $envFile -Algorithm SHA256).Hash.ToLowerInvariant() -ne $values['EnvSha256'].ToLowerInvariant()) {
        throw 'Pre-update backup environment checksum does not match its manifest.'
    }
    if ((Get-Item -LiteralPath $dbFile).Length -le 0) { throw 'Pre-update backup database file is empty.' }
    return $true
}

function Invoke-GravelPreUpdateBackup {
    param([string]$CurrentVersion)
    $scriptRoot = Join-Path $InstallRoot 'deployment\windows'
    if ($Edition -eq 'offline') {
        $backupScript = Join-Path $scriptRoot 'Backup-Gravel.ps1'
        if (-not (Test-Path -LiteralPath $backupScript -PathType Leaf)) { throw "Missing offline backup script: $backupScript" }
        $output = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $backupScript -AppRoot $InstallRoot -DataRoot $DataRoot -LockHeldByUpdate)
        if ($LASTEXITCODE -ne 0) { throw 'Pre-update offline backup failed. No application files were changed.' }
        $candidate = [string](@($output | Where-Object { $_ -and ($_ -is [string]) } | Select-Object -Last 1)).Trim()
        if (-not $candidate -or -not (Test-Path -LiteralPath $candidate -PathType Container)) {
            $candidate = [string](@($output | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container) } | Select-Object -Last 1)).Trim()
        }
        [void](Assert-GravelOfflineBackup $candidate $CurrentVersion)
        return $candidate
    }

    $backupScript = Join-Path $scriptRoot 'Backup-GravelNetwork.ps1'
    if (-not (Test-Path -LiteralPath $backupScript -PathType Leaf)) { throw "Missing network backup script: $backupScript" }
    $args = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $backupScript, '-AppRoot', $InstallRoot, '-DataRoot', $DataRoot, '-LockAlreadyHeld', '-NoWebStackControl', '-NoRetention', '-PostgresServiceName', $PostgresServiceName)
    if ($PgDumpPath) { $args += @('-PgDumpPath', $PgDumpPath) }
    if ($PgRestorePath) { $args += @('-PgRestorePath', $PgRestorePath) }
    if ($PsqlPath) { $args += @('-PsqlPath', $PsqlPath) }
    $output = @(& powershell.exe @args)
    if ($LASTEXITCODE -ne 0) { throw 'Pre-update PostgreSQL backup failed. No application files were changed.' }
    $candidate = [string](@($output | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container) } | Select-Object -Last 1)).Trim()
    if (-not $candidate) {
        throw 'Pre-update PostgreSQL backup did not return a backup folder. No application files were changed.'
    }
    $test = Test-GravelBackupSet -BackupDirectory $candidate -PgRestorePath $PgRestorePath
    if (-not $test.IsValid) {
        throw ("Pre-update PostgreSQL backup verification failed: {0}. No application files were changed." -f ($test.Errors -join '; '))
    }
    if ([string]$test.Manifest['Version'] -ne $CurrentVersion) {
        throw "Pre-update PostgreSQL backup version '$($test.Manifest['Version'])' does not match installed version '$CurrentVersion'."
    }
    return $candidate
}

function Copy-GravelApplicationSnapshot {
    param([string]$Destination)
    if (Test-Path -LiteralPath $Destination) { throw "Application snapshot folder already exists: $Destination" }
    $parent = Split-Path -Parent $Destination
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    $robocopy = (Get-Command robocopy.exe -ErrorAction Stop).Source
    & $robocopy $InstallRoot $Destination /E /XJ /R:2 /W:1 /XD '.git' 'node_modules' 'tests' 'e2e' /XF '.env' '/NFL' '/NDL' '/NJH' '/NJS' '/NP' | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Could not snapshot the previous application files (robocopy exit $LASTEXITCODE)." }
        if (-not (Test-Path -LiteralPath (Join-Path $Destination 'artisan') -PathType Leaf)) {
        throw 'Application snapshot is incomplete: artisan is missing.'
    }
    return $Destination
}

function Restore-GravelApplicationSnapshot {
    param([string]$Snapshot)
    if ([string]::IsNullOrWhiteSpace($Snapshot) -or -not (Test-Path -LiteralPath $Snapshot -PathType Container)) {
        throw "Application snapshot is missing: $Snapshot"
    }
    $robocopy = (Get-Command robocopy.exe -ErrorAction Stop).Source
    & $robocopy $Snapshot $InstallRoot /MIR /XJ /R:2 /W:1 /XD 'storage' '.git' 'node_modules' 'tests' 'e2e' 'cache' /XF '.env' '/NFL' '/NDL' '/NJH' '/NJS' '/NP' | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Could not restore the previous application files (robocopy exit $LASTEXITCODE)." }
    return $true
}

function Copy-GravelPackageFiles {
    param([string]$StageRoot)
    $robocopy = (Get-Command robocopy.exe -ErrorAction Stop).Source
    $commonExcludes = @('.git', 'node_modules', 'tests', 'e2e')
    foreach ($dir in $script:AllowedTopLevelDirectories) {
        $source = Join-Path $StageRoot $dir
        if (-not (Test-Path -LiteralPath $source -PathType Container)) { continue }
        $target = Join-Path $InstallRoot $dir
        if (-not (Test-Path -LiteralPath $target)) { New-Item -ItemType Directory -Force -Path $target | Out-Null }
        $mode = '/MIR'
        $excludeDirs = @($commonExcludes)
        $excludeFiles = @('.env', '.env.*')
        switch ($dir) {
            'bootstrap' { $excludeDirs += 'cache' }
            'public' { $excludeDirs += 'storage'; $excludeDirs += 'hot'; $excludeDirs += 'plugin-assets'; $excludeFiles += 'hot' }
            'database' { $excludeFiles += '*.sqlite'; $excludeFiles += '*.sqlite3'; $excludeFiles += '*.sqlite-wal'; $excludeFiles += '*.sqlite-shm'; $excludeFiles += '*.sqlite-journal' }
            'plugins' { $mode = '/E' }
        }
        $args = @($source, $target, $mode, '/XJ', '/R:2', '/W:1', '/XD') + $excludeDirs + @('/XF') + $excludeFiles + @('/NFL', '/NDL', '/NJH', '/NJS', '/NP')
        & $robocopy @args | Out-Null
        if ($LASTEXITCODE -ge 8) {
            throw "Could not install package folder '$dir' (robocopy exit $LASTEXITCODE)."
        }
    }
    foreach ($file in $script:AllowedTopLevelFiles) {
        if ($file -eq 'GRAVEL_VERSION') { continue }
        $source = Join-Path $StageRoot $file
        if (Test-Path -LiteralPath $source -PathType Leaf) {
            Copy-Item -LiteralPath $source -Destination (Join-Path $InstallRoot $file) -Force
        }
    }
    return $true
}

function Get-GravelManualStartCommand {
    $scriptRoot = Join-Path $InstallRoot 'deployment\windows'
    if ($Edition -eq 'network') {
        return "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$scriptRoot\Start-GravelNetwork.ps1`" -AppRoot `"$InstallRoot`" -DataRoot `"$DataRoot`""
    }
    return "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$scriptRoot\Start-Gravel.ps1`" -AppRoot `"$InstallRoot`" -DataRoot `"$DataRoot`" -NoBrowser"
}

function Resolve-GravelAccountSid {
    param([string]$Account)
    if ($Account -match '^S-1-') {
        return ([System.Security.Principal.SecurityIdentifier]::new($Account)).Value
    }
    $sid = ([System.Security.Principal.NTAccount]::new($Account)).Translate([System.Security.Principal.SecurityIdentifier])
    return $sid.Value
}

function Assert-GravelNetworkOperatorContext {
    param(
        [string]$TaskName = 'GRAVEL-Network-Server',
        [string]$ServiceAccount
    )
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $currentSid = $identity.User.Value
    $expectedAccount = $ServiceAccount
    $taskFound = $false
    if ([string]::IsNullOrWhiteSpace($expectedAccount)) {
        try {
            if (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) {
                $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
                if ($task -and $task.Principal -and -not [string]::IsNullOrWhiteSpace([string]$task.Principal.UserId)) {
                    $expectedAccount = [string]$task.Principal.UserId
                    $taskFound = $true
                }
            }
        } catch {
            $expectedAccount = ''
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($expectedAccount)) {
        try {
            $expectedSid = Resolve-GravelAccountSid $expectedAccount
        } catch {
            throw "Could not resolve the GRAVEL service account '$expectedAccount'. Pass -ServiceAccount with the Windows account that runs the GRAVEL-Network-Server task. Nothing was stopped or changed."
        }
        if ($expectedSid -ne $currentSid) {
            throw "Network Edition update must run under the GRAVEL service account '$expectedAccount'. Current account: $($identity.Name). Nothing was stopped or changed."
        }
        if ($taskFound -or -not [string]::IsNullOrWhiteSpace($ServiceAccount)) {
            $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
            if (-not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
                throw "Network Edition update must run from elevated PowerShell (Run as administrator) as the GRAVEL service account '$expectedAccount'. Current account: $($identity.Name). Nothing was stopped or changed."
            }
        }
    }

    $networkConfigPath = Join-Path $DataRoot 'network.json'
    if (-not (Test-Path -LiteralPath $networkConfigPath -PathType Leaf)) {
        throw "GRAVEL network profile is missing: $networkConfigPath. Nothing was stopped or changed."
    }
    $network = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
    $secretFile = Join-Path $DataRoot 'Secrets\postgres-password.xml'
    if ($network.PSObject.Properties['password_file'] -and $network.password_file) {
        $secretFile = [string]$network.password_file
    }
    if (-not (Test-Path -LiteralPath $secretFile -PathType Leaf)) {
        throw "Encrypted PostgreSQL credential not found: $secretFile. Run this update as the GRAVEL service account. Nothing was stopped or changed."
    }
    try {
        $secure = Import-Clixml -LiteralPath $secretFile
        if ($null -eq $secure) { throw 'Credential is empty.' }
    } catch {
        throw "Current account '$($identity.Name)' cannot decrypt the PostgreSQL credential '$secretFile'. Run this update under the GRAVEL service account that owns the DPAPI secret. Nothing was stopped or changed."
    }
}

function Assert-GravelRollbackDirectory {
    param(
        [string]$Candidate,
        [string]$Root,
        [string]$Label
    )
    if ([string]::IsNullOrWhiteSpace($Candidate)) { throw "$Label path is missing from update state." }
    if ($Candidate -match '(^|[\\/])\.\.([\\/]|$)') { throw "$Label path contains path traversal: $Candidate" }
    if (-not [System.IO.Path]::IsPathRooted($Candidate)) { throw "$Label path is not absolute: $Candidate" }
    $full = [System.IO.Path]::GetFullPath($Candidate).TrimEnd('\')
    $rootFull = [System.IO.Path]::GetFullPath($Root).TrimEnd('\')
    if (-not (Test-GravelPathWithin $full $rootFull) -or $full -ieq $rootFull) {
        throw "$Label path is outside the permitted GRAVEL directory '$rootFull': $full"
    }
    if (-not (Test-Path -LiteralPath $full -PathType Container)) { throw "$Label folder not found: $full" }
    $item = Get-Item -LiteralPath $full -Force
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "$Label cannot be a reparse point or junction: $full"
    }
    Assert-GravelNoReparsePoints -Path $full -Label $Label
    return $full
}

function Assert-GravelRollbackSnapshot {
    param([string]$Snapshot, [string]$ExpectedVersion)
    $snapshotRoot = Join-Path $DataRoot 'Backups\AppVersions'
    $full = Assert-GravelRollbackDirectory $Snapshot $snapshotRoot 'Application snapshot'
    foreach ($required in @('artisan', 'GRAVEL_VERSION', 'composer.json')) {
        if (-not (Test-Path -LiteralPath (Join-Path $full $required) -PathType Leaf)) {
            throw "Application snapshot is incomplete: missing $required in $full"
        }
    }
    if ([string]::IsNullOrWhiteSpace($ExpectedVersion)) {
        throw 'Update state does not record the previous version. Cannot verify the application snapshot.'
    }
    $snapshotVersion = (Get-Content -LiteralPath (Join-Path $full 'GRAVEL_VERSION') -Raw).Trim()
    if ($snapshotVersion -ne $ExpectedVersion) {
        throw "Application snapshot version '$snapshotVersion' does not match recorded previous version '$ExpectedVersion'."
    }
    return $full
}

function Assert-GravelRollbackBackup {
    param([string]$BackupDirectory, [string]$ExpectedVersion)
    $backupRoot = Join-Path $DataRoot 'Backups'
    $full = Assert-GravelRollbackDirectory $BackupDirectory $backupRoot 'Pre-update backup'
    if ([string]::IsNullOrWhiteSpace($ExpectedVersion)) {
        throw 'Update state does not record the previous version. Cannot verify the pre-update backup.'
    }
    if ($Edition -eq 'offline') {
        [void](Assert-GravelOfflineBackup $full $ExpectedVersion)
    } else {
        $test = Test-GravelBackupSet -BackupDirectory $full -PgRestorePath $PgRestorePath
        if (-not $test.IsValid) {
            throw ("Pre-update PostgreSQL backup verification failed: {0}" -f ($test.Errors -join '; '))
        }
        if ([string]$test.Manifest['Version'] -ne $ExpectedVersion) {
            throw "Pre-update PostgreSQL backup version '$($test.Manifest['Version'])' does not match recorded previous version '$ExpectedVersion'."
        }
    }
    return $full
}

function Invoke-GravelRollback {
    param(
        $State,
        [string]$BackupDirectory,
        [string]$SnapshotDirectory
    )
    Write-GravelUpdateLog 'Update failed. Starting recovery: restore the previous application files and the verified pre-update backup.' 'WARN'
    Write-GravelUpdateLog $script:DataLossNotice 'WARN'
    Set-GravelStateValue $State 'phase' 'rolling_back'
    Set-GravelStateValue $State 'in_progress' $true
    Set-GravelStateValue $State 'progress' 'Rolling back to the previous version'
    Write-GravelUpdateState $State

    $scriptRoot = Join-Path $InstallRoot 'deployment\windows'
    $manualStart = Get-GravelManualStartCommand
    try {
        $previousVersion = if ($State.PSObject.Properties['from_version']) { [string]$State.from_version } else { '' }
        $SnapshotDirectory = Assert-GravelRollbackSnapshot $SnapshotDirectory $previousVersion
        $BackupDirectory = Assert-GravelRollbackBackup $BackupDirectory $previousVersion
        try { Stop-GravelEditionServer $scriptRoot } catch { Write-GravelUpdateLog "Could not stop server during rollback: $($_.Exception.Message)" 'WARN' }
        [void](Restore-GravelApplicationSnapshot $SnapshotDirectory)
        Write-GravelUpdateLog 'Previous application files restored from snapshot.'
        if ($Edition -eq 'offline') {
            $restoreScript = Join-Path $scriptRoot 'Restore-Gravel.ps1'
            if (-not (Test-Path -LiteralPath $restoreScript -PathType Leaf)) { throw "Missing offline restore script: $restoreScript" }
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $restoreScript -BackupDirectory $BackupDirectory -AppRoot $InstallRoot -DataRoot $DataRoot -Force -LockHeldByUpdate | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'Offline restore script failed during rollback.' }
        } else {
            $restoreScript = Join-Path $scriptRoot 'Restore-GravelNetwork.ps1'
            if (-not (Test-Path -LiteralPath $restoreScript -PathType Leaf)) { throw "Missing network restore script: $restoreScript" }
            $args = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $restoreScript, '-BackupDirectory', $BackupDirectory, '-AppRoot', $InstallRoot, '-DataRoot', $DataRoot, '-Force', '-LockHeldByUpdate')
            if ($PgRestorePath) { $args += @('-PgRestorePath', $PgRestorePath) }
            if ($PgDumpPath) { $args += @('-PgDumpPath', $PgDumpPath) }
            if ($PsqlPath) { $args += @('-PsqlPath', $PsqlPath) }
            & powershell.exe @args | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'Network restore script failed during rollback.' }
        }
        Write-GravelUpdateLog 'Pre-update database and Storage backup restored. Transactions entered after that backup are not preserved.' 'WARN'
        Set-GravelStateValue $State 'phase' 'rolled_back'
        Set-GravelStateValue $State 'in_progress' $false
        Set-GravelStateValue $State 'progress' $null
        Set-GravelStateValue $State 'recovery' ("The previous version and pre-update backup were restored. Keep backup folder '$BackupDirectory' for audit. If the server is stopped, start it with: $manualStart " + $script:DataLossNotice)
        Write-GravelUpdateState $State
        return $true
    } catch {
        $rollbackError = $_.Exception.Message
        Write-GravelUpdateLog "Recovery failed: $rollbackError The GRAVEL server may remain stopped. Start it manually with: $manualStart Keep backup folder '$BackupDirectory' and snapshot '$SnapshotDirectory' safe for manual recovery." 'ERROR'
        Set-GravelStateValue $State 'phase' 'rollback_failed'
        Set-GravelStateValue $State 'in_progress' $false
        Set-GravelStateValue $State 'progress' $null
        Set-GravelStateValue $State 'recovery' ("Automatic recovery failed. The GRAVEL server may remain stopped. Start it manually with: $manualStart Restore application snapshot '$SnapshotDirectory' and backup folder '$BackupDirectory' manually with the edition restore script. " + $rollbackError + ' ' + $script:DataLossNotice)
        Write-GravelUpdateState $State
        return $false
    }
}

# ---------------------------------------------------------------------------
# Rollback last interrupted/failed update
# ---------------------------------------------------------------------------
if ($RollbackLast) {
    $lock = $null
    try {
        if ($Edition -eq 'network') {
            Assert-GravelNetworkOperatorContext -ServiceAccount $ServiceAccount
        }
        if (Test-GravelRestoreInProgress $DataRoot) { throw 'A GRAVEL restore is already in progress. Rollback aborted.' }
        if (Test-GravelBackupLockHeld $DataRoot) { throw 'A GRAVEL backup is already in progress. Rollback aborted.' }
        if (-not (Test-Path -LiteralPath $script:StatePath -PathType Leaf) -and -not (Test-Path -LiteralPath ($script:StatePath + '.bak') -PathType Leaf)) {
            $manualStart = Get-GravelManualStartCommand
            throw "No update state was found. No files were restored. If the GRAVEL server is stopped, start it manually with: $manualStart"
        }
        $lock = Enter-GravelUpdateLock $DataRoot
        $state = Read-GravelUpdateState
        $stateEdition = if ($state.PSObject.Properties['edition'] -and $state.edition) { [string]$state.edition } else { '' }
        if ($stateEdition -ne $Edition) {
            throw "Update state edition '$stateEdition' does not match requested edition '$Edition'. Rollback aborted. No files were restored."
        }
        $backupDir = if ($state.PSObject.Properties['backup'] -and $state.backup) { [string]$state.backup } else { '' }
        $snapshotDir = if ($state.PSObject.Properties['app_snapshot'] -and $state.app_snapshot) { [string]$state.app_snapshot } else { '' }
        if ($state.phase -eq 'success' -and -not $state.in_progress) {
            throw 'The last recorded update completed successfully. -RollbackLast only recovers failed or interrupted updates.'
        }
        if ($state.phase -eq 'rolled_back' -and -not $state.in_progress) {
            Write-GravelUpdateLog 'The last update was already rolled back. No changes were made.' 'WARN'
            return
        }
        if ([string]::IsNullOrWhiteSpace($backupDir) -or [string]::IsNullOrWhiteSpace($snapshotDir)) {
            $manualStart = Get-GravelManualStartCommand
            $detail = if ([string]::IsNullOrWhiteSpace($backupDir) -and [string]::IsNullOrWhiteSpace($snapshotDir)) {
                'No pre-update backup or application snapshot was recorded before the update stopped.'
            } elseif ([string]::IsNullOrWhiteSpace($backupDir)) {
                'The pre-update backup was not recorded before the update stopped.'
            } else {
                'The application snapshot was not recorded before the update stopped.'
            }
            Set-GravelStateValue $state 'in_progress' $false
            Set-GravelStateValue $state 'phase' 'interrupted'
            Set-GravelStateValue $state 'error' $detail
            Set-GravelStateValue $state 'recovery' ("$detail No files were restored automatically. The GRAVEL server may remain stopped. Start it manually with: $manualStart Then inspect the update log and recorded paths before retrying recovery. " + $script:DataLossNotice)
            Write-GravelUpdateState $state
            Write-GravelUpdateLog "$detail Rollback aborted. Manual start command: $manualStart" 'ERROR'
            throw "$detail Rollback aborted without restoring any files. The GRAVEL server may remain stopped. Start it manually with: $manualStart"
        }
        Set-GravelStateValue $state 'recovery' $null
        $ok = Invoke-GravelRollback $state $backupDir $snapshotDir
        if (-not $ok) { throw "Rollback failed. See $script:LogPath and follow the recovery instructions. If the GRAVEL server is stopped, start it manually with: $(Get-GravelManualStartCommand)" }
        Write-GravelUpdateLog 'Rollback finished successfully.' 'WARN'
        return
    } finally {
        if ($lock) { Exit-GravelUpdateLock $lock }
    }
}

# ---------------------------------------------------------------------------
# Verify inputs for a new update
# ---------------------------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($ManifestPath) -or [string]::IsNullOrWhiteSpace($SignaturePath) -or [string]::IsNullOrWhiteSpace($PackagePath)) {
    throw 'ManifestPath, SignaturePath, and PackagePath are required to apply an update. Use -RollbackLast only for recovery.'
}
$ManifestPath = [System.IO.Path]::GetFullPath($ManifestPath)
$SignaturePath = [System.IO.Path]::GetFullPath($SignaturePath)
$PackagePath = [System.IO.Path]::GetFullPath($PackagePath)
foreach ($file in @($ManifestPath, $SignaturePath, $PackagePath)) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
        throw "Required update file not found: $file"
    }
}
if (-not $PublicKeyBase64 -or [string]::IsNullOrWhiteSpace($PublicKeyBase64)) {
    throw 'GRAVEL_UPDATE_PUBLIC_KEY is not configured. Updates are refused until an official Ed25519 signing key is pinned.'
}

$currentVersion = Get-GravelInstalledVersion
$stateBefore = Read-GravelUpdateState
if (-not $PreflightOnly) {
    if ((Test-Path -LiteralPath $script:StatePath -PathType Leaf) -and $stateBefore.in_progress) {
        # Previous run crashed while holding no lock (or the lock is stale).
        if (-not (Test-GravelUpdateInProgress $DataRoot)) {
            Set-GravelStateValue $stateBefore 'in_progress' $false
            Set-GravelStateValue $stateBefore 'phase' 'interrupted'
            Set-GravelStateValue $stateBefore 'error' 'The previous update did not finish.'
            Set-GravelStateValue $stateBefore 'recovery' 'Run Apply-GravelUpdate.ps1 -RollbackLast to restore the recorded application snapshot and pre-update backup. If a stale update lock remains, verify no Apply-GravelUpdate.ps1 process is running and remove it, then run -RollbackLast.'
            Write-GravelUpdateState $stateBefore
            Write-GravelUpdateLog 'Interrupted update detected. Run -RollbackLast before starting a new update.' 'ERROR'
            throw 'A previous update was interrupted. Run Apply-GravelUpdate.ps1 -RollbackLast before starting a new update.'
        }
    }
}

# Verify signed manifest and package with PHP and PowerShell checks.
$manifest = Get-GravelManifestInfo -ManifestPath $ManifestPath -PackagePath $PackagePath -CurrentVersion $currentVersion
$highestApplied = Get-GravelHighestApplied $stateBefore
if ($highestApplied -and (Compare-GravelVersion ([string]$manifest.version) $highestApplied) -le 0) {
    throw "Update version $($manifest.version) is not newer than the highest version already applied ($highestApplied). Replays are refused."
}
Invoke-GravelPackageVerify -ManifestPath $ManifestPath -SignaturePath $SignaturePath -PackagePath $PackagePath

$stagingDir = Get-GravelPackageTempRoot
New-Item -ItemType Directory -Force -Path $stagingDir | Out-Null
$lock = $null
$envNamesToClear = $true
$modified = $false
$snapshotDir = $null
$backupDir = $null
$state = $stateBefore

try {
    Assert-GravelZipEntriesUnique $PackagePath
    Expand-Archive -LiteralPath $PackagePath -DestinationPath $stagingDir -Force
    [void](Test-GravelStagedPackage -StageRoot $stagingDir -ExpectedEdition $Edition -ExpectedVersion ([string]$manifest.version))
    Write-GravelUpdateLog "Preflight checks passed for GRAVEL $($manifest.version) ($Edition edition)."

    $scriptRoot = Join-Path $InstallRoot 'deployment\windows'
    foreach ($requiredScript in @('GravelBackupCommon.ps1')) {
        if (-not (Test-Path -LiteralPath (Join-Path $scriptRoot $requiredScript) -PathType Leaf)) {
            throw "Current installation is missing $requiredScript"
        }
    }

    if ($PreflightOnly) {
        if (Test-GravelUpdateInProgress $DataRoot) { throw 'A GRAVEL update is currently in progress.' }
        if (Test-GravelRestoreInProgress $DataRoot) { throw 'A GRAVEL restore is currently in progress.' }
        if (Test-GravelBackupLockHeld $DataRoot) { throw 'A GRAVEL backup is currently in progress.' }
        Write-Host "Update preflight passed. No files or business data were changed. Version $currentVersion -> $($manifest.version)."
        return
    }

    if ($Edition -eq 'network') {
        Assert-GravelNetworkOperatorContext -ServiceAccount $ServiceAccount
    }

    if (-not $Force) {
        $confirmation = Read-Host ("Apply GRAVEL update {0} -> {1} ({2} edition)? A verified backup is taken first. Type APPLY to continue" -f $currentVersion, $manifest.version, $Edition)
        if ($confirmation -cne 'APPLY') {
            Write-Host 'Update cancelled. No files or business data were changed.'
            return
        }
    }

    if (Test-GravelRestoreInProgress $DataRoot) { throw 'A GRAVEL restore is in progress. Update aborted before changing any files.' }
    if (Test-GravelBackupLockHeld $DataRoot) { throw 'A GRAVEL backup is in progress. Update aborted before changing any files.' }
    $lock = Enter-GravelUpdateLock $DataRoot
    if (Test-GravelRestoreInProgress $DataRoot) { throw 'A GRAVEL restore is in progress. Update aborted before changing any files.' }
    if (Test-GravelBackupLockHeld $DataRoot) { throw 'A GRAVEL backup is in progress. Update aborted before changing any files.' }

    $state = Read-GravelUpdateState
    if ($state.in_progress) {
        Set-GravelStateValue $state 'in_progress' $false
        Set-GravelStateValue $state 'phase' 'interrupted'
        Set-GravelStateValue $state 'error' 'The previous update did not finish.'
        Set-GravelStateValue $state 'recovery' 'Run Apply-GravelUpdate.ps1 -RollbackLast to restore the recorded application snapshot and pre-update backup.'
        Write-GravelUpdateState $state
        throw 'A previous update was interrupted. Run Apply-GravelUpdate.ps1 -RollbackLast before starting a new update.'
    }

    Set-GravelStateValue $state 'edition' $Edition
    Set-GravelStateValue $state 'installed_version' $currentVersion
    Set-GravelStateValue $state 'phase' 'verifying'
    Set-GravelStateValue $state 'in_progress' $true
    Set-GravelStateValue $state 'progress' 'Verification passed; preparing update'
    Set-GravelStateValue $state 'from_version' $currentVersion
    Set-GravelStateValue $state 'to_version' [string]$manifest.version
    Set-GravelStateValue $state 'backup' $null
    Set-GravelStateValue $state 'app_snapshot' $null
    Set-GravelStateValue $state 'error' $null
    Set-GravelStateValue $state 'recovery' $null
    Set-GravelStateValue $state 'progress' 'Stopping GRAVEL and taking a verified backup'
    Set-GravelStateValue $state 'phase' 'backup'
    Write-GravelUpdateState $state
    Write-GravelUpdateLog "Update started: $currentVersion -> $($manifest.version) ($Edition edition)."

    # Stop the server, then take and verify the backup before changing files.
    Stop-GravelEditionServer $scriptRoot
    $backupDir = Invoke-GravelPreUpdateBackup -CurrentVersion $currentVersion
    Set-GravelStateValue $state 'backup' $backupDir
    Write-GravelUpdateState $state
    Write-GravelUpdateLog "Pre-update backup verified: $backupDir"

    # Snapshot application files.
    $snapshotRoot = Join-Path $DataRoot 'Backups\AppVersions'
    $snapshotDir = Join-Path $snapshotRoot ((Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + ($manifest.version -replace '[^A-Za-z0-9._-]', '-'))
    Set-GravelStateValue $state 'phase' 'snapshot'
    Set-GravelStateValue $state 'progress' 'Saving previous application files'
    Write-GravelUpdateState $state
    [void](Copy-GravelApplicationSnapshot $snapshotDir)
    Set-GravelStateValue $state 'app_snapshot' $snapshotDir
    Write-GravelUpdateState $state
    Write-GravelUpdateLog "Previous application snapshot saved: $snapshotDir"

    # Apply package files with the explicit allowlist.
    $modified = $true
    Set-GravelStateValue $state 'phase' 'applying'
    Set-GravelStateValue $state 'progress' 'Installing verified package files'
    Write-GravelUpdateState $state
    [void](Copy-GravelPackageFiles $stagingDir)
    Write-GravelUpdateLog 'Application files installed.'

    # Run migrations with the new code.
    Set-GravelStateValue $state 'phase' 'migrating'
    Set-GravelStateValue $state 'progress' 'Running database migrations'
    Write-GravelUpdateState $state
    Set-GravelPhpEnvironment 'migrate'
    $migrationCode = Invoke-GravelPhp @('migrate', '--force')
    if ($migrationCode -ne 0) {
        throw "Database migration failed with exit code $migrationCode."
    }
    $clearCode = Invoke-GravelPhp @('optimize:clear')
    if ($clearCode -ne 0) {
        Write-GravelUpdateLog "Warning: application caches could not be cleared (exit $clearCode)." 'WARN'
    }
    Write-GravelUpdateLog 'Database migrations completed.'

    # Record the new version marker only after migrations succeed.
    Copy-Item -LiteralPath (Join-Path $stagingDir 'GRAVEL_VERSION') -Destination (Join-Path $InstallRoot 'GRAVEL_VERSION') -Force

    # Health check through the edition start script.
    Set-GravelStateValue $state 'phase' 'health_check'
    Set-GravelStateValue $state 'progress' 'Checking application health'
    Write-GravelUpdateState $state
    Start-GravelEditionServer $scriptRoot
    Write-GravelUpdateLog 'Health check passed.'

    # Success: record version history and replay floor.
    $applied = @($state.applied_versions)
    if ($applied -notcontains [string]$manifest.version) { $applied += [string]$manifest.version }
    $highest = $highestApplied
    if (-not $highest -or (Compare-GravelVersion ([string]$manifest.version) $highest) -gt 0) { $highest = [string]$manifest.version }
    Set-GravelStateValue $state 'highest_applied_version' $highest
    Set-GravelStateValue $state 'applied_versions' $applied
    Set-GravelStateValue $state 'installed_version' ([string]$manifest.version)
    Set-GravelStateValue $state 'phase' 'success'
    Set-GravelStateValue $state 'in_progress' $false
    Set-GravelStateValue $state 'progress' $null
    Set-GravelStateValue $state 'prepared' $null
    Set-GravelStateValue $state 'available' $null
    Set-GravelStateValue $state 'error' $null
    Set-GravelStateValue $state 'recovery' $null
    Write-GravelUpdateState $state
    Write-GravelUpdateLog "Update completed successfully: GRAVEL $($manifest.version) ($Edition edition). Backup kept at $backupDir."
    Write-Host "GRAVEL ($Edition) update verified and applied successfully: $currentVersion -> $($manifest.version)."
} catch {
    $failure = $_.Exception.Message
    if ($null -ne $lock) {
        Write-GravelUpdateLog "Update failed: $failure" 'ERROR'
        if ($modified) {
            Set-GravelStateValue $state 'error' $failure
            $rolledBack = Invoke-GravelRollback $state $backupDir $snapshotDir
            if ($rolledBack) {
                throw "Update failed and the previous version was restored from backup: $failure $($script:DataLossNotice)"
            }
            throw "Update failed and automatic recovery also failed. $failure See $($script:LogPath) and restore backup '$backupDir' manually."
        }
        Set-GravelStateValue $state 'error' $failure
        Set-GravelStateValue $state 'phase' 'failed'
        Set-GravelStateValue $state 'in_progress' $false
        Set-GravelStateValue $state 'progress' $null
        Set-GravelStateValue $state 'recovery' 'No application files were changed. Fix the cause and try again.'
        Write-GravelUpdateState $state
        $restartError = $null
        try {
            $restartRoot = Join-Path $InstallRoot 'deployment\windows'
            $restartNetwork = Join-Path $restartRoot 'Start-GravelNetwork.ps1'
            $restartOffline = Join-Path $restartRoot 'Start-Gravel.ps1'
            if ((Test-Path -LiteralPath $restartNetwork) -or (Test-Path -LiteralPath $restartOffline)) {
                Start-GravelEditionServer $restartRoot
            }
        } catch {
            $restartError = $_.Exception.Message
        }
        if ($restartError) {
            $manualStart = Get-GravelManualStartCommand
            $restartMessage = "Could not restart GRAVEL after the failed attempt: $restartError. The GRAVEL application server may remain stopped. Start it manually with: $manualStart"
            Set-GravelStateValue $state 'error' ($failure + ' ' + $restartMessage)
            Set-GravelStateValue $state 'recovery' ($restartMessage + ' No application files were changed. ' + $script:DataLossNotice)
            Write-GravelUpdateState $state
            Write-GravelUpdateLog $restartMessage 'ERROR'
            $failure = $failure + ' ' + $restartMessage
        }
    }
    throw $failure
} finally {
    if ($envNamesToClear) { Clear-GravelPhpEnvironment }
    Remove-Item Env:\GRAVEL_UPDATE_PUBLIC_KEY -ErrorAction SilentlyContinue
    if ($lock) { Exit-GravelUpdateLock $lock }
    if (Test-Path -LiteralPath $stagingDir) {
        Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
