# Environment.Tests.ps1 -- Pester 5. Deteksi bentrok & laporan doctor pakai data palsu.
# Get-ZidEnvironment dites ringan ke mesin asli (read-only).

BeforeAll {
    . (Join-Path $PSScriptRoot '..\src\Ui.ps1')
    . (Join-Path $PSScriptRoot '..\src\Log.ps1')
    . (Join-Path $PSScriptRoot '..\src\Bundle.ps1')
    . (Join-Path $PSScriptRoot '..\src\Environment.ps1')

    $script:Saved = @{ ZID_COLOR = $env:ZID_COLOR; ZID_ASCII = $env:ZID_ASCII; ZID_DATA_DIR = $env:ZID_DATA_DIR }
    $env:ZID_COLOR = 'none'
    $env:ZID_ASCII = '1'
    # Invoke-ZidDoctor nulis log: jangan sampai nyasar ke ProgramData asli (kejadian 2026-12-01).
    $env:ZID_DATA_DIR = Join-Path $TestDrive 'data'

    function Get-FakeService([string]$Name, [string]$DisplayName = $Name, [string]$Status = 'Running') {
        [pscustomobject]@{ Name = $Name; DisplayName = $DisplayName; Status = $Status }
    }
    function Get-FakeEnv {
        param([int]$Build = 26300, [string]$Arch = 'x64', [bool]$Admin = $false,
            [bool]$Vm = $false, $Hvci = $false)
        [pscustomobject]@{
            OSCaption = 'Microsoft Windows 11 Home'; OSBuild = $Build; IsWindows11 = $Build -ge 22000
            Architecture = $Arch; IsAdmin = $Admin; IsVirtualMachine = $Vm
            VmModel = $(if ($Vm) { 'VirtualBox' } else { '' }); HvciEnabled = $Hvci
        }
    }
    function Get-FakeBundleState {
        param([bool]$Installed = $true, [string[]]$Problems = @())
        [pscustomobject]@{
            Path = 'C:\zid\vendor\zapret-win-bundle'; Installed = $Installed
            Commit = 'caf11b2d799325453e7eb9faa7217f771a268bfb'
            Files = @(1..5 | ForEach-Object { [pscustomobject]@{ Name = "f$_"; Ok = $true } })
            Signature = [pscustomobject]@{ PublisherVerified = $true }
            Problems = $Problems; Ok = $Installed -and $Problems.Count -eq 0
        }
    }
    function Get-Report {
        param($Environment = (Get-FakeEnv), $Conflict = @(), $Bundle = (Get-FakeBundleState),
            $ServiceStatus = $null, [string]$BundlePath = 'C:\zid\vendor\zapret-win-bundle')
        @(Get-ZidDoctorReport -Environment $Environment -Conflict $Conflict -Bundle $Bundle `
                -ServiceStatus $ServiceStatus -BundlePath $BundlePath)
    }
}

AfterAll {
    $env:ZID_COLOR = $script:Saved.ZID_COLOR
    $env:ZID_ASCII = $script:Saved.ZID_ASCII
    $env:ZID_DATA_DIR = $script:Saved.ZID_DATA_DIR
}

Describe 'Find-ZidConflict' {
    It 'nggak ada apa-apa -> kosong' {
        @(Find-ZidConflict -Service @(Get-FakeService -Name 'Dnscache' -DisplayName 'DNS Client') -Process @()) | Should -BeNullOrEmpty
    }
    It 'service GoodbyeDPI jalan -> WinDivert, Running' {
        $c = @(Find-ZidConflict -Service @(Get-FakeService -Name 'GoodbyeDPI') -Process @())
        $c.Count | Should -Be 1
        $c[0].Kind | Should -Be 'WinDivert'
        $c[0].Running | Should -BeTrue
    }
    It 'service zapret (Flowseal) kena, zapret-id (punya kita) nggak' {
        $c = @(Find-ZidConflict -Service @((Get-FakeService -Name 'zapret'), (Get-FakeService -Name 'zapret-id')) -Process @())
        @($c.Name) | Should -Be @('zapret')
    }
    It 'proses winws kena' {
        $c = @(Find-ZidConflict -Service @() -Process @([pscustomobject]@{ Name = 'winws' }))
        $c[0].Source | Should -Be 'proses'
        $c[0].Kind | Should -Be 'WinDivert'
    }
    It 'winws milik service zapret-id (PID-nya dikecualiin) bukan konflik, winws lain tetap kena' {
        $process = @([pscustomobject]@{ Name = 'winws'; Id = 4321 }, [pscustomobject]@{ Name = 'winws'; Id = 999 })
        $c = @(Find-ZidConflict -Service @() -Process $process -ExcludeProcessId 4321)
        $c.Count | Should -Be 1
        $c[0].ProcessId | Should -Be 999
    }
    It 'VPN dari display name (Turbo VPN asli di mesin Faris)' {
        $c = @(Find-ZidConflict -Service @(Get-FakeService -Name 'TurboVPNService' -DisplayName 'service for Turbo VPN') -Process @())
        $c[0].Kind | Should -Be 'Vpn'
    }
    It 'Warp JIT Service (grafis Windows) BUKAN Cloudflare WARP' {
        @(Find-ZidConflict -Service @(Get-FakeService -Name 'WarpJITSvc' -DisplayName 'Warp JIT Service' -Status 'Stopped') -Process @()) |
            Should -BeNullOrEmpty
    }
    It 'Cloudflare WARP kena' {
        @(Find-ZidConflict -Service @(Get-FakeService -Name 'CloudflareWARP' -DisplayName 'Cloudflare WARP') -Process @()).Count | Should -Be 1
    }
    It 'Killer dari display name -> Network, status berhenti kebaca' {
        $c = @(Find-ZidConflict -Service @(Get-FakeService -Name 'KNDBWM' -DisplayName 'Killer Network Service' -Status 'Stopped') -Process @())
        $c[0].Kind | Should -Be 'Network'
        $c[0].Running | Should -BeFalse
    }
}

Describe 'Get-ZidEnvironment (mesin asli, read-only)' {
    It 'isi field dasar' {
        $e = Get-ZidEnvironment
        $e.OSBuild | Should -BeGreaterThan 0
        $e.Architecture | Should -BeIn @('x64', 'x86', 'arm64', 'arm', 'unknown')
        $e.IsAdmin | Should -BeOfType [bool]
        $e.HvciEnabled | Should -BeIn @($true, $false, $null)
    }
}

Describe 'Get-ZidDoctorReport' {
    It 'semua aman -> nggak ada Fail/Warn kecuali info admin' {
        $r = Get-Report
        @($r | Where-Object Status -In 'Fail', 'Warn') | Should -BeNullOrEmpty
        @($r.Section | Select-Object -Unique) | Should -Be @('sistem', 'software', 'bundle', 'service')
    }
    It 'windows 10 -> Warn soal DoH' {
        $line = Get-Report -Environment (Get-FakeEnv -Build 19045) | Where-Object Text -Match 'windows 10'
        $line.Status | Should -Be 'Warn'
        ($line.Detail -join ' ') | Should -Match 'doh'
    }
    It 'arm64 -> Fail, tanpa nyuruh bcdedit' {
        $line = Get-Report -Environment (Get-FakeEnv -Arch 'arm64') | Where-Object Text -Match 'arm64'
        $line.Status | Should -Be 'Fail'
        ($line.Text + ($line.Detail -join ' ') + $line.Next) | Should -Not -Match 'bcdedit'
    }
    It 'memory integrity nyala -> Warn' {
        (Get-Report -Environment (Get-FakeEnv -Hvci $true) | Where-Object Text -Match 'memory integrity').Status | Should -Be 'Warn'
    }
    It 'memory integrity nggak kebaca -> Info' {
        (Get-Report -Environment (Get-FakeEnv -Hvci $null) | Where-Object Text -Match 'memory integrity').Status | Should -Be 'Info'
    }
    It 'vm -> Warn' {
        (Get-Report -Environment (Get-FakeEnv -Vm $true) | Where-Object Text -Match '\bvm\b').Status | Should -Be 'Warn'
    }
    It 'bundle belum ada -> Fail + lanjut setup' {
        $line = Get-Report -Bundle (Get-FakeBundleState -Installed $false -Problems 'bundle belum ada') | Where-Object Section -EQ 'bundle'
        $line.Status | Should -Be 'Fail'
        $line.Next | Should -Be '.\zid.ps1 setup'
    }
    It 'bundle rusak -> Fail, problem ikut ditampilin' {
        $line = Get-Report -Bundle (Get-FakeBundleState -Problems 'winws.exe hash beda') | Where-Object Section -EQ 'bundle'
        $line.Status | Should -Be 'Fail'
        ($line.Detail -join ' ') | Should -Match 'winws.exe hash beda'
    }
    It 'path bundle non-ASCII -> Warn' {
        $path = 'C:\Users\' + [char]0x0424 + '\zid\vendor\zapret-win-bundle'
        @(Get-Report -BundlePath $path | Where-Object { $_.Section -eq 'bundle' -and $_.Status -eq 'Warn' }).Count | Should -Be 1
    }
    It 'tiap software bentrok jadi satu baris Warn' {
        $conflict = @(
            [pscustomobject]@{ Label = 'GoodbyeDPI'; Kind = 'WinDivert'; Source = 'service'; Name = 'GoodbyeDPI'; Running = $true }
            [pscustomobject]@{ Label = 'VPN'; Kind = 'Vpn'; Source = 'service'; Name = 'TurboVPNService'; Running = $true }
        )
        $lines = @(Get-Report -Conflict $conflict | Where-Object Section -EQ 'software')
        $lines.Count | Should -Be 2
        @($lines | Where-Object Status -NE 'Warn') | Should -BeNullOrEmpty
    }
    It 'service zapret-id belum ada -> Info' {
        (Get-Report | Where-Object Section -EQ 'service').Status | Should -Be 'Info'
    }
}

Describe 'Invoke-ZidDoctor (render)' {
    BeforeAll {
        Mock Get-ZidEnvironment { Get-FakeEnv -Hvci $true }
        Mock Get-ZidConflict { @() }
        Mock Get-Service { $null }
    }
    It 'bundle belum ada -> section lengkap + lanjut setup' {
        Mock Test-ZidBundle { Get-FakeBundleState -Installed $false -Problems 'bundle belum ada' }
        $text = (@(Invoke-ZidDoctor 6>&1) | ForEach-Object { [string]$_ }) -join "`n"
        foreach ($section in 'SISTEM', 'SOFTWARE', 'BUNDLE', 'SERVICE') { $text | Should -Match "(?m)^$section" }
        $text | Should -Match '! memory integrity nyala'
        $text | Should -Match '(?m)^-> lanjut: \.\\zid\.ps1 setup$'
    }
    It 'semua beres -> lanjut dns on dari powershell admin' {
        Mock Test-ZidBundle { Get-FakeBundleState }
        $text = (@(Invoke-ZidDoctor 6>&1) | ForEach-Object { [string]$_ }) -join "`n"
        $text | Should -Match '\.\\zid\.ps1 dns on'
    }
}
