# Strategy.Tests.ps1 -- Pester 5. Konversi strategi -> argumen winws + pemilihan kandidat.
# Pakai log blockcheck asli Telkomsel (fixture disamarkan) biar aturan pemilihan diuji ke data nyata.

BeforeAll {
    foreach ($file in 'Ui', 'Log', 'Blockcheck', 'Strategy') {
        . (Join-Path $PSScriptRoot "..\src\$file.ps1")
    }
    $script:Real = ConvertFrom-ZidBlockcheckLog -Content ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures\real-telkomsel-strategies.log')))
    $script:Bundle = 'C:\zid\vendor\zapret-win-bundle'
    $script:Hostlist = 'C:\ProgramData\zapret-id\hostlist.txt'
    $script:FakeDir = 'C:\ProgramData\zapret-id\fake'
    function Get-Entry([string]$Test, [string]$Domain, [string]$Status = 'Strategy', [string]$Strategy) {
        [pscustomobject]@{ Test = $Test; IpVersion = 4; Domain = $Domain; Value = ''; Status = $Status; Daemon = 'winws'; Strategy = $Strategy }
    }
    function Get-Result([object[]]$Entries, [object[]]$Common = @()) {
        [pscustomobject]@{ Completed = $true; DohFailed = $false; Entries = $Entries; Common = $Common }
    }
}

Describe 'ConvertTo-ZidStrategyText' {
    It 'buang --wf-* milik blockcheck, rapihin spasi' {
        ConvertTo-ZidStrategyText -Strategy '--wf-l3=ipv4  --wf-tcp=443 --dpi-desync=multisplit   --dpi-desync-split-pos=2' |
            Should -BeExactly '--dpi-desync=multisplit --dpi-desync-split-pos=2'
    }
}

Describe 'Get-ZidStrategyScore' {
    It 'hitung mode desync, ts, repeats, token' {
        $s = Get-ZidStrategyScore -Strategy '--dpi-desync=fake,multidisorder --dpi-desync-fooling=badseq,ts --dpi-desync-repeats=6'
        $s.DesyncModes | Should -Be 2
        $s.UsesTs | Should -BeTrue
        $s.Repeats | Should -Be 6
        $s.Tokens | Should -Be 3
    }
    It 'tanpa --dpi-desync (misal --hostcase) -> 0 mode, repeats 1' {
        $s = Get-ZidStrategyScore -Strategy '--hostcase'
        $s.DesyncModes | Should -Be 0
        $s.Repeats | Should -Be 1
        $s.UsesTs | Should -BeFalse
    }
    It '"ts" di dalam kata lain bukan fooling ts' {
        (Get-ZidStrategyScore -Strategy '--dpi-desync=fake --dpi-desync-fooling=badseq --dpi-desync-fake-tls-mod=rnd,dupsid').UsesTs | Should -BeFalse
    }
}

Describe 'Select-ZidBestStrategy' {
    It 'LOG ASLI Telkomsel: tls1.2 & tls1.3 nggak beririsan -> kandidat tls1.3 duluan, terus tls1.2, alasan dicatat' {
        $s = Select-ZidBestStrategy -Result $script:Real -Max 5
        @($s.Tls[0..4] | ForEach-Object Source | Select-Object -Unique) | Should -Be @('blockcheck tls1.3')
        @($s.Tls[5..9] | ForEach-Object Source | Select-Object -Unique) | Should -Be @('blockcheck tls1.2')
        ($s.Reason -join ' ') | Should -Match 'tls1.2 dan tls1.3 nggak punya strategi yang sama'
    }
    It 'REGRESI 2026-12-01 19:17 (REPEATS=5): satu strategi per versi, beda -> dua-duanya diverifikasi (tls1.2 dulu nggak pernah dicoba)' {
        $r = Get-Result @(
            Get-Entry -Test 'curl_test_https_tls12' -Domain 'a.example' -Status 'Strategy' -Strategy '--wf-l3=ipv4 --wf-tcp=443 --dpi-desync=multisplit --dpi-desync-split-pos=host+1'
            Get-Entry -Test 'curl_test_https_tls13' -Domain 'a.example' -Status 'Strategy' -Strategy '--wf-l3=ipv4 --wf-tcp=443 --dpi-desync=fake,multisplit --dpi-desync-ttl=1 --dpi-desync-split-pos=1,midsld'
        )
        $tls = @((Select-ZidBestStrategy -Result $r).Tls)
        @($tls | ForEach-Object Source) | Should -Be @('blockcheck tls1.3', 'blockcheck tls1.2')
        $tls[1].Strategy | Should -Be '--dpi-desync=multisplit --dpi-desync-split-pos=host+1'
    }
    It 'strategi yang ada di dua versi nggak dicoba dua kali' {
        $r = Get-Result @(
            Get-Entry -Test 'curl_test_https_tls12' -Domain 'a.example' -Status 'Strategy' -Strategy '--dpi-desync=multisplit'
            Get-Entry -Test 'curl_test_https_tls13' -Domain 'a.example' -Status 'Strategy' -Strategy '--dpi-desync=multisplit'
        )
        @((Select-ZidBestStrategy -Result $r).Tls).Count | Should -Be 1
    }
    It 'LOG ASLI: kandidat TLS teratas tanpa ts dan mode desync paling sedikit' {
        $top = (Select-ZidBestStrategy -Result $script:Real).Tls[0]
        $top.Score.UsesTs | Should -BeFalse
        $min = @($script:Real.Entries | Where-Object Test -EQ 'curl_test_https_tls13' | ForEach-Object { (Get-ZidStrategyScore -Strategy $_.Strategy).DesyncModes } | Measure-Object -Minimum).Minimum
        $top.Score.DesyncModes | Should -Be $min
    }
    It 'LOG ASLI: skor seri -> urutan blockcheck menang (syndata #18 NGGAK naik ke depan)' {
        $tls = @((Select-ZidBestStrategy -Result $script:Real -Max 5).Tls)
        $tls[0].Strategy | Should -Be '--dpi-desync=multidisorder --dpi-desync-split-pos=1'
        @($tls | Where-Object { $_.Strategy -eq '--dpi-desync=syndata' }) | Should -BeNullOrEmpty
    }
    It 'LOG ASLI: http teratas --hostcase (0 mode desync), strategi ts paling bawah' {
        $s = Select-ZidBestStrategy -Result $script:Real -Max 100
        $s.Http[0].Strategy | Should -Be '--hostcase'
        $s.Http[-1].Score.UsesTs | Should -BeTrue
    }
    It 'kandidat dibatasin -Max per versi TLS (5 tls1.3 + 5 tls1.2)' {
        @((Select-ZidBestStrategy -Result $script:Real -Max 5).Tls).Count | Should -Be 10
    }
    It 'strategi yang ada di tls1.2 DAN tls1.3 menang walau lebih ribet' {
        $r = Get-Result @(
            Get-Entry -Test 'curl_test_https_tls12' -Domain 'a.example' -Status 'Strategy' -Strategy '--wf-tcp=443 --dpi-desync=fake,multisplit --dpi-desync-split-pos=1'
            Get-Entry -Test 'curl_test_https_tls13' -Domain 'a.example' -Status 'Strategy' -Strategy '--wf-tcp=443 --dpi-desync=multisplit --dpi-desync-split-pos=2'
            Get-Entry -Test 'curl_test_https_tls13' -Domain 'a.example' -Status 'Strategy' -Strategy '--wf-tcp=443 --dpi-desync=fake,multisplit --dpi-desync-split-pos=1'
        )
        $top = (Select-ZidBestStrategy -Result $r).Tls[0]
        $top.Strategy | Should -Be '--dpi-desync=fake,multisplit --dpi-desync-split-pos=1'
        $top.InBoth | Should -BeTrue
    }
    It 'tls kebuka tanpa bypass -> nggak ada profil TLS' {
        $r = Get-Result @(
            Get-Entry -Test 'curl_test_https_tls12' -Domain 'a.example' -Status 'NoBypassNeeded'
            Get-Entry -Test 'curl_test_https_tls13' -Domain 'a.example' -Status 'NoBypassNeeded'
        )
        @((Select-ZidBestStrategy -Result $r).Tls) | Should -BeNullOrEmpty
    }
    It 'cuma tls1.2 yang butuh bypass -> kandidat dari tls1.2' {
        $r = Get-Result @(
            Get-Entry -Test 'curl_test_https_tls12' -Domain 'a.example' -Status 'Strategy' -Strategy '--wf-tcp=443 --dpi-desync=multisplit'
            Get-Entry -Test 'curl_test_https_tls13' -Domain 'a.example' -Status 'NoBypassNeeded'
        )
        (Select-ZidBestStrategy -Result $r).Tls[0].Source | Should -Be 'blockcheck tls1.2'
    }
    It 'beberapa domain -> cuma strategi yang kerja di SEMUA domain' {
        $r = Get-Result @(
            Get-Entry -Test 'curl_test_https_tls13' -Domain 'a.example' -Status 'Strategy' -Strategy '--dpi-desync=multisplit'
            Get-Entry -Test 'curl_test_https_tls13' -Domain 'a.example' -Status 'Strategy' -Strategy '--dpi-desync=fake --dpi-desync-fooling=badseq'
            Get-Entry -Test 'curl_test_https_tls13' -Domain 'b.example' -Status 'Strategy' -Strategy '--dpi-desync=fake --dpi-desync-fooling=badseq'
        )
        @((Select-ZidBestStrategy -Result $r).Tls | ForEach-Object Strategy) | Should -Be @('--dpi-desync=fake --dpi-desync-fooling=badseq')
    }
}

Describe 'ConvertTo-ZidWindowsPath' {
    It '/cygdrive/c/... -> C:\...' {
        ConvertTo-ZidWindowsPath -Path '/cygdrive/c/zid/vendor/a b/x.bin' | Should -Be 'C:\zid\vendor\a b\x.bin'
    }
    It 'bukan /cygdrive -> apa adanya' {
        ConvertTo-ZidWindowsPath -Path 'C:\x.bin' | Should -Be 'C:\x.bin'
    }
}

Describe 'ConvertTo-ZidWinwsArgument' {
    BeforeAll {
        function Get-ConvertedArgument([object[]]$Profiles) {
            ConvertTo-ZidWinwsArgument -WinwsProfile $Profiles -HostlistPath $script:Hostlist -BundlePath $script:Bundle -FakeDirectory $script:FakeDir
        }
        $script:Both = @(
            [pscustomobject]@{ Kind = 'http'; Strategy = '--hostcase' }
            [pscustomobject]@{ Kind = 'tls'; Strategy = '--dpi-desync=multisplit --dpi-desync-split-pos=2' }
        )
    }
    It 'WinDivert global cuma port yang dipakai, profil dipisah --new, tiap profil di-scope hostlist' {
        $a = @((Get-ConvertedArgument $script:Both).Arguments)
        $a | Should -Contain '--wf-tcp=80,443'
        @($a | Where-Object { $_ -eq '--new' }).Count | Should -Be 1
        @($a | Where-Object { $_ -eq "--hostlist=$script:Hostlist" }).Count | Should -Be 2
    }
    It 'urutan profil http: filter -> hostlist -> strategi' {
        $a = @((Get-ConvertedArgument $script:Both).Arguments)
        $i = [array]::IndexOf($a, '--filter-tcp=80')
        $a[$i + 1] | Should -Be '--filter-l7=http'
        $a[$i + 2] | Should -Be "--hostlist=$script:Hostlist"
        $a[$i + 3] | Should -Be '--hostcase'
    }
    It 'cuma TLS -> --wf-tcp=443, filter tls' {
        $a = @((Get-ConvertedArgument @($script:Both[1])).Arguments)
        $a | Should -Contain '--wf-tcp=443'
        $a | Should -Contain '--filter-l7=tls'
        $a | Should -Not -Contain '--new'
    }
    It 'nggak ada desync tanpa hostlist (scoping wajib CLAUDE.md 7)' {
        $a = @((Get-ConvertedArgument $script:Both).Arguments)
        $segments = (($a -join "`n") -split "`n--new`n")
        foreach ($segment in $segments) {
            if ($segment -match '--dpi-desync|--hostcase') { $segment | Should -Match '--hostlist=' }
        }
    }
    It 'LOG ASLI: fake .bin dari /cygdrive dipindah ke folder fake + dicatat buat disalin' {
        $syn = @($script:Real.Entries | Where-Object { $_.Strategy -match 'fake-syndata=/cygdrive' })[0]
        $r = Get-ConvertedArgument @([pscustomobject]@{ Kind = 'tls'; Strategy = (ConvertTo-ZidStrategyText -Strategy $syn.Strategy) })
        @($r.Arguments) | Should -Contain "--dpi-desync-fake-syndata=$script:FakeDir\tls_clienthello_iana_org.bin"
        $r.FakeFiles[0].Source | Should -Be 'C:\zid\vendor\zapret-win-bundle\blockcheck\zapret\files\fake\tls_clienthello_iana_org.bin'
        $r.FakeFiles[0].Destination | Should -Be "$script:FakeDir\tls_clienthello_iana_org.bin"
    }
    It 'LOG ASLI: nilai khusus fake-tls (! dan 0x) nggak diubah' {
        $a = @((Get-ConvertedArgument @([pscustomobject]@{ Kind = 'tls'; Strategy = '--dpi-desync=fake --dpi-desync-fake-tls=0x00000000 --dpi-desync-fake-tls=! --dpi-desync-fake-tls-mod=rnd,rndsni,dupsid' })).Arguments)
        $a | Should -Contain '--dpi-desync-fake-tls=!'
        $a | Should -Contain '--dpi-desync-fake-tls=0x00000000'
    }
    It 'path ada spasi -> di-quote' {
        $r = ConvertTo-ZidWinwsArgument -WinwsProfile @($script:Both[1]) -HostlistPath 'C:\Program Data\h.txt' -BundlePath $script:Bundle -FakeDirectory $script:FakeDir
        @($r.Arguments) | Should -Contain '--hostlist="C:\Program Data\h.txt"'
    }
    It 'profil QUIC -> raw-part filter quic, bukan --wf-udp' {
        $a = @((Get-ConvertedArgument @([pscustomobject]@{ Kind = 'quic'; Strategy = '--dpi-desync=fake' })).Arguments)
        $a | Should -Contain "--wf-raw-part=@$script:Bundle\zapret-winws\windivert.filter\windivert_part.quic_initial_ietf.txt"
        $a | Should -Contain '--filter-udp=443'
        $a | Should -Contain '--filter-l7=quic'
    }
    It 'diawali --comment penanda' {
        @((Get-ConvertedArgument $script:Both).Arguments)[0] | Should -Match '^--comment=zapret-id'
    }
}

Describe 'ConvertTo-ZidArgumentFileText' {
    It 'satu argumen per baris, CRLF' {
        ConvertTo-ZidArgumentFileText -Argument '--wf-tcp=443', '--dpi-desync=multisplit' | Should -BeExactly "--wf-tcp=443`r`n--dpi-desync=multisplit`r`n"
    }
    It '-DryRun -> --dry-run di baris pertama (@file harus jadi satu-satunya argumen)' {
        (ConvertTo-ZidArgumentFileText -Argument '--wf-tcp=443' -DryRun) | Should -BeExactly "--dry-run`r`n--wf-tcp=443`r`n"
    }
}

Describe 'ConvertFrom-ZidPreset' {
    It 'preset P1 -> profil http + tls' {
        $p = [pscustomobject]@{ id = 'P1'; https = '--dpi-desync=multisplit'; http = '--hostcase' }
        $profiles = @(ConvertFrom-ZidPreset -Preset $p)
        @($profiles | ForEach-Object Kind) | Should -Be @('http', 'tls')
        ($profiles | Where-Object Kind -EQ 'tls').Strategy | Should -Be '--dpi-desync=multisplit'
    }
    It 'http null -> cuma tls' {
        @(ConvertFrom-ZidPreset -Preset ([pscustomobject]@{ id = 'P2'; https = '--dpi-desync=fake'; http = $null })).Count | Should -Be 1
    }
}
