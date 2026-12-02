# Ui.Tests.ps1 -- Pester 5. Semua test murni, nggak butuh admin.

BeforeAll {
    . (Join-Path $PSScriptRoot '..\src\Ui.ps1')
    $script:Unicode = [pscustomobject]@{ Color = 'TrueColor'; Unicode = $true }
    $script:Ascii   = [pscustomobject]@{ Color = 'None'; Unicode = $false }
}

Describe 'Get-ZidUiMode' {
    BeforeAll {
        # Default: conhost Windows 10, codepage OEM, nggak di-redirect.
        function Get-TestMode(
            [hashtable]$Environment, [bool]$Redirected = $false, [string]$Encoding = 'ibm437',
            [int]$Build = 19045, [string]$HostName = 'ConsoleHost'
        ) {
            Get-ZidUiMode -Environment $Environment -IsOutputRedirected $Redirected `
                -OutputEncodingName $Encoding -OSBuild $Build -HostName $HostName
        }
    }

    It 'conhost Windows 10 tanpa petunjuk -> Basic, ASCII' {
        $m = Get-TestMode @{}
        $m.Color | Should -Be 'Basic'
        $m.Unicode | Should -BeFalse
    }
    It 'conhost Windows 11 -> TrueColor + Unicode (dicek 2026-12-01, build 26300)' {
        $m = Get-TestMode @{} -Build 26300
        $m.Color | Should -Be 'TrueColor'
        $m.Unicode | Should -BeTrue
    }
    It 'conhost Windows 11 di-redirect -> None, ASCII' {
        $m = Get-TestMode @{} -Build 26300 -Redirected $true
        $m.Color | Should -Be 'None'
        $m.Unicode | Should -BeFalse
    }
    It 'host bukan ConsoleHost (ISE) -> Basic, walaupun Windows 11' {
        (Get-TestMode @{} -Build 26300 -HostName 'Windows PowerShell ISE Host').Color | Should -Be 'Basic'
    }
    It 'NO_COLOR tetap menang di Windows 11' {
        (Get-TestMode @{ NO_COLOR = '1' } -Build 26300).Color | Should -Be 'None'
    }
    It 'NO_COLOR ada -> Color None' {
        (Get-TestMode @{ NO_COLOR = '1' }).Color | Should -Be 'None'
    }
    It 'NO_COLOR kosong diabaikan (no-color.org)' {
        (Get-TestMode @{ NO_COLOR = '' }).Color | Should -Be 'Basic'
    }
    It 'ZID_COLOR=truecolor menang atas NO_COLOR' {
        (Get-TestMode @{ NO_COLOR = '1'; ZID_COLOR = 'truecolor' }).Color | Should -Be 'TrueColor'
    }
    It 'ZID_COLOR nggak dikenal diabaikan' {
        (Get-TestMode @{ ZID_COLOR = 'rainbow' }).Color | Should -Be 'Basic'
    }
    It 'output di-redirect -> Color None' {
        (Get-TestMode @{ WT_SESSION = 'abc' } -Redirected $true).Color | Should -Be 'None'
    }
    It 'WT_SESSION ada -> TrueColor + Unicode' {
        $m = Get-TestMode @{ WT_SESSION = 'abc' }
        $m.Color | Should -Be 'TrueColor'
        $m.Unicode | Should -BeTrue
    }
    It 'COLORTERM=truecolor -> TrueColor' {
        (Get-TestMode @{ COLORTERM = 'truecolor' }).Color | Should -Be 'TrueColor'
    }
    It 'OutputEncoding utf-8 -> Unicode' {
        (Get-TestMode @{} -Encoding 'utf-8').Unicode | Should -BeTrue
    }
    It 'di-redirect + encoding IBM437 -> ASCII walaupun di Windows Terminal' {
        # Data Faris 2026-12-01: WT tetap OutputEncoding IBM437. Ke file, glyph jadi '?'.
        (Get-TestMode @{ WT_SESSION = 'abc' } -Redirected $true -Encoding 'ibm437').Unicode | Should -BeFalse
    }
    It 'di-redirect + encoding utf-8 -> Unicode' {
        (Get-TestMode @{ WT_SESSION = 'abc' } -Redirected $true -Encoding 'utf-8').Unicode | Should -BeTrue
    }
    It 'ZID_ASCII=1 -> Unicode false walaupun di Windows Terminal' {
        (Get-TestMode @{ WT_SESSION = 'abc'; ZID_ASCII = '1' }).Unicode | Should -BeFalse
    }
}

Describe 'Get-ZidGlyph' {
    It 'Ok unicode = U+2713' {
        Get-ZidGlyph -Name Ok -Mode $script:Unicode | Should -BeExactly ([string][char]0x2713)
    }
    It 'Ok ascii = +' {
        Get-ZidGlyph -Name Ok -Mode $script:Ascii | Should -BeExactly '+'
    }
    It 'Arrow ascii = ->' {
        Get-ZidGlyph -Name Arrow -Mode $script:Ascii | Should -BeExactly '->'
    }
}

Describe 'Format-ZidSection' {
    It 'judul jadi UPPERCASE dengan role Faint' {
        $s = @(Format-ZidSection -Title 'bundle' -Mode $script:Ascii)
        ($s.Text -join '') | Should -BeExactly 'BUNDLE'
        $s.Role | Should -Not -Contain 'Body'
        $s.Role | Should -Contain 'Faint'
    }
    It 'Count ditambah setelah separator' {
        $s = @(Format-ZidSection -Title 'nodes' -Count 4 -Mode $script:Unicode)
        ($s.Text -join '') | Should -BeExactly ('NODES ' + [char]0x00B7 + ' 4')
    }
}

Describe 'Format-ZidStatusLine' {
    It 'Fail -> glyph role Danger, teks role Body' {
        $s = @(Format-ZidStatusLine -Status Fail -Text 'winws.exe' -Mode $script:Ascii)
        $s[0].Text | Should -BeExactly 'x'
        $s[0].Role | Should -Be 'Danger'
        $s[1].Role | Should -Be 'Body'
        ($s.Text -join '') | Should -BeExactly 'x winws.exe'
    }
    It 'Ok -> glyph role Ok' {
        $s = @(Format-ZidStatusLine -Status Ok -Text 'a' -Mode $script:Unicode)
        $s[0].Text | Should -BeExactly ([string][char]0x2713)
        $s[0].Role | Should -Be 'Ok'
    }
    It 'tiap Detail didahului separator Faint, detail Muted' {
        $s = @(Format-ZidStatusLine -Status Ok -Text 'winws.exe' -Detail 'sha-256 cocok', 'signed' -Mode $script:Ascii)
        ($s.Text -join '') | Should -BeExactly '+ winws.exe - sha-256 cocok - signed'
        ($s | Where-Object Text -EQ 'signed').Role | Should -Be 'Muted'
        ($s | Where-Object Text -EQ ' - ' | Select-Object -First 1).Role | Should -Be 'Faint'
    }
    It 'tanpa Detail -> cuma glyph + teks' {
        @(Format-ZidStatusLine -Status Warn -Text 'bukan admin' -Mode $script:Ascii).Count | Should -Be 2
    }
}

Describe 'Format-ZidNext' {
    It 'format default pakai label lanjut' {
        $s = @(Format-ZidNext -Command '.\zid.ps1 setup' -Mode $script:Ascii)
        ($s.Text -join '') | Should -BeExactly '-> lanjut: .\zid.ps1 setup'
    }
    It 'perintah pakai role Strong' {
        $s = @(Format-ZidNext -Command '.\zid.ps1 setup' -Mode $script:Ascii)
        $s[-1].Text | Should -BeExactly '.\zid.ps1 setup'
        $s[-1].Role | Should -Be 'Strong'
    }
}

Describe 'Format-ZidRow' {
    It 'cell dipad ke lebar kolom, cell terakhir nggak dipad' {
        $s = @(Format-ZidRow -Cell 'doctor', 'cek sistem' -Width 10)
        ($s.Text -join '') | Should -BeExactly '  doctor    cek sistem'
    }
    It 'cell kepanjangan tetap dipisah satu spasi' {
        $s = @(Format-ZidRow -Cell 'dns on [-Provider <id>]', 'x' -Width 5 -Indent 0)
        ($s.Text -join '') | Should -BeExactly 'dns on [-Provider <id>] x'
    }
    It 'role per cell, default Body' {
        $s = @(Format-ZidRow -Cell 'a', 'b', 'c' -Width 2, 2 -Role 'Strong', 'Muted' -Indent 0)
        $s.Role | Should -Be @('Strong', 'Muted', 'Body')
    }
    It 'cell kosong boleh' {
        $s = @(Format-ZidRow -Cell 'a', '', 'c' -Width 3, 3 -Indent 0)
        ($s.Text -join '') | Should -BeExactly 'a     c'
    }
    It 'cell kosong di ujung nggak ninggalin spasi' {
        $s = @(Format-ZidRow -Cell 'a', 'b', '' -Width 3, 3 -Indent 0)
        ($s.Text -join '') | Should -BeExactly 'a  b'
    }
}

Describe 'Write-ZidReport' {
    It 'section urut kemunculan pertama, dipisah baris kosong' {
        $items = @(
            [pscustomobject]@{ Section = 'dns'; Status = 'Ok'; Text = 'a'; Detail = @('x') }
            [pscustomobject]@{ Section = 'uji'; Status = 'Fail'; Text = 'b'; Detail = @() }
            [pscustomobject]@{ Section = 'dns'; Status = 'Info'; Text = 'c'; Detail = @() }
        )
        $none = [pscustomobject]@{ Color = 'None'; Unicode = $false }
        $lines = @(Write-ZidReport -Item $items -Mode $none 6>&1 | ForEach-Object { [string]$_ })
        $lines | Should -Be @('DNS', '+ a - x', '- c', '', 'UJI', 'x b')
    }
}

Describe 'Exit-ZidCommand' {
    It 'throw error ber-id ZidHandled biar dispatcher nggak nampilin ulang' {
        $id = try { Exit-ZidCommand -Message 'udah ditampilin' } catch { $_.FullyQualifiedErrorId }
        $id | Should -Be 'ZidHandled'
    }
    It 'pesan kebawa' {
        { Exit-ZidCommand -Message 'udah ditampilin' } | Should -Throw 'udah ditampilin'
    }
}

Describe 'ConvertTo-ZidPlainText' {
    It 'gabung teks tanpa karakter ESC' {
        $s = Format-ZidStatusLine -Status Ok -Text 'a' -Detail 'b' -Mode $script:Ascii
        $t = ConvertTo-ZidPlainText -Segment $s
        $t | Should -BeExactly '+ a - b'
        $t | Should -Not -Match ([char]27)
    }
    It 'array kosong -> string kosong' {
        ConvertTo-ZidPlainText -Segment @() | Should -BeExactly ''
    }
}

Describe 'ConvertTo-ZidAnsiText' {
    BeforeAll { $script:Esc = [string][char]27 }

    It '#4ee79a -> ESC[38;2;78;231;154m' {
        $t = ConvertTo-ZidAnsiText -Segment @([pscustomobject]@{ Text = 'ok'; Role = 'Ok' })
        $t | Should -BeExactly ($script:Esc + '[38;2;78;231;154mok' + $script:Esc + '[0m')
    }
    It 'tiap segmen ditutup ESC[0m' {
        $s = Format-ZidNext -Command 'zid setup' -Mode $script:Ascii
        $t = ConvertTo-ZidAnsiText -Segment $s
        ([regex]::Matches($t, [regex]::Escape($script:Esc + '[0m'))).Count | Should -Be 3
    }
    It 'role nggak dikenal -> error jelas' {
        { ConvertTo-ZidAnsiText -Segment @([pscustomobject]@{ Text = 'x'; Role = 'Pink' }) } |
            Should -Throw '*Pink*'
    }
}

Describe 'Write-ZidUi' {
    BeforeAll {
        $script:Line = @(Format-ZidStatusLine -Status Fail -Text 'vendor/ kosong' -Mode $script:Ascii)
        function Get-HostMessage([object[]]$Record) {
            foreach ($r in $Record) { $r.MessageData }
        }
    }

    It 'mode None -> satu baris teks polos' {
        $rec = @(Write-ZidUi -Segment $script:Line -Mode ([pscustomobject]@{ Color = 'None'; Unicode = $false }) 6>&1)
        $rec.Count | Should -Be 1
        [string]$rec[0].MessageData | Should -BeExactly 'x vendor/ kosong'
    }
    It 'mode TrueColor -> ada escape ANSI' {
        $rec = @(Write-ZidUi -Segment $script:Line -Mode $script:Unicode 6>&1)
        [string]$rec[0].MessageData | Should -Match ([regex]::Escape([string][char]27 + '[38;2;'))
    }
    It 'mode Basic -> glyph Fail pakai ConsoleColor Red' {
        $basic = [pscustomobject]@{ Color = 'Basic'; Unicode = $false }
        $msg = @(Get-HostMessage @(Write-ZidUi -Segment $script:Line -Mode $basic 6>&1))
        $msg[0].Message | Should -BeExactly 'x'
        $msg[0].ForegroundColor | Should -Be 'Red'
        $msg[1].ForegroundColor | Should -Be 'Gray'
    }
    It 'input lewat pipeline digabung jadi satu baris' {
        $none = [pscustomobject]@{ Color = 'None'; Unicode = $false }
        $rec = @($script:Line | Write-ZidUi -Mode $none 6>&1)
        $rec.Count | Should -Be 1
        [string]$rec[0].MessageData | Should -BeExactly 'x vendor/ kosong'
    }
}
