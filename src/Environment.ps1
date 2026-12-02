# Environment.ps1 -- deteksi OS, arsitektur, admin, VM, HVCI, software bentrok + `zid doctor`. Fase 1.
# Semua read-only, nggak butuh admin.

Set-StrictMode -Version Latest

# Software yang bentrok (CLAUDE.md 10). Service dicocokin pakai Name persis atau DisplayName -like.
# Catatan data asli 2026-12-01: 'Warp JIT Service' itu komponen grafis Windows, bukan Cloudflare
# WARP, jadi WARP dicocokin persis. HypervisorPresent=True di laptop fisik kalau HVCI nyala,
# jadi deteksi VM cuma dari manufacturer/model.
$script:ZidConflictRules = @(
    @{ Label = 'zapret (Flowseal)'; Kind = 'WinDivert'; ServiceName = @('zapret') }
    @{ Label = 'zapret winws1/winws2'; Kind = 'WinDivert'; ServiceName = @('winws1', 'winws2') }
    @{ Label = 'GoodbyeDPI'; Kind = 'WinDivert'; ServiceName = @('GoodbyeDPI'); ProcessName = @('goodbyedpi') }
    # winws milik service zapret-id sendiri dikecualiin lewat PID (Get-ZidConflict).
    @{ Label = 'winws'; Kind = 'WinDivert'; ProcessName = @('winws', 'winws2') }
    @{ Label = 'Killer Networking'; Kind = 'Network'; DisplayName = @('Killer*') }
    @{ Label = 'Intel Connectivity Network Service'; Kind = 'Network'; DisplayName = @('Intel*Connectivity Network*') }
    @{ Label = 'AdGuard'; Kind = 'Network'; ServiceName = @('AdguardSvc') }
    @{ Label = 'Check Point'; Kind = 'Network'; ServiceName = @('TracSrvWrapper', 'EPWD') }
    @{ Label = 'SmartByte'; Kind = 'Network'; DisplayName = @('SmartByte*') }
    # CloudflareWARP dicocokin dari Name: display name-nya sekarang 'Cloudflare One Client' (dicek 2026-12-01).
    @{ Label = 'VPN'; Kind = 'Vpn'; ServiceName = @('CloudflareWARP')
        DisplayName = @('*VPN*', 'WireGuard*', 'Cloudflare WARP', '*Mullvad*', '*Surfshark*', '*Windscribe*')
        ProcessName = @('psiphon3')
    }
)

$script:ZidVmPattern = 'VirtualBox|VMware|Virtual Machine|QEMU|KVM|Xen|Parallels|Bochs'
$script:ZidHvciKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity'

function Get-ZidEnvironment {
    <#
    .SYNOPSIS
    Snapshot lingkungan: build Windows, arsitektur, admin, VM, HVCI.
    #>
    [CmdletBinding()]
    param()
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $computer = Get-CimInstance -ClassName Win32_ComputerSystem
    $cpu = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1

    $architecture = switch ([int]$cpu.Architecture) {
        9 { 'x64' }
        12 { 'arm64' }
        0 { 'x86' }
        5 { 'arm' }
        default { 'unknown' }
    }
    # CPU x64 tapi Windows 32-bit tetap nggak bisa load WinDivert64.sys.
    if ($architecture -eq 'x64' -and -not [Environment]::Is64BitOperatingSystem) { $architecture = 'x86' }

    $hvci = $null
    try {
        $key = Get-ItemProperty -LiteralPath $script:ZidHvciKey -ErrorAction Stop
        $enabled = $key.PSObject.Properties['Enabled']
        $hvci = [bool]($enabled -and [int]$enabled.Value -eq 1)
    }
    catch [System.Management.Automation.ItemNotFoundException] {
        $hvci = $false
    }
    catch {
        $hvci = $null
    }

    $model = '{0} {1}' -f $computer.Manufacturer, $computer.Model
    $build = [int]$os.BuildNumber
    [pscustomobject]@{
        OSCaption        = [string]$os.Caption
        OSBuild          = $build
        IsWindows11      = $build -ge 22000
        Architecture     = $architecture
        IsAdmin          = [bool](Test-ZidAdmin)
        IsVirtualMachine = $model -match $script:ZidVmPattern
        VmModel          = $model.Trim()
        HvciEnabled      = $hvci
    }
}

function Get-ZidOsBuild {
    <#
    .SYNOPSIS
    Build Windows sekarang. Dipisah biar bisa di-mock (Windows 10 vs 11).
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param()
    [Environment]::OSVersion.Version.Build
}

function Test-ZidAdmin {
    <#
    .SYNOPSIS
    $true kalau proses ini jalan elevated.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object -TypeName 'Security.Principal.WindowsPrincipal' -ArgumentList $identity
    $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Find-ZidConflict {
    <#
    .SYNOPSIS
    Cocokin daftar service & proses ke $script:ZidConflictRules. Murni.
    .OUTPUTS
    [pscustomobject] Label, Kind (WinDivert|Network|Vpn), Source (service|proses), Name, Running, ProcessId
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Service,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Process,
        # PID proses milik zid sendiri (winws service zapret-id), bukan konflik.
        [int[]]$ExcludeProcessId = @()
    )
    foreach ($rule in $script:ZidConflictRules) {
        $names = @($rule['ServiceName'] | Where-Object { $_ })
        $displays = @($rule['DisplayName'] | Where-Object { $_ })
        $processes = @($rule['ProcessName'] | Where-Object { $_ })

        foreach ($item in $Service) {
            $byName = $names -contains [string]$item.Name
            $byDisplay = @($displays | Where-Object { [string]$item.DisplayName -like $_ }).Count -gt 0
            if ($byName -or $byDisplay) {
                [pscustomobject]@{
                    Label = $rule.Label; Kind = $rule.Kind; Source = 'service'
                    Name = [string]$item.Name; Running = [string]$item.Status -eq 'Running'; ProcessId = $null
                }
            }
        }
        foreach ($item in $Process) {
            if ($processes -notcontains [string]$item.Name) { continue }
            $idProperty = $item.PSObject.Properties['Id']
            $id = if ($idProperty -and $null -ne $idProperty.Value) { [int]$idProperty.Value } else { $null }
            if ($null -ne $id -and $ExcludeProcessId -contains $id) { continue }
            [pscustomobject]@{
                Label = $rule.Label; Kind = $rule.Kind; Source = 'proses'
                Name = [string]$item.Name; Running = $true; ProcessId = $id
            }
        }
    }
}

function Get-ZidConflict {
    <#
    .SYNOPSIS
    Service/proses yang bentrok di mesin ini. winws punya service zapret-id nggak dihitung. Read-only.
    #>
    [CmdletBinding()]
    param()
    $own = @(Get-CimInstance -ClassName Win32_Service -Filter "Name='zapret-id'" -ErrorAction SilentlyContinue |
            Where-Object { $_.ProcessId } | ForEach-Object { [int]$_.ProcessId })
    Find-ZidConflict -Service @(Get-Service -ErrorAction SilentlyContinue) -Process @(Get-Process -ErrorAction SilentlyContinue) -ExcludeProcessId $own
}

function Get-ZidDoctorReport {
    <#
    .SYNOPSIS
    Susun checklist doctor dari data yang udah dikumpulin. Murni.
    .OUTPUTS
    [pscustomobject] Section, Status (Ok|Warn|Fail|Info), Text, Detail, Next
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Environment,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Conflict,
        [Parameter(Mandatory)][object]$Bundle,
        [AllowNull()][string]$ServiceStatus,
        [Parameter(Mandatory)][string]$BundlePath
    )
    function ConvertTo-DoctorItem {
        param([string]$Section, [string]$Status, [string]$Text, [string[]]$Detail = @(), [string]$Next)
        [pscustomobject]@{ Section = $Section; Status = $Status; Text = $Text; Detail = $Detail; Next = $Next }
    }

    # sistem
    $sys = $Environment
    $s = 'sistem'
    if ($sys.IsWindows11) {
        $detail = @("build $($sys.OSBuild)")
        if ($sys.Architecture -eq 'x64') { $detail += 'x64' }
        ConvertTo-DoctorItem -Section $s -Status Ok -Text 'windows 11' -Detail $detail
    }
    else {
        ConvertTo-DoctorItem -Section $s -Status Warn -Text 'windows 10' -Detail "build $($sys.OSBuild)", 'doh sistem nggak didukung, pakai secure dns browser'
    }
    if ($sys.Architecture -eq 'arm64') {
        ConvertTo-DoctorItem -Section $s -Status Fail -Text 'arm64 nggak didukung' -Detail 'windivert di arm64 butuh testsigning'
    }
    elseif ($sys.Architecture -ne 'x64') {
        ConvertTo-DoctorItem -Section $s -Status Fail -Text "arsitektur $($sys.Architecture) nggak didukung" -Detail 'butuh windows x64'
    }
    if ($sys.IsAdmin) {
        ConvertTo-DoctorItem -Section $s -Status Info -Text 'jalan sebagai admin'
    }
    else {
        ConvertTo-DoctorItem -Section $s -Status Info -Text 'bukan admin' -Detail 'dns, probe, on, off, uninstall butuh elevated'
    }
    if ($sys.IsVirtualMachine) {
        ConvertTo-DoctorItem -Section $s -Status Warn -Text 'jalan di vm' -Detail $sys.VmModel.ToLowerInvariant(), 'trik paket biasanya gagal di nat vm'
    }
    else {
        ConvertTo-DoctorItem -Section $s -Status Ok -Text 'bukan vm'
    }
    if ($null -eq $sys.HvciEnabled) {
        ConvertTo-DoctorItem -Section $s -Status Info -Text 'memory integrity nggak kebaca'
    }
    elseif ($sys.HvciEnabled) {
        ConvertTo-DoctorItem -Section $s -Status Warn -Text 'memory integrity nyala' -Detail 'windivert belum tentu bisa load', "kalau gagal: a driver can't load on this device"
    }
    else {
        ConvertTo-DoctorItem -Section $s -Status Ok -Text 'memory integrity mati'
    }

    # software
    $s = 'software'
    if (@($Conflict).Count -eq 0) {
        ConvertTo-DoctorItem -Section $s -Status Ok -Text 'nggak ada software bentrok'
    }
    foreach ($item in $Conflict) {
        $state = if ($item.Running) { 'jalan' } else { 'berhenti' }
        $why = switch ($item.Kind) {
            'WinDivert' { 'cuma boleh satu stack windivert' }
            'Vpn' { 'matiin waktu probe' }
            default { 'bisa ganggu windivert' }
        }
        ConvertTo-DoctorItem -Section $s -Status Warn -Text $item.Label.ToLowerInvariant() -Detail "$($item.Source) $($item.Name) $state", $why
    }

    # bundle
    $s = 'bundle'
    if (-not $Bundle.Installed) {
        ConvertTo-DoctorItem -Section $s -Status Fail -Text 'bundle belum ada' -Next '.\zid.ps1 setup'
    }
    elseif (-not $Bundle.Ok) {
        ConvertTo-DoctorItem -Section $s -Status Fail -Text 'bundle nggak valid' -Detail @($Bundle.Problems) -Next '.\zid.ps1 setup'
    }
    else {
        $short = ([string]$Bundle.Commit).Substring(0, 7)
        $fileCount = @($Bundle.Files).Count
        ConvertTo-DoctorItem -Section $s -Status Ok -Text 'zapret-win-bundle' -Detail $short, "$fileCount file cocok", 'windivert signed'
    }
    if ($BundlePath -match '[^\x00-\x7F]') {
        ConvertTo-DoctorItem -Section $s -Status Warn -Text 'path bundle ada karakter non-ascii' -Detail 'pindahin repo ke path ascii'
    }

    # service
    $s = 'service'
    if ($ServiceStatus) {
        ConvertTo-DoctorItem -Section $s -Status Info -Text 'zapret-id' -Detail "status $($ServiceStatus.ToLowerInvariant())"
    }
    else {
        ConvertTo-DoctorItem -Section $s -Status Info -Text 'zapret-id belum terpasang'
    }
}

function Invoke-ZidDoctor {
    <#
    .SYNOPSIS
    Perintah `zid doctor`: kumpulin data, render checklist, kasih langkah berikutnya.
    #>
    [CmdletBinding()]
    param()
    $mode = Get-ZidUiMode
    $bundlePath = Get-ZidBundlePath
    $service = Get-Service -Name 'zapret-id' -ErrorAction SilentlyContinue
    $environment = Get-ZidEnvironment
    $report = @(Get-ZidDoctorReport -Environment $environment -Conflict @(Get-ZidConflict) `
            -Bundle (Test-ZidBundle -Path $bundlePath) -BundlePath $bundlePath `
            -ServiceStatus $(if ($service) { [string]$service.Status } else { $null }))

    Write-ZidReport -Item $report -Mode $mode

    $fail = @($report | Where-Object Status -EQ 'Fail')
    $warn = @($report | Where-Object Status -EQ 'Warn')
    $summary = if ($fail.Count) { 'Fail' } elseif ($warn.Count) { 'Warn' } else { 'Ok' }
    Write-ZidUi -Mode $mode -Segment @()
    Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status $summary -Text 'doctor' -Detail "$($fail.Count) gagal", "$($warn.Count) peringatan" -Mode $mode)
    Write-ZidLog -Command 'doctor' -Message ('{0} gagal, {1} peringatan: {2}' -f $fail.Count, $warn.Count, ((@($fail) + @($warn) | ForEach-Object Text) -join '; '))

    $next = @($fail | Where-Object Next | Select-Object -First 1)
    if ($next.Count) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Command $next[0].Next -Mode $mode)
    }
    elseif ($fail.Count -eq 0) {
        $command = if ($environment.IsWindows11) { '.\zid.ps1 dns on' } else { '.\zid.ps1 probe' }
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'lanjut, dari powershell admin' -Command $command -Mode $mode)
    }
}
