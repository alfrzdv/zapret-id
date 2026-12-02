# Lint.Tests.ps1 -- PSScriptAnalyzer jadi bagian Invoke-Pester. Aturan: PSScriptAnalyzerSettings.psd1.

BeforeDiscovery {
    $root = Split-Path -Parent $PSScriptRoot
    $script:Targets = @(
        @{ Name = 'src'; Path = (Join-Path $root 'src') }
        @{ Name = 'tests'; Path = $PSScriptRoot }
    )
    $entry = Join-Path $root 'zid.ps1'
    if (Test-Path -LiteralPath $entry) {
        $script:Targets += @{ Name = 'zid.ps1'; Path = $entry }
    }
}

BeforeAll {
    $script:Settings = Join-Path (Split-Path -Parent $PSScriptRoot) 'PSScriptAnalyzerSettings.psd1'
}

Describe 'PSScriptAnalyzer: <Name>' -ForEach $script:Targets {
    It '0 temuan' {
        if (-not (Get-Module -ListAvailable -Name PSScriptAnalyzer)) {
            throw 'PSScriptAnalyzer belum ke-install: Install-Module PSScriptAnalyzer -Scope CurrentUser'
        }
        $found = @(Invoke-ScriptAnalyzer -Path $Path -Recurse -Settings $script:Settings)
        $report = ($found | ForEach-Object { '{0}:{1} {2}: {3}' -f $_.ScriptName, $_.Line, $_.RuleName, $_.Message }) -join "`n"
        $report | Should -BeNullOrEmpty
    }
}
