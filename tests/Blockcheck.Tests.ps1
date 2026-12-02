# Blockcheck.Tests.ps1 -- Pester 5. Parser pakai fixture (diturunin dari kode blockcheck.sh caf11b2),
# runner pakai mock. NGGAK ada bash/winws/netsh beneran yang jalan.

BeforeAll {
    foreach ($file in 'Ui', 'Log', 'Environment', 'Network', 'Bundle', 'Blockcheck', 'Probe') {
        . (Join-Path $PSScriptRoot "..\src\$file.ps1")
    }
    $script:Saved = @{ ZID_COLOR = $env:ZID_COLOR; ZID_ASCII = $env:ZID_ASCII; ZID_DATA_DIR = $env:ZID_DATA_DIR }
    $env:ZID_COLOR = 'none'
    $env:ZID_ASCII = '1'
    $script:Fixtures = Join-Path $PSScriptRoot 'fixtures'
    function Read-Fixture([string]$Name) { [IO.File]::ReadAllText((Join-Path $script:Fixtures $Name)) }
    function Get-ParsedFixture([string]$Name) { ConvertFrom-ZidBlockcheckLog -Content (Read-Fixture $Name) }
}

AfterAll {
    $env:ZID_COLOR = $script:Saved.ZID_COLOR
    $env:ZID_ASCII = $script:Saved.ZID_ASCII
    $env:ZID_DATA_DIR = $script:Saved.ZID_DATA_DIR
}

Describe 'ConvertFrom-ZidBlockcheckLog' {
    It 'format baru, satu domain: semua baris SUMMARY kebaca' {
        $r = Get-ParsedFixture 'summary-new-single.log'
        $r.Completed | Should -BeTrue
        $r.DohFailed | Should -BeFalse
        @($r.Entries).Count | Should -Be 4
        $r.Entries[0].Test | Should -Be 'curl_test_http'
        $r.Entries[0].IpVersion | Should -Be 4
        $r.Entries[0].Domain | Should -Be 'situs-a.example'
    }
    It 'strategi = argumen setelah daemon winws, --wf-* tetap ada (dibuang di fase 4)' {
        $e = (Get-ParsedFixture 'summary-new-single.log').Entries[1]
        $e.Status | Should -Be 'Strategy'
        $e.Daemon | Should -Be 'winws'
        $e.Strategy | Should -Be '--wf-l3=ipv4 --wf-tcp=443 --dpi-desync=multisplit --dpi-desync-split-pos=1'
    }
    It 'JEBAKAN: "winws not working" diawali "winws " tapi BUKAN strategi' {
        $e = (Get-ParsedFixture 'summary-new-single.log').Entries[3]
        $e.Status | Should -Be 'NotWorking'
        $e.Strategy | Should -BeNullOrEmpty
    }
    It 'baris "!!!!! working strategy found" di luar SUMMARY diabaikan' {
        @((Get-ParsedFixture 'summary-new-single.log').Entries | Where-Object { $_.Value -match '!!!!!' }) | Should -BeNullOrEmpty
    }
    It 'path fake /cygdrive ikut utuh di strategi' {
        (Get-ParsedFixture 'summary-new-single.log').Entries[2].Strategy | Should -Match '--dpi-desync-fake-tls=/cygdrive/c/.+tls_clienthello_iana_org\.bin$'
    }
    It 'CRLF: nggak ada \r nyangkut di nilai' {
        $r = Get-ParsedFixture 'summary-new-multi-crlf.log'
        @($r.Entries | Where-Object { $_.Value -match "`r" }) | Should -BeNullOrEmpty
        @($r.Entries).Count | Should -Be 6
    }
    It 'multi domain: COMMON kebaca tanpa domain' {
        $r = Get-ParsedFixture 'summary-new-multi-crlf.log'
        @($r.Common).Count | Should -Be 2
        $r.Common[0].Test | Should -Be 'curl_test_https_tls12'
        $r.Common[0].Status | Should -Be 'Strategy'
        $r.Common[0].Strategy | Should -Match '^--wf-l3=ipv4 --wf-tcp=443 --dpi-desync=fake,multidisorder'
    }
    It 'status lain: kebuka tanpa bypass, test di-abort' {
        $r = Get-ParsedFixture 'summary-new-multi-crlf.log'
        ($r.Entries | Where-Object { $_.Domain -eq 'situs-a.example' -and $_.Test -eq 'curl_test_http' }).Status | Should -Be 'NoBypassNeeded'
        ($r.Entries | Where-Object { $_.Domain -eq 'situs-b.example' -and $_.Test -eq 'curl_test_http' }).Status | Should -Be 'Aborted'
    }
    It 'format lama (ipv4 domain test : nilai) kebaca sama' {
        $r = Get-ParsedFixture 'summary-old.log'
        @($r.Entries).Count | Should -Be 3
        $r.Entries[1].Test | Should -Be 'curl_test_https_tls12'
        $r.Entries[1].Domain | Should -Be 'situs-a.example'
        $r.Entries[1].Strategy | Should -Be '--wf-l3=ipv4 --wf-tcp=443 --dpi-desync=split2'
    }
    It 'tpws bukan strategi winws -> Other' {
        (Get-ParsedFixture 'summary-old.log').Entries[2].Status | Should -Be 'Other'
    }
    It 'run di-abort (nggak ada SUMMARY) -> Completed false' {
        $r = Get-ParsedFixture 'aborted.log'
        $r.Completed | Should -BeFalse
        @($r.Entries) | Should -BeNullOrEmpty
    }
    It 'DoH blockcheck gagal -> DohFailed' {
        $r = Get-ParsedFixture 'doh-failed.log'
        $r.DohFailed | Should -BeTrue
        $r.Completed | Should -BeFalse
    }
    It 'log kosong -> aman' {
        { Get-ParsedFixture 'empty.log' } | Should -Not -Throw
        (Get-ParsedFixture 'empty.log').Completed | Should -BeFalse
    }
    It 'LOG ASLI Win11 26300 (2026-12-01): CRLF, 3 tes, semua kebuka tanpa bypass' {
        $r = Get-ParsedFixture 'real-win11-26300-no-bypass.log'
        $r.Completed | Should -BeTrue
        $r.DohFailed | Should -BeFalse
        @($r.Entries | ForEach-Object Test) | Should -Be @('curl_test_http', 'curl_test_https_tls12', 'curl_test_https_tls13')
        @($r.Entries | Where-Object Status -NE 'NoBypassNeeded') | Should -BeNullOrEmpty
        @($r.Entries | Where-Object { $_.Domain -ne 'situs-a.example' -or $_.Value -match "`r" }) | Should -BeNullOrEmpty
        @($r.Common) | Should -BeNullOrEmpty
    }
    It 'LOG ASLI Telkomsel (2026-12-01): 56 strategi winws, 19/19/18 per tes' {
        $r = Get-ParsedFixture 'real-telkomsel-strategies.log'
        $r.Completed | Should -BeTrue
        @($r.Entries).Count | Should -Be 56
        @($r.Entries | Where-Object { $_.Status -ne 'Strategy' -or $_.Daemon -ne 'winws' }) | Should -BeNullOrEmpty
        @($r.Entries | Where-Object Test -EQ 'curl_test_http').Count | Should -Be 19
        @($r.Entries | Where-Object Test -EQ 'curl_test_https_tls12').Count | Should -Be 19
        @($r.Entries | Where-Object Test -EQ 'curl_test_https_tls13').Count | Should -Be 18
    }
    It 'LOG ASLI: strategi pertama per tes sesuai baris !!!!! di log' {
        $r = Get-ParsedFixture 'real-telkomsel-strategies.log'
        ($r.Entries | Where-Object Test -EQ 'curl_test_http' | Select-Object -First 1).Strategy | Should -Be '--wf-l3=ipv4 --wf-tcp=80 --hostcase'
        ($r.Entries | Where-Object Test -EQ 'curl_test_https_tls12' | Select-Object -First 1).Strategy |
            Should -Be '--wf-l3=ipv4 --wf-tcp=443 --dpi-desync=multisplit --dpi-desync-split-pos=2'
    }
    It 'LOG ASLI: nilai khusus fake-tls (0x00000000, !) dan path /cygdrive utuh' {
        $all = @((Get-ParsedFixture 'real-telkomsel-strategies.log').Entries | ForEach-Object Strategy)
        @($all | Where-Object { $_ -match '--dpi-desync-fake-tls=! ' }).Count | Should -BeGreaterThan 0
        @($all | Where-Object { $_ -match '--dpi-desync-fake-tls=0x00000000' }).Count | Should -BeGreaterThan 0
        @($all | Where-Object { $_ -match '--dpi-desync-fake-syndata=/cygdrive/c/zid/vendor/.+/tls_clienthello_iana_org\.bin' }).Count | Should -Be 1
    }
    It 'LOG ASLI: cuma 1 strategi yang butuh fooling ts' {
        @((Get-ParsedFixture 'real-telkomsel-strategies.log').Entries | Where-Object { $_.Strategy -match '--dpi-desync-fooling=\S*\bts\b' }).Count | Should -Be 1
    }
    It 'LOG ASLI: laporan nampilin jumlah strategi per tes' {
        $items = @(Get-ZidBlockcheckReport -Result (Get-ParsedFixture 'real-telkomsel-strategies.log') -LogPath 'C:\x.log')
        ($items | Where-Object Text -EQ 'http situs-a.example').Detail | Should -Be @('19 strategi', '--hostcase')
        ($items | Where-Object Text -EQ 'tls1.3 situs-a.example').Detail[0] | Should -Be '18 strategi'
        @($items | Where-Object Text -Match 'nggak diblok dpi') | Should -BeNullOrEmpty
    }
    It 'dua SUMMARY -> yang terakhir yang dipakai' {
        $r = Get-ParsedFixture 'summary-twice.log'
        @($r.Entries).Count | Should -Be 1
        $r.Entries[0].Strategy | Should -Match 'multisplit'
    }
}

Describe 'ConvertTo-ZidDomainList' {
    It 'buang skema, path, port; huruf kecil' {
        ConvertTo-ZidDomainList -Domain 'https://Situs-A.Example:443/jalan?x=1' | Should -Be 'situs-a.example'
    }
    It 'pecah koma/spasi, buang duplikat, urutan dijaga' {
        ConvertTo-ZidDomainList -Domain 'b.example,a.example', 'b.example c.example' | Should -Be @('b.example', 'a.example', 'c.example')
    }
    It 'bukan domain -> error nyebut nilainya' {
        { ConvertTo-ZidDomainList -Domain 'bukan_domain' } | Should -Throw '*bukan_domain*'
    }
    It 'IDN punycode boleh' {
        ConvertTo-ZidDomainList -Domain 'xn--bcher-kva.example' | Should -Be 'xn--bcher-kva.example'
    }
}

Describe 'ConvertFrom-ZidHostlist' {
    It 'komentar, baris kosong, spasi diabaikan' {
        ConvertFrom-ZidHostlist -Content "# komentar`n`n  a.example  `nb.example # catatan`r`n" | Should -Be @('a.example', 'b.example')
    }
}

Describe 'ConvertTo-ZidCygwinPath' {
    It 'format campuran kayak blockcheck.cmd (cygpath -m)' {
        ConvertTo-ZidCygwinPath -Path 'C:\Users\-alfrzdv\akses\vendor\blog.sh' | Should -Be 'C:/Users/-alfrzdv/akses/vendor/blog.sh'
    }
}

Describe 'ConvertFrom-ZidTcpGlobal' {
    It 'baca "RFC 1323 Timestamps : disabled"' {
        $text = "TCP Global Parameters`n----------------------------------------------`nReceive-Side Scaling State          : enabled`nRFC 1323 Timestamps                 : disabled`n"
        ConvertFrom-ZidTcpGlobal -Content $text | Should -Be 'disabled'
    }
    It 'enabled' { ConvertFrom-ZidTcpGlobal -Content 'Timestamps : enabled' | Should -Be 'enabled' }
    It 'nggak ketemu (misal bahasa lain) -> unknown' { ConvertFrom-ZidTcpGlobal -Content 'Stempel waktu : nonaktif' | Should -Be 'unknown' }
    It 'output asli Win11 26300 (2026-12-01): enabled & disabled' {
        $on = "Querying active state...`r`n`r`nTCP Global Parameters`r`n----------------------------------------------`r`nReceive-Side Scaling State          : enabled`r`nRFC 1323 Timestamps                 : enabled`r`nInitial RTO                         : 1000`r`n"
        ConvertFrom-ZidTcpGlobal -Content $on | Should -Be 'enabled'
        ConvertFrom-ZidTcpGlobal -Content ($on -replace 'Timestamps                 : enabled', 'Timestamps                 : disabled') | Should -Be 'disabled'
    }
    It 'REGRESI 2026-12-01: netsh UTF-16 ke-decode IBM437 (ada NUL) -> tetap kebaca' {
        $text = "TCP Global Parameters`r`nRFC 1323 Timestamps                 : disabled`r`n"
        $garbled = [Text.Encoding]::GetEncoding(437).GetString([Text.Encoding]::Unicode.GetBytes($text))
        ConvertFrom-ZidTcpGlobal -Content $garbled | Should -Be 'disabled'
    }
}

Describe 'Get-ZidBlockcheckEnvironment' {
    It 'semua env wajib CLAUDE.md 8 di-set eksplisit' {
        $e = Get-ZidBlockcheckEnvironment -Domain 'a.example', 'b.example' -ScanLevel 'quick'
        $e.BATCH | Should -Be '1'
        $e.DOMAINS | Should -Be 'a.example b.example'
        $e.IPVS | Should -Be '4'
        $e.ENABLE_HTTP | Should -Be '1'
        $e.ENABLE_HTTPS_TLS12 | Should -Be '1'
        $e.ENABLE_HTTPS_TLS13 | Should -Be '1'
        $e.ENABLE_HTTP3 | Should -Be '0'
        # REGRESI 2026-12-01: DPI Telkomsel bocor +-30%, REPEATS=2 lolos kebetulan 9% per strategi.
        $e.REPEATS | Should -Be '5'
        $e.SCANLEVEL | Should -Be 'quick'
        $e.SKIP_DNSCHECK | Should -Be '1'
        $e.SECURE_DNS | Should -Be '1'
    }
}

Describe 'Find-ZidTunnelRoute' {
    BeforeAll {
        $script:Routes = @(
            [pscustomobject]@{ InterfaceIndex = 15; RouteMetric = 0 }
            [pscustomobject]@{ InterfaceIndex = 40; RouteMetric = 0 }
        )
        $script:All = @(
            [pscustomobject]@{ InterfaceIndex = 15; Name = 'Wi-Fi'; Status = 'Up' }
            [pscustomobject]@{ InterfaceIndex = 40; Name = 'CloudflareWARP'; Status = 'Up' }
        )
        $script:Physical = @($script:All[0])
    }
    It 'default route terbaik lewat adapter virtual -> nama adapternya' {
        $if = @([pscustomobject]@{ InterfaceIndex = 15; InterfaceMetric = 35 }, [pscustomobject]@{ InterfaceIndex = 40; InterfaceMetric = 5 })
        Find-ZidTunnelRoute -Route $script:Routes -IpInterface $if -Adapter $script:All -PhysicalAdapter $script:Physical | Should -Be 'CloudflareWARP'
    }
    It 'default route terbaik lewat adapter fisik -> null' {
        $if = @([pscustomobject]@{ InterfaceIndex = 15; InterfaceMetric = 35 }, [pscustomobject]@{ InterfaceIndex = 40; InterfaceMetric = 90 })
        Find-ZidTunnelRoute -Route $script:Routes -IpInterface $if -Adapter $script:All -PhysicalAdapter $script:Physical | Should -BeNullOrEmpty
    }
}

Describe 'Get-ZidBlockcheckReport' {
    It 'strategi ketemu -> Ok + jumlah, tanpa --wf-*' {
        $items = @(Get-ZidBlockcheckReport -Result (Get-ParsedFixture 'summary-new-single.log') -LogPath 'C:\x.log')
        $tls12 = $items | Where-Object Text -EQ 'tls1.2 situs-a.example'
        $tls12.Status | Should -Be 'Ok'
        ($tls12.Detail -join ' ') | Should -Match '2 strategi'
        ($tls12.Detail -join ' ') | Should -Not -Match '--wf-'
    }
    It 'nggak ada strategi -> Fail' {
        $items = @(Get-ZidBlockcheckReport -Result (Get-ParsedFixture 'summary-new-single.log') -LogPath 'C:\x.log')
        ($items | Where-Object Text -EQ 'tls1.3 situs-a.example').Status | Should -Be 'Fail'
    }
    It 'COMMON jadi section sendiri' {
        $items = @(Get-ZidBlockcheckReport -Result (Get-ParsedFixture 'summary-new-multi-crlf.log') -LogPath 'C:\x.log')
        @($items | Where-Object Section -EQ 'common').Count | Should -Be 2
    }
    It 'DoH gagal -> Fail jelas' {
        @(Get-ZidBlockcheckReport -Result (Get-ParsedFixture 'doh-failed.log') -LogPath 'C:\x.log')[0].Status | Should -Be 'Fail'
    }
    It 'nggak selesai -> Warn' {
        @(Get-ZidBlockcheckReport -Result (Get-ParsedFixture 'aborted.log') -LogPath 'C:\x.log')[0].Status | Should -Be 'Warn'
    }
    It 'semua tes kebuka tanpa bypass (log asli) -> jelasin domain ini nggak diblok DPI' {
        $items = @(Get-ZidBlockcheckReport -Result (Get-ParsedFixture 'real-win11-26300-no-bypass.log') -LogPath 'C:\x.log')
        $hint = $items | Where-Object Text -Match 'nggak diblok dpi'
        $hint | Should -Not -BeNullOrEmpty
        ($hint.Detail -join ' ') | Should -Match 'dns'
    }
    It 'ada strategi -> nggak muncul petunjuk "nggak diblok dpi"' {
        @(Get-ZidBlockcheckReport -Result (Get-ParsedFixture 'summary-new-single.log') -LogPath 'C:\x.log' | Where-Object Text -Match 'nggak diblok dpi') |
            Should -BeNullOrEmpty
    }
}

Describe 'Get-ZidTimestampAdvice' {
    It 'tadinya disabled, sekarang enabled -> saran balikin' {
        $a = @(Get-ZidTimestampAdvice -Before 'disabled' -After 'enabled' -LogContent '')
        $a.Count | Should -Be 2
        ($a.Detail -join ' ') | Should -Match ([regex]::Escape('netsh interface tcp set global timestamps=disabled'))
    }
    It 'REGRESI 2026-12-01: status netsh nggak kebaca, tapi log bilang "enabling tcp timestamps" -> tetap kasih saran + catatan' {
        $a = @(Get-ZidTimestampAdvice -Before 'unknown' -After 'unknown' -LogContent "* checking system`r`nenabling tcp timestamps`r`nCYGWIN detected")
        $a.Count | Should -Be 2
        ($a[0].Detail -join ' ') | Should -Match 'nggak kebaca'
        ($a.Detail -join ' ') | Should -Match 'timestamps=disabled'
    }
    It 'tadinya udah enabled -> nggak ada saran' {
        @(Get-ZidTimestampAdvice -Before 'enabled' -After 'enabled' -LogContent 'enabling tcp timestamps') | Should -BeNullOrEmpty
    }
    It 'unknown dan log nggak nyebut -> nggak ada saran' {
        @(Get-ZidTimestampAdvice -Before 'unknown' -After 'unknown' -LogContent '') | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-ZidBlockcheck (mock)' {
    BeforeEach {
        $env:ZID_DATA_DIR = Join-Path $TestDrive ('data-' + [guid]::NewGuid().ToString('N'))
        $script:Bundle = Join-Path $TestDrive ('bundle-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path (Join-Path $script:Bundle 'blockcheck\zapret'), (Join-Path $script:Bundle 'cygwin\bin') | Out-Null
        Set-Content -LiteralPath (Join-Path $script:Bundle 'blockcheck\blockcheck.log') -Value 'log basi dari run lama'
        $script:Fixture = 'summary-new-single.log'
        $script:Order = New-Object -TypeName 'System.Collections.Generic.List[string]'

        Mock Get-ZidBundlePath { $script:Bundle }
        Mock Test-ZidBundle { [pscustomobject]@{ Ok = $true; Problems = @() } }
        Mock Get-ZidConflict { @() }
        Mock Get-ZidTunnelRoute { $null }
        Mock Get-Service { $null }
        Mock Stop-Service { }
        Mock Get-Process { $null }
        Mock Stop-Process { $script:Order.Add('kill') }
        Mock Get-ZidTcpTimestamp { 'disabled' }
        Mock Write-ZidLog { }
        Mock Invoke-ZidBash {
            $script:Order.Add('bash')
            [IO.File]::WriteAllText((Join-Path $script:Bundle 'blockcheck\blockcheck.log'), (Read-Fixture $script:Fixture))
            0
        }
        function Invoke-Run([hashtable]$Splat = @{}) {
            $script:Thrown = $null
            $script:Lines = New-Object -TypeName 'System.Collections.Generic.List[string]'
            $script:Out = $null
            try {
                Invoke-ZidBlockcheck -Domain 'situs-a.example' @Splat 6>&1 | ForEach-Object {
                    if ($_ -is [System.Management.Automation.InformationRecord]) { $script:Lines.Add([string]$_) } else { $script:Out = $_ }
                }
            }
            catch { $script:Thrown = $_ }
            $script:Lines -join "`n"
        }
    }

    It 'jalan: env + script blog.sh (format C:/), log disalin, hasil ke-parse' {
        Invoke-Run | Out-Null
        $script:Thrown | Should -BeNullOrEmpty
        Should -Invoke Invoke-ZidBash -Times 1 -Exactly -ParameterFilter {
            $Script -like '*/blockcheck/zapret/blog.sh' -and $Script -notmatch '\\' -and $Environment.DOMAINS -eq 'situs-a.example' -and $Environment.BATCH -eq '1'
        }
        $script:Out.Result.Completed | Should -BeTrue
        $script:Out.LogPath | Should -Match 'logs\\blockcheck-\d{8}-\d{6}\.log$'
        Test-Path -LiteralPath $script:Out.LogPath | Should -BeTrue
    }
    It 'log basi dari run lama dihapus dulu (biar nggak ke-parse sebagai hasil baru)' {
        Mock Invoke-ZidBash { 1 }
        Invoke-Run | Out-Null
        $script:Out.Result.Completed | Should -BeFalse
        $script:Out.LogPath | Should -BeNullOrEmpty
    }
    It 'winws sisa di-kill SETELAH run (blockcheck1 nggak punya guard)' {
        Invoke-Run | Out-Null
        $script:Order[$script:Order.Count - 1] | Should -Be 'kill'
    }
    It 'bash error / ctrl+c -> winws tetap di-kill, log tetap disalin' {
        Mock Invoke-ZidBash {
            [IO.File]::WriteAllText((Join-Path $script:Bundle 'blockcheck\blockcheck.log'), (Read-Fixture 'aborted.log'))
            throw 'dihentiin'
        }
        Invoke-Run | Out-Null
        $script:Thrown | Should -Not -BeNullOrEmpty
        Should -Invoke Stop-Process -ParameterFilter { $Force }
        @(Get-ChildItem -LiteralPath (Join-Path $env:ZID_DATA_DIR 'logs') -Filter 'blockcheck-*.log').Count | Should -Be 1
    }
    It 'timestamps tadinya mati terus dinyalain blockcheck -> tawarin perintah balikin' {
        $script:Calls = 0
        Mock Get-ZidTcpTimestamp { $script:Calls++; if ($script:Calls -eq 1) { 'disabled' } else { 'enabled' } }
        $text = Invoke-Run
        $text | Should -Match 'timestamps'
        $text | Should -Match ([regex]::Escape('netsh interface tcp set global timestamps=disabled'))
        $script:Out.TimestampsBefore | Should -Be 'disabled'
        $script:Out.TimestampsAfter | Should -Be 'enabled'
    }
    It 'REGRESI 2026-12-01: netsh nggak kebaca tapi log asli bilang enabling -> saran balikin tetap muncul' {
        Mock Get-ZidTcpTimestamp { 'unknown' }
        $script:Fixture = 'real-win11-26300-no-bypass.log'
        Invoke-Run | Should -Match ([regex]::Escape('netsh interface tcp set global timestamps=disabled'))
    }
    It 'stack WinDivert lain jalan -> berhenti, nggak jalanin blockcheck' {
        Mock Get-ZidConflict { [pscustomobject]@{ Label = 'GoodbyeDPI'; Kind = 'WinDivert'; Source = 'service'; Name = 'GoodbyeDPI'; Running = $true } }
        $text = Invoke-Run
        $script:Thrown.FullyQualifiedErrorId | Should -Be 'ZidHandled'
        Should -Invoke Invoke-ZidBash -Times 0 -Exactly
        $text | Should -Match 'goodbyedpi'
    }
    It 'trafik lewat tunnel vpn -> berhenti' {
        Mock Get-ZidTunnelRoute { 'CloudflareWARP' }
        $text = Invoke-Run
        $script:Thrown.FullyQualifiedErrorId | Should -Be 'ZidHandled'
        Should -Invoke Invoke-ZidBash -Times 0 -Exactly
        $text | Should -Match 'CloudflareWARP'
    }
    It 'proses winws nyasar (bukan service) -> di-kill sebelum run' {
        Mock Get-Process { [pscustomobject]@{ Name = 'winws'; Id = 1234 } } -ParameterFilter { $Name -contains 'winws' }
        Invoke-Run | Out-Null
        $script:Order[0] | Should -Be 'kill'
    }
    It 'service zapret-id jalan -> distop dulu' {
        Mock Get-Service { [pscustomobject]@{ Name = 'zapret-id'; Status = 'Running' } } -ParameterFilter { $Name -eq 'zapret-id' }
        Invoke-Run | Out-Null
        Should -Invoke Stop-Service -Times 1 -Exactly -ParameterFilter { $Name -eq 'zapret-id' }
    }
    It 'bundle nggak valid -> berhenti, suruh setup' {
        Mock Test-ZidBundle { [pscustomobject]@{ Ok = $false; Problems = @('bundle belum ada') } }
        $text = Invoke-Run
        $script:Thrown.FullyQualifiedErrorId | Should -Be 'ZidHandled'
        $text | Should -Match 'zid\.ps1 setup'
    }
    It '-WhatIf -> nggak jalanin bash, nggak kill apa-apa' {
        Invoke-Run -Splat @{ WhatIf = $true } | Out-Null
        Should -Invoke Invoke-ZidBash -Times 0 -Exactly
        Should -Invoke Stop-Process -Times 0 -Exactly
    }
    It 'DoH blockcheck gagal -> hasil DohFailed' {
        $script:Fixture = 'doh-failed.log'
        Invoke-Run | Out-Null
        $script:Out.Result.DohFailed | Should -BeTrue
    }
}
