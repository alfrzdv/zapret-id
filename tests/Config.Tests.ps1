# Config.Tests.ps1 -- config/*.json valid dan konsisten sama aturan CLAUDE.md 6-8.

BeforeDiscovery {
    $script:ConfigNames = @('doh-providers.json', 'presets.json', 'bundle.lock.json', 'block-signatures.json')

    # Data buat test -ForEach harus ada waktu discovery. Kalau file belum ada,
    # list-nya kosong dan test 'ada dan JSON valid' yang bakal gagal.
    $configDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'config'
    function Read-DiscoveryConfig([string]$Name) {
        $path = Join-Path $configDir $Name
        if (Test-Path -LiteralPath $path) { Get-Content -LiteralPath $path -Raw | ConvertFrom-Json }
    }
    $doh = Read-DiscoveryConfig 'doh-providers.json'
    $presets = Read-DiscoveryConfig 'presets.json'
    $script:DohProviders = if ($doh) { @($doh.providers) } else { @() }
    $script:PresetList = if ($presets) { @($presets.presets) } else { @() }
}

BeforeAll {
    $script:ConfigDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'config'
    function Read-TestConfig([string]$Name) {
        Get-Content -LiteralPath (Join-Path $script:ConfigDir $Name) -Raw -ErrorAction Stop | ConvertFrom-Json
    }
}

Describe 'config/<_>' -ForEach $script:ConfigNames {
    It 'ada dan JSON valid' {
        { Read-TestConfig $_ } | Should -Not -Throw
    }
}

Describe 'doh-providers.json' {
    BeforeAll { $script:Doh = Read-TestConfig 'doh-providers.json' }

    It 'default nunjuk ke provider yang ada' {
        @($script:Doh.providers.id) | Should -Contain $script:Doh.default
    }
    It 'default = cloudflare-security (ada filter malware)' {
        $script:Doh.default | Should -Be 'cloudflare-security'
    }
    It 'id unik' {
        $ids = @($script:Doh.providers.id)
        @($ids | Select-Object -Unique).Count | Should -Be $ids.Count
    }
    It '<_.id>: semua ipv4 valid' -ForEach $script:DohProviders {
        $_.ipv4.Count | Should -BeGreaterThan 0
        foreach ($ip in $_.ipv4) {
            $parsed = $null
            [ipaddress]::TryParse($ip, [ref]$parsed) | Should -BeTrue
            $parsed.AddressFamily | Should -Be 'InterNetwork'
        }
    }
    It '<_.id>: semua ipv6 valid' -ForEach $script:DohProviders {
        $_.ipv6.Count | Should -BeGreaterThan 0
        foreach ($ip in $_.ipv6) {
            $parsed = $null
            [ipaddress]::TryParse($ip, [ref]$parsed) | Should -BeTrue
            $parsed.AddressFamily | Should -Be 'InterNetworkV6'
        }
    }
    It '<_.id>: builtin pasti template null, non-builtin pasti https' -ForEach $script:DohProviders {
        if ($_.builtin) { $_.template | Should -BeNullOrEmpty }
        else { $_.template | Should -Match '^https://[^/]+/' }
    }
}

Describe 'presets.json' {
    BeforeAll { $script:Presets = (Read-TestConfig 'presets.json').presets }

    It 'id unik' {
        $ids = @($script:Presets.id)
        @($ids | Select-Object -Unique).Count | Should -Be $ids.Count
    }
    It '<_.id>: cuma bagian desync, scoping ditambah konverter' -ForEach $script:PresetList {
        $_.https | Should -Not -BeNullOrEmpty
        $all = '{0} {1}' -f $_.https, $_.http
        $all | Should -Not -Match '--(hostlist|filter-|wf-|new\b)'
    }
    It '<_.id>: maks 3 mode desync' -ForEach $script:PresetList {
        if ($_.https -match '--dpi-desync=(\S+)') {
            @($Matches[1] -split ',').Count | Should -BeLessOrEqual 3
        }
    }
}

Describe 'bundle.lock.json' {
    BeforeAll { $script:Lock = Read-TestConfig 'bundle.lock.json' }

    It 'semua entri files = SHA-256 hex, path relatif pakai /' {
        foreach ($entry in $script:Lock.files.PSObject.Properties) {
            $entry.Value | Should -Match '^[0-9a-f]{64}$' -Because $entry.Name
            $entry.Name | Should -Match '^[A-Za-z0-9_./-]+$' -Because $entry.Name
        }
    }
    It 'binary yang dipakai blockcheck ikut di-pin' {
        $names = @($script:Lock.files.PSObject.Properties.Name)
        foreach ($required in 'blockcheck/zapret/nfq/winws.exe', 'blockcheck/zapret/nfq/WinDivert64.sys', 'cygwin/bin/bash.exe') {
            $names | Should -Contain $required
        }
    }
    It 'repo = bol-van/zapret-win-bundle (CLAUDE.md 2 aturan 3)' {
        $script:Lock.repo | Should -Be 'bol-van/zapret-win-bundle'
    }
    It 'commit di-pin' {
        $script:Lock.commit | Should -Match '^[0-9a-f]{7,40}$'
    }
    It 'commitFull = SHA lengkap yang diawali commit pendek' {
        $script:Lock.commitFull | Should -Match '^[0-9a-f]{40}$'
        $script:Lock.commitFull.StartsWith($script:Lock.commit) | Should -BeTrue
    }
    It 'hash <_> = SHA-256 hex' -ForEach @(
        'zapret-winws/winws.exe', 'zapret-winws/winws2.exe', 'zapret-winws/WinDivert64.sys'
        'zapret-winws/WinDivert.dll', 'zapret-winws/cygwin1.dll'
    ) {
        $script:Lock.files.$_ | Should -Match '^[0-9a-f]{64}$'
    }
}
