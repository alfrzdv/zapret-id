# Log.Tests.ps1 -- Pester 5. Log ditulis ke TestDrive, nggak nyentuh ProgramData.

BeforeAll {
    . (Join-Path $PSScriptRoot '..\src\Ui.ps1')
    . (Join-Path $PSScriptRoot '..\src\Log.ps1')
    $script:SavedDataDir = $env:ZID_DATA_DIR
    $script:Ts = [DateTimeOffset]::Parse('2026-12-01T10:22:33.123+07:00')
}

AfterAll {
    $env:ZID_DATA_DIR = $script:SavedDataDir
}

Describe 'Get-ZidDataRoot' {
    It 'ZID_DATA_DIR menang' {
        $env:ZID_DATA_DIR = 'C:\zid-dev'
        Get-ZidDataRoot | Should -Be 'C:\zid-dev'
    }
    It 'default ke ProgramData\zapret-id' {
        $env:ZID_DATA_DIR = $null
        Get-ZidDataRoot | Should -Be (Join-Path $env:ProgramData 'zapret-id')
    }
}

Describe 'Get-ZidLogPath' {
    It 'logs\zid-yyyyMMdd.log di bawah data root' {
        $env:ZID_DATA_DIR = 'C:\zid-dev'
        Get-ZidLogPath -Date $script:Ts | Should -Be 'C:\zid-dev\logs\zid-20261201.log'
    }
}

Describe 'Format-ZidLogLine' {
    It 'timestamp ISO + level + [perintah] + pesan' {
        Format-ZidLogLine -Level Info -Command 'doctor' -Message 'mulai' -Timestamp $script:Ts |
            Should -BeExactly '2026-12-01T10:22:33.123+07:00 INFO  [doctor] mulai'
    }
    It 'level dipad biar kolom rata' {
        Format-ZidLogLine -Level Error -Command 'x' -Message 'm' -Timestamp $script:Ts |
            Should -Match ' ERROR \[x\] '
    }
    It 'pesan multi-baris jadi satu baris' {
        Format-ZidLogLine -Level Warn -Command 'x' -Message "a`r`nb`nc" -Timestamp $script:Ts |
            Should -Match '\[x\] a \| b \| c$'
    }
    It 'escape ANSI dibuang' {
        $ansi = [string][char]27 + '[38;2;1;2;3mhijau' + [char]27 + '[0m'
        Format-ZidLogLine -Level Info -Command 'x' -Message $ansi -Timestamp $script:Ts |
            Should -Match '\[x\] hijau$'
    }
}

Describe 'Write-ZidLog' {
    It 'bikin folder + append, UTF-8 tanpa BOM' {
        $path = Join-Path $TestDrive 'logs\zid-test.log'
        Write-ZidLog -Level Info -Command 'doctor' -Message 'satu' -Path $path
        Write-ZidLog -Level Error -Command 'doctor' -Message 'dua' -Path $path
        $lines = @(Get-Content -LiteralPath $path)
        $lines.Count | Should -Be 2
        $lines[0] | Should -Match 'INFO  \[doctor\] satu$'
        $lines[1] | Should -Match 'ERROR \[doctor\] dua$'
        $bytes = [IO.File]::ReadAllBytes($path)
        $bytes[0] | Should -Not -Be 0xEF
    }
    It 'S4 2026-12-02: akses ditolak (log hari ini dibikin proses admin) -> diem, nggak ada warning' {
        # AppendAllText ke folder = UnauthorizedAccessException, sama kayak file log tanpa hak tulis.
        $path = Join-Path $TestDrive 'log-punya-admin'
        [void](New-Item -ItemType Directory -Path $path)
        $out = @(Write-ZidLog -Message 'a' -Path $path 6>&1)
        $out.Count | Should -Be 0
    }
    It 'gagal nulis nggak bikin perintah crash, warning cuma sekali' {
        $blocker = Join-Path $TestDrive 'bukan-folder.txt'
        Set-Content -LiteralPath $blocker -Value 'x'
        $path = Join-Path $blocker 'logs\zid.log'
        $out = @(
            Write-ZidLog -Message 'a' -Path $path 6>&1
            Write-ZidLog -Message 'b' -Path $path 6>&1
        )
        $out.Count | Should -Be 1
        [string]$out[0].MessageData | Should -Match 'log nggak bisa ditulis'
    }
}
