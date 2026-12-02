# Zid.Tests.ps1 -- jalanin zid.ps1 beneran: help, dispatch, exit code, gate admin, -WhatIf, log.
# Warna dimatiin (ZID_COLOR=none), log diarahin ke TestDrive.

BeforeDiscovery {
    . (Join-Path $PSScriptRoot '..\src\Environment.ps1')
    $script:IsAdmin = Test-ZidAdmin
}

BeforeAll {
    $script:Zid = Join-Path (Split-Path -Parent $PSScriptRoot) 'zid.ps1'
    $script:Saved = @{ ZID_COLOR = $env:ZID_COLOR; ZID_ASCII = $env:ZID_ASCII; ZID_DATA_DIR = $env:ZID_DATA_DIR }
    $env:ZID_COLOR = 'none'
    $env:ZID_ASCII = '1'
    $env:ZID_DATA_DIR = Join-Path $TestDrive 'data'

    function Invoke-Zid {
        # Output layar zid.ps1 + exit code-nya.
        $global:LASTEXITCODE = -1
        $records = & $script:Zid @args 6>&1
        [pscustomobject]@{
            Text     = (@($records | ForEach-Object { [string]$_ }) -join "`n")
            ExitCode = $global:LASTEXITCODE
        }
    }
}

AfterAll {
    $env:ZID_COLOR = $script:Saved.ZID_COLOR
    $env:ZID_ASCII = $script:Saved.ZID_ASCII
    $env:ZID_DATA_DIR = $script:Saved.ZID_DATA_DIR
    Remove-Module -Name ZapretId -ErrorAction SilentlyContinue
}

Describe 'zid help' {
    It 'tanpa argumen = help, exit 0' {
        $r = Invoke-Zid
        $r.ExitCode | Should -Be 0
        $r.Text | Should -Match 'PERINTAH'
    }
    It 'nyebut perintah <_>' -ForEach @('doctor', 'setup', 'dns on', 'dns off', 'dns status', 'browser on', 'browser off', 'browser status', 'probe', 'on', 'off', 'status', 'uninstall') {
        (Invoke-Zid help).Text | Should -Match ('(?m)^  ' + [regex]::Escape($_) + '\b')
    }
    It 'browser on nyebut opsi -Provider + -Strict, ditandain ADMIN' {
        (Invoke-Zid help).Text | Should -Match '(?m)^  browser on \[-Provider <id>\] \[-Strict\] .*ADMIN$'
    }
    It 'browser status (non-admin) jalan beneran -> exit 0, cuma baca policy' {
        $r = Invoke-Zid browser status
        $r.ExitCode | Should -Be 0
        $r.Text | Should -Match '(?m)^BROWSER'
        $r.Text | Should -Match 'Chrome'
    }
    It 'on nyebut opsi -WinwsLog' {
        (Invoke-Zid help).Text | Should -Match '(?m)^  on \[-WinwsLog\]'
    }
    It 'perintah admin ditandain ADMIN' {
        (Invoke-Zid help).Text | Should -Match '(?m)^  dns on .*ADMIN$'
    }
    It 'perintah non-admin nggak ditandain' {
        (Invoke-Zid help).Text | Should -Match '(?m)^  doctor .*\S$'
        (Invoke-Zid help).Text | Should -Not -Match '(?m)^  doctor .*ADMIN'
    }
    It 'diakhiri langkah berikutnya' {
        (Invoke-Zid help).Text | Should -Match '-> mulai: \.\\zid\.ps1 doctor$'
    }
}

Describe 'zid dispatch' {
    It 'perintah nggak dikenal -> exit 2 + saran help' {
        $r = Invoke-Zid foo
        $r.ExitCode | Should -Be 2
        $r.Text | Should -Match 'nggak dikenal: foo'
        $r.Text | Should -Match '\.\\zid\.ps1 help'
    }
    It 'dns tanpa aksi -> exit 2' {
        (Invoke-Zid dns).ExitCode | Should -Be 2
    }
    It 'status (non-admin) jalan beneran, hostlist kosong -> exit 0 + cara ngisi' {
        $r = Invoke-Zid status
        $r.ExitCode | Should -Be 0
        $r.Text | Should -Match '(?m)^SERVICE'
        $r.Text | Should -Match 'hostlist kosong'
        $r.Text | Should -Match '\.\\zid\.ps1 status$'
    }
    It 'doctor jalan beneran -> exit 0, ada checklist + ringkasan' {
        $r = Invoke-Zid doctor
        $r.ExitCode | Should -Be 0
        $r.Text | Should -Match '(?m)^SISTEM'
        $r.Text | Should -Match 'doctor - \d+ gagal - \d+ peringatan'
    }
    # Catatan: uninstall dipilih karena -WhatIf-nya cuma baca state (service, proses, driver, backup DNS di
    # ZID_DATA_DIR test) dan tiap aksi lewat ShouldProcess. dns on nyentuh cmdlet DnsClientDoh (nggak boleh
    # dijalanin Claude, CLAUDE.md 2), on baca jaringan + profil asli.
    It 'perintah admin dengan -WhatIf jalan tanpa admin, exit 0' {
        $r = Invoke-Zid uninstall -WhatIf
        $r.ExitCode | Should -Be 0
        $r.Text | Should -Not -Match 'belum jadi'
    }
    It 'REGRESI 2026-12-01: -WhatIf nggak bocor ke autoload modul bawaan (baris "What if: Set/New Alias")' {
        # Proses baru: di sesi Pester ini CimCmdlets udah ke-load, jadi bug-nya nggak bakal muncul.
        # off -WhatIf cuma baca state service (Win32_Service), nggak ngubah apa pun.
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script:Zid off -WhatIf 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0
        $output | Should -Not -Match '(Set|New) Alias'
    }
    It 'perintah admin tanpa admin -> exit 1 + suruh buka powershell admin' -Skip:$script:IsAdmin {
        $r = Invoke-Zid on
        $r.ExitCode | Should -Be 1
        $r.Text | Should -Match 'on butuh admin'
        $r.Text | Should -Match 'powershell admin: \.\\zid\.ps1 on'
    }
}

Describe 'zid log' {
    It 'perintah dicatat ke log harian' {
        Invoke-Zid doctor | Out-Null
        $log = Get-ChildItem -LiteralPath (Join-Path $env:ZID_DATA_DIR 'logs') -Filter 'zid-*.log' | Select-Object -First 1
        $log | Should -Not -BeNullOrEmpty
        $content = Get-Content -LiteralPath $log.FullName -Raw
        $content | Should -Match 'INFO  \[doctor\] mulai'
        $content | Should -Match 'INFO  \[doctor\] selesai'
    }
}
