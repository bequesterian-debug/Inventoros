# GRAVEL QA PowerShell workflow tests.
# Uses work\qa-browser and temporary fixture databases only.
# It does not touch production, installed applications, or PostgreSQL.

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$prepareScript = Join-Path $repoRoot 'e2e\prepare-qa.ps1'
$startScript = Join-Path $repoRoot 'e2e\start-qa-server.ps1'
$guardScript = Join-Path $repoRoot 'e2e\verify-qa-database.php'
$php = Join-Path $repoRoot 'runtime\php\php.exe'
$artisan = Join-Path $repoRoot 'artisan'
$qa = Join-Path $repoRoot 'work\qa-browser'
$qaDatabase = Join-Path $qa 'Data\gravel.sqlite'
$qaExisted = Test-Path -LiteralPath $qa
$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-qa-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null

$script:passed = 0
$script:serverProcess = $null
$script:serverOutput = Join-Path $tmp 'server-output.log'
$script:serverError = Join-Path $tmp 'server-error.log'

function Assert-True {
    param([bool]$Condition, [string]$Name, [string]$Detail = '')
    if ($Condition) {
        $script:passed++
        Write-Host "  PASS: $Name"
        return
    }
    Write-Host "  FAIL: $Name"
    if ($Detail -ne '') {
        Write-Host $Detail
    }
    throw "Assertion failed: $Name"
}

function Assert-Contains {
    param([string]$Text, [string]$Needle, [string]$Name)
    $found = $Text.IndexOf($Needle, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
    Assert-True $found $Name $Text
}

function Read-TextFile {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path) {
        return [System.IO.File]::ReadAllText($Path)
    }
    return ''
}

function Invoke-NativeCapture {
    param([string]$FilePath, [string[]]$ArgumentList)
    $outFile = Join-Path $tmp ('out-' + [guid]::NewGuid().ToString('N') + '.txt')
    $errFile = Join-Path $tmp ('err-' + [guid]::NewGuid().ToString('N') + '.txt')
    $process = Start-Process -FilePath $FilePath -ArgumentList $ArgumentList -NoNewWindow -Wait -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile
    $output = (Read-TextFile $outFile) + (Read-TextFile $errFile)
    Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
    return @{ ExitCode = $process.ExitCode; Output = $output }
}

function Invoke-ChildPowerShell {
    param([string]$Script, [string[]]$Arguments = @())
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Script) + $Arguments
    return Invoke-NativeCapture 'powershell.exe' $argList
}

function Invoke-Helper {
    param([string]$Mode, [string]$Path, [string]$Extra = '')
    $argList = @($helperPath, $Mode, $Path)
    if ($Extra -ne '') {
        $argList += $Extra
    }
    return Invoke-NativeCapture $php $argList
}

function Set-QaTestEnv {
    $env:APP_ENV = 'testing'
    $env:APP_DEBUG = 'false'
    $env:APP_KEY = 'base64:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='
    $env:APP_URL = 'http://127.0.0.1:43891'
    $env:GRAVEL_OFFLINE = 'true'
    $env:GRAVEL_EDITION = 'offline'
    $env:GRAVEL_DATA_PATH = $qa
    $env:DB_CONNECTION = 'sqlite'
    $env:DB_DATABASE = $qaDatabase
    $env:APP_CONFIG_CACHE = Join-Path $tmp 'no-config-cache.php'
    $env:CACHE_STORE = 'file'
    $env:SESSION_DRIVER = 'file'
}

function Test-QaPortOpen {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect('127.0.0.1', 43891, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne(250)) {
            return $false
        }
        $client.EndConnect($async)
        return $true
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

function Stop-QaServer {
    if ($script:serverProcess -ne $null) {
        $process = $script:serverProcess
        if (-not $process.HasExited) {
            & taskkill.exe /PID $process.Id /T /F 2>&1 | Out-Null
        }
        try { $process.WaitForExit(5000) | Out-Null } catch { }
        $script:serverProcess = $null
    }
    for ($attempt = 0; $attempt -lt 25; $attempt++) {
        if (-not (Test-QaPortOpen)) {
            return
        }
        Start-Sleep -Milliseconds 200
    }
}

$helperPath = Join-Path $tmp 'qa-sqlite-helper.php'
$helperCode = @'
<?php
declare(strict_types=1);

$mode = $argv[1] ?? '';
$path = $argv[2] ?? '';

if ($mode === 'exists') {
    echo file_exists($path) ? 'yes' : 'no';
    exit(0);
}

$pdo = new PDO('sqlite:'.$path);
$pdo->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);

switch ($mode) {
    case 'create-sentinel':
        $pdo->exec('CREATE TABLE sentinel (value TEXT NOT NULL)');
        $pdo->exec("INSERT INTO sentinel (value) VALUES ('keep-me')");
        echo 'created';
        break;
    case 'sentinel':
        echo (string) $pdo->query('SELECT value FROM sentinel')->fetchColumn();
        break;
    case 'create-marker':
        $pdo->exec('CREATE TABLE qa_marker (value TEXT NOT NULL)');
        $pdo->exec("INSERT INTO qa_marker (value) VALUES ('from-qa')");
        echo 'created';
        break;
    case 'table-count':
        $stmt = $pdo->prepare("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?");
        $stmt->execute([$argv[3] ?? '']);
        echo (string) (int) $stmt->fetchColumn();
        break;
    case 'stock':
        echo (string) (float) $pdo->query("SELECT stock FROM products WHERE sku = 'GRAVEL-QA-POS'")->fetchColumn();
        break;
    case 'set-stock':
        $stmt = $pdo->prepare("UPDATE products SET stock = ? WHERE sku = 'GRAVEL-QA-POS'");
        $stmt->execute([$argv[3] ?? '']);
        echo 'updated';
        break;
    default:
        fwrite(STDERR, "Unknown helper mode: {$mode}\n");
        exit(1);
}
'@
[System.IO.File]::WriteAllText($helperPath, $helperCode, (New-Object System.Text.UTF8Encoding($false)))

Write-Host 'GRAVEL QA workflow regression tests'

try {
    Assert-True (Test-Path -LiteralPath $guardScript) 'QA database guard script exists'
    Assert-True (-not (Test-QaPortOpen)) 'QA port 43891 is free before server tests'

    # 1. Fresh preparation with hostile PostgreSQL DB_URL uses only the QA database.
    $pgsqlUrl = 'pgsql://qa:qa@127.0.0.1:9/production_guard'
    $env:DB_URL = $pgsqlUrl
    $result = Invoke-ChildPowerShell $prepareScript
    Assert-True ($result.ExitCode -eq 0) 'Normal preparation succeeds with a PostgreSQL DB_URL' $result.Output
    Assert-Contains $result.Output 'QA database verified' 'Normal preparation verifies the effective QA database'
    Assert-Contains $result.Output 'QA login: gravel-e2e@example.test' 'Normal preparation seeds the QA login'
    $stock = Invoke-Helper 'stock' $qaDatabase
    Assert-True ($stock.ExitCode -eq 0 -and $stock.Output.Trim() -eq '1000') 'Fresh QA product has stock 1000' $stock.Output

    # 2. Repeat preparation keeps the seeded product and existing stock.
    $marker = Invoke-Helper 'create-marker' $qaDatabase
    Assert-True ($marker.ExitCode -eq 0) 'Create QA marker table' $marker.Output
    $changed = Invoke-Helper 'set-stock' $qaDatabase '4321'
    Assert-True ($changed.ExitCode -eq 0) 'Set QA product stock to 4321' $changed.Output
    $env:DB_URL = $pgsqlUrl
    $result = Invoke-ChildPowerShell $prepareScript
    Assert-True ($result.ExitCode -eq 0) 'Repeat preparation succeeds on an existing QA database' $result.Output
    Assert-Contains $result.Output 'Nothing to migrate' 'Repeat preparation applies no migrations twice'
    $stock = Invoke-Helper 'stock' $qaDatabase
    Assert-True ($stock.ExitCode -eq 0 -and $stock.Output.Trim() -eq '4321') 'Repeat preparation keeps existing product stock' $stock.Output
    $count = Invoke-Helper 'table-count' $qaDatabase 'qa_marker'
    Assert-True ($count.ExitCode -eq 0 -and $count.Output.Trim() -eq '1') 'Repeat preparation keeps existing QA data' $count.Output

    # 3. -Reset with an alternate SQLite DB_URL resets only the QA database.
    $altDatabase = Join-Path $tmp 'alternate-production.sqlite'
    $created = Invoke-Helper 'create-sentinel' $altDatabase
    Assert-True ($created.ExitCode -eq 0) 'Create alternate SQLite sentinel database' $created.Output
    $altUrl = 'sqlite:///' + ($altDatabase -replace '\\', '/')
    $env:DB_URL = $altUrl
    $result = Invoke-ChildPowerShell $prepareScript @('-Reset')
    Assert-True ($result.ExitCode -eq 0) '-Reset succeeds with an alternate SQLite DB_URL' $result.Output
    Assert-Contains $result.Output 'QA database verified' '-Reset verifies the effective QA database'
    $sentinel = Invoke-Helper 'sentinel' $altDatabase
    Assert-True ($sentinel.ExitCode -eq 0 -and $sentinel.Output.Trim() -eq 'keep-me') '-Reset preserves the alternate SQLite database' $sentinel.Output
    $count = Invoke-Helper 'table-count' $altDatabase 'sentinel'
    Assert-True ($count.ExitCode -eq 0 -and $count.Output.Trim() -eq '1') '-Reset preserves alternate SQLite tables' $count.Output
    $count = Invoke-Helper 'table-count' $qaDatabase 'qa_marker'
    Assert-True ($count.ExitCode -eq 0 -and $count.Output.Trim() -eq '0') '-Reset removes the QA marker table'
    $stock = Invoke-Helper 'stock' $qaDatabase
    Assert-True ($stock.ExitCode -eq 0 -and $stock.Output.Trim() -eq '1000') '-Reset restores the QA product stock to 1000' $stock.Output

    # 4. The guard rejects an effective database URL or path that is not the QA database.
    Set-QaTestEnv
    $env:DB_URL = $pgsqlUrl
    $guardResult = Invoke-NativeCapture $php @($guardScript)
    Assert-True ($guardResult.ExitCode -ne 0) 'Guard rejects a PostgreSQL DB_URL' $guardResult.Output
    Assert-Contains $guardResult.Output 'DB_URL must be empty for QA' 'Guard reports the PostgreSQL DB_URL rejection'
    $sentinel = Invoke-Helper 'sentinel' $altDatabase
    Assert-True ($sentinel.ExitCode -eq 0 -and $sentinel.Output.Trim() -eq 'keep-me') 'PostgreSQL URL check leaves alternate database intact' $sentinel.Output

    $env:DB_URL = $altUrl
    $guardResult = Invoke-NativeCapture $php @($guardScript)
    Assert-True ($guardResult.ExitCode -ne 0) 'Guard rejects an alternate SQLite DB_URL' $guardResult.Output
    Assert-Contains $guardResult.Output 'DB_URL must be empty for QA' 'Guard reports the alternate SQLite DB_URL rejection'
    $sentinel = Invoke-Helper 'sentinel' $altDatabase
    Assert-True ($sentinel.ExitCode -eq 0 -and $sentinel.Output.Trim() -eq 'keep-me') 'Alternate SQLite URL check leaves alternate database intact' $sentinel.Output

    $missingAlt = Join-Path $tmp 'should-not-be-created.sqlite'
    $env:DB_URL = 'sqlite:///' + ($missingAlt -replace '\\', '/')
    $guardResult = Invoke-NativeCapture $php @($guardScript)
    Assert-True ($guardResult.ExitCode -ne 0) 'Guard rejects a missing alternate SQLite DB_URL' $guardResult.Output
    Assert-True (-not (Test-Path -LiteralPath $missingAlt)) 'Guard does not create the alternate SQLite database'

    Remove-Item Env:DB_URL -ErrorAction SilentlyContinue
    $env:DB_DATABASE = $altDatabase
    $guardResult = Invoke-NativeCapture $php @($guardScript)
    Assert-True ($guardResult.ExitCode -ne 0) 'Guard rejects a direct alternate SQLite database path' $guardResult.Output
    Assert-Contains $guardResult.Output 'not the isolated QA database' 'Guard reports the alternate SQLite path rejection'
    $sentinel = Invoke-Helper 'sentinel' $altDatabase
    Assert-True ($sentinel.ExitCode -eq 0 -and $sentinel.Output.Trim() -eq 'keep-me') 'Direct path check leaves alternate database intact' $sentinel.Output
    $env:DB_DATABASE = $qaDatabase

    # 5. Startup refuses a QA database with a pending migration.
    Set-QaTestEnv
    Remove-Item Env:DB_URL -ErrorAction SilentlyContinue
    $rollback = Invoke-NativeCapture $php @($artisan, 'migrate:rollback', '--step=1', '--force', '--no-ansi')
    Assert-True ($rollback.ExitCode -eq 0) 'Create one pending QA migration with a rollback' $rollback.Output
    $env:DB_URL = $altUrl
    $result = Invoke-ChildPowerShell $startScript
    Assert-True ($result.ExitCode -ne 0) 'Startup fails when migrations are pending' $result.Output
    Assert-Contains $result.Output 'The QA database has pending migrations' 'Startup reports pending migrations'
    Assert-True (-not (Test-QaPortOpen)) 'Pending migration refusal does not start the server'
    $sentinel = Invoke-Helper 'sentinel' $altDatabase
    Assert-True ($sentinel.ExitCode -eq 0 -and $sentinel.Output.Trim() -eq 'keep-me') 'Pending startup refusal leaves alternate database intact' $sentinel.Output

    # 6. Normal preparation repairs the pending migration while DB_URL stays hostile.
    $env:DB_URL = $altUrl
    $result = Invoke-ChildPowerShell $prepareScript
    Assert-True ($result.ExitCode -eq 0) 'Preparation applies the pending migration on an existing QA database' $result.Output
    $sentinel = Invoke-Helper 'sentinel' $altDatabase
    Assert-True ($sentinel.ExitCode -eq 0 -and $sentinel.Output.Trim() -eq 'keep-me') 'Pending migration repair leaves alternate database intact' $sentinel.Output

    # 7. Startup with a hostile SQLite DB_URL serves from the QA database.
    $env:DB_URL = $altUrl
    $script:serverProcess = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $startScript) -PassThru -RedirectStandardOutput $script:serverOutput -RedirectStandardError $script:serverError -WindowStyle Hidden
    $deadline = (Get-Date).AddSeconds(35)
    $ready = $false
    while ((Get-Date) -lt $deadline) {
        if ($script:serverProcess.HasExited) {
            break
        }
        if (Test-QaPortOpen) {
            $ready = $true
            break
        }
        Start-Sleep -Milliseconds 250
    }
    if (-not $ready) {
        $logs = (Read-TextFile $script:serverOutput) + (Read-TextFile $script:serverError)
        Assert-True $false 'QA server starts with a hostile SQLite DB_URL' $logs
    }
    $http = Invoke-NativeCapture 'curl.exe' @('-sS', '-o', 'NUL', '-w', '%{http_code}', '--max-time', '10', 'http://127.0.0.1:43891/')
    Assert-True ($http.ExitCode -eq 0 -and $http.Output.Trim() -eq '302') 'QA server answers from the migrated QA database' $http.Output
    $sentinel = Invoke-Helper 'sentinel' $altDatabase
    Assert-True ($sentinel.ExitCode -eq 0 -and $sentinel.Output.Trim() -eq 'keep-me') 'Server startup leaves alternate database intact' $sentinel.Output
    Stop-QaServer
    Assert-True (-not (Test-QaPortOpen)) 'QA server stops after the test'

    Write-Host "ALL PASSED ($script:passed assertions)"
} finally {
    Stop-QaServer
    Remove-Item Env:DB_URL -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    if (-not $qaExisted -and (Test-Path -LiteralPath $qa)) {
        Remove-Item -LiteralPath $qa -Recurse -Force -ErrorAction SilentlyContinue
    }
}
