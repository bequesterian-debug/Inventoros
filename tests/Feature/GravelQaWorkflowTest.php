<?php

declare(strict_types=1);

namespace Tests\Feature;

use Tests\TestCase;

final class GravelQaWorkflowTest extends TestCase
{
    public function test_qa_scripts_block_db_url_contamination_on_windows(): void
    {
        if (PHP_OS_FAMILY !== 'Windows') {
            $this->markTestSkipped('QA PowerShell workflow tests require Windows.');
        }

        $script = base_path('tests/windows/Test-GravelQaWorkflow.ps1');
        $this->assertFileExists($script);

        $command = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File '.escapeshellarg($script).' 2>&1';
        $output = [];
        $exitCode = 0;
        exec($command, $output, $exitCode);
        $text = implode("\n", $output);

        $this->assertSame(0, $exitCode, $text);
        $this->assertStringContainsString('ALL PASSED', $text);
    }
}
