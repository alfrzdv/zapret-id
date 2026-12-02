# Dns.ps1 -- DoH sistem Windows 11: probe kandidat, backup, apply, verifikasi, rollback. Fase 2.
#
# Struktur:
#   Lapisan MURNI (dites tanpa admin): provider, argumen probe, path registry, plan apply/restore,
#     konversi nilai registry, laporan status. Semua perubahan sistem dirumusin jadi "plan" =
#     daftar aksi { Kind, Target, Description, ... } dulu.
#   Lapisan SISTEM: baca state, eksekusi aksi (Invoke-ZidDnsAction, tiap aksi lewat ShouldProcess
#     jadi -WhatIf nampilin persis apa yang diubah), verifikasi, perintah dns on/off/status.
#
# Fakta 2026-12-01 (laptop Faris): curl.exe System32 8.22 (Schannel) dukung --doh-url, dan
# --resolve kepake request DoH (pin ke IP palsu -> timeout resolve). Jadi probe di-pin ke IP
# resolver biar nggak lewat DNS ISP yang dibajak. curl.exe di PATH bisa beda (msys64), jadi
# selalu pakai path System32.

Set-StrictMode -Version Latest

$script:ZidDohRegistryBase = 'SYSTEM\CurrentControlSet\Services\Dnscache\InterfaceSpecificParameters'
$script:ZidCurl = Join-Path -Path $env:SystemRoot -ChildPath 'System32\curl.exe'

# ---------------------------------------------------------------------------- murni

function ConvertTo-ZidCanonicalIp {
    <#
    .SYNOPSIS
    Bentuk kanonik alamat IP (IPv6 dikompres, huruf kecil). Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Address
    )
    [ipaddress]::Parse($Address).ToString()
}

function Get-ZidDohProvider {
    <#
    .SYNOPSIS
    Kandidat DoH dari config/doh-providers.json, default duluan. -Id milih satu.
    #>
    [CmdletBinding()]
    param(
        [string]$Id,
        [string]$Path = (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'config\doh-providers.json')
    )
    $config = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
    $all = @($config.providers)
    $ordered = @($all | Where-Object { $_.id -eq $config.default }) + @($all | Where-Object { $_.id -ne $config.default })
    if (-not $Id) { return $ordered }
    $match = @($ordered | Where-Object { $_.id -eq $Id })
    if ($match.Count -eq 0) {
        throw "provider doh nggak dikenal: $Id (pilihan: $(@($ordered | ForEach-Object { $_.id }) -join ', '))"
    }
    $match[0]
}

function ConvertTo-ZidDohProbeArgument {
    <#
    .SYNOPSIS
    Argumen curl.exe buat probe satu resolver DoH. Hostname template di-pin ke IP resolver. Murni.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][string]$Template,
        [Parameter(Mandatory)][string]$Address,
        [string]$Url = 'https://example.com',
        [int]$TimeoutSec = 5
    )
    $hostName = ([uri]$Template).Host
    $ip = [ipaddress]::Parse($Address)
    $pin = if ($ip.AddressFamily -eq 'InterNetworkV6') { '[{0}]' -f $ip.ToString() } else { $ip.ToString() }
    [string[]]@('-sS', '--max-time', [string]$TimeoutSec, '--doh-url', $Template,
        '--resolve', ('{0}:443:{1}' -f $hostName, $pin), '-o', 'NUL', '-w', '%{http_code}', $Url)
}

function Get-ZidDohSettingsPath {
    <#
    .SYNOPSIS
    Path registry (relatif HKLM) DohInterfaceSettings satu adapter. Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$InterfaceGuid
    )
    '{0}\{1}\DohInterfaceSettings' -f $script:ZidDohRegistryBase, $InterfaceGuid
}

function Get-ZidDohFlagPath {
    <#
    .SYNOPSIS
    Path registry DohFlags satu alamat: ...\Doh\<ipv4> atau ...\Doh6\<ipv6 kanonik>. Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$InterfaceGuid,
        [Parameter(Mandatory)][string]$Address
    )
    $ip = [ipaddress]::Parse($Address)
    $family = if ($ip.AddressFamily -eq 'InterNetworkV6') { 'Doh6' } else { 'Doh' }
    '{0}\{1}\{2}' -f (Get-ZidDohSettingsPath -InterfaceGuid $InterfaceGuid), $family, $ip.ToString()
}

function Resolve-ZidDohTemplate {
    <#
    .SYNOPSIS
    Peta alamat -> template DoH. Non-bawaan dari config, bawaan dari tabel DoH Windows. Murni.
    .NOTES
    IPv4 bawaan yang nggak ada di tabel = error. IPv6 bawaan yang nggak ada = dilewatin.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Provider,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$DohTable,
        [Parameter(Mandatory)][bool]$IncludeIPv6
    )
    $map = [ordered]@{}
    $v6 = $Provider.PSObject.Properties['ipv6']
    $families = @(@{ Addresses = @($Provider.ipv4); Required = $true })
    if ($IncludeIPv6 -and $v6) { $families += @{ Addresses = @($v6.Value); Required = $false } }

    foreach ($family in $families) {
        foreach ($raw in $family.Addresses) {
            $address = ConvertTo-ZidCanonicalIp -Address $raw
            if (-not $Provider.builtin) {
                $map[$address] = [string]$Provider.template
                continue
            }
            $entry = @($DohTable | Where-Object { (ConvertTo-ZidCanonicalIp -Address $_.ServerAddress) -eq $address }) | Select-Object -First 1
            if ($entry) {
                $map[$address] = [string]$entry.DohTemplate
            }
            elseif ($family.Required) {
                throw "template bawaan $address ($($Provider.id)) nggak ada di tabel doh windows"
            }
        }
    }
    $map
}

function ConvertTo-ZidDnsApplyPlan {
    <#
    .SYNOPSIS
    Plan aktifin DoH: daftarin server DoH, arahin adapter, tulis DohFlags, flush. Murni.
    .NOTES
    Set-DnsClientDohServerAddress mereset AutoUpgrade & AllowFallbackToUdp kalau nggak dikirim,
    jadi aksi Add/Set SELALU bawa ketiganya.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Adapter,
        [Parameter(Mandatory)][object]$Provider,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Template,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$DohTable
    )
    $alias = $Adapter.InterfaceAlias
    $addresses = @($Template.Keys)

    foreach ($address in $addresses) {
        $existing = @($DohTable | Where-Object { (ConvertTo-ZidCanonicalIp -Address $_.ServerAddress) -eq $address }).Count -gt 0
        $kind = if ($existing) { 'SetDohServer' } else { 'AddDohServer' }
        $verb = if ($existing) { 'ubah' } else { 'daftarin' }
        [pscustomobject]@{
            Kind = $kind; Target = "doh server $address"
            Description = "$verb doh server $address -> $($Template[$address]) (fallback udp mati, autoupgrade nyala)"
            Address = $address; Template = $Template[$address]; AllowFallbackToUdp = $false; AutoUpgrade = $true
        }
    }

    [pscustomobject]@{
        Kind = 'SetAdapterDns'; Target = "adapter $alias"
        Description = "arahin dns ke $($addresses -join ', ')"
        InterfaceIndex = $Adapter.InterfaceIndex; InterfaceGuid = $Adapter.InterfaceGuid; Addresses = $addresses
    }

    $settings = Get-ZidDohSettingsPath -InterfaceGuid $Adapter.InterfaceGuid
    [pscustomobject]@{
        Kind = 'RemoveRegistryTree'; Target = "HKLM\$settings"
        Description = "reset DohFlags adapter $alias"; Path = $settings
    }

    foreach ($address in $addresses) {
        $path = Get-ZidDohFlagPath -InterfaceGuid $Adapter.InterfaceGuid -Address $address
        $values = [ordered]@{}
        if ($Provider.builtin) {
            $values.DohFlags = [pscustomobject]@{ Kind = 'QWord'; Value = [long]1 }
            $note = 'DohFlags=1 (template otomatis)'
        }
        else {
            $values.DohFlags = [pscustomobject]@{ Kind = 'QWord'; Value = [long]2 }
            $values.DohTemplate = [pscustomobject]@{ Kind = 'String'; Value = [string]$Template[$address] }
            $note = 'DohFlags=2 + DohTemplate (manual)'
        }
        [pscustomobject]@{
            Kind = 'WriteRegistryKey'; Target = "HKLM\$path"; Description = $note
            Path = $path; Values = [pscustomobject]$values
        }
    }

    [pscustomobject]@{ Kind = 'ClearCache'; Target = 'cache dns'; Description = 'flush cache dns' }
}

function Test-ZidDohEntryEqual {
    <#
    .SYNOPSIS
    Dua entri tabel DoH sama (template + flag)? Murni.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][object]$Left,
        [Parameter(Mandatory)][object]$Right
    )
    ([string]$Left.DohTemplate -eq [string]$Right.DohTemplate) -and
    ([bool]$Left.AllowFallbackToUdp -eq [bool]$Right.AllowFallbackToUdp) -and
    ([bool]$Left.AutoUpgrade -eq [bool]$Right.AutoUpgrade)
}

function Test-ZidProviderDns {
    <#
    .SYNOPSIS
    Semua alamat DNS ini IP provider DoH zid (ipv4/ipv6 di doh-providers.json)? Kosong -> $false. Murni.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowEmptyCollection()][string[]]$Address = @(),
        [Parameter(Mandatory)][object[]]$Provider
    )
    $list = @($Address | Where-Object { $_ })
    if (-not $list.Count) { return $false }
    $known = @($Provider | ForEach-Object {
            foreach ($family in 'ipv4', 'ipv6') {
                $property = $_.PSObject.Properties[$family]
                if ($property) { @($property.Value) | Where-Object { $_ } | ForEach-Object { ConvertTo-ZidCanonicalIp -Address $_ } }
            }
        })
    foreach ($item in $list) {
        if ($known -notcontains (ConvertTo-ZidCanonicalIp -Address $item)) { return $false }
    }
    $true
}

function ConvertTo-ZidDnsRestorePlan {
    <#
    .SYNOPSIS
    Plan balikin DNS ke isi backup: adapter, DohFlags, tabel DoH global, flush. Murni.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Backup,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$DohTable,
        # $false = masih ada jaringan lain yang pakai DoH zid: DohFlags (per adapter) dan tabel DoH
        # (global) dibiarin, cuma DNS jaringan yang lagi nyambung yang dibalikin.
        [bool]$IncludeGlobal = $true
    )
    $adapters = @($Backup.adapters)
    foreach ($adapter in $adapters) {
        $alias = $adapter.InterfaceAlias
        # Reset dulu biar family yang tadinya DHCP balik DHCP, baru set family yang static.
        [pscustomobject]@{
            Kind = 'ResetAdapterDns'; Target = "adapter $alias"; Description = 'balikin dns adapter ke dhcp'
            InterfaceIndex = $adapter.InterfaceIndex; InterfaceGuid = $adapter.InterfaceGuid
        }
        $static = @()
        if ($adapter.IPv4Static) { $static += @($adapter.IPv4) }
        if ($adapter.IPv6Static) { $static += @($adapter.IPv6) }
        $static = @($static | Where-Object { $_ })
        if ($static.Count) {
            [pscustomobject]@{
                Kind = 'SetAdapterDns'; Target = "adapter $alias"; Description = "set dns static lama $($static -join ', ')"
                InterfaceIndex = $adapter.InterfaceIndex; InterfaceGuid = $adapter.InterfaceGuid; Addresses = $static
            }
        }
    }

    if (-not $IncludeGlobal) {
        [pscustomobject]@{ Kind = 'ClearCache'; Target = 'cache dns'; Description = 'flush cache dns' }
        return
    }

    # Snapshot DohFlags asli: sekali per adapter di level backup (dohFlags). Backup lama nyimpen
    # per entri adapter, jadi itu dipakai sebagai cadangan (entri pertama per GUID).
    $snapshots = [ordered]@{}
    $top = $Backup.PSObject.Properties['dohFlags']
    if ($top) {
        foreach ($item in @($top.Value)) { if ($item -and -not $snapshots.Contains([string]$item.InterfaceGuid)) { $snapshots[[string]$item.InterfaceGuid] = @($item.Entries) } }
    }
    foreach ($adapter in $adapters) {
        $guid = [string]$adapter.InterfaceGuid
        if ($snapshots.Contains($guid)) { continue }
        $legacy = $adapter.PSObject.Properties['DohFlags']
        $snapshots[$guid] = if ($legacy) { @($legacy.Value) } else { @() }
    }
    foreach ($guid in @($snapshots.Keys)) {
        $settings = Get-ZidDohSettingsPath -InterfaceGuid $guid
        [pscustomobject]@{
            Kind = 'RemoveRegistryTree'; Target = "HKLM\$settings"
            Description = "hapus DohFlags adapter $guid"; Path = $settings
        }
        foreach ($entry in @($snapshots[$guid] | Where-Object { $_ })) {
            [pscustomobject]@{
                Kind = 'WriteRegistryKey'; Target = "HKLM\$($entry.Path)"; Description = 'balikin DohFlags asli'
                Path = $entry.Path; Values = $entry.Values
            }
        }
    }

    $original = @($Backup.dohServers)
    foreach ($entry in $DohTable) {
        $address = ConvertTo-ZidCanonicalIp -Address $entry.ServerAddress
        $known = @($original | Where-Object { (ConvertTo-ZidCanonicalIp -Address $_.ServerAddress) -eq $address })
        if ($known.Count -eq 0) {
            [pscustomobject]@{
                Kind = 'RemoveDohServer'; Target = "doh server $address"
                Description = "hapus doh server $address (ditambah zid)"; Address = $address
            }
        }
    }
    foreach ($entry in $original) {
        $address = ConvertTo-ZidCanonicalIp -Address $entry.ServerAddress
        $now = @($DohTable | Where-Object { (ConvertTo-ZidCanonicalIp -Address $_.ServerAddress) -eq $address }) | Select-Object -First 1
        $restore = [ordered]@{
            Target = "doh server $address"; Address = $address; Template = [string]$entry.DohTemplate
            AllowFallbackToUdp = [bool]$entry.AllowFallbackToUdp; AutoUpgrade = [bool]$entry.AutoUpgrade
        }
        if (-not $now) {
            $restore.Kind = 'AddDohServer'
            $restore.Description = "daftarin lagi doh server $address"
            [pscustomobject]$restore
        }
        elseif (-not (Test-ZidDohEntryEqual -Left $now -Right $entry)) {
            $restore.Kind = 'SetDohServer'
            $restore.Description = "balikin setelan doh server $address"
            [pscustomobject]$restore
        }
    }

    [pscustomobject]@{ Kind = 'ClearCache'; Target = 'cache dns'; Description = 'flush cache dns' }
}

function Split-ZidDnsBackup {
    <#
    .SYNOPSIS
    Pisahin entri backup: jaringan yang lagi nyambung (Current) vs jaringan lain (Remaining). Murni.
    .NOTES
    Windows 11 nyimpen DNS Wi-Fi per jaringan (ketemu 2026-12-01). Entri tanpa NetworkHint
    (backup lama, atau adapter kabel yang nggak punya hint) dianggap jaringan sekarang.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Backup,
        # InterfaceGuid -> DhcpNetworkHint jaringan yang lagi nyambung di adapter itu.
        [Parameter(Mandatory)][System.Collections.IDictionary]$CurrentNetwork
    )
    $current = New-Object -TypeName 'System.Collections.Generic.List[object]'
    $remaining = New-Object -TypeName 'System.Collections.Generic.List[object]'
    foreach ($entry in @($Backup.adapters)) {
        $property = $entry.PSObject.Properties['NetworkHint']
        $hint = if ($property) { [string]$property.Value } else { '' }
        $now = if ($CurrentNetwork.Contains([string]$entry.InterfaceGuid)) { [string]$CurrentNetwork[[string]$entry.InterfaceGuid] } else { '' }
        if (-not $hint -or $hint -eq $now) { $current.Add($entry) } else { $remaining.Add($entry) }
    }
    [pscustomobject]@{ Current = $current.ToArray(); Remaining = $remaining.ToArray() }
}

function ConvertTo-ZidRegistryValue {
    <#
    .SYNOPSIS
    Nilai registry dari backup JSON -> tipe .NET yang bener buat RegistryKey.SetValue. Murni.
    #>
    [CmdletBinding()]
    [OutputType([string], [long], [int], [string[]], [byte[]])]
    param(
        [Parameter(Mandatory)][string]$Kind,
        [Parameter(Mandatory)][AllowNull()][object]$Value
    )
    switch ($Kind) {
        'String' { return [string]$Value }
        'ExpandString' { return [string]$Value }
        'QWord' { return [long]$Value }
        'DWord' {
            $number = [long]$Value
            if ($number -gt [int]::MaxValue) { $number -= 4294967296 }
            return [int]$number
        }
        'MultiString' { return [string[]]@($Value) }
        'Binary' { return [Convert]::FromBase64String([string]$Value) }
        default { throw "tipe registry nggak didukung: $Kind" }
    }
}

function Get-ZidDnsStatusReport {
    <#
    .SYNOPSIS
    Susun laporan `dns status` dari state yang udah dibaca. Murni.
    .PARAMETER DohTable
    $null kalau tabel DoH nggak kebaca (misal butuh admin).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Adapter,
        [AllowNull()][object[]]$DohTable,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$DohFlag,
        [Parameter(Mandatory)][object[]]$Provider,
        [AllowNull()][object]$Backup,
        [Parameter(Mandatory)][object]$Resolve
    )
    function ConvertTo-StatusItem {
        param([string]$Section, [string]$Status, [string]$Text, [string[]]$Detail = @(), [string]$Next)
        [pscustomobject]@{ Section = $Section; Status = $Status; Text = $Text; Detail = $Detail; Next = $Next }
    }
    $s = 'dns'
    $adapterDetail = @()
    $networkProperty = $Adapter.PSObject.Properties['NetworkName']
    if ($networkProperty -and $networkProperty.Value) { $adapterDetail += "jaringan $($networkProperty.Value)" }
    $adapterDetail += ([string]$Adapter.Description).ToLowerInvariant()
    ConvertTo-StatusItem -Section $s -Status Info -Text "adapter $($Adapter.InterfaceAlias)" -Detail $adapterDetail

    $current = @($Adapter.IPv4 | Where-Object { $_ } | ForEach-Object { ConvertTo-ZidCanonicalIp -Address $_ })
    $match = $null
    foreach ($candidate in $Provider) {
        $mine = @($candidate.ipv4 | ForEach-Object { ConvertTo-ZidCanonicalIp -Address $_ })
        if (@($current | Where-Object { $mine -contains $_ }).Count) { $match = $candidate; break }
    }

    if (-not $match) {
        if ($current.Count -eq 0) {
            ConvertTo-StatusItem -Section $s -Status Warn -Text 'nggak ada dns server ipv4' -Next '.\zid.ps1 dns on'
        }
        else {
            $source = if ($Adapter.IPv4Static) { 'static' } else { 'dari dhcp' }
            ConvertTo-StatusItem -Section $s -Status Info -Text 'doh mati' -Detail "dns $($current -join ', ')", $source -Next '.\zid.ps1 dns on'
        }
    }
    else {
        $mine = @($match.ipv4 | ForEach-Object { ConvertTo-ZidCanonicalIp -Address $_ })
        $used = @($current | Where-Object { $mine -contains $_ })
        $flagged = @($used | Where-Object {
                $address = $_
                $entry = @($DohFlag | Where-Object { $_.Family -eq 'Doh' -and (ConvertTo-ZidCanonicalIp -Address $_.Address) -eq $address }) | Select-Object -First 1
                $entry -and $entry.Values.PSObject.Properties['DohFlags'] -and @(1, 2) -contains [int]$entry.Values.DohFlags.Value
            })
        $flagsOk = $flagged.Count -eq $used.Count

        if (-not $flagsOk) {
            ConvertTo-StatusItem -Section $s -Status Warn -Text 'doh belum aktif penuh' -Detail $match.id, 'DohFlags adapter belum di-set' -Next '.\zid.ps1 dns on'
        }
        elseif ($null -eq $DohTable) {
            ConvertTo-StatusItem -Section $s -Status Ok -Text 'doh aktif' -Detail $match.id, ($used -join ', ')
            ConvertTo-StatusItem -Section $s -Status Info -Text 'tabel doh nggak kebaca' -Detail 'fallback udp nggak dicek', 'jalanin dari powershell admin buat detail'
        }
        else {
            $entries = @($DohTable | Where-Object { $used -contains (ConvertTo-ZidCanonicalIp -Address $_.ServerAddress) })
            if ($entries.Count -lt $used.Count) {
                ConvertTo-StatusItem -Section $s -Status Warn -Text 'doh belum aktif penuh' -Detail $match.id, 'server belum terdaftar di tabel doh' -Next '.\zid.ps1 dns on'
            }
            elseif (@($entries | Where-Object { $_.AllowFallbackToUdp }).Count) {
                ConvertTo-StatusItem -Section $s -Status Warn -Text 'fallback udp nyala' -Detail $match.id, 'doh nggak strict, bisa bocor ke dns biasa' -Next '.\zid.ps1 dns on'
            }
            else {
                ConvertTo-StatusItem -Section $s -Status Ok -Text 'doh aktif' -Detail $match.id, ($used -join ', '), 'fallback udp mati'
            }
        }
    }

    if ($Backup) {
        $created = [string]$Backup.createdAt
        $networks = @($Backup.adapters | Where-Object { $_ } | ForEach-Object {
                if ($_.PSObject.Properties['NetworkName'] -and $_.NetworkName) { $_.NetworkName } else { $_.InterfaceAlias }
            })
        $detail = @("dibikin $created")
        if ($networks.Count) { $detail += "jaringan: $($networks -join ', ')" }
        $detail += 'balikin pakai dns off'
        ConvertTo-StatusItem -Section $s -Status Info -Text 'backup dns ada' -Detail $detail
    }

    if ($Resolve.Ok) {
        ConvertTo-StatusItem -Section 'uji' -Status Ok -Text "resolve $($Resolve.Name)" -Detail $Resolve.Address, "$($Resolve.Ms) ms"
    }
    else {
        ConvertTo-StatusItem -Section 'uji' -Status Fail -Text "resolve $($Resolve.Name) gagal" -Detail $Resolve.Error
    }
}

function ConvertTo-ZidDnsSnapshotText {
    <#
    .SYNOPSIS
    Isi file snapshot DNS buat pemulihan manual (kalau zid sendiri rusak). Murni.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][string]$InterfaceAlias,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$DohTable,
        # Output netsh asli ada baris kosongnya (bug 2026-12-01), jadi string kosong wajib diterima.
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$NetshIPv4,
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$NetshIPv6
    )
    $lines = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $lines.Add("# snapshot dns zapret-id $((Get-Date).ToString('o')) - adapter $InterfaceAlias")
    $lines.Add('#')
    $lines.Add('# cara balikin, urut dari yang paling gampang:')
    $lines.Add('#   1. powershell admin: .\zid.ps1 dns off')
    $lines.Add('#   2. kalau zid rusak, powershell admin:')
    $lines.Add("#        netsh interface ip set dnsservers name=""$InterfaceAlias"" source=dhcp")
    $lines.Add("#        netsh interface ipv6 set dnsservers name=""$InterfaceAlias"" source=dhcp")
    $lines.Add('#      (kalau dns aslinya static, isi lagi pakai server di bawah)')
    $lines.Add('#   3. doh server yang ditambah zid (nggak ada di tabel bawah): Remove-DnsClientDohServerAddress -ServerAddress <ip>')
    $lines.Add('')
    $lines.Add('# netsh interface ip show dnsservers')
    foreach ($line in $NetshIPv4) { $lines.Add($line) }
    $lines.Add('')
    $lines.Add('# netsh interface ipv6 show dnsservers')
    foreach ($line in $NetshIPv6) { $lines.Add($line) }
    $lines.Add('')
    $lines.Add('# tabel doh windows (alamat template fallback-udp autoupgrade)')
    foreach ($entry in $DohTable) {
        $lines.Add(('{0} {1} {2} {3}' -f $entry.ServerAddress, $entry.DohTemplate, $entry.AllowFallbackToUdp, $entry.AutoUpgrade))
    }
    [string[]]$lines.ToArray()
}

function Get-ZidBrowserDohHint {
    <#
    .SYNOPSIS
    Instruksi Secure DNS browser (Windows 10 / semua resolver gagal). Murni.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][string]$Template
    )
    [string[]]@(
        "edge: edge://settings/privacy > security > use secure dns > choose a service provider: $Template"
        "chrome: chrome://settings/security > use secure dns > custom: $Template"
        "firefox: settings > privacy & security > dns over https > max protection > custom: $Template"
    )
}

# ---------------------------------------------------------------------------- sistem: baca

function Get-ZidDohServerTable {
    <#
    .SYNOPSIS
    Tabel server DoH global Windows (Get-DnsClientDohServerAddress) sebagai objek polos.
    #>
    [CmdletBinding()]
    param()
    Get-DnsClientDohServerAddress -ErrorAction Stop | ForEach-Object {
        [pscustomobject]@{
            ServerAddress      = [string]$_.ServerAddress
            DohTemplate        = [string]$_.DohTemplate
            AllowFallbackToUdp = [bool]$_.AllowFallbackToUdp
            AutoUpgrade        = [bool]$_.AutoUpgrade
        }
    }
}

function Get-ZidDohFlagSnapshot {
    <#
    .SYNOPSIS
    Isi DohInterfaceSettings satu adapter: { Family, Address, Path, Values{nama={Kind,Value}} }. Read-only.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Guid')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Guid')][string]$InterfaceGuid,
        [Parameter(Mandatory, ParameterSetName = 'Path')][string]$SettingsPath,
        [Microsoft.Win32.RegistryKey]$Hive = [Microsoft.Win32.Registry]::LocalMachine
    )
    if ($PSCmdlet.ParameterSetName -eq 'Guid') { $SettingsPath = Get-ZidDohSettingsPath -InterfaceGuid $InterfaceGuid }
    $root = $Hive.OpenSubKey($SettingsPath)
    if (-not $root) { return }
    try {
        foreach ($family in $root.GetSubKeyNames()) {
            $familyKey = $root.OpenSubKey($family)
            try {
                foreach ($address in $familyKey.GetSubKeyNames()) {
                    $key = $familyKey.OpenSubKey($address)
                    try {
                        $values = [ordered]@{}
                        foreach ($name in $key.GetValueNames()) {
                            if (-not $name) { continue }
                            $kind = [string]$key.GetValueKind($name)
                            $raw = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                            $value = if ($kind -eq 'Binary') { [Convert]::ToBase64String([byte[]]$raw) } else { $raw }
                            $values[$name] = [pscustomobject]@{ Kind = $kind; Value = $value }
                        }
                        [pscustomobject]@{
                            Family = $family; Address = $address
                            Path = '{0}\{1}\{2}' -f $SettingsPath, $family, $address
                            Values = [pscustomobject]$values
                        }
                    }
                    finally { $key.Dispose() }
                }
            }
            finally { $familyKey.Dispose() }
        }
    }
    finally { $root.Dispose() }
}

function Get-ZidRegistryString {
    <#
    .SYNOPSIS
    Baca satu nilai string HKLM. Nggak ada -> ''. Read-only.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name
    )
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($Path)
    if (-not $key) { return '' }
    try { [string]$key.GetValue($Name, '') } finally { $key.Dispose() }
}

function Get-ZidAdapterDnsState {
    <#
    .SYNOPSIS
    State DNS adapter: server IPv4/IPv6, static atau DHCP, IPv6 aktif atau nggak. Read-only.
    .NOTES
    Static/DHCP dari registry Tcpip(6)\...\Interfaces\{GUID}\NameServer: kosong = DHCP
    (dicek 2026-12-01 di Wi-Fi DHCP laptop Faris; kasus static belum dites di mesin asli).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Adapter
    )
    $servers = @(Get-DnsClientServerAddress -InterfaceIndex $Adapter.InterfaceIndex -ErrorAction SilentlyContinue)
    $v4 = @($servers | Where-Object { $_.AddressFamily -eq 2 } | ForEach-Object { $_.ServerAddresses } | Where-Object { $_ })
    $v6 = @($servers | Where-Object { $_.AddressFamily -eq 23 } | ForEach-Object { $_.ServerAddresses } | Where-Object { $_ })
    $guid = $Adapter.InterfaceGuid
    $v4Static = [bool](Get-ZidRegistryString -Path "SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$guid" -Name 'NameServer').Trim()
    $v6Static = [bool](Get-ZidRegistryString -Path "SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters\Interfaces\$guid" -Name 'NameServer').Trim()
    $connection = Get-NetConnectionProfile -InterfaceIndex $Adapter.InterfaceIndex -ErrorAction SilentlyContinue | Select-Object -First 1
    $v6Active = $v6.Count -gt 0 -or ($connection -and @('LocalNetwork', 'Internet') -contains [string]$connection.IPv6Connectivity)
    [pscustomobject]@{
        InterfaceIndex = $Adapter.InterfaceIndex; InterfaceGuid = $guid; InterfaceAlias = $Adapter.InterfaceAlias
        Description = $Adapter.Description; IPv4 = $v4; IPv6 = $v6
        IPv4Static = $v4Static; IPv6Static = $v6Static; IPv6Active = [bool]$v6Active
        NetworkHint = Get-ZidNetworkHint -InterfaceGuid $guid
        NetworkName = $(if ($connection) { [string]$connection.Name } else { '' })
    }
}

function Get-ZidNetworkHint {
    <#
    .SYNOPSIS
    DhcpNetworkHint jaringan yang lagi nyambung di adapter ('' kalau nggak ada, misal kabel). Read-only.
    .NOTES
    Windows 11 nyimpen DNS Wi-Fi per jaringan di Tcpip\...\Interfaces\{GUID}\<hint>. Nilai di level
    interface = jaringan yang lagi aktif (dicek 2026-12-01: SSID "contoh" -> 36F6E647F686).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$InterfaceGuid
    )
    Get-ZidRegistryString -Path "SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$InterfaceGuid" -Name 'DhcpNetworkHint'
}

function Get-ZidDnsBackupDirectory {
    <#
    .SYNOPSIS
    Folder backup DNS: <data>\backup.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Join-Path -Path (Get-ZidDataRoot) -ChildPath 'backup'
}

function Get-ZidDnsBackup {
    <#
    .SYNOPSIS
    Backup DNS yang belum di-restore, atau $null.
    #>
    [CmdletBinding()]
    param()
    $file = Join-Path -Path (Get-ZidDnsBackupDirectory) -ChildPath 'dns-backup.json'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }
    Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
}

function Invoke-ZidCurl {
    <#
    .SYNOPSIS
    Jalanin curl.exe System32. Balikin ExitCode + Output. Dipisah biar bisa di-mock.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Argument
    )
    $ErrorActionPreference = 'Continue'
    $output = & $script:ZidCurl @Argument 2>&1
    [pscustomobject]@{
        ExitCode = $LASTEXITCODE
        Output   = ((@($output) | ForEach-Object { [string]$_ }) -join "`n").Trim()
    }
}

function Test-ZidDoh {
    <#
    .SYNOPSIS
    Probe satu resolver DoH lewat curl.exe --doh-url (di-pin ke IP-nya). Non-admin.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Template,
        [Parameter(Mandatory)][string]$Address,
        [int]$TimeoutSec = 5
    )
    $result = Invoke-ZidCurl -Argument (ConvertTo-ZidDohProbeArgument -Template $Template -Address $Address -TimeoutSec $TimeoutSec)
    $result.ExitCode -eq 0 -and $result.Output -match '^[23]\d\d$'
}

function Test-ZidDnsResolve {
    <#
    .SYNOPSIS
    Resolve satu nama lewat DNS client Windows (bukan hosts file). Nggak pernah throw.
    #>
    [CmdletBinding()]
    param(
        [string]$Name = 'example.com'
    )
    $watch = [Diagnostics.Stopwatch]::StartNew()
    try {
        $answer = @(Resolve-DnsName -Name $Name -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop |
                Where-Object { [string]$_.Type -eq 'A' })
        [pscustomobject]@{
            Ok = $answer.Count -gt 0; Name = $Name
            Address = $(if ($answer.Count) { [string]$answer[0].IPAddress } else { '' })
            Ms = $watch.ElapsedMilliseconds
            Error = $(if ($answer.Count) { '' } else { 'nggak ada record A' })
        }
    }
    catch {
        [pscustomobject]@{ Ok = $false; Name = $Name; Address = ''; Ms = $watch.ElapsedMilliseconds; Error = $_.Exception.Message }
    }
}

# ---------------------------------------------------------------------------- sistem: ubah

function Write-ZidRegistryKey {
    <#
    .SYNOPSIS
    Bikin key (kalau belum ada) + tulis nilai { nama = {Kind, Value} }. Pakai .NET biar key ber-titik-dua aman.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][object]$Values,
        [Microsoft.Win32.RegistryKey]$Hive = [Microsoft.Win32.Registry]::LocalMachine
    )
    if (-not $PSCmdlet.ShouldProcess("$($Hive.Name)\$Path", 'tulis registry')) { return }
    $key = $Hive.CreateSubKey($Path)
    try {
        foreach ($property in $Values.PSObject.Properties) {
            $kind = [Microsoft.Win32.RegistryValueKind]([string]$property.Value.Kind)
            $key.SetValue($property.Name, (ConvertTo-ZidRegistryValue -Kind ([string]$property.Value.Kind) -Value $property.Value.Value), $kind)
        }
    }
    finally { $key.Dispose() }
}

function Remove-ZidRegistryTree {
    <#
    .SYNOPSIS
    Hapus key + semua isinya. Key nggak ada = aman.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Microsoft.Win32.RegistryKey]$Hive = [Microsoft.Win32.Registry]::LocalMachine
    )
    if (-not $PSCmdlet.ShouldProcess("$($Hive.Name)\$Path", 'hapus registry')) { return }
    $Hive.DeleteSubKeyTree($Path, $false)
}

function Resolve-ZidInterfaceIndex {
    <#
    .SYNOPSIS
    ifIndex terkini dari InterfaceGuid (ifIndex bisa berubah sejak backup). Nggak ketemu -> fallback.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [string]$InterfaceGuid,
        [int]$Fallback
    )
    if ($InterfaceGuid) {
        $nic = Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | Where-Object { [string]$_.InterfaceGuid -eq $InterfaceGuid } | Select-Object -First 1
        if ($nic) { return [int]$nic.InterfaceIndex }
    }
    $Fallback
}

function Invoke-ZidDnsAction {
    <#
    .SYNOPSIS
    Eksekusi plan dari ConvertTo-ZidDnsApplyPlan / ConvertTo-ZidDnsRestorePlan. Tiap aksi lewat ShouldProcess.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Action,
        [string]$Command = 'dns'
    )
    foreach ($item in $Action) {
        if (-not $PSCmdlet.ShouldProcess($item.Target, $item.Description)) { continue }
        switch ($item.Kind) {
            'AddDohServer' {
                [void](Add-DnsClientDohServerAddress -ServerAddress $item.Address -DohTemplate $item.Template `
                        -AllowFallbackToUdp ([bool]$item.AllowFallbackToUdp) -AutoUpgrade ([bool]$item.AutoUpgrade) -ErrorAction Stop)
            }
            'SetDohServer' {
                [void](Set-DnsClientDohServerAddress -ServerAddress $item.Address -DohTemplate $item.Template `
                        -AllowFallbackToUdp ([bool]$item.AllowFallbackToUdp) -AutoUpgrade ([bool]$item.AutoUpgrade) -ErrorAction Stop)
            }
            'RemoveDohServer' {
                Remove-DnsClientDohServerAddress -ServerAddress $item.Address -Confirm:$false -ErrorAction Stop
            }
            'SetAdapterDns' {
                $index = Resolve-ZidInterfaceIndex -InterfaceGuid $item.InterfaceGuid -Fallback $item.InterfaceIndex
                Set-DnsClientServerAddress -InterfaceIndex $index -ServerAddresses @($item.Addresses) -ErrorAction Stop
            }
            'ResetAdapterDns' {
                $index = Resolve-ZidInterfaceIndex -InterfaceGuid $item.InterfaceGuid -Fallback $item.InterfaceIndex
                Set-DnsClientServerAddress -InterfaceIndex $index -ResetServerAddresses -ErrorAction Stop
            }
            'RemoveRegistryTree' { Remove-ZidRegistryTree -Path $item.Path -Confirm:$false }
            'WriteRegistryKey' { Write-ZidRegistryKey -Path $item.Path -Values $item.Values -Confirm:$false }
            'ClearCache' { Clear-DnsClientCache -ErrorAction Stop }
            default { throw "aksi dns nggak dikenal: $($item.Kind)" }
        }
        Write-ZidLog -Command $Command -Message ('{0} {1}: {2}' -f $item.Kind, $item.Target, $item.Description)
    }
}

function Export-ZidDnsDiagnostic {
    <#
    .SYNOPSIS
    Jaring pengaman manual buat backup: reg export DohInterfaceSettings + snapshot teks DNS
    (dns-snapshot-<guid>.txt) yang berisi state + perintah balikin manual.
    .NOTES
    `netsh dnsclient dump` (rencana awal CLAUDE.md 6) outputnya KOSONG di Windows 11 build 26300
    (dicek 2026-12-01), jadi diganti `netsh interface ip/ipv6 show dnsservers` + tabel DoH.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$InterfaceGuid,
        [Parameter(Mandatory)][string]$InterfaceAlias,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$DohTable
    )
    $ErrorActionPreference = 'Continue'
    $short = ($InterfaceGuid.Trim('{}') -split '-')[0].ToLowerInvariant()
    $reg = Join-Path -Path $Directory -ChildPath "doh-$short.reg"
    $source = 'HKLM\' + (Get-ZidDohSettingsPath -InterfaceGuid $InterfaceGuid)
    $output = & reg.exe export $source $reg /y 2>&1
    if ($LASTEXITCODE -ne 0) {
        Set-Content -LiteralPath "$reg.txt" -Encoding UTF8 -Value ("reg export $source gagal (key belum ada = normal kalau DoH belum pernah diset): " + ((@($output) | ForEach-Object { [string]$_ }) -join ' '))
    }
    $snapshot = Join-Path -Path $Directory -ChildPath "dns-snapshot-$short.txt"
    $text = ConvertTo-ZidDnsSnapshotText -InterfaceAlias $InterfaceAlias -DohTable $DohTable `
        -NetshIPv4 @(& netsh.exe interface ip show dnsservers name="$InterfaceAlias" 2>&1 | ForEach-Object { [string]$_ }) `
        -NetshIPv6 @(& netsh.exe interface ipv6 show dnsservers interface="$InterfaceAlias" 2>&1 | ForEach-Object { [string]$_ })
    Set-Content -LiteralPath $snapshot -Encoding UTF8 -Value $text
}

function Backup-ZidDnsState {
    <#
    .SYNOPSIS
    Simpen state DNS asli sebelum perubahan pertama. Backup yang belum di-restore NGGAK ditimpa;
    adapter baru di-append.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][object]$Adapter,
        [AllowNull()][object[]]$DohTable
    )
    function Get-Hint([object]$Item) {
        $property = $Item.PSObject.Properties['NetworkHint']
        if ($property) { [string]$property.Value } else { '' }
    }
    $hint = Get-Hint $Adapter
    $nameProperty = $Adapter.PSObject.Properties['NetworkName']
    $networkName = if ($nameProperty) { [string]$nameProperty.Value } else { '' }

    # DNS Wi-Fi itu per jaringan (ketemu 2026-12-01), jadi kuncinya (adapter, jaringan).
    $backup = Get-ZidDnsBackup
    if ($backup -and @($backup.adapters | Where-Object { $_.InterfaceGuid -eq $Adapter.InterfaceGuid -and (Get-Hint $_) -eq $hint }).Count) {
        return $backup
    }
    if ($null -eq $DohTable) { throw 'tabel doh nggak kebaca, backup nggak bisa lengkap (jalanin dari powershell admin)' }

    $directory = Get-ZidDnsBackupDirectory
    $file = Join-Path -Path $directory -ChildPath 'dns-backup.json'
    $label = if ($networkName) { "$($Adapter.InterfaceAlias) jaringan $networkName" } else { $Adapter.InterfaceAlias }
    if (-not $PSCmdlet.ShouldProcess($file, "backup state dns adapter $label")) { return $backup }

    # Kejadian di mesin asli 2026-12-01: pindah ke jaringan yang belum punya simpenan, Windows ikut
    # bawa NameServer static dari jaringan sebelumnya. Adapter ini masih punya backup jaringan lain
    # (DoH zid lagi aktif) + isi static-nya cuma IP provider zid -> itu setelan zid yang kebawa,
    # dicatat DHCP. Tanpa backup jaringan lain, static IP provider dianggap setelan user sendiri.
    $v4Static = [bool]$Adapter.IPv4Static
    $v6Static = [bool]$Adapter.IPv6Static
    $carried = @()
    if ($backup -and @($backup.adapters | Where-Object { $_.InterfaceGuid -eq $Adapter.InterfaceGuid }).Count) {
        $providers = @(Get-ZidDohProvider)
        if ($v4Static -and (Test-ZidProviderDns -Address @($Adapter.IPv4) -Provider $providers)) { $v4Static = $false; $carried += 'IPv4' }
        if ($v6Static -and (Test-ZidProviderDns -Address @($Adapter.IPv6) -Provider $providers)) { $v6Static = $false; $carried += 'IPv6' }
    }
    if ($carried.Count) {
        Write-ZidLog -Level Warn -Command 'dns' -Message "dns static $($carried -join '/') adapter $label kebawa dari jaringan lain (ip provider zid), dicatat dhcp"
    }

    $entry = [pscustomobject]@{
        InterfaceIndex = $Adapter.InterfaceIndex; InterfaceGuid = $Adapter.InterfaceGuid; InterfaceAlias = $Adapter.InterfaceAlias
        NetworkHint = $hint; NetworkName = $networkName
        IPv4 = @($Adapter.IPv4); IPv6 = @($Adapter.IPv6); IPv4Static = $v4Static; IPv6Static = $v6Static
        CarriedOver = $carried
    }
    if (-not $backup) {
        $backup = [pscustomobject]@{
            version = 2; createdAt = (Get-Date).ToString('o'); dohServers = @($DohTable); dohFlags = @(); adapters = @()
        }
    }
    if (-not $backup.PSObject.Properties['dohFlags']) {
        $backup | Add-Member -NotePropertyName 'dohFlags' -NotePropertyValue @()
    }
    # DohFlags itu per adapter (dipakai bareng semua jaringan): snapshot SEKALI, waktu adapter ini
    # pertama kali di-backup. Snapshot jaringan kedua udah berisi setelan zid sendiri.
    $known = @($backup.dohFlags | Where-Object { $_ -and $_.InterfaceGuid -eq $Adapter.InterfaceGuid }).Count +
    @($backup.adapters | Where-Object { $_.InterfaceGuid -eq $Adapter.InterfaceGuid -and $_.PSObject.Properties['DohFlags'] }).Count
    if ($known -eq 0) {
        $backup.dohFlags = @($backup.dohFlags | Where-Object { $_ }) + @([pscustomobject]@{
                InterfaceGuid = $Adapter.InterfaceGuid
                Entries       = @(Get-ZidDohFlagSnapshot -InterfaceGuid $Adapter.InterfaceGuid)
            })
    }
    $backup.adapters = @($backup.adapters) + @($entry)

    if (-not (Test-Path -LiteralPath $directory)) { [void](New-Item -ItemType Directory -Path $directory -Force) }
    $json = ConvertTo-Json -InputObject $backup -Depth 10
    [IO.File]::WriteAllText($file, $json, (New-Object -TypeName 'System.Text.UTF8Encoding' -ArgumentList $false))
    Write-ZidLog -Command 'dns' -Message "backup dns adapter $label -> $file"
    # Snapshot teks cuma jaring pengaman manual. Yang dipakai restore itu JSON di atas,
    # jadi gagal di sini nggak boleh ngebatalin dns on.
    try {
        Export-ZidDnsDiagnostic -Directory $directory -InterfaceGuid $Adapter.InterfaceGuid -InterfaceAlias $Adapter.InterfaceAlias -DohTable @($DohTable)
    }
    catch {
        Write-ZidLog -Level Warn -Command 'dns' -Message "snapshot diagnostik gagal (backup json tetap aman): $($_.Exception.Message)"
    }
    $backup
}

function Restore-ZidDnsState {
    <#
    .SYNOPSIS
    Balikin DNS jaringan yang lagi nyambung dari backup. Nggak ada backup -> $null.
    .OUTPUTS
    [pscustomobject] Restored (jumlah entri yang dibalikin), Remaining (entri jaringan lain).
    .NOTES
    DNS Wi-Fi itu per jaringan (ketemu 2026-12-01). Selama masih ada jaringan lain di backup, DohFlags
    dan tabel DoH dibiarin (jaringan itu masih butuh) dan backup-nya disimpen. Jaringan terakhir ->
    restore penuh + arsip.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [object]$Backup = (Get-ZidDnsBackup)
    )
    if (-not $Backup) { return $null }
    $current = @{}
    foreach ($guid in @($Backup.adapters | ForEach-Object { [string]$_.InterfaceGuid } | Select-Object -Unique)) {
        $current[$guid] = Get-ZidNetworkHint -InterfaceGuid $guid
    }
    $split = Split-ZidDnsBackup -Backup $Backup -CurrentNetwork $current
    $here = @($split.Current)
    $remaining = @($split.Remaining)
    $result = [pscustomobject]@{ Restored = $here.Count; Remaining = $remaining }
    if ($here.Count -eq 0) { return $result }

    $final = $remaining.Count -eq 0
    $partial = $Backup.PSObject.Copy()
    $partial.adapters = $here
    # Catatan: `$x = if (..) {..} else { @() }` ngasih $null, bukan array kosong.
    $table = @()
    if ($final) { $table = @(Get-ZidDohServerTable) }
    $plan = @(ConvertTo-ZidDnsRestorePlan -Backup $partial -DohTable $table -IncludeGlobal $final)
    Invoke-ZidDnsAction -Action $plan -Command 'dns off'
    if ($WhatIfPreference) { return $result }

    $directory = Get-ZidDnsBackupDirectory
    if ($final) {
        $archive = Join-Path -Path $directory -ChildPath ('restored-' + (Get-Date).ToString('yyyyMMdd-HHmmss'))
        [void](New-Item -ItemType Directory -Path $archive -Force)
        Get-ChildItem -LiteralPath $directory -File | Move-Item -Destination $archive
        Write-ZidLog -Command 'dns off' -Message "backup diarsipin ke $archive"
    }
    else {
        $Backup.adapters = $remaining
        $file = Join-Path -Path $directory -ChildPath 'dns-backup.json'
        [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $Backup -Depth 10), (New-Object -TypeName 'System.Text.UTF8Encoding' -ArgumentList $false))
        $names = @($remaining | ForEach-Object { if ($_.PSObject.Properties['NetworkName'] -and $_.NetworkName) { $_.NetworkName } else { $_.InterfaceAlias } }) -join ', '
        Write-ZidLog -Command 'dns off' -Message "jaringan sekarang dibalikin; backup disimpen buat: $names"
    }
    $result
}

function Test-ZidDnsStrict {
    <#
    .SYNOPSIS
    Verifikasi DoH: blok sementara outbound TCP/UDP 53, resolve, hapus rule. Firewall mati -> nggak strict.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][object]$Adapter,
        [string]$Name = 'example.com'
    )
    $connection = Get-NetConnectionProfile -InterfaceIndex $Adapter.InterfaceIndex -ErrorAction SilentlyContinue | Select-Object -First 1
    $category = if ($connection) { [string]$connection.NetworkCategory } else { 'Public' }
    $profileName = @{ Public = 'Public'; Private = 'Private'; DomainAuthenticated = 'Domain' }[$category]
    if (-not $profileName) { $profileName = 'Public' }
    $firewall = Get-NetFirewallProfile -Name $profileName -PolicyStore ActiveStore -ErrorAction SilentlyContinue | Select-Object -First 1

    if (-not $firewall -or [string]$firewall.Enabled -ne 'True') {
        $plain = Test-ZidDnsResolve -Name $Name
        return [pscustomobject]@{ Strict = $false; Ok = $plain.Ok; Reason = "firewall profil $($profileName.ToLowerInvariant()) mati"; Resolve = $plain }
    }
    if (-not $PSCmdlet.ShouldProcess('firewall', 'blok sementara outbound port 53 buat verifikasi doh')) {
        return [pscustomobject]@{ Strict = $false; Ok = $true; Reason = 'dilewatin (-WhatIf)'; Resolve = $null }
    }

    # Sisa rule dari run yang crash dibersihin dulu.
    Get-NetFirewallRule -Name 'zapret-id-dnsverify-*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
    $tag = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $rules = @("zapret-id-dnsverify-udp-$tag", "zapret-id-dnsverify-tcp-$tag")
    try {
        [void](New-NetFirewallRule -Name $rules[0] -DisplayName 'zapret-id: blok dns udp 53 sementara' -Direction Outbound `
                -Action Block -Protocol UDP -RemotePort 53 -Profile Any -ErrorAction Stop)
        [void](New-NetFirewallRule -Name $rules[1] -DisplayName 'zapret-id: blok dns tcp 53 sementara' -Direction Outbound `
                -Action Block -Protocol TCP -RemotePort 53 -Profile Any -ErrorAction Stop)
        Clear-DnsClientCache -ErrorAction SilentlyContinue
        $result = Test-ZidDnsResolve -Name $Name
    }
    finally {
        foreach ($rule in $rules) { Remove-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue }
    }
    [pscustomobject]@{ Strict = $true; Ok = $result.Ok; Reason = ''; Resolve = $result }
}

# ---------------------------------------------------------------------------- perintah

function Enable-ZidSecureDns {
    <#
    .SYNOPSIS
    Perintah `zid dns on`: probe kandidat DoH -> backup -> apply -> verifikasi strict -> rollback kalau gagal.
    .NOTES
    Probe duluan (read-only): kalau semua kandidat gagal, NGGAK ada yang diubah, termasuk backup.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Provider
    )
    $mode = Get-ZidUiMode
    $command = 'dns on'
    $whatIf = [bool]$WhatIfPreference
    function Write-Line([string]$Status, [string]$Text, [string[]]$Detail = @()) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status $Status -Text $Text -Detail $Detail -Mode $mode)
    }

    $candidates = if ($Provider) { @(Get-ZidDohProvider -Id $Provider) } else { @(Get-ZidDohProvider) }
    $fallbackTemplate = [string](@(Get-ZidDohProvider | Where-Object { -not $_.builtin }) | Select-Object -First 1).template

    if ((Get-ZidOsBuild) -lt 22000 -or -not (Get-Command -Name 'Add-DnsClientDohServerAddress' -ErrorAction SilentlyContinue)) {
        Write-Line -Status Warn -Text 'doh sistem nggak didukung' -Detail 'butuh windows 11', 'pakai secure dns di browser'
        foreach ($hint in Get-ZidBrowserDohHint -Template $fallbackTemplate) { Write-Line -Status Info -Text $hint }
        Exit-ZidCommand -Message 'doh sistem butuh windows 11'
    }

    $vpn = @(Get-ZidConflict | Where-Object { $_.Kind -eq 'Vpn' -and $_.Running })
    if ($vpn.Count) {
        Write-Line -Status Warn -Text 'vpn jalan' -Detail (@($vpn | ForEach-Object { $_.Name }) -join ', '), 'bisa nimpa dns, matiin kalau verifikasi gagal'
    }

    $state = Get-ZidAdapterDnsState -Adapter (Get-ZidActiveAdapter)
    $now = if (@($state.IPv4).Count) { @($state.IPv4) -join ', ' } else { 'kosong' }
    Write-Line -Status Info -Text "adapter $($state.InterfaceAlias)" -Detail ([string]$state.Description).ToLowerInvariant(), "dns sekarang $now"

    try {
        $table = @(Get-ZidDohServerTable)
    }
    catch {
        Write-Line -Status Fail -Text 'tabel doh windows nggak kebaca' -Detail $_.Exception.Message
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'jalanin dari powershell admin' -Command '.\zid.ps1 dns on' -Mode $mode)
        Exit-ZidCommand -Message 'tabel doh nggak kebaca'
    }

    $chosen = $null
    $templates = $null
    foreach ($candidate in $candidates) {
        try {
            $map = Resolve-ZidDohTemplate -Provider $candidate -DohTable $table -IncludeIPv6 ([bool]$state.IPv6Active)
        }
        catch {
            Write-Line -Status Fail -Text "probe $($candidate.id)" -Detail $_.Exception.Message
            continue
        }
        $winner = $null
        foreach ($raw in @($candidate.ipv4)) {
            $address = ConvertTo-ZidCanonicalIp -Address $raw
            if (Test-ZidDoh -Template $map[$address] -Address $address) { $winner = $address; break }
        }
        if ($winner) {
            Write-Line -Status Ok -Text "probe $($candidate.id)" -Detail "tembus lewat $winner"
            $chosen = $candidate
            $templates = $map
            break
        }
        Write-Line -Status Fail -Text "probe $($candidate.id)" -Detail 'nggak tembus'
    }

    if (-not $chosen) {
        Write-Line -Status Fail -Text 'nggak ada resolver doh yang tembus' -Detail 'doh strict nggak diaktifin biar internet nggak mati'
        foreach ($hint in Get-ZidBrowserDohHint -Template $fallbackTemplate) { Write-Line -Status Info -Text $hint }
        Write-ZidLog -Level Warn -Command $command -Message 'semua kandidat doh gagal, nggak ada yang diubah'
        Exit-ZidCommand -Message 'semua kandidat doh gagal'
    }

    $saved = Backup-ZidDnsState -Adapter $state -DohTable $table -WhatIf:$whatIf
    # Entri backup lama nggak punya CarriedOver: dicek duluan biar StrictMode nggak meledak.
    $carried = @(@($saved | Where-Object { $_ } | ForEach-Object { @($_.adapters) }) | Where-Object {
            $_ -and $_.PSObject.Properties['CarriedOver'] -and $_.InterfaceGuid -eq $state.InterfaceGuid -and [string]$_.NetworkHint -eq [string]$state.NetworkHint
        } | ForEach-Object { @($_.CarriedOver) })
    if ($carried.Count) {
        Write-Line -Status Warn -Text 'dns static kebawa dari jaringan lain' -Detail ($carried -join '/').ToLowerInvariant(), 'dicatat dhcp, dns off balikin ke dhcp'
    }
    $plan =@(ConvertTo-ZidDnsApplyPlan -Adapter $state -Provider $chosen -Template $templates -DohTable $table)

    if ($whatIf) {
        Invoke-ZidDnsAction -Action $plan -Command $command -WhatIf
        Write-Line -Status Info -Text '-WhatIf' -Detail "$($plan.Count) aksi", 'nggak ada yang diubah'
        return
    }

    Write-Line -Status Info -Text 'backup' -Detail (Get-ZidDnsBackupDirectory)
    try {
        Invoke-ZidDnsAction -Action $plan -Command $command
        $verify = Test-ZidDnsStrict -Adapter $state
        if (-not $verify.Ok) {
            $why = if ($verify.Resolve) { $verify.Resolve.Error } else { 'resolve gagal' }
            throw "verifikasi gagal: $why"
        }
    }
    catch {
        $reason = $_.Exception.Message
        Write-Line -Status Fail -Text 'dns on gagal' -Detail $reason
        try {
            [void](Restore-ZidDnsState)
            Write-Line -Status Warn -Text 'dns udah dibalikin ke kondisi sebelum zid'
        }
        catch {
            Write-Line -Status Fail -Text 'rollback gagal' -Detail $_.Exception.Message, "backup manual di $(Get-ZidDnsBackupDirectory)"
        }
        Write-ZidLog -Level Error -Command $command -Message $reason
        Exit-ZidCommand -Message "dns on gagal: $reason"
    }

    if ($verify.Strict) {
        Write-Line -Status Ok -Text 'verifikasi strict' -Detail 'port 53 diblok sementara', "$($verify.Resolve.Name) kebaca lewat doh"
    }
    else {
        Write-Line -Status Warn -Text 'verifikasi nggak strict' -Detail $verify.Reason, 'resolve jalan tapi belum kebukti lewat doh'
    }
    Write-Line -Status Ok -Text 'doh aktif' -Detail $chosen.id, (@($templates.Keys) -join ', ')
    Write-ZidLog -Command $command -Message "doh aktif $($chosen.id)"

    # Temuan 2026-12-01: ISP Faris ngebajak SEMUA udp 53 (1.1.1.2/8.8.8.8/9.9.9.9 dijawab IP blokir),
    # dan Edge pakai dns client bawaannya sendiri (query biasa ke server adapter), jadi DoH Windows
    # nggak kepake di browser. Browser harus diset Secure DNS sendiri.
    Write-Line -Status Warn -Text 'browser bisa nge-bypass doh windows' -Detail 'chrome/edge/firefox punya dns client sendiri', 'isp sering ngebajak port 53'
    foreach ($hint in Get-ZidBrowserDohHint -Template ([string]@($templates.Values)[0])) { Write-Line -Status Info -Text $hint }
    Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'otomatis buat chrome + edge, semua jaringan' -Command '.\zid.ps1 browser on' -Mode $mode)
    Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Command '.\zid.ps1 dns status' -Mode $mode)
}

function Disable-ZidSecureDns {
    <#
    .SYNOPSIS
    Perintah `zid dns off`: restore dari backup. Idempoten.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()
    $mode = Get-ZidUiMode
    $backup = Get-ZidDnsBackup
    if (-not $backup) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Ok -Text 'nggak ada backup' -Detail 'dns lagi nggak diubah zid' -Mode $mode)
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Command '.\zid.ps1 dns status' -Mode $mode)
        return
    }
    function Get-NetworkLabel([object]$Entry) {
        $property = $Entry.PSObject.Properties['NetworkName']
        if ($property -and $property.Value) { [string]$property.Value } else { [string]$Entry.InterfaceAlias }
    }
    $networks = @($backup.adapters | ForEach-Object { Get-NetworkLabel $_ }) -join ', '
    Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Info -Text 'backup' -Detail "dibikin $($backup.createdAt)", "jaringan: $networks" -Mode $mode)
    $result = Restore-ZidDnsState -Backup $backup -WhatIf:$WhatIfPreference
    if ($WhatIfPreference) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Info -Text '-WhatIf' -Detail 'nggak ada yang diubah' -Mode $mode)
        return
    }
    if ($result -and $result.Restored -gt 0) {
        $resolve = Test-ZidDnsResolve
        if ($resolve.Ok) {
            Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Ok -Text 'dns dibalikin' -Detail "resolve $($resolve.Name)", $resolve.Address -Mode $mode)
        }
        else {
            Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Warn -Text 'dns dibalikin tapi resolve gagal' -Detail $resolve.Error, 'coba putus-sambung wifi' -Mode $mode)
        }
    }
    else {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Info -Text 'jaringan ini nggak diubah zid' -Mode $mode)
    }

    $left = @($result.Remaining | Where-Object { $_ })
    if ($left.Count) {
        $names = @($left | ForEach-Object { Get-NetworkLabel $_ })
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Warn -Text 'jaringan lain masih pakai dns zid' -Detail ($names -join ', '), 'setelan dns wi-fi itu per jaringan' -Mode $mode)
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label "sambung ke $($names[0]), terus" -Command '.\zid.ps1 dns off' -Mode $mode)
        return
    }
    Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Command '.\zid.ps1 dns status' -Mode $mode)
}

function Get-ZidDnsSummary {
    <#
    .SYNOPSIS
    Satu item status DNS buat `zid status` (doh aktif / mati / belum penuh). Read-only, non-admin.
    .NOTES
    Item dari Get-ZidDnsStatusReport, jadi teksnya sama persis kayak `dns status`. Detail tetap di sana.
    #>
    [CmdletBinding()]
    param()
    $state = Get-ZidAdapterDnsState -Adapter (Get-ZidActiveAdapter)
    $table = $null
    try { $table = @(Get-ZidDohServerTable) } catch { $table = $null }
    $report = @(Get-ZidDnsStatusReport -Adapter $state -DohTable $table `
            -DohFlag @(Get-ZidDohFlagSnapshot -InterfaceGuid $state.InterfaceGuid) -Provider @(Get-ZidDohProvider) `
            -Backup $null -Resolve (Test-ZidDnsResolve))
    @($report | Where-Object { $_.Section -eq 'dns' -and $_.Text -match '^(doh |fallback |nggak ada dns)' }) | Select-Object -First 1
}

function Get-ZidSecureDnsStatus {
    <#
    .SYNOPSIS
    Perintah `zid dns status`: provider aktif, DohFlags, backup, uji resolve. Non-admin.
    #>
    [CmdletBinding()]
    param()
    $mode = Get-ZidUiMode
    $state = Get-ZidAdapterDnsState -Adapter (Get-ZidActiveAdapter)
    $table = $null
    try { $table = @(Get-ZidDohServerTable) } catch { $table = $null }
    $report = @(Get-ZidDnsStatusReport -Adapter $state -DohTable $table `
            -DohFlag @(Get-ZidDohFlagSnapshot -InterfaceGuid $state.InterfaceGuid) -Provider @(Get-ZidDohProvider) `
            -Backup (Get-ZidDnsBackup) -Resolve (Test-ZidDnsResolve))
    Write-ZidReport -Item $report -Mode $mode

    $next = @($report | Where-Object { $_.Next }) | Select-Object -First 1
    if ($next) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'lanjut, dari powershell admin' -Command $next.Next -Mode $mode)
    }
    elseif (@($report | Where-Object { $_.Status -eq 'Ok' -and $_.Text -eq 'doh aktif' }).Count) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'lanjut, dari powershell admin' -Command '.\zid.ps1 probe' -Mode $mode)
    }
}
