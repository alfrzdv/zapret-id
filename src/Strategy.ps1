# Strategy.ps1 -- konversi strategi blockcheck/preset jadi argumen winws produksi + pemilihan kandidat. Fase 4.
# Semua fungsi di sini murni.
#
# Fakta yang dipegang (2026-12-01):
#   - Log asli Telkomsel: 19 strategi tls1.2 dan 18 tls1.3, IRISANNYA NOL. Blockcheck berhenti di varian
#     pertama yang tembus per keluarga, jadi aturan "harus kerja di tls1.2 DAN tls1.3" (CLAUDE.md 8)
#     nggak bisa dipenuhin mentah-mentah. winws juga nggak bisa bedain tls1.2/1.3 di filter
#     (--filter-l7=tls), jadi profil TLS cuma satu strategi. Aturan: kandidat dari tls1.3 (ClientHello
#     browser modern nawarin 1.3), yang juga ada di tls1.2 diranking paling atas, terus kandidat teratas
#     DIVERIFIKASI beneran (Probe.ps1) sebelum disimpen.
#   - winws.exe: "@<config_file> ... must be the only argument" (help di binary). --dry-run butuh admin
#     (manifest requireAdministrator).
#   - Path di strategi blockcheck format /cygdrive/c/...; fake .bin ada di blockcheck\zapret\files\fake\
#     (nggak ada di zapret-winws\files\), jadi disalin ke folder fake data zapret-id.

Set-StrictMode -Version Latest

function ConvertTo-ZidStrategyText {
    <#
    .SYNOPSIS
    Strategi blockcheck -> teks argumen tanpa --wf-* (milik blockcheck), spasi dirapihin. Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Strategy
    )
    (@($Strategy -split '\s+' | Where-Object { $_ -and $_ -notlike '--wf-*' })) -join ' '
}

function Get-ZidStrategyScore {
    <#
    .SYNOPSIS
    Ciri strategi buat ranking: jumlah mode desync, pakai fooling ts, repeats, jumlah token. Murni.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Strategy
    )
    $tokens = @($Strategy -split '\s+' | Where-Object { $_ })
    $modes = 0
    $repeats = 1
    $usesTs = $false
    foreach ($token in $tokens) {
        if ($token -match '^--dpi-desync=(.+)$') { $modes = @($Matches[1] -split ',' | Where-Object { $_ }).Count }
        elseif ($token -match '^--dpi-desync-repeats=(\d+)$') { $repeats = [int]$Matches[1] }
        elseif ($token -match '^--dpi-desync-fooling=(.+)$') { if (@($Matches[1] -split ',') -contains 'ts') { $usesTs = $true } }
    }
    [pscustomobject]@{ DesyncModes = $modes; UsesTs = $usesTs; Repeats = $repeats; Tokens = $tokens.Count }
}

function Get-ZidWorkingStrategy {
    <#
    .SYNOPSIS
    Strategi (dinormalisasi) yang kerja di SEMUA domain yang butuh bypass buat satu tes. Murni.
    .OUTPUTS
    [pscustomobject] Present, Needed, Strategies
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Entry,
        [Parameter(Mandatory)][string]$Test
    )
    $forTest = @($Entry | Where-Object { $_.Test -eq $Test })
    $domains = @($forTest | ForEach-Object { $_.Domain } | Select-Object -Unique)
    $sets = New-Object -TypeName 'System.Collections.Generic.List[object]'
    foreach ($domain in $domains) {
        $mine = @($forTest | Where-Object { $_.Domain -eq $domain })
        if (@($mine | Where-Object Status -EQ 'NoBypassNeeded').Count) { continue }
        $sets.Add(@($mine | Where-Object Status -EQ 'Strategy' | ForEach-Object { ConvertTo-ZidStrategyText -Strategy $_.Strategy }))
    }
    $common = @()
    if ($sets.Count) {
        $common = @($sets[0])
        for ($i = 1; $i -lt $sets.Count; $i++) {
            $next = @($sets[$i])
            $common = @($common | Where-Object { $next -contains $_ })
        }
    }
    [pscustomobject]@{
        Present    = $forTest.Count -gt 0
        Needed     = $sets.Count -gt 0
        Strategies = @($common | Select-Object -Unique)
    }
}

function Select-ZidBestStrategy {
    <#
    .SYNOPSIS
    Kandidat strategi http & tls dari hasil blockcheck, diranking. Kandidat teratas diverifikasi di Probe.ps1.
    .NOTES
    Ranking: ada di tls1.2 DAN tls1.3 -> tanpa fooling ts -> mode desync paling sedikit -> repeats
    paling kecil -> urutan blockcheck (blockcheck udah ngurutin dari strategi yang lebih aman).
    Kalau dua-duanya butuh bypass: maks -Max dari tls1.3, terus maks -Max dari tls1.2 yang belum kepilih.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Result,
        [ValidateRange(1, 100)][int]$Max = 5
    )
    $reason = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $entries = @($Result.Entries)

    function ConvertTo-Candidate([string]$Kind, [string[]]$Strategies, [string]$Source, [string[]]$Other) {
        $index = 0
        foreach ($strategy in $Strategies) {
            [pscustomobject]@{
                Kind = $Kind; Strategy = $strategy; Source = $Source; Score = (Get-ZidStrategyScore -Strategy $strategy)
                InBoth = ($Other -contains $strategy); Index = $index
            }
            $index++
        }
    }
    function Select-Ranked([object[]]$Candidate, [int]$Limit) {
        @($Candidate | Sort-Object -Property @(
                @{ Expression = { -not $_.InBoth } }
                @{ Expression = { $_.Score.UsesTs } }
                @{ Expression = { $_.Score.DesyncModes } }
                @{ Expression = { $_.Score.Repeats } }
                @{ Expression = { $_.Index } }
            ) | Select-Object -First $Limit)
    }

    $http = Get-ZidWorkingStrategy -Entry $entries -Test 'curl_test_http'
    $httpCandidates = @()
    if ($http.Needed) {
        if ($http.Strategies.Count) {
            $httpCandidates = @(Select-Ranked -Limit $Max -Candidate @(ConvertTo-Candidate -Kind 'http' -Strategies $http.Strategies -Source 'blockcheck http' -Other $http.Strategies))
        }
        else { $reason.Add('http: nggak ada strategi yang kerja di semua domain') }
    }
    elseif ($http.Present) { $reason.Add('http kebuka tanpa bypass') }

    $t12 = Get-ZidWorkingStrategy -Entry $entries -Test 'curl_test_https_tls12'
    $t13 = Get-ZidWorkingStrategy -Entry $entries -Test 'curl_test_https_tls13'
    $tlsCandidates = @()
    if ($t13.Needed -and $t12.Needed) {
        # tls1.3 duluan (ClientHello browser nawarin 1.3), terus tls1.2 yang belum kepilih. Yang mutusin
        # verifikasi 10/10 di trafik asli. 2026-12-01 19:17: strategi tls1.2 yang lolos 5/5 nggak pernah dicoba.
        $first = @(Select-Ranked -Limit $Max -Candidate @(ConvertTo-Candidate -Kind 'tls' -Strategies $t13.Strategies -Source 'blockcheck tls1.3' -Other $t12.Strategies))
        $chosen = @($first | ForEach-Object { $_.Strategy })
        $rest = @($t12.Strategies | Where-Object { $chosen -notcontains $_ })
        $second = @(Select-Ranked -Limit $Max -Candidate @(ConvertTo-Candidate -Kind 'tls' -Strategies $rest -Source 'blockcheck tls1.2' -Other $t13.Strategies))
        $tlsCandidates = @($first) + @($second)
        if (-not @($tlsCandidates | Where-Object InBoth).Count) {
            $reason.Add('tls1.2 dan tls1.3 nggak punya strategi yang sama; kandidat tls1.3 dicoba duluan (mirip browser), terus tls1.2')
        }
    }
    elseif ($t13.Needed) {
        $tlsCandidates = @(Select-Ranked -Limit $Max -Candidate @(ConvertTo-Candidate -Kind 'tls' -Strategies $t13.Strategies -Source 'blockcheck tls1.3' -Other @()))
    }
    elseif ($t12.Needed) {
        $tlsCandidates = @(Select-Ranked -Limit $Max -Candidate @(ConvertTo-Candidate -Kind 'tls' -Strategies $t12.Strategies -Source 'blockcheck tls1.2' -Other @()))
    }
    elseif ($t12.Present -or $t13.Present) { $reason.Add('https kebuka tanpa bypass') }
    if (($t12.Needed -or $t13.Needed) -and -not $tlsCandidates.Count) {
        $reason.Add('tls: nggak ada strategi yang kerja di semua domain')
    }

    [pscustomobject]@{ Http = $httpCandidates; Tls = $tlsCandidates; Reason = $reason.ToArray() }
}

function ConvertTo-ZidWindowsPath {
    <#
    .SYNOPSIS
    /cygdrive/c/a/b -> C:\a\b. Selain itu apa adanya. Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    if ($Path -match '^/cygdrive/([a-zA-Z])(/.*)?$') {
        $rest = if ($Matches[2]) { $Matches[2] -replace '/', '\' } else { '\' }
        return '{0}:{1}' -f $Matches[1].ToUpperInvariant(), $rest
    }
    $Path
}

function ConvertTo-ZidWinwsArgument {
    <#
    .SYNOPSIS
    Profil { Kind = http|tls|quic; Strategy } -> argumen winws produksi + daftar fake .bin yang harus disalin. Murni.
    .NOTES
    Tiap profil di-scope --hostlist (CLAUDE.md 7: nggak boleh desync semua trafik 443). Profil dipisah --new.
    Path yang ada spasinya di-quote; perilaku quote di file @args belum dites di mesin asli (CLAUDE.md 13).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$WinwsProfile,
        [Parameter(Mandatory)][string]$HostlistPath,
        [Parameter(Mandatory)][string]$BundlePath,
        [Parameter(Mandatory)][string]$FakeDirectory
    )
    function Format-PathOption([string]$Option, [string]$Path, [string]$Prefix = '') {
        if ($Path -match '\s') { return '{0}={1}"{2}"' -f $Option, $Prefix, $Path }
        '{0}={1}{2}' -f $Option, $Prefix, $Path
    }
    $arguments = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $fake = New-Object -TypeName 'System.Collections.Generic.List[object]'
    $kinds = @($WinwsProfile | ForEach-Object { [string]$_.Kind })

    $arguments.Add('--comment=zapret-id')
    $ports = @()
    if ($kinds -contains 'http') { $ports += 80 }
    if ($kinds -contains 'tls') { $ports += 443 }
    if ($ports.Count) { $arguments.Add('--wf-tcp=' + ($ports -join ',')) }
    if ($kinds -contains 'quic') {
        $quicFilter = Join-Path -Path $BundlePath -ChildPath 'zapret-winws\windivert.filter\windivert_part.quic_initial_ietf.txt'
        $arguments.Add((Format-PathOption -Option '--wf-raw-part' -Path $quicFilter -Prefix '@'))
    }

    $first = $true
    foreach ($item in $WinwsProfile) {
        if (-not $first) { $arguments.Add('--new') }
        $first = $false
        switch ([string]$item.Kind) {
            'http' { $arguments.Add('--filter-tcp=80'); $arguments.Add('--filter-l7=http') }
            'tls' { $arguments.Add('--filter-tcp=443'); $arguments.Add('--filter-l7=tls') }
            'quic' { $arguments.Add('--filter-udp=443'); $arguments.Add('--filter-l7=quic') }
            default { throw "jenis profil nggak dikenal: $($item.Kind)" }
        }
        $arguments.Add((Format-PathOption -Option '--hostlist' -Path $HostlistPath))
        foreach ($token in @((ConvertTo-ZidStrategyText -Strategy ([string]$item.Strategy)) -split ' ' | Where-Object { $_ })) {
            if ($token -match '^(--[^=]+)=(\+\d+)?(@)?(/cygdrive/[a-zA-Z]/\S+)$') {
                $option = $Matches[1]
                $prefix = '{0}{1}' -f $Matches[2], $Matches[3]
                $windows = ConvertTo-ZidWindowsPath -Path $Matches[4]
                if ($windows -match '\\blockcheck\\zapret\\files\\fake\\([^\\]+)$') {
                    $destination = Join-Path -Path $FakeDirectory -ChildPath $Matches[1]
                    $fake.Add([pscustomobject]@{ Source = $windows; Destination = $destination })
                    $windows = $destination
                }
                $arguments.Add((Format-PathOption -Option $option -Path $windows -Prefix $prefix))
            }
            else {
                $arguments.Add($token)
            }
        }
    }
    [pscustomobject]@{ Arguments = $arguments.ToArray(); FakeFiles = $fake.ToArray() }
}

function ConvertTo-ZidArgumentFileText {
    <#
    .SYNOPSIS
    Isi file @args winws: satu argumen per baris (CRLF). -DryRun naruh --dry-run di depan. Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string[]]$Argument,
        [switch]$DryRun
    )
    $lines = @()
    if ($DryRun) { $lines += '--dry-run' }
    $lines += $Argument
    (($lines | ForEach-Object { $_ + "`r`n" }) -join '')
}

function ConvertFrom-ZidPreset {
    <#
    .SYNOPSIS
    Preset config/presets.json -> profil { Kind, Strategy }. http dulu (kalau ada), lalu tls. Murni.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Preset
    )
    $http = $Preset.PSObject.Properties['http']
    if ($http -and $http.Value) {
        [pscustomobject]@{ Kind = 'http'; Strategy = [string]$http.Value; Source = "preset $($Preset.id)" }
    }
    [pscustomobject]@{ Kind = 'tls'; Strategy = [string]$Preset.https; Source = "preset $($Preset.id)" }
}
