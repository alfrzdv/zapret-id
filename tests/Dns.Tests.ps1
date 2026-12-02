# Dns.Tests.ps1 -- Pester 5. Lapisan murni Dns.ps1 (plan, path, laporan) + lapisan sistem
# pakai mock. NGGAK ada yang nyentuh DNS/registry/firewall beneran.

BeforeAll {
    foreach ($file in 'Ui', 'Log', 'Environment', 'Network', 'Dns') {
        . (Join-Path $PSScriptRoot "..\src\$file.ps1")
    }
    $script:Saved = @{ ZID_COLOR = $env:ZID_COLOR; ZID_ASCII = $env:ZID_ASCII; ZID_DATA_DIR = $env:ZID_DATA_DIR }
    $env:ZID_COLOR = 'none'
    $env:ZID_ASCII = '1'

    $script:Guid = '{83A5B5C7-56BE-4A03-A645-576F8C19E470}'
    $script:Base = "SYSTEM\CurrentControlSet\Services\Dnscache\InterfaceSpecificParameters\$script:Guid\DohInterfaceSettings"

    function Get-FakeState {
        param([string[]]$IPv4 = @('192.168.0.1'), [string[]]$IPv6 = @(), [bool]$IPv4Static = $false,
            [bool]$IPv6Static = $false, [bool]$IPv6Active = $false,
            [string]$NetworkHint = 'HINTRUMAH', [string]$NetworkName = 'rumah')
        [pscustomobject]@{
            InterfaceIndex = 15; InterfaceGuid = $script:Guid; InterfaceAlias = 'Wi-Fi'; Description = 'Realtek'
            IPv4 = $IPv4; IPv6 = $IPv6; IPv4Static = $IPv4Static; IPv6Static = $IPv6Static; IPv6Active = $IPv6Active
            NetworkHint = $NetworkHint; NetworkName = $NetworkName
        }
    }
    function Get-FakeDohEntry([string]$Address, [string]$Template, [bool]$Fallback = $false, [bool]$AutoUpgrade = $false) {
        [pscustomobject]@{ ServerAddress = $Address; DohTemplate = $Template; AllowFallbackToUdp = $Fallback; AutoUpgrade = $AutoUpgrade }
    }
    # Tabel bawaan Windows 11 (IPv4), template dibaca dari tabel, nggak di-hardcode di kode.
    function Get-FakeBuiltinTable {
        @(
            Get-FakeDohEntry -Address '1.1.1.1' -Template 'https://cloudflare-dns.com/dns-query'
            Get-FakeDohEntry -Address '1.0.0.1' -Template 'https://cloudflare-dns.com/dns-query'
            Get-FakeDohEntry -Address '9.9.9.9' -Template 'https://dns.quad9.net/dns-query'
            Get-FakeDohEntry -Address '149.112.112.112' -Template 'https://dns.quad9.net/dns-query'
        )
    }
    function Get-FakeFlagEntry([string]$Address, [long]$Flags, [string]$Template) {
        $values = [ordered]@{ DohFlags = [pscustomobject]@{ Kind = 'QWord'; Value = $Flags } }
        if ($Template) { $values.DohTemplate = [pscustomobject]@{ Kind = 'String'; Value = $Template } }
        [pscustomobject]@{ Family = 'Doh'; Address = $Address; Path = "$script:Base\Doh\$Address"; Values = [pscustomobject]$values }
    }
    function Get-FakeResolve([bool]$Ok = $true) {
        [pscustomobject]@{ Ok = $Ok; Name = 'example.com'; Address = $(if ($Ok) { '93.184.215.14' } else { '' }); Ms = 42; Error = $(if ($Ok) { '' } else { 'timeout' }) }
    }
}

AfterAll {
    $env:ZID_COLOR = $script:Saved.ZID_COLOR
    $env:ZID_ASCII = $script:Saved.ZID_ASCII
    $env:ZID_DATA_DIR = $script:Saved.ZID_DATA_DIR
}

Describe 'Get-ZidDohProvider' {
    It 'urutan sesuai config, default duluan' {
        $p = @(Get-ZidDohProvider)
        $p[0].id | Should -Be 'cloudflare-security'
        $p.Count | Should -Be 5
    }
    It '-Id milih satu provider' {
        (Get-ZidDohProvider -Id 'quad9').ipv4 | Should -Contain '149.112.112.112'
    }
    It 'id nggak dikenal -> error nyebut daftar id' {
        { Get-ZidDohProvider -Id 'opendns' } | Should -Throw '*cloudflare-security*'
    }
}

Describe 'ConvertTo-ZidDohProbeArgument' {
    It 'pin hostname template ke IP resolver, bukan lewat DNS ISP' {
        $a = ConvertTo-ZidDohProbeArgument -Template 'https://security.cloudflare-dns.com/dns-query' -Address '1.1.1.2'
        $a | Should -Contain '--doh-url'
        $a | Should -Contain 'https://security.cloudflare-dns.com/dns-query'
        $a | Should -Contain 'security.cloudflare-dns.com:443:1.1.1.2'
        $a[($a.IndexOf('--max-time') + 1)] | Should -Be '5'
    }
    It 'IPv6 di --resolve pakai kurung siku' {
        ConvertTo-ZidDohProbeArgument -Template 'https://dns.quad9.net/dns-query' -Address '2620:fe::fe' |
            Should -Contain 'dns.quad9.net:443:[2620:fe::fe]'
    }
}

Describe 'Get-ZidDohFlagPath' {
    It 'IPv4 -> ...\Doh\alamat' {
        Get-ZidDohFlagPath -InterfaceGuid $script:Guid -Address '1.1.1.2' | Should -Be "$script:Base\Doh\1.1.1.2"
    }
    It 'IPv6 -> ...\Doh6\alamat kanonik' {
        Get-ZidDohFlagPath -InterfaceGuid $script:Guid -Address '2606:4700:4700:0:0:0:0:1112' |
            Should -Be "$script:Base\Doh6\2606:4700:4700::1112"
    }
}

Describe 'Resolve-ZidDohTemplate' {
    It 'provider non-bawaan pakai template config' {
        $map = Resolve-ZidDohTemplate -Provider (Get-ZidDohProvider -Id 'cloudflare-security') -DohTable @() -IncludeIPv6 $false
        $map['1.1.1.2'] | Should -Be 'https://security.cloudflare-dns.com/dns-query'
        $map.Count | Should -Be 2
    }
    It 'provider bawaan ambil template dari tabel Windows' {
        $map = Resolve-ZidDohTemplate -Provider (Get-ZidDohProvider -Id 'quad9') -DohTable (Get-FakeBuiltinTable) -IncludeIPv6 $false
        $map['149.112.112.112'] | Should -Be 'https://dns.quad9.net/dns-query'
    }
    It 'bawaan tapi IPv4 nggak ada di tabel -> error' {
        { Resolve-ZidDohTemplate -Provider (Get-ZidDohProvider -Id 'google') -DohTable (Get-FakeBuiltinTable) -IncludeIPv6 $false } |
            Should -Throw '*8.8.8.8*'
    }
    It 'bawaan, IPv6 nggak ada di tabel -> IPv6 dilewatin, bukan error' {
        $map = Resolve-ZidDohTemplate -Provider (Get-ZidDohProvider -Id 'quad9') -DohTable (Get-FakeBuiltinTable) -IncludeIPv6 $true
        $map.Keys | Should -Not -Contain '2620:fe::fe'
        $map.Count | Should -Be 2
    }
    It 'IncludeIPv6 -> alamat IPv6 provider non-bawaan ikut' {
        $map = Resolve-ZidDohTemplate -Provider (Get-ZidDohProvider -Id 'cloudflare-security') -DohTable @() -IncludeIPv6 $true
        $map.Count | Should -Be 4
    }
}

Describe 'ConvertTo-ZidDnsApplyPlan' {
    BeforeAll {
        function Get-Plan([string]$Id, [object[]]$Table = @(), [bool]$IncludeIPv6 = $false) {
            $provider = Get-ZidDohProvider -Id $Id
            $map = Resolve-ZidDohTemplate -Provider $provider -DohTable $Table -IncludeIPv6 $IncludeIPv6
            @(ConvertTo-ZidDnsApplyPlan -Adapter (Get-FakeState) -Provider $provider -Template $map -DohTable $Table)
        }
    }
    It 'provider non-bawaan baru -> Add server doh (fallback mati, autoupgrade nyala)' {
        $add = @(Get-Plan -Id 'cloudflare-security' | Where-Object Kind -EQ 'AddDohServer')
        $add.Count | Should -Be 2
        $add | ForEach-Object {
            $_.AllowFallbackToUdp | Should -BeFalse
            $_.AutoUpgrade | Should -BeTrue
            $_.Template | Should -Be 'https://security.cloudflare-dns.com/dns-query'
        }
    }
    It 'server udah ada di tabel -> Set (bukan Add), tetap kirim ketiga parameter' {
        $set = @(Get-Plan -Id 'quad9' -Table (Get-FakeBuiltinTable) | Where-Object Kind -EQ 'SetDohServer')
        $set.Count | Should -Be 2
        $set[0].PSObject.Properties.Name | Should -Contain 'AllowFallbackToUdp'
        $set[0].PSObject.Properties.Name | Should -Contain 'AutoUpgrade'
        $set[0].Template | Should -Be 'https://dns.quad9.net/dns-query'
    }
    It 'adapter diarahin ke IPv4 provider' {
        $dns = Get-Plan -Id 'cloudflare-security' | Where-Object Kind -EQ 'SetAdapterDns'
        $dns.InterfaceIndex | Should -Be 15
        $dns.Addresses | Should -Be @('1.1.1.2', '1.0.0.2')
    }
    It 'DohFlags lama adapter dihapus dulu, baru ditulis ulang' {
        $plan = Get-Plan -Id 'cloudflare-security'
        $kinds = @($plan.Kind)
        $kinds.IndexOf('RemoveRegistryTree') | Should -BeLessThan $kinds.IndexOf('WriteRegistryKey')
        ($plan | Where-Object Kind -EQ 'RemoveRegistryTree').Path | Should -Be $script:Base
    }
    It 'non-bawaan -> DohFlags=2 + DohTemplate (manual, biar nggak ditimpa DDR)' {
        $write = @(Get-Plan -Id 'adguard' | Where-Object Kind -EQ 'WriteRegistryKey')
        $write.Count | Should -Be 2
        $write[0].Path | Should -Be "$script:Base\Doh\94.140.14.14"
        $write[0].Values.DohFlags.Kind | Should -Be 'QWord'
        $write[0].Values.DohFlags.Value | Should -Be 2
        $write[0].Values.DohTemplate.Value | Should -Be 'https://dns.adguard-dns.com/dns-query'
    }
    It 'bawaan -> DohFlags=1 tanpa DohTemplate' {
        $write = @(Get-Plan -Id 'quad9' -Table (Get-FakeBuiltinTable) | Where-Object Kind -EQ 'WriteRegistryKey')
        $write[0].Values.DohFlags.Value | Should -Be 1
        $write[0].Values.PSObject.Properties.Name | Should -Not -Contain 'DohTemplate'
    }
    It 'IPv6 ikut -> adapter dapet IPv6 juga, flag di Doh6' {
        $plan = Get-Plan -Id 'cloudflare-security' -IncludeIPv6 $true
        ($plan | Where-Object Kind -EQ 'SetAdapterDns').Addresses | Should -Contain '2606:4700:4700::1112'
        @($plan | Where-Object { $_.Kind -eq 'WriteRegistryKey' -and $_.Path -like '*\Doh6\*' }).Count | Should -Be 2
    }
    It 'diakhiri flush cache' {
        (Get-Plan -Id 'cloudflare-security')[-1].Kind | Should -Be 'ClearCache'
    }
    It 'tiap aksi punya Target + Description buat -WhatIf' {
        Get-Plan -Id 'cloudflare-security' | ForEach-Object {
            $_.Target | Should -Not -BeNullOrEmpty
            $_.Description | Should -Not -BeNullOrEmpty
        }
    }
}

Describe 'ConvertTo-ZidDnsRestorePlan' {
    BeforeAll {
        function Get-FakeBackup {
            param([bool]$IPv4Static = $false, [object[]]$DohServers = (Get-FakeBuiltinTable), [object[]]$Flags = @())
            [pscustomobject]@{
                version = 1; createdAt = '2026-12-01T10:00:00+07:00'; dohServers = $DohServers
                adapters = @([pscustomobject]@{
                        InterfaceIndex = 15; InterfaceGuid = $script:Guid; InterfaceAlias = 'Wi-Fi'
                        IPv4 = @('192.168.0.1'); IPv6 = @(); IPv4Static = $IPv4Static; IPv6Static = $false
                        DohFlags = $Flags
                    })
            }
        }
    }
    It 'DHCP -> reset adapter, tanpa set static' {
        $plan = @(ConvertTo-ZidDnsRestorePlan -Backup (Get-FakeBackup) -DohTable (Get-FakeBuiltinTable))
        @($plan.Kind) | Should -Contain 'ResetAdapterDns'
        @($plan.Kind) | Should -Not -Contain 'SetAdapterDns'
    }
    It 'static IPv4 -> reset dulu, terus set server lama' {
        $plan = @(ConvertTo-ZidDnsRestorePlan -Backup (Get-FakeBackup -IPv4Static $true) -DohTable (Get-FakeBuiltinTable))
        $kinds = @($plan.Kind)
        $kinds.IndexOf('ResetAdapterDns') | Should -BeLessThan $kinds.IndexOf('SetAdapterDns')
        ($plan | Where-Object Kind -EQ 'SetAdapterDns').Addresses | Should -Be @('192.168.0.1')
    }
    It 'server doh yang ditambah zid -> dihapus' {
        $now = @(Get-FakeBuiltinTable) + @(Get-FakeDohEntry -Address '1.1.1.2' -Template 'https://security.cloudflare-dns.com/dns-query')
        $remove = @(ConvertTo-ZidDnsRestorePlan -Backup (Get-FakeBackup) -DohTable $now | Where-Object Kind -EQ 'RemoveDohServer')
        @($remove | ForEach-Object Address) | Should -Be @('1.1.1.2')
    }
    It 'server bawaan yang flag-nya diubah -> dibalikin ke nilai asli' {
        $now = @(Get-FakeBuiltinTable)
        $now[2] = Get-FakeDohEntry -Address '9.9.9.9' -Template 'https://dns.quad9.net/dns-query' -AutoUpgrade $true
        $set = @(ConvertTo-ZidDnsRestorePlan -Backup (Get-FakeBackup) -DohTable $now | Where-Object Kind -EQ 'SetDohServer')
        @($set | ForEach-Object Address) | Should -Be @('9.9.9.9')
        $set[0].AutoUpgrade | Should -BeFalse
        $set[0].AllowFallbackToUdp | Should -BeFalse
    }
    It 'server di backup yang hilang -> ditambah lagi' {
        $now = @(Get-FakeBuiltinTable | Where-Object ServerAddress -NE '1.0.0.1')
        @(ConvertTo-ZidDnsRestorePlan -Backup (Get-FakeBackup) -DohTable $now | Where-Object Kind -EQ 'AddDohServer' | ForEach-Object Address) |
            Should -Be '1.0.0.1'
    }
    It 'tabel nggak berubah -> nggak ada aksi tabel doh' {
        $plan = @(ConvertTo-ZidDnsRestorePlan -Backup (Get-FakeBackup) -DohTable (Get-FakeBuiltinTable))
        @($plan | Where-Object Kind -In 'AddDohServer', 'SetDohServer', 'RemoveDohServer') | Should -BeNullOrEmpty
    }
    It 'DohFlags adapter dihapus lalu snapshot asli ditulis ulang' {
        $flag = Get-FakeFlagEntry -Address '1.1.1.1' -Flags 1
        $plan = @(ConvertTo-ZidDnsRestorePlan -Backup (Get-FakeBackup -Flags @($flag)) -DohTable (Get-FakeBuiltinTable))
        $kinds = @($plan.Kind)
        $kinds.IndexOf('RemoveRegistryTree') | Should -BeLessThan $kinds.IndexOf('WriteRegistryKey')
        ($plan | Where-Object Kind -EQ 'WriteRegistryKey').Path | Should -Be "$script:Base\Doh\1.1.1.1"
    }
    It 'diakhiri flush cache' {
        (@(ConvertTo-ZidDnsRestorePlan -Backup (Get-FakeBackup) -DohTable (Get-FakeBuiltinTable)))[-1].Kind | Should -Be 'ClearCache'
    }
}

Describe 'ConvertTo-ZidRegistryValue' {
    It 'QWord dari JSON -> long' { (ConvertTo-ZidRegistryValue -Kind 'QWord' -Value 2) | Should -BeOfType [long] }
    It 'DWord > int32 max tetap muat' { ConvertTo-ZidRegistryValue -Kind 'DWord' -Value 4294967295 | Should -Be -1 }
    It 'Binary dari base64' { (ConvertTo-ZidRegistryValue -Kind 'Binary' -Value 'AQI=') | Should -Be @(1, 2) }
    It 'MultiString -> string[]' { (ConvertTo-ZidRegistryValue -Kind 'MultiString' -Value @('a', 'b')).Count | Should -Be 2 }
    It 'kind aneh -> error' { { ConvertTo-ZidRegistryValue -Kind 'None' -Value 1 } | Should -Throw }
}

Describe 'Get-ZidDnsStatusReport' {
    BeforeAll {
        function Get-Status {
            param($State = (Get-FakeState), $Table = (Get-FakeBuiltinTable), $Flag = @(), $Backup = $null, $Resolve = (Get-FakeResolve))
            @(Get-ZidDnsStatusReport -Adapter $State -DohTable $Table -DohFlag $Flag -Provider @(Get-ZidDohProvider) -Backup $Backup -Resolve $Resolve)
        }
        $script:SecTemplate = 'https://security.cloudflare-dns.com/dns-query'
        $script:SecState = Get-FakeState -IPv4 @('1.1.1.2', '1.0.0.2') -IPv4Static $true
        $script:SecTable = @(Get-FakeBuiltinTable) + @(
            Get-FakeDohEntry -Address '1.1.1.2' -Template $script:SecTemplate -AutoUpgrade $true
            Get-FakeDohEntry -Address '1.0.0.2' -Template $script:SecTemplate -AutoUpgrade $true
        )
        $script:SecFlags = @(
            Get-FakeFlagEntry -Address '1.1.1.2' -Flags 2 -Template $script:SecTemplate
            Get-FakeFlagEntry -Address '1.0.0.2' -Flags 2 -Template $script:SecTemplate
        )
    }
    It 'DNS dari DHCP, belum ada DoH -> Info + lanjut dns on' {
        $line = Get-Status | Where-Object Text -Match 'doh mati'
        $line.Status | Should -Be 'Info'
        ($line.Detail -join ' ') | Should -Match '192\.168\.0\.1'
        ($line.Detail -join ' ') | Should -Match 'dhcp'
        $line.Next | Should -Be '.\zid.ps1 dns on'
    }
    It 'DoH lengkap -> Ok nyebut provider' {
        $line = Get-Status -State $script:SecState -Table $script:SecTable -Flag $script:SecFlags | Where-Object Text -Match 'doh'
        $line.Status | Should -Be 'Ok'
        ($line.Detail -join ' ') | Should -Match 'cloudflare-security'
    }
    It 'server udah diarahin tapi DohFlags belum -> Warn' {
        (Get-Status -State $script:SecState -Table $script:SecTable -Flag @() | Where-Object Text -Match 'doh').Status | Should -Be 'Warn'
    }
    It 'fallback udp nyala -> Warn nggak strict' {
        $table = @(Get-FakeBuiltinTable) + @(
            Get-FakeDohEntry -Address '1.1.1.2' -Template $script:SecTemplate -Fallback $true
            Get-FakeDohEntry -Address '1.0.0.2' -Template $script:SecTemplate
        )
        $line = Get-Status -State $script:SecState -Table $table -Flag $script:SecFlags | Where-Object Text -Match 'fallback'
        $line.Status | Should -Be 'Warn'
    }
    It 'tabel doh nggak kebaca -> tetap jalan, ada Info' {
        @(Get-Status -State $script:SecState -Table $null -Flag $script:SecFlags | Where-Object Text -Match 'tabel doh').Status | Should -Be 'Info'
    }
    It 'resolve gagal -> Fail' {
        (Get-Status -Resolve (Get-FakeResolve -Ok $false) | Where-Object Section -EQ 'uji').Status | Should -Be 'Fail'
    }
    It 'backup belum di-restore -> Info nyuruh dns off' {
        $backup = [pscustomobject]@{ createdAt = '2026-12-01T10:00:00+07:00'; adapters = @() }
        ((Get-Status -Backup $backup | Where-Object Text -Match 'backup').Detail -join ' ') | Should -Match 'dns off'
    }
}

Describe 'ConvertTo-ZidDnsSnapshotText' {
    BeforeAll {
        $script:Snap = (ConvertTo-ZidDnsSnapshotText -InterfaceAlias 'Wi-Fi' -DohTable (Get-FakeBuiltinTable) `
                -NetshIPv4 @('Configuration for interface "Wi-Fi"', '    DNS servers configured through DHCP:  192.168.0.1') -NetshIPv6 @('ipv6 kosong')) -join "`n"
    }
    It 'nyebut zid dns off sebagai cara utama' { $script:Snap | Should -Match 'zid\.ps1 dns off' }
    It 'kasih perintah manual balikin dns adapter ke dhcp' {
        $script:Snap | Should -Match ([regex]::Escape('netsh interface ip set dnsservers name="Wi-Fi" source=dhcp'))
    }
    It 'isi output netsh ikut' { $script:Snap | Should -Match 'configured through DHCP:  192\.168\.0\.1' }
    It 'tabel doh ikut, satu baris per server' { $script:Snap | Should -Match '149\.112\.112\.112 .*dns\.quad9\.net' }
    It 'REGRESI 2026-12-01: output netsh asli ada baris kosong -> nggak error' {
        $netsh = @('', 'Configuration for interface "Wi-Fi"', '    DNS servers configured through DHCP:  192.168.0.1', '    Register with which suffix:           Primary only', '')
        { ConvertTo-ZidDnsSnapshotText -InterfaceAlias 'Wi-Fi' -DohTable @() -NetshIPv4 $netsh -NetshIPv6 @('') } | Should -Not -Throw
    }
}

Describe 'Get-ZidBrowserDohHint' {
    It 'nyebut edge, chrome, firefox masing-masing, plus template' {
        $lines = @(Get-ZidBrowserDohHint -Template 'https://security.cloudflare-dns.com/dns-query')
        foreach ($browser in 'edge', 'chrome', 'firefox') {
            @($lines | Where-Object { $_ -match "^${browser}: .*security\.cloudflare-dns\.com" }).Count | Should -Be 1 -Because $browser
        }
    }
}

# ============================================================================ lapisan sistem (mock)

Describe 'Registry helper (round-trip beneran di HKCU, bukan HKLM)' {
    BeforeAll {
        $script:Hive = [Microsoft.Win32.Registry]::CurrentUser
        $script:TestRoot = 'Software\zapret-id-test-' + [guid]::NewGuid().ToString('N')
        $script:Settings = "$script:TestRoot\DohInterfaceSettings"
    }
    AfterAll {
        $script:Hive.DeleteSubKeyTree($script:TestRoot, $false)
    }
    It 'tulis Doh + Doh6 (key ber-titik-dua), snapshot baca balik persis' {
        $v4 = [pscustomobject]@{
            DohFlags    = [pscustomobject]@{ Kind = 'QWord'; Value = [long]2 }
            DohTemplate = [pscustomobject]@{ Kind = 'String'; Value = 'https://security.cloudflare-dns.com/dns-query' }
        }
        $v6 = [pscustomobject]@{ DohFlags = [pscustomobject]@{ Kind = 'QWord'; Value = [long]1 } }
        Write-ZidRegistryKey -Path "$script:Settings\Doh\1.1.1.2" -Values $v4 -Hive $script:Hive
        Write-ZidRegistryKey -Path "$script:Settings\Doh6\2606:4700:4700::1112" -Values $v6 -Hive $script:Hive

        $snap = @(Get-ZidDohFlagSnapshot -SettingsPath $script:Settings -Hive $script:Hive)
        $snap.Count | Should -Be 2
        $a = $snap | Where-Object Family -EQ 'Doh'
        $a.Address | Should -Be '1.1.1.2'
        $a.Values.DohFlags.Kind | Should -Be 'QWord'
        $a.Values.DohFlags.Value | Should -Be 2
        $a.Values.DohTemplate.Value | Should -Be 'https://security.cloudflare-dns.com/dns-query'
        ($snap | Where-Object Family -EQ 'Doh6').Address | Should -Be '2606:4700:4700::1112'
    }
    It 'snapshot -> JSON -> tulis ulang -> snapshot sama (jalur restore)' {
        $before = @(Get-ZidDohFlagSnapshot -SettingsPath $script:Settings -Hive $script:Hive)
        $json = $before | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        Remove-ZidRegistryTree -Path $script:Settings -Hive $script:Hive
        foreach ($entry in @($json)) { Write-ZidRegistryKey -Path $entry.Path -Values $entry.Values -Hive $script:Hive }
        $after = @(Get-ZidDohFlagSnapshot -SettingsPath $script:Settings -Hive $script:Hive)
        ($after | ConvertTo-Json -Depth 8) | Should -Be ($before | ConvertTo-Json -Depth 8)
        $kind = $script:Hive.OpenSubKey("$script:Settings\Doh\1.1.1.2").GetValueKind('DohFlags')
        [string]$kind | Should -Be 'QWord'
    }
    It 'hapus tree -> snapshot kosong; hapus yang udah nggak ada -> aman' {
        Remove-ZidRegistryTree -Path $script:Settings -Hive $script:Hive
        @(Get-ZidDohFlagSnapshot -SettingsPath $script:Settings -Hive $script:Hive) | Should -BeNullOrEmpty
        { Remove-ZidRegistryTree -Path $script:Settings -Hive $script:Hive } | Should -Not -Throw
    }
    It '-WhatIf nggak nulis' {
        Write-ZidRegistryKey -Path "$script:Settings\Doh\9.9.9.9" -Values ([pscustomobject]@{ DohFlags = [pscustomobject]@{ Kind = 'QWord'; Value = 1 } }) -Hive $script:Hive -WhatIf
        $script:Hive.OpenSubKey("$script:Settings\Doh\9.9.9.9") | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-ZidDnsAction' {
    BeforeAll {
        Mock Add-DnsClientDohServerAddress { }
        Mock Set-DnsClientDohServerAddress { }
        Mock Remove-DnsClientDohServerAddress { }
        Mock Set-DnsClientServerAddress { }
        Mock Clear-DnsClientCache { }
        Mock Write-ZidRegistryKey { }
        Mock Remove-ZidRegistryTree { }
        Mock Resolve-ZidInterfaceIndex { 42 }
        Mock Write-ZidLog { }
        $script:Plan = @(ConvertTo-ZidDnsApplyPlan -Adapter (Get-FakeState) -Provider (Get-ZidDohProvider -Id 'cloudflare-security') `
                -Template (Resolve-ZidDohTemplate -Provider (Get-ZidDohProvider -Id 'cloudflare-security') -DohTable @() -IncludeIPv6 $false) -DohTable @())
    }
    It 'Add doh server bawa template + fallback mati + autoupgrade nyala' {
        Invoke-ZidDnsAction -Action $script:Plan
        Should -Invoke Add-DnsClientDohServerAddress -Times 2 -Exactly -ParameterFilter {
            $DohTemplate -eq 'https://security.cloudflare-dns.com/dns-query' -and $AllowFallbackToUdp -eq $false -and $AutoUpgrade -eq $true
        }
    }
    It 'adapter diarahin pakai ifIndex hasil lookup GUID (ifIndex bisa berubah)' {
        Invoke-ZidDnsAction -Action $script:Plan
        Should -Invoke Set-DnsClientServerAddress -ParameterFilter { $InterfaceIndex -eq 42 -and ($ServerAddresses -join ',') -eq '1.1.1.2,1.0.0.2' }
    }
    It 'registry & flush ikut dieksekusi' {
        Invoke-ZidDnsAction -Action $script:Plan
        Should -Invoke Remove-ZidRegistryTree -Times 1 -Exactly
        Should -Invoke Write-ZidRegistryKey -Times 2 -Exactly
        Should -Invoke Clear-DnsClientCache -Times 1 -Exactly
    }
    It 'Set doh server tetap kirim ketiga parameter' {
        $action = [pscustomobject]@{ Kind = 'SetDohServer'; Target = 't'; Description = 'd'; Address = '9.9.9.9'
            Template = 'https://dns.quad9.net/dns-query'; AllowFallbackToUdp = $false; AutoUpgrade = $true }
        Invoke-ZidDnsAction -Action @($action)
        Should -Invoke Set-DnsClientDohServerAddress -ParameterFilter {
            $PesterBoundParameters.ContainsKey('DohTemplate') -and $PesterBoundParameters.ContainsKey('AllowFallbackToUdp') -and $PesterBoundParameters.ContainsKey('AutoUpgrade')
        }
    }
    It 'Reset adapter pakai -ResetServerAddresses' {
        Invoke-ZidDnsAction -Action @([pscustomobject]@{ Kind = 'ResetAdapterDns'; Target = 't'; Description = 'd'; InterfaceIndex = 15; InterfaceGuid = $script:Guid })
        Should -Invoke Set-DnsClientServerAddress -ParameterFilter { $ResetServerAddresses }
    }
    It 'Remove doh server tanpa prompt konfirmasi' {
        Invoke-ZidDnsAction -Action @([pscustomobject]@{ Kind = 'RemoveDohServer'; Target = 't'; Description = 'd'; Address = '1.1.1.2' })
        Should -Invoke Remove-DnsClientDohServerAddress -ParameterFilter { $ServerAddress -eq '1.1.1.2' -and $Confirm -eq $false }
    }
    It '-WhatIf -> nggak ada cmdlet sistem yang kepanggil' {
        Invoke-ZidDnsAction -Action $script:Plan -WhatIf
        Should -Invoke Add-DnsClientDohServerAddress -Times 0 -Exactly
        Should -Invoke Set-DnsClientServerAddress -Times 0 -Exactly
        Should -Invoke Write-ZidRegistryKey -Times 0 -Exactly
        Should -Invoke Remove-ZidRegistryTree -Times 0 -Exactly
    }
    It 'kind nggak dikenal -> error' {
        { Invoke-ZidDnsAction -Action @([pscustomobject]@{ Kind = 'Format'; Target = 't'; Description = 'd' }) } | Should -Throw '*Format*'
    }
}

Describe 'Test-ZidDoh' {
    It 'curl exit 0 + http 200 -> tembus' {
        Mock Invoke-ZidCurl { [pscustomobject]@{ ExitCode = 0; Output = '200' } }
        Test-ZidDoh -Template 'https://dns.quad9.net/dns-query' -Address '9.9.9.9' | Should -BeTrue
    }
    It 'curl timeout -> nggak tembus' {
        Mock Invoke-ZidCurl { [pscustomobject]@{ ExitCode = 28; Output = 'curl: (28) Resolving timed out' } }
        Test-ZidDoh -Template 'https://dns.quad9.net/dns-query' -Address '9.9.9.9' | Should -BeFalse
    }
    It 'curl exit 0 tapi kode 000 -> nggak tembus' {
        Mock Invoke-ZidCurl { [pscustomobject]@{ ExitCode = 0; Output = '000' } }
        Test-ZidDoh -Template 'https://dns.quad9.net/dns-query' -Address '9.9.9.9' | Should -BeFalse
    }
    It 'argumen yang dikirim ke curl = hasil ConvertTo-ZidDohProbeArgument' {
        Mock Invoke-ZidCurl { [pscustomobject]@{ ExitCode = 0; Output = '200' } }
        Test-ZidDoh -Template 'https://dns.quad9.net/dns-query' -Address '9.9.9.9' | Out-Null
        Should -Invoke Invoke-ZidCurl -ParameterFilter { $Argument -contains 'dns.quad9.net:443:9.9.9.9' }
    }
}

Describe 'Test-ZidDnsStrict' {
    BeforeAll {
        Mock Get-NetConnectionProfile { [pscustomobject]@{ NetworkCategory = 'Public' } }
        Mock Get-NetFirewallRule { }
        Mock Remove-NetFirewallRule { }
        Mock New-NetFirewallRule { }
        Mock Clear-DnsClientCache { }
    }
    It 'firewall nyala -> 2 rule (udp+tcp 53) dipasang, resolve, rule dihapus' {
        Mock Get-NetFirewallProfile { [pscustomobject]@{ Name = 'Public'; Enabled = 'True' } }
        Mock Test-ZidDnsResolve { Get-FakeResolve }
        $r = Test-ZidDnsStrict -Adapter (Get-FakeState)
        $r.Strict | Should -BeTrue
        $r.Ok | Should -BeTrue
        Should -Invoke New-NetFirewallRule -Times 2 -Exactly -ParameterFilter { $RemotePort -eq 53 -and $Direction -eq 'Outbound' -and $Action -eq 'Block' }
        Should -Invoke Remove-NetFirewallRule -Times 2 -Exactly -ParameterFilter { $Name -like 'zapret-id-dnsverify-*' }
    }
    It 'resolve error -> rule tetap dihapus' {
        Mock Get-NetFirewallProfile { [pscustomobject]@{ Name = 'Public'; Enabled = 'True' } }
        Mock Test-ZidDnsResolve { throw 'meledak' }
        { Test-ZidDnsStrict -Adapter (Get-FakeState) } | Should -Throw
        Should -Invoke Remove-NetFirewallRule -Times 2 -Exactly -ParameterFilter { $Name -like 'zapret-id-dnsverify-*' }
    }
    It 'firewall profil mati -> nggak strict, nggak pasang rule' {
        Mock Get-NetFirewallProfile { [pscustomobject]@{ Name = 'Public'; Enabled = 'False' } }
        Mock Test-ZidDnsResolve { Get-FakeResolve }
        $r = Test-ZidDnsStrict -Adapter (Get-FakeState)
        $r.Strict | Should -BeFalse
        $r.Reason | Should -Match 'firewall'
        Should -Invoke New-NetFirewallRule -Times 0 -Exactly
    }
}

Describe 'Test-ZidProviderDns' {
    BeforeAll {
        $script:Providers = @(
            [pscustomobject]@{ id = 'cloudflare-security'; ipv4 = @('1.1.1.2', '1.0.0.2'); ipv6 = @('2606:4700:4700::1112', '2606:4700:4700::1002') }
            [pscustomobject]@{ id = 'quad9'; ipv4 = @('9.9.9.9', '149.112.112.112'); ipv6 = @('2620:fe::fe') }
        )
    }
    It 'semua alamat IP provider -> true' {
        Test-ZidProviderDns -Address @('1.1.1.2', '1.0.0.2') -Provider $script:Providers | Should -BeTrue
    }
    It 'IPv6 nggak dikompres tetap kebaca' {
        Test-ZidProviderDns -Address @('2606:4700:4700:0:0:0:0:1112') -Provider $script:Providers | Should -BeTrue
    }
    It 'campur alamat lain -> false' {
        Test-ZidProviderDns -Address @('1.1.1.2', '192.168.1.53') -Provider $script:Providers | Should -BeFalse
    }
    It 'kosong -> false' {
        Test-ZidProviderDns -Address @() -Provider $script:Providers | Should -BeFalse
    }
}

Describe 'Backup-ZidDnsState' {
    BeforeEach {
        $env:ZID_DATA_DIR = Join-Path $TestDrive ('data-' + [guid]::NewGuid().ToString('N'))
        Mock Get-ZidDohFlagSnapshot { Get-FakeFlagEntry -Address '1.1.1.1' -Flags 1 }
        Mock Export-ZidDnsDiagnostic { }
        Mock Write-ZidLog { }
        $script:File = Join-Path $env:ZID_DATA_DIR 'backup\dns-backup.json'
    }
    It 'pertama kali -> file backup berisi adapter, tabel doh, DohFlags' {
        Backup-ZidDnsState -Adapter (Get-FakeState) -DohTable (Get-FakeBuiltinTable) | Out-Null
        $b = Get-Content -LiteralPath $script:File -Raw | ConvertFrom-Json
        @($b.adapters).Count | Should -Be 1
        $b.adapters[0].InterfaceGuid | Should -Be $script:Guid
        @($b.dohServers).Count | Should -Be 4
        $b.dohFlags[0].InterfaceGuid | Should -Be $script:Guid
        $b.dohFlags[0].Entries[0].Values.DohFlags.Value | Should -Be 1
        Should -Invoke Export-ZidDnsDiagnostic -Times 1 -Exactly -ParameterFilter { $InterfaceAlias -eq 'Wi-Fi' -and @($DohTable).Count -eq 4 }
    }
    It 'BUG 2026-12-01: snapshot DohFlags diambil SEKALI per adapter (jaringan kedua nggak nimpa yang asli)' {
        Backup-ZidDnsState -Adapter (Get-FakeState) -DohTable (Get-FakeBuiltinTable) | Out-Null
        Mock Get-ZidDohFlagSnapshot { Get-FakeFlagEntry -Address '1.1.1.2' -Flags 2 -Template 'https://security.cloudflare-dns.com/dns-query' }
        Backup-ZidDnsState -Adapter (Get-FakeState -NetworkHint 'HINTHOTSPOT' -NetworkName 'hotspot') -DohTable (Get-FakeBuiltinTable) | Out-Null
        $b = Get-Content -LiteralPath $script:File -Raw | ConvertFrom-Json
        @($b.dohFlags).Count | Should -Be 1
        $b.dohFlags[0].Entries[0].Address | Should -Be '1.1.1.1'
    }
    It 'backup yang belum di-restore NGGAK ditimpa' {
        Backup-ZidDnsState -Adapter (Get-FakeState) -DohTable (Get-FakeBuiltinTable) | Out-Null
        $first = Get-Content -LiteralPath $script:File -Raw
        Start-Sleep -Milliseconds 20
        Backup-ZidDnsState -Adapter (Get-FakeState -IPv4 @('1.1.1.2')) -DohTable @() | Out-Null
        Get-Content -LiteralPath $script:File -Raw | Should -BeExactly $first
    }
    It 'adapter lain -> di-append, adapter lama tetap' {
        Backup-ZidDnsState -Adapter (Get-FakeState) -DohTable (Get-FakeBuiltinTable) | Out-Null
        $other = Get-FakeState
        $other.InterfaceGuid = '{11111111-1111-1111-1111-111111111111}'
        $other.InterfaceAlias = 'Ethernet'
        Backup-ZidDnsState -Adapter $other -DohTable (Get-FakeBuiltinTable) | Out-Null
        $b = Get-Content -LiteralPath $script:File -Raw | ConvertFrom-Json
        @($b.adapters | ForEach-Object InterfaceAlias) | Should -Be @('Wi-Fi', 'Ethernet')
    }
    It 'BUG 2026-12-01: jaringan lain di adapter yang sama -> di-append (DNS Wi-Fi itu per jaringan)' {
        Backup-ZidDnsState -Adapter (Get-FakeState) -DohTable (Get-FakeBuiltinTable) | Out-Null
        Backup-ZidDnsState -Adapter (Get-FakeState -IPv4 @('172.20.10.1') -NetworkHint 'HINTHOTSPOT' -NetworkName 'hotspot') -DohTable (Get-FakeBuiltinTable) | Out-Null
        $b = Get-Content -LiteralPath $script:File -Raw | ConvertFrom-Json
        @($b.adapters | ForEach-Object NetworkHint) | Should -Be @('HINTRUMAH', 'HINTHOTSPOT')
        @($b.adapters | ForEach-Object NetworkName) | Should -Be @('rumah', 'hotspot')
    }
    It 'BUG 2026-12-01 (mesin asli): DNS static zid kebawa ke jaringan baru -> dicatat DHCP' {
        Backup-ZidDnsState -Adapter (Get-FakeState) -DohTable (Get-FakeBuiltinTable) | Out-Null
        $carried = Get-FakeState -IPv4 @('1.1.1.2', '1.0.0.2') -IPv4Static $true -NetworkHint 'HINT5G' -NetworkName 'rumah 5g'
        Backup-ZidDnsState -Adapter $carried -DohTable (Get-FakeBuiltinTable) | Out-Null
        $b = Get-Content -LiteralPath $script:File -Raw | ConvertFrom-Json
        $b.adapters[1].IPv4Static | Should -BeFalse
        @($b.adapters[1].CarriedOver) | Should -Be @('IPv4')
        Should -Invoke Write-ZidLog -ParameterFilter { $Level -eq 'Warn' -and $Message -match 'kebawa' }
        $partial = $b.PSObject.Copy()
        $partial.adapters = @($b.adapters[1])
        $plan = @(ConvertTo-ZidDnsRestorePlan -Backup $partial -DohTable @() -IncludeGlobal $false)
        @($plan | Where-Object Kind -EQ 'SetAdapterDns').Count | Should -Be 0
        @($plan | Where-Object Kind -EQ 'ResetAdapterDns').Count | Should -Be 1
    }
    It 'DNS static IP provider di backup pertama -> tetap static (setelan user sendiri)' {
        Backup-ZidDnsState -Adapter (Get-FakeState -IPv4 @('1.1.1.2') -IPv4Static $true) -DohTable (Get-FakeBuiltinTable) | Out-Null
        $b = Get-Content -LiteralPath $script:File -Raw | ConvertFrom-Json
        $b.adapters[0].IPv4Static | Should -BeTrue
        @($b.adapters[0].CarriedOver).Count | Should -Be 0
    }
    It 'DNS static campur alamat lain di jaringan kedua -> tetap static' {
        Backup-ZidDnsState -Adapter (Get-FakeState) -DohTable (Get-FakeBuiltinTable) | Out-Null
        $mixed = Get-FakeState -IPv4 @('1.1.1.2', '192.168.1.53') -IPv4Static $true -NetworkHint 'HINT5G' -NetworkName 'rumah 5g'
        Backup-ZidDnsState -Adapter $mixed -DohTable (Get-FakeBuiltinTable) | Out-Null
        $b = Get-Content -LiteralPath $script:File -Raw | ConvertFrom-Json
        $b.adapters[1].IPv4Static | Should -BeTrue
    }
    It 'REGRESI 2026-12-01: snapshot diagnostik gagal -> backup JSON tetap jadi, nggak throw' {
        Mock Export-ZidDnsDiagnostic { throw 'Cannot bind argument to parameter NetshIPv4' }
        { Backup-ZidDnsState -Adapter (Get-FakeState) -DohTable (Get-FakeBuiltinTable) } | Should -Not -Throw
        Test-Path -LiteralPath $script:File | Should -BeTrue
        Should -Invoke Write-ZidLog -ParameterFilter { $Level -eq 'Warn' -and $Message -match 'snapshot' }
    }
    It 'tabel doh nggak kebaca -> error, nggak bikin backup setengah' {
        { Backup-ZidDnsState -Adapter (Get-FakeState) -DohTable $null } | Should -Throw '*tabel doh*'
        Test-Path -LiteralPath $script:File | Should -BeFalse
    }
    It '-WhatIf -> nggak nulis apa-apa' {
        Backup-ZidDnsState -Adapter (Get-FakeState) -DohTable (Get-FakeBuiltinTable) -WhatIf | Out-Null
        Test-Path -LiteralPath $script:File | Should -BeFalse
        Should -Invoke Export-ZidDnsDiagnostic -Times 0 -Exactly
    }
}

Describe 'Split-ZidDnsBackup' {
    BeforeAll {
        function Get-Entry([string]$Hint, [string]$Name) {
            $e = [ordered]@{ InterfaceGuid = $script:Guid; InterfaceAlias = 'Wi-Fi'; IPv4 = @(); IPv4Static = $false }
            if ($null -ne $Hint) { $e.NetworkHint = $Hint; $e.NetworkName = $Name }
            [pscustomobject]$e
        }
    }
    It 'jaringan yang lagi nyambung -> Current, sisanya Remaining' {
        $backup = [pscustomobject]@{ adapters = @((Get-Entry 'HINTRUMAH' 'rumah'), (Get-Entry 'HINTHOTSPOT' 'hotspot')) }
        $split = Split-ZidDnsBackup -Backup $backup -CurrentNetwork @{ $script:Guid = 'HINTHOTSPOT' }
        @($split.Current | ForEach-Object NetworkName) | Should -Be @('hotspot')
        @($split.Remaining | ForEach-Object NetworkName) | Should -Be @('rumah')
    }
    It 'entri lama tanpa NetworkHint (backup sebelum fix) -> dianggap jaringan sekarang' {
        $legacy = [pscustomobject]@{ InterfaceGuid = $script:Guid; InterfaceAlias = 'Wi-Fi'; IPv4 = @(); IPv4Static = $false }
        $split = Split-ZidDnsBackup -Backup ([pscustomobject]@{ adapters = @($legacy) }) -CurrentNetwork @{ $script:Guid = 'HINTHOTSPOT' }
        @($split.Current).Count | Should -Be 1
        @($split.Remaining) | Should -BeNullOrEmpty
    }
    It 'adapter tanpa hint (kabel) -> selalu Current' {
        $split = Split-ZidDnsBackup -Backup ([pscustomobject]@{ adapters = @(Get-Entry '' 'kabel') }) -CurrentNetwork @{ $script:Guid = '' }
        @($split.Current).Count | Should -Be 1
    }
}

Describe 'ConvertTo-ZidDnsRestorePlan -IncludeGlobal' {
    It '$false (masih ada jaringan lain pakai DoH) -> cuma adapter, tabel doh & DohFlags dibiarin' {
        $backup = [pscustomobject]@{ dohServers = @(Get-FakeBuiltinTable); adapters = @([pscustomobject]@{
                    InterfaceIndex = 15; InterfaceGuid = $script:Guid; InterfaceAlias = 'Wi-Fi'; IPv4 = @(); IPv6 = @()
                    IPv4Static = $false; IPv6Static = $false; DohFlags = @(Get-FakeFlagEntry -Address '1.1.1.1' -Flags 1)
                }) }
        $now = @(Get-FakeBuiltinTable) + @(Get-FakeDohEntry -Address '1.1.1.2' -Template 'https://security.cloudflare-dns.com/dns-query')
        $plan = @(ConvertTo-ZidDnsRestorePlan -Backup $backup -DohTable $now -IncludeGlobal $false)
        @($plan | ForEach-Object Kind) | Should -Be @('ResetAdapterDns', 'ClearCache')
    }
}

Describe 'Restore-ZidDnsState' {
    BeforeEach {
        $env:ZID_DATA_DIR = Join-Path $TestDrive ('data-' + [guid]::NewGuid().ToString('N'))
        Mock Get-ZidDohFlagSnapshot { }
        Mock Export-ZidDnsDiagnostic { }
        Mock Write-ZidLog { }
        Mock Get-ZidDohServerTable { Get-FakeBuiltinTable }
        Mock Invoke-ZidDnsAction { }
        Mock Get-ZidNetworkHint { 'HINTRUMAH' }
        Backup-ZidDnsState -Adapter (Get-FakeState) -DohTable (Get-FakeBuiltinTable) | Out-Null
        $script:Dir = Join-Path $env:ZID_DATA_DIR 'backup'
    }
    It 'satu jaringan: eksekusi plan restore penuh, lalu backup diarsipin ke restored-*' {
        $r = Restore-ZidDnsState
        $r.Restored | Should -Be 1
        @($r.Remaining) | Should -BeNullOrEmpty
        Should -Invoke Invoke-ZidDnsAction -Times 1 -Exactly -ParameterFilter {
            @($Action | Where-Object Kind -EQ 'ResetAdapterDns').Count -eq 1 -and @($Action | Where-Object Kind -EQ 'RemoveRegistryTree').Count -eq 1
        }
        Test-Path -LiteralPath (Join-Path $script:Dir 'dns-backup.json') | Should -BeFalse
        @(Get-ChildItem -LiteralPath $script:Dir -Directory -Filter 'restored-*').Count | Should -Be 1
    }
    It 'BUG 2026-12-01: dua jaringan, lagi di hotspot -> cuma hotspot dibalikin, DoH rumah utuh, backup rumah disimpen' {
        Backup-ZidDnsState -Adapter (Get-FakeState -NetworkHint 'HINTHOTSPOT' -NetworkName 'hotspot') -DohTable (Get-FakeBuiltinTable) | Out-Null
        Mock Get-ZidNetworkHint { 'HINTHOTSPOT' }
        $r = Restore-ZidDnsState
        $r.Restored | Should -Be 1
        @($r.Remaining | ForEach-Object NetworkName) | Should -Be @('rumah')
        Should -Invoke Invoke-ZidDnsAction -Times 1 -Exactly -ParameterFilter {
            @($Action | Where-Object Kind -In 'RemoveRegistryTree', 'WriteRegistryKey', 'RemoveDohServer', 'SetDohServer', 'AddDohServer').Count -eq 0
        }
        $left = Get-Content -LiteralPath (Join-Path $script:Dir 'dns-backup.json') -Raw | ConvertFrom-Json
        @($left.adapters | ForEach-Object NetworkName) | Should -Be @('rumah')
        @(Get-ChildItem -LiteralPath $script:Dir -Directory -Filter 'restored-*') | Should -BeNullOrEmpty
    }
    It 'BUG 2026-12-01: jaringan terakhir yang dibalikin -> tabel doh + DohFlags ikut dibalikin' {
        Backup-ZidDnsState -Adapter (Get-FakeState -NetworkHint 'HINTHOTSPOT' -NetworkName 'hotspot') -DohTable (Get-FakeBuiltinTable) | Out-Null
        Mock Get-ZidNetworkHint { 'HINTHOTSPOT' }
        Restore-ZidDnsState | Out-Null
        Mock Get-ZidNetworkHint { 'HINTRUMAH' }
        $r = Restore-ZidDnsState
        @($r.Remaining) | Should -BeNullOrEmpty
        Should -Invoke Invoke-ZidDnsAction -ParameterFilter { @($Action | Where-Object Kind -EQ 'RemoveRegistryTree').Count -eq 1 }
        Test-Path -LiteralPath (Join-Path $script:Dir 'dns-backup.json') | Should -BeFalse
    }
    It 'nggak ada entri buat jaringan ini -> nggak ngapa-ngapain, sisanya dilaporin' {
        Mock Get-ZidNetworkHint { 'HINTKAFE' }
        $r = Restore-ZidDnsState
        $r.Restored | Should -Be 0
        @($r.Remaining | ForEach-Object NetworkName) | Should -Be @('rumah')
        Should -Invoke Invoke-ZidDnsAction -Times 0 -Exactly
    }
    It 'nggak ada backup -> null, nggak ngapa-ngapain' {
        Remove-Item -LiteralPath (Join-Path $script:Dir 'dns-backup.json')
        Restore-ZidDnsState | Should -BeNullOrEmpty
        Should -Invoke Invoke-ZidDnsAction -Times 0 -Exactly
    }
    It '-WhatIf -> backup tetap di tempat' {
        Restore-ZidDnsState -WhatIf | Out-Null
        Test-Path -LiteralPath (Join-Path $script:Dir 'dns-backup.json') | Should -BeTrue
    }
}

Describe 'Enable-ZidSecureDns (alur dns on)' {
    BeforeAll {
        function Invoke-DnsOn {
            param([hashtable]$Splat = @{})
            # Output ditampung streaming: Exit-ZidCommand throw setelah pesan ditulis.
            $script:Thrown = $null
            $lines = New-Object -TypeName 'System.Collections.Generic.List[string]'
            try { Enable-ZidSecureDns @Splat 6>&1 | ForEach-Object { $lines.Add([string]$_) } } catch { $script:Thrown = $_ }
            $lines -join "`n"
        }
    }
    BeforeEach {
        Mock Get-ZidOsBuild { 26300 }
        Mock Get-ZidConflict { @() }
        Mock Get-ZidActiveAdapter { [pscustomobject]@{ InterfaceIndex = 15; InterfaceGuid = $script:Guid; InterfaceAlias = 'Wi-Fi'; Description = 'Realtek' } }
        Mock Get-ZidAdapterDnsState { Get-FakeState }
        Mock Get-ZidDohServerTable { Get-FakeBuiltinTable }
        Mock Test-ZidDoh { $true }
        Mock Backup-ZidDnsState { [pscustomobject]@{ createdAt = 'x'; adapters = @() } }
        Mock Invoke-ZidDnsAction { }
        Mock Test-ZidDnsStrict { [pscustomobject]@{ Strict = $true; Ok = $true; Reason = ''; Resolve = (Get-FakeResolve) } }
        Mock Restore-ZidDnsState { $true }
        Mock Write-ZidLog { }
    }
    It 'jalur normal: probe -> backup -> apply -> verifikasi strict, tanpa rollback' {
        $text = Invoke-DnsOn
        $script:Thrown | Should -BeNullOrEmpty
        Should -Invoke Backup-ZidDnsState -Times 1 -Exactly
        Should -Invoke Invoke-ZidDnsAction -Times 1 -Exactly -ParameterFilter { @($Action | Where-Object { $_.Kind -eq 'AddDohServer' -and $_.Address -eq '1.1.1.2' }).Count -eq 1 }
        Should -Invoke Restore-ZidDnsState -Times 0 -Exactly
        $text | Should -Match 'doh aktif - cloudflare-security'
        $text | Should -Match 'verifikasi strict'
    }
    It 'TEMUAN 2026-12-01: sukses -> ingetin browser punya dns client sendiri + instruksi secure dns provider terpilih' {
        $text = Invoke-DnsOn
        $text | Should -Match 'browser'
        $text | Should -Match 'port 53'
        $text | Should -Match 'edge: .*security\.cloudflare-dns\.com/dns-query'
        $text | Should -Match 'zid\.ps1 browser on'
    }
    It 'BUG 2026-12-01: backup nandain dns kebawa dari jaringan lain -> dikasih tau' {
        Mock Backup-ZidDnsState {
            [pscustomobject]@{ createdAt = 'x'; adapters = @(
                    [pscustomobject]@{ InterfaceGuid = $script:Guid; NetworkHint = 'HINTLAIN'; CarriedOver = @() }
                    [pscustomobject]@{ InterfaceGuid = $script:Guid; NetworkHint = 'HINTRUMAH'; CarriedOver = @('IPv4') }
                ) }
        }
        $text = Invoke-DnsOn
        $text | Should -Match 'dns static kebawa dari jaringan lain - ipv4'
    }
    It 'backup lama tanpa CarriedOver -> nggak meledak, nggak ada peringatan kebawa' {
        Mock Backup-ZidDnsState { [pscustomobject]@{ createdAt = 'x'; adapters = @([pscustomobject]@{ InterfaceGuid = $script:Guid; IPv4Static = $false }) } }
        $text = Invoke-DnsOn
        $script:Thrown | Should -BeNullOrEmpty
        $text | Should -Not -Match 'kebawa'
    }
    It 'kandidat pertama gagal -> lanjut ke berikutnya (quad9, template dari tabel)' {
        Mock Test-ZidDoh { $Address -in '9.9.9.9', '149.112.112.112' }
        Invoke-DnsOn | Should -Match 'probe quad9'
        Should -Invoke Invoke-ZidDnsAction -ParameterFilter { @($Action | Where-Object { $_.Kind -eq 'SetDohServer' -and $_.Address -eq '9.9.9.9' }).Count -eq 1 }
    }
    It 'semua kandidat gagal -> NGGAK ada perubahan, saran browser, exit handled' {
        Mock Test-ZidDoh { $false }
        $text = Invoke-DnsOn
        $script:Thrown.FullyQualifiedErrorId | Should -Be 'ZidHandled'
        Should -Invoke Backup-ZidDnsState -Times 0 -Exactly
        Should -Invoke Invoke-ZidDnsAction -Times 0 -Exactly
        $text | Should -Match 'nggak ada resolver doh yang tembus'
        $text | Should -Match 'chrome'
    }
    It 'verifikasi gagal -> auto-rollback' {
        Mock Test-ZidDnsStrict { [pscustomobject]@{ Strict = $true; Ok = $false; Reason = ''; Resolve = (Get-FakeResolve -Ok $false) } }
        $text = Invoke-DnsOn
        $script:Thrown.FullyQualifiedErrorId | Should -Be 'ZidHandled'
        Should -Invoke Restore-ZidDnsState -Times 1 -Exactly
        $text | Should -Match 'dibalikin'
    }
    It 'apply error di tengah -> auto-rollback juga' {
        Mock Invoke-ZidDnsAction { throw 'Access is denied' }
        Invoke-DnsOn | Out-Null
        Should -Invoke Restore-ZidDnsState -Times 1 -Exactly
        $script:Thrown.Exception.Message | Should -Match 'Access is denied'
    }
    It 'firewall mati -> sukses tapi Warn nggak strict' {
        Mock Test-ZidDnsStrict { [pscustomobject]@{ Strict = $false; Ok = $true; Reason = 'firewall profil Public mati'; Resolve = (Get-FakeResolve) } }
        Invoke-DnsOn | Should -Match '! verifikasi nggak strict'
        Should -Invoke Restore-ZidDnsState -Times 0 -Exactly
    }
    It '-WhatIf -> plan diterusin pakai -WhatIf, nggak verifikasi, nggak rollback' {
        Invoke-DnsOn -Splat @{ WhatIf = $true } | Out-Null
        Should -Invoke Backup-ZidDnsState -ParameterFilter { $WhatIf }
        Should -Invoke Invoke-ZidDnsAction -ParameterFilter { $WhatIf }
        Should -Invoke Test-ZidDnsStrict -Times 0 -Exactly
        Should -Invoke Restore-ZidDnsState -Times 0 -Exactly
    }
    It 'Windows 10 -> saran browser, nggak ngubah apa-apa' {
        Mock Get-ZidOsBuild { 19045 }
        $text = Invoke-DnsOn
        $script:Thrown.FullyQualifiedErrorId | Should -Be 'ZidHandled'
        Should -Invoke Get-ZidActiveAdapter -Times 0 -Exactly
        $text | Should -Match 'windows 11'
        $text | Should -Match 'firefox'
    }
    It '-Provider adguard -> cuma adguard yang di-probe' {
        Invoke-DnsOn -Splat @{ Provider = 'adguard' } | Out-Null
        Should -Invoke Test-ZidDoh -Times 1 -Exactly -ParameterFilter { $Address -eq '94.140.14.14' }
        Should -Invoke Test-ZidDoh -Times 0 -Exactly -ParameterFilter { $Address -eq '1.1.1.2' }
    }
    It 'VPN jalan -> diperingatin' {
        Mock Get-ZidConflict { [pscustomobject]@{ Label = 'VPN'; Kind = 'Vpn'; Source = 'service'; Name = 'TurboVPNService'; Running = $true } }
        Invoke-DnsOn | Should -Match 'vpn jalan'
    }
    It 'IPv6 aktif -> plan ikut IPv6' {
        Mock Get-ZidAdapterDnsState { Get-FakeState -IPv6Active $true }
        Invoke-DnsOn | Out-Null
        Should -Invoke Invoke-ZidDnsAction -ParameterFilter { @($Action | Where-Object { $_.Kind -eq 'AddDohServer' -and $_.Address -eq '2606:4700:4700::1112' }).Count -eq 1 }
    }
}

Describe 'Disable-ZidSecureDns (alur dns off)' {
    BeforeEach {
        Mock Restore-ZidDnsState { [pscustomobject]@{ Restored = 1; Remaining = @() } }
        Mock Test-ZidDnsResolve { Get-FakeResolve }
        Mock Write-ZidLog { }
    }
    It 'BUG 2026-12-01: masih ada jaringan lain -> kasih tau harus nyambung ke mana' {
        Mock Get-ZidDnsBackup { [pscustomobject]@{ createdAt = 'x'; adapters = @([pscustomobject]@{ InterfaceAlias = 'Wi-Fi'; NetworkName = 'hotspot' }) } }
        Mock Restore-ZidDnsState { [pscustomobject]@{ Restored = 1; Remaining = @([pscustomobject]@{ InterfaceAlias = 'Wi-Fi'; NetworkName = 'rumah' }) } }
        $text = (@(Disable-ZidSecureDns 6>&1) | ForEach-Object { [string]$_ }) -join "`n"
        $text | Should -Match 'rumah'
        $text | Should -Match 'dns off'
    }
    It 'BUG 2026-12-01: jaringan ini nggak pernah diubah zid -> bilang gitu, nggak ngaku "dibalikin"' {
        Mock Get-ZidDnsBackup { [pscustomobject]@{ createdAt = 'x'; adapters = @([pscustomobject]@{ InterfaceAlias = 'Wi-Fi'; NetworkName = 'rumah' }) } }
        Mock Restore-ZidDnsState { [pscustomobject]@{ Restored = 0; Remaining = @([pscustomobject]@{ InterfaceAlias = 'Wi-Fi'; NetworkName = 'rumah' }) } }
        $text = (@(Disable-ZidSecureDns 6>&1) | ForEach-Object { [string]$_ }) -join "`n"
        $text | Should -Match 'jaringan ini nggak diubah zid'
        $text | Should -Not -Match 'dns dibalikin'
    }
    It 'nggak ada backup -> aman, nggak restore' {
        Mock Get-ZidDnsBackup { $null }
        (@(Disable-ZidSecureDns 6>&1) | ForEach-Object { [string]$_ }) -join "`n" | Should -Match 'nggak ada backup'
        Should -Invoke Restore-ZidDnsState -Times 0 -Exactly
    }
    It 'ada backup -> restore + cek resolve' {
        Mock Get-ZidDnsBackup { [pscustomobject]@{ createdAt = '2026-12-01T10:00:00+07:00'; adapters = @([pscustomobject]@{ InterfaceAlias = 'Wi-Fi' }) } }
        (@(Disable-ZidSecureDns 6>&1) | ForEach-Object { [string]$_ }) -join "`n" | Should -Match 'dns dibalikin'
        Should -Invoke Restore-ZidDnsState -Times 1 -Exactly
    }
}

Describe 'Get-ZidSecureDnsStatus (alur dns status)' {
    BeforeEach {
        Mock Get-ZidActiveAdapter { [pscustomobject]@{ InterfaceIndex = 15; InterfaceGuid = $script:Guid; InterfaceAlias = 'Wi-Fi'; Description = 'Realtek' } }
        Mock Get-ZidAdapterDnsState { Get-FakeState }
        Mock Get-ZidDohFlagSnapshot { }
        Mock Get-ZidDnsBackup { $null }
        Mock Test-ZidDnsResolve { Get-FakeResolve }
    }
    It 'render section DNS + UJI dan langkah berikutnya' {
        Mock Get-ZidDohServerTable { Get-FakeBuiltinTable }
        $text = (@(Get-ZidSecureDnsStatus 6>&1) | ForEach-Object { [string]$_ }) -join "`n"
        $text | Should -Match '(?m)^DNS'
        $text | Should -Match '(?m)^UJI'
        $text | Should -Match '\.\\zid\.ps1 dns on'
    }
    It 'tabel doh nggak kebaca (non-admin) -> tetap jalan' {
        Mock Get-ZidDohServerTable { throw 'Access denied' }
        { Get-ZidSecureDnsStatus 6>$null } | Should -Not -Throw
    }
    It 'nyebut nama jaringan (setelan DNS Wi-Fi itu per jaringan)' {
        Mock Get-ZidDohServerTable { Get-FakeBuiltinTable }
        (@(Get-ZidSecureDnsStatus 6>&1) | ForEach-Object { [string]$_ }) -join "`n" | Should -Match 'adapter Wi-Fi - jaringan rumah'
    }
}