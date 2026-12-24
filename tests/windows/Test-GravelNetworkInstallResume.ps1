# Regression tests for GRAVEL Network Install-GravelNetwork.ps1 -Resume file sync.
# Uses temporary fixtures only. It never touches a live installation or shop data.

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$winDir = Join-Path $repoRoot 'deployment\windows'
. (Join-Path $winDir 'GravelNetworkCommon.ps1')

$script:passed = 0
$script:failed = 0
$script:junctions = New-Object System.Collections.Generic.List[string]
$script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-install-resume-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $script:tmp | Out-Null
$utf8 = [System.Text.UTF8Encoding]::new($false)

function Assert-True {
    param([bool]$Condition, [string]$Name)
    if ($Condition) {
        $script:passed++
        Write-Host "  PASS: $Name"
    } else {
        $script:failed++
        Write-Host "  FAIL: $Name"
        throw "Assertion failed: $Name"
    }
}

function Assert-Throws {
    param([scriptblock]$Block, [string]$Pattern, [string]$Name)
    $threw = $false
    $message = ''
    try { & $Block | Out-Null } catch { $threw = $true; $message = $_.Exception.Message }
    if (-not $threw) {
        $script:failed++
        Write-Host "  FAIL: $Name (no error thrown)"
        throw "Assertion failed: $Name"
    }
    if ($message -notmatch $Pattern) {
        $script:failed++
        Write-Host "  FAIL: $Name (unexpected error: $message)"
        throw "Assertion failed: $Name"
    }
    $script:passed++
    Write-Host "  PASS: $Name"
}

function Write-TextFile {
    param([string]$Path, [string]$Content)
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Content, $utf8)
}

function New-Junction {
    param([string]$Path, [string]$Target)
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path), $Target | Out-Null
    New-Item -ItemType Junction -Path $Path -Target $Target | Out-Null
    [void]$script:junctions.Add($Path)
}

function Write-Validator {
    param([string]$Path, [switch]$Fail)
    if ($Fail) {
        $body = @'
param([string]$PackageRoot)
$ErrorActionPreference = 'Stop'
throw 'Simulated validation failure'
'@
    } else {
        $body = @'
param([string]$PackageRoot)
$ErrorActionPreference = 'Stop'
if (Test-Path -LiteralPath (Join-Path $PackageRoot 'bootstrap\cache\packages.php')) { throw 'Stale generated file remains' }
if ((Get-Content -LiteralPath (Join-Path $PackageRoot 'artisan') -Raw).Trim() -ne 'new-artisan') { throw 'New application file was not installed' }
if (-not (Test-Path -LiteralPath (Join-Path $PackageRoot 'app\New.php'))) { throw 'New app file is missing' }
'@
    }
    Write-TextFile $Path $body
}

function New-InstallFixture {
    param([string]$Name)
    $root = Join-Path $script:tmp $Name
    $source = Join-Path $root 'source'
    $install = Join-Path $root 'install'
    $data = Join-Path $root 'data'
    $sourceFiles = @(
        'artisan', 'GRAVEL_VERSION', 'composer.json', 'composer.lock',
        'vendor/autoload.php', 'bootstrap/app.php', 'bootstrap/providers.php',
        'app/New.php', 'public/build/manifest.json', 'public/index.php',
        'routes/web.php', 'runtime/php/php.exe', 'runtime/php/php-cgi.exe',
        'runtime/php/php.ini', 'runtime/caddy/caddy.exe'
    )
    foreach ($relative in $sourceFiles) {
        $content = if ($relative -eq 'artisan') { 'new-artisan' } else { "new:$relative" }
        Write-TextFile (Join-Path $source $relative.Replace('/', '\')) $content
    }
    $entries = @()
    foreach ($relative in $sourceFiles) {
        $entries += [ordered]@{ path = $relative; sha256 = ('0' * 64); bytes = 1 }
    }
    $manifest = [ordered]@{
        schema = 1; product = 'GRAVEL'; edition = 'network'; package_version = '0.1.0'; platform = 'windows-x64'; files = $entries
    }
    Write-TextFile (Join-Path $source 'runtime\manifest.json') (($manifest | ConvertTo-Json -Depth 6) + "`n")
    Write-TextFile (Join-Path $source '.env') 'APP_KEY=source-must-not-overwrite'
    Write-TextFile (Join-Path $source 'Secrets\postgres-password.xml') '<Objs>source-must-not-overwrite</Objs>'
    Write-TextFile (Join-Path $source 'storage\receipts\source.txt') 'source-must-not-overwrite'

    Write-TextFile (Join-Path $install 'artisan') 'old-artisan'
    Write-TextFile (Join-Path $install 'GRAVEL_VERSION') '0.0.9'
    Write-TextFile (Join-Path $install 'composer.json') '{"name":"old"}'
    Write-TextFile (Join-Path $install 'composer.lock') '{"packages":[]}'
    Write-TextFile (Join-Path $install 'vendor\autoload.php') 'old-autoload'
    Write-TextFile (Join-Path $install 'bootstrap\app.php') 'old-bootstrap'
    Write-TextFile (Join-Path $install 'bootstrap\cache\packages.php') '<?php return ["stale" => true];'
    Write-TextFile (Join-Path $install 'bootstrap\cache\config.php') '<?php return ["stale" => true];'
    Write-TextFile (Join-Path $install 'app\Old.php') 'old-app-code'
    Write-TextFile (Join-Path $install 'public\build\manifest.json') '{"old":true}'
    Write-TextFile (Join-Path $install 'public\build\old.js') 'old-asset'
    Write-TextFile (Join-Path $install 'routes\web.php') 'old-routes'
    Write-TextFile (Join-Path $install 'routes\old.php') 'stale-route'
    Write-TextFile (Join-Path $install 'runtime\php\php.exe') 'old-php'
    Write-TextFile (Join-Path $install '.env') 'APP_KEY=keep-install-env'
    Write-TextFile (Join-Path $install 'Secrets\postgres-password.xml') '<Objs>keep-install-secret</Objs>'
    Write-TextFile (Join-Path $install 'storage\receipts\old.txt') 'keep-install-storage'
    Write-TextFile (Join-Path $install 'Backups\marker.txt') 'keep-install-backup'

    Write-TextFile (Join-Path $data '.env') 'APP_KEY=keep-data-env'
    Write-TextFile (Join-Path $data 'Secrets\postgres-password.xml') '<Objs>keep-data-secret</Objs>'
    Write-TextFile (Join-Path $data 'Storage\app\public\upload.txt') 'keep-upload'
    Write-TextFile (Join-Path $data 'Storage\private\private.txt') 'keep-private'
    Write-TextFile (Join-Path $data 'Backups\existing\marker.txt') 'keep-data-backup'
    Write-TextFile (Join-Path $data 'Postgres\data\PG_VERSION') '16'
    $publicStorage = Join-Path $install 'public\storage'
    New-Junction -Path $publicStorage -Target (Join-Path $data 'Storage\app\public')

    $validatorOk = Join-Path $root 'validator-ok.ps1'
    $validatorFail = Join-Path $root 'validator-fail.ps1'
    Write-Validator $validatorOk
    Write-Validator $validatorFail -Fail

    return [pscustomobject]@{
        Root = $root; SourceRoot = $source; InstallRoot = $install; DataRoot = $data
        PublicStorage = $publicStorage; ValidatorOk = $validatorOk; ValidatorFail = $validatorFail
        StalePackages = (Join-Path $install 'bootstrap\cache\packages.php')
        StaleConfig = (Join-Path $install 'bootstrap\cache\config.php')
        StaleApp = (Join-Path $install 'app\Old.php')
        StaleAsset = (Join-Path $install 'public\build\old.js')
        StaleRoute = (Join-Path $install 'routes\old.php')
        NewApp = (Join-Path $install 'app\New.php')
        InstallEnv = (Join-Path $install '.env')
        InstallSecret = (Join-Path $install 'Secrets\postgres-password.xml')
        InstallStorage = (Join-Path $install 'storage\receipts\old.txt')
        InstallBackup = (Join-Path $install 'Backups\marker.txt')
        DataEnv = (Join-Path $data '.env')
        DataSecret = (Join-Path $data 'Secrets\postgres-password.xml')
        Upload = (Join-Path $data 'Storage\app\public\upload.txt')
        PrivateData = (Join-Path $data 'Storage\private\private.txt')
        DataBackup = (Join-Path $data 'Backups\existing\marker.txt')
        PostgresData = (Join-Path $data 'Postgres\data\PG_VERSION')
    }
}

function Assert-ProtectedData {
    param($Fixture, [string]$Context, [switch]$SkipJunction)
    Assert-True ((Get-Content -LiteralPath $Fixture.InstallEnv -Raw) -eq 'APP_KEY=keep-install-env') "$Context preserves installation .env"
    Assert-True ((Get-Content -LiteralPath $Fixture.InstallSecret -Raw) -eq '<Objs>keep-install-secret</Objs>') "$Context preserves installation encrypted credential"
    Assert-True ((Get-Content -LiteralPath $Fixture.InstallStorage -Raw) -eq 'keep-install-storage') "$Context preserves installation storage contents"
    Assert-True ((Get-Content -LiteralPath $Fixture.InstallBackup -Raw) -eq 'keep-install-backup') "$Context preserves installation Backups"
    Assert-True ((Get-Content -LiteralPath $Fixture.DataEnv -Raw) -eq 'APP_KEY=keep-data-env') "$Context preserves DataRoot .env"
    Assert-True ((Get-Content -LiteralPath $Fixture.DataSecret -Raw) -eq '<Objs>keep-data-secret</Objs>') "$Context preserves DataRoot encrypted credential"
    Assert-True ((Get-Content -LiteralPath $Fixture.Upload -Raw) -eq 'keep-upload') "$Context preserves public Storage contents"
    Assert-True ((Get-Content -LiteralPath $Fixture.PrivateData -Raw) -eq 'keep-private') "$Context preserves private Storage contents"
    Assert-True ((Get-Content -LiteralPath $Fixture.DataBackup -Raw) -eq 'keep-data-backup') "$Context preserves DataRoot Backups"
    Assert-True ((Get-Content -LiteralPath $Fixture.PostgresData -Raw) -eq '16') "$Context preserves PostgreSQL data"
    if (-not $SkipJunction) {
        $link = Get-Item -LiteralPath $Fixture.PublicStorage -Force
        $targets = @($link.Target | ForEach-Object { [System.IO.Path]::GetFullPath([string]$_) })
        Assert-True ($link.LinkType -and ($targets -contains [System.IO.Path]::GetFullPath((Join-Path $Fixture.DataRoot 'Storage\app\public')))) "$Context preserves the public storage junction"
    }
}

function Run-Test {
    param([string]$Name, [scriptblock]$Body)
    Write-Host "TEST: $Name"
    try { & $Body } catch { if ($_.Exception.Message -notmatch '^Assertion failed:') { $script:failed++; Write-Host "  ERROR: $($_.Exception.Message)" } }
}

try {
    Run-Test 'resume removes stale generated and old application files while preserving protected data' {
        $fx = New-InstallFixture 'resume-ok'
        Install-GravelNetworkFiles -SourceRoot $fx.SourceRoot -InstallRoot $fx.InstallRoot -ValidatorPath $fx.ValidatorOk -Resume
        Assert-True (-not (Test-Path -LiteralPath $fx.StalePackages)) 'stale bootstrap/cache/packages.php is removed'
        Assert-True (-not (Test-Path -LiteralPath $fx.StaleConfig)) 'stale bootstrap/cache/config.php is removed'
        Assert-True (-not (Test-Path -LiteralPath $fx.StaleApp)) 'stale old application file is removed'
        Assert-True (-not (Test-Path -LiteralPath $fx.StaleAsset)) 'stale old public asset is removed'
        Assert-True (-not (Test-Path -LiteralPath $fx.StaleRoute)) 'stale old route file is removed'
        Assert-True ((Get-Content -LiteralPath (Join-Path $fx.InstallRoot 'artisan') -Raw) -eq 'new-artisan') 'new application files are installed'
        Assert-True (Test-Path -LiteralPath $fx.NewApp) 'new app file is installed'
        Assert-True ((Get-Content -LiteralPath (Join-Path $fx.InstallRoot 'bootstrap\app.php') -Raw) -eq 'new:bootstrap/app.php') 'bootstrap application file is updated'
        Assert-ProtectedData $fx 'Successful resume'
    }

    Run-Test 'validation failure rolls back application files and keeps protected data' {
        $fx = New-InstallFixture 'resume-validation-fail'
        Assert-Throws {
            Install-GravelNetworkFiles -SourceRoot $fx.SourceRoot -InstallRoot $fx.InstallRoot -ValidatorPath $fx.ValidatorFail -Resume
        } 'previous application files were restored' 'validation failure reports rollback'
        Assert-True ((Get-Content -LiteralPath (Join-Path $fx.InstallRoot 'artisan') -Raw) -eq 'old-artisan') 'rollback restores old artisan'
        Assert-True ((Get-Content -LiteralPath (Join-Path $fx.InstallRoot 'GRAVEL_VERSION') -Raw) -eq '0.0.9') 'rollback restores old version marker'
        Assert-True (Test-Path -LiteralPath $fx.StaleApp) 'rollback restores removed old application file'
        Assert-True (Test-Path -LiteralPath $fx.StalePackages) 'rollback restores old generated cache state'
        Assert-True (Test-Path -LiteralPath $fx.StaleAsset) 'rollback restores old public asset'
        Assert-True (-not (Test-Path -LiteralPath $fx.NewApp)) 'rollback removes newly copied application file'
        Assert-ProtectedData $fx 'Validation rollback'
    }

    Run-Test 'stale cleanup skips reparse points and never deletes their targets' {
        $fx = New-InstallFixture 'resume-reparse'
        $target = Join-Path $fx.Root 'linked-target'
        Write-TextFile (Join-Path $target 'keep.txt') 'keep-linked-data'
        $linkedDir = Join-Path $fx.InstallRoot 'app\linked'
        New-Junction -Path $linkedDir -Target $target
        [void](Remove-GravelNetworkStaleFiles -InstallRoot $fx.InstallRoot -ManifestPath (Join-Path $fx.SourceRoot 'runtime\manifest.json'))
        Assert-True (Test-Path -LiteralPath $linkedDir) 'reparse point directory is preserved'
        Assert-True ((Get-Content -LiteralPath (Join-Path $target 'keep.txt') -Raw) -eq 'keep-linked-data') 'reparse point target data is preserved'
        Assert-ProtectedData $fx 'Reparse point cleanup'
    }

    Run-Test 'copy failure rolls back and preserves protected data' {
        $fx = New-InstallFixture 'resume-copy-fail'
        $missingSource = Join-Path $fx.Root 'missing-source'
        Assert-Throws {
            Install-GravelNetworkFiles -SourceRoot $missingSource -InstallRoot $fx.InstallRoot -ValidatorPath $fx.ValidatorOk -Resume
        } 'previous application files were restored' 'copy failure reports rollback'
        Assert-True ((Get-Content -LiteralPath (Join-Path $fx.InstallRoot 'artisan') -Raw) -eq 'old-artisan') 'copy failure keeps old application files'
        Assert-True (Test-Path -LiteralPath $fx.StaleApp) 'copy failure keeps old app files in place'
        Assert-ProtectedData $fx 'Copy failure rollback'
    }

    Run-Test 'protected path rules cover data, secrets, storage, backups, and sqlite files' {
        foreach ($path in @('.env', '.env.production', 'storage\receipts\a.pdf', 'public/storage', 'Backups\backup\file.txt', 'Secrets\postgres-password.xml', 'database\gravel.sqlite-wal')) {
            Assert-True (Test-GravelNetworkProtectedInstallPath $path) "protected path: $path"
        }
        foreach ($path in @('bootstrap\cache\packages.php', 'app\New.php', 'public\build\manifest.json')) {
            Assert-True (-not (Test-GravelNetworkProtectedInstallPath $path)) "not protected: $path"
        }
    }

    Run-Test 'incomplete rollback snapshot aborts before modifying installation files' {
        $fx = New-InstallFixture 'resume-incomplete-snapshot'
        $originalCopy = (Get-Item -Path Function:\Copy-GravelNetworkInstallSnapshot).ScriptBlock
        try {
            $script:gravelOriginalCopySnapshot = $originalCopy
            Set-Item -Path Function:\Copy-GravelNetworkInstallSnapshot -Value {
                param([string]$InstallRoot, [string]$Destination)
                $copied = & $script:gravelOriginalCopySnapshot -InstallRoot $InstallRoot -Destination $Destination
                Remove-Item -LiteralPath (Join-Path $copied 'app\Old.php') -Force
                return $copied
            }
            Assert-Throws {
                Install-GravelNetworkFiles -SourceRoot $fx.SourceRoot -InstallRoot $fx.InstallRoot -ValidatorPath $fx.ValidatorOk -Resume
            } 'snapshot is incomplete' 'incomplete snapshot is rejected'
        } finally {
            Set-Item -Path Function:\Copy-GravelNetworkInstallSnapshot -Value $originalCopy
            Remove-Variable -Name gravelOriginalCopySnapshot -Scope Script -ErrorAction SilentlyContinue
        }
        Assert-True ((Get-Content -LiteralPath (Join-Path $fx.InstallRoot 'artisan') -Raw) -eq 'old-artisan') 'incomplete snapshot leaves old artisan unchanged'
        Assert-True ((Get-Content -LiteralPath (Join-Path $fx.InstallRoot 'GRAVEL_VERSION') -Raw) -eq '0.0.9') 'incomplete snapshot leaves old version marker unchanged'
        Assert-True (Test-Path -LiteralPath $fx.StaleApp) 'incomplete snapshot leaves old app files unchanged'
        Assert-True (Test-Path -LiteralPath $fx.StalePackages) 'incomplete snapshot leaves old cache files unchanged'
        Assert-True (-not (Test-Path -LiteralPath $fx.NewApp)) 'incomplete snapshot does not copy new app files'
        Assert-ProtectedData $fx 'Incomplete snapshot abort'
    }

    Run-Test 'storage junction creation failure rolls back application files' {
        $fx = New-InstallFixture 'resume-junction-fail'
        & cmd.exe /d /c rmdir "$($fx.PublicStorage)" 2>$null | Out-Null
        Assert-True (-not (Test-Path -LiteralPath $fx.PublicStorage)) 'test setup removed the existing storage junction'
        $blocker = Join-Path $fx.Root 'storage-blocker'
        Write-TextFile $blocker 'not-a-directory'
        $badTarget = Join-Path $blocker 'app\public'
        Assert-Throws {
            Install-GravelNetworkFiles -SourceRoot $fx.SourceRoot -InstallRoot $fx.InstallRoot -ValidatorPath $fx.ValidatorOk -Resume -StorageJunctionPath $fx.PublicStorage -StorageJunctionTarget $badTarget
        } 'previous application files were restored' 'junction creation failure reports rollback'
        Assert-True ((Get-Content -LiteralPath (Join-Path $fx.InstallRoot 'artisan') -Raw) -eq 'old-artisan') 'junction failure rollback restores old artisan'
        Assert-True (Test-Path -LiteralPath $fx.StaleApp) 'junction failure rollback restores old app file'
        Assert-True (Test-Path -LiteralPath $fx.StalePackages) 'junction failure rollback restores old cache file'
        Assert-True (-not (Test-Path -LiteralPath $fx.NewApp)) 'junction failure rollback removes new app file'
        Assert-True (-not (Test-Path -LiteralPath $fx.PublicStorage)) 'junction failure leaves no public storage junction'
        Assert-ProtectedData $fx 'Junction rollback' -SkipJunction
    }

    Run-Test 'partial storage junction creation removes the new junction and rolls back application files' {
        $fx = New-InstallFixture 'resume-junction-partial'
        & cmd.exe /d /c rmdir "$($fx.PublicStorage)" 2>$null | Out-Null
        Assert-True (-not (Test-Path -LiteralPath $fx.PublicStorage)) 'test setup removed the existing storage junction'
        $target = Join-Path $fx.DataRoot 'Storage\app\public'
        $originalNewItem = $null
        if (Test-Path -Path Function:\New-Item) {
            $originalNewItem = (Get-Item -Path Function:\New-Item).ScriptBlock
        }
        try {
            $script:gravelSimulatePartialJunction = $true
            Set-Item -Path Function:\New-Item -Value {
                param([string]$ItemType, [string]$Path, [string]$Target, [switch]$Force, [System.Management.Automation.ActionPreference]$ErrorAction, $Value)
                if ($ItemType -ieq 'Junction' -and $script:gravelSimulatePartialJunction) {
                    $script:gravelSimulatePartialJunction = $false
                    & Microsoft.PowerShell.Management\New-Item -ItemType Junction -Path $Path -Target $Target -ErrorAction Stop | Out-Null
                    throw 'Simulated partial junction creation failure'
                }
                $params = @{}
                foreach ($key in $PSBoundParameters.Keys) { $params[$key] = $PSBoundParameters[$key] }
                & Microsoft.PowerShell.Management\New-Item @params
            }
            Assert-Throws {
                Install-GravelNetworkFiles -SourceRoot $fx.SourceRoot -InstallRoot $fx.InstallRoot -ValidatorPath $fx.ValidatorOk -Resume -StorageJunctionPath $fx.PublicStorage -StorageJunctionTarget $target
            } 'previous application files were restored' 'partial junction failure reports rollback'
            Assert-True (-not $script:gravelSimulatePartialJunction) 'simulated junction creation failure was triggered'
        } finally {
            if ($null -ne $originalNewItem) {
                Set-Item -Path Function:\New-Item -Value $originalNewItem
            } else {
                Remove-Item -Path Function:\New-Item -Force -ErrorAction SilentlyContinue
            }
            Remove-Variable -Name gravelSimulatePartialJunction -Scope Script -ErrorAction SilentlyContinue
        }
        $junctionItem = Get-Item -LiteralPath $fx.PublicStorage -Force -ErrorAction SilentlyContinue
        Assert-True ($null -eq $junctionItem) 'partial junction creation leaves no new storage junction'
        Assert-True ((Get-Content -LiteralPath (Join-Path $fx.InstallRoot 'artisan') -Raw) -eq 'old-artisan') 'partial junction rollback restores old artisan'
        Assert-True ((Get-Content -LiteralPath (Join-Path $fx.InstallRoot 'GRAVEL_VERSION') -Raw) -eq '0.0.9') 'partial junction rollback restores old version marker'
        Assert-True (Test-Path -LiteralPath $fx.StaleApp) 'partial junction rollback restores old app file'
        Assert-True (Test-Path -LiteralPath $fx.StalePackages) 'partial junction rollback restores old cache file'
        Assert-True (-not (Test-Path -LiteralPath $fx.NewApp)) 'partial junction rollback removes new app file'
        Assert-ProtectedData $fx 'Partial junction rollback' -SkipJunction
    }

    Run-Test 'storage junction handling preserves a valid junction and refuses unexpected paths' {
        $fx = New-InstallFixture 'resume-junction-valid'
        $target = Join-Path $fx.DataRoot 'Storage\app\public'
        Install-GravelNetworkFiles -SourceRoot $fx.SourceRoot -InstallRoot $fx.InstallRoot -ValidatorPath $fx.ValidatorOk -Resume -StorageJunctionPath $fx.PublicStorage -StorageJunctionTarget $target
        $link = Get-Item -LiteralPath $fx.PublicStorage -Force
        $targets = @($link.Target | ForEach-Object { [System.IO.Path]::GetFullPath([string]$_) })
        Assert-True ($link.LinkType -eq 'Junction' -and ($targets -contains [System.IO.Path]::GetFullPath($target))) 'existing valid storage junction is preserved'
        Assert-ProtectedData $fx 'Valid junction resume'

        $fx2 = New-InstallFixture 'resume-junction-unexpected'
        & cmd.exe /d /c rmdir "$($fx2.PublicStorage)" 2>$null | Out-Null
        Write-TextFile $fx2.PublicStorage 'unexpected-file'
        Assert-Throws {
            Install-GravelNetworkFiles -SourceRoot $fx2.SourceRoot -InstallRoot $fx2.InstallRoot -ValidatorPath $fx2.ValidatorOk -Resume -StorageJunctionPath $fx2.PublicStorage -StorageJunctionTarget (Join-Path $fx2.DataRoot 'Storage\app\public')
        } 'Refusing to replace an existing public storage path' 'unexpected storage path is refused'
        Assert-True ((Get-Content -LiteralPath $fx2.PublicStorage -Raw) -eq 'unexpected-file') 'unexpected storage path is not replaced'
        Assert-True ((Get-Content -LiteralPath (Join-Path $fx2.InstallRoot 'artisan') -Raw) -eq 'old-artisan') 'unexpected storage path refusal leaves application files unchanged'
    }

    Write-Host ''
    Write-Host "GRAVEL Network install resume tests: Passed=$($script:passed) Failed=$($script:failed)"
    if ($script:failed -gt 0) { exit 1 }
    Write-Host 'ALL PASSED'
    exit 0
} finally {
    foreach ($junction in $script:junctions) {
        $item = Get-Item -LiteralPath $junction -Force -ErrorAction SilentlyContinue
        if ($null -ne $item -and ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            try { [System.IO.Directory]::Delete($junction, $false) } catch { }
        }
    }
    Remove-Item -LiteralPath $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
}
