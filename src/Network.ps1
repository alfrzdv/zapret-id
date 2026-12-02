# Network.ps1 -- adapter aktif + identitas jaringan buat profil per jaringan. Fase 2.
# Semua read-only, nggak butuh admin.
#
# Data asli 2026-12-01 (laptop Faris): Wi-Fi ifIndex 15, default route via 192.168.0.1,
# HVCI bikin HypervisorPresent=True tapi nggak ada adapter virtual Up. Adapter virtual
# (VPN/WARP) disaring lewat Get-NetAdapter -Physical.

Set-StrictMode -Version Latest

$script:ZidCurl = Join-Path -Path $env:SystemRoot -ChildPath 'System32\curl.exe'

function Select-ZidActiveAdapter {
    <#
    .SYNOPSIS
    Pilih adapter fisik Up yang pegang default route dengan metric (route + interface) terendah. Murni.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Route,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$IpInterface,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Adapter
    )
    $best = $null
    foreach ($r in $Route) {
        $nic = @($Adapter | Where-Object { $_.InterfaceIndex -eq $r.InterfaceIndex -and [string]$_.Status -eq 'Up' }) | Select-Object -First 1
        if (-not $nic) { continue }
        $ipIf = @($IpInterface | Where-Object { $_.InterfaceIndex -eq $r.InterfaceIndex }) | Select-Object -First 1
        $metric = [int]$r.RouteMetric + $(if ($ipIf) { [int]$ipIf.InterfaceMetric } else { 0 })
        if ($null -eq $best -or $metric -lt $best.Metric) {
            $best = [pscustomobject]@{
                InterfaceIndex = [int]$nic.InterfaceIndex
                InterfaceGuid  = [string]$nic.InterfaceGuid
                InterfaceAlias = [string]$nic.Name
                Description    = [string]$nic.InterfaceDescription
                Gateway        = [string]$r.NextHop
                Metric         = $metric
            }
        }
    }
    $best
}

function Get-ZidActiveAdapter {
    <#
    .SYNOPSIS
    Adapter fisik Up yang pegang default route 0.0.0.0/0 dengan metric terendah.
    .NOTES
    Key pakai InterfaceGuid, bukan ifIndex (ifIndex bisa berubah).
    #>
    [CmdletBinding()]
    param()
    $route = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 -ErrorAction SilentlyContinue)
    $ipInterface = @(Get-NetIPInterface -AddressFamily IPv4 -ErrorAction SilentlyContinue)
    $adapter = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue)
    $active = Select-ZidActiveAdapter -Route $route -IpInterface $ipInterface -Adapter $adapter
    if (-not $active) {
        throw 'nggak ada adapter fisik aktif yang pegang default route (wifi/kabel nyambung?)'
    }
    $active
}

function ConvertTo-ZidIpPrefix {
    <#
    .SYNOPSIS
    IPv4 -> /16 ("a.b"), IPv6 -> dua grup pertama. Bukan IP -> ''. Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Address
    )
    $ip = $null
    if (-not [ipaddress]::TryParse($Address, [ref]$ip)) { return '' }
    if ($ip.AddressFamily -eq 'InterNetwork') {
        $bytes = $ip.GetAddressBytes()
        return '{0}.{1}' -f $bytes[0], $bytes[1]
    }
    $groups = $ip.ToString().Split(':')
    '{0}:{1}' -f $groups[0], $groups[1]
}

function ConvertFrom-ZidTrace {
    <#
    .SYNOPSIS
    Ambil nilai ip= dari output https://1.1.1.1/cdn-cgi/trace. Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content
    )
    foreach ($line in ($Content -split '\r?\n')) {
        if ($line -match '^ip=(\S+)$') { return $Matches[1] }
    }
    ''
}

function Get-ZidPublicPrefix {
    <#
    .SYNOPSIS
    Prefix IP publik (/16 IPv4) lewat cloudflare trace. Gagal/timeout -> ''.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [int]$TimeoutSec = 3
    )
    try {
        $out = & $script:ZidCurl -s --max-time $TimeoutSec 'https://1.1.1.1/cdn-cgi/trace' 2>$null
        if ($LASTEXITCODE -ne 0) { return '' }
        ConvertTo-ZidIpPrefix -Address (ConvertFrom-ZidTrace -Content (@($out) -join "`n"))
    }
    catch {
        ''
    }
}

function ConvertTo-ZidNetworkKey {
    <#
    .SYNOPSIS
    12 hex pertama SHA-256 dari "profil|mac gateway|prefix ip publik". Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$ProfileName = '',
        [AllowEmptyString()][string]$GatewayMac = '',
        [AllowEmptyString()][string]$PublicPrefix = ''
    )
    $mac = ($GatewayMac -replace '[^0-9A-Fa-f]', '').ToLowerInvariant()
    $text = '{0}|{1}|{2}' -f $ProfileName.Trim().ToLowerInvariant(), $mac, $PublicPrefix.Trim()
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))
    }
    finally {
        $sha.Dispose()
    }
    (-join ($hash | ForEach-Object { $_.ToString('x2') })).Substring(0, 12)
}

function Get-ZidNetworkKey {
    <#
    .SYNOPSIS
    Identitas jaringan sekarang: SSID / nama profil NLM + MAC gateway + prefix /16 IP publik.
    .NOTES
    Dipakai profil per jaringan (Fase 4/7). -SkipPublicIp kalau nggak mau request keluar.
    #>
    [CmdletBinding()]
    param(
        [switch]$SkipPublicIp
    )
    $adapter = Get-ZidActiveAdapter
    $connection = Get-NetConnectionProfile -InterfaceIndex $adapter.InterfaceIndex -ErrorAction SilentlyContinue | Select-Object -First 1
    $name = if ($connection) { [string]$connection.Name } else { $adapter.InterfaceAlias }
    $neighbor = Get-NetNeighbor -InterfaceIndex $adapter.InterfaceIndex -IPAddress $adapter.Gateway -ErrorAction SilentlyContinue | Select-Object -First 1
    $mac = if ($neighbor) { [string]$neighbor.LinkLayerAddress } else { '' }
    $prefix = if ($SkipPublicIp) { '' } else { Get-ZidPublicPrefix }
    [pscustomobject]@{
        Key            = ConvertTo-ZidNetworkKey -ProfileName $name -GatewayMac $mac -PublicPrefix $prefix
        Name           = $name
        GatewayMac     = $mac
        PublicPrefix   = $prefix
        InterfaceAlias = $adapter.InterfaceAlias
    }
}
