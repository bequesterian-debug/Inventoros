<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Http\Middleware\SecurityHeaders;
use Illuminate\Http\Middleware\TrustProxies;
use Illuminate\Support\Facades\Route;
use Illuminate\Testing\TestResponse;
use Symfony\Component\HttpFoundation\Cookie;
use Tests\TestCase;

/**
 * Phase 1 network foundation: Caddy is the only path to PHP, LAN clients
 * cannot spoof forwarding headers, HSTS is HTTPS-only, and network session
 * cookies stay Secure.
 */
final class GravelNetworkHttpsFoundationTest extends TestCase
{
    private const FORWARDED = [
        'X-Forwarded-For' => '203.0.113.9',
        'X-Forwarded-Host' => 'gravel.home.arpa',
        'X-Forwarded-Port' => '443',
        'X-Forwarded-Proto' => 'https',
    ];

    protected function setUp(): void
    {
        parent::setUp();

        Route::get('/__network-proxy-probe', fn () => response()->json([
            'url' => url('/build/app.js'),
            'secure' => request()->isSecure(),
            'ip' => request()->ip(),
        ]));

        Route::middleware([SecurityHeaders::class])->get('/__network-hsts-probe', fn () => response('ok'));

        Route::middleware('web')->get('/__network-session-probe', fn () => 'ok');
    }

    protected function tearDown(): void
    {
        TrustProxies::flushState();
        parent::tearDown();
    }

    public function test_forwarded_headers_from_a_lan_client_are_not_trusted(): void
    {
        config(['trustedproxy.proxies' => '127.0.0.1']);

        $result = $this->withServerVariables(['REMOTE_ADDR' => '192.168.1.50'])
            ->withHeaders(self::FORWARDED)
            ->getJson('/__network-proxy-probe')
            ->assertOk()
            ->json();

        $this->assertFalse($result['secure']);
        $this->assertSame('192.168.1.50', $result['ip']);
        $this->assertStringStartsWith('http://localhost', $result['url']);
    }

    public function test_forwarded_headers_from_loopback_caddy_are_trusted(): void
    {
        config(['trustedproxy.proxies' => '127.0.0.1']);

        $result = $this->withServerVariables(['REMOTE_ADDR' => '127.0.0.1'])
            ->withHeaders(self::FORWARDED)
            ->getJson('/__network-proxy-probe')
            ->assertOk()
            ->json();

        $this->assertTrue($result['secure']);
        $this->assertSame('203.0.113.9', $result['ip']);
        $this->assertSame('https://gravel.home.arpa/build/app.js', $result['url']);
    }

    public function test_tailscale_client_ip_is_trusted_from_the_loopback_proxy_path(): void
    {
        config(['trustedproxy.proxies' => '127.0.0.1']);

        $result = $this->withServerVariables(['REMOTE_ADDR' => '127.0.0.1'])
            ->withHeaders([
                'X-Forwarded-For' => '100.64.0.10',
                'X-Forwarded-Host' => 'shop-pc.tail1234.ts.net',
                'X-Forwarded-Port' => '443',
                'X-Forwarded-Proto' => 'https',
            ])
            ->getJson('/__network-proxy-probe')
            ->assertOk()
            ->json();

        $this->assertTrue($result['secure']);
        $this->assertSame('100.64.0.10', $result['ip']);
        $this->assertSame('https://shop-pc.tail1234.ts.net/build/app.js', $result['url']);
    }

    public function test_spoofed_forwarded_for_chain_uses_the_rightmost_untrusted_client_ip(): void
    {
        config(['trustedproxy.proxies' => '127.0.0.1']);

        // Tailscale overwrites X-Forwarded-For with the real client IP. Even if a
        // client-supplied chain reaches the loopback proxy, the rightmost
        // untrusted address is the only one the app uses.
        $result = $this->withServerVariables(['REMOTE_ADDR' => '127.0.0.1'])
            ->withHeaders([
                'X-Forwarded-For' => '198.51.100.77, 100.64.0.10, 127.0.0.1',
                'X-Forwarded-Host' => 'gravel.home.arpa',
                'X-Forwarded-Port' => '443',
                'X-Forwarded-Proto' => 'https',
            ])
            ->getJson('/__network-proxy-probe')
            ->assertOk()
            ->json();

        $this->assertSame('100.64.0.10', $result['ip']);
    }

    public function test_hsts_is_sent_on_https_responses(): void
    {
        config(['trustedproxy.proxies' => '127.0.0.1']);

        $https = $this->withServerVariables(['REMOTE_ADDR' => '127.0.0.1'])
            ->withHeaders(self::FORWARDED)
            ->get('/__network-hsts-probe');
        $this->assertSame('max-age=31536000; includeSubDomains', $https->headers->get('Strict-Transport-Security'));
    }

    public function test_hsts_is_not_sent_when_a_lan_client_spoofs_https(): void
    {
        config(['trustedproxy.proxies' => '127.0.0.1']);

        $spoofed = $this->withServerVariables(['REMOTE_ADDR' => '192.168.1.50'])
            ->withHeaders(self::FORWARDED)
            ->get('/__network-hsts-probe');
        $this->assertNull($spoofed->headers->get('Strict-Transport-Security'));
    }

    public function test_hsts_is_not_sent_on_plain_http_responses(): void
    {
        config(['trustedproxy.proxies' => '127.0.0.1']);

        $plain = $this->withServerVariables(['REMOTE_ADDR' => '127.0.0.1'])
            ->get('/__network-hsts-probe');
        $this->assertNull($plain->headers->get('Strict-Transport-Security'));
    }

    public function test_network_mode_keeps_session_cookies_secure(): void
    {
        config([
            'trustedproxy.proxies' => '127.0.0.1',
            'session.secure' => true,
        ]);

        $behindCaddy = $this->withServerVariables(['REMOTE_ADDR' => '127.0.0.1'])
            ->withHeaders(self::FORWARDED)
            ->get('/__network-session-probe');

        $this->assertTrue($this->sessionCookie($behindCaddy)->isSecure());

        $spoofedFromLan = $this->withServerVariables(['REMOTE_ADDR' => '192.168.1.50'])
            ->withHeaders(self::FORWARDED)
            ->get('/__network-session-probe');

        $this->assertTrue($this->sessionCookie($spoofedFromLan)->isSecure());
    }

    private function sessionCookie(TestResponse $response): Cookie
    {
        foreach ($response->headers->getCookies() as $cookie) {
            if ($cookie->getName() === config('session.cookie')) {
                return $cookie;
            }
        }

        $this->fail('No session cookie was set.');
    }
}
