[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$AppRoot,
    [Parameter(Mandatory = $true)][string]$DataRoot,
    [ValidateRange(1, 65535)]
    [int]$FastCgiPort = 9000,
    [ValidateRange(1, 60)]
    [int]$PollSeconds = 1,
    [ValidateRange(2, 3600)]
    [int]$MaxRestartDelaySeconds = 60,
    [ValidateRange(1, 3600)]
    [int]$HealthyRuntimeSeconds = 60,
    [ValidateRange(1, 600)]
    [int]$StartupTimeoutSeconds = 30,
    [ValidateRange(1, 3600)]
    [int]$ListenerFailureSeconds = 10,
    [ValidateRange(1, 60)]
    [int]$GuardianRestartDelaySeconds = 2,
    [switch]$Guardian
)

# Supervises the GRAVEL Network php-cgi.exe process. Start-GravelNetwork.ps1
# starts this script in Guardian mode as a detached child of the existing
# GRAVEL-Network-Server startup flow. The guardian restarts the supervisor if
# it exits unexpectedly. The supervisor starts php-cgi.exe, writes php-cgi.pid,
# validates the php-cgi process identity and loopback FastCGI listener, and
# restarts php-cgi.exe with bounded backoff when it exits or becomes unhealthy.
# Stop-GravelNetwork.ps1 writes the stop marker so the supervision stack stops
# its child and exits cleanly.

$ErrorActionPreference = 'Stop'
$commonScript = Join-Path $PSScriptRoot 'GravelNetworkCommon.ps1'
if (-not (Test-Path -LiteralPath $commonScript -PathType Leaf)) {
    throw "Shared network deployment helper not found: $commonScript"
}
. $commonScript
Clear-GravelDbPasswordEnvironment

$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$phpCgiPath = Join-Path $AppRoot 'runtime\php\php-cgi.exe'
$networkConfigPath = Join-Path $DataRoot 'network.json'
$logsDir = Join-Path $DataRoot 'Logs'
$childPidFile = Join-Path $DataRoot 'php-cgi.pid'
$childIdentityFile = Join-Path $DataRoot 'php-cgi.identity.json'
$supervisorPidFile = Join-Path $DataRoot 'php-cgi-supervisor.pid'
$supervisorLockFile = Join-Path $DataRoot 'php-cgi-supervisor.lock'
$stopMarkerFile = Join-Path $DataRoot 'php-cgi-supervisor.stop'
$supervisorLog = Join-Path $logsDir 'php-cgi-supervisor.log'
$fcgiOut = Join-Path $logsDir 'php-cgi.out.log'
$fcgiErr = Join-Path $logsDir 'php-cgi.err.log'
$utf8 = [System.Text.UTF8Encoding]::new($false)
$script:unsafeRecoveryChild = $null
$script:unsafeRecoveryChildStartedUtc = [datetime]::MinValue

foreach ($required in @($phpCgiPath, $networkConfigPath)) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "GRAVEL network installation is incomplete: missing $required"
    }
}
if (-not (Test-Path -LiteralPath $logsDir)) {
    New-Item -ItemType Directory -Force -Path $logsDir | Out-Null
}

function Write-GravelSupervisorLog {
    param(
        [Parameter(Mandatory = $true)][string]$Level,
        [Parameter(Mandatory = $true)][string]$Message,
        [string]$Role = 'supervisor'
    )
    $line = '{0} [{1}] [{2} {3}] {4}' -f (Get-Date -Format o), $Level, $Role, $PID, $Message
    $bytes = $utf8.GetBytes($line + [Environment]::NewLine)
    for ($attempt = 0; $attempt -lt 10; $attempt++) {
        $stream = $null
        try {
            $stream = [System.IO.FileStream]::new($supervisorLog, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Dispose()
            break
        } catch {
            if ($null -ne $stream) { try { $stream.Dispose() } catch { } }
            if ($attempt -lt 9) { [System.Threading.Thread]::Sleep(25) }
        }
    }
    try { Write-Host $line } catch { }
}

function Remove-MatchingPidFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][int]$ExpectedPid
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    try {
        [int]$filePid = 0
        if ([int]::TryParse((Get-Content -LiteralPath $Path -Raw).Trim(), [ref]$filePid) -and $filePid -eq $ExpectedPid) {
            Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        }
    } catch { }
}

function Get-GravelBackoffDelay {
    param(
        [Parameter(Mandatory = $true)][int]$Attempt,
        [Parameter(Mandatory = $true)][int]$Maximum
    )
    $exponent = [Math]::Min(30, [Math]::Max(1, $Attempt))
    $computed = [int][Math]::Min([Math]::Pow(2, $exponent), $Maximum)
    return [Math]::Max(2, $computed)
}

function Wait-GravelStopAware {
    param([double]$Seconds)
    $deadline = [DateTime]::UtcNow.AddSeconds([Math]::Max(0, $Seconds))
    while ([DateTime]::UtcNow -lt $deadline) {
        if (Test-Path -LiteralPath $stopMarkerFile) { return $true }
        $remainingMs = [int][Math]::Max(1, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
        Start-Sleep -Milliseconds ([Math]::Min(250, $remainingMs))
    }
    return (Test-Path -LiteralPath $stopMarkerFile)
}

function Get-GravelExitCodeText {
    param([Parameter(Mandatory = $true)]$Process)
    $text = '(unknown)'
    try {
        if ($Process.HasExited) {
            $code = $Process.ExitCode
            if ($null -ne $code) { $text = [string]$code }
        }
    } catch { }
    return $text
}

function Set-GravelSupervisorStopMarkerIfNeeded {
    if (Test-Path -LiteralPath $stopMarkerFile) { return }
    try {
        [System.IO.File]::WriteAllText($stopMarkerFile, 'stop', $utf8)
    } catch {
        Write-GravelSupervisorLog 'WARNING' "Could not create stop marker '$stopMarkerFile': $($_.Exception.Message)"
    }
}

if ($Guardian) {
    $serviceIdentity = Resolve-GravelNetworkServiceAccount -DataRoot $DataRoot -Caller 'Watch-GravelPhpCgi.ps1 guardian' -RequireCurrentAccount
    $windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $guardianDelay = [Math]::Max(2, $GuardianRestartDelaySeconds)
    $guardianChild = $null
    $guardianChildStartedUtc = [datetime]::MinValue
    $guardianScriptPath = if (-not [string]::IsNullOrWhiteSpace($PSCommandPath)) { $PSCommandPath } else { Join-Path $PSScriptRoot 'Watch-GravelPhpCgi.ps1' }
    function Stop-GravelGuardianChildIfVerified {
        param($ChildProcess, [datetime]$StartedAtUtc)
        if ($null -eq $ChildProcess) { return }
        $stillRunning = Get-Process -Id $ChildProcess.Id -ErrorAction SilentlyContinue
        if (-not $stillRunning) { return }
        if ($stillRunning.ProcessName -ine 'powershell') {
            Write-GravelSupervisorLog 'WARNING' "Refusing to stop PID $($ChildProcess.Id) because it is not the verified PowerShell supervisor process." 'guardian'
            return
        }
        $startMatches = $false
        try {
            $actualStart = $stillRunning.StartTime.ToUniversalTime()
            $startMatches = ([Math]::Abs(($actualStart - $StartedAtUtc).TotalSeconds) -le 2)
        } catch { }
        $actualPath = Get-GravelProcessExecutablePath -ProcessId $ChildProcess.Id
        $pathMatches = $false
        if ($actualPath) {
            try { $pathMatches = ([System.IO.Path]::GetFullPath($actualPath) -ieq [System.IO.Path]::GetFullPath($windowsPowerShell)) } catch { $pathMatches = $false }
        }
        $commandLine = Get-GravelProcessCommandLine -ProcessId $ChildProcess.Id
        $commandMatches = Test-GravelSupervisorCommandLine -CommandLine $commandLine -DataRoot $DataRoot -ScriptPath $guardianScriptPath
        if (-not $startMatches -or -not $pathMatches -or -not $commandMatches) {
            Write-GravelSupervisorLog 'WARNING' "Refusing to stop PID $($ChildProcess.Id) because its executable path, start time, or command line does not match the launched supervisor." 'guardian'
            return
        }
        try { Stop-Process -Id $ChildProcess.Id -Force -ErrorAction Stop } catch {
            Write-GravelSupervisorLog 'WARNING' "Could not stop supervisor PID $($ChildProcess.Id): $($_.Exception.Message)" 'guardian'
        }
    }
    try {
        Write-GravelSupervisorLog 'INFO' "Crash guardian started for '$phpCgiPath' on 127.0.0.1:$FastCgiPort." 'guardian'
        while ($true) {
            if (Test-Path -LiteralPath $stopMarkerFile) {
                Write-GravelSupervisorLog 'INFO' 'Stop requested by stop marker.' 'guardian'
                break
            }
            $childArgs = @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"",
                '-AppRoot', "`"$AppRoot`"", '-DataRoot', "`"$DataRoot`"", '-FastCgiPort', $FastCgiPort,
                '-PollSeconds', $PollSeconds, '-MaxRestartDelaySeconds', $MaxRestartDelaySeconds,
                '-HealthyRuntimeSeconds', $HealthyRuntimeSeconds, '-StartupTimeoutSeconds', $StartupTimeoutSeconds,
                '-ListenerFailureSeconds', $ListenerFailureSeconds
            )
            $guardianChild = Start-Process -FilePath $windowsPowerShell -ArgumentList $childArgs -WorkingDirectory $AppRoot -PassThru -WindowStyle Hidden
            try { [void]$guardianChild.Handle } catch { }
            $guardianChildStartedUtc = [DateTime]::UtcNow
            try { $guardianChildStartedUtc = $guardianChild.StartTime.ToUniversalTime() } catch { }
            Write-GravelSupervisorLog 'INFO' "Started supervisor process PID $($guardianChild.Id)." 'guardian'
            $stopRequested = $false
            while ($true) {
                if (Test-Path -LiteralPath $stopMarkerFile) {
                    $stopRequested = $true
                    Write-GravelSupervisorLog 'INFO' 'Stop requested by stop marker.' 'guardian'
                    break
                }
                if ($null -eq (Get-Process -Id $guardianChild.Id -ErrorAction SilentlyContinue)) { break }
                Start-Sleep -Milliseconds 250
            }
            if ($stopRequested) {
                try { [void]$guardianChild.WaitForExit(15000) } catch { }
                Stop-GravelGuardianChildIfVerified -ChildProcess $guardianChild -StartedAtUtc $guardianChildStartedUtc
                break
            }
            $guardianExitCode = $null
            try {
                [void]$guardianChild.WaitForExit(1000)
                if ($guardianChild.HasExited) {
                    $code = $guardianChild.ExitCode
                    if ($null -ne $code) { $guardianExitCode = [int]$code }
                }
            } catch { }
            $childRuntimeSeconds = 0
            try { $childRuntimeSeconds = [int][Math]::Max(0, ([DateTime]::UtcNow - $guardianChildStartedUtc).TotalSeconds) } catch { }
            if ($guardianExitCode -eq 0) {
                Write-GravelSupervisorLog 'INFO' "Supervisor process PID $($guardianChild.Id) exited normally. Guardian stopping." 'guardian'
                break
            }
            if ($childRuntimeSeconds -ge $HealthyRuntimeSeconds) {
                $guardianDelay = [Math]::Max(2, $GuardianRestartDelaySeconds)
            }
            $exitText = if ($null -eq $guardianExitCode) { '(unknown)' } else { [string]$guardianExitCode }
            Write-GravelSupervisorLog 'WARNING' "Supervisor process PID $($guardianChild.Id) exited unexpectedly (exit code $exitText, uptime ${childRuntimeSeconds}s). Restarting in $guardianDelay second(s)." 'guardian'
            if (Wait-GravelStopAware -Seconds $guardianDelay) {
                Write-GravelSupervisorLog 'INFO' 'Stop requested by stop marker.' 'guardian'
                break
            }
            $guardianDelay = [Math]::Min($guardianDelay * 2, $MaxRestartDelaySeconds)
        }
    } catch {
        Write-GravelSupervisorLog 'ERROR' "Crash guardian failed: $($_.Exception.Message)" 'guardian'
        Stop-GravelGuardianChildIfVerified -ChildProcess $guardianChild -StartedAtUtc $guardianChildStartedUtc
        Write-Error "GRAVEL PHP FastCGI crash guardian failed: $($_.Exception.Message)"
        exit 1
    } finally {
        Clear-GravelDbPasswordEnvironment
        Write-GravelSupervisorLog 'INFO' 'Crash guardian stopped.' 'guardian'
    }
    exit 0
}

# Single-instance guard: keep an exclusive lock for the lifetime of this process.
# The operating system releases the lock when the process exits, so a stale lock
# file can never block a new supervisor.
$lockStream = $null
$lockOwned = $false
try {
    $serviceIdentity = Resolve-GravelNetworkServiceAccount -DataRoot $DataRoot -Caller 'Watch-GravelPhpCgi.ps1' -RequireCurrentAccount
    try {
        $lockStream = [System.IO.File]::Open($supervisorLockFile, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    } catch [System.IO.IOException] {
        Write-Host 'A GRAVEL PHP FastCGI supervisor is already running for this data folder. No second supervisor was started.'
        exit 0
    }
    $lockOwned = $true

    Set-Content -LiteralPath $supervisorPidFile -Value $PID -NoNewline -Encoding Ascii

    $network = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
    if ($network.database_name -notmatch '^[A-Za-z0-9_.-]+$' -or $network.database_user -notmatch '^[A-Za-z0-9_.-]+$') {
        throw 'The central PostgreSQL connection settings contain unsupported characters.'
    }
    $databaseHost = Assert-GravelSupportedPostgresHost -Value ([string]$network.database_host) -Label 'PostgreSQL host'
    $databasePort = 0
    if (-not [int]::TryParse([string]$network.database_port, [ref]$databasePort) -or $databasePort -lt 1 -or $databasePort -gt 65535) {
        throw 'network.json database_port must be a valid TCP port.'
    }
    $urlValue = [string]$network.public_url
    if ([string]::IsNullOrWhiteSpace($urlValue)) { $urlValue = [string]$network.lan_url }
    $parsedUri = $null
    if (-not [Uri]::TryCreate($urlValue.Trim(), [UriKind]::Absolute, [ref]$parsedUri) -or $parsedUri.Scheme -ne 'https') {
        throw 'network.json must contain an https:// lan_url or public_url for php-cgi supervision.'
    }
    $secretFile = [string]$network.password_file
    if ([string]::IsNullOrWhiteSpace($secretFile) -or -not (Test-Path -LiteralPath $secretFile)) {
        throw "Encrypted PostgreSQL credential not found: $secretFile"
    }
    $securePassword = Import-Clixml -LiteralPath $secretFile
    if ($securePassword -isnot [System.Security.SecureString] -or $securePassword.Length -lt 1) {
        throw "Encrypted PostgreSQL credential '$secretFile' is not a valid non-empty DPAPI SecureString. Re-run the GRAVEL setup under the service account."
    }
    $script:securePassword = $securePassword

    $env:GRAVEL_DATA_PATH = $DataRoot
    $env:GRAVEL_OFFLINE = 'false'
    $env:GRAVEL_EDITION = 'network'
    $env:APP_ENV = 'production'
    $env:APP_DEBUG = 'false'
    $env:DB_CONNECTION = 'pgsql'
    $env:DB_HOST = $databaseHost
    $env:DB_PORT = [string]$network.database_port
    $env:DB_DATABASE = [string]$network.database_name
    $env:DB_USERNAME = [string]$network.database_user
    $env:APP_URL = $parsedUri.GetLeftPart([UriPartial]::Authority)
    $env:SESSION_SECURE_COOKIE = 'true'
    $env:TRUSTED_PROXIES = '127.0.0.1'
    # Large supported request limit. The supervisor also restarts php-cgi if it
    # ever exits, so request-count exhaustion cannot leave GRAVEL on HTTP 502.
    $env:PHP_FCGI_MAX_REQUESTS = '50000'

    function Save-GravelPhpCgiTracking {
        param(
            [Parameter(Mandatory = $true)]$Process,
            [datetime]$StartedAtUtc = [datetime]::MinValue
        )
        $resolvedStart = $StartedAtUtc
        if ($resolvedStart -eq [datetime]::MinValue) {
            try { $resolvedStart = $Process.StartTime.ToUniversalTime() } catch { }
        }
        try {
            Write-GravelPidFile -Path $childPidFile -ProcessId $Process.Id
            Write-GravelProcessIdentityFile -Path $childIdentityFile -ProcessId $Process.Id -ExpectedPath $phpCgiPath -OwnerSid $serviceIdentity.Sid -StartedAtUtc $resolvedStart
        } catch {
            $alreadyExited = $false
            try { $alreadyExited = $Process.HasExited } catch { }
            if ($alreadyExited) {
                $partialCleaned = Remove-GravelPhpCgiTrackingFilesIfStopped -PidFile $childPidFile -IdentityFile $childIdentityFile -ProcessId $Process.Id -ExpectedPath $phpCgiPath -StartedAtUtc $resolvedStart -ExpectedOwnerSid $serviceIdentity.Sid
                if ($partialCleaned) {
                    Write-GravelSupervisorLog 'WARNING' "php-cgi PID $($Process.Id) exited before its tracking files were written. Removed partial tracking and checking its exit code."
                    return
                }
            }
            $trackingStopped = $false
            try {
                $trackingStopped = Stop-GravelManagedChild -ProcessObject $Process -StartedAtUtc $resolvedStart -Reason "Stopped php-cgi PID $($Process.Id) after tracking file write failure."
            } catch {
                $trackingStopped = $false
            }
            if ($trackingStopped) {
                [void](Remove-GravelPhpCgiTrackingFilesIfStopped -PidFile $childPidFile -IdentityFile $childIdentityFile -ProcessId $Process.Id -ExpectedPath $phpCgiPath -StartedAtUtc $resolvedStart -ExpectedOwnerSid $serviceIdentity.Sid)
            } else {
                $script:unsafeRecoveryChild = $Process
                $script:unsafeRecoveryChildStartedUtc = $resolvedStart
                Write-GravelSupervisorLog 'ERROR' "Could not confirm termination of php-cgi PID $($Process.Id) after tracking file write failure. The PID file and identity record were kept; replacement php-cgi starts are blocked."
            }
            throw
        }
    }

    function Start-PhpCgiChild {
        $process = $null
        $startedUtc = [datetime]::MinValue
        try {
            Set-GravelDbPasswordEnvironment -SecurePassword $script:securePassword
            $process = Start-Process -FilePath $phpCgiPath `
                -ArgumentList @('-b', "127.0.0.1:$FastCgiPort") `
                -WorkingDirectory $AppRoot -PassThru -WindowStyle Hidden `
                -RedirectStandardOutput $fcgiOut -RedirectStandardError $fcgiErr
            # Capture start time and cache the handle immediately so a short-lived
            # child still gets an identity record and a real exit code.
            try { $startedUtc = $process.StartTime.ToUniversalTime() } catch { }
            try { [void]$process.Handle } catch { }
        } finally {
            Clear-GravelDbPasswordEnvironment
        }
        if ($startedUtc -eq [datetime]::MinValue) {
            try { $startedUtc = $process.StartTime.ToUniversalTime() } catch { }
        }
        Save-GravelPhpCgiTracking -Process $process -StartedAtUtc $startedUtc
        return $process
    }

    function Stop-GravelManagedChild {
        param(
            [Parameter(Mandatory = $false)]$ProcessObject,
            [datetime]$StartedAtUtc = [datetime]::MinValue,
            [string]$Reason = ''
        )
        if ($null -eq $ProcessObject) { return $true }
        $identity = Get-GravelPhpCgiProcessIdentity -ProcessId $ProcessObject.Id -ExpectedPath $phpCgiPath -ExpectedStartedAtUtc $StartedAtUtc -ExpectedOwnerSid $serviceIdentity.Sid
        if ($identity.ConfirmedGone) {
            if ($identity.Exists) {
                Write-GravelSupervisorLog 'INFO' "Tracked php-cgi PID $($ProcessObject.Id) is positively no longer the managed process ($($identity.Reason))."
            }
            return $true
        }
        if (-not $identity.Valid) {
            Write-GravelSupervisorLog 'WARNING' "Could not stop php-cgi PID $($ProcessObject.Id) because its process identity could not be verified ($($identity.Reason)). The PID file and identity record were kept."
            return $false
        }
        try {
            Stop-Process -Id $ProcessObject.Id -Force -ErrorAction Stop
            $deadline = [DateTime]::UtcNow.AddSeconds(5)
            while ([DateTime]::UtcNow -lt $deadline) {
                $check = Get-GravelPhpCgiProcessIdentity -ProcessId $ProcessObject.Id -ExpectedPath $phpCgiPath -ExpectedStartedAtUtc $StartedAtUtc -ExpectedOwnerSid $serviceIdentity.Sid
                if ($check.ConfirmedGone) {
                    if ($Reason) { Write-GravelSupervisorLog 'INFO' $Reason }
                    return $true
                }
                Start-Sleep -Milliseconds 100
            }
            Write-GravelSupervisorLog 'WARNING' "Could not confirm termination of php-cgi PID $($ProcessObject.Id). The PID file and identity record were kept."
            return $false
        } catch {
            Write-GravelSupervisorLog 'WARNING' "Could not stop php-cgi PID $($ProcessObject.Id): $($_.Exception.Message). The PID file and identity record were kept."
            return $false
        }
    }

    $child = $null
    $childStartedUtc = [datetime]::MinValue
    $healthySinceUtc = $null
    $listenerFailureSinceUtc = $null
    $childListenerLogged = $false
    $consecutiveFailures = 0
    $portConflictFailures = 0
    $fatalError = $null
    $terminationFailed = $false
    $unresolvedChildPreserved = $false

    Write-GravelSupervisorLog 'INFO' "Supervisor started for '$phpCgiPath' on 127.0.0.1:$FastCgiPort (PHP_FCGI_MAX_REQUESTS=$($env:PHP_FCGI_MAX_REQUESTS), account=$($serviceIdentity.Name))."

    try {
        while ($true) {
            if (Test-Path -LiteralPath $stopMarkerFile) {
                Write-GravelSupervisorLog 'INFO' 'Stop requested by stop marker.'
                break
            }

            if ($null -eq $child) {
                $expectedBindPattern = '(?i)(?:^|\s)-b\s+[''"]?127\.0\.0\.1:' + $FastCgiPort + '[''"]?(?:\s|$)'

                # Never overwrite preserved tracking files. A live tracked child
                # that is not listening is adopted so the health check can restart it.
                $trackedChild = Get-GravelTrackedPhpCgiState -PidFile $childPidFile -IdentityFile $childIdentityFile -ExpectedPath $phpCgiPath -ExpectedOwnerSid $serviceIdentity.Sid
                if ($trackedChild.State -eq 'Unresolved') {
                    $unresolvedChildPreserved = $true
                    Write-GravelSupervisorLog 'WARNING' "Existing PHP-CGI tracking files could not be verified ($($trackedChild.Reason)). Not starting a replacement php-cgi; retrying after the poll interval."
                    [void](Wait-GravelStopAware -Seconds $PollSeconds)
                    continue
                }
                if ($trackedChild.State -eq 'Gone') {
                    $staleCleaned = Remove-GravelPhpCgiTrackingFilesIfStopped -PidFile $childPidFile -IdentityFile $childIdentityFile -ProcessId $trackedChild.ProcessId -ExpectedPath $phpCgiPath -StartedAtUtc $trackedChild.StartedAtUtc -ExpectedOwnerSid $serviceIdentity.Sid
                    if (-not $staleCleaned) {
                        $unresolvedChildPreserved = $true
                        Write-GravelSupervisorLog 'WARNING' "Existing PHP-CGI tracking files could not be cleaned after the process exited ($($trackedChild.Reason)). Not starting a replacement php-cgi."
                        [void](Wait-GravelStopAware -Seconds $PollSeconds)
                        continue
                    }
                    Write-GravelSupervisorLog 'INFO' "Removed stale php-cgi tracking files for exited PID $($trackedChild.ProcessId)."
                }
                if ($trackedChild.State -eq 'Live') {
                    $child = $trackedChild.Process
                    $childStartedUtc = $trackedChild.StartedAtUtc
                    $healthySinceUtc = [DateTime]::UtcNow
                    $listenerFailureSinceUtc = [DateTime]::UtcNow
                    $childListenerLogged = $false
                    $portConflictFailures = 0
                    $unresolvedChildPreserved = $false
                    $trackedListener = Get-GravelListenerReadiness -Port $FastCgiPort -ExpectedProcessId $child.Id
                    if ($trackedListener.Ready) {
                        $childListenerLogged = $true
                        Write-GravelSupervisorLog 'INFO' "Adopted existing php-cgi PID $($child.Id) listening on 127.0.0.1:$FastCgiPort."
                    } else {
                        Write-GravelSupervisorLog 'INFO' "Adopted existing php-cgi PID $($child.Id); FastCGI listener on 127.0.0.1:$FastCgiPort is not ready yet."
                    }
                } else {
                    # Scan for an untracked php-cgi from this application before launching.
                    $ownedInventory = Get-GravelOwnedWebStackProcesses -DataRoot $DataRoot -AppRoot $AppRoot
                    if (-not $ownedInventory.Available) {
                        $unresolvedChildPreserved = $true
                        Write-GravelSupervisorLog 'WARNING' "Could not enumerate processes to check for an existing php-cgi ($($ownedInventory.Error)). Not starting a replacement php-cgi."
                        [void](Wait-GravelStopAware -Seconds $PollSeconds)
                        continue
                    }
                    $adoptedUntracked = $null
                    $blockedReason = ''
                    $listenerCount = @(Get-GravelTcpListenerEntries -Port $FastCgiPort).Count
                    foreach ($uncertain in @($ownedInventory.Uncertain | Where-Object { $_.Kind -eq 'php-cgi' })) {
                        $blockedReason = "PID $($uncertain.ProcessId): $($uncertain.Reason)"
                        break
                    }
                    if (-not $blockedReason) {
                        foreach ($candidate in @($ownedInventory.Processes | Where-Object { $_.Kind -eq 'php-cgi' })) {
                            $candidateIdentity = Get-GravelPhpCgiProcessIdentity -ProcessId $candidate.ProcessId -ExpectedPath $phpCgiPath -ExpectedOwnerSid $serviceIdentity.Sid -ExpectedCommandLinePattern $expectedBindPattern
                            if ($candidateIdentity.Valid) { $adoptedUntracked = $candidateIdentity; break }
                            if ($listenerCount -gt 0 -and $candidateIdentity.Reason -eq 'command line mismatch') { continue }
                            $blockedReason = "PID $($candidate.ProcessId): $($candidateIdentity.Reason)"
                            break
                        }
                    }
                    if ($blockedReason) {
                        $unresolvedChildPreserved = $true
                        Write-GravelSupervisorLog 'WARNING' "Existing php-cgi from this installation could not be verified ($blockedReason). Not starting a replacement php-cgi; retrying after the poll interval."
                        [void](Wait-GravelStopAware -Seconds $PollSeconds)
                        continue
                    }
                    if ($null -ne $adoptedUntracked) {
                        $child = $adoptedUntracked.Process
                        $childStartedUtc = $adoptedUntracked.StartedAtUtc
                        $healthySinceUtc = [DateTime]::UtcNow
                        $listenerFailureSinceUtc = [DateTime]::UtcNow
                        $childListenerLogged = $false
                        $portConflictFailures = 0
                        $unresolvedChildPreserved = $false
                        Save-GravelPhpCgiTracking -Process $child -StartedAtUtc $childStartedUtc
                        $adoptedListener = Get-GravelListenerReadiness -Port $FastCgiPort -ExpectedProcessId $child.Id
                        if ($adoptedListener.Ready) {
                            $childListenerLogged = $true
                            Write-GravelSupervisorLog 'INFO' "Adopted existing php-cgi PID $($child.Id) listening on 127.0.0.1:$FastCgiPort."
                        } else {
                            Write-GravelSupervisorLog 'INFO' "Adopted existing php-cgi PID $($child.Id); FastCGI listener on 127.0.0.1:$FastCgiPort is not ready yet."
                        }
                    }
                }

                if ($null -eq $child) {
                    # Adopt an existing loopback php-cgi listener left by an older
                    # supervisor run instead of starting a second process on port 9000.
                    $listeners = @(Get-GravelTcpListenerEntries -Port $FastCgiPort)
                    if ($listeners.Count -gt 0) {
                        $loopbackOnly = $true
                        $adoptPid = 0
                        $summary = @()
                        foreach ($listener in $listeners) {
                            $address = ConvertTo-GravelCanonicalListenerAddress ([string]$listener.Address)
                            $summary += "$address`:$FastCgiPort (PID $($listener.OwningProcess))"
                            if ($address -ne '127.0.0.1') { $loopbackOnly = $false }
                            if ($adoptPid -eq 0) { $adoptPid = [int]$listener.OwningProcess } elseif ($adoptPid -ne [int]$listener.OwningProcess) { $loopbackOnly = $false }
                        }
                        $adoptIdentity = $null
                        if ($loopbackOnly -and $adoptPid -gt 0) {
                            $adoptIdentity = Get-GravelPhpCgiProcessIdentity -ProcessId $adoptPid -ExpectedPath $phpCgiPath -ExpectedOwnerSid $serviceIdentity.Sid -ExpectedCommandLinePattern $expectedBindPattern
                        }
                        if ($loopbackOnly -and $adoptIdentity -and $adoptIdentity.Valid) {
                            $child = $adoptIdentity.Process
                            $childStartedUtc = $adoptIdentity.StartedAtUtc
                            $healthySinceUtc = [DateTime]::UtcNow
                            $listenerFailureSinceUtc = $null
                            $childListenerLogged = $true
                            $portConflictFailures = 0
                            $unresolvedChildPreserved = $false
                            Save-GravelPhpCgiTracking -Process $child -StartedAtUtc $childStartedUtc
                            Write-GravelSupervisorLog 'INFO' "Adopted existing php-cgi PID $($child.Id) listening on 127.0.0.1:$FastCgiPort."
                        } else {
                            $portConflictFailures++
                            $delay = Get-GravelBackoffDelay -Attempt $portConflictFailures -Maximum $MaxRestartDelaySeconds
                            $identityText = if ($adoptIdentity -and -not $adoptIdentity.Valid) { " ($($adoptIdentity.Reason))" } else { '' }
                            Write-GravelSupervisorLog 'WARNING' "Port $FastCgiPort is already in use ($($summary -join ', ')) by a process that is not the expected loopback php-cgi$identityText. Not starting a second php-cgi instance; retrying in $delay second(s) (port conflicts: $portConflictFailures, maximum delay: ${MaxRestartDelaySeconds}s)."
                            [void](Wait-GravelStopAware -Seconds $delay)
                            continue
                        }
                    } else {
                        try {
                            $child = Start-PhpCgiChild
                        } catch {
                            if ($null -ne $script:unsafeRecoveryChild) {
                                $child = $script:unsafeRecoveryChild
                                $childStartedUtc = $script:unsafeRecoveryChildStartedUtc
                                $script:unsafeRecoveryChild = $null
                                $script:unsafeRecoveryChildStartedUtc = [datetime]::MinValue
                                throw
                            }
                            $consecutiveFailures++
                            $delay = Get-GravelBackoffDelay -Attempt $consecutiveFailures -Maximum $MaxRestartDelaySeconds
                            Write-GravelSupervisorLog 'ERROR' "Could not start php-cgi.exe: $($_.Exception.Message). Retrying in $delay second(s) (consecutive start failures: $consecutiveFailures, maximum delay: ${MaxRestartDelaySeconds}s)."
                            [void](Wait-GravelStopAware -Seconds $delay)
                            continue
                        }
                        $childStartedUtc = [DateTime]::UtcNow
                        try { $childStartedUtc = $child.StartTime.ToUniversalTime() } catch { }
                        $healthySinceUtc = $null
                        $listenerFailureSinceUtc = [DateTime]::UtcNow
                        $childListenerLogged = $false
                        $portConflictFailures = 0
                        $unresolvedChildPreserved = $false
                        Write-GravelSupervisorLog 'INFO' "Started php-cgi PID $($child.Id). Waiting for listener on 127.0.0.1:$FastCgiPort."
                    }
                }
            }

            if ($null -ne $child) {
                $identity = Get-GravelPhpCgiProcessIdentity -ProcessId $child.Id -ExpectedPath $phpCgiPath -ExpectedStartedAtUtc $childStartedUtc -ExpectedOwnerSid $serviceIdentity.Sid
                if ($identity.Valid) {
                    $listenerState = Get-GravelListenerReadiness -Port $FastCgiPort -ExpectedProcessId $child.Id
                    if ($listenerState.Ready) {
                        $listenerFailureSinceUtc = $null
                        if ($null -eq $healthySinceUtc) {
                            $healthySinceUtc = [DateTime]::UtcNow
                            if (-not $childListenerLogged) {
                                $childListenerLogged = $true
                                Write-GravelSupervisorLog 'INFO' "php-cgi PID $($child.Id) is listening on 127.0.0.1:$FastCgiPort."
                            }
                        }
                        if ($consecutiveFailures -gt 0) {
                            $runningSeconds = 0
                            try { $runningSeconds = [int][Math]::Max(0, ([DateTime]::UtcNow - $healthySinceUtc).TotalSeconds) } catch { }
                            if ($runningSeconds -ge $HealthyRuntimeSeconds) {
                                $consecutiveFailures = 0
                                Write-GravelSupervisorLog 'INFO' "php-cgi PID $($child.Id) stayed healthy for ${runningSeconds}s; restart backoff reset."
                            }
                        }
                    } else {
                        if ($null -eq $listenerFailureSinceUtc) { $listenerFailureSinceUtc = [DateTime]::UtcNow }
                        $unhealthySeconds = 0
                        try { $unhealthySeconds = [int][Math]::Max(0, ([DateTime]::UtcNow - $listenerFailureSinceUtc).TotalSeconds) } catch { }
                        $threshold = if ($childListenerLogged) { $ListenerFailureSeconds } else { $StartupTimeoutSeconds }
                        if ($unhealthySeconds -ge $threshold) {
                            Write-GravelSupervisorLog 'WARNING' "php-cgi PID $($child.Id) is running but its FastCGI listener on 127.0.0.1:$FastCgiPort is not ready ($($listenerState.Reason)). Restarting unhealthy php-cgi."
                            $unhealthyStopped = $false
                            try {
                                $unhealthyStopped = Stop-GravelManagedChild -ProcessObject $child -StartedAtUtc $childStartedUtc -Reason "Stopped unhealthy php-cgi PID $($child.Id)."
                            } catch {
                                $unhealthyStopped = $false
                            }
                            if (-not $unhealthyStopped) {
                                Write-GravelSupervisorLog 'ERROR' "Could not stop unhealthy php-cgi PID $($child.Id). Kept its PID file and identity record; retrying after the listener failure interval."
                                $listenerFailureSinceUtc = [DateTime]::UtcNow
                                [void](Wait-GravelStopAware -Seconds $PollSeconds)
                                continue
                            }
                            $cleaned = Remove-GravelPhpCgiTrackingFilesIfStopped -PidFile $childPidFile -IdentityFile $childIdentityFile -ProcessId $child.Id -ExpectedPath $phpCgiPath -StartedAtUtc $childStartedUtc -ExpectedOwnerSid $serviceIdentity.Sid
                            if (-not $cleaned) {
                                Write-GravelSupervisorLog 'ERROR' "Could not confirm termination of unhealthy php-cgi PID $($child.Id). Kept its PID file and identity record; retrying after the listener failure interval."
                                $listenerFailureSinceUtc = [DateTime]::UtcNow
                                [void](Wait-GravelStopAware -Seconds $PollSeconds)
                                continue
                            }
                            $consecutiveFailures++
                            $delay = Get-GravelBackoffDelay -Attempt $consecutiveFailures -Maximum $MaxRestartDelaySeconds
                            $child = $null
                            $childStartedUtc = [datetime]::MinValue
                            $healthySinceUtc = $null
                            $listenerFailureSinceUtc = $null
                            $childListenerLogged = $false
                            Write-GravelSupervisorLog 'INFO' "Scheduling php-cgi restart in $delay second(s) (consecutive quick exits: $consecutiveFailures, maximum delay: ${MaxRestartDelaySeconds}s)."
                            [void](Wait-GravelStopAware -Seconds $delay)
                            continue
                        }
                    }
                    [void](Wait-GravelStopAware -Seconds $PollSeconds)
                    continue
                }

                if (-not $identity.ConfirmedGone) {
                    Write-GravelSupervisorLog 'WARNING' "Could not verify php-cgi PID $($child.Id) identity ($($identity.Reason)). Keeping the current child and its tracking files; no replacement php-cgi will be started. Retrying after the poll interval."
                    [void](Wait-GravelStopAware -Seconds $PollSeconds)
                    continue
                }

                $uptimeSeconds = 0
                try { $uptimeSeconds = [int][Math]::Max(0, ([DateTime]::UtcNow - $childStartedUtc).TotalSeconds) } catch { }
                $exitCodeText = Get-GravelExitCodeText -Process $child
                Write-GravelSupervisorLog 'WARNING' "php-cgi PID $($child.Id) exited unexpectedly (exit code $exitCodeText, uptime ${uptimeSeconds}s)."
                [void](Remove-GravelPhpCgiTrackingFilesIfStopped -PidFile $childPidFile -IdentityFile $childIdentityFile -ProcessId $child.Id -ExpectedPath $phpCgiPath -StartedAtUtc $childStartedUtc -ExpectedOwnerSid $serviceIdentity.Sid)

                $healthySeconds = 0
                if ($null -ne $healthySinceUtc) {
                    try { $healthySeconds = [int][Math]::Max(0, ([DateTime]::UtcNow - $healthySinceUtc).TotalSeconds) } catch { }
                }
                if ($null -ne $healthySinceUtc -and $healthySeconds -ge $HealthyRuntimeSeconds) {
                    $consecutiveFailures = 0
                    $delay = 2
                } else {
                    $consecutiveFailures++
                    $delay = Get-GravelBackoffDelay -Attempt $consecutiveFailures -Maximum $MaxRestartDelaySeconds
                }
                $child = $null
                $childStartedUtc = [datetime]::MinValue
                $healthySinceUtc = $null
                $listenerFailureSinceUtc = $null
                $childListenerLogged = $false
                Write-GravelSupervisorLog 'INFO' "Scheduling php-cgi restart in $delay second(s) (consecutive quick exits: $consecutiveFailures, maximum delay: ${MaxRestartDelaySeconds}s)."
                [void](Wait-GravelStopAware -Seconds $delay)
            }
        }
    } catch {
        $fatalError = $_
        Write-GravelSupervisorLog 'ERROR' "Supervisor failed: $($_.Exception.Message)"
        if ($null -ne $child) {
            $fatalStopped = $false
            try {
                $fatalStopped = Stop-GravelManagedChild -ProcessObject $child -StartedAtUtc $childStartedUtc -Reason "Stopped php-cgi PID $($child.Id) after supervisor failure."
            } catch {
                $fatalStopped = $false
            }
            if (-not $fatalStopped) {
                $terminationFailed = $true
                Set-GravelSupervisorStopMarkerIfNeeded
                Write-GravelSupervisorLog 'ERROR' "Could not confirm termination of php-cgi PID $($child.Id) after supervisor failure. Kept its PID file, identity record, and stop marker."
            } else {
                $cleaned = Remove-GravelPhpCgiTrackingFilesIfStopped -PidFile $childPidFile -IdentityFile $childIdentityFile -ProcessId $child.Id -ExpectedPath $phpCgiPath -StartedAtUtc $childStartedUtc -ExpectedOwnerSid $serviceIdentity.Sid
                if (-not $cleaned) {
                    $terminationFailed = $true
                    Set-GravelSupervisorStopMarkerIfNeeded
                    Write-GravelSupervisorLog 'ERROR' "Could not confirm termination of php-cgi PID $($child.Id) after supervisor failure. Kept its PID file, identity record, and stop marker."
                }
            }
        }
    } finally {
        # On a clean stop, stop the child before removing PID files.
        if ($null -eq $child -and $unresolvedChildPreserved) {
            $terminationFailed = $true
            Set-GravelSupervisorStopMarkerIfNeeded
            Write-GravelSupervisorLog 'ERROR' "Existing PHP-CGI state could not be verified at shutdown. Kept any tracking files and the stop marker for safe recovery."
        }
        if ($null -eq $fatalError -and $null -ne $child) {
            $cleanStopped = $false
            try {
                $cleanStopped = Stop-GravelManagedChild -ProcessObject $child -StartedAtUtc $childStartedUtc -Reason "Stopped php-cgi PID $($child.Id)."
            } catch {
                $cleanStopped = $false
            }
            if (-not $cleanStopped) {
                $terminationFailed = $true
                Set-GravelSupervisorStopMarkerIfNeeded
                Write-GravelSupervisorLog 'ERROR' "Could not confirm termination of php-cgi PID $($child.Id). Kept its PID file, identity record, and stop marker."
            } else {
                $cleaned = Remove-GravelPhpCgiTrackingFilesIfStopped -PidFile $childPidFile -IdentityFile $childIdentityFile -ProcessId $child.Id -ExpectedPath $phpCgiPath -StartedAtUtc $childStartedUtc -ExpectedOwnerSid $serviceIdentity.Sid
                if (-not $cleaned) {
                    $terminationFailed = $true
                    Set-GravelSupervisorStopMarkerIfNeeded
                    Write-GravelSupervisorLog 'ERROR' "Could not confirm termination of php-cgi PID $($child.Id). Kept its PID file, identity record, and stop marker."
                }
            }
        }
        Remove-MatchingPidFile -Path $supervisorPidFile -ExpectedPid $PID
        Clear-GravelDbPasswordEnvironment
        if ($null -ne $script:securePassword) { $script:securePassword = $null }
        if ($null -ne $lockStream) {
            try { $lockStream.Dispose() } catch { }
        }
        Write-GravelSupervisorLog 'INFO' 'Supervisor stopped.'
    }

    if ($null -ne $fatalError) { throw $fatalError }
} finally {
    Clear-GravelDbPasswordEnvironment
    if ($lockOwned) {
        Remove-MatchingPidFile -Path $supervisorPidFile -ExpectedPid $PID
        if (-not $terminationFailed) {
            Remove-Item -LiteralPath $stopMarkerFile -Force -ErrorAction SilentlyContinue
        } else {
            Set-GravelSupervisorStopMarkerIfNeeded
        }
    }
    if ($null -ne $lockStream) {
        try { $lockStream.Dispose() } catch { }
    }
}
exit 0
