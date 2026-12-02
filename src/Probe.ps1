# Probe.ps1 -- uji situs, probe preset cepat, perintah probe & status. Fase 3, 4, 6.
#
# Data asli 2026-12-01 yang ngebentuk aturan di sini:
#   - DPI Telkomsel NGGAK konsisten (tls1.2: 1 tembus 1 reset). Satu curl bisa kebetulan lolos, jadi
#     verifikasi pakai beberapa percobaan dan gagal satu = gagal.
#   - Server bisa jawab 403 ke curl padahal koneksinya tembus. Respons HTTP apa pun (selain redirect ke
#     block page) = OK.
#   - DNS ISP rumah ngejawab IP blokir 202.169.44.80 (nolak koneksi -> curl 7). Telkomsel: 202.3.218.137.
#     Cek DNS dulu, baru klasifikasi curl.

Set-StrictMode -Version Latest

# Jumlah percobaan per domain buat baseline, uji preset/kandidat, dan verifikasi `on`.
# Data 2026-12-01: DPI Telkomsel bocor +-30% (tanpa bypass OK 3/10). Dengan 3 percobaan, strategi yang
# nggak ngapa-ngapain lolos kebetulan 0,3^3 = 2,7% (P3b sempat kesimpen gara-gara ini). 10/10: 0,3^10 = 0,0006%.
$script:ZidSiteAttempts = 10
# `zid status` cuma cek cepet, bukan buat mutusin strategi (usulan S1, disetujui Faris 2026-12-02).
$script:ZidStatusAttempts = 3

function Get-ZidBlockSignature {
    <#
    .SYNOPSIS
    Tanda blokir dari config/block-signatures.json (IP DNS, CNAME, host block page).
    #>
    [CmdletBinding()]
    param(
        [string]$Path = (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'config\block-signatures.json')
    )
    Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
}

function Get-ZidPreset {
    <#
    .SYNOPSIS
    Preset kandidat dari config/presets.json.
    #>
    [CmdletBinding()]
    param(
        [string]$Path = (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'config\presets.json')
    )
    (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json).presets
}

function ConvertTo-ZidSiteStatus {
    <#
    .SYNOPSIS
    Klasifikasi satu percobaan: OK / DNS_BLOCKED / DPI_RESET / HTTP_REDIRECT / IP_BLOCKED? / TIMEOUT / ERROR. Murni.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()][object]$CurlExitCode,
        [Parameter(Mandatory)][AllowEmptyString()][string]$CurlOutput,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Address,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Cname,
        [Parameter(Mandatory)][object]$Signature
    )
    function ConvertTo-Result([string]$Status, [string]$Detail) { [pscustomobject]@{ Status = $Status; Detail = $Detail } }
    $blockIps = @($Signature.dnsBlockIps)
    foreach ($ip in $Address) {
        if ($blockIps -contains $ip) { return ConvertTo-Result -Status 'DNS_BLOCKED' -Detail "resolve ke ip blokir $ip" }
    }
    foreach ($name in $Cname) {
        foreach ($pattern in @($Signature.dnsBlockCnames)) {
            if ($name -eq $pattern -or $name.EndsWith(".$pattern")) { return ConvertTo-Result -Status 'DNS_BLOCKED' -Detail "cname $name" }
        }
    }
    $firstLine = (($CurlOutput -split '\r?\n') | Where-Object { $_ } | Select-Object -First 1)
    switch ([int]$CurlExitCode) {
        0 {
            $parts = @($CurlOutput.Trim() -split '\s+', 2)
            $code = $parts[0]
            $redirect = if ($parts.Count -gt 1) { $parts[1].Trim() } else { '' }
            if ($redirect) {
                $hostName = ''
                try { $hostName = ([uri]$redirect).Host } catch { $hostName = '' }
                foreach ($blocked in @($Signature.httpBlockHosts)) {
                    if ($hostName -eq $blocked -or $hostName.EndsWith(".$blocked")) {
                        return ConvertTo-Result -Status 'HTTP_REDIRECT' -Detail "$code ke $hostName"
                    }
                }
            }
            return ConvertTo-Result -Status 'OK' -Detail "http $code"
        }
        6 { return ConvertTo-Result -Status 'DNS_BLOCKED' -Detail 'nggak ke-resolve' }
        7 { return ConvertTo-Result -Status 'IP_BLOCKED?' -Detail 'koneksi ditolak padahal dns bener' }
        # Pesan curl disimpen: "Resolving timed out" (DNS/DoH macet) beda penyebab sama "Connection timed out".
        28 { return ConvertTo-Result -Status 'TIMEOUT' -Detail $(if ($firstLine) { [string]$firstLine } else { 'timeout' }) }
        35 { return ConvertTo-Result -Status 'DPI_RESET' -Detail $firstLine }
        56 { return ConvertTo-Result -Status 'DPI_RESET' -Detail $firstLine }
        default { return ConvertTo-Result -Status 'ERROR' -Detail "curl $CurlExitCode $firstLine".Trim() }
    }
}

function Resolve-ZidSiteAddress {
    <#
    .SYNOPSIS
    IPv4 + CNAME satu domain lewat resolver Windows (DoH kalau dns on). Read-only, nggak throw.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Domain
    )
    $records = @(Resolve-DnsName -Name $Domain -Type A -DnsOnly -ErrorAction SilentlyContinue)
    [pscustomobject]@{
        Address = @($records | Where-Object { [string]$_.Type -eq 'A' } | ForEach-Object { [string]$_.IPAddress })
        Cname   = @($records | Where-Object { [string]$_.Type -eq 'CNAME' } | ForEach-Object { [string]$_.NameHost })
    }
}

function Test-ZidSite {
    <#
    .SYNOPSIS
    Uji satu domain (https) pakai curl.exe System32. Status OK cuma kalau SEMUA percobaan OK.
    .OUTPUTS
    [pscustomobject] Domain, Status, Detail, Attempts (yang dijalanin), Ok (yang OK)
    .NOTES
    Default berhenti di gagal pertama (cukup buat mutusin lolos/nggak). -AllAttempts jalanin semua buat
    ngukur tingkat bocor DPI; tetap berhenti di DNS_BLOCKED (jawaban DNS nggak berubah) dan TIMEOUT
    (biar nggak nunggu 10 x 8 detik).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Domain,
        [ValidateRange(1, 20)][int]$Attempts = 1,
        [switch]$AllAttempts,
        [ValidateRange(1, 60)][int]$TimeoutSec = 8,
        [object]$Signature = (Get-ZidBlockSignature)
    )
    $resolved = Resolve-ZidSiteAddress -Domain $Domain
    $curlArgs = @('-sS', '-o', 'NUL', '-w', '%{http_code} %{redirect_url}', '--max-time', [string]$TimeoutSec, "https://$Domain")
    $ok = 0
    $done = 0
    $failure = $null
    $last = $null
    for ($i = 1; $i -le $Attempts; $i++) {
        $curl = Invoke-ZidCurl -Argument $curlArgs
        $last = ConvertTo-ZidSiteStatus -CurlExitCode $curl.ExitCode -CurlOutput ([string]$curl.Output) `
            -Address @($resolved.Address) -Cname @($resolved.Cname) -Signature $Signature
        $done = $i
        if ($last.Status -eq 'OK') { $ok++; continue }
        if (-not $failure) { $failure = $last }
        if (-not $AllAttempts -or $last.Status -in 'DNS_BLOCKED', 'TIMEOUT') { break }
    }
    $result = if ($failure) { $failure } else { $last }
    [pscustomobject]@{ Domain = $Domain; Status = $result.Status; Detail = $result.Detail; Attempts = $done; Ok = $ok }
}

function ConvertTo-ZidSiteSummary {
    <#
    .SYNOPSIS
    Hasil Test-ZidSite -> "a.example DPI_RESET (3/10 ok), b.example OK (10/10 ok)". Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Site
    )
    (@($Site | ForEach-Object {
                $okProperty = $_.PSObject.Properties['Ok']
                $attemptsProperty = $_.PSObject.Properties['Attempts']
                if ($okProperty -and $attemptsProperty) { '{0} {1} ({2}/{3} ok)' -f $_.Domain, $_.Status, $okProperty.Value, $attemptsProperty.Value }
                else { '{0} {1}' -f $_.Domain, $_.Status }
            })) -join ', '
}

function Invoke-ZidPresetProbe {
    <#
    .SYNOPSIS
    Coba tiap preset: start winws (hostlist sementara = domain uji), uji domain, stop. Preset pertama yang semua OK menang.
    .OUTPUTS
    [pscustomobject] NeedBypass, DnsBlocked, Baseline, Results, Winner, EngineError
    .NOTES
    Butuh admin. Kalau tanpa winws semua udah OK -> nggak perlu bypass. Kalau DNS masih diblok ->
    berhenti (winws nggak bisa benerin DNS, jalanin dns on dulu).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string[]]$Domain,
        [object[]]$Preset = (Get-ZidPreset),
        [ValidateRange(1, 20)][int]$Attempts = $script:ZidSiteAttempts
    )
    $mode = Get-ZidUiMode
    function Write-Line([string]$Status, [string]$Text, [string[]]$Detail = @()) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status $Status -Text $Text -Detail $Detail -Mode $mode)
    }

    $result = [ordered]@{ NeedBypass = $true; DnsBlocked = $false; Baseline = @(); Results = @(); Winner = $null; EngineError = $null }
    # Baseline jalanin semua percobaan: tingkat bocor DPI nentuin seberapa bisa dipercaya hasil uji preset.
    $baseline = @($Domain | ForEach-Object { Test-ZidSite -Domain $_ -Attempts $Attempts -AllAttempts })
    $result.Baseline = $baseline
    Write-Line -Status Info -Text 'tanpa bypass' -Detail (ConvertTo-ZidSiteSummary -Site $baseline)
    Write-ZidLog -Command 'probe' -Message ('tanpa bypass: {0}' -f (ConvertTo-ZidSiteSummary -Site $baseline))
    if (@($baseline | Where-Object Status -NE 'OK').Count -eq 0) {
        $result.NeedBypass = $false
        return [pscustomobject]$result
    }
    if (@($baseline | Where-Object Status -EQ 'DNS_BLOCKED').Count) {
        $result.DnsBlocked = $true
        return [pscustomobject]$result
    }
    if (-not $PSCmdlet.ShouldProcess(($Domain -join ', '), 'probe preset winws')) { return [pscustomobject]$result }

    $trials = @($Preset | ForEach-Object {
            [pscustomobject]@{ Name = "preset $($_.id)"; Profiles = @(ConvertFrom-ZidPreset -Preset $_); Preset = $_ }
        })
    $trial = Invoke-ZidProfileTrial -Domain $Domain -Trial $trials -Attempts $Attempts
    $result.Results = @($trial.Results)
    $result.EngineError = $trial.EngineError
    if ($trial.Winner) { $result.Winner = $trial.Winner.Preset }
    [pscustomobject]$result
}

function Invoke-ZidProfileTrial {
    <#
    .SYNOPSIS
    Coba daftar kandidat { Name, Profiles } satu-satu: --dry-run, start winws, uji domain, stop.
    Kandidat pertama yang semua domainnya OK menang.
    .OUTPUTS
    [pscustomobject] Results, Winner, EngineError
    .NOTES
    Butuh admin. Hostlist sementara = domain uji (bukan hostlist asli). winws gagal start (misal driver
    ditolak) -> berhenti, pesannya dibawa di EngineError.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string[]]$Domain,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Trial,
        [ValidateRange(1, 20)][int]$Attempts = $script:ZidSiteAttempts
    )
    $mode = Get-ZidUiMode
    function Write-Line([string]$Status, [string]$Text, [string[]]$Detail = @()) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status $Status -Text $Text -Detail $Detail -Mode $mode)
    }

    $outcome = [ordered]@{ Results = @(); Winner = $null; EngineError = $null }
    if (-not $PSCmdlet.ShouldProcess(($Domain -join ', '), "uji $(@($Trial).Count) kandidat winws")) { return [pscustomobject]$outcome }

    $dataRoot = Get-ZidDataRoot
    $hostlist = Join-Path -Path (Join-Path -Path $dataRoot -ChildPath 'probe') -ChildPath 'hostlist-probe.txt'
    [void](New-Item -ItemType Directory -Path (Split-Path -Parent $hostlist) -Force)
    Set-Content -LiteralPath $hostlist -Value $Domain -Encoding ASCII
    $bundle = Get-ZidBundlePath
    $fakeDirectory = Join-Path -Path $dataRoot -ChildPath 'fake'

    $results = New-Object -TypeName 'System.Collections.Generic.List[object]'
    foreach ($item in $Trial) {
        $converted = ConvertTo-ZidWinwsArgument -WinwsProfile @($item.Profiles) -HostlistPath $hostlist -BundlePath $bundle -FakeDirectory $fakeDirectory
        foreach ($fake in @($converted.FakeFiles)) {
            [void](New-Item -ItemType Directory -Path (Split-Path -Parent $fake.Destination) -Force)
            Copy-Item -LiteralPath $fake.Source -Destination $fake.Destination -Force
        }
        $dry = Test-ZidEngineArgument -Argument $converted.Arguments
        if (-not $dry.Ok) {
            $results.Add([pscustomobject]@{ Name = $item.Name; Ok = $false; Sites = @(); Error = "dry-run: $($dry.Output)" })
            Write-Line -Status Fail -Text $item.Name -Detail 'argumen ditolak --dry-run', $dry.Output
            continue
        }
        try {
            $engine = Start-ZidEngineForeground -Argument $converted.Arguments
        }
        catch {
            $outcome.EngineError = $_.Exception.Message
            Write-Line -Status Fail -Text 'winws gagal jalan' -Detail $outcome.EngineError
            break
        }
        try {
            $sites = @($Domain | ForEach-Object { Test-ZidSite -Domain $_ -Attempts $Attempts })
        }
        finally {
            Stop-ZidEngineForeground -Engine $engine
        }
        $ok = @($sites | Where-Object Status -NE 'OK').Count -eq 0
        $results.Add([pscustomobject]@{ Name = $item.Name; Ok = $ok; Sites = $sites; Error = $null })
        Write-Line -Status $(if ($ok) { 'Ok' } else { 'Fail' }) -Text $item.Name -Detail (ConvertTo-ZidSiteSummary -Site $sites)
        Write-ZidLog -Command 'probe' -Message ('{0}: {1}' -f $item.Name, (ConvertTo-ZidSiteSummary -Site $sites))
        if ($ok) { $outcome.Winner = $item; break }
    }
    $outcome.Results = $results.ToArray()
    [pscustomobject]$outcome
}

function Get-ZidNetworkProfile {
    <#
    .SYNOPSIS
    Profil tersimpan buat satu network key, atau $null.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$NetworkKey
    )
    $path = Join-Path -Path (Join-Path -Path (Get-ZidDataRoot) -ChildPath 'profiles') -ChildPath "$NetworkKey.json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
}

function Save-ZidNetworkProfile {
    <#
    .SYNOPSIS
    Simpen profil jaringan: profiles\<key>.json + winws-args\<key>.txt + salin fake .bin.
    .NOTES
    Profil kosong = jaringan ini nggak butuh bypass (zid on nanti cukup bilang gitu).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][object]$Network,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$WinwsProfile,
        [Parameter(Mandatory)][string]$Source,
        [AllowEmptyCollection()][string[]]$Reason = @(),
        [AllowEmptyCollection()][string[]]$Domain = @(),
        # Hasil ConvertTo-ZidWinwsArgument pakai hostlist ASLI (wajib kalau profil nggak kosong).
        [object]$Converted
    )
    $root = Get-ZidDataRoot
    $profilePath = Join-Path -Path (Join-Path -Path $root -ChildPath 'profiles') -ChildPath "$($Network.Key).json"
    $argsPath = Join-Path -Path (Join-Path -Path $root -ChildPath 'winws-args') -ChildPath "$($Network.Key).txt"
    if (-not $PSCmdlet.ShouldProcess($profilePath, "simpan profil jaringan $($Network.Name)")) { return }

    $needBypass = @($WinwsProfile).Count -gt 0
    if ($needBypass) {
        if (-not $Converted) { throw 'profil butuh bypass tapi argumen winws belum dikonversi' }
        foreach ($fake in @($Converted.FakeFiles)) {
            [void](New-Item -ItemType Directory -Path (Split-Path -Parent $fake.Destination) -Force)
            Copy-Item -LiteralPath $fake.Source -Destination $fake.Destination -Force
        }
        Write-ZidArgumentFile -Path $argsPath -Argument $Converted.Arguments
    }
    $usesTs = @($WinwsProfile | Where-Object { (Get-ZidStrategyScore -Strategy ([string]$_.Strategy)).UsesTs }).Count -gt 0
    $data = [ordered]@{
        version     = 1
        networkKey  = $Network.Key
        networkName = $Network.Name
        createdAt   = (Get-Date).ToString('o')
        needBypass  = $needBypass
        source      = $Source
        reason      = @($Reason)
        domains     = @($Domain)
        profiles    = @($WinwsProfile | ForEach-Object { [pscustomobject]@{ Kind = $_.Kind; Strategy = $_.Strategy; Source = $_.Source } })
        usesTs      = $usesTs
        argsFile    = $(if ($needBypass) { $argsPath } else { $null })
    }
    [void](New-Item -ItemType Directory -Path (Split-Path -Parent $profilePath) -Force)
    [IO.File]::WriteAllText($profilePath, (ConvertTo-Json -InputObject ([pscustomobject]$data) -Depth 6), (New-Object -TypeName 'System.Text.UTF8Encoding' -ArgumentList $false))
    Write-ZidLog -Command 'probe' -Message "profil disimpen: $profilePath ($Source)"
    [pscustomobject]@{ ProfilePath = $profilePath; ArgsPath = $data.argsFile; NeedBypass = $needBypass; UsesTs = $usesTs }
}

function Invoke-ZidProbe {
    <#
    .SYNOPSIS
    Perintah `zid probe`: preset cepat dulu, blockcheck kalau semua gagal atau -Full. Simpan profil jaringan.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '',
        Justification = 'Nerusin -WhatIf ke Invoke-ZidBlockcheck, yang manggil ShouldProcess sebelum ngubah apa pun.')]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [switch]$Full,
        # Kosong = 3 domain pertama di hostlist.
        [string[]]$Domain
    )
    $mode = Get-ZidUiMode
    $whatIf = [bool]$WhatIfPreference
    function Write-Line([string]$Status, [string]$Text, [string[]]$Detail = @()) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status $Status -Text $Text -Detail $Detail -Mode $mode)
    }
    function Write-EngineFailure([string]$Message) {
        Write-Line -Status Fail -Text 'winws gagal jalan' -Detail $Message
        if ($Message -match "driver|can't load|cannot load|1275|577") {
            # CLAUDE.md 2 aturan 2: jelasin, jangan matiin fitur keamanan apa pun secara otomatis.
            Write-Line -Status Info -Text 'kemungkinan driver windivert ditolak windows' -Detail 'cek .\zid.ps1 doctor (memory integrity)', 'zid nggak bakal ngubah setelan keamanan, itu keputusan lo'
        }
    }

    $domains = @()
    if (@($Domain | Where-Object { $_ }).Count) {
        $domains = @(ConvertTo-ZidDomainList -Domain $Domain)
    }
    else {
        $path = Get-ZidHostlistPath
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $listed = @(ConvertFrom-ZidHostlist -Content (Get-Content -LiteralPath $path -Raw -Encoding UTF8))
            if ($listed.Count) { $domains = @(ConvertTo-ZidDomainList -Domain $listed | Select-Object -First 3) }
        }
        if ($domains.Count -eq 0) {
            Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Fail -Text 'nggak ada domain buat dites' -Detail "isi $path", 'satu domain per baris' -Mode $mode)
            Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'atau langsung' -Command '.\zid.ps1 probe -Domains situs.example' -Mode $mode)
            Exit-ZidCommand -Message 'nggak ada domain buat dites'
        }
    }

    $network = Get-ZidNetworkKey
    Write-Line -Status Info -Text "jaringan $($network.Name)" -Detail "key $($network.Key)", ($domains -join ', ')

    $profiles = @()
    $source = ''
    $reason = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $scan = 'standard'

    if (-not $Full) {
        # Bersihin winws/stack lain dulu, biar uji tanpa bypass & uji preset nggak kecampur.
        Invoke-ZidEnginePreflight -WhatIf:$whatIf
        $preset = Invoke-ZidPresetProbe -Domain $domains -WhatIf:$whatIf
        if (-not $preset.NeedBypass) {
            Write-Line -Status Ok -Text 'semua domain uji kebuka tanpa bypass' -Detail 'jaringan ini nggak butuh winws'
            if (-not $whatIf) {
                [void](Save-ZidNetworkProfile -Network $network -WinwsProfile @() -Source 'tanpa bypass' -Reason @('semua domain uji OK tanpa winws') -Domain $domains)
            }
            return
        }
        if ($preset.DnsBlocked) {
            Write-Line -Status Fail -Text 'dns masih diblok' -Detail 'winws nggak bisa benerin dns'
            Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'nyalain doh dulu' -Command '.\zid.ps1 dns on' -Mode $mode)
            Exit-ZidCommand -Message 'dns masih diblok'
        }
        if ($whatIf) { return }
        if ($preset.EngineError) {
            Write-EngineFailure -Message $preset.EngineError
            Exit-ZidCommand -Message "winws gagal jalan: $($preset.EngineError)"
        }
        if ($preset.Winner) {
            $profiles = @(ConvertFrom-ZidPreset -Preset $preset.Winner)
            $source = "preset $($preset.Winner.id)"
            $reason.Add("preset $($preset.Winner.id) tembus di semua domain uji")
        }
        else {
            Write-Line -Status Info -Text 'semua preset gagal' -Detail 'lanjut blockcheck (scan quick)'
            $scan = 'quick'
        }
    }

    if ($profiles.Count -eq 0) {
        $run = Invoke-ZidBlockcheck -Domain $domains -ScanLevel $scan -WhatIf:$whatIf
        if (-not $run) { return }
        Write-ZidUi -Mode $mode -Segment @()
        Write-ZidReport -Item @(Get-ZidBlockcheckReport -Result $run.Result -LogPath ([string]$run.LogPath)) -Mode $mode
        if ($run.Result.DohFailed -or -not $run.Result.Completed) {
            Exit-ZidCommand -Message 'blockcheck nggak selesai'
        }
        $selection = Select-ZidBestStrategy -Result $run.Result -Max 5
        foreach ($line in @($selection.Reason)) { $reason.Add($line) }
        $tls = @($selection.Tls)
        $http = @($selection.Http)
        if ($tls.Count -eq 0 -and $http.Count -eq 0) {
            $entries = @($run.Result.Entries)
            if ($entries.Count -and @($entries | Where-Object Status -NE 'NoBypassNeeded').Count -eq 0) {
                Write-Line -Status Ok -Text 'semua domain uji kebuka tanpa bypass' -Detail 'jaringan ini nggak butuh winws'
                [void](Save-ZidNetworkProfile -Network $network -WinwsProfile @() -Source 'tanpa bypass' -Reason @($reason) -Domain $domains)
                return
            }
            Write-Line -Status Fail -Text 'nggak ada strategi yang bisa dipakai' -Detail @($reason)
            Exit-ZidCommand -Message 'nggak ada strategi yang bisa dipakai'
        }
        $httpProfile = @()
        if ($http.Count) { $httpProfile = @($http[0]) }
        $trials = @()
        if ($tls.Count) {
            for ($i = 0; $i -lt $tls.Count; $i++) {
                $origin = [string]$tls[$i].Source -replace '^blockcheck ', ''
                $trials += [pscustomobject]@{ Name = "kandidat $($i + 1) ($origin)"; Profiles = @($httpProfile) + @($tls[$i]) }
            }
        }
        else {
            $trials += [pscustomobject]@{ Name = 'kandidat http'; Profiles = @($httpProfile) }
        }
        Write-Line -Status Info -Text 'verifikasi kandidat' -Detail "$($trials.Count) kandidat", "tiap domain harus ok $script:ZidSiteAttempts/$script:ZidSiteAttempts (dpi bisa bocor)"
        $trial = Invoke-ZidProfileTrial -Domain $domains -Trial $trials -Attempts $script:ZidSiteAttempts
        if ($trial.EngineError) {
            Write-EngineFailure -Message $trial.EngineError
            Exit-ZidCommand -Message "winws gagal jalan: $($trial.EngineError)"
        }
        if (-not $trial.Winner) {
            Write-Line -Status Fail -Text 'nggak ada kandidat yang lolos verifikasi' -Detail "log: $($run.LogPath)"
            if ($scan -eq 'quick') {
                Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'coba scan lebih lengkap' -Command ".\zid.ps1 probe -Full -Domains $($domains -join ',')" -Mode $mode)
            }
            Exit-ZidCommand -Message 'nggak ada kandidat yang lolos verifikasi'
        }
        $profiles = @($trial.Winner.Profiles)
        $source = 'blockcheck'
        $reason.Add("$($trial.Winner.Name) lolos verifikasi")
    }

    # Argumen final pakai hostlist ASLI, dicek --dry-run dulu sebelum disimpen.
    $hostlist = Get-ZidHostlistPath
    $fakeDirectory = Join-Path -Path (Get-ZidDataRoot) -ChildPath 'fake'
    $converted = ConvertTo-ZidWinwsArgument -WinwsProfile $profiles -HostlistPath $hostlist -BundlePath (Get-ZidBundlePath) -FakeDirectory $fakeDirectory
    foreach ($fake in @($converted.FakeFiles)) {
        [void](New-Item -ItemType Directory -Path (Split-Path -Parent $fake.Destination) -Force)
        Copy-Item -LiteralPath $fake.Source -Destination $fake.Destination -Force
    }
    $dry = Test-ZidEngineArgument -Argument $converted.Arguments
    if (-not $dry.Ok) {
        Write-Line -Status Fail -Text 'argumen final ditolak --dry-run' -Detail $dry.Output
        Exit-ZidCommand -Message "argumen final ditolak --dry-run: $($dry.Output)"
    }
    $saved = Save-ZidNetworkProfile -Network $network -WinwsProfile $profiles -Source $source -Reason @($reason) -Domain $domains -Converted $converted

    Write-ZidUi -Mode $mode -Segment @()
    Write-Line -Status Ok -Text 'profil disimpen' -Detail $source, "jaringan $($network.Name)"
    foreach ($item in $profiles) { Write-Line -Status Info -Text $item.Kind -Detail $item.Strategy }

    $listed = @()
    if (Test-Path -LiteralPath $hostlist -PathType Leaf) {
        $listed = @(ConvertFrom-ZidHostlist -Content (Get-Content -LiteralPath $hostlist -Raw -Encoding UTF8))
    }
    $missing = @($domains | Where-Object { $listed -notcontains $_ })
    if ($missing.Count) {
        Write-Line -Status Warn -Text 'domain uji belum ada di hostlist' -Detail ($missing -join ', '), 'winws cuma aktif buat domain di hostlist'
        Write-Line -Status Info -Text 'tambahin' -Detail ("Add-Content -LiteralPath '{0}' -Value '{1}'" -f $hostlist, ($missing -join "','"))
    }
    if ($saved -and $saved.UsesTs) {
        Write-Line -Status Warn -Text 'strategi butuh tcp timestamps' -Detail 'netsh interface tcp set global timestamps=enabled'
    }
    Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'nyalain bypass' -Command '.\zid.ps1 on' -Mode $mode)
}

# ---------------------------------------------------------------------------- status (Fase 6)
#
# USULAN Fase 6 (nunggu Faris):
#   S1. `status` nguji SEMUA domain di hostlist, 3 percobaan per domain pakai -AllAttempts, terus
#       nampilin x/3. Pakai 3, bukan 10: status itu buat ngecek cepet, bukan buat mutusin strategi.
#       Berhenti duluan di DNS_BLOCKED/TIMEOUT (perilaku Test-ZidSite yang udah ada).
#   S2. Profil yang dipakai service dibaca dari Description service (keputusan 7 Fase 5), terus
#       dibandingin sama key jaringan sekarang. Beda -> peringatan + saran `on`.
#   S3. Langkah berikutnya diturunin dari hasil uji (ConvertTo-ZidStatusAdvice), satu saran per status:
#       DNS_BLOCKED -> dns on; DPI_RESET/HTTP_REDIRECT + service mati -> on; + service jalan -> probe;
#       IP_BLOCKED? -> bilang zid nggak bisa (butuh VPN/proxy); TIMEOUT -> cek koneksi / dns status.
#   S4. Ketemu 2026-12-02: log harian yang pertama kali dibikin perintah admin cuma bisa DIBACA user biasa
#       (BUILTIN\Users: ReadAndExecute), jadi `status` non-admin nampilin '! log nggak bisa ditulis' tiap
#       hari itu. Usul: buat perintah read-only (status, dns status, doctor), gagal nulis log = diem aja,
#       nggak ada peringatan. Alternatif: perintah admin ngasih Users hak Modify di folder logs\.

function ConvertFrom-ZidServiceDescription {
    <#
    .SYNOPSIS
    Description service -> NetworkName, NetworkKey, Source. Bukan punya zid / format lain -> $null. Murni.
    .NOTES
    Format dari Enable-ZidBypass: 'zapret-id: winws pakai profil jaringan <nama> (<key>), <source>'.
    Nama jaringan bisa ada spasi dan kurung, jadi key = kurung TERAKHIR sebelum koma.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Description
    )
    # .* rakus, jadi ' (key), ' yang kena itu yang TERAKHIR.
    $match = [regex]::Match($Description, '^zapret-id: winws pakai profil jaringan (.*) \(([^()]+)\), (.+)$')
    if (-not $match.Success) { return $null }
    [pscustomobject]@{
        NetworkName = $match.Groups[1].Value
        NetworkKey  = $match.Groups[2].Value
        Source      = $match.Groups[3].Value
    }
}

function ConvertTo-ZidStatusAdvice {
    <#
    .SYNOPSIS
    Saran langkah berikutnya dari state service + hasil uji situs (usulan S3). Murni.
    .OUTPUTS
    [pscustomobject[]] Label, Command (Command boleh kosong, misal buat IP_BLOCKED?)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Service,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Site,
        # Key profil yang dipakai service ('' kalau service nggak ada / description bukan format zid).
        [AllowEmptyString()][string]$ServiceKey = '',
        [Parameter(Mandatory)][string]$NetworkKey,
        # Service dikunci ke jaringan profilnya pakai --nlm-filter (keputusan 9 Service.ps1): di jaringan
        # lain dia diem sendiri, jadi bukan masalah kecuali jaringan ini juga butuh bypass.
        [bool]$Locked
    )
    function Get-Advice([string]$Label, [string]$Command = '') {
        [pscustomobject]@{ Label = $Label; Command = $Command }
    }
    $status = @($Site | ForEach-Object { [string]$_.Status })
    # DNS dulu, baru DPI: winws nggak bisa benerin jawaban DNS yang dibajak.
    if ($status -contains 'DNS_BLOCKED') {
        Get-Advice -Label 'dns masih diblok, nyalain doh' -Command '.\zid.ps1 dns on'
        return
    }
    $running = [bool]$Service.Exists -and [string]$Service.State -eq 'Running'
    $otherNetwork = $running -and $ServiceKey -and $ServiceKey -ne $NetworkKey
    $dpi = $status -contains 'DPI_RESET' -or $status -contains 'HTTP_REDIRECT'
    if ($otherNetwork -and $Locked) {
        if ($dpi) { Get-Advice -Label 'diblok dpi, profil service pindah ke jaringan ini' -Command '.\zid.ps1 on' }
    }
    elseif ($otherNetwork) {
        Get-Advice -Label 'service pakai profil jaringan lain, pasang ulang buat jaringan ini' -Command '.\zid.ps1 on'
    }
    elseif ($dpi) {
        if (-not $running) { Get-Advice -Label 'diblok dpi, nyalain bypass' -Command '.\zid.ps1 on' }
        else { Get-Advice -Label 'bypass jalan tapi masih diblok, cari strategi ulang' -Command '.\zid.ps1 probe' }
    }
    if ($status -contains 'IP_BLOCKED?') {
        Get-Advice -Label 'ip-nya kemungkinan diblok langsung, zid nggak bisa nembus ini (butuh vpn/proxy)'
    }
    if ($status -contains 'TIMEOUT') {
        Get-Advice -Label 'timeout, cek koneksi dan doh' -Command '.\zid.ps1 dns status'
    }
}

function Get-ZidStatus {
    <#
    .SYNOPSIS
    Perintah `zid status`: service jalan?, jaringan apa, Test-ZidSite tiap domain hostlist. Read-only.
    .NOTES
    Urutan: service (profil dari Description, S2) -> jaringan + profil -> dns -> uji tiap domain hostlist
    (S1, ditampilin satu per satu biar keliatan jalan) -> saran (S3). Log: satu baris ringkasan.
    #>
    [CmdletBinding()]
    param()
    $mode = Get-ZidUiMode
    function Write-Line([string]$Status, [string]$Text, [string[]]$Detail = @()) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status $Status -Text $Text -Detail @($Detail | Where-Object { $_ }) -Mode $mode)
    }
    function Write-Section([string]$Title, [Nullable[int]]$Count) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidSection -Title $Title -Count $Count -Mode $mode)
    }

    # 1. Service.
    $service = Get-ZidServiceState
    $used = ConvertFrom-ZidServiceDescription -Description ([string]$service.Description)
    $running = [bool]$service.Exists -and [string]$service.State -eq 'Running'
    # Service dikunci ke satu jaringan pakai --nlm-filter (Fase 7). Service versi lama -> ''.
    $lockedTo = ConvertFrom-ZidNlmFilter -PathName ([string]$service.PathName)
    Write-Section -Title 'service'
    if (-not $service.Exists) {
        Write-Line -Status Info -Text 'service belum dipasang' -Detail 'bypass mati'
    }
    else {
        $startup = @{ Auto = 'startup otomatis'; Manual = 'startup manual'; Disabled = 'startup dimatiin' }[[string]$service.StartMode]
        $detail = @($startup)
        if ($used) { $detail += "profil $($used.NetworkName)", $used.Source }
        if ($lockedTo) { $detail += "aktif cuma di $lockedTo" }
        if ($running) { Write-Line -Status Ok -Text 'service jalan' -Detail $detail }
        else { Write-Line -Status Info -Text "service $(([string]$service.State).ToLowerInvariant())" -Detail $detail }
    }

    # 2. Jaringan + 3. DNS.
    Write-ZidUi -Mode $mode -Segment @()
    Write-Section -Title 'jaringan'
    $network = Get-ZidNetworkKey
    $networkProfile = Get-ZidNetworkProfile -NetworkKey $network.Key
    $profileText = if ($networkProfile) { "profil $($networkProfile.source)" } else { 'belum ada profil' }
    Write-Line -Status Info -Text $network.Name -Detail "key $($network.Key)", $profileText
    $serviceKey = if ($used) { $used.NetworkKey } else { '' }
    if ($running -and $serviceKey -and $serviceKey -ne $network.Key) {
        if ($lockedTo) { Write-Line -Status Info -Text 'service diem di jaringan ini' -Detail "aktif cuma di $lockedTo" }
        else { Write-Line -Status Warn -Text 'service pakai profil jaringan lain' -Detail $used.NetworkName }
    }
    $dns = Get-ZidDnsSummary
    if ($dns) { Write-Line -Status $dns.Status -Text $dns.Text -Detail @($dns.Detail) }

    # 4. Situs.
    $hostlist = Get-ZidHostlistPath
    $domains = @()
    if (Test-Path -LiteralPath $hostlist -PathType Leaf) {
        $listed = @(ConvertFrom-ZidHostlist -Content (Get-Content -LiteralPath $hostlist -Raw -Encoding UTF8))
        if ($listed.Count) { $domains = @(ConvertTo-ZidDomainList -Domain $listed) }
    }
    Write-ZidUi -Mode $mode -Segment @()
    if (-not $domains.Count) {
        Write-Section -Title 'situs'
        Write-Line -Status Warn -Text 'hostlist kosong' -Detail $hostlist, 'satu domain per baris'
        Write-Line -Status Info -Text 'tambahin' -Detail ("Add-Content -LiteralPath '{0}' -Value 'situs.example'" -f $hostlist)
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'habis diisi' -Command '.\zid.ps1 status' -Mode $mode)
        return
    }
    Write-Section -Title 'situs' -Count $domains.Count
    $sites = foreach ($domain in $domains) {
        $site = Test-ZidSite -Domain $domain -Attempts $script:ZidStatusAttempts -AllAttempts
        $status = if ($site.Status -eq 'OK') { 'Ok' } else { 'Fail' }
        Write-Line -Status $status -Text $site.Domain -Detail $site.Status, ('{0}/{1} ok' -f $site.Ok, $site.Attempts), $site.Detail
        $site
    }
    $sites = @($sites)
    Write-ZidLog -Command 'status' -Message (ConvertTo-ZidSiteSummary -Site $sites)

    # 5. Saran.
    $advice = @(ConvertTo-ZidStatusAdvice -Service $service -Site $sites -ServiceKey $serviceKey -NetworkKey $network.Key -Locked ([bool]$lockedTo))
    Write-ZidUi -Mode $mode -Segment @()
    if (-not $advice.Count) {
        Write-Line -Status Ok -Text 'semua domain kebuka'
        return
    }
    foreach ($item in $advice) {
        if ($item.Command) { Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label $item.Label -Command $item.Command -Mode $mode) }
        else { Write-Line -Status Warn -Text $item.Label }
    }
}
