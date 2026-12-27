[CmdletBinding()]
param(
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [ValidateRange(1, 65535)][int]$FastCgiPort = 9000,
    [string]$CaddyPath = ''
)

$ErrorActionPreference = 'Stop'
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$explicitAppRoot = $PSBoundParameters.ContainsKey('AppRoot')
$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$commonScript = Join-Path $PSScriptRoot 'GravelNetworkCommon.ps1'
if (Test-Path -LiteralPath $commonScript -PathType Leaf) {
    . $commonScript
}

$caddyPidFile = Join-Path $DataRoot 'caddy.pid'
$caddyIdentityFile = Join-Path $DataRoot 'caddy.identity.json'
$phpCgiPidFile = Join-Path $DataRoot 'php-cgi.pid'
$phpCgiIdentityFile = Join-Path $DataRoot 'php-cgi.identity.json'
$stopMarkerFile = Join-Path $DataRoot 'php-cgi-supervisor.stop'
$stopFailures = New-Object System.Collections.Generic.List[string]

if (Test-Path -LiteralPath $DataRoot -PathType Container) {
    try {
        Set-Content -LiteralPath $stopMarkerFile -Value ([string]$PID) -NoNewline -Encoding Ascii -ErrorAction Stop
    } catch {
        $stopFailures.Add("Could not write PHP FastCGI supervisor stop marker: $($_.Exception.Message)")
    }
}

if (-not (Get-Command Stop-GravelProcessFromIdentityFiles -ErrorAction SilentlyContinue)) {
    $stopFailures.Add("Missing GRAVEL network process helper: $commonScript")
} else {
    try {
        [void](Stop-GravelProcessFromIdentityFiles -PidFile $caddyPidFile -IdentityFile $caddyIdentityFile -ExpectedName 'caddy' -ExpectedPath $CaddyPath -Label 'Caddy' -TimeoutSeconds 10)
    } catch {
        $stopFailures.Add($_.Exception.Message)
    }
    if (Get-Command Stop-GravelPhpCgiSupervisor -ErrorAction SilentlyContinue) {
        try {
            $supervisorStopped = Stop-GravelPhpCgiSupervisor -DataRoot $DataRoot -KeepStopMarker
            if (-not $supervisorStopped) {
                $stopFailures.Add("Could not confirm PHP FastCGI supervisor termination for '$DataRoot'. The stop marker and supervisor files were kept.")
            }
        } catch {
            $stopFailures.Add($_.Exception.Message)
        }
    }
    try {
        $phpCgiExpectedPath = if ($explicitAppRoot) { Join-Path $AppRoot 'runtime\php\php-cgi.exe' } else { '' }
        [void](Stop-GravelProcessFromIdentityFiles -PidFile $phpCgiPidFile -IdentityFile $phpCgiIdentityFile -ExpectedName 'php-cgi' -ExpectedPath $phpCgiExpectedPath -Label 'PHP FastCGI' -TimeoutSeconds 10)
    } catch {
        $stopFailures.Add($_.Exception.Message)
    }
}

if (Get-Command Get-GravelOwnedWebStackProcesses -ErrorAction SilentlyContinue) {
    $trackedIds = @(Get-GravelTrackedWebStackProcessIds -DataRoot $DataRoot)
    $owned = Get-GravelOwnedWebStackProcesses -DataRoot $DataRoot -AppRoot $AppRoot -CaddyPath $CaddyPath
    if (-not $owned.Available) {
        $stopFailures.Add("Could not enumerate processes to confirm web-stack termination: $($owned.Error)")
    } else {
        foreach ($uncertain in @($owned.Uncertain)) {
            if ($trackedIds -contains $uncertain.ProcessId) { continue }
            $stopFailures.Add("Could not verify whether $($uncertain.Kind) PID $($uncertain.ProcessId) belongs to GRAVEL ($($uncertain.Reason)).")
        }
        foreach ($ownedProcess in @($owned.Processes)) {
            if ($trackedIds -contains $ownedProcess.ProcessId) { continue }
            $confirmed = Stop-GravelOwnedWebStackProcess -ProcessId $ownedProcess.ProcessId -Kind $ownedProcess.Kind -DataRoot $DataRoot -AppRoot $AppRoot -CaddyPath $CaddyPath
            if (-not $confirmed) {
                $stopFailures.Add("Could not confirm termination of untracked $($ownedProcess.Kind) PID $($ownedProcess.ProcessId).")
            }
        }
    }
}

if ($stopFailures.Count -gt 0) {
    throw ("Some GRAVEL network processes could not be stopped safely: " + ($stopFailures -join ' | ') + " The stop marker and process PID/identity files were kept for a safe retry.")
}

Remove-Item -LiteralPath $stopMarkerFile -Force -ErrorAction SilentlyContinue
