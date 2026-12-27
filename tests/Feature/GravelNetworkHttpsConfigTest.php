<?php

declare(strict_types=1);

namespace Tests\Feature;

use Tests\TestCase;

/**
 * Static contract checks for the Phase 1 network HTTPS configuration files.
 * Live Caddy, firewall, and Tailscale behavior still needs shop-computer tests.
 */
final class GravelNetworkHttpsConfigTest extends TestCase
{
    private function source(string $relativePath): string
    {
        $path = base_path($relativePath);
        $this->assertFileExists($path);

        return (string) file_get_contents($path);
    }

    public function test_caddy_has_lan_https_and_loopback_only_tailscale_listeners(): void
    {
        $caddy = $this->source('deployment/windows/Caddyfile.network.template');

        $this->assertStringContainsString('https://__LAN_HOSTNAME__:__LAN_HTTPS_PORT__', $caddy);
        $this->assertMatchesRegularExpression('/^\s*auto_https\s+disable_redirects\s*$/m', $caddy);
        $this->assertDoesNotMatchRegularExpression('/^\s*auto_https\s+off\s*$/m', $caddy);
        $this->assertMatchesRegularExpression('/^\s*skip_install_trust\s*$/m', $caddy);
        $this->assertStringContainsString('tls internal', $caddy);
        $this->assertStringContainsString('http://127.0.0.1:__TAILSCALE_PORT__', $caddy);
        $this->assertStringContainsString('php_fastcgi 127.0.0.1:__FASTCGI_PORT__', $caddy);
        $this->assertStringContainsString('storage file_system', $caddy);
        $this->assertStringContainsString('__DATA_ROOT__/CaddyData', $caddy);
        $this->assertStringNotContainsString('__LISTEN_ADDR__', $caddy);
        $this->assertStringNotContainsString('http://:', $caddy);
        $this->assertStringNotContainsString('http://__LAN', $caddy);
    }

    public function test_caddy_enables_internal_certificate_issuance_without_http_redirects(): void
    {
        $caddy = $this->source('deployment/windows/Caddyfile.network.template');

        $this->assertMatchesRegularExpression('/^\s*auto_https\s+disable_redirects\s*$/m', $caddy);
        $this->assertDoesNotMatchRegularExpression('/^\s*auto_https\s+off\s*$/m', $caddy);
        $this->assertMatchesRegularExpression('/^\s*skip_install_trust\s*$/m', $caddy);
        $this->assertStringContainsString('tls internal', $caddy);
        $this->assertStringNotContainsString('http://__LAN_HOSTNAME__', $caddy);
        $this->assertDoesNotMatchRegularExpression('/^\s*:80\s*\{/m', $caddy);
        $this->assertStringContainsString('http://127.0.0.1:__TAILSCALE_PORT__', $caddy);
        $this->assertStringContainsString('bind 127.0.0.1', $caddy);
    }

    public function test_tailscale_listener_binds_only_to_ipv4_loopback(): void
    {
        $caddy = str_replace('__TAILSCALE_PORT__', '8081', $this->source('deployment/windows/Caddyfile.network.template'));

        $this->assertSame(
            1,
            preg_match('/^http:\/\/127\\.0\\.0\\.1:8081\\s*\\{(?<site>.*?)^\\}/ms', $caddy, $matches),
            'The rendered Tailscale site must use the IPv4 loopback address on port 8081.'
        );

        preg_match_all('/^[\\t ]*bind[\\t ]+([^\\r\\n]+)$/m', $matches['site'], $binds);
        $this->assertSame(
            ['127.0.0.1'],
            array_map('trim', $binds[1]),
            'The Tailscale site must have exactly one bind address: IPv4 loopback, not a wildcard interface.'
        );

        $start = $this->source('deployment/windows/Start-GravelNetwork.ps1');
        $this->assertStringContainsString("if (\$address -ne '127.0.0.1') { return \$false }", $start);
    }

    public function test_caddy_strips_client_forwarded_headers_on_both_listeners(): void
    {
        $caddy = $this->source('deployment/windows/Caddyfile.network.template');

        foreach ([
            'Forwarded',
            'X-Real-IP',
            'X-Forwarded-Host',
            'X-Forwarded-Port',
            'X-Forwarded-Proto',
            'X-Forwarded-Prefix',
        ] as $header) {
            $this->assertGreaterThanOrEqual(
                2,
                substr_count($caddy, "request_header -{$header}"),
                "Both listeners must remove client-supplied {$header}."
            );
        }

        // LAN clients cannot supply X-Forwarded-For. Only the Tailscale loopback
        // listener keeps that header, and only when it is one IP-shaped value.
        $this->assertSame(1, substr_count($caddy, 'request_header -X-Forwarded-For'));
        $this->assertSame(2, substr_count($caddy, 'header_up X-Forwarded-Proto "https"'));
        $this->assertStringContainsString('header_up X-Forwarded-For {remote_host}', $caddy);
        $this->assertStringContainsString('header_up X-Forwarded-For {tailscale_client_ip}', $caddy);
    }

    public function test_caddy_trusts_tailscale_client_ip_only_from_the_loopback_listener(): void
    {
        $caddy = $this->source('deployment/windows/Caddyfile.network.template');

        $this->assertStringContainsString('map {http.request.header.X-Forwarded-For} {tailscale_client_ip}', $caddy);
        $this->assertStringContainsString('~^([0-9A-Fa-f:.]+)$ ${1}', $caddy);
        $this->assertStringContainsString('default {remote_host}', $caddy);
        $this->assertStringContainsString('http://127.0.0.1:__TAILSCALE_PORT__', $caddy);
        $this->assertStringNotContainsString('http://0.0.0.0:__TAILSCALE_PORT__', $caddy);
        $this->assertStringNotContainsString('http://:__TAILSCALE_PORT__', $caddy);
    }

    public function test_start_script_validates_https_hostname_and_certificate(): void
    {
        $start = $this->source('deployment/windows/Start-GravelNetwork.ps1');

        $this->assertStringContainsString("'cafile' => \$caFile", $start);
        $this->assertStringContainsString("'verify_peer' => true", $start);
        $this->assertStringContainsString("'verify_peer_name' => true", $start);
        $this->assertStringContainsString("'peer_name' => \$hostname", $start);
        $this->assertStringContainsString('root.crt', $start);
        $this->assertStringContainsString('Test-GravelLoopbackOnlyListener', $start);
        $this->assertStringNotContainsString('SkipCertificateCheck', $start);
        $this->assertStringNotContainsString('ListenAddress', $start);
        $this->assertStringNotContainsString('http://127.0.0.1:$HttpPort', $start);
    }

    public function test_start_script_reports_and_logs_https_health_diagnostics(): void
    {
        $start = $this->source('deployment/windows/Start-GravelNetwork.ps1');

        $this->assertStringContainsString('set_error_handler(static function', $start);
        $this->assertStringContainsString('$streamError = $message;', $start);
        $this->assertStringContainsString('restore_error_handler();', $start);
        $this->assertStringContainsString('$headers = $http_response_header ?? [];', $start);
        $this->assertStringContainsString("fwrite(STDERR, 'PHP stream error: '", $start);
        $this->assertStringContainsString("fwrite(STDERR, 'HTTP status: '", $start);
        $this->assertStringContainsString("fwrite(STDERR, 'Response headers:'", $start);
        $this->assertStringContainsString("Join-Path \$logsDir 'https-health.log'", $start);
        $this->assertStringContainsString('[System.IO.File]::AppendAllText($httpsHealthLog', $start);
        $this->assertStringContainsString('Write-Host $lastHttpsHealthDiagnostic', $start);
        $this->assertStringNotContainsString('@file_get_contents("https://127.0.0.1:', $start);

        // Diagnostics must not weaken certificate, hostname, or SNI checks.
        $this->assertStringContainsString("'verify_peer' => true", $start);
        $this->assertStringContainsString("'verify_peer_name' => true", $start);
        $this->assertStringContainsString("'peer_name' => \$hostname", $start);
        $this->assertStringContainsString("'SNI_enabled' => true", $start);
    }

    public function test_start_script_waits_for_delayed_loopback_listeners_and_cleans_up_only_launched_processes(): void
    {
        $start = $this->source('deployment/windows/Start-GravelNetwork.ps1');
        $common = $this->source('deployment/windows/GravelNetworkCommon.ps1');

        $this->assertStringContainsString('listenerTimeoutSeconds = 90', $start);
        $this->assertStringContainsString('Get-GravelListenerReadiness -Port $FastCgiPort -ExpectedProcessId $fcgiProc.Id', $start);
        $this->assertStringContainsString('Get-GravelListenerReadiness -Port $TailscalePort -ExpectedProcessId $caddyProc.Id', $start);
        $this->assertStringContainsString('startup-failure.log', $start);
        $this->assertStringContainsString('Stop-GravelLaunchedProcess -ProcessId $launched.ProcessId', $start);
        $this->assertStringNotContainsString('for ($attempt = 0; $attempt -lt 20', $start);
        $this->assertSame(1, substr_count($start, "Stop-GravelNetwork.ps1"), 'Start-GravelNetwork.ps1 may call Stop-GravelNetwork.ps1 only once, immediately before launching the new supervisor stack.');

        foreach ([
            'function Get-GravelTcpListenerEntries',
            'function Get-GravelListenerReadiness',
            'function Format-GravelListenerState',
            'function Wait-GravelListenerReady',
            'function Stop-GravelLaunchedProcess',
            'function ConvertFrom-GravelNetstatListenerLines',
            "Reason = 'NonLoopback'",
            "Reason = 'WrongOwner'",
            "Reason = 'Absent'",
            'Refusing to stop PID $ProcessId because it is not the process launched by this startup invocation.',
        ] as $needle) {
            $this->assertStringContainsString($needle, $common);
        }
    }

    public function test_network_start_and_initialize_force_https_security_settings(): void
    {
        $start = $this->source('deployment/windows/Start-GravelNetwork.ps1');
        $initialize = $this->source('deployment/windows/Initialize-GravelNetwork.ps1');

        $this->assertStringContainsString("\$env:SESSION_SECURE_COOKIE = 'true'", $start);
        $this->assertStringContainsString("\$env:TRUSTED_PROXIES = '127.0.0.1'", $start);
        $this->assertStringContainsString('SESSION_SECURE_COOKIE = \'true\'', $initialize);
        $this->assertStringContainsString('TRUSTED_PROXIES = \'127.0.0.1\'', $initialize);
        $this->assertStringNotContainsString("SESSION_SECURE_COOKIE = 'false'", $start);
        $this->assertStringNotContainsString("SESSION_SECURE_COOKIE = 'false'", $initialize);
    }

    public function test_initialize_requires_explicit_https_lan_and_optional_tailscale_urls(): void
    {
        $initialize = $this->source('deployment/windows/Initialize-GravelNetwork.ps1');

        $this->assertStringContainsString('[string]$LanUrl', $initialize);
        $this->assertStringContainsString('[string]$TailscaleUrl', $initialize);
        $this->assertStringContainsString("Resolve-GravelHttpsUrl \$LanUrl 'LanUrl'", $initialize);
        $this->assertStringContainsString("Resolve-GravelHttpsUrl \$TailscaleUrl 'TailscaleUrl' -Optional", $initialize);
        $this->assertStringContainsString("if (\$uri.Scheme -ne 'https')", $initialize);
        $this->assertStringContainsString('lan_url = $resolvedLanUrl', $initialize);
        $this->assertStringContainsString('tailscale_url = $resolvedTailscaleUrl', $initialize);
        $this->assertStringContainsString('public_url = $resolvedPublicUrl', $initialize);
    }

    public function test_start_script_reads_explicit_urls_from_network_json(): void
    {
        $start = $this->source('deployment/windows/Start-GravelNetwork.ps1');

        $this->assertStringContainsString('$network.lan_url', $start);
        $this->assertStringContainsString('$network.tailscale_url', $start);
        $this->assertStringContainsString('$network.public_url', $start);
        $this->assertStringContainsString('__LAN_HOSTNAME__', $start);
        $this->assertStringContainsString('__LAN_HTTPS_PORT__', $start);
        $this->assertStringContainsString('__TAILSCALE_PORT__', $start);
    }

    public function test_ca_export_script_exports_only_the_public_root_certificate(): void
    {
        $export = $this->source('deployment/windows/Export-GravelNetworkCaCertificate.ps1');

        $this->assertStringContainsString('CaddyData\pki\authorities\local\root.crt', $export);
        $this->assertStringContainsString('HasPrivateKey', $export);
        $this->assertStringContainsString('Refusing to export a private key', $export);
        $this->assertStringNotContainsString('root.key', $export);
        $this->assertStringNotContainsString('intermediate.key', $export);
    }

    public function test_profile_upgrade_script_preserves_existing_settings_and_adds_missing_urls(): void
    {
        $upgrade = $this->source('deployment/windows/Update-GravelNetworkProfile.ps1');

        $this->assertStringContainsString("Join-Path \$DataRoot 'network.json'", $upgrade);
        $this->assertStringContainsString('network.json.pre-upgrade-', $upgrade);
        $this->assertStringContainsString('Copy-Item -LiteralPath $networkConfigPath -Destination $backupPath', $upgrade);
        $this->assertStringContainsString('[System.IO.File]::Replace($tempPath, $networkConfigPath, $swapBackupPath)', $upgrade);
        $this->assertStringContainsString("Add-Member -NotePropertyName 'lan_url'", $upgrade);
        $this->assertStringContainsString("Add-Member -NotePropertyName 'tailscale_url'", $upgrade);
        $this->assertStringContainsString('https://gravel.home.arpa', $upgrade);
        $this->assertStringContainsString('No changes were made', $upgrade);
        $this->assertStringContainsString('Database, password_file, public_url, and other existing settings were preserved', $upgrade);
        $this->assertStringContainsString('$profile | ConvertTo-Json -Depth 5', $upgrade);
        $this->assertStringNotContainsString('Initialize-GravelNetwork.ps1', $upgrade);
        $this->assertStringNotContainsString('Remove-Item -LiteralPath $networkConfigPath', $upgrade);
    }

    public function test_start_script_upgrades_old_profiles_missing_lan_url(): void
    {
        $start = $this->source('deployment/windows/Start-GravelNetwork.ps1');

        $this->assertStringContainsString('if ([string]::IsNullOrWhiteSpace([string]$network.lan_url))', $start);
        $this->assertStringContainsString("'Update-GravelNetworkProfile.ps1'", $start);
        $this->assertStringContainsString('-VerifyOnly', $start);
        $this->assertStringContainsString("[string]\$LanUrl", $start);
    }

    public function test_caddy_data_acl_is_restricted_and_verified(): void
    {
        $protect = $this->source('deployment/windows/Protect-GravelCaddyData.ps1');
        $initialize = $this->source('deployment/windows/Initialize-GravelNetwork.ps1');
        $start = $this->source('deployment/windows/Start-GravelNetwork.ps1');

        $this->assertStringContainsString("Join-Path \$DataRoot 'CaddyData'", $protect);
        $this->assertStringContainsString("'/inheritance:r'", $protect);
        $this->assertStringContainsString("\${identity}:(OI)(CI)F", $protect);
        $this->assertStringContainsString('SYSTEM:(OI)(CI)F', $protect);
        $this->assertStringContainsString("\${identity}:F", $protect);
        $this->assertStringContainsString('SYSTEM:F', $protect);
        $this->assertStringContainsString('AreAccessRulesProtected', $protect);
        $this->assertStringContainsString('LocalSystemSid', $protect);
        $this->assertStringContainsString("Only the service account '", $protect);
        $this->assertStringContainsString('and SYSTEM may have access', $protect);
        $this->assertStringContainsString("Extension -ieq '.key'", $protect);
        $this->assertStringContainsString('[string]$ServiceAccount', $protect);
        $this->assertStringContainsString('Resolve-GravelNetworkServiceAccount', $protect);
        $this->assertStringContainsString('requires an explicit -ServiceAccount', $protect);
        $this->assertStringContainsString('$allowedSids = @($serviceIdentity.Sid, $systemSid)', $protect);
        $this->assertStringNotContainsString('$currentSid', $protect);
        $this->assertStringContainsString("Protect-GravelCaddyData.ps1", $initialize);
        $this->assertStringContainsString('[string]$ServiceAccount', $initialize);
        $this->assertStringContainsString('-ServiceAccount $identity', $initialize);
        $this->assertStringContainsString("Protect-GravelCaddyData.ps1", $start);
        $this->assertStringContainsString('-ServiceAccount $serviceAccount', $start);
    }

    public function test_service_registration_uses_https_and_tailscale_ports_only(): void
    {
        $register = $this->source('deployment/windows/Register-GravelNetworkService.ps1');

        $this->assertStringContainsString('[int]$TailscalePort = 8081', $register);
        $this->assertStringContainsString('-TailscalePort $TailscalePort', $register);
        $this->assertStringNotContainsString('-HttpPort', $register);
    }

    public function test_network_documentation_describes_https_trust_and_tailscale_loopback(): void
    {
        $docs = $this->source('deployment/windows/NETWORK-EDITION.md');

        $this->assertStringContainsString('https://gravel.home.arpa', $docs);
        $this->assertStringContainsString('tls internal', $docs);
        $this->assertStringContainsString('auto_https disable_redirects', $docs);
        $this->assertStringContainsString('skip_install_trust', $docs);
        $this->assertStringContainsString('127.0.0.1:8081', $docs);
        $this->assertStringContainsString('Export-GravelNetworkCaCertificate.ps1', $docs);
        $this->assertStringContainsString('root.crt', $docs);
        $this->assertStringContainsString('tailscale serve --bg http://127.0.0.1:8081', $docs);
        $this->assertStringNotContainsString('http://127.0.0.1:8080', $docs);
        $this->assertStringNotContainsString('http://<SHOP-COMPUTER-LAN-IP>', $docs);
        $this->assertStringNotContainsString('tailscale serve --bg 8080', $docs);
        $this->assertStringContainsString('Update-GravelNetworkProfile.ps1', $docs);
        $this->assertStringContainsString('Protect-GravelCaddyData.ps1', $docs);
        $this->assertStringContainsString('X-Forwarded-For', $docs);
        $this->assertStringContainsString('service account and `SYSTEM`', $docs);
        $this->assertStringContainsString('No inherited access', $docs);
        $this->assertStringContainsString('Outstanding Live Deployment Tests', $docs);
        $this->assertStringContainsString('local probe only sent synthetic', $docs);
        $this->assertStringContainsString('LAN HTTPS request with certificate chain and hostname validation (local probe failed to complete).', $docs);
        $this->assertStringContainsString('-ServiceAccount', $docs);
    }
}
