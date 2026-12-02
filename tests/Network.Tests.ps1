# Network.Tests.ps1 -- Pester 5. Pemilihan adapter & network key pakai data palsu,
# plus smoke test read-only ke mesin asli.

BeforeDiscovery {
    $script:HasDefaultRoute = [bool](Get-NetRoute -DestinationPrefix '0.0.0.0/0' -AddressFamily IPv4 -ErrorAction SilentlyContinue)
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..\src\Network.ps1')

    function Get-FakeAdapter([int]$Index, [string]$Name, [string]$Status = 'Up') {
        [pscustomobject]@{
            InterfaceIndex = $Index; Name = $Name; InterfaceDescription = "$Name adapter"
            InterfaceGuid = "{0000000$Index-0000-0000-0000-000000000000}"; Status = $Status
        }
    }
    function Get-FakeRoute([int]$Index, [int]$Metric, [string]$NextHop = '192.168.0.1') {
        [pscustomobject]@{ InterfaceIndex = $Index; RouteMetric = $Metric; NextHop = $NextHop }
    }
    function Get-FakeIpInterface([int]$Index, [int]$Metric) {
        [pscustomobject]@{ InterfaceIndex = $Index; InterfaceMetric = $Metric }
    }
}

Describe 'Select-ZidActiveAdapter' {
    It 'satu adapter fisik dengan default route -> kepilih' {
        $a = Select-ZidActiveAdapter -Route @(Get-FakeRoute -Index 15 -Metric 0) `
            -IpInterface @(Get-FakeIpInterface -Index 15 -Metric 35) -Adapter @(Get-FakeAdapter -Index 15 -Name 'Wi-Fi')
        $a.InterfaceIndex | Should -Be 15
        $a.InterfaceAlias | Should -Be 'Wi-Fi'
        $a.Gateway | Should -Be '192.168.0.1'
        $a.Metric | Should -Be 35
    }
    It 'metric route + interface terendah yang menang' {
        $a = Select-ZidActiveAdapter `
            -Route @((Get-FakeRoute -Index 15 -Metric 0), (Get-FakeRoute -Index 7 -Metric 0 -NextHop '10.0.0.1')) `
            -IpInterface @((Get-FakeIpInterface -Index 15 -Metric 35), (Get-FakeIpInterface -Index 7 -Metric 25)) `
            -Adapter @((Get-FakeAdapter -Index 15 -Name 'Wi-Fi'), (Get-FakeAdapter -Index 7 -Name 'Ethernet'))
        $a.InterfaceAlias | Should -Be 'Ethernet'
    }
    It 'route lewat adapter virtual (bukan di daftar fisik) diabaikan' {
        $a = Select-ZidActiveAdapter `
            -Route @((Get-FakeRoute -Index 99 -Metric 0), (Get-FakeRoute -Index 15 -Metric 0)) `
            -IpInterface @((Get-FakeIpInterface -Index 99 -Metric 1), (Get-FakeIpInterface -Index 15 -Metric 35)) `
            -Adapter @(Get-FakeAdapter -Index 15 -Name 'Wi-Fi')
        $a.InterfaceIndex | Should -Be 15
    }
    It 'adapter fisik nggak Up diabaikan' {
        Select-ZidActiveAdapter -Route @(Get-FakeRoute -Index 15 -Metric 0) -IpInterface @(Get-FakeIpInterface -Index 15 -Metric 35) `
            -Adapter @(Get-FakeAdapter -Index 15 -Name 'Wi-Fi' -Status 'Disconnected') | Should -BeNullOrEmpty
    }
    It 'nggak ada default route -> null' {
        Select-ZidActiveAdapter -Route @() -IpInterface @() -Adapter @(Get-FakeAdapter -Index 15 -Name 'Wi-Fi') | Should -BeNullOrEmpty
    }
}

Describe 'ConvertTo-ZidNetworkKey' {
    It '12 hex, deterministik' {
        $a = ConvertTo-ZidNetworkKey -ProfileName 'Rumah' -GatewayMac 'AA-BB-CC-11-22-33' -PublicPrefix '114.79'
        $a | Should -Match '^[0-9a-f]{12}$'
        ConvertTo-ZidNetworkKey -ProfileName 'Rumah' -GatewayMac 'AA-BB-CC-11-22-33' -PublicPrefix '114.79' | Should -Be $a
    }
    It 'format/kapital MAC nggak ngaruh' {
        $a = ConvertTo-ZidNetworkKey -ProfileName 'x' -GatewayMac 'AA-BB-CC-11-22-33' -PublicPrefix ''
        ConvertTo-ZidNetworkKey -ProfileName 'x' -GatewayMac 'aa:bb:cc:11:22:33' -PublicPrefix '' | Should -Be $a
    }
    It 'prefix IP publik beda -> key beda (Telkomsel 114.x)' {
        $a = ConvertTo-ZidNetworkKey -ProfileName 'hotspot' -GatewayMac 'aa' -PublicPrefix '114.79'
        ConvertTo-ZidNetworkKey -ProfileName 'hotspot' -GatewayMac 'aa' -PublicPrefix '182.1' | Should -Not -Be $a
    }
}

Describe 'ConvertTo-ZidIpPrefix' {
    It 'IPv4 -> /16' { ConvertTo-ZidIpPrefix -Address '114.79.12.34' | Should -Be '114.79' }
    It 'IPv6 -> dua grup pertama' { ConvertTo-ZidIpPrefix -Address '2001:db8:1:2::5' | Should -Be '2001:db8' }
    It 'bukan IP -> kosong' { ConvertTo-ZidIpPrefix -Address 'bukan-ip' | Should -BeExactly '' }
}

Describe 'ConvertFrom-ZidTrace' {
    It 'ambil ip= dari cdn-cgi/trace' {
        ConvertFrom-ZidTrace -Content "fl=1`nh=1.1.1.1`nip=114.79.12.34`nts=1`n" | Should -Be '114.79.12.34'
    }
    It 'nggak ada ip= -> kosong' {
        ConvertFrom-ZidTrace -Content "fl=1`nh=x`n" | Should -BeExactly ''
    }
}

Describe 'Get-ZidActiveAdapter (mesin asli, read-only)' {
    It 'balikin adapter dengan GUID' -Skip:(-not $script:HasDefaultRoute) {
        $a = Get-ZidActiveAdapter
        $a.InterfaceGuid | Should -Match '^\{[0-9A-Fa-f-]{36}\}$'
        $a.InterfaceIndex | Should -BeGreaterThan 0
    }
}
