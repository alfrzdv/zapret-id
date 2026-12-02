# Service.ps1 -- service zapret-id + perintah on/off. Fase 5. Uninstall: Fase 6.
# Semua yang ngubah sistem butuh admin.
#
# Keputusan Fase 5 (disetujui Faris 2026-12-01):
#   1. Service jalanin winws dari SALINAN di %ProgramFiles%\zapret-id\zapret-winws\, bukan dari vendor\.
#      Service jalan sebagai LocalSystem, sedangkan vendor\ ada di Documents dan bisa ditulis program apa
#      pun yang jalan sebagai user. Kalau winws.exe / cygwin1.dll / WinDivert.dll di situ diganti, kode
#      penggantinya jalan sebagai SYSTEM waktu service start berikutnya. Program Files cuma bisa ditulis
#      admin. Isi zapret-winws\ disalin utuh (winws butuh windivert.filter\, cygwin1.dll di sebelahnya),
#      terus SHA-256 dicek ulang lawan bundle.lock.json. Lokasi ini sengaja NGGAK bisa diganti lewat env
#      var: env var user bisa diisi program lain, jadi celah yang sama kebuka lagi.
#   2. Service dibikin pakai New-Service, binPath diganti pakai Win32_Service.Change (CIM). sc.exe nggak
#      dipakai: PS 5.1 nggak nge-escape tanda kutip di dalam argumen program native, jadi
#      binPath= "\"...\" --hostlist=\"...\"" gampang rusak tanpa ketahuan.
#   3. binPath = "<winws.exe salinan>" + argumen langsung (ConvertTo-ZidCommandLine). SCM nyerahin string
#      ini ke parser argv Cygwin, sama kayak probe (dicek 2026-12-01, tests/Engine.Tests.ps1).
#   4. `off` = stop + startup Manual, biar bypass nggak nyala lagi sendiri pas reboot.
#      `on` = startup Automatic + start.
#   5. Ada stack WinDivert lain (service zapret/winws1/winws2/GoodbyeDPI, proses winws/goodbyedpi yang
#      bukan punya service zapret-id) -> berhenti dan kasih tau. NGGAK di-kill (CLAUDE.md 7).
#   6. Argumen dibangun ulang dari profil jaringan (Kind + Strategy), bukan dibaca dari
#      winws-args\<key>.txt (itu cuma catatan). --dry-run jalan sebelum service disentuh, pakai winws
#      vendor\ (hash-nya sama) dan argumen versi path vendor\, biar nggak bergantung ke salinan.
#   7. Description service nyimpen nama + key jaringan profilnya, biar `status` (Fase 6) bisa nunjukin
#      service lagi pakai profil jaringan mana tanpa file state tambahan.
#   8. Service jalan pakai profil jaringan waktu `on` dijalanin, termasuk sesudah reboot di jaringan lain.
#
# Keputusan Fase 7 (Faris minta "langsung fase tujuh sampe beres", 2026-12-02):
#   9. binPath dapet --nlm-filter=<nama jaringan profil>. Kata docs/windows.md zapret, filter ini nyalain winws
#      cuma selama jaringan NLM itu nyambung, matiin pas jaringannya ilang, terus nyalain lagi pas nyambung
#      balik. Jadi di jaringan lain winws diem sendiri, nggak perlu task SYSTEM yang nulis ulang service
#      tiap pindah jaringan. Task kayak gitu bakal baca profil dari %ProgramData% tanpa ada admin yang
#      nyalain, padahal user biasa bisa bikin file baru di sana. Nama jaringan sama kayak Get-ZidNetworkKey
#      (nama NLM, peka huruf besar/kecil). Nama yang ada koma nggak bisa (koma = pemisah daftar), jadi
#      filternya dilewatin + '!'. Batasan: satu service = satu jaringan. Kalau 2+ jaringan sama-sama butuh
#      bypass, `on` di jaringan kedua mindahin profil service ke sana. Upgrade kalau nanti perlu: satu service
#      per jaringan (zapret-id-<key>), cara yang disaranin docs zapret.
#
# USULAN Fase 6 / uninstall (nunggu Faris):
#   U1. Proses winws yang di-kill cuma yang path-nya di install root atau vendor\ zid
#       (Get-ZidOwnWinwsProcess). CLAUDE.md 7 nulis `taskkill /IM winws.exe /IM winws2.exe /F`, tapi itu
#       ikut matiin stack lain (Flowseal dkk), padahal keputusan 5 bilang stack lain nggak boleh di-kill.
#   U2. DNS: uninstall manggil Restore-ZidDnsState, jadi cuma jaringan yang lagi nyambung yang dibalikin.
#       Kalau backup masih punya jaringan lain, DohFlags + tabel DoH dibiarin, backup disimpen, dan user
#       dikasih tau harus nyambung ke mana terus `dns off`. Nulis langsung ke subkey jaringan lain tetap
#       nggak dipakai (perilaku Windows nggak terdokumentasi, CLAUDE.md 13).
#   U3. %ProgramData%\zapret-id (hostlist, profil, log, backup) NGGAK dihapus. Path-nya ditampilin.
#       %ProgramFiles%\zapret-id (salinan engine) dihapus.
#   U4. -RemoveDriver: stop + delete service WinDivert, WinDivert14, monkey yang ada. Nggak ada = normal
#       (WinDivert nggak permanen, CLAUDE.md 13). Ada stack lain yang jalan -> driver dilewatin + '!'.
#   U5. Semua lewat plan (ConvertTo-ZidUninstallPlan) + Invoke-ZidServiceAction, jadi -WhatIf nampilin
#       persis apa yang bakal dihapus. Kind baru: DeleteService, StopProcess, RemoveInstallRoot,
#       StopDriver, DeleteDriver.

Set-StrictMode -Version Latest

$script:ZidServiceName = 'zapret-id'
$script:ZidServiceDisplayName = 'zapret-id DPI bypass'

function Get-ZidInstallRoot {
    <#
    .SYNOPSIS
    Folder salinan engine buat service: %ProgramFiles%\zapret-id (keputusan 1).
    .NOTES
    Dari known folder, bukan $env:ProgramFiles: env var bisa diisi program lain.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Join-Path -Path ([Environment]::GetFolderPath('ProgramFiles')) -ChildPath 'zapret-id'
}

function ConvertTo-ZidServiceBinaryPath {
    <#
    .SYNOPSIS
    binPath service: "<winws.exe>" + argumen langsung. Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$WinwsPath,
        [Parameter(Mandatory)][string[]]$Argument
    )
    '"{0}" {1}' -f $WinwsPath, (ConvertTo-ZidCommandLine -Argument $Argument)
}

function ConvertTo-ZidNlmFilter {
    <#
    .SYNOPSIS
    Nama jaringan NLM -> '--nlm-filter=<nama>' (keputusan 9). Kosong / ada koma -> ''. Murni.
    .NOTES
    Koma itu pemisah daftar di winws, dan nggak ada cara escape-nya (docs/windows.md zapret). Nama
    ber-spasi di-quote ConvertTo-ZidCommandLine. Pencocokan nama di winws peka huruf besar/kecil.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$NetworkName
    )
    if (-not $NetworkName -or $NetworkName.Contains(',')) { return '' }
    "--nlm-filter=$NetworkName"
}

function ConvertFrom-ZidNlmFilter {
    <#
    .SYNOPSIS
    binPath service -> nama jaringan di --nlm-filter. Service versi lama (tanpa filter) -> ''. Murni.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$PathName
    )
    $match = [regex]::Match($PathName, '"--nlm-filter=([^"]*)"|--nlm-filter=(\S+)')
    if (-not $match.Success) { return '' }
    if ($match.Groups[1].Success) { $match.Groups[1].Value } else { $match.Groups[2].Value }
}

function Get-ZidServiceState {
    <#
    .SYNOPSIS
    State service zapret-id dari Win32_Service. Read-only, nggak butuh admin.
    .OUTPUTS
    [pscustomobject] Exists, State (Running|Stopped|...), StartMode (Auto|Manual|Disabled), PathName,
    ProcessId, Description
    #>
    [CmdletBinding()]
    param()
    $service = Get-CimInstance -ClassName Win32_Service -Filter "Name='$script:ZidServiceName'" -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if (-not $service) {
        return [pscustomobject]@{ Exists = $false; State = ''; StartMode = ''; PathName = ''; ProcessId = 0; Description = '' }
    }
    [pscustomobject]@{
        Exists      = $true
        State       = [string]$service.State
        StartMode   = [string]$service.StartMode
        PathName    = [string]$service.PathName
        ProcessId   = [int]$service.ProcessId
        Description = [string]$service.Description
    }
}

function Test-ZidEngineCopy {
    <#
    .SYNOPSIS
    Salinan engine di install root cocok sama lock (cuma entri zapret-winws/*)? Read-only.
    .OUTPUTS
    [pscustomobject] Ok, Problems
    #>
    [CmdletBinding()]
    param(
        [string]$Root = (Get-ZidInstallRoot),
        [object]$Lock = (Get-ZidBundleLock)
    )
    $problems = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($entry in @($Lock.files.PSObject.Properties | Where-Object { $_.Name -like 'zapret-winws/*' })) {
        $file = Join-Path -Path $Root -ChildPath ($entry.Name -replace '/', '\')
        $leaf = Split-Path -Leaf $file
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { $problems.Add("$leaf nggak ada"); continue }
        if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant() -ne [string]$entry.Value) {
            $problems.Add("$leaf hash beda")
        }
    }
    [pscustomobject]@{ Ok = $problems.Count -eq 0; Problems = $problems.ToArray() }
}

function ConvertTo-ZidServicePlan {
    <#
    .SYNOPSIS
    Plan `on`: state sekarang + binPath yang diinginkan -> daftar aksi { Kind, Target, Description, ... }. Murni.
    .NOTES
    Urutan: StopService (aktif DAN engine/binPath berubah; file engine kekunci selama jalan) -> CopyEngine ->
    CreateService | ChangeService -> SetStartAutomatic -> StartService. Udah sesuai semua -> plan kosong.
    State selain Stopped (Start Pending, Stop Pending, ...) dianggap aktif.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$State,
        [Parameter(Mandatory)][string]$BinaryPath,
        [Parameter(Mandatory)][string]$Description,
        [Parameter(Mandatory)][bool]$EngineCopyOk,
        [Parameter(Mandatory)][string]$BundlePath,
        [Parameter(Mandatory)][string]$InstallRoot
    )
    $target = "service $script:ZidServiceName"
    $exists = [bool]$State.Exists
    $active = $exists -and [string]$State.State -ne 'Stopped'
    $pathChanged = $exists -and [string]$State.PathName -cne $BinaryPath
    $descriptionChanged = $exists -and [string]$State.Description -cne $Description
    $restart = $active -and ($pathChanged -or -not $EngineCopyOk)

    if ($restart) {
        [pscustomobject]@{ Kind = 'StopService'; Target = $target; Description = 'stop dulu (engine / argumen berubah)' }
    }
    if (-not $EngineCopyOk) {
        $source = Join-Path -Path $BundlePath -ChildPath 'zapret-winws'
        $destination = Join-Path -Path $InstallRoot -ChildPath 'zapret-winws'
        [pscustomobject]@{
            Kind = 'CopyEngine'; Target = $destination; Description = "salin engine dari $source + cek hash"
            Source = $source; Destination = $destination
        }
    }
    if (-not $exists) {
        [pscustomobject]@{
            Kind = 'CreateService'; Target = $target; Description = 'pasang service (startup otomatis)'
            BinaryPath = $BinaryPath; ServiceDescription = $Description
        }
    }
    elseif ($pathChanged -or $descriptionChanged) {
        $what = if ($pathChanged) { 'ganti binPath + description' } else { 'ganti description' }
        [pscustomobject]@{
            Kind = 'ChangeService'; Target = $target; Description = $what
            BinaryPath = $BinaryPath; ServiceDescription = $Description
        }
    }
    if ($exists -and [string]$State.StartMode -ne 'Auto') {
        [pscustomobject]@{ Kind = 'SetStartAutomatic'; Target = $target; Description = 'startup otomatis' }
    }
    if ($restart -or -not $active) {
        [pscustomobject]@{ Kind = 'StartService'; Target = $target; Description = 'start' }
    }
}

function ConvertTo-ZidServiceStopPlan {
    <#
    .SYNOPSIS
    Plan `off`: StopService kalau aktif, SetStartManual kalau startup Auto. Belum ada -> kosong. Murni.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$State
    )
    if (-not $State.Exists) { return }
    $target = "service $script:ZidServiceName"
    if ([string]$State.State -ne 'Stopped') {
        [pscustomobject]@{ Kind = 'StopService'; Target = $target; Description = 'stop' }
    }
    if ([string]$State.StartMode -eq 'Auto') {
        [pscustomobject]@{ Kind = 'SetStartManual'; Target = $target; Description = 'startup manual (nggak nyala sendiri pas reboot)' }
    }
}

function Invoke-ZidServiceAction {
    <#
    .SYNOPSIS
    Eksekusi plan service. Tiap aksi lewat ShouldProcess + Write-ZidLog, pola sama kayak Invoke-ZidDnsAction.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Action,
        [string]$Command = 'on'
    )
    foreach ($item in $Action) {
        if (-not $PSCmdlet.ShouldProcess($item.Target, $item.Description)) { continue }
        switch ($item.Kind) {
            'StopService' { Stop-ZidService -Confirm:$false }
            'CopyEngine' { Copy-ZidEngine -Source $item.Source -Destination $item.Destination -Confirm:$false }
            'CreateService' { Install-ZidService -BinaryPath $item.BinaryPath -Description $item.ServiceDescription -Confirm:$false }
            'ChangeService' { Install-ZidService -BinaryPath $item.BinaryPath -Description $item.ServiceDescription -Confirm:$false }
            'SetStartAutomatic' { Set-Service -Name $script:ZidServiceName -StartupType Automatic -ErrorAction Stop }
            'SetStartManual' { Set-Service -Name $script:ZidServiceName -StartupType Manual -ErrorAction Stop }
            'StartService' { Start-ZidService -Confirm:$false }
            # Aksi uninstall (Fase 6, U5).
            'StopProcess' { Stop-Process -Id $item.Id -Force -ErrorAction SilentlyContinue }
            'DeleteService' { Remove-ZidService -Confirm:$false }
            'RemoveInstallRoot' { Remove-Item -LiteralPath $item.Path -Recurse -Force -ErrorAction Stop }
            'StopDriver' {
                # Driver yang nolak di-stop tetap dihapus di langkah berikutnya, terus ilang sesudah reboot.
                $result = Invoke-ZidSc -Argument 'stop', $item.Name
                if (@(0, 1060, 1062) -notcontains $result.ExitCode) {
                    Write-ZidLog -Level Warn -Command $Command -Message ('sc.exe stop {0} gagal ({1}): {2}' -f $item.Name, $result.ExitCode, $result.Output)
                }
            }
            'DeleteDriver' {
                $result = Invoke-ZidSc -Argument 'delete', $item.Name
                if (@(0, 1060, 1072) -notcontains $result.ExitCode) {
                    throw ('sc.exe delete {0} gagal ({1}): {2}' -f $item.Name, $result.ExitCode, $result.Output)
                }
            }
            default { throw "aksi service nggak dikenal: $($item.Kind)" }
        }
        Write-ZidLog -Command $Command -Message ('{0} {1}: {2}' -f $item.Kind, $item.Target, $item.Description)
    }
}

function Copy-ZidEngine {
    <#
    .SYNOPSIS
    Salin zapret-winws\ dari vendor ke install root per file, terus cek hash lawan lock.
    .NOTES
    File yang isinya udah sama dilewatin. WinDivert64.sys yang lagi di-load kernel (driver WinDivert nggak
    unload sendiri sesudah winws mati) nggak bisa ditimpa atau dihapus. Kalau foldernya dihapus dulu,
    salinan bakal ketinggalan setengah kehapus.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        [object]$Lock = (Get-ZidBundleLock)
    )
    # Jaga-jaga biar data rusak nggak bikin zid nulis ke folder lain.
    if ($Destination -notmatch '\\zapret-id\\zapret-winws$') { throw "tujuan salinan engine nggak wajar: $Destination" }
    if (-not $PSCmdlet.ShouldProcess($Destination, "salin engine dari $Source")) { return }
    $sourceRoot = (Resolve-Path -LiteralPath $Source).ProviderPath.TrimEnd('\')
    foreach ($file in @(Get-ChildItem -LiteralPath $sourceRoot -Recurse -File)) {
        $target = Join-Path -Path $Destination -ChildPath $file.FullName.Substring($sourceRoot.Length + 1)
        if (Test-Path -LiteralPath $target -PathType Leaf) {
            $same = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -eq (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
            if ($same) { continue }
        }
        $directory = Split-Path -Parent $target
        if (-not (Test-Path -LiteralPath $directory)) { [void](New-Item -ItemType Directory -Path $directory -Force) }
        Copy-Item -LiteralPath $file.FullName -Destination $target -Force
    }
    $check = Test-ZidEngineCopy -Root (Split-Path -Parent $Destination) -Lock $Lock
    if (-not $check.Ok) { throw "salinan engine nggak cocok sama lock: $($check.Problems -join ', ')" }
}

function Install-ZidService {
    <#
    .SYNOPSIS
    Bikin service zapret-id (New-Service) atau ganti binPath/description-nya (Win32_Service.Change). Idempoten.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$BinaryPath,
        [Parameter(Mandatory)][string]$Description
    )
    $state = Get-ZidServiceState
    $what = if ($state.Exists) { 'ganti binPath + description' } else { 'pasang (startup otomatis)' }
    if (-not $PSCmdlet.ShouldProcess("service $script:ZidServiceName", $what)) { return }
    if (-not $state.Exists) {
        [void](New-Service -Name $script:ZidServiceName -BinaryPathName $BinaryPath -DisplayName $script:ZidServiceDisplayName `
                -Description $Description -StartupType Automatic -ErrorAction Stop)
        return
    }
    if ($state.PathName -cne $BinaryPath) {
        # Parameter Change yang nggak dikirim = nggak diubah. Gagal dilaporin lewat ReturnValue, bukan exception.
        # Query nggak nemu service -> hasil kosong, jadi itu juga gagal (bukan [int]$null = 0).
        $result = @(Invoke-CimMethod -Query "SELECT * FROM Win32_Service WHERE Name='$script:ZidServiceName'" -MethodName 'Change' `
                -Arguments @{ PathName = $BinaryPath } -ErrorAction Stop)
        if ($result.Count -ne 1 -or [int]$result[0].ReturnValue -ne 0) {
            $code = if ($result.Count) { $result[0].ReturnValue } else { 'service nggak ketemu' }
            throw "Win32_Service.Change gagal, kode $code"
        }
    }
    if ($state.Description -cne $Description) {
        Set-Service -Name $script:ZidServiceName -Description $Description -ErrorAction Stop
    }
}

function Get-ZidServiceEvent {
    <#
    .SYNOPSIS
    Pesan event log Service Control Manager terbaru soal zapret-id sejak -Since, atau $null. Read-only.
    .NOTES
    Service nggak punya stdout, jadi pesan winws sendiri nggak kebaca dari sini. probe yang nampilin.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][datetime]$Since
    )
    $filter = @{ LogName = 'System'; ProviderName = 'Service Control Manager'; StartTime = $Since }
    $events = @(Get-WinEvent -FilterHashtable $filter -MaxEvents 20 -ErrorAction SilentlyContinue |
            Where-Object { [string]$_.Message -match [regex]::Escape($script:ZidServiceName) })
    if ($events.Count) { return ([string]$events[0].Message -replace '\s+', ' ').Trim() }
    $null
}

function Start-ZidService {
    <#
    .SYNOPSIS
    Start service, terus cek beberapa detik kemudian masih Running. Gagal -> throw + pesan event log.
    .NOTES
    winws yang gagal (argumen, driver) langsung keluar, jadi service bisa sempat Running lalu Stopped.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [ValidateRange(0, 30)][int]$SettleSeconds = 3
    )
    if (-not $PSCmdlet.ShouldProcess("service $script:ZidServiceName", 'start')) { return }
    $since = (Get-Date).AddSeconds(-1)
    $failure = $null
    try {
        Start-Service -Name $script:ZidServiceName -ErrorAction Stop
    }
    catch {
        $failure = $_.Exception.Message
    }
    if (-not $failure) {
        Start-Sleep -Seconds $SettleSeconds
        $state = Get-ZidServiceState
        if ($state.State -ne 'Running') { $failure = "berhenti sendiri (state $($state.State.ToLowerInvariant()))" }
    }
    if ($failure) {
        $eventText = Get-ZidServiceEvent -Since $since
        $suffix = if ($eventText) { " | event log: $eventText" } else { '' }
        throw "service $script:ZidServiceName gagal jalan: $failure$suffix"
    }
}

function Stop-ZidService {
    <#
    .SYNOPSIS
    Stop service, tunggu Stopped. Udah Stopped / belum ada -> nggak ngapa-ngapain.
    .NOTES
    Lewat batas waktu -> kill PID milik service ini aja (Win32_Service.ProcessId), bukan semua winws.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [ValidateRange(1, 60)][int]$TimeoutSeconds = 10
    )
    $state = Get-ZidServiceState
    if (-not $state.Exists -or $state.State -eq 'Stopped') { return }
    if (-not $PSCmdlet.ShouldProcess("service $script:ZidServiceName", 'stop')) { return }
    $controller = Get-Service -Name $script:ZidServiceName -ErrorAction Stop
    try {
        if ($state.State -ne 'Stop Pending') { $controller.Stop() }
        $controller.WaitForStatus('Stopped', [TimeSpan]::FromSeconds($TimeoutSeconds))
    }
    catch {
        if ($state.ProcessId) { Stop-Process -Id $state.ProcessId -Force -ErrorAction SilentlyContinue }
        Write-ZidLog -Level Warn -Command 'service' -Message ('stop gagal / lewat {0} detik, PID {1} di-kill: {2}' -f $TimeoutSeconds, $state.ProcessId, $_.Exception.Message)
    }
}

function Remove-ZidService {
    <#
    .SYNOPSIS
    sc.exe delete zapret-id, terus tunggu service-nya beneran hilang. Belum ada -> nggak ngapa-ngapain. Fase 6.
    .NOTES
    Harus udah Stopped (Stop-ZidService duluan, urutan diatur plan). sc.exe aman di sini: argumennya
    cuma nama service, nggak ada tanda kutip (beda sama create/config, keputusan 2). Service yang lagi
    dibuka program lain (services.msc) cuma ditandain hapus (1072) -> tunggu maks TimeoutSeconds, terus
    warning di log. Kode sc.exe: 1060 = nggak ada, 1072 = udah ditandain hapus.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [ValidateRange(1, 30)][int]$TimeoutSeconds = 5
    )
    if (-not (Get-ZidServiceState).Exists) { return }
    if (-not $PSCmdlet.ShouldProcess("service $script:ZidServiceName", 'hapus')) { return }
    $result = Invoke-ZidSc -Argument 'delete', $script:ZidServiceName
    if (@(0, 1060, 1072) -notcontains $result.ExitCode) {
        throw ('sc.exe delete {0} gagal ({1}): {2}' -f $script:ZidServiceName, $result.ExitCode, $result.Output)
    }
    for ($i = 0; $i -lt $TimeoutSeconds * 4; $i++) {
        if (-not (Get-ZidServiceState).Exists) { return }
        Start-Sleep -Milliseconds 250
    }
    Write-ZidLog -Level Warn -Command 'service' -Message ('service {0} ditandain hapus tapi masih kedaftar sesudah {1} detik (services.msc kebuka?), ilang sesudah ditutup / reboot' -f $script:ZidServiceName, $TimeoutSeconds)
}

function Invoke-ZidSc {
    <#
    .SYNOPSIS
    Jalanin sc.exe System32 -> ExitCode + Output. Dipisah biar bisa di-mock.
    .NOTES
    Cuma buat argumen tanpa tanda kutip (stop/delete + nama service), lihat keputusan 2. Path dari known
    folder, bukan $env:SystemRoot (alasan sama kayak Get-ZidInstallRoot).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Argument
    )
    $exe = Join-Path -Path ([Environment]::GetFolderPath('System')) -ChildPath 'sc.exe'
    $output = & $exe @Argument | Out-String
    [pscustomobject]@{ ExitCode = [int]$LASTEXITCODE; Output = $output.Trim() }
}

function Get-ZidOwnWinwsProcess {
    <#
    .SYNOPSIS
    Proses winws/winws2 yang exe-nya di install root atau vendor\ zid (usulan U1). Read-only.
    .OUTPUTS
    [pscustomobject[]] Id, Name, Path
    .NOTES
    Proses yang path-nya nggak kebaca (punya user lain, akses ditolak) dianggap BUKAN punya zid.
    Root dikasih '\' di ujung, biar 'zapret-id-palsu\' nggak dianggap di dalam 'zapret-id'.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Root
    )
    $prefixes = @($Root | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') + '\' })
    foreach ($process in @(Get-Process -Name 'winws', 'winws2' -ErrorAction SilentlyContinue)) {
        $path = [string]$process.Path
        if (-not $path) { continue }
        $mine = @($prefixes | Where-Object { $path.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
        if ($mine) { [pscustomobject]@{ Id = [int]$process.Id; Name = [string]$process.Name; Path = $path } }
    }
}

function Get-ZidDriverServiceState {
    <#
    .SYNOPSIS
    Service driver WinDivert yang kedaftar: WinDivert, WinDivert14, monkey (usulan U4). Read-only.
    .OUTPUTS
    [pscustomobject[]] Name, State. Yang nggak kedaftar nggak ikut.
    .NOTES
    Win32_SystemDriver, bukan Get-Service: Get-Service di PS 5.1 nggak ngedaftar driver kernel.
    #>
    [CmdletBinding()]
    param()
    $filter = "Name='WinDivert' OR Name='WinDivert14' OR Name='monkey'"
    foreach ($driver in @(Get-CimInstance -ClassName Win32_SystemDriver -Filter $filter -ErrorAction SilentlyContinue)) {
        if ($driver) { [pscustomobject]@{ Name = [string]$driver.Name; State = [string]$driver.State } }
    }
}

function ConvertTo-ZidUninstallPlan {
    <#
    .SYNOPSIS
    Plan uninstall bagian service/engine/driver (DNS terpisah, lewat Restore-ZidDnsState). Murni.
    .NOTES
    Urutan: StopService -> StopProcess (winws zid yang nyisa, biar file engine nggak kekunci) ->
    DeleteService -> RemoveInstallRoot -> [StopDriver yang jalan -> DeleteDriver, kalau -RemoveDriver dan
    nggak ada stack lain (U4)]. Yang udah bersih nggak masuk plan, jadi uninstall kedua kalinya ngasih
    plan kosong (idempoten).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$State,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$OwnProcess,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$DriverService,
        [Parameter(Mandatory)][string]$InstallRoot,
        [bool]$InstallRootExists,
        [bool]$RemoveDriver,
        # Stack WinDivert lain lagi jalan (Get-ZidConflict) -> driver nggak disentuh.
        [bool]$OtherStack
    )
    $target = "service $script:ZidServiceName"
    if ($State.Exists -and $State.State -ne 'Stopped') {
        [pscustomobject]@{ Kind = 'StopService'; Target = $target; Description = 'stop' }
    }
    foreach ($process in $OwnProcess) {
        [pscustomobject]@{
            Kind = 'StopProcess'; Target = "proses $($process.Name) ($($process.Id))"
            Description = 'kill winws punya zid yang nyisa'; Id = [int]$process.Id
        }
    }
    if ($State.Exists) {
        [pscustomobject]@{ Kind = 'DeleteService'; Target = $target; Description = 'hapus service' }
    }
    if ($InstallRootExists) {
        [pscustomobject]@{ Kind = 'RemoveInstallRoot'; Target = $InstallRoot; Description = 'hapus salinan engine'; Path = $InstallRoot }
    }
    if (-not $RemoveDriver -or $OtherStack) { return }
    foreach ($driver in $DriverService) {
        if ($driver.State -ne 'Stopped') {
            [pscustomobject]@{ Kind = 'StopDriver'; Target = "driver $($driver.Name)"; Description = 'stop driver'; Name = $driver.Name }
        }
    }
    foreach ($driver in $DriverService) {
        [pscustomobject]@{ Kind = 'DeleteDriver'; Target = "driver $($driver.Name)"; Description = 'hapus service driver'; Name = $driver.Name }
    }
}

function Enable-ZidBypass {
    <#
    .SYNOPSIS
    Perintah `zid on`: pasang/start service pakai profil jaringan sekarang.
    .NOTES
    Semua pengecekan + --dry-run jalan sebelum service disentuh. Verifikasi gagal sesudah service jalan ->
    service dibiarin (jalan sesuai permintaan), saran probe ulang. Nggak ada rollback otomatis.
    -WinwsLog masang --debug=@<data>\logs\winws-debug.log: nyatet tiap koneksi yang di-desync, buat
    ngebuktiin service beneran kerja. Log-nya cepet gede, jadi `on` tanpa -WinwsLog nyabut lagi.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [switch]$WinwsLog
    )
    $mode = Get-ZidUiMode
    $whatIf = [bool]$WhatIfPreference
    function Write-Line([string]$Status, [string]$Text, [string[]]$Detail = @()) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status $Status -Text $Text -Detail $Detail -Mode $mode)
    }
    function Write-Next([string]$Label, [string]$Command) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label $Label -Command $Command -Mode $mode)
    }
    function Exit-OnFail([string]$Text, [string[]]$Detail = @(), [string]$Label = 'lanjut', [string]$Next) {
        Write-Line -Status Fail -Text $Text -Detail $Detail
        if ($Next) { Write-Next -Label $Label -Command $Next }
        Exit-ZidCommand -Message ((@($Text) + $Detail) -join ' | ')
    }

    # 1. Profil jaringan.
    $network = Get-ZidNetworkKey
    Write-Line -Status Info -Text "jaringan $($network.Name)" -Detail "key $($network.Key)"
    $networkProfile = Get-ZidNetworkProfile -NetworkKey $network.Key
    if (-not $networkProfile) {
        Exit-OnFail -Text 'belum ada profil buat jaringan ini' -Label 'cari strategi dulu' -Next '.\zid.ps1 probe'
    }
    $state = Get-ZidServiceState
    if (-not $networkProfile.needBypass) {
        Write-Line -Status Ok -Text 'jaringan ini nggak butuh bypass' -Detail "profil $($networkProfile.source)"
        if ($state.Exists -and $state.State -ne 'Stopped') {
            # Service yang dikunci ke jaringan lain (keputusan 9) diem sendiri di sini, nggak perlu dimatiin.
            $lockedTo = ConvertFrom-ZidNlmFilter -PathName ([string]$state.PathName)
            if ($lockedTo -and $lockedTo -ne $network.Name) {
                Write-Line -Status Info -Text "service cuma aktif di jaringan $lockedTo" -Detail 'di sini winws diem sendiri'
            }
            else {
                Write-Line -Status Warn -Text 'service zapret-id masih jalan' -Detail $state.Description
                Write-Next -Label 'matiin' -Command '.\zid.ps1 off'
            }
        }
        return
    }

    # 2. Hostlist.
    $hostlist = Get-ZidHostlistPath
    $listed = @()
    if (Test-Path -LiteralPath $hostlist -PathType Leaf) {
        $listed = @(ConvertFrom-ZidHostlist -Content (Get-Content -LiteralPath $hostlist -Raw -Encoding UTF8))
    }
    if (-not $listed.Count) {
        Exit-OnFail -Text 'hostlist kosong' -Detail $hostlist, 'winws cuma aktif buat domain di sini, satu per baris' `
            -Label 'isi dulu' -Next "notepad `"$hostlist`""
    }
    $domains = @(@($networkProfile.domains) | Where-Object { $_ })
    $missing = @($domains | Where-Object { $listed -notcontains $_ })
    if ($missing.Count) {
        Write-Line -Status Warn -Text 'domain uji profil nggak ada di hostlist' -Detail ($missing -join ', '), 'bypass nggak berlaku buat domain itu'
    }

    # 3. Bundle (sumber salinan engine).
    $bundle = Get-ZidBundlePath
    $check = Test-ZidBundle -Path $bundle
    if (-not $check.Ok) {
        Exit-OnFail -Text 'bundle nggak valid' -Detail @($check.Problems) -Next '.\zid.ps1 setup'
    }

    # 4. Stack WinDivert lain (winws service zapret-id sendiri udah dikecualiin).
    $conflict = @(Get-ZidConflict)
    $stack = @($conflict | Where-Object { $_.Kind -eq 'WinDivert' -and $_.Running })
    if ($stack.Count) {
        $names = @($stack | ForEach-Object {
                if ($_.Source -eq 'proses' -and $_.ProcessId) { '{0} (pid {1})' -f $_.Name, $_.ProcessId } else { $_.Name }
            })
        Exit-OnFail -Text 'stack windivert lain jalan' -Detail ($names -join ', '), 'cuma boleh satu stack' `
            -Label 'matiin dulu itu, terus ulang' -Next '.\zid.ps1 on'
    }
    $vpn = @($conflict | Where-Object { $_.Kind -eq 'Vpn' -and $_.Running })
    if ($vpn.Count) {
        Write-Line -Status Warn -Text 'service vpn jalan' -Detail (@($vpn | ForEach-Object { $_.Name }) -join ', '), 'kalau lagi connect, trafik nggak lewat winws'
    }

    # 5. TCP timestamps (nggak diubah otomatis).
    if ($networkProfile.usesTs) {
        $timestamps = Get-ZidTcpTimestamp
        if ($timestamps -ne 'enabled') {
            Write-Line -Status Warn -Text 'strategi butuh tcp timestamps' -Detail "sekarang $timestamps", 'netsh interface tcp set global timestamps=enabled'
        }
    }

    # 6. Argumen + --dry-run, sebelum service disentuh.
    $profiles = @($networkProfile.profiles)
    $fakeDirectory = Join-Path -Path (Get-ZidDataRoot) -ChildPath 'fake'
    $installRoot = Get-ZidInstallRoot
    $vendorArgs = ConvertTo-ZidWinwsArgument -WinwsProfile $profiles -HostlistPath $hostlist -BundlePath $bundle -FakeDirectory $fakeDirectory
    $serviceArgs = ConvertTo-ZidWinwsArgument -WinwsProfile $profiles -HostlistPath $hostlist -BundlePath $installRoot -FakeDirectory $fakeDirectory
    # Keputusan 9: winws cuma aktif di jaringan profil ini. Habis --comment, ikut dicek --dry-run.
    $nlmFilter = ConvertTo-ZidNlmFilter -NetworkName $network.Name
    if ($nlmFilter) {
        foreach ($converted in $vendorArgs, $serviceArgs) {
            $list = @($converted.Arguments)
            $converted.Arguments = @($list[0], $nlmFilter) + @($list | Select-Object -Skip 1)
        }
    }
    else {
        Write-Line -Status Warn -Text 'nama jaringan ada koma' -Detail $network.Name, 'winws nggak bisa dikunci ke jaringan ini', 'service aktif di semua jaringan'
    }
    if ($WinwsLog) {
        $debugLog = Join-Path -Path (Get-ZidDataRoot) -ChildPath 'logs\winws-debug.log'
        $debugOption = if ($debugLog -match '\s') { '--debug=@"{0}"' -f $debugLog } else { '--debug=@' + $debugLog }
        # Ditaruh habis --comment, sebelum profil pertama. Ikut dicek --dry-run.
        foreach ($converted in $vendorArgs, $serviceArgs) {
            $list = @($converted.Arguments)
            $converted.Arguments = @($list[0], $debugOption) + @($list | Select-Object -Skip 1)
        }
        Write-Line -Status Warn -Text 'log debug winws nyala' -Detail $debugLog, 'nyatet tiap koneksi, cepet gede', 'cabut: .\zid.ps1 on (tanpa -WinwsLog)'
    }
    foreach ($fake in @($vendorArgs.FakeFiles)) {
        if (Test-Path -LiteralPath $fake.Destination -PathType Leaf) { continue }
        if ($PSCmdlet.ShouldProcess($fake.Destination, 'salin fake payload')) {
            [void](New-Item -ItemType Directory -Path (Split-Path -Parent $fake.Destination) -Force)
            Copy-Item -LiteralPath $fake.Source -Destination $fake.Destination -Force
        }
    }
    if (Test-ZidAdmin) {
        $dry = Test-ZidEngineArgument -Argument $vendorArgs.Arguments -WinwsPath (Get-ZidWinwsPath -BundlePath $bundle)
        if (-not $dry.Ok) {
            Exit-OnFail -Text 'argumen ditolak --dry-run' -Detail $dry.Output -Label 'service nggak diubah. cari strategi ulang' -Next '.\zid.ps1 probe'
        }
        Write-Line -Status Ok -Text 'argumen lolos --dry-run' -Detail $networkProfile.source
    }
    else {
        Write-Line -Status Info -Text '--dry-run dilewatin' -Detail 'butuh admin'
    }

    # 7. Plan service.
    $binaryPath = ConvertTo-ZidServiceBinaryPath -WinwsPath (Get-ZidWinwsPath -BundlePath $installRoot) -Argument $serviceArgs.Arguments
    $description = 'zapret-id: winws pakai profil jaringan {0} ({1}), {2}' -f $network.Name, $network.Key, $networkProfile.source
    $copy = Test-ZidEngineCopy -Root $installRoot
    $plan = @(ConvertTo-ZidServicePlan -State $state -BinaryPath $binaryPath -Description $description `
            -EngineCopyOk $copy.Ok -BundlePath $bundle -InstallRoot $installRoot)
    if (-not $plan.Count) {
        Write-Line -Status Ok -Text 'service udah jalan pakai profil ini'
    }
    else {
        try {
            Invoke-ZidServiceAction -Action $plan -Command 'on' -WhatIf:$whatIf
        }
        catch {
            Exit-OnFail -Text 'service gagal dipasang / dijalanin' -Detail $_.Exception.Message `
                -Label 'liat pesan winws langsung' -Next '.\zid.ps1 probe'
        }
        if ($whatIf) { return }
        Write-Line -Status Ok -Text 'service jalan' -Detail $networkProfile.source, "startup otomatis"
        Write-ZidLog -Command 'on' -Message "service jalan: $description"
    }

    # 8. Verifikasi.
    $verify = @($domains | Where-Object { $listed -contains $_ })
    if (-not $verify.Count) { $verify = @($listed | Select-Object -First 3) }
    # Semua percobaan dijalanin: angka x/10 nunjukin seberapa sering tembus (DPI bisa bocor tanpa bypass).
    $sites = @($verify | ForEach-Object { Test-ZidSite -Domain $_ -Attempts $script:ZidSiteAttempts -AllAttempts })
    foreach ($site in $sites) {
        $status = if ($site.Status -eq 'OK') { 'Ok' } else { 'Fail' }
        Write-Line -Status $status -Text $site.Domain -Detail $site.Status, ('{0}/{1} ok' -f $site.Ok, $site.Attempts), $site.Detail
    }
    Write-ZidLog -Command 'on' -Message ('verifikasi: {0}' -f (ConvertTo-ZidSiteSummary -Site $sites))
    if (@($sites | Where-Object Status -EQ 'DNS_BLOCKED').Count) {
        Write-Next -Label 'dns masih diblok, nyalain doh' -Command '.\zid.ps1 dns on'
    }
    elseif (@($sites | Where-Object Status -NE 'OK').Count) {
        Write-Line -Status Warn -Text 'service tetap jalan, tapi strateginya mungkin udah basi'
        Write-Next -Label 'cari strategi ulang' -Command '.\zid.ps1 probe'
    }

    # 9. Pengingat.
    if ($nlmFilter) {
        Write-Line -Status Info -Text "service cuma aktif di jaringan $($network.Name)" -Detail 'di jaringan lain winws diem sendiri', 'ikut nyala pas boot'
        Write-Line -Status Info -Text 'jaringan lain juga butuh bypass?' -Detail 'probe + on di sana, profil service pindah ke jaringan itu'
    }
    else {
        Write-Line -Status Info -Text 'service ikut nyala pas boot pakai profil ini' -Detail 'pindah jaringan: jalanin .\zid.ps1 on lagi'
    }
    Write-Line -Status Info -Text 'browser masih gagal?' -Detail 'secure dns browser harus nyala (petunjuknya di dns on)', 'coba matiin quic: edge://flags/#enable-quic'
    Write-Next -Label 'matiin' -Command '.\zid.ps1 off'
}

function Disable-ZidBypass {
    <#
    .SYNOPSIS
    Perintah `zid off`: stop service + startup Manual (keputusan 4). DNS nggak disentuh.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '',
        Justification = 'Nerusin -WhatIf ke Invoke-ZidServiceAction, yang manggil ShouldProcess per aksi.')]
    [CmdletBinding(SupportsShouldProcess)]
    param()
    $mode = Get-ZidUiMode
    $whatIf = [bool]$WhatIfPreference
    function Write-Line([string]$Status, [string]$Text, [string[]]$Detail = @()) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status $Status -Text $Text -Detail $Detail -Mode $mode)
    }

    $state = Get-ZidServiceState
    if (-not $state.Exists) {
        Write-Line -Status Ok -Text 'service zapret-id belum pernah dipasang' -Detail 'nggak ada yang dimatiin'
        return
    }
    $plan = @(ConvertTo-ZidServiceStopPlan -State $state)
    if (-not $plan.Count) {
        Write-Line -Status Ok -Text 'bypass udah mati' -Detail "startup $($state.StartMode.ToLowerInvariant())"
    }
    else {
        try {
            Invoke-ZidServiceAction -Action $plan -Command 'off' -WhatIf:$whatIf
        }
        catch {
            Write-Line -Status Fail -Text 'service gagal dimatiin' -Detail $_.Exception.Message
            Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'cek manual' -Command 'Get-Service zapret-id' -Mode $mode)
            Exit-ZidCommand -Message "service gagal dimatiin: $($_.Exception.Message)"
        }
        if ($whatIf) { return }
        Write-Line -Status Ok -Text 'bypass mati' -Detail 'service distop', 'nggak nyala sendiri pas reboot'
    }
    Write-Line -Status Info -Text 'dns nggak disentuh' -Detail 'doh tetap nyala kalau sebelumnya dns on'
    Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'balikin dns juga' -Command '.\zid.ps1 dns off' -Mode $mode)
    Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'nyalain lagi' -Command '.\zid.ps1 on' -Mode $mode)
}

function Uninstall-ZidAll {
    <#
    .SYNOPSIS
    Perintah `zid uninstall`: off + hapus service + dns off + opsional hapus driver WinDivert.
    .NOTES
    Usulan U1-U5 (disetujui Faris 2026-12-02). Cek admin di zid.ps1. Urutan: baca state -> plan
    service/engine/driver -> jalanin -> DNS (tetap jalan walau langkah service gagal, biar DNS nggak
    ketinggalan) -> ringkasan. Plan kosong + nggak ada backup DNS -> "udah bersih".
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '',
        Justification = 'Nerusin -WhatIf ke Invoke-ZidServiceAction dan Restore-ZidDnsState, yang manggil ShouldProcess per aksi.')]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [switch]$RemoveDriver
    )
    $mode = Get-ZidUiMode
    $whatIf = [bool]$WhatIfPreference
    function Write-Line([string]$Status, [string]$Text, [string[]]$Detail = @()) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status $Status -Text $Text -Detail @($Detail | Where-Object { $_ }) -Mode $mode)
    }
    function Write-Next([string]$Label, [string]$Command) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label $Label -Command $Command -Mode $mode)
    }
    function Get-NetworkLabel([object]$Entry) {
        $property = $Entry.PSObject.Properties['NetworkName']
        if ($property -and $property.Value) { [string]$property.Value } else { [string]$Entry.InterfaceAlias }
    }

    # 1. State.
    $state = Get-ZidServiceState
    $installRoot = Get-ZidInstallRoot
    $own = @(Get-ZidOwnWinwsProcess -Root $installRoot, (Get-ZidBundlePath))
    $ownIds = @($own | ForEach-Object { $_.Id })
    # winws punya zid yang nyisa bakal di-kill, jadi bukan "stack lain".
    $stack = @(Get-ZidConflict | Where-Object {
            $_.Kind -eq 'WinDivert' -and $_.Running -and -not ($_.Source -eq 'proses' -and $ownIds -contains $_.ProcessId)
        })
    $drivers = @(Get-ZidDriverServiceState)
    $plan = @(ConvertTo-ZidUninstallPlan -State $state -OwnProcess $own -DriverService $drivers -InstallRoot $installRoot `
            -InstallRootExists (Test-Path -LiteralPath $installRoot) -RemoveDriver ([bool]$RemoveDriver) -OtherStack ($stack.Count -gt 0))
    $kinds = @($plan | ForEach-Object { $_.Kind })
    $backup = Get-ZidDnsBackup
    $browserBackup = Get-ZidBrowserBackup
    $dataRoot = Get-ZidDataRoot

    if (-not $plan.Count -and -not $backup -and -not $browserBackup) {
        Write-Line -Status Ok -Text 'udah bersih' -Detail 'service, engine, dns, dan policy browser zid nggak ada'
        Write-Line -Status Info -Text 'data disimpen' -Detail $dataRoot, 'hapus manual kalau udah nggak perlu'
        return
    }
    if ($RemoveDriver -and $stack.Count) {
        Write-Line -Status Warn -Text 'driver windivert nggak dihapus' -Detail (@($stack | ForEach-Object { $_.Name }) -join ', '), 'masih dipakai stack lain'
    }
    elseif ($RemoveDriver -and -not $drivers.Count) {
        Write-Line -Status Info -Text 'service driver windivert udah nggak kedaftar' -Detail 'nggak ada yang dihapus'
    }

    # 2. Service, engine, driver.
    $failed = New-Object -TypeName 'System.Collections.Generic.List[string]'
    if ($plan.Count) {
        $ok = $true
        try {
            Invoke-ZidServiceAction -Action $plan -Command 'uninstall' -WhatIf:$whatIf
        }
        catch {
            $ok = $false
            $failed.Add("service/engine: $($_.Exception.Message)")
            Write-Line -Status Fail -Text 'service/engine gagal dihapus' -Detail $_.Exception.Message
        }
        if ($ok -and -not $whatIf) {
            if ($kinds -contains 'DeleteService') {
                if ((Get-ZidServiceState).Exists) {
                    Write-Line -Status Warn -Text 'service ditandain hapus, masih kedaftar' -Detail 'tutup services.msc, atau ilang sesudah reboot'
                }
                else { Write-Line -Status Ok -Text 'service zapret-id dihapus' }
            }
            if ($kinds -contains 'RemoveInstallRoot') { Write-Line -Status Ok -Text 'salinan engine dihapus' -Detail $installRoot }
            if ($kinds -contains 'DeleteDriver') { Write-Line -Status Info -Text 'driver windivert dihapus' -Detail 'bisa baru ilang sesudah reboot' }
        }
    }

    # 3. DNS (U2): cuma jaringan yang lagi nyambung.
    $left = @()
    $restored = 0
    if ($backup) {
        try {
            # -WhatIf juga ngasih Remaining, jadi jaringan sisa bisa disebut sebelum beneran jalan.
            $result = Restore-ZidDnsState -Backup $backup -WhatIf:$whatIf
            if ($result) {
                $left = @($result.Remaining | Where-Object { $_ })
                $restored = [int]$result.Restored
            }
            if (-not $whatIf) {
                if ($restored -gt 0) { Write-Line -Status Ok -Text 'dns jaringan ini dibalikin' }
                else { Write-Line -Status Info -Text 'jaringan ini nggak diubah zid' }
            }
        }
        catch {
            $failed.Add("dns: $($_.Exception.Message)")
            Write-Line -Status Fail -Text 'dns gagal dibalikin' -Detail $_.Exception.Message
        }
    }
    else {
        Write-Line -Status Info -Text 'dns nggak pernah diubah zid'
    }

    # 4. Policy Secure DNS browser (Browser.ps1). Berlaku di semua jaringan, jadi dibalikin penuh.
    $browserChanged = 0
    if ($browserBackup) {
        try {
            $browserResult = Restore-ZidBrowserPolicy -Backup $browserBackup -WhatIf:$whatIf
            if ($browserResult) { $browserChanged = [int]$browserResult.Changed }
            if (-not $whatIf) { Write-Line -Status Ok -Text 'policy browser dibalikin' -Detail "$browserChanged nilai" }
        }
        catch {
            $failed.Add("browser: $($_.Exception.Message)")
            Write-Line -Status Fail -Text 'policy browser gagal dibalikin' -Detail $_.Exception.Message
        }
    }

    $names = @($left | ForEach-Object { Get-NetworkLabel $_ })
    if ($whatIf) {
        $dnsPlan = if (-not $backup) { 'dns nggak disentuh' } elseif ($restored -gt 0) { 'dns jaringan ini dibalikin' } else { 'jaringan ini nggak diubah zid' }
        $browserPlan = if ($browserBackup) { "$browserChanged nilai policy browser dibalikin" } else { 'policy browser nggak disentuh' }
        Write-Line -Status Info -Text '-WhatIf' -Detail "$($plan.Count) aksi service/engine", $dnsPlan, $browserPlan, 'nggak ada yang diubah'
        if ($names.Count) { Write-Line -Status Warn -Text 'jaringan lain masih pakai dns zid' -Detail ($names -join ', '), 'nggak kebalikin dari sini' }
        return
    }

    # 4. Ringkasan.
    Write-Line -Status Info -Text 'data disimpen' -Detail $dataRoot, 'hostlist, profil, log, backup'
    if ($names.Count) {
        Write-Line -Status Warn -Text 'jaringan lain masih pakai dns zid' -Detail ($names -join ', '), 'setelan dns wi-fi itu per jaringan'
        Write-Next -Label "sambung ke $($names[0]), terus" -Command '.\zid.ps1 dns off'
    }
    if ($failed.Count) {
        Write-Next -Label 'detail di log' -Command (Get-ZidLogPath)
        Exit-ZidCommand -Message ('uninstall belum beres: ' + ($failed -join '; '))
    }
    Write-ZidLog -Command 'uninstall' -Message ('beres: {0} aksi service/engine, jaringan dns sisa: {1}' -f $plan.Count, $left.Count)
    if (-not $left.Count) {
        Write-Line -Status Ok -Text 'zid udah dicabut'
        Write-Next -Label 'cek' -Command '.\zid.ps1 doctor'
    }
}
