#Requires -Version 5.1
<#
.SYNOPSIS
zid -- wrapper zapret (winws) buat buka situs yang diblok di level jaringan, tanpa VPN.
.DESCRIPTION
Entry point CLI: cuma parsing argumen, gate admin, dispatch ke modul src\ZapretId.psm1.
Daftar perintah: .\zid.ps1 help
.EXAMPLE
.\zid.ps1 doctor
.EXAMPLE
.\zid.ps1 dns on -Provider quad9 -WhatIf
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '',
    Justification = 'Dispatcher cuma nerusin -WhatIf ke fungsi modul. ShouldProcess dipanggil di sana.')]
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Position = 0)][string]$Command = 'help',
    [Parameter(Position = 1)][string]$Action,
    [string]$Provider,
    [string[]]$Domains,
    [switch]$Full,
    [switch]$RemoveDriver,
    [switch]$WinwsLog,
    [switch]$Strict
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'src\ZapretId.psm1') -Force -DisableNameChecking
# Modul bawaan yang bikin alias waktu di-load, di-load duluan dengan WhatIf mati. Kalau ke-load otomatis di
# tengah -WhatIf, tiap aliasnya muncul jadi baris "What if: Set/New Alias" (ketemu 2026-12-01 di
# `on -WhatIf`: CimCmdlets 12 baris, NetTCPIP 2). Modul lain yang dipakai zid dicek dan nggak bocor.
# Harus di scope script: dimatiin di child scope (& { ... }) NetTCPIP tetap bocor.
$whatIfRequested = $WhatIfPreference
$WhatIfPreference = $false
try { Import-Module -Name CimCmdlets, NetTCPIP }
finally { $WhatIfPreference = $whatIfRequested }

# Dari cmd.exe / powershell -File, "-Domains a,b" datang sebagai satu string.
$domainList = @($Domains | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

# Preference variable nggak nembus ke script module, jadi -WhatIf diterusin eksplisit.
$commands = @(
    @{ Key = 'doctor'; Usage = 'doctor'; Admin = $false
        About = 'cek sistem, bundle, software bentrok'
        Run = { Invoke-ZidDoctor } }
    @{ Key = 'setup'; Usage = 'setup'; Admin = $false
        About = 'download + verifikasi bundle zapret'
        Run = { Install-ZidBundle -WhatIf:$WhatIfPreference } }
    @{ Key = 'dns on'; Usage = 'dns on [-Provider <id>]'; Admin = $true
        About = 'aktifin DoH sistem'
        Run = { Enable-ZidSecureDns -Provider $Provider -WhatIf:$WhatIfPreference } }
    @{ Key = 'dns off'; Usage = 'dns off'; Admin = $true
        About = 'balikin DNS dari backup'
        Run = { Disable-ZidSecureDns -WhatIf:$WhatIfPreference } }
    @{ Key = 'dns status'; Usage = 'dns status'; Admin = $false
        About = 'provider aktif + uji resolve'
        Run = { Get-ZidSecureDnsStatus } }
    @{ Key = 'browser on'; Usage = 'browser on [-Provider <id>] [-Strict]'; Admin = $true
        About = 'secure dns chrome + edge (semua jaringan)'
        Run = { Enable-ZidBrowserDns -Provider $Provider -Strict:$Strict -WhatIf:$WhatIfPreference } }
    @{ Key = 'browser off'; Usage = 'browser off'; Admin = $true
        About = 'balikin policy browser dari backup'
        Run = { Disable-ZidBrowserDns -WhatIf:$WhatIfPreference } }
    @{ Key = 'browser status'; Usage = 'browser status'; Admin = $false
        About = 'secure dns chrome + edge'
        Run = { Get-ZidBrowserDnsStatus } }
    @{ Key = 'probe'; Usage = 'probe [-Full] [-Domains a,b]'; Admin = $true
        About = 'cari strategi buat jaringan ini'
        Run = { Invoke-ZidProbe -Full:$Full -Domain $domainList -WhatIf:$WhatIfPreference } }
    @{ Key = 'on'; Usage = 'on [-WinwsLog]'; Admin = $true
        About = 'nyalain service zapret-id'
        Run = { Enable-ZidBypass -WinwsLog:$WinwsLog -WhatIf:$WhatIfPreference } }
    @{ Key = 'off'; Usage = 'off'; Admin = $true
        About = 'matiin service (DNS tetap)'
        Run = { Disable-ZidBypass -WhatIf:$WhatIfPreference } }
    @{ Key = 'status'; Usage = 'status'; Admin = $false
        About = 'uji tiap domain di hostlist'
        Run = { Get-ZidStatus } }
    @{ Key = 'uninstall'; Usage = 'uninstall [-RemoveDriver]'; Admin = $true
        About = 'balikin semua ke kondisi awal'
        Run = { Uninstall-ZidAll -RemoveDriver:$RemoveDriver -WhatIf:$WhatIfPreference } }
)

function Show-ZidHelp {
    param(
        [Parameter(Mandatory)][object[]]$Table,
        [Parameter(Mandatory)][pscustomobject]$Mode
    )
    $sep = Get-ZidGlyph -Name Sep -Mode $Mode
    Write-ZidUi -Mode $Mode -Segment @(
        [pscustomobject]@{ Text = 'ZID'; Role = 'Strong' }
        [pscustomobject]@{ Text = " $sep zapret-id"; Role = 'Faint' }
    )
    Write-ZidUi -Mode $Mode -Segment ([pscustomobject]@{ Text = 'bypass dpi/sni pakai zapret (winws), tanpa vpn'; Role = 'Muted' })
    Write-ZidUi -Mode $Mode -Segment @()
    Write-ZidUi -Mode $Mode -Segment (Format-ZidSection -Title 'perintah' -Count $Table.Count -Mode $Mode)
    foreach ($entry in $Table) {
        $tag = if ($entry.Admin) { 'ADMIN' } else { '' }
        Write-ZidUi -Mode $Mode -Segment (
            Format-ZidRow -Cell $entry.Usage, $entry.About, $tag -Width 30, 37 -Role Strong, Muted, Faint
        )
    }
    Write-ZidUi -Mode $Mode -Segment @()
    Write-ZidUi -Mode $Mode -Segment (Format-ZidSection -Title 'opsi' -Mode $Mode)
    Write-ZidUi -Mode $Mode -Segment (
        Format-ZidRow -Cell '-WhatIf', 'tampilin yang bakal diubah, tanpa ngubah' -Width 30 -Role Strong, Muted
    )
    Write-ZidUi -Mode $Mode -Segment @()
    Write-ZidUi -Mode $Mode -Segment (Format-ZidNext -Label 'mulai' -Command '.\zid.ps1 doctor' -Mode $Mode)
}

$mode = Get-ZidUiMode

if ($Command -eq 'help') {
    Show-ZidHelp -Table $commands -Mode $mode
    exit 0
}

$key = ('{0} {1}' -f $Command, $Action).Trim().ToLowerInvariant()
$entry = $commands | Where-Object { $_.Key -eq $key } | Select-Object -First 1
if (-not $entry) {
    Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Fail -Text "perintah nggak dikenal: $key" -Mode $mode)
    Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'liat daftar' -Command '.\zid.ps1 help' -Mode $mode)
    exit 2
}

if ($entry.Admin -and -not $WhatIfPreference -and -not (Test-ZidAdmin)) {
    Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Fail -Text "$key butuh admin" -Mode $mode)
    Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'jalanin dari powershell admin' -Command ".\zid.ps1 $key" -Mode $mode)
    exit 1
}

$argText = @(
    $PSBoundParameters.GetEnumerator() |
        Where-Object { $_.Key -notin 'Command', 'Action' } |
        ForEach-Object { '-{0} {1}' -f $_.Key, ($_.Value -join ',') }
) -join ' '
Write-ZidLog -Command $key -Message ("mulai $argText").Trim()

try {
    # Perintah nulis ke layar lewat Write-ZidUi; output pipeline nyasar dibuang.
    $null = & $entry.Run
}
catch {
    $message = $_.Exception.Message
    if ($_.FullyQualifiedErrorId -eq 'ZidHandled') {
        # Perintah udah nampilin pesan gagal + langkah berikutnya sendiri (Exit-ZidCommand).
        Write-ZidLog -Level Error -Command $key -Message $message
        exit 1
    }
    if ($message -match '^TODO\(F(\d+)\)') {
        Write-ZidUi -Mode $mode -Segment (
            Format-ZidStatusLine -Status Warn -Text "$key belum jadi" -Detail "masuk fase $($Matches[1])" -Mode $mode
        )
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'rencana' -Command 'CLAUDE.md bagian 12' -Mode $mode)
        Write-ZidLog -Level Warn -Command $key -Message $message
    }
    else {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Fail -Text $message -Mode $mode)
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'detail di log' -Command (Get-ZidLogPath) -Mode $mode)
        Write-ZidLog -Level Error -Command $key -Message ('{0} @ {1}' -f $message, $_.InvocationInfo.PositionMessage)
    }
    exit 1
}

Write-ZidLog -Command $key -Message 'selesai'
exit 0
