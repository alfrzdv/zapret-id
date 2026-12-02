# Ui.ps1 -- tema output CLI zid, diturunkan dari Monolith Design System.
# Status: Fase 0, terimplementasi + dites (tests/Ui.Tests.ps1).
#
# Yang diambil dari Monolith:
#   - Warna = sinyal. Teks default abu dingin, accent putih. Hijau/kuning/merah/biru
#     cuma buat glyph status, bukan buat seluruh baris.
#   - Judul section UPPERCASE. Isi baris lowercase, gaya log:
#       <ok>  bundle . caf11b2 . hash cocok
#       ->    lanjut: .\zid.ps1 setup
#   - Glyph: centang, silang, '!', panah, middot. Tanpa emoji.
#   - Angka mentah, kolom rata.
#   - Background terminal nggak disentuh, cuma foreground.
#
# Aturan teknis:
#   - File ini ASCII-only. PS 5.1 baca .ps1 tanpa BOM pakai codepage ANSI, jadi
#     glyph dibangun dari codepoint, bukan ditulis literal.
#   - Format-* dan ConvertTo-* murni: input -> array segmen / string. Bisa dites tanpa admin.
#   - Cuma Write-ZidUi yang nulis ke host.
#   - Log file (Write-ZidLog) tetap plain text: tanpa ANSI, tanpa warna.
#
# Kontrak segmen: [pscustomobject]@{ Text = <string>; Role = <nama di $script:ZidPalette> }
# Satu baris output = array segmen.

Set-StrictMode -Version Latest

# Token warna, dari Monolith tokens/colors.css (ramp fg + semantic).
$script:ZidPalette = @{
    Strong = '#f4f7fa'   # fg-0   judul, nilai penting, perintah yang disuruh jalanin
    Body   = '#c3ccd6'   # fg-1   teks utama
    Muted  = '#8b95a2'   # fg-2   detail setelah middot, label kolom
    Faint  = '#5c6573'   # fg-3   judul section, separator, hint
    Ok     = '#4ee79a'
    Warn   = '#f0bd4f'
    Danger = '#f0726b'
    Info   = '#5fb0f2'
}

# Fallback ke ConsoleColor (Write-Host -ForegroundColor) buat conhost / terminal tanpa truecolor.
$script:ZidPaletteBasic = @{
    Strong = 'White'
    Body   = 'Gray'
    Muted  = 'Gray'
    Faint  = 'DarkGray'
    Ok     = 'Green'
    Warn   = 'Yellow'
    Danger = 'Red'
    Info   = 'Cyan'
}

$script:ZidGlyphUnicode = @{
    Ok    = [string][char]0x2713   # check mark
    Fail  = [string][char]0x2715   # multiplication x
    Warn  = '!'
    Info  = [string][char]0x00B7   # middot
    Arrow = [string][char]0x2192   # right arrow
    Sep   = [string][char]0x00B7   # middot
}

$script:ZidGlyphAscii = @{
    Ok    = '+'
    Fail  = 'x'
    Warn  = '!'
    Info  = '-'
    Arrow = '->'
    Sep   = '-'
}

# Cache hasil Get-ZidUiMode, diisi pertama kali Write-ZidUi dipanggil tanpa -Mode.
$script:ZidUiMode = $null

function Get-ZidUiMode {
    <#
    .SYNOPSIS
    Tentukan kemampuan terminal: level warna dan dukungan Unicode.
    .OUTPUTS
    [pscustomobject] @{ Color = 'TrueColor' | 'Basic' | 'None'; Unicode = [bool] }
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        # Default: env var proses. Disuntik biar bisa dites.
        [hashtable]$Environment,
        # Default: [Console]::IsOutputRedirected
        [Nullable[bool]]$IsOutputRedirected,
        # Default: [Console]::OutputEncoding.WebName
        [string]$OutputEncodingName,
        # Default: build Windows sekarang. >= 22000 = Windows 11.
        [int]$OSBuild = [Environment]::OSVersion.Version.Build,
        # Default: $Host.Name. ISE dkk nggak ngerti escape ANSI.
        [string]$HostName = $Host.Name
    )

    if (-not $PSBoundParameters.ContainsKey('Environment')) {
        $Environment = @{}
        foreach ($name in 'ZID_COLOR', 'ZID_ASCII', 'NO_COLOR', 'WT_SESSION', 'COLORTERM') {
            $value = [Environment]::GetEnvironmentVariable($name)
            if ($null -ne $value) { $Environment[$name] = $value }
        }
    }
    if ($null -eq $IsOutputRedirected) { $IsOutputRedirected = [Console]::IsOutputRedirected }
    if (-not $OutputEncodingName) { $OutputEncodingName = [Console]::OutputEncoding.WebName }

    $zidColor = ([string]$Environment['ZID_COLOR']).ToLowerInvariant()
    $inWindowsTerminal = -not [string]::IsNullOrEmpty([string]$Environment['WT_SESSION'])
    # Conhost Windows 11 + PS 5.1: VT processing nyala dan glyph tampil (font fallback),
    # dicek 2026-12-01 di build 26300, font Consolas. Conhost Windows 10 belum dites.
    $isConsoleHost = $HostName -eq 'ConsoleHost'
    $isWin11Console = $isConsoleHost -and $OSBuild -ge 22000

    # Color: berhenti di aturan pertama yang cocok.
    if ($zidColor -eq 'none') { $color = 'None' }
    elseif ($zidColor -eq 'basic') { $color = 'Basic' }
    elseif ($zidColor -eq 'truecolor') { $color = 'TrueColor' }
    elseif (-not [string]::IsNullOrEmpty([string]$Environment['NO_COLOR'])) { $color = 'None' }
    elseif ($IsOutputRedirected) { $color = 'None' }
    elseif ($inWindowsTerminal -or [string]$Environment['COLORTERM'] -in 'truecolor', '24bit') { $color = 'TrueColor' }
    elseif (-not $isConsoleHost) { $color = 'Basic' }
    elseif ($isWin11Console) { $color = 'TrueColor' }
    else { $color = 'Basic' }

    # Unicode: ZID_ASCII=1 selalu menang.
    # Ke layar, Write-Host pakai WriteConsoleW, jadi OutputEncoding nggak ngaruh.
    # Kalau di-redirect, byte ditulis pakai OutputEncoding (default IBM437, di WT pun),
    # jadi yang nentuin cuma encoding.
    if ([string]$Environment['ZID_ASCII'] -eq '1') { $unicode = $false }
    elseif (-not $IsOutputRedirected -and ($inWindowsTerminal -or $isWin11Console)) { $unicode = $true }
    else { $unicode = $OutputEncodingName -eq 'utf-8' }

    [pscustomobject]@{ Color = $color; Unicode = $unicode }
}

function Get-ZidGlyph {
    <#
    .SYNOPSIS
    Ambil glyph sesuai mode (Unicode atau ASCII).
    .EXAMPLE
    Get-ZidGlyph -Name Ok -Mode $mode
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Ok', 'Fail', 'Warn', 'Info', 'Arrow', 'Sep')]
        [string]$Name,
        [Parameter(Mandatory)]
        [pscustomobject]$Mode
    )
    if ($Mode.Unicode) { $script:ZidGlyphUnicode[$Name] } else { $script:ZidGlyphAscii[$Name] }
}

function Format-ZidSection {
    <#
    .SYNOPSIS
    Judul section: UPPERCASE, Faint. Opsional jumlah item.
    .EXAMPLE
    Format-ZidSection -Title 'bundle' -Count 5 -Mode $mode
    # -> BUNDLE . 5
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Title,
        [Nullable[int]]$Count,
        [Parameter(Mandatory)][pscustomobject]$Mode
    )
    $text = $Title.ToUpperInvariant()
    if ($null -ne $Count) {
        $text = '{0} {1} {2}' -f $text, (Get-ZidGlyph -Name Sep -Mode $Mode), $Count
    }
    [pscustomobject]@{ Text = $text; Role = 'Faint' }
}

function Format-ZidStatusLine {
    <#
    .SYNOPSIS
    Satu baris checklist: glyph status + teks + detail dipisah middot.
    .EXAMPLE
    Format-ZidStatusLine -Status Ok -Text 'winws.exe' -Detail 'sha-256 cocok', 'signed' -Mode $mode
    # -> <ok> winws.exe . sha-256 cocok . signed
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Ok', 'Warn', 'Fail', 'Info')]
        [string]$Status,
        [Parameter(Mandatory)][string]$Text,
        [string[]]$Detail = @(),
        [Parameter(Mandatory)][pscustomobject]$Mode
    )
    # Warna cuma di glyph. Teks tetap Body, termasuk kalau gagal.
    $role = @{ Ok = 'Ok'; Warn = 'Warn'; Fail = 'Danger'; Info = 'Info' }[$Status]
    [pscustomobject]@{ Text = (Get-ZidGlyph -Name $Status -Mode $Mode); Role = $role }
    [pscustomobject]@{ Text = ' ' + $Text; Role = 'Body' }

    $separator = ' {0} ' -f (Get-ZidGlyph -Name Sep -Mode $Mode)
    foreach ($item in $Detail) {
        [pscustomobject]@{ Text = $separator; Role = 'Faint' }
        [pscustomobject]@{ Text = $item; Role = 'Muted' }
    }
}

function Format-ZidNext {
    <#
    .SYNOPSIS
    Baris langkah berikutnya. Wajib ada di akhir output yang gagal/warning (CLAUDE.md 11).
    .EXAMPLE
    Format-ZidNext -Command '.\zid.ps1 setup' -Mode $mode
    # -> -> lanjut: .\zid.ps1 setup
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Command,
        [string]$Label = 'lanjut',
        [Parameter(Mandatory)][pscustomobject]$Mode
    )
    [pscustomobject]@{ Text = (Get-ZidGlyph -Name Arrow -Mode $Mode) + ' '; Role = 'Faint' }
    [pscustomobject]@{ Text = $Label + ': '; Role = 'Muted' }
    [pscustomobject]@{ Text = $Command; Role = 'Strong' }
}

function Format-ZidRow {
    <#
    .SYNOPSIS
    Satu baris tabel: tiap cell dipad ke lebar kolomnya, cell terakhir dibiarin.
    .EXAMPLE
    Format-ZidRow -Cell 'doctor', 'cek sistem' -Width 10 -Role Strong, Muted
    # ->   doctor    cek sistem
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string[]]$Cell,
        # Lebar tiap kolom kecuali yang terakhir.
        [int[]]$Width = @(),
        # Role per cell, default Body.
        [string[]]$Role = @(),
        [int]$Indent = 2
    )
    if ($Indent -gt 0) {
        [pscustomobject]@{ Text = ' ' * $Indent; Role = 'Faint' }
    }
    # Cell kosong di ujung dibuang, biar baris nggak diakhiri spasi.
    $last = $Cell.Count - 1
    while ($last -gt 0 -and -not $Cell[$last]) { $last-- }
    for ($i = 0; $i -le $last; $i++) {
        $text = $Cell[$i]
        if ($i -lt $last) {
            $columnWidth = if ($i -lt $Width.Count) { $Width[$i] } else { 0 }
            $text = if ($text.Length -lt $columnWidth) { $text.PadRight($columnWidth) } else { $text + ' ' }
        }
        $cellRole = if ($i -lt $Role.Count -and $Role[$i]) { $Role[$i] } else { 'Body' }
        [pscustomobject]@{ Text = $text; Role = $cellRole }
    }
}

function Write-ZidReport {
    <#
    .SYNOPSIS
    Render checklist: item dikelompokin per Section (urut kemunculan), tiap item jadi Format-ZidStatusLine.
    .PARAMETER Item
    [pscustomobject] Section, Status (Ok|Warn|Fail|Info), Text, Detail
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Item,
        [pscustomobject]$Mode
    )
    if (-not $Mode) { $Mode = Get-ZidUiMode }
    $sections = @($Item | ForEach-Object { [string]$_.Section } | Select-Object -Unique)
    $first = $true
    foreach ($section in $sections) {
        if (-not $first) { Write-ZidUi -Mode $Mode -Segment @() }
        $first = $false
        Write-ZidUi -Mode $Mode -Segment (Format-ZidSection -Title $section -Mode $Mode)
        foreach ($entry in @($Item | Where-Object { $_.Section -eq $section })) {
            Write-ZidUi -Mode $Mode -Segment (
                Format-ZidStatusLine -Status $entry.Status -Text $entry.Text -Detail @($entry.Detail | Where-Object { $_ }) -Mode $Mode
            )
        }
    }
}

function Exit-ZidCommand {
    <#
    .SYNOPSIS
    Hentiin perintah yang pesan gagalnya udah ditampilin. zid.ps1 exit 1 tanpa nampilin ulang.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Message
    )
    $exception = New-Object -TypeName 'System.Exception' -ArgumentList $Message
    $record = New-Object -TypeName 'System.Management.Automation.ErrorRecord' -ArgumentList $exception, 'ZidHandled', 'OperationStopped', $null
    throw $record
}

function ConvertTo-ZidPlainText {
    <#
    .SYNOPSIS
    Gabung segmen jadi string polos, tanpa warna. Dipakai mode None dan buat log.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Segment
    )
    $parts = foreach ($item in $Segment) { [string]$item.Text }
    -join $parts
}

function ConvertTo-ZidAnsiText {
    <#
    .SYNOPSIS
    Gabung segmen jadi string dengan escape ANSI truecolor (ESC[38;2;r;g;bm ... ESC[0m).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Segment
    )
    # ESC = [char]27, karena PS 5.1 belum punya `e.
    # Reset di akhir tiap segmen biar warna nggak bocor kalau output kepotong.
    $esc = [char]27
    $parts = foreach ($item in $Segment) {
        if ([string]::IsNullOrEmpty($item.Text)) { continue }
        $hex = $script:ZidPalette[[string]$item.Role]
        if (-not $hex) { throw "role warna nggak dikenal: '$($item.Role)'" }
        $r = [Convert]::ToInt32($hex.Substring(1, 2), 16)
        $g = [Convert]::ToInt32($hex.Substring(3, 2), 16)
        $b = [Convert]::ToInt32($hex.Substring(5, 2), 16)
        '{0}[38;2;{1};{2};{3}m{4}{0}[0m' -f $esc, $r, $g, $b, $item.Text
    }
    -join $parts
}

function Write-ZidUi {
    <#
    .SYNOPSIS
    Satu-satunya fungsi yang nulis ke layar. Render segmen sesuai mode.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '',
        Justification = 'Output CLI memang buat layar, bukan pipeline. Write-Host di PS 5.1 pakai WriteConsoleW, jadi Unicode aman.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline)][AllowEmptyCollection()][object[]]$Segment,
        [pscustomobject]$Mode
    )
    begin {
        # Segmen dari pipeline dikumpulin dulu, biar satu panggilan = satu baris.
        $line = New-Object -TypeName 'System.Collections.Generic.List[object]'
        if (-not $Mode) {
            if (-not $script:ZidUiMode) { $script:ZidUiMode = Get-ZidUiMode }
            $Mode = $script:ZidUiMode
        }
    }
    process {
        foreach ($item in $Segment) { $line.Add($item) }
    }
    end {
        switch ($Mode.Color) {
            'TrueColor' {
                Write-Host (ConvertTo-ZidAnsiText -Segment $line.ToArray())
            }
            'Basic' {
                foreach ($item in $line) {
                    Write-Host $item.Text -NoNewline -ForegroundColor $script:ZidPaletteBasic[[string]$item.Role]
                }
                Write-Host ''
            }
            default {
                Write-Host (ConvertTo-ZidPlainText -Segment $line.ToArray())
            }
        }
    }
}
