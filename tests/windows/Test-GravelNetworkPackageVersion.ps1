# Regression tests for GRAVEL Windows package version consistency.
# Uses temporary files only. It never touches a live installation or shop data.

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$winDir = Join-Path $repoRoot 'deployment\windows'
. (Join-Path $winDir 'GravelNetworkCommon.ps1')

$script:passed = 0
$script:failed = 0
$script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-package-version-' + [guid]::NewGuid().ToString('N'))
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

function New-VersionFixture {
    param(
        [string]$Name,
        [string]$VersionText = "0.1.0-alpha.4`n",
        [switch]$NoVersionFile
    )
    $dir = Join-Path $script:tmp $Name
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    if (-not $NoVersionFile) {
        [System.IO.File]::WriteAllText((Join-Path $dir 'GRAVEL_VERSION'), $VersionText, $utf8)
    }
    return $dir
}

function New-Manifest {
    param($Version)
    return [pscustomobject]@{ package_version = $Version }
}

try {
    $matching = New-VersionFixture 'matching'
    $matchingVersionPath = Join-Path $matching 'GRAVEL_VERSION'
    $version = Read-GravelVersionFile -Path $matchingVersionPath
    Assert-True ($version -eq '0.1.0-alpha.4') 'GRAVEL_VERSION reads a valid prerelease version'
    $result = Assert-GravelPackageVersion -VersionFilePath $matchingVersionPath -Manifest (New-Manifest '0.1.0-alpha.4')
    Assert-True ($result -eq '0.1.0-alpha.4') 'matching GRAVEL_VERSION and manifest package_version pass'

    Assert-Throws { Assert-GravelPackageVersion -VersionFilePath $matchingVersionPath -Manifest (New-Manifest '0.1.0-alpha.5') } 'does not match GRAVEL_VERSION' 'manifest version differing from GRAVEL_VERSION fails'
    Assert-Throws { Assert-GravelPackageVersion -VersionFilePath $matchingVersionPath -Manifest (New-Manifest '0.1.0-ALPHA.4') } 'does not match GRAVEL_VERSION' 'version comparison is exact and case-sensitive'

    $missing = New-VersionFixture 'missing-version' -NoVersionFile
    Assert-Throws { Assert-GravelPackageVersion -VersionFilePath (Join-Path $missing 'GRAVEL_VERSION') -Manifest (New-Manifest '0.1.0-alpha.4') } 'GRAVEL_VERSION file is missing' 'missing GRAVEL_VERSION file fails'

    $empty = New-VersionFixture 'empty-version' -VersionText "  `r`n"
    Assert-Throws { Assert-GravelPackageVersion -VersionFilePath (Join-Path $empty 'GRAVEL_VERSION') -Manifest (New-Manifest '0.1.0-alpha.4') } 'GRAVEL_VERSION file is empty' 'empty GRAVEL_VERSION file fails'

    $malformedIndex = 0
    foreach ($badVersion in @('0.1.0 alpha.4', 'v0.1.0', '0.1', '0.1.0-alpha.4 extra')) {
        $malformedIndex++
        $malformed = New-VersionFixture ("malformed-version-$malformedIndex") -VersionText $badVersion
        Assert-Throws { Assert-GravelPackageVersion -VersionFilePath (Join-Path $malformed 'GRAVEL_VERSION') -Manifest (New-Manifest '0.1.0-alpha.4') } 'GRAVEL_VERSION file is not a valid version' "malformed GRAVEL_VERSION '$badVersion' fails"
    }

    Assert-Throws { Assert-GravelPackageVersion -VersionFilePath $matchingVersionPath -Manifest $null } 'Package manifest is missing' 'missing manifest fails'
    Assert-Throws { Assert-GravelPackageVersion -VersionFilePath $matchingVersionPath -Manifest ([pscustomobject]@{}) } 'Package manifest is missing package_version' 'manifest without package_version fails'
    Assert-Throws { Assert-GravelPackageVersion -VersionFilePath $matchingVersionPath -Manifest (New-Manifest ' ') } 'package_version is empty' 'empty manifest package_version fails'
    Assert-Throws { Assert-GravelPackageVersion -VersionFilePath $matchingVersionPath -Manifest (New-Manifest $null) } 'package_version is empty' 'null manifest package_version fails'
    Assert-Throws { Assert-GravelPackageVersion -VersionFilePath $matchingVersionPath -Manifest (New-Manifest 'alpha.4') } 'package_version is not a valid version' 'malformed manifest package_version fails'
    Assert-Throws { Assert-GravelPackageVersion -VersionFilePath $matchingVersionPath -Manifest (New-Manifest '0.1.0-alpha.1') } 'does not match GRAVEL_VERSION' 'stale manifest package_version fails'
} finally {
    if (Test-Path -LiteralPath $script:tmp) {
        Remove-Item -LiteralPath $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "Package version tests: Passed=$($script:passed), Failed=$($script:failed)"
if ($script:failed -gt 0) {
    exit 1
}
Write-Host 'ALL PASSED'
exit 0
