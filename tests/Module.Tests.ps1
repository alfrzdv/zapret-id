# Module.Tests.ps1 -- modul ZapretId ke-load, export lengkap, dan konvensi CLAUDE.md 11 dipatuhi.

BeforeDiscovery {
    $root = Split-Path -Parent $PSScriptRoot
    $script:CodeFiles = @(
        Get-ChildItem -LiteralPath (Join-Path $root 'src') -Include '*.ps1', '*.psm1' -Recurse
        Get-ChildItem -LiteralPath $root -Filter 'zid.ps1'
    ) | ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } }
    $script:TestFiles = Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' |
        ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } }

    # Fungsi wajib per file, sesuai CLAUDE.md 4.
    $script:Expected = @(
        'Get-ZidEnvironment', 'Test-ZidAdmin', 'Get-ZidConflict', 'Invoke-ZidDoctor'
        'Install-ZidBundle', 'Test-ZidBundle'
        'Get-ZidActiveAdapter', 'Get-ZidNetworkKey'
        'Enable-ZidSecureDns', 'Disable-ZidSecureDns', 'Get-ZidSecureDnsStatus', 'Test-ZidDoh'
        'Backup-ZidDnsState', 'Restore-ZidDnsState'
        'Test-ZidSite', 'Invoke-ZidPresetProbe', 'Invoke-ZidProbe', 'Get-ZidStatus'
        'Invoke-ZidBlockcheck', 'ConvertFrom-ZidBlockcheckLog'
        'ConvertTo-ZidWinwsArgument', 'Select-ZidBestStrategy'
        'Start-ZidEngineForeground', 'Stop-ZidEngineForeground', 'Test-ZidEngineArgument'
        'Install-ZidService', 'Remove-ZidService', 'Start-ZidService', 'Stop-ZidService'
        'Enable-ZidBypass', 'Disable-ZidBypass', 'Uninstall-ZidAll'
        'Get-ZidUiMode', 'Format-ZidStatusLine', 'Write-ZidUi'
        'Write-ZidLog', 'Format-ZidLogLine', 'Get-ZidDataRoot', 'Get-ZidLogPath'
        'Find-ZidConflict', 'Get-ZidDoctorReport'
        'Get-ZidBundleLock', 'Get-ZidBundlePath', 'Get-ZidPeSignature', 'Get-ZidDriverSignature'
        'Save-ZidBundleArchive', 'Expand-ZidBundleArchive'
        'Get-ZidOsBuild', 'Write-ZidReport', 'Exit-ZidCommand'
        'Select-ZidActiveAdapter', 'ConvertTo-ZidIpPrefix', 'ConvertFrom-ZidTrace', 'Get-ZidPublicPrefix', 'ConvertTo-ZidNetworkKey'
        'ConvertTo-ZidCanonicalIp', 'Get-ZidDohProvider', 'ConvertTo-ZidDohProbeArgument', 'Get-ZidDohSettingsPath'
        'Get-ZidDohFlagPath', 'Resolve-ZidDohTemplate', 'ConvertTo-ZidDnsApplyPlan', 'ConvertTo-ZidDnsRestorePlan'
        'ConvertTo-ZidRegistryValue', 'Get-ZidDnsStatusReport', 'Get-ZidBrowserDohHint'
        'Get-ZidDohServerTable', 'Get-ZidDohFlagSnapshot', 'Get-ZidAdapterDnsState', 'Get-ZidDnsBackup'
        'Invoke-ZidCurl', 'Test-ZidDnsResolve', 'Write-ZidRegistryKey', 'Remove-ZidRegistryTree'
        'Invoke-ZidDnsAction', 'Export-ZidDnsDiagnostic', 'Test-ZidDnsStrict', 'ConvertTo-ZidDnsSnapshotText'
        'ConvertTo-ZidBlockcheckValue', 'ConvertTo-ZidDomainList', 'ConvertFrom-ZidHostlist', 'ConvertTo-ZidCygwinPath'
        'ConvertFrom-ZidTcpGlobal', 'Get-ZidBlockcheckEnvironment', 'Find-ZidTunnelRoute', 'Get-ZidBlockcheckReport'
        'Get-ZidHostlistPath', 'Get-ZidTcpTimestamp', 'Get-ZidTunnelRoute', 'Invoke-ZidBash', 'Get-ZidTimestampAdvice'
        'Split-ZidDnsBackup', 'Get-ZidNetworkHint'
        'ConvertTo-ZidStrategyText', 'Get-ZidStrategyScore', 'Get-ZidWorkingStrategy', 'ConvertTo-ZidWindowsPath'
        'ConvertTo-ZidArgumentFileText', 'ConvertFrom-ZidPreset', 'Get-ZidWinwsPath', 'Write-ZidArgumentFile'
        'Get-ZidBlockSignature', 'Get-ZidPreset', 'ConvertTo-ZidSiteStatus', 'Resolve-ZidSiteAddress'
        'Invoke-ZidProfileTrial', 'Get-ZidNetworkProfile', 'Save-ZidNetworkProfile'
        'ConvertTo-ZidCommandLine', 'ConvertTo-ZidDryRunResult', 'Start-ZidWinwsProcess', 'Get-ZidWinwsOutput'
        'Invoke-ZidEnginePreflight'
        'Get-ZidInstallRoot', 'ConvertTo-ZidServiceBinaryPath', 'Get-ZidServiceState', 'Test-ZidEngineCopy'
        'ConvertTo-ZidServicePlan', 'ConvertTo-ZidServiceStopPlan', 'Invoke-ZidServiceAction', 'Copy-ZidEngine'
        'Get-ZidServiceEvent', 'ConvertTo-ZidSiteSummary'
        'Test-ZidProviderDns', 'Get-ZidDnsSummary', 'ConvertFrom-ZidServiceDescription', 'ConvertTo-ZidStatusAdvice'
        'Get-ZidOwnWinwsProcess', 'Get-ZidDriverServiceState', 'ConvertTo-ZidUninstallPlan', 'Invoke-ZidSc'
        'ConvertTo-ZidNlmFilter', 'ConvertFrom-ZidNlmFilter'
        'Get-ZidBrowserTarget', 'ConvertTo-ZidBrowserApplyPlan', 'ConvertTo-ZidBrowserRestorePlan', 'Get-ZidPolicyHive'
        'Get-ZidBrowserPolicy', 'Invoke-ZidBrowserAction', 'Get-ZidBrowserBackupPath', 'Get-ZidBrowserBackup'
        'Backup-ZidBrowserPolicy', 'Restore-ZidBrowserPolicy', 'Enable-ZidBrowserDns', 'Disable-ZidBrowserDns', 'Get-ZidBrowserDnsStatus'
    )
}

BeforeAll {
    $root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $root 'src\ZapretId.psm1') -Force -DisableNameChecking
    $script:Exported = @((Get-Module -Name ZapretId).ExportedFunctions.Keys)
}

AfterAll {
    Remove-Module -Name ZapretId -ErrorAction SilentlyContinue
}

Describe 'Modul ZapretId' {
    It 'export <_>' -ForEach $script:Expected {
        $script:Exported | Should -Contain $_
    }

    It 'semua fungsi export pakai verb resmi PowerShell' {
        $approved = @(Get-Verb | ForEach-Object Verb)
        $bad = @($script:Exported | Where-Object { $approved -notcontains ($_ -split '-')[0] })
        $bad | Should -BeNullOrEmpty
    }

    It 'semua fungsi export bernama Verb-Zid*' {
        @($script:Exported | Where-Object { $_ -notlike '*-Zid*' }) | Should -BeNullOrEmpty
    }
}

Describe 'Konvensi file kode: <Name>' -ForEach $script:CodeFiles {
    It 'ASCII-only' {
        @([IO.File]::ReadAllBytes($Path) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
    It 'pasang Set-StrictMode -Version Latest' {
        Get-Content -LiteralPath $Path -Raw | Should -Match 'Set-StrictMode -Version Latest'
    }
}

Describe 'Konvensi file test: <Name>' -ForEach $script:TestFiles {
    It 'ASCII-only' {
        @([IO.File]::ReadAllBytes($Path) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}
