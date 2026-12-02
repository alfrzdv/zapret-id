# Blockcheck.ps1 -- runner blockcheck1 (bash cygwin bundel) + parser SUMMARY. Fase 3.
#
# Fakta dari kode blockcheck.sh di commit caf11b2 (dibaca 2026-12-01):
#   - report_append nyimpen "<testf> ipv<N> <domain> : <nilai>"; COMMON "<testf> ipv<N> : <nilai>".
#   - Nilai: "winws --wf-l3=ipvN --wf-tcp|udp=PORT <strategi>", "winws not working" (diawali
#     "winws " tapi BUKAN strategi), "working without bypass", "test aborted, ... curl code ...".
#   - blog.sh = blockcheck.sh | tee ../blockcheck.log lalu unix2dos, jadi exit code blockcheck
#     HILANG. Status run dibaca dari isi log.
#   - Di Cygwin blockcheck SELALU nyalain tcp timestamps (netsh ... timestamps=enabled).
#   - Blockcheck pakai winws/WinDivert sendiri di blockcheck\zapret\nfq\ (di-pin di lock).
#   - Path script dikirim ke bash format C:/... (sama kayak blockcheck.cmd pakai cygpath -m).

Set-StrictMode -Version Latest

$script:ZidSummaryNew = '^(curl_test_(?:http|https_tls12|https_tls13|http3)) ipv([46]) (\S+) : (.+)$'
$script:ZidSummaryOld = '^ipv([46]) (\S+) (curl_test_\S+) : (.+)$'
$script:ZidCommonLine = '^(curl_test_\S+) ipv([46]) : (.+)$'
$script:ZidTestNames = @{
    curl_test_http        = 'http'
    curl_test_https_tls12 = 'tls1.2'
    curl_test_https_tls13 = 'tls1.3'
    curl_test_http3       = 'quic'
}

# ---------------------------------------------------------------------------- murni

function ConvertTo-ZidBlockcheckValue {
    <#
    .SYNOPSIS
    Klasifikasi nilai baris SUMMARY: Strategy | NotWorking | NoBypassNeeded | Aborted | Other. Murni.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value
    )
    $text = $Value.Trim()
    $status = 'Other'
    $daemon = $null
    $strategy = $null
    if ($text -match '^(winws2?|nfqws|dvtws|tpws) not working$') {
        $status = 'NotWorking'
        $daemon = $Matches[1]
    }
    elseif ($text -eq 'working without bypass') {
        $status = 'NoBypassNeeded'
    }
    elseif ($text -like 'test aborted*') {
        $status = 'Aborted'
    }
    elseif ($text -match '^(winws2?) (.+)$') {
        $status = 'Strategy'
        $daemon = $Matches[1]
        $strategy = $Matches[2].Trim()
    }
    [pscustomobject]@{ Status = $status; Daemon = $daemon; Strategy = $strategy }
}

function ConvertFrom-ZidBlockcheckLog {
    <#
    .SYNOPSIS
    Parse kemunculan TERAKHIR "* SUMMARY" (+ "* COMMON") jadi objek. Murni.
    .OUTPUTS
    [pscustomobject] Completed, DohFailed, Entries[], Common[]
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content
    )
    $lines = @($Content -split '\r?\n')
    $dohFailed = @($lines | Where-Object { $_ -match 'could not find working DoH server' }).Count -gt 0

    $start = -1
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        if ($lines[$i].Trim() -eq '* SUMMARY') { $start = $i; break }
    }

    $entries = New-Object -TypeName 'System.Collections.Generic.List[object]'
    $common = New-Object -TypeName 'System.Collections.Generic.List[object]'
    if ($start -ge 0) {
        for ($i = $start + 1; $i -lt $lines.Count; $i++) {
            $line = $lines[$i].Trim()
            if (-not $line -or $line -eq '* COMMON') { break }
            $parsed = $null
            if ($line -match $script:ZidSummaryNew) {
                $parsed = @{ Test = $Matches[1]; IpVersion = [int]$Matches[2]; Domain = $Matches[3]; Value = $Matches[4] }
            }
            elseif ($line -match $script:ZidSummaryOld) {
                $parsed = @{ Test = $Matches[3]; IpVersion = [int]$Matches[1]; Domain = $Matches[2]; Value = $Matches[4] }
            }
            if (-not $parsed) { continue }
            $kind = ConvertTo-ZidBlockcheckValue -Value $parsed.Value
            $entries.Add([pscustomobject]@{
                    Test = $parsed.Test; IpVersion = $parsed.IpVersion; Domain = $parsed.Domain; Value = $parsed.Value.Trim()
                    Status = $kind.Status; Daemon = $kind.Daemon; Strategy = $kind.Strategy
                })
        }
        $commonStart = -1
        for ($i = $start + 1; $i -lt $lines.Count; $i++) {
            if ($lines[$i].Trim() -eq '* COMMON') { $commonStart = $i; break }
        }
        if ($commonStart -ge 0) {
            for ($i = $commonStart + 1; $i -lt $lines.Count; $i++) {
                $line = $lines[$i].Trim()
                if (-not $line) { break }
                if ($line -notmatch $script:ZidCommonLine) { continue }
                $test = $Matches[1]
                $ipVersion = [int]$Matches[2]
                $value = $Matches[3]
                $kind = ConvertTo-ZidBlockcheckValue -Value $value
                $common.Add([pscustomobject]@{
                        Test = $test; IpVersion = $ipVersion; Value = $value.Trim()
                        Status = $kind.Status; Daemon = $kind.Daemon; Strategy = $kind.Strategy
                    })
            }
        }
    }

    [pscustomobject]@{
        Completed = $start -ge 0
        DohFailed = $dohFailed
        Entries   = $entries.ToArray()
        Common    = $common.ToArray()
    }
}

function ConvertTo-ZidDomainList {
    <#
    .SYNOPSIS
    Rapihin input domain: pecah koma/spasi, buang skema/path/port, huruf kecil, validasi, unik. Murni.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Domain
    )
    $result = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($raw in $Domain) {
        foreach ($piece in ([string]$raw -split '[,\s]+')) {
            $name = $piece.Trim()
            if (-not $name) { continue }
            $name = $name -replace '^[a-z][a-z0-9+.-]*://', ''
            $name = ($name -split '[/?#]')[0]
            $name = ($name -replace ':\d+$', '').TrimEnd('.').ToLowerInvariant()
            if ($name -notmatch '^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9-]{2,63}$') {
                throw "domain nggak valid: $piece"
            }
            if (-not $result.Contains($name)) { $result.Add($name) }
        }
    }
    [string[]]$result.ToArray()
}

function ConvertFrom-ZidHostlist {
    <#
    .SYNOPSIS
    Isi hostlist.txt -> daftar domain (komentar # dan baris kosong dibuang). Murni.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content
    )
    [string[]]@($Content -split '\r?\n' | ForEach-Object { ($_ -replace '#.*$', '').Trim() } | Where-Object { $_ })
}

function ConvertTo-ZidCygwinPath {
    <#
    .SYNOPSIS
    Path Windows -> format campuran C:/... yang diterima bash cygwin (setara cygpath -m). Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    $Path -replace '\\', '/'
}

function ConvertFrom-ZidTcpGlobal {
    <#
    .SYNOPSIS
    Status TCP timestamps dari `netsh interface tcp show global`: enabled | disabled | unknown. Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content
    )
    # Dugaan 2026-12-01: netsh nulis UTF-16 kalau output di-redirect, terus PS 5.1 nge-decode pakai
    # IBM437 -> tiap huruf diselipin NUL dan regex gagal ("unknown"). NUL dibuang dulu.
    $clean = $Content -replace "`0", ''
    if ($clean -match '(?im)timestamps\s*:\s*(enabled|disabled)\s*$') { return $Matches[1].ToLowerInvariant() }
    'unknown'
}

function Get-ZidBlockcheckEnvironment {
    <#
    .SYNOPSIS
    Env var blockcheck, SEMUA di-set eksplisit biar nggak ada prompt (CLAUDE.md 8). Murni.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)][string[]]$Domain,
        [ValidateSet('quick', 'standard')][string]$ScanLevel = 'quick',
        [ValidateRange(1, 10)][int]$Repeats = 5
    )
    $variables = New-Object -TypeName 'System.Collections.Specialized.OrderedDictionary'
    $values = [ordered]@{
        BATCH              = '1'
        DOMAINS            = ($Domain -join ' ')
        IPVS               = '4'
        ENABLE_HTTP        = '1'
        ENABLE_HTTPS_TLS12 = '1'
        ENABLE_HTTPS_TLS13 = '1'
        ENABLE_HTTP3       = '0'
        REPEATS            = [string]$Repeats
        SCANLEVEL          = $ScanLevel
        SKIP_DNSCHECK      = '1'
        SECURE_DNS         = '1'
    }
    foreach ($key in $values.Keys) { $variables[$key] = $values[$key] }
    $variables
}

function Find-ZidTunnelRoute {
    <#
    .SYNOPSIS
    Kalau default route terbaik lewat adapter NON-fisik (VPN/tunnel), balikin namanya; selain itu $null. Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Route,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$IpInterface,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Adapter,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$PhysicalAdapter
    )
    $best = $null
    $bestMetric = [int]::MaxValue
    foreach ($r in $Route) {
        $nic = @($Adapter | Where-Object { $_.InterfaceIndex -eq $r.InterfaceIndex -and [string]$_.Status -eq 'Up' }) | Select-Object -First 1
        if (-not $nic) { continue }
        $ipIf = @($IpInterface | Where-Object { $_.InterfaceIndex -eq $r.InterfaceIndex }) | Select-Object -First 1
        $metric = [int]$r.RouteMetric + $(if ($ipIf) { [int]$ipIf.InterfaceMetric } else { 0 })
        if ($metric -lt $bestMetric) { $best = $nic; $bestMetric = $metric }
    }
    if (-not $best) { return $null }
    if (@($PhysicalAdapter | Where-Object { $_.InterfaceIndex -eq $best.InterfaceIndex }).Count) { return $null }
    [string]$best.Name
}

function Get-ZidTimestampAdvice {
    <#
    .SYNOPSIS
    Saran balikin TCP timestamps setelah blockcheck. Murni.
    .NOTES
    Status dari netsh bisa 'unknown' (parser netsh nggak cocok di Win11 26300, ketauan 2026-12-01).
    Cadangannya baris log blockcheck "enabling tcp timestamps", bukti pasti timestamps dinyalain.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Before,
        [Parameter(Mandatory)][string]$After,
        [Parameter(Mandatory)][AllowEmptyString()][string]$LogContent
    )
    $command = 'netsh interface tcp set global timestamps=disabled'
    $enabledByLog = $LogContent -match '(?im)^enabling tcp timestamps\s*$'
    if ($Before -eq 'disabled' -and $After -eq 'enabled') {
        [pscustomobject]@{ Status = 'Warn'; Text = 'tcp timestamps dinyalain blockcheck'; Detail = @('tadinya mati') }
    }
    elseif ($Before -eq 'unknown' -and $enabledByLog) {
        [pscustomobject]@{ Status = 'Warn'; Text = 'tcp timestamps dinyalain blockcheck'; Detail = @('status awal nggak kebaca', 'default windows: mati') }
    }
    else {
        return
    }
    [pscustomobject]@{ Status = 'Info'; Text = 'kalau strategi nggak pakai fooling ts, balikin (admin)'; Detail = @($command) }
}

function Get-ZidBlockcheckReport {
    <#
    .SYNOPSIS
    Hasil parse -> item laporan buat Write-ZidReport. Murni.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Result,
        [AllowEmptyString()][string]$LogPath
    )
    function ConvertTo-ReportItem {
        param([string]$Section, [string]$Status, [string]$Text, [string[]]$Detail = @())
        [pscustomobject]@{ Section = $Section; Status = $Status; Text = $Text; Detail = $Detail; Next = $null }
    }
    function Get-ShortStrategy([string]$Strategy) { ($Strategy -replace '--wf-\S+\s*', '').Trim() }
    $s = 'blockcheck'
    $logText = if ($LogPath) { $LogPath } else { 'nggak ada log' }

    if ($Result.DohFailed) {
        ConvertTo-ReportItem -Section $s -Status Fail -Text 'blockcheck nggak nemu doh yang jalan' -Detail 'cek koneksi, atau jalanin dns on dulu'
        ConvertTo-ReportItem -Section $s -Status Info -Text 'log' -Detail $logText
        return
    }
    if (-not $Result.Completed) {
        ConvertTo-ReportItem -Section $s -Status Warn -Text 'blockcheck berhenti sebelum selesai' -Detail 'nggak ada * SUMMARY di log'
        ConvertTo-ReportItem -Section $s -Status Info -Text 'log' -Detail $logText
        return
    }

    $keys = @($Result.Entries | ForEach-Object { '{0}|{1}' -f $_.Domain, $_.Test } | Select-Object -Unique)
    foreach ($key in $keys) {
        $group = @($Result.Entries | Where-Object { ('{0}|{1}' -f $_.Domain, $_.Test) -eq $key })
        $short = $script:ZidTestNames[$group[0].Test]
        if (-not $short) { $short = $group[0].Test }
        $text = '{0} {1}' -f $short, $group[0].Domain
        $strategies = @($group | Where-Object Status -EQ 'Strategy')
        if ($strategies.Count) {
            ConvertTo-ReportItem -Section $s -Status Ok -Text $text -Detail "$($strategies.Count) strategi", (Get-ShortStrategy $strategies[0].Strategy)
        }
        elseif (@($group | Where-Object Status -EQ 'NoBypassNeeded').Count) {
            ConvertTo-ReportItem -Section $s -Status Info -Text $text -Detail 'kebuka tanpa bypass'
        }
        elseif (@($group | Where-Object Status -EQ 'Aborted').Count) {
            ConvertTo-ReportItem -Section $s -Status Warn -Text $text -Detail (@($group | Where-Object Status -EQ 'Aborted')[0].Value)
        }
        elseif (@($group | Where-Object Status -EQ 'NotWorking').Count) {
            ConvertTo-ReportItem -Section $s -Status Fail -Text $text -Detail 'nggak ada strategi yang tembus'
        }
        else {
            ConvertTo-ReportItem -Section $s -Status Info -Text $text -Detail $group[0].Value
        }
    }
    $entries = @($Result.Entries)
    if ($entries.Count -and @($entries | Where-Object Status -NE 'NoBypassNeeded').Count -eq 0) {
        ConvertTo-ReportItem -Section $s -Status Info -Text 'domain ini nggak diblok dpi di jaringan ini' `
            -Detail 'blokirnya cuma di dns (udah beres kalau dns on)', 'buat ngetes bypass, pakai domain yang ke-reset (curl 35/56)'
    }
    foreach ($entry in @($Result.Common | Where-Object Status -EQ 'Strategy')) {
        $short = $script:ZidTestNames[$entry.Test]
        if (-not $short) { $short = $entry.Test }
        ConvertTo-ReportItem -Section 'common' -Status Ok -Text "$short semua domain" -Detail (Get-ShortStrategy $entry.Strategy)
    }
    ConvertTo-ReportItem -Section $s -Status Info -Text 'log' -Detail $logText
}

# ---------------------------------------------------------------------------- sistem

function Get-ZidHostlistPath {
    <#
    .SYNOPSIS
    Path hostlist: <data>\hostlist.txt (diisi Faris, satu domain per baris).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Join-Path -Path (Get-ZidDataRoot) -ChildPath 'hostlist.txt'
}

function Get-ZidTcpTimestamp {
    <#
    .SYNOPSIS
    Status TCP timestamps sekarang (netsh, read-only).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $ErrorActionPreference = 'Continue'
    $output = & netsh.exe interface tcp show global 2>&1
    ConvertFrom-ZidTcpGlobal -Content ((@($output) | ForEach-Object { [string]$_ }) -join "`n")
}

function Get-ZidTunnelRoute {
    <#
    .SYNOPSIS
    Nama adapter tunnel/VPN kalau trafik default lagi lewat situ, selain itu $null. Read-only.
    #>
    [CmdletBinding()]
    param()
    Find-ZidTunnelRoute `
        -Route @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 -ErrorAction SilentlyContinue) `
        -IpInterface @(Get-NetIPInterface -AddressFamily IPv4 -ErrorAction SilentlyContinue) `
        -Adapter @(Get-NetAdapter -ErrorAction SilentlyContinue) `
        -PhysicalAdapter @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue)
}

function Invoke-ZidBash {
    <#
    .SYNOPSIS
    Jalanin `bash.exe -i <script>` di console yang sama (output blockcheck kebaca langsung) dengan env tambahan.
    .NOTES
    -i wajib: /etc/bash.bashrc naruh curl bundel di depan PATH. Env dibalikin setelah selesai.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string]$Bash,
        [Parameter(Mandatory)][string]$Script,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Environment
    )
    $saved = @{}
    foreach ($name in @($Environment.Keys)) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        [Environment]::SetEnvironmentVariable($name, [string]$Environment[$name], 'Process')
    }
    try {
        $process = Start-Process -FilePath $Bash -ArgumentList @('-i', ('"{0}"' -f $Script)) -NoNewWindow -Wait -PassThru
        [int]$process.ExitCode
    }
    finally {
        foreach ($name in @($saved.Keys)) {
            [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process')
        }
    }
}

function Invoke-ZidEnginePreflight {
    <#
    .SYNOPSIS
    Sebelum winws/blockcheck jalan: bundle valid, nggak ada stack WinDivert lain, trafik nggak lewat
    VPN; terus stop zapret-id dan kill winws/goodbyedpi nyasar.
    .NOTES
    Temuan 2026-12-01: ada winws yang BUKAN dari zid (elevated, induknya udah nutup) jalan barengan
    waktu probe. Dua winws barengan bikin hasil uji nggak bisa dipercaya.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Retry = '.\zid.ps1 probe'
    )
    $mode = Get-ZidUiMode
    function Write-Line([string]$Status, [string]$Text, [string[]]$Detail = @()) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status $Status -Text $Text -Detail $Detail -Mode $mode)
    }
    $check = Test-ZidBundle -Path (Get-ZidBundlePath)
    if (-not $check.Ok) {
        Write-Line -Status Fail -Text 'bundle nggak valid' -Detail @($check.Problems)
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Command '.\zid.ps1 setup' -Mode $mode)
        Exit-ZidCommand -Message 'bundle nggak valid'
    }
    $conflict = @(Get-ZidConflict)
    $stack = @($conflict | Where-Object { $_.Kind -eq 'WinDivert' -and $_.Running -and $_.Source -eq 'service' })
    if ($stack.Count) {
        Write-Line -Status Fail -Text 'stack windivert lain jalan' -Detail (@($stack | ForEach-Object { $_.Name.ToLowerInvariant() }) -join ', '), 'uji butuh semua bypass lain mati'
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'stop dulu service itu, terus ulang' -Command $Retry -Mode $mode)
        Exit-ZidCommand -Message 'stack windivert lain jalan'
    }
    $tunnel = Get-ZidTunnelRoute
    if ($tunnel) {
        Write-Line -Status Fail -Text 'trafik lewat vpn' -Detail $tunnel, 'hasil uji bakal ngaco'
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'putus vpn, terus ulang' -Command $Retry -Mode $mode)
        Exit-ZidCommand -Message "trafik lewat vpn $tunnel"
    }
    $vpn = @($conflict | Where-Object { $_.Kind -eq 'Vpn' -and $_.Running })
    if ($vpn.Count) {
        Write-Line -Status Warn -Text 'service vpn jalan' -Detail (@($vpn | ForEach-Object { $_.Name }) -join ', '), 'pastiin nggak lagi connect'
    }

    if (-not $PSCmdlet.ShouldProcess('winws / zapret-id yang lagi jalan', 'stop sebelum uji')) { return }
    $service = Get-Service -Name 'zapret-id' -ErrorAction SilentlyContinue
    if ($service -and [string]$service.Status -eq 'Running') {
        Stop-Service -Name 'zapret-id' -ErrorAction Stop
        Write-Line -Status Info -Text 'service zapret-id distop dulu'
    }
    $stray = @(Get-Process -Name 'winws', 'winws2', 'goodbyedpi' -ErrorAction SilentlyContinue | Where-Object { $_ })
    if ($stray.Count) {
        $names = @($stray | ForEach-Object { [string]$_.Name } | Select-Object -Unique)
        Stop-Process -Name $names -Force -ErrorAction SilentlyContinue
        Write-Line -Status Info -Text 'proses bypass nyasar di-kill' -Detail ($names -join ', ')
        Write-ZidLog -Command 'probe' -Message "proses bypass nyasar di-kill: $($names -join ', ')"
    }
}

function Invoke-ZidBlockcheck {
    <#
    .SYNOPSIS
    Jalanin blockcheck1 (blog.sh lewat bash cygwin bundel), salin log, parse SUMMARY. Butuh admin.
    .NOTES
    Sebelum: bundle valid, nggak ada stack WinDivert lain, trafik nggak lewat VPN, stop zapret-id,
    kill winws nyasar, catat tcp timestamps. Sesudah (juga kalau abort/ctrl+c): kill winws sisa,
    salin log, tawarin balikin timestamps.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string[]]$Domain,
        [ValidateSet('quick', 'standard')][string]$ScanLevel = 'quick',
        # 5, bukan 2: DPI Telkomsel bocor +-30%, jadi dengan 2 percobaan strategi kosong lolos kebetulan 9% (2026-12-01).
        [ValidateRange(1, 10)][int]$Repeats = 5
    )
    $mode = Get-ZidUiMode
    function Write-Line([string]$Status, [string]$Text, [string[]]$Detail = @()) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status $Status -Text $Text -Detail $Detail -Mode $mode)
    }
    $domains = @(ConvertTo-ZidDomainList -Domain $Domain)
    $bundle = Get-ZidBundlePath
    Invoke-ZidEnginePreflight -Retry '.\zid.ps1 probe -Full' -WhatIf:$WhatIfPreference

    $bash = Join-Path -Path $bundle -ChildPath 'cygwin\bin\bash.exe'
    $script = ConvertTo-ZidCygwinPath -Path (Join-Path -Path $bundle -ChildPath 'blockcheck\zapret\blog.sh')
    $bundleLog = Join-Path -Path $bundle -ChildPath 'blockcheck\blockcheck.log'
    $variables = Get-ZidBlockcheckEnvironment -Domain $domains -ScanLevel $ScanLevel -Repeats $Repeats
    if (-not $PSCmdlet.ShouldProcess(($domains -join ', '), "blockcheck (scan $ScanLevel)")) { return }

    $before = Get-ZidTcpTimestamp
    $after = $before
    if (Test-Path -LiteralPath $bundleLog) { Remove-Item -LiteralPath $bundleLog -Force }
    Write-Line -Status Info -Text 'blockcheck mulai' -Detail ($domains -join ', '), "scan $ScanLevel", 'bisa puluhan menit', 'ctrl+c buat berhenti'
    Write-ZidLog -Command 'probe' -Message "blockcheck mulai: $($domains -join ' ') scan=$ScanLevel repeats=$Repeats timestamps=$before"

    $watch = [Diagnostics.Stopwatch]::StartNew()
    $copied = $null
    $exitCode = $null
    try {
        $exitCode = Invoke-ZidBash -Bash $bash -Script $script -Environment $variables
    }
    finally {
        # blockcheck1 nggak punya guard timer: winws bisa nyisa kalau abort/timeout.
        Stop-Process -Name 'winws', 'winws2' -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $bundleLog) {
            $logDirectory = Join-Path -Path (Get-ZidDataRoot) -ChildPath 'logs'
            if (-not (Test-Path -LiteralPath $logDirectory)) { [void](New-Item -ItemType Directory -Path $logDirectory -Force) }
            $copied = Join-Path -Path $logDirectory -ChildPath ('blockcheck-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
            Copy-Item -LiteralPath $bundleLog -Destination $copied -Force
            Write-ZidLog -Command 'probe' -Message "log blockcheck disalin ke $copied"
        }
        $after = Get-ZidTcpTimestamp
        $content = if ($copied) { [IO.File]::ReadAllText($copied) } else { '' }
        foreach ($advice in @(Get-ZidTimestampAdvice -Before $before -After $after -LogContent $content)) {
            Write-Line -Status $advice.Status -Text $advice.Text -Detail $advice.Detail
        }
    }
    $result = ConvertFrom-ZidBlockcheckLog -Content $content
    $minutes = [Math]::Round($watch.Elapsed.TotalMinutes, 1)
    Write-Line -Status Info -Text 'blockcheck selesai' -Detail "$minutes menit"
    Write-ZidLog -Command 'probe' -Message ("blockcheck selesai {0} menit, completed={1}, dohFailed={2}, entri={3}" -f $minutes, $result.Completed, $result.DohFailed, @($result.Entries).Count)

    [pscustomobject]@{
        Result           = $result
        LogPath          = $copied
        ExitCode         = $exitCode
        Domain           = $domains
        ScanLevel        = $ScanLevel
        TimestampsBefore = $before
        TimestampsAfter  = $after
    }
}
