# Probe.Tests.ps1 -- Pester 5. Klasifikasi situs (murni) + Test-ZidSite (curl/resolve di-mock)
# + preset probe & alur probe (engine di-mock). NGGAK ada winws beneran.

BeforeAll {
    foreach ($file in 'Ui', 'Log', 'Environment', 'Network', 'Bundle', 'Dns', 'Blockcheck', 'Strategy', 'Engine', 'Probe', 'Service') {
        . (Join-Path $PSScriptRoot "..\src\$file.ps1")
    }
    $script:Saved = @{ ZID_COLOR = $env:ZID_COLOR; ZID_ASCII = $env:ZID_ASCII; ZID_DATA_DIR = $env:ZID_DATA_DIR }
    $env:ZID_COLOR = 'none'
    $env:ZID_ASCII = '1'
    $script:Sig = Get-ZidBlockSignature
    function Get-Status([int]$Exit, [string]$Output, [string[]]$Address = @('93.184.215.14'), [string[]]$Cname = @()) {
        ConvertTo-ZidSiteStatus -CurlExitCode $Exit -CurlOutput $Output -Address $Address -Cname $Cname -Signature $script:Sig
    }
}

AfterAll {
    $env:ZID_COLOR = $script:Saved.ZID_COLOR
    $env:ZID_ASCII = $script:Saved.ZID_ASCII
    $env:ZID_DATA_DIR = $script:Saved.ZID_DATA_DIR
}

Describe 'config/block-signatures.json' {
    It 'IP blokir dari CLAUDE.md 6 + temuan ISP rumah (2026-12-01) ada' {
        $script:Sig.dnsBlockIps | Should -Contain '202.3.218.137'
        $script:Sig.dnsBlockIps | Should -Contain '202.169.44.80'
    }
    It 'host block page Telkomsel (2026-12-01) ada' {
        $script:Sig.httpBlockHosts | Should -Contain 'internetbaik.telkomsel.com'
    }
    It 'host block page Biznet (2026-12-02) ada' {
        $script:Sig.httpBlockHosts | Should -Contain 'www.biznetnetworks.com'
    }
}

Describe 'ConvertTo-ZidSiteStatus' {
    It 'resolve ke IP block page -> DNS_BLOCKED (data asli ISP rumah)' {
        (Get-Status -Exit 7 -Output 'curl: (7) Failed to connect' -Address @('202.169.44.80')).Status | Should -Be 'DNS_BLOCKED'
    }
    It 'CNAME ke internetpositif -> DNS_BLOCKED' {
        (Get-Status -Exit 0 -Output '200 ' -Cname @('situs.example', 'blok.internetpositif.id')).Status | Should -Be 'DNS_BLOCKED'
    }
    It 'curl 6 (nggak ke-resolve) -> DNS_BLOCKED' {
        (Get-Status -Exit 6 -Output 'curl: (6) Could not resolve host' -Address @()).Status | Should -Be 'DNS_BLOCKED'
    }
    It 'REGRESI 2026-12-01: curl 28 -> TIMEOUT, pesan curl disimpen (resolve vs konek beda penyebab)' {
        $r = Get-Status -Exit 28 -Output 'curl: (28) Resolving timed out after 8001 milliseconds'
        $r.Status | Should -Be 'TIMEOUT'
        $r.Detail | Should -Be 'curl: (28) Resolving timed out after 8001 milliseconds'
    }
    It 'curl 28 tanpa pesan -> detail tetap timeout' {
        (Get-Status -Exit 28 -Output '').Detail | Should -Be 'timeout'
    }
    It '302 ke lamanlabuh -> HTTP_REDIRECT (data asli Telkomsel)' {
        (Get-Status -Exit 0 -Output '302 http://lamanlabuh.aduankonten.id/').Status | Should -Be 'HTTP_REDIRECT'
    }
    It '302 ke internetbaik.telkomsel.com/block -> HTTP_REDIRECT' {
        (Get-Status -Exit 0 -Output '302 https://internetbaik.telkomsel.com/block?orig_url=http://situs.example').Status | Should -Be 'HTTP_REDIRECT'
    }
    It '302 ke biznetnetworks.com/safesurf -> HTTP_REDIRECT (data asli Biznet 2026-12-02)' {
        (Get-Status -Exit 0 -Output '302 https://www.biznetnetworks.com/safesurf').Status | Should -Be 'HTTP_REDIRECT'
    }
    It 'curl 35 reset -> DPI_RESET (data asli Telkomsel)' {
        (Get-Status -Exit 35 -Output 'curl: (35) Recv failure: Connection reset by peer 000').Status | Should -Be 'DPI_RESET'
    }
    It 'curl 56 -> DPI_RESET' {
        (Get-Status -Exit 56 -Output 'curl: (56) Recv failure').Status | Should -Be 'DPI_RESET'
    }
    It 'curl 28 -> TIMEOUT' {
        (Get-Status -Exit 28 -Output 'curl: (28) Operation timed out').Status | Should -Be 'TIMEOUT'
    }
    It 'curl 7 dengan DNS bener -> IP_BLOCKED? (dugaan)' {
        (Get-Status -Exit 7 -Output 'curl: (7) Failed to connect').Status | Should -Be 'IP_BLOCKED?'
    }
    It '403 dari server asli -> OK (koneksi tembus, data asli 2026-12-01)' {
        (Get-Status -Exit 0 -Output '403 ').Status | Should -Be 'OK'
    }
    It '301 biasa ke https situsnya -> OK' {
        (Get-Status -Exit 0 -Output '301 https://situs.example/').Status | Should -Be 'OK'
    }
}

Describe 'Test-ZidSite' {
    BeforeEach {
        Mock Resolve-ZidSiteAddress { [pscustomobject]@{ Address = @('93.184.215.14'); Cname = @() } }
    }
    It 'satu percobaan OK -> OK' {
        Mock Invoke-ZidCurl { [pscustomobject]@{ ExitCode = 0; Output = '200 ' } }
        (Test-ZidSite -Domain 'situs.example').Status | Should -Be 'OK'
    }
    It 'pakai https dan curl System32 lewat Invoke-ZidCurl' {
        Mock Invoke-ZidCurl { [pscustomobject]@{ ExitCode = 0; Output = '200 ' } }
        Test-ZidSite -Domain 'situs.example' | Out-Null
        Should -Invoke Invoke-ZidCurl -ParameterFilter { $Argument -contains 'https://situs.example' }
    }
    It 'DPI nggak konsisten (data asli: 1 tembus 1 reset) -> beberapa percobaan, gagal satu = gagal' {
        $script:N = 0
        Mock Invoke-ZidCurl {
            $script:N++
            if ($script:N -eq 2) { [pscustomobject]@{ ExitCode = 35; Output = 'curl: (35) Recv failure: Connection reset by peer' } }
            else { [pscustomobject]@{ ExitCode = 0; Output = '200 ' } }
        }
        $r = Test-ZidSite -Domain 'situs.example' -Attempts 3
        $r.Status | Should -Be 'DPI_RESET'
        $r.Attempts | Should -Be 2
    }
    It 'DNS_BLOCKED -> nggak usah curl berkali-kali' {
        Mock Resolve-ZidSiteAddress { [pscustomobject]@{ Address = @('202.169.44.80'); Cname = @() } }
        Mock Invoke-ZidCurl { [pscustomobject]@{ ExitCode = 7; Output = 'curl: (7)' } }
        (Test-ZidSite -Domain 'situs.example' -Attempts 3).Status | Should -Be 'DNS_BLOCKED'
        Should -Invoke Invoke-ZidCurl -Times 1 -Exactly
    }
    It 'nyatet jumlah percobaan OK (Ok) di samping status' {
        $script:N = 0
        Mock Invoke-ZidCurl {
            $script:N++
            if ($script:N -eq 3) { [pscustomobject]@{ ExitCode = 35; Output = 'curl: (35) reset' } }
            else { [pscustomobject]@{ ExitCode = 0; Output = '200 ' } }
        }
        $r = Test-ZidSite -Domain 'situs.example' -Attempts 10
        $r.Ok | Should -Be 2
        $r.Attempts | Should -Be 3
    }
    It '-AllAttempts: semua percobaan jalan buat ngukur bocor DPI, status = gagal pertama (data asli Telkomsel: OK 3/10)' {
        $script:N = 0
        Mock Invoke-ZidCurl {
            $script:N++
            if ($script:N -in 2, 5, 9) { [pscustomobject]@{ ExitCode = 0; Output = '403 ' } }
            else { [pscustomobject]@{ ExitCode = 35; Output = 'curl: (35) Recv failure: Connection was reset' } }
        }
        $r = Test-ZidSite -Domain 'situs.example' -Attempts 10 -AllAttempts
        $r.Status | Should -Be 'DPI_RESET'
        $r.Ok | Should -Be 3
        $r.Attempts | Should -Be 10
    }
    It '-AllAttempts: TIMEOUT -> berhenti, nggak nunggu 10 x 8 detik' {
        Mock Invoke-ZidCurl { [pscustomobject]@{ ExitCode = 28; Output = 'curl: (28) timeout' } }
        $r = Test-ZidSite -Domain 'situs.example' -Attempts 10 -AllAttempts
        $r.Status | Should -Be 'TIMEOUT'
        Should -Invoke Invoke-ZidCurl -Times 1 -Exactly
    }
    It '-AllAttempts: semua OK -> OK 10/10' {
        Mock Invoke-ZidCurl { [pscustomobject]@{ ExitCode = 0; Output = '200 ' } }
        $r = Test-ZidSite -Domain 'situs.example' -Attempts 10 -AllAttempts
        $r.Status | Should -Be 'OK'
        $r.Ok | Should -Be 10
    }
}

Describe 'ConvertTo-ZidSiteSummary' {
    It 'domain, status, berapa OK dari berapa percobaan' {
        $site = [pscustomobject]@{ Domain = 'a.example'; Status = 'DPI_RESET'; Detail = ''; Attempts = 10; Ok = 3 }
        ConvertTo-ZidSiteSummary -Site $site | Should -BeExactly 'a.example DPI_RESET (3/10 ok)'
    }
    It 'beberapa domain digabung koma' {
        $sites = @(
            [pscustomobject]@{ Domain = 'a.example'; Status = 'OK'; Detail = ''; Attempts = 10; Ok = 10 }
            [pscustomobject]@{ Domain = 'b.example'; Status = 'DPI_RESET'; Detail = ''; Attempts = 1; Ok = 0 }
        )
        ConvertTo-ZidSiteSummary -Site $sites | Should -BeExactly 'a.example OK (10/10 ok), b.example DPI_RESET (0/1 ok)'
    }
    It 'hasil tanpa hitungan (data lama) -> domain + status aja' {
        ConvertTo-ZidSiteSummary -Site ([pscustomobject]@{ Domain = 'a.example'; Status = 'OK' }) | Should -BeExactly 'a.example OK'
    }
}

Describe 'Invoke-ZidPresetProbe' {
    BeforeEach {
        $env:ZID_DATA_DIR = Join-Path $TestDrive ('data-' + [guid]::NewGuid().ToString('N'))
        Mock Get-ZidBundlePath { 'C:\zid\vendor\zapret-win-bundle' }
        Mock Test-ZidEngineArgument { [pscustomobject]@{ Ok = $true; Output = '' } }
        Mock Start-ZidEngineForeground { [pscustomobject]@{ ArgsFile = 'x'; Process = $null } }
        Mock Stop-ZidEngineForeground { }
        Mock Write-ZidLog { }
        $script:Presets = @(
            [pscustomobject]@{ id = 'P1'; https = '--dpi-desync=multisplit'; http = '--hostcase' }
            [pscustomobject]@{ id = 'P2'; https = '--dpi-desync=fake --dpi-desync-fooling=badsum'; http = $null }
        )
        $script:Engine = 'off'
        Mock Start-ZidEngineForeground { $script:Engine = ($Argument -join ' '); [pscustomobject]@{ ArgsFile = 'x'; Process = $null } }
        Mock Stop-ZidEngineForeground { $script:Engine = 'off' }
    }
    It 'semua situs udah kebuka tanpa winws -> NeedBypass false, engine nggak dinyalain' {
        Mock Test-ZidSite { [pscustomobject]@{ Domain = $Domain; Status = 'OK'; Detail = ''; Attempts = 1 } }
        $r = Invoke-ZidPresetProbe -Domain 'a.example' -Preset $script:Presets
        $r.NeedBypass | Should -BeFalse
        Should -Invoke Start-ZidEngineForeground -Times 0 -Exactly
    }
    It 'DNS_BLOCKED -> berhenti: winws nggak bisa benerin DNS, suruh dns on' {
        Mock Test-ZidSite { [pscustomobject]@{ Domain = $Domain; Status = 'DNS_BLOCKED'; Detail = ''; Attempts = 1 } }
        $r = Invoke-ZidPresetProbe -Domain 'a.example' -Preset $script:Presets
        $r.DnsBlocked | Should -BeTrue
        Should -Invoke Start-ZidEngineForeground -Times 0 -Exactly
    }
    It 'P1 gagal, P2 tembus -> pemenang P2, engine selalu dimatiin' {
        Mock Test-ZidSite {
            if ($script:Engine -match 'badsum') { [pscustomobject]@{ Domain = $Domain; Status = 'OK'; Detail = ''; Attempts = 3 } }
            else { [pscustomobject]@{ Domain = $Domain; Status = 'DPI_RESET'; Detail = ''; Attempts = 1 } }
        }
        $r = Invoke-ZidPresetProbe -Domain 'a.example' -Preset $script:Presets
        $r.NeedBypass | Should -BeTrue
        $r.Winner.id | Should -Be 'P2'
        Should -Invoke Start-ZidEngineForeground -Times 2 -Exactly
        Should -Invoke Stop-ZidEngineForeground -Times 2 -Exactly
    }
    It 'REGRESI 2026-12-01: preset harus OK 10/10 (DPI Telkomsel bocor 3/10, 3/3 bisa lolos kebetulan)' {
        Mock Test-ZidSite { [pscustomobject]@{ Domain = $Domain; Status = $(if ($script:Engine -eq 'off') { 'DPI_RESET' } else { 'OK' }); Detail = ''; Attempts = 10 } }
        Invoke-ZidPresetProbe -Domain 'a.example' -Preset $script:Presets | Out-Null
        Should -Invoke Test-ZidSite -ParameterFilter { $Attempts -eq 10 -and -not $AllAttempts }
    }
    It 'baseline tanpa bypass ngukur semua 10 percobaan (tingkat bocor DPI)' {
        Mock Test-ZidSite { [pscustomobject]@{ Domain = $Domain; Status = 'DPI_RESET'; Detail = ''; Attempts = 10; Ok = 3 } }
        $r = Invoke-ZidPresetProbe -Domain 'a.example' -Preset $script:Presets
        Should -Invoke Test-ZidSite -Times 1 -Exactly -ParameterFilter { $Attempts -eq 10 -and $AllAttempts }
        $r.Baseline[0].Ok | Should -Be 3
        # Dicatat ke log juga: 2026-12-01 19:07 tingkat bocornya cuma muncul di layar.
        Should -Invoke Write-ZidLog -ParameterFilter { $Message -eq 'tanpa bypass: a.example DPI_RESET (3/10 ok)' }
    }
    It 'hostlist sementara isinya domain uji (bukan hostlist asli)' {
        Mock Test-ZidSite { [pscustomobject]@{ Domain = $Domain; Status = $(if ($script:Engine -eq 'off') { 'DPI_RESET' } else { 'OK' }); Detail = ''; Attempts = 3 } }
        Invoke-ZidPresetProbe -Domain 'a.example', 'b.example' -Preset $script:Presets | Out-Null
        Should -Invoke Start-ZidEngineForeground -ParameterFilter {
            $hostlist = @($Argument | Where-Object { $_ -like '--hostlist=*' })[0] -replace '^--hostlist="?', '' -replace '"$', ''
            (Test-Path -LiteralPath $hostlist) -and ((Get-Content -LiteralPath $hostlist) -join ',') -eq 'a.example,b.example'
        }
    }
    It 'winws gagal start (misal driver ditolak HVCI) -> berhenti, error dibawa' {
        Mock Test-ZidSite { [pscustomobject]@{ Domain = $Domain; Status = 'DPI_RESET'; Detail = ''; Attempts = 1 } }
        Mock Start-ZidEngineForeground { throw "winws keluar: A driver can't load on this device" }
        $r = Invoke-ZidPresetProbe -Domain 'a.example' -Preset $script:Presets
        $r.EngineError | Should -Match "driver can't load"
        $r.Winner | Should -BeNullOrEmpty
    }
    It 'argumen preset ditolak --dry-run -> preset dilewatin, nggak di-start' {
        Mock Test-ZidSite { [pscustomobject]@{ Domain = $Domain; Status = 'DPI_RESET'; Detail = ''; Attempts = 1 } }
        Mock Test-ZidEngineArgument { [pscustomobject]@{ Ok = $false; Output = 'invalid option' } }
        $r = Invoke-ZidPresetProbe -Domain 'a.example' -Preset $script:Presets
        Should -Invoke Start-ZidEngineForeground -Times 0 -Exactly
        @($r.Results | Where-Object { $_.Error -match 'invalid' }).Count | Should -Be 2
    }
}

Describe 'Save-ZidNetworkProfile / Get-ZidNetworkProfile (file beneran di TestDrive)' {
    BeforeEach {
        $env:ZID_DATA_DIR = Join-Path $TestDrive ('data-' + [guid]::NewGuid().ToString('N'))
        Mock Write-ZidLog { }
        $script:Net = [pscustomobject]@{ Key = 'abc123def456'; Name = 'rumah' }
        $script:FakeSrc = Join-Path $TestDrive 'tls_clienthello_iana_org.bin'
        Set-Content -LiteralPath $script:FakeSrc -Value 'fake'
    }
    It 'simpen json + file @args + salin fake .bin, terus kebaca lagi' {
        $converted = [pscustomobject]@{
            Arguments = @('--comment=zapret-id', '--wf-tcp=443', '--filter-tcp=443', '--filter-l7=tls', '--hostlist=C:\h.txt', '--dpi-desync=multisplit')
            FakeFiles = @([pscustomobject]@{ Source = $script:FakeSrc; Destination = (Join-Path $env:ZID_DATA_DIR 'fake\tls_clienthello_iana_org.bin') })
        }
        $profiles = @([pscustomobject]@{ Kind = 'tls'; Strategy = '--dpi-desync=multisplit'; Source = 'preset P1' })
        $saved = Save-ZidNetworkProfile -Network $script:Net -WinwsProfile $profiles -Source 'preset P1' -Reason 'tembus' -Domain 'a.example' -Converted $converted
        $saved.NeedBypass | Should -BeTrue
        (Get-Content -LiteralPath $saved.ArgsPath -Raw) | Should -BeExactly ((($converted.Arguments) | ForEach-Object { $_ + "`r`n" }) -join '')
        Test-Path -LiteralPath (Join-Path $env:ZID_DATA_DIR 'fake\tls_clienthello_iana_org.bin') | Should -BeTrue
        $read = Get-ZidNetworkProfile -NetworkKey 'abc123def456'
        $read.source | Should -Be 'preset P1'
        $read.networkName | Should -Be 'rumah'
        $read.profiles[0].Strategy | Should -Be '--dpi-desync=multisplit'
    }
    It 'profil kosong = jaringan nggak butuh bypass, nggak ada file @args' {
        $saved = Save-ZidNetworkProfile -Network $script:Net -WinwsProfile @() -Source 'tanpa bypass'
        $saved.NeedBypass | Should -BeFalse
        $saved.ArgsPath | Should -BeNullOrEmpty
        (Get-ZidNetworkProfile -NetworkKey 'abc123def456').needBypass | Should -BeFalse
    }
    It 'strategi pakai fooling ts -> UsesTs' {
        $converted = [pscustomobject]@{ Arguments = @('--wf-tcp=80'); FakeFiles = @() }
        $profiles = @([pscustomobject]@{ Kind = 'http'; Strategy = '--dpi-desync=hostfakesplit --dpi-desync-fooling=ts'; Source = 'x' })
        (Save-ZidNetworkProfile -Network $script:Net -WinwsProfile $profiles -Source 'blockcheck' -Converted $converted).UsesTs | Should -BeTrue
    }
    It 'belum ada profil -> null' {
        Get-ZidNetworkProfile -NetworkKey 'nggakada000' | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-ZidProbe (alur probe, semua di-mock)' {
    BeforeAll {
        function Invoke-Probe([hashtable]$Splat = @{ Domain = 'a.example' }) {
            $script:Thrown = $null
            $lines = New-Object -TypeName 'System.Collections.Generic.List[string]'
            try { Invoke-ZidProbe @Splat 6>&1 | ForEach-Object { $lines.Add([string]$_) } } catch { $script:Thrown = $_ }
            $lines -join "`n"
        }
        $script:RealLog = ConvertFrom-ZidBlockcheckLog -Content ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures\real-telkomsel-strategies.log')))
    }
    BeforeEach {
        $env:ZID_DATA_DIR = Join-Path $TestDrive ('data-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $env:ZID_DATA_DIR | Out-Null
        Set-Content -LiteralPath (Join-Path $env:ZID_DATA_DIR 'hostlist.txt') -Value 'a.example'
        Mock Get-ZidNetworkKey { [pscustomobject]@{ Key = 'abc123def456'; Name = 'rumah' } }
        Mock Get-ZidBundlePath { 'C:\zid\vendor\zapret-win-bundle' }
        Mock Invoke-ZidEnginePreflight { }
        Mock Test-ZidEngineArgument { [pscustomobject]@{ Ok = $true; ExitCode = 0; Output = '' } }
        Mock Save-ZidNetworkProfile { [pscustomobject]@{ ProfilePath = 'p'; ArgsPath = 'a'; NeedBypass = (@($WinwsProfile).Count -gt 0); UsesTs = $false } }
        Mock Copy-Item { }
        Mock Write-ZidLog { }
        Mock Invoke-ZidBlockcheck { [pscustomobject]@{ Result = $script:RealLog; LogPath = 'C:\logs\blockcheck-x.log' } }
        Mock Invoke-ZidProfileTrial { [pscustomobject]@{ Results = @(); Winner = $Trial[0]; EngineError = $null } }
        Mock Invoke-ZidPresetProbe {
            [pscustomobject]@{ NeedBypass = $true; DnsBlocked = $false; Baseline = @(); Results = @(); EngineError = $null
                Winner = [pscustomobject]@{ id = 'P2'; https = '--dpi-desync=fake --dpi-desync-fooling=badsum'; http = $null } }
        }
    }
    It 'TEMUAN 2026-12-01: preflight (stack lain, winws nyasar) jalan SEBELUM uji tanpa bypass' {
        $script:Order = New-Object -TypeName 'System.Collections.Generic.List[string]'
        Mock Invoke-ZidEnginePreflight { $script:Order.Add('preflight') }
        Mock Invoke-ZidPresetProbe {
            $script:Order.Add('preset')
            [pscustomobject]@{ NeedBypass = $false; DnsBlocked = $false; Baseline = @(); Results = @(); EngineError = $null; Winner = $null }
        }
        Invoke-Probe | Out-Null
        @($script:Order) | Should -Be @('preflight', 'preset')
    }
    It 'preset tembus -> profil preset disimpen, blockcheck NGGAK jalan, argumen final pakai hostlist asli + --dry-run' {
        Invoke-Probe | Out-Null
        $script:Thrown | Should -BeNullOrEmpty
        Should -Invoke Invoke-ZidBlockcheck -Times 0 -Exactly
        Should -Invoke Save-ZidNetworkProfile -Times 1 -Exactly -ParameterFilter { $Source -eq 'preset P2' }
        $real = Join-Path $env:ZID_DATA_DIR 'hostlist.txt'
        Should -Invoke Test-ZidEngineArgument -ParameterFilter { $Argument -contains "--hostlist=$real" }
    }
    It 'semua preset gagal -> blockcheck quick, kandidat diverifikasi, profil blockcheck' {
        Mock Invoke-ZidPresetProbe { [pscustomobject]@{ NeedBypass = $true; DnsBlocked = $false; Baseline = @(); Results = @(); EngineError = $null; Winner = $null } }
        Invoke-Probe | Out-Null
        Should -Invoke Invoke-ZidBlockcheck -ParameterFilter { $ScanLevel -eq 'quick' }
        Should -Invoke Invoke-ZidProfileTrial -ParameterFilter {
            @($Trial).Count -eq 10 -and @($Trial[0].Profiles | ForEach-Object Kind) -join ',' -eq 'http,tls' -and
            $Trial[0].Profiles[0].Strategy -eq '--hostcase' -and $Attempts -eq 10 -and
            $Trial[0].Name -eq 'kandidat 1 (tls1.3)' -and $Trial[5].Name -eq 'kandidat 6 (tls1.2)'
        }
        Should -Invoke Save-ZidNetworkProfile -ParameterFilter { $Source -eq 'blockcheck' }
    }
    It '-Full -> langsung blockcheck standard, preset dilewatin' {
        Invoke-Probe -Splat @{ Domain = 'a.example'; Full = $true } | Out-Null
        Should -Invoke Invoke-ZidPresetProbe -Times 0 -Exactly
        Should -Invoke Invoke-ZidBlockcheck -ParameterFilter { $ScanLevel -eq 'standard' }
    }
    It 'nggak butuh bypass -> profil kosong disimpen, nggak ada winws' {
        Mock Invoke-ZidPresetProbe { [pscustomobject]@{ NeedBypass = $false; DnsBlocked = $false; Baseline = @(); Results = @(); EngineError = $null; Winner = $null } }
        Invoke-Probe | Should -Match 'nggak butuh winws'
        Should -Invoke Save-ZidNetworkProfile -ParameterFilter { @($WinwsProfile).Count -eq 0 }
        Should -Invoke Test-ZidEngineArgument -Times 0 -Exactly
    }
    It 'DNS masih diblok -> berhenti, suruh dns on' {
        Mock Invoke-ZidPresetProbe { [pscustomobject]@{ NeedBypass = $true; DnsBlocked = $true; Baseline = @(); Results = @(); EngineError = $null; Winner = $null } }
        Invoke-Probe | Should -Match 'dns on'
        $script:Thrown.FullyQualifiedErrorId | Should -Be 'ZidHandled'
        Should -Invoke Save-ZidNetworkProfile -Times 0 -Exactly
    }
    It "driver ditolak (HVCI) -> jelasin + arahin ke doctor, NGGAK nyuruh matiin keamanan" {
        Mock Invoke-ZidPresetProbe { [pscustomobject]@{ NeedBypass = $true; DnsBlocked = $false; Baseline = @(); Results = @(); Winner = $null; EngineError = "winws keluar (exit 1): A driver can't load on this device" } }
        $text = Invoke-Probe
        $script:Thrown.FullyQualifiedErrorId | Should -Be 'ZidHandled'
        $text | Should -Match 'driver windivert ditolak'
        $text | Should -Match 'zid\.ps1 doctor'
        $text | Should -Not -Match '(?i)matiin memory integrity|disable'
    }
    It 'argumen final ditolak --dry-run -> profil NGGAK disimpen' {
        Mock Test-ZidEngineArgument { [pscustomobject]@{ Ok = $false; ExitCode = 1; Output = 'bad option' } }
        Invoke-Probe | Should -Match 'ditolak --dry-run'
        Should -Invoke Save-ZidNetworkProfile -Times 0 -Exactly
    }
    It 'kandidat blockcheck nggak ada yang lolos -> berhenti, scan quick nyaranin -Full' {
        Mock Invoke-ZidPresetProbe { [pscustomobject]@{ NeedBypass = $true; DnsBlocked = $false; Baseline = @(); Results = @(); EngineError = $null; Winner = $null } }
        Mock Invoke-ZidProfileTrial { [pscustomobject]@{ Results = @(); Winner = $null; EngineError = $null } }
        Invoke-Probe | Should -Match 'probe -Full'
        Should -Invoke Save-ZidNetworkProfile -Times 0 -Exactly
    }
    It 'domain uji belum ada di hostlist -> diperingatin + perintah nambahin' {
        Invoke-Probe -Splat @{ Domain = 'b.example' } | Should -Match "Add-Content .*b\.example"
    }
    It 'strategi butuh ts -> diingetin nyalain timestamps' {
        Mock Save-ZidNetworkProfile { [pscustomobject]@{ ProfilePath = 'p'; ArgsPath = 'a'; NeedBypass = $true; UsesTs = $true } }
        Invoke-Probe | Should -Match 'timestamps=enabled'
    }
    It 'tanpa -Domain -> 3 domain pertama hostlist' {
        Set-Content -LiteralPath (Join-Path $env:ZID_DATA_DIR 'hostlist.txt') -Value "# daftar`na.example`nb.example`nc.example`nd.example"
        Invoke-Probe -Splat @{} | Out-Null
        Should -Invoke Invoke-ZidPresetProbe -ParameterFilter { ($Domain -join ',') -eq 'a.example,b.example,c.example' }
    }
    It 'tanpa -Domain dan tanpa hostlist -> berhenti, kasih tau path hostlist' {
        Remove-Item -LiteralPath (Join-Path $env:ZID_DATA_DIR 'hostlist.txt')
        Invoke-Probe -Splat @{} | Should -Match 'hostlist\.txt'
        $script:Thrown.FullyQualifiedErrorId | Should -Be 'ZidHandled'
    }
}
# Fase 6: belum diimplementasi. -Skip dicabut satu-satu pas diisi.
Describe 'ConvertFrom-ZidServiceDescription (F6)' {
    It 'format zid -> nama, key, source' {
        $r = ConvertFrom-ZidServiceDescription -Description 'zapret-id: winws pakai profil jaringan hotspot 3 (519edada19b5), preset P3b'
        $r.NetworkName | Should -Be 'hotspot 3'
        $r.NetworkKey | Should -Be '519edada19b5'
        $r.Source | Should -Be 'preset P3b'
    }
    It 'nama jaringan ada spasi dan kurung -> key dari kurung terakhir' {
        $r = ConvertFrom-ZidServiceDescription -Description 'zapret-id: winws pakai profil jaringan kafe (lt 2) (abc123def456), blockcheck quick'
        $r.NetworkName | Should -Be 'kafe (lt 2)'
        $r.NetworkKey | Should -Be 'abc123def456'
        $r.Source | Should -Be 'blockcheck quick'
    }
    It 'description kosong / bukan format zid -> $null' {
        ConvertFrom-ZidServiceDescription -Description '' | Should -BeNullOrEmpty
        ConvertFrom-ZidServiceDescription -Description 'service lain' | Should -BeNullOrEmpty
    }
}

Describe 'ConvertTo-ZidStatusAdvice (F6)' {
    BeforeAll {
        function Get-Svc([string]$State = 'Running') {
            [pscustomobject]@{ Exists = [bool]$State; State = $State }
        }
        function Get-Site([string[]]$Status) {
            $i = 0
            foreach ($s in $Status) { $i++; [pscustomobject]@{ Domain = "d$i.example"; Status = $s } }
        }
        function Get-Advice([object]$Service, [object[]]$Site, [string]$ServiceKey = 'k1', [string]$NetworkKey = 'k1') {
            # Koma: biar array 0/1 elemen nggak dibuka jadi $null / objek tunggal.
            , @(ConvertTo-ZidStatusAdvice -Service $Service -Site @($Site) -ServiceKey $ServiceKey -NetworkKey $NetworkKey)
        }
    }
    It 'ada DNS_BLOCKED -> cuma saran dns on (DNS dulu, baru DPI)' {
        $a = Get-Advice -Service (Get-Svc 'Stopped') -Site (Get-Site 'DNS_BLOCKED', 'DPI_RESET')
        $a.Count | Should -Be 1
        $a[0].Command | Should -Be '.\zid.ps1 dns on'
    }
    It 'DPI_RESET + service mati -> saran on' {
        $a = Get-Advice -Service (Get-Svc 'Stopped') -Site (Get-Site 'DPI_RESET')
        @($a | ForEach-Object Command) | Should -Be @('.\zid.ps1 on')
    }
    It 'HTTP_REDIRECT + service belum dipasang -> saran on' {
        $a = Get-Advice -Service (Get-Svc '') -Site (Get-Site 'HTTP_REDIRECT') -ServiceKey ''
        @($a | ForEach-Object Command) | Should -Be @('.\zid.ps1 on')
    }
    It 'DPI_RESET + service jalan -> saran probe' {
        $a = Get-Advice -Service (Get-Svc 'Running') -Site (Get-Site 'DPI_RESET')
        @($a | ForEach-Object Command) | Should -Be @('.\zid.ps1 probe')
    }
    It 'service jalan pakai profil jaringan lain -> saran on, nggak dobel sama saran DPI' {
        $a = Get-Advice -Service (Get-Svc 'Running') -Site (Get-Site 'DPI_RESET') -ServiceKey 'lama' -NetworkKey 'baru'
        @($a | ForEach-Object Command) | Should -Be @('.\zid.ps1 on')
        $a[0].Label | Should -Match 'jaringan lain'
    }
    It 'F7: service dikunci (--nlm-filter) ke jaringan lain + semua OK -> nggak ada saran' {
        $a = @(ConvertTo-ZidStatusAdvice -Service (Get-Svc 'Running') -Site @(Get-Site 'OK') -ServiceKey 'lama' -NetworkKey 'baru' -Locked $true)
        $a.Count | Should -Be 0
    }
    It 'F7: service dikunci ke jaringan lain + DPI_RESET -> saran on, bukan probe' {
        $a = @(ConvertTo-ZidStatusAdvice -Service (Get-Svc 'Running') -Site @(Get-Site 'DPI_RESET') -ServiceKey 'lama' -NetworkKey 'baru' -Locked $true)
        @($a | ForEach-Object Command) | Should -Be @('.\zid.ps1 on')
        $a[0].Label | Should -Match 'pindah'
    }
    It 'IP_BLOCKED? -> bilang zid nggak bisa, tanpa perintah' {
        $a = Get-Advice -Service (Get-Svc 'Running') -Site (Get-Site 'IP_BLOCKED?')
        $a.Count | Should -Be 1
        $a[0].Command | Should -BeNullOrEmpty
        $a[0].Label | Should -Match 'vpn'
    }
    It 'TIMEOUT -> saran cek dns status' {
        $a = Get-Advice -Service (Get-Svc 'Running') -Site (Get-Site 'TIMEOUT')
        @($a | ForEach-Object Command) | Should -Be @('.\zid.ps1 dns status')
    }
    It 'semua OK -> nggak ada saran' {
        (Get-Advice -Service (Get-Svc 'Stopped') -Site (Get-Site 'OK', 'OK')).Count | Should -Be 0
    }
}

Describe 'Get-ZidStatus (F6)' {
    BeforeAll {
        function Invoke-Status {
            $script:Thrown = $null
            $lines = New-Object -TypeName 'System.Collections.Generic.List[string]'
            try { Get-ZidStatus 6>&1 | ForEach-Object { $lines.Add([string]$_) } } catch { $script:Thrown = $_ }
            $lines -join "`n"
        }
        function Get-FakeSite([string]$Domain, [string]$Status = 'OK', [int]$Ok = 3) {
            [pscustomobject]@{ Domain = $Domain; Status = $Status; Detail = ''; Attempts = 3; Ok = $Ok }
        }
    }
    BeforeEach {
        $env:ZID_DATA_DIR = Join-Path $TestDrive ('data-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $env:ZID_DATA_DIR | Out-Null
        Set-Content -LiteralPath (Join-Path $env:ZID_DATA_DIR 'hostlist.txt') -Value "a.example`r`n# komentar`r`nb.example"
        Mock Test-ZidAdmin { $false }
        Mock Get-ZidServiceState { [pscustomobject]@{ Exists = $true; State = 'Running'; StartMode = 'Auto'; PathName = 'x'; ProcessId = 42
                Description = 'zapret-id: winws pakai profil jaringan hotspot 3 (k1), preset P3b' } }
        Mock Get-ZidNetworkKey { [pscustomobject]@{ Key = 'k1'; Name = 'hotspot 3' } }
        Mock Get-ZidDnsSummary { [pscustomobject]@{ Section = 'dns'; Status = 'Ok'; Text = 'doh aktif'; Detail = @('cloudflare-security'); Next = '' } }
        Mock Test-ZidSite { Get-FakeSite -Domain $Domain }
        Mock Invoke-ZidServiceAction { }
        Mock Invoke-ZidDnsAction { }
        Mock Write-ZidLog { }
    }
    It 'nggak butuh admin, nggak ngubah apa-apa' {
        $text = Invoke-Status
        $script:Thrown | Should -BeNullOrEmpty
        $text | Should -Match 'service jalan'
        $text | Should -Match 'doh aktif'
        Should -Invoke Invoke-ZidServiceAction -Times 0 -Exactly
        Should -Invoke Invoke-ZidDnsAction -Times 0 -Exactly
    }
    It 'tiap domain hostlist diuji 3x pakai -AllAttempts, komentar dilewatin' {
        Invoke-Status | Out-Null
        Should -Invoke Test-ZidSite -Times 2 -Exactly -ParameterFilter { $Attempts -eq 3 -and $AllAttempts }
        Should -Invoke Test-ZidSite -Times 1 -Exactly -ParameterFilter { $Domain -eq 'b.example' }
        Should -Invoke Write-ZidLog -ParameterFilter { $Command -eq 'status' -and $Message -match 'a\.example OK' }
    }
    It 'hostlist kosong -> kasih tau cara ngisi, nggak nguji' {
        Set-Content -LiteralPath (Join-Path $env:ZID_DATA_DIR 'hostlist.txt') -Value '# kosong'
        $text = Invoke-Status
        $text | Should -Match 'hostlist kosong'
        $text | Should -Match 'hostlist\.txt'
        Should -Invoke Test-ZidSite -Times 0 -Exactly
    }
    It 'service belum dipasang -> tetap nguji situs, DPI_RESET -> saran on' {
        Mock Get-ZidServiceState { [pscustomobject]@{ Exists = $false; State = ''; StartMode = ''; PathName = ''; ProcessId = 0; Description = '' } }
        Mock Test-ZidSite { Get-FakeSite -Domain $Domain -Status 'DPI_RESET' -Ok 1 }
        $text = Invoke-Status
        $text | Should -Match 'service belum dipasang'
        $text | Should -Match 'DPI_RESET - 1/3 ok'
        $text | Should -Match '\.\\zid\.ps1 on'
    }
    It 'service jalan pakai profil jaringan lain -> peringatan + saran on' {
        Mock Get-ZidNetworkKey { [pscustomobject]@{ Key = 'k2'; Name = 'rumah' } }
        $text = Invoke-Status
        $text | Should -Match 'service pakai profil jaringan lain - hotspot 3'
        $text | Should -Match '\.\\zid\.ps1 on'
    }
    It 'F7: service dikunci ke jaringan lain -> info diem, bukan peringatan; semua OK -> nggak ada saran on' {
        Mock Get-ZidServiceState { [pscustomobject]@{ Exists = $true; State = 'Running'; StartMode = 'Auto'; ProcessId = 42
                PathName = '"C:\x\winws.exe" --comment=zapret-id "--nlm-filter=hotspot 3" --wf-tcp=443'
                Description = 'zapret-id: winws pakai profil jaringan hotspot 3 (k1), preset P3b' } }
        Mock Get-ZidNetworkKey { [pscustomobject]@{ Key = 'k2'; Name = 'rumah' } }
        $text = Invoke-Status
        $text | Should -Match 'aktif cuma di hotspot 3'
        $text | Should -Match '- service diem di jaringan ini'
        $text | Should -Not -Match 'service pakai profil jaringan lain'
        $text | Should -Not -Match 'zid\.ps1 on'
    }
    It 'DNS_BLOCKED -> saran dns on aja' {
        Mock Test-ZidSite { Get-FakeSite -Domain $Domain -Status 'DNS_BLOCKED' -Ok 0 }
        $text = Invoke-Status
        $text | Should -Match 'dns on'
        $text | Should -Not -Match 'zid\.ps1 probe'
    }
    It 'semua OK -> bilang semua kebuka' {
        Invoke-Status | Should -Match 'semua domain kebuka'
    }
}
