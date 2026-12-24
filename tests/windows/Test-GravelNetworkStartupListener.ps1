# Regression tests for GRAVEL Network startup listener verification, delayed
# listener startup, loopback-only bind checks, PID ownership, failure cleanup,
# and startup diagnostics. Uses temporary fixtures and local test processes only.
# It never touches a live installation or shop data.

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$winDir = Join-Path $repoRoot 'deployment\windows'
. (Join-Path $winDir 'GravelNetworkCommon.ps1')

$script:passed = 0
$script:failed = 0
$script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-startup-listener-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $script:tmp | Out-Null
$utf8 = [System.Text.UTF8Encoding]::new($false)
$script:processes = New-Object System.Collections.Generic.List[object]
$script:listeners = New-Object System.Collections.Generic.List[object]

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

function Get-FreeTcpPort {
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
    $listener.Stop()
    return $port
}

function Start-TestListener {
    param([string]$Address, [int]$Port)
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Parse($Address), $Port)
    $listener.Start()
    [void]$script:listeners.Add($listener)
    return $listener
}

function Start-TestProcess {
    param([string]$FilePath, [string[]]$ArgumentList)
    $process = Start-Process -FilePath $FilePath -ArgumentList $ArgumentList -PassThru -WindowStyle Hidden
    $startedAtUtc = [datetime]::MinValue
    try { $startedAtUtc = $process.StartTime.ToUniversalTime() } catch { }
    $entry = [pscustomobject]@{
        Process = $process
        ProcessId = $process.Id
        StartedAtUtc = $startedAtUtc
    }
    [void]$script:processes.Add($entry)
    return $entry
}

try {
    $powershellPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

    Write-Host 'Listener verification and address handling:'
    $loopbackPort = Get-FreeTcpPort
    $loopbackListener = Start-TestListener '127.0.0.1' $loopbackPort
    $loopbackState = Get-GravelListenerReadiness -Port $loopbackPort -ExpectedProcessId $PID
    Assert-True ($loopbackState.Ready -and $loopbackState.Reason -eq 'Ready') 'loopback listener owned by the expected PID is accepted'
    Assert-True ($loopbackState.Listeners.Count -ge 1 -and [int]$loopbackState.Listeners[0].OwningProcess -eq $PID) 'listener verification reports the owning PID'

    $listed = @(Get-GravelTcpListenerEntries -Port $loopbackPort)
    Assert-True ($listed.Count -ge 1 -and $listed[0].Address -eq '127.0.0.1' -and [int]$listed[0].OwningProcess -eq $PID) 'listener lookup returns loopback address and owner PID'

    $anyPort = Get-FreeTcpPort
    $anyListener = Start-TestListener '0.0.0.0' $anyPort
    $anyState = Get-GravelListenerReadiness -Port $anyPort -ExpectedProcessId $PID
    Assert-True (-not $anyState.Ready -and $anyState.Reason -eq 'NonLoopback' -and $anyState.Message -match '0\.0\.0\.0') 'wildcard 0.0.0.0 listener is rejected as non-loopback'

    $wrongOwnerPort = Get-FreeTcpPort
    $wrongOwnerListener = Start-TestListener '127.0.0.1' $wrongOwnerPort
    $wrongOwnerState = Get-GravelListenerReadiness -Port $wrongOwnerPort -ExpectedProcessId ($PID + 100000)
    Assert-True (-not $wrongOwnerState.Ready -and $wrongOwnerState.Reason -eq 'WrongOwner') 'loopback listener owned by a different PID is rejected'

    foreach ($badAddress in @('0.0.0.0', '::', '::1', '127.0.0.2', '192.168.1.50', '10.0.0.5')) {
        $badEntries = @([pscustomobject]@{ Port = 9000; Address = $badAddress; OwningProcess = 42 })
        $badState = Get-GravelListenerReadiness -Port 9000 -ExpectedProcessId 42 -Listeners $badEntries
        Assert-True (-not $badState.Ready -and $badState.Reason -eq 'NonLoopback') "bind address $badAddress is rejected as non-loopback"
    }

    $mappedEntries = @([pscustomobject]@{ Port = 9000; Address = '::ffff:127.0.0.1'; OwningProcess = 42 })
    $mappedState = Get-GravelListenerReadiness -Port 9000 -ExpectedProcessId 42 -Listeners $mappedEntries
    Assert-True ($mappedState.Ready -and $mappedState.Reason -eq 'Ready') 'IPv4-mapped loopback address ::ffff:127.0.0.1 is normalized and accepted'

    $netstatLines = @(
        '  TCP    127.0.0.1:9000         0.0.0.0:0              LISTENING       1234',
        '  TCP    [::]:8081               [::]:0                 ABHOEREN        4321',
        '  TCP    [::ffff:127.0.0.1]:8082  [::]:0                 LISTENING       4322'
    )
    $parsed9000 = @(ConvertFrom-GravelNetstatListenerLines -Port 9000 -Lines $netstatLines)
    $parsed8081 = @(ConvertFrom-GravelNetstatListenerLines -Port 8081 -Lines $netstatLines)
    $parsed8082 = @(ConvertFrom-GravelNetstatListenerLines -Port 8082 -Lines $netstatLines)
    Assert-True ($parsed9000.Count -eq 1 -and $parsed9000[0].Address -eq '127.0.0.1' -and [int]$parsed9000[0].OwningProcess -eq 1234) 'netstat fallback parses IPv4 loopback listener and PID'
    Assert-True ($parsed8081.Count -eq 1 -and $parsed8081[0].Address -eq '::' -and [int]$parsed8081[0].OwningProcess -eq 4321) 'netstat fallback parses IPv6 wildcard listener with localized state'
    Assert-True ($parsed8082.Count -eq 1 -and $parsed8082[0].Address -eq '127.0.0.1' -and [int]$parsed8082[0].OwningProcess -eq 4322) 'netstat fallback normalizes IPv4-mapped loopback listener'

    Write-Host 'Delayed listener startup:'
    $providerPort = Get-FreeTcpPort
    $script:probeCount = 0
    $provider = {
        $script:probeCount++
        if ($script:probeCount -lt 3) { return @() }
        return @([pscustomobject]@{ Port = $providerPort; Address = '127.0.0.1'; OwningProcess = $PID })
    }
    $providerWait = Wait-GravelListenerReady -Port $providerPort -ExpectedProcessId $PID -TimeoutSeconds 5 -PollMilliseconds 50 -ListenerProvider $provider
    Assert-True ($providerWait.Ready -and $script:probeCount -ge 3) 'listener that appears after several delayed polls is accepted'

    $delayScript = Join-Path $script:tmp 'delayed-listener.ps1'
    [System.IO.File]::WriteAllText($delayScript, @'
param([int]$Port, [int]$DelayMs)
Start-Sleep -Milliseconds $DelayMs
$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Parse('127.0.0.1'), $Port)
$listener.Start()
Start-Sleep -Seconds 30
$listener.Stop()
'@, $utf8)
    $realDelayPort = Get-FreeTcpPort
    $delayedProcess = Start-TestProcess $powershellPath @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $delayScript, [string]$realDelayPort, '1200')
    $delayStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $realDelayWait = Wait-GravelListenerReady -Port $realDelayPort -ExpectedProcessId $delayedProcess.ProcessId -TimeoutSeconds 15 -PollMilliseconds 200
    $delayStopwatch.Stop()
    Assert-True ($realDelayWait.Ready -and $delayStopwatch.ElapsedMilliseconds -ge 700) 'a real listener that starts later is accepted within the deadline'

    $latePort = Get-FreeTcpPort
    $lateProcess = Start-TestProcess $powershellPath @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $delayScript, [string]$latePort, '2000')
    $lateWait = Wait-GravelListenerReady -Port $latePort -ExpectedProcessId $lateProcess.ProcessId -TimeoutSeconds 1 -PollMilliseconds 100
    Assert-True (-not $lateWait.Ready -and $lateWait.Reason -eq 'Absent') 'a listener that misses the deadline is reported as absent'

    Write-Host 'Failure cleanup:'
    $ownedProcess = Start-TestProcess $powershellPath @('-NoProfile', '-Command', 'Start-Sleep -Seconds 60')
    $unrelatedProcess = Start-TestProcess $powershellPath @('-NoProfile', '-Command', 'Start-Sleep -Seconds 60')
    Start-Sleep -Milliseconds 300
    $ownedPidFile = Join-Path $script:tmp 'owned.pid'
    [System.IO.File]::WriteAllText($ownedPidFile, [string]$ownedProcess.ProcessId, $utf8)
    $stoppedOwned = Stop-GravelLaunchedProcess -ProcessId $ownedProcess.ProcessId -ExpectedName 'powershell' -StartedAtUtc $ownedProcess.StartedAtUtc -PidFile $ownedPidFile
    Assert-True ($stoppedOwned -eq $true) 'cleanup stops a process launched by this startup invocation'
    Assert-True ($null -eq (Get-Process -Id $ownedProcess.ProcessId -ErrorAction SilentlyContinue)) 'stopped launched process is gone'
    Assert-True (-not (Test-Path -LiteralPath $ownedPidFile)) 'cleanup removes the PID file that belongs to the stopped process'
    Assert-True ($null -ne (Get-Process -Id $unrelatedProcess.ProcessId -ErrorAction SilentlyContinue)) 'cleanup does not stop an unrelated process'

    $otherPidFile = Join-Path $script:tmp 'other.pid'
    [System.IO.File]::WriteAllText($otherPidFile, [string]$PID, $utf8)
    $wrongNameStop = Stop-GravelLaunchedProcess -ProcessId $unrelatedProcess.ProcessId -ExpectedName 'caddy' -StartedAtUtc $unrelatedProcess.StartedAtUtc -PidFile $otherPidFile
    Assert-True ($wrongNameStop -eq $false -and $null -ne (Get-Process -Id $unrelatedProcess.ProcessId -ErrorAction SilentlyContinue)) 'cleanup refuses a PID with a different executable name'
    Assert-True (Test-Path -LiteralPath $otherPidFile) 'cleanup leaves a PID file unchanged when it holds another PID'

    $wrongTimeStop = Stop-GravelLaunchedProcess -ProcessId $unrelatedProcess.ProcessId -ExpectedName 'powershell' -StartedAtUtc ($unrelatedProcess.StartedAtUtc.AddMinutes(-5))
    Assert-True ($wrongTimeStop -eq $false -and $null -ne (Get-Process -Id $unrelatedProcess.ProcessId -ErrorAction SilentlyContinue)) 'cleanup refuses a reused PID with a different start time'

    $stoppedUnrelated = Stop-GravelLaunchedProcess -ProcessId $unrelatedProcess.ProcessId -ExpectedName 'powershell' -StartedAtUtc $unrelatedProcess.StartedAtUtc -PidFile $otherPidFile
    Assert-True ($stoppedUnrelated -eq $true) 'cleanup stops a second verified launched process'
    Assert-True (Test-Path -LiteralPath $otherPidFile) 'cleanup does not remove a PID file that belongs to another PID'

    Write-Host 'Startup script contracts:'
    $startText = Get-Content -LiteralPath (Join-Path $winDir 'Start-GravelNetwork.ps1') -Raw
    Assert-True ($startText.Contains('listenerTimeoutSeconds = 90')) 'Start script uses a bounded listener deadline instead of a fixed short attempt count'
    Assert-True ($startText.Contains('Get-GravelListenerReadiness')) 'Start script verifies loopback address and owning PID'
    Assert-True ($startText.Contains('startup-failure.log')) 'Start script writes detailed startup failure diagnostics'
    Assert-True ($startText.Contains('Stop-GravelLaunchedProcess')) 'Start script cleans up only processes launched by this invocation'
    Assert-True ($startText -notmatch 'for \(\$attempt = 0; \$attempt -lt 20') 'Start script no longer uses the fixed short 20-attempt listener loop'
} finally {
    foreach ($entry in $script:processes) {
        try {
            if ($entry.Process -and -not $entry.Process.HasExited) {
                Stop-Process -Id $entry.ProcessId -Force -ErrorAction SilentlyContinue
            }
        } catch { }
    }
    foreach ($listener in $script:listeners) {
        try { $listener.Stop() } catch { }
    }
    if (Test-Path -LiteralPath $script:tmp) {
        Remove-Item -LiteralPath $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host "Startup listener tests: Passed=$($script:passed), Failed=$($script:failed)"
if ($script:failed -gt 0) {
    exit 1
}
Write-Host 'ALL PASSED'
exit 0
