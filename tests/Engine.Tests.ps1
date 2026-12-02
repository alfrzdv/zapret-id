# Engine.Tests.ps1 -- Pester 5. Bagian murni Engine.ps1. winws beneran butuh admin, jadi nggak dijalanin.

BeforeAll {
    foreach ($file in 'Ui', 'Log', 'Bundle', 'Strategy', 'Engine') {
        . (Join-Path $PSScriptRoot "..\src\$file.ps1")
    }
}

Describe 'ConvertTo-ZidCommandLine' {
    It 'argumen digabung spasi, path ber-spasi yang udah di-quote dibiarin utuh' {
        ConvertTo-ZidCommandLine -Argument '--wf-tcp=443', '--hostlist="C:\Program Data\h.txt"', '--dpi-desync=multisplit' |
            Should -BeExactly '--wf-tcp=443 --hostlist="C:\Program Data\h.txt" --dpi-desync=multisplit'
    }
    It 'nilai khusus kayak fake-tls=! nggak diubah' {
        ConvertTo-ZidCommandLine -Argument '--dpi-desync-fake-tls=!', '--dpi-desync-fake-tls=0x00000000' |
            Should -BeExactly '--dpi-desync-fake-tls=! --dpi-desync-fake-tls=0x00000000'
    }
    It 'argumen ber-spasi yang belum di-quote -> di-quote' {
        ConvertTo-ZidCommandLine -Argument '--comment=dua kata' | Should -BeExactly '"--comment=dua kata"'
    }
}

Describe 'Start-ZidWinwsProcess lawan parser argv Cygwin' {
    # winws.exe program Cygwin: cygwin1.dll yang mecah command line, bukan CRT MSVC. printf.exe bundle
    # pakai cygwin1.dll yang identik (hash sama, dicek 2026-12-01) dan nggak butuh admin.
    It 'tiap argumen nyampe utuh, quote path ber-spasi dilepas' -Skip:(-not (Test-Path -LiteralPath (
                Join-Path $PSScriptRoot '..\vendor\zapret-win-bundle\cygwin\bin\printf.exe'))) {
        $printf = Join-Path $PSScriptRoot '..\vendor\zapret-win-bundle\cygwin\bin\printf.exe'
        $sent = @(
            '--wf-tcp=80,443'
            '--wf-raw-part=@C:\x\windivert_part.quic_initial_ietf.txt'
            '--hostlist="C:\Program Data\zapret-id\hostlist.txt"'
            '--hostspell=hoSt'
            '--dpi-desync=fake,multidisorder'
            '--dpi-desync-split-pos=1,midsld'
            '--dpi-desync-fake-tls=0x00000000'
            '--dpi-desync-fake-tls=!'
            '--dpi-desync-autottl=+2'
            '--new'
        )
        $directory = Join-Path $TestDrive 'argv'
        $process = Start-ZidWinwsProcess -Argument (@('%s\n') + $sent) -Directory $directory -WinwsPath $printf -Confirm:$false
        $process.WaitForExit(10000) | Should -BeTrue
        $received = @(Get-Content -LiteralPath (Join-Path $directory 'stdout.txt'))
        $received | Should -Be @($sent | ForEach-Object { $_ -replace '"', '' })
    }
}

Describe 'Test-ZidEngineArgument' {
    It 'REGRESI 2026-12-01: --dry-run tetap jalan walau dipanggil di tengah -WhatIf (on -WhatIf)' -Skip:(-not (Test-Path -LiteralPath (
                Join-Path $PSScriptRoot '..\vendor\zapret-win-bundle\cygwin\bin\printf.exe'))) {
        # Kejadian asli: WhatIf kebawa ke Start-ZidWinwsProcess, proses nggak di-start, lalu
        # "You cannot call a method on a null-valued expression" dilaporin sebagai argumen ditolak.
        $printf = Join-Path $PSScriptRoot '..\vendor\zapret-win-bundle\cygwin\bin\printf.exe'
        $before = @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'zid-dryrun-*' -Directory).Count
        $WhatIfPreference = $true
        $r = Test-ZidEngineArgument -Argument 'x' -WinwsPath $printf
        $WhatIfPreference = $false
        $r.Output | Should -Not -Match 'nggak jalan'
        $r.ExitCode | Should -Be 0
        # Folder sementara tetap dibersihin, nggak ikut di-skip WhatIf.
        @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Filter 'zid-dryrun-*' -Directory).Count | Should -Be $before
    }
}

Describe 'ConvertTo-ZidDryRunResult' {
    It 'exit 0 + output bersih -> Ok' {
        (ConvertTo-ZidDryRunResult -ExitCode 0 -Output 'github version v72.12 (5cc46a98)').Ok | Should -BeTrue
    }
    It "REGRESI 2026-12-01: exit 0 tapi output 'failed to split' -> BUKAN Ok (dry-run sempat lolos palsu)" {
        $text = "failed to split command line options from file 'C:\x\args.txt' github version v72.12 (5cc46a9815b00e97401b1459984dff44abfec411)"
        (ConvertTo-ZidDryRunResult -ExitCode 0 -Output $text).Ok | Should -BeFalse
    }
    It 'exit bukan 0 -> bukan Ok' {
        (ConvertTo-ZidDryRunResult -ExitCode 1 -Output '').Ok | Should -BeFalse
    }
    It 'exit code nggak kebaca -> bukan Ok' {
        (ConvertTo-ZidDryRunResult -ExitCode $null -Output '').Ok | Should -BeFalse
    }
    It 'pesan error winws lain (invalid ...) -> bukan Ok' {
        (ConvertTo-ZidDryRunResult -ExitCode 0 -Output 'invalid dpi-desync mode').Ok | Should -BeFalse
    }
}
