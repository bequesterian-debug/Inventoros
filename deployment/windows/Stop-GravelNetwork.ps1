[CmdletBinding()]
param(
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network')
)

$ErrorActionPreference = 'Stop'
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)

function Stop-VerifiedProcess([string]$PidFile, [string]$ExpectedPattern, [string]$Label) {
    if (-not (Test-Path -LiteralPath $PidFile)) { return }

    [int]$procId = 0
    if ([int]::TryParse((Get-Content -LiteralPath $PidFile -Raw).Trim(), [ref]$procId) -and $procId -gt 0) {
        $proc = Get-CimInstance Win32_Process -Filter "ProcessId = $procId" -ErrorAction SilentlyContinue
        if ($proc) {
            if ($proc.CommandLine -notmatch $ExpectedPattern) {
                Write-Warning "Refusing to stop $Label PID $procId because its command line does not match expected pattern '$ExpectedPattern'."
                return
            }
            & taskkill.exe /PID $procId /T /F | Out-Null
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to stop $Label process (PID $procId)."
            }
            Write-Host "Stopped $Label (PID $procId)."
        }
    }

    Remove-Item -LiteralPath $PidFile -Force -ErrorAction SilentlyContinue
}

Stop-VerifiedProcess (Join-Path $DataRoot 'caddy.pid') 'caddy' 'Caddy'
Stop-VerifiedProcess (Join-Path $DataRoot 'php-cgi.pid') 'php-cgi' 'PHP FastCGI'
# Also clean up legacy artisan serve PID file if present from earlier scaffold
Stop-VerifiedProcess (Join-Path $DataRoot 'server.pid') 'artisan\s+serve' 'legacy artisan serve'
