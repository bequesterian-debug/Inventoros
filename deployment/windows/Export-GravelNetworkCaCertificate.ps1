[CmdletBinding()]
param(
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$rootCert = Join-Path $DataRoot 'CaddyData\pki\authorities\local\root.crt'
if (-not (Test-Path -LiteralPath $rootCert)) {
    throw "GRAVEL local CA certificate not found at $rootCert. Start GRAVEL once, then export the certificate."
}
if (-not $OutputPath) {
    $OutputPath = Join-Path $DataRoot 'Exports\gravel-lan-root.crt'
}
$OutputPath = [System.IO.Path]::GetFullPath($OutputPath)
if ($OutputPath -match '(?i)\.key$' -or $OutputPath -match '(?i)\\pki\\') {
    throw 'Refusing to export a private key or write into the Caddy PKI folder. Export only the public root.crt file to a separate folder.'
}

$outputDirectory = Split-Path -Parent $OutputPath
if ($outputDirectory -and -not (Test-Path -LiteralPath $outputDirectory)) {
    New-Item -ItemType Directory -Force -Path $outputDirectory | Out-Null
}
Copy-Item -LiteralPath $rootCert -Destination $OutputPath -Force

$certificate = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($OutputPath)
if ($certificate.HasPrivateKey) {
    Remove-Item -LiteralPath $OutputPath -Force -ErrorAction SilentlyContinue
    throw 'The selected file contains a private key. Export cancelled.'
}

Write-Host "Exported public GRAVEL LAN CA certificate: $OutputPath"
Write-Host 'Trust this certificate on LAN devices so browsers trust https://<LAN hostname>.'
Write-Host 'Never copy, share, or export files ending in .key under CaddyData\pki. They are CA private keys.'
