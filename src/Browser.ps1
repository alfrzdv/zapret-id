# Browser.ps1 -- Secure DNS Chrome + Edge lewat policy HKLM. Perintah `zid browser on/off/status`.
#
# Kenapa: Chromium punya DNS client sendiri. Dia nanya ke DNS biasa (port 53) walau DoH Windows nyala, padahal ISP
# ngebajak port 53 (CLAUDE.md 13, 2026-12-01/02). DoH sistem juga per jaringan (per SSID). Policy browser berlaku di
# semua jaringan, jadi situs yang cuma diblok DNS kebuka di mana pun tanpa `dns on` per jaringan.
#
# Sumber (dicek 2026-12-02): learn.microsoft.com/deployedge, kebijakan DnsOverHttpsMode + DnsOverHttpsTemplates.
#   REG_SZ di SOFTWARE\Policies\Microsoft\Edge. Mode: off | automatic ("with insecure fallback") | secure ("without
#   insecure fallback", template wajib). automatic + template diisi -> template itu yang dipakai. Beberapa template
#   dipisah spasi. Dynamic Policy Refresh: ya. Chrome: nama + arti sama (Chromium, SOFTWARE\Policies\Google\Chrome).
#   Dokumen Chrome nggak kebaca otomatis, tapi secure + template di Chrome udah kebukti jalan di mesin Faris.
#
# Keputusan (Faris milih "cara 1", 2026-12-02):
#   B1. Default `automatic`: DoH gagal -> mundur ke DNS biasa. Situs yang keblok tetap keblok di situ, tapi internet
#       lainnya jalan. Sejalan sama `dns on` yang nolak DoH strict kalau resolver nggak tembus. -Strict -> `secure`,
#       cuma kalau probe DoH di jaringan sekarang tembus.
#   B2. Nilai policy lama dibackup sekali ke backup\browser\browser-backup.json. Subfolder sendiri, karena `dns off`
#       terakhir mindahin semua FILE di backup\ ke arsip. Backup nggak ditimpa selama belum di-restore.
#       `browser off` balikin persis (nilai lama, atau dihapus kalau tadinya nggak ada), terus backup diarsipin.
#   B3. Template dari provider DoH yang sama kayak `dns on` (default cloudflare-security, ada filter malware).
#   B4. Policy apa pun bikin browser nampilin "dikelola organisasi". Dikasih tau, bukan disembunyiin.
#   B5. HKLM dibuka pakai view 64-bit, biar zid yang jalan di PowerShell 32-bit nggak nyasar ke WOW6432Node.

Set-StrictMode -Version Latest

$script:ZidBrowserValueNames = @('DnsOverHttpsMode', 'DnsOverHttpsTemplates')

# ---------------------------------------------------------------------------- murni

function Get-ZidBrowserTarget {
    <#
    .SYNOPSIS
    Browser yang diatur: Chrome + Edge, path policy-nya (relatif ke HKLM). Murni.
    #>
    [CmdletBinding()]
    param()
    [pscustomobject]@{ Id = 'chrome'; Name = 'Chrome'; Path = 'SOFTWARE\Policies\Google\Chrome' }
    [pscustomobject]@{ Id = 'edge'; Name = 'Edge'; Path = 'SOFTWARE\Policies\Microsoft\Edge' }
}

function ConvertTo-ZidBrowserApplyPlan {
    <#
    .SYNOPSIS
    Plan nyalain Secure DNS: set DnsOverHttpsMode + DnsOverHttpsTemplates yang beda dari sekarang. Murni.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Current,
        [Parameter(Mandatory)][ValidateSet('automatic', 'secure')][string]$Mode,
        [Parameter(Mandatory)][string]$Template
    )
    foreach ($policy in $Current) {
        $want = [ordered]@{ DnsOverHttpsMode = $Mode; DnsOverHttpsTemplates = $Template }
        $now = @{ DnsOverHttpsMode = [string]$policy.Mode; DnsOverHttpsTemplates = [string]$policy.Templates }
        foreach ($name in $want.Keys) {
            if ($now[$name] -ceq $want[$name]) { continue }
            [pscustomobject]@{
                Kind = 'SetPolicyValue'; Browser = $policy.Id; Target = "policy $($policy.Name)"
                Description = "$name=$($want[$name])"; Path = $policy.Path; Name = $name; Value = $want[$name]
            }
        }
    }
}

function ConvertTo-ZidBrowserRestorePlan {
    <#
    .SYNOPSIS
    Plan balikin policy ke isi backup: nilai lama di-set lagi, yang tadinya nggak ada dihapus. Murni.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Backup,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Current
    )
    foreach ($entry in @($Backup.browsers)) {
        $now = @($Current | Where-Object { $_.Id -eq $entry.Id }) | Select-Object -First 1
        $original = @{ DnsOverHttpsMode = [string]$entry.Mode; DnsOverHttpsTemplates = [string]$entry.Templates }
        $present = @{ DnsOverHttpsMode = ''; DnsOverHttpsTemplates = '' }
        if ($now) { $present = @{ DnsOverHttpsMode = [string]$now.Mode; DnsOverHttpsTemplates = [string]$now.Templates } }
        foreach ($name in $script:ZidBrowserValueNames) {
            if ($present[$name] -ceq $original[$name]) { continue }
            $action = [ordered]@{ Browser = $entry.Id; Target = "policy $($entry.Name)"; Path = $entry.Path; Name = $name }
            if ($original[$name]) {
                $action.Kind = 'SetPolicyValue'
                $action.Value = $original[$name]
                $action.Description = "balikin $name=$($original[$name])"
            }
            else {
                $action.Kind = 'RemovePolicyValue'
                $action.Value = ''
                $action.Description = "hapus $name (tadinya nggak ada)"
            }
            [pscustomobject]$action
        }
    }
}

# ---------------------------------------------------------------------------- sistem

function Get-ZidPolicyHive {
    <#
    .SYNOPSIS
    HKLM view 64-bit (keputusan B5).
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Win32.RegistryKey])]
    param()
    [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
}

function Get-ZidBrowserPolicy {
    <#
    .SYNOPSIS
    Isi DnsOverHttpsMode + DnsOverHttpsTemplates tiap browser. Nggak ada = ''. Read-only, non-admin.
    #>
    [CmdletBinding()]
    param(
        [object[]]$Target = @(Get-ZidBrowserTarget),
        [Microsoft.Win32.RegistryKey]$Hive = (Get-ZidPolicyHive)
    )
    foreach ($item in $Target) {
        $mode = ''
        $templates = ''
        $key = $Hive.OpenSubKey([string]$item.Path)
        if ($key) {
            try {
                $mode = [string]$key.GetValue('DnsOverHttpsMode', '')
                $templates = [string]$key.GetValue('DnsOverHttpsTemplates', '')
            }
            finally { $key.Dispose() }
        }
        [pscustomobject]@{ Id = $item.Id; Name = $item.Name; Path = $item.Path; Mode = $mode; Templates = $templates }
    }
}

function Invoke-ZidBrowserAction {
    <#
    .SYNOPSIS
    Eksekusi plan policy browser. Tiap aksi lewat ShouldProcess + Write-ZidLog.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Action,
        [string]$Command = 'browser',
        [Microsoft.Win32.RegistryKey]$Hive = (Get-ZidPolicyHive)
    )
    foreach ($item in $Action) {
        if (-not $PSCmdlet.ShouldProcess($item.Target, $item.Description)) { continue }
        switch ($item.Kind) {
            'SetPolicyValue' {
                $key = $Hive.CreateSubKey([string]$item.Path)
                try { $key.SetValue([string]$item.Name, [string]$item.Value, [Microsoft.Win32.RegistryValueKind]::String) }
                finally { $key.Dispose() }
            }
            'RemovePolicyValue' {
                $key = $Hive.OpenSubKey([string]$item.Path, $true)
                if ($key) {
                    try { $key.DeleteValue([string]$item.Name, $false) }
                    finally { $key.Dispose() }
                }
            }
            default { throw "aksi browser nggak dikenal: $($item.Kind)" }
        }
        Write-ZidLog -Command $Command -Message ('{0} {1}: {2}' -f $item.Kind, $item.Target, $item.Description)
    }
}

function Get-ZidBrowserBackupPath {
    <#
    .SYNOPSIS
    <data>\backup\browser\browser-backup.json (keputusan B2).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    Join-Path -Path (Get-ZidDnsBackupDirectory) -ChildPath 'browser\browser-backup.json'
}

function Get-ZidBrowserBackup {
    <#
    .SYNOPSIS
    Backup policy browser yang belum di-restore, atau $null.
    #>
    [CmdletBinding()]
    param()
    $file = Get-ZidBrowserBackupPath
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }
    Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
}

function Backup-ZidBrowserPolicy {
    <#
    .SYNOPSIS
    Simpen policy browser sekarang sebelum diubah. Backup yang belum di-restore NGGAK ditimpa.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Current
    )
    $existing = Get-ZidBrowserBackup
    if ($existing) { return $existing }
    $file = Get-ZidBrowserBackupPath
    if (-not $PSCmdlet.ShouldProcess($file, 'backup policy secure dns browser')) { return $null }
    $backup = [pscustomobject]@{
        version   = 1
        createdAt = (Get-Date).ToString('o')
        browsers  = @($Current | ForEach-Object {
                [pscustomobject]@{ Id = $_.Id; Name = $_.Name; Path = $_.Path; Mode = [string]$_.Mode; Templates = [string]$_.Templates }
            })
    }
    $directory = Split-Path -Parent $file
    if (-not (Test-Path -LiteralPath $directory)) { [void](New-Item -ItemType Directory -Path $directory -Force) }
    [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $backup -Depth 5), (New-Object -TypeName 'System.Text.UTF8Encoding' -ArgumentList $false))
    Write-ZidLog -Command 'browser' -Message "backup policy browser -> $file"
    $backup
}

function Restore-ZidBrowserPolicy {
    <#
    .SYNOPSIS
    Balikin policy browser dari backup, terus backup diarsipin. Nggak ada backup -> $null.
    .OUTPUTS
    [pscustomobject] Changed (jumlah aksi), Archive (folder arsip, kosong kalau -WhatIf)
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [object]$Backup = (Get-ZidBrowserBackup),
        [Microsoft.Win32.RegistryKey]$Hive = (Get-ZidPolicyHive)
    )
    if (-not $Backup) { return $null }
    $targets = @($Backup.browsers | ForEach-Object { [pscustomobject]@{ Id = $_.Id; Name = $_.Name; Path = $_.Path } })
    $current = @(Get-ZidBrowserPolicy -Target $targets -Hive $Hive)
    $plan = @(ConvertTo-ZidBrowserRestorePlan -Backup $Backup -Current $current)
    if ($plan.Count) { Invoke-ZidBrowserAction -Action $plan -Command 'browser off' -Hive $Hive -WhatIf:$WhatIfPreference }
    if ($WhatIfPreference) { return [pscustomobject]@{ Changed = $plan.Count; Archive = '' } }

    $file = Get-ZidBrowserBackupPath
    $archive = Join-Path -Path (Split-Path -Parent $file) -ChildPath ('restored-' + (Get-Date).ToString('yyyyMMdd-HHmmss'))
    [void](New-Item -ItemType Directory -Path $archive -Force)
    Move-Item -LiteralPath $file -Destination $archive
    Write-ZidLog -Command 'browser off' -Message "backup policy browser diarsipin ke $archive"
    [pscustomobject]@{ Changed = $plan.Count; Archive = $archive }
}

# ---------------------------------------------------------------------------- perintah

function Enable-ZidBrowserDns {
    <#
    .SYNOPSIS
    Perintah `zid browser on`: Secure DNS Chrome + Edge lewat policy, berlaku di semua jaringan.
    .NOTES
    Probe DoH dulu (read-only). `automatic` tetap dipasang walau probe gagal di jaringan ini, soalnya ada fallback.
    `secure` (-Strict) cuma dipasang kalau probe tembus, biar browser nggak mati total (keputusan B1).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '',
        Justification = 'Nerusin -WhatIf ke Backup-ZidBrowserPolicy dan Invoke-ZidBrowserAction, yang manggil ShouldProcess.')]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Provider,
        [switch]$Strict
    )
    $mode = Get-ZidUiMode
    $whatIf = [bool]$WhatIfPreference
    function Write-Line([string]$Status, [string]$Text, [string[]]$Detail = @()) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status $Status -Text $Text -Detail @($Detail | Where-Object { $_ }) -Mode $mode)
    }
    function Write-Next([string]$Label, [string]$Command) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label $Label -Command $Command -Mode $mode)
    }

    # 1. Template dari provider DoH (keputusan B3). Provider bawaan: template dari tabel DoH Windows.
    $candidate = if ($Provider) { Get-ZidDohProvider -Id $Provider } else { @(Get-ZidDohProvider)[0] }
    $table = @()
    if ($candidate.builtin) { $table = @(Get-ZidDohServerTable) }
    $map = Resolve-ZidDohTemplate -Provider $candidate -DohTable $table -IncludeIPv6 $false
    $address = [string]@($map.Keys)[0]
    $template = [string]$map[$address]

    # 2. Probe di jaringan sekarang.
    $browserMode = if ($Strict) { 'secure' } else { 'automatic' }
    if (Test-ZidDoh -Template $template -Address $address) {
        Write-Line -Status Ok -Text "probe $($candidate.id)" -Detail "tembus lewat $address"
    }
    elseif ($Strict) {
        Write-Line -Status Fail -Text "doh $($candidate.id) nggak tembus di jaringan ini" -Detail 'mode secure bakal bikin browser nggak bisa buka apa pun'
        Write-Next -Label 'pakai mode automatic (ada fallback)' -Command '.\zid.ps1 browser on'
        Exit-ZidCommand -Message "doh $($candidate.id) nggak tembus, mode secure dibatalin"
    }
    else {
        Write-Line -Status Warn -Text "probe $($candidate.id)" -Detail 'nggak tembus di jaringan ini', 'browser mundur ke dns biasa di sini'
    }

    # 3. Plan.
    $current = @(Get-ZidBrowserPolicy)
    $plan = @(ConvertTo-ZidBrowserApplyPlan -Current $current -Mode $browserMode -Template $template)
    if (-not $plan.Count) {
        Write-Line -Status Ok -Text 'secure dns browser udah aktif' -Detail 'chrome + edge', $browserMode, $template
        Write-Next -Label 'cek' -Command '.\zid.ps1 browser status'
        return
    }

    # 4. Backup, terus pasang.
    $null = Backup-ZidBrowserPolicy -Current $current -WhatIf:$whatIf
    Invoke-ZidBrowserAction -Action $plan -Command 'browser on' -WhatIf:$whatIf
    if ($whatIf) {
        Write-Line -Status Info -Text '-WhatIf' -Detail "$($plan.Count) aksi", 'nggak ada yang diubah'
        return
    }
    foreach ($policy in $current) {
        Write-Line -Status Ok -Text "$($policy.Name) secure dns" -Detail $browserMode, $template
    }
    Write-ZidLog -Command 'browser on' -Message "secure dns browser $browserMode $template"
    Write-Line -Status Info -Text 'browser bakal nampilin "dikelola organisasi"' -Detail 'efek policy, bukan virus', 'balikin: .\zid.ps1 browser off'
    Write-Line -Status Info -Text 'biar langsung kepake' -Detail 'chrome://policy + edge://policy > reload policies', 'atau tutup-buka browser'
    Write-Next -Label 'cek' -Command '.\zid.ps1 browser status'
}

function Disable-ZidBrowserDns {
    <#
    .SYNOPSIS
    Perintah `zid browser off`: balikin policy browser dari backup. Idempoten.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '',
        Justification = 'Nerusin -WhatIf ke Restore-ZidBrowserPolicy, yang manggil ShouldProcess per aksi.')]
    [CmdletBinding(SupportsShouldProcess)]
    param()
    $mode = Get-ZidUiMode
    function Write-Line([string]$Status, [string]$Text, [string[]]$Detail = @()) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status $Status -Text $Text -Detail @($Detail | Where-Object { $_ }) -Mode $mode)
    }
    $backup = Get-ZidBrowserBackup
    if (-not $backup) {
        Write-Line -Status Ok -Text 'nggak ada backup' -Detail 'policy browser nggak pernah diubah zid'
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'cek' -Command '.\zid.ps1 browser status' -Mode $mode)
        return
    }
    $result = Restore-ZidBrowserPolicy -Backup $backup -WhatIf:$WhatIfPreference
    if ($WhatIfPreference) {
        Write-Line -Status Info -Text '-WhatIf' -Detail "$($result.Changed) aksi", 'nggak ada yang diubah'
        return
    }
    Write-Line -Status Ok -Text 'policy browser dibalikin' -Detail "$($result.Changed) nilai", 'kondisi sebelum zid'
    foreach ($entry in @($backup.browsers)) {
        $state = if ($entry.Mode) { "balik ke $($entry.Mode)" } else { 'balik ke setelan browser sendiri' }
        Write-Line -Status Info -Text $entry.Name -Detail $state
    }
    Write-Line -Status Info -Text 'biar langsung kepake' -Detail 'chrome://policy + edge://policy > reload policies'
}

function Get-ZidBrowserDnsStatus {
    <#
    .SYNOPSIS
    Perintah `zid browser status`: isi policy Secure DNS Chrome + Edge. Read-only, non-admin.
    #>
    [CmdletBinding()]
    param()
    $mode = Get-ZidUiMode
    function Write-Line([string]$Status, [string]$Text, [string[]]$Detail = @()) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status $Status -Text $Text -Detail @($Detail | Where-Object { $_ }) -Mode $mode)
    }
    $policies = @(Get-ZidBrowserPolicy)
    $backup = Get-ZidBrowserBackup
    Write-ZidUi -Mode $mode -Segment (Format-ZidSection -Title 'browser' -Mode $mode)
    foreach ($policy in $policies) {
        if (-not $policy.Mode) { Write-Line -Status Info -Text $policy.Name -Detail 'secure dns nggak diatur policy', 'ikut setelan browser sendiri' }
        elseif ($policy.Mode -eq 'off') { Write-Line -Status Warn -Text $policy.Name -Detail 'secure dns dimatiin policy' }
        else { Write-Line -Status Ok -Text $policy.Name -Detail $policy.Mode, $policy.Templates }
    }
    if ($backup) {
        Write-Line -Status Info -Text 'diatur zid' -Detail "sejak $($backup.createdAt)", 'balikin: .\zid.ps1 browser off'
    }
    if (@($policies | Where-Object { @('automatic', 'secure') -notcontains $_.Mode }).Count) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Label 'nyalain buat chrome + edge, dari powershell admin' -Command '.\zid.ps1 browser on' -Mode $mode)
    }
}
