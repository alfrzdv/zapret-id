# Browser.Tests.ps1 -- Pester 5. Secure DNS Chrome + Edge lewat policy. Registry beneran cuma di HKCU (root test
# acak), nggak pernah HKLM.

BeforeAll {
    foreach ($file in 'Ui', 'Log', 'Environment', 'Network', 'Dns', 'Browser') {
        . (Join-Path $PSScriptRoot "..\src\$file.ps1")
    }
    $script:Saved = @{ ZID_COLOR = $env:ZID_COLOR; ZID_ASCII = $env:ZID_ASCII; ZID_DATA_DIR = $env:ZID_DATA_DIR }
    $env:ZID_COLOR = 'none'
    $env:ZID_ASCII = '1'
    $script:Tpl = 'https://security.cloudflare-dns.com/dns-query'
    function Get-FakePolicy([string]$Id, [string]$Mode = '', [string]$Templates = '') {
        $t = Get-ZidBrowserTarget | Where-Object Id -EQ $Id
        [pscustomobject]@{ Id = $t.Id; Name = $t.Name; Path = $t.Path; Mode = $Mode; Templates = $Templates }
    }
    function Get-Step([object[]]$Plan) { @($Plan | ForEach-Object { '{0} {1} {2}' -f $_.Kind, $_.Browser, $_.Name }) }
}

AfterAll {
    foreach ($name in $script:Saved.Keys) {
        if ($null -eq $script:Saved[$name]) { Remove-Item -Path "Env:$name" -ErrorAction SilentlyContinue }
        else { Set-Item -Path "Env:$name" -Value $script:Saved[$name] }
    }
}

Describe 'Get-ZidBrowserTarget' {
    It 'Chrome + Edge, path policy resmi (dihitung dari HKLM)' {
        $t = @(Get-ZidBrowserTarget)
        @($t | ForEach-Object Id) | Should -Be @('chrome', 'edge')
        ($t | Where-Object Id -EQ 'chrome').Path | Should -Be 'SOFTWARE\Policies\Google\Chrome'
        ($t | Where-Object Id -EQ 'edge').Path | Should -Be 'SOFTWARE\Policies\Microsoft\Edge'
    }
}

Describe 'ConvertTo-ZidBrowserApplyPlan' {
    It 'belum ada policy -> set mode + template di dua browser' {
        $plan = @(ConvertTo-ZidBrowserApplyPlan -Current @((Get-FakePolicy chrome), (Get-FakePolicy edge)) -Mode automatic -Template $script:Tpl)
        Get-Step $plan | Should -Be @(
            'SetPolicyValue chrome DnsOverHttpsMode', 'SetPolicyValue chrome DnsOverHttpsTemplates'
            'SetPolicyValue edge DnsOverHttpsMode', 'SetPolicyValue edge DnsOverHttpsTemplates'
        )
        ($plan | Where-Object { $_.Browser -eq 'edge' -and $_.Name -eq 'DnsOverHttpsMode' }).Value | Should -BeExactly 'automatic'
        ($plan | Where-Object { $_.Browser -eq 'chrome' -and $_.Name -eq 'DnsOverHttpsTemplates' }).Path | Should -Be 'SOFTWARE\Policies\Google\Chrome'
    }
    It 'udah sama -> plan kosong (idempoten)' {
        $current = @((Get-FakePolicy chrome -Mode automatic -Templates $script:Tpl), (Get-FakePolicy edge -Mode automatic -Templates $script:Tpl))
        @(ConvertTo-ZidBrowserApplyPlan -Current $current -Mode automatic -Template $script:Tpl).Count | Should -Be 0
    }
    It 'TEMUAN 2026-12-02: Chrome udah secure + template sama (dipasang manual) -> cuma mode Chrome yang diganti' {
        $current = @((Get-FakePolicy chrome -Mode secure -Templates $script:Tpl), (Get-FakePolicy edge -Mode automatic -Templates $script:Tpl))
        Get-Step @(ConvertTo-ZidBrowserApplyPlan -Current $current -Mode automatic -Template $script:Tpl) |
            Should -Be @('SetPolicyValue chrome DnsOverHttpsMode')
    }
}

Describe 'ConvertTo-ZidBrowserRestorePlan' {
    BeforeAll {
        function Get-Backup([object[]]$Entry) { [pscustomobject]@{ version = 1; browsers = @($Entry) } }
    }
    It 'tadinya nggak ada -> nilainya dihapus' {
        $backup = Get-Backup @((Get-FakePolicy edge))
        $plan = @(ConvertTo-ZidBrowserRestorePlan -Backup $backup -Current @(Get-FakePolicy edge -Mode automatic -Templates $script:Tpl))
        Get-Step $plan | Should -Be @('RemovePolicyValue edge DnsOverHttpsMode', 'RemovePolicyValue edge DnsOverHttpsTemplates')
    }
    It 'tadinya ada (Chrome secure manual) -> dibalikin persis' {
        $backup = Get-Backup @((Get-FakePolicy chrome -Mode secure -Templates 'https://lama.example/dns-query'))
        $plan = @(ConvertTo-ZidBrowserRestorePlan -Backup $backup -Current @(Get-FakePolicy chrome -Mode automatic -Templates $script:Tpl))
        Get-Step $plan | Should -Be @('SetPolicyValue chrome DnsOverHttpsMode', 'SetPolicyValue chrome DnsOverHttpsTemplates')
        @($plan | ForEach-Object Value) | Should -Be @('secure', 'https://lama.example/dns-query')
    }
    It 'udah sama kayak aslinya -> nggak ada aksi' {
        $backup = Get-Backup @((Get-FakePolicy chrome), (Get-FakePolicy edge -Mode secure -Templates $script:Tpl))
        $current = @((Get-FakePolicy chrome), (Get-FakePolicy edge -Mode secure -Templates $script:Tpl))
        @(ConvertTo-ZidBrowserRestorePlan -Backup $backup -Current $current).Count | Should -Be 0
    }
}

Describe 'Get-ZidBrowserPolicy + Invoke-ZidBrowserAction (round-trip beneran di HKCU)' {
    BeforeAll {
        $script:Hive = [Microsoft.Win32.Registry]::CurrentUser
        $script:Root = 'Software\zapret-id-test-' + [guid]::NewGuid().ToString('N')
        $script:Targets = @(
            [pscustomobject]@{ Id = 'chrome'; Name = 'Chrome'; Path = "$script:Root\Google\Chrome" }
            [pscustomobject]@{ Id = 'edge'; Name = 'Edge'; Path = "$script:Root\Microsoft\Edge" }
        )
        Mock Write-ZidLog { }
    }
    AfterAll {
        $script:Hive.DeleteSubKeyTree($script:Root, $false)
    }
    It 'key belum ada -> Mode/Templates string kosong' {
        $p = @(Get-ZidBrowserPolicy -Target $script:Targets -Hive $script:Hive)
        @($p | ForEach-Object Mode) | Should -Be @('', '')
        @($p | ForEach-Object Templates) | Should -Be @('', '')
    }
    It 'apply -> kebaca balik sebagai REG_SZ; restore ke kosong -> nilainya ilang lagi' {
        $before = @(Get-ZidBrowserPolicy -Target $script:Targets -Hive $script:Hive)
        $apply = @(ConvertTo-ZidBrowserApplyPlan -Current $before -Mode automatic -Template $script:Tpl)
        Invoke-ZidBrowserAction -Action $apply -Hive $script:Hive -Confirm:$false
        $after = @(Get-ZidBrowserPolicy -Target $script:Targets -Hive $script:Hive)
        @($after | ForEach-Object Mode) | Should -Be @('automatic', 'automatic')
        $key = $script:Hive.OpenSubKey("$script:Root\Microsoft\Edge")
        try { $key.GetValueKind('DnsOverHttpsTemplates') | Should -Be 'String' } finally { $key.Dispose() }

        $restore = @(ConvertTo-ZidBrowserRestorePlan -Backup ([pscustomobject]@{ browsers = $before }) -Current $after)
        Invoke-ZidBrowserAction -Action $restore -Hive $script:Hive -Confirm:$false
        @(Get-ZidBrowserPolicy -Target $script:Targets -Hive $script:Hive | ForEach-Object Mode) | Should -Be @('', '')
    }
    It '-WhatIf -> registry nggak disentuh' {
        $plan = @(ConvertTo-ZidBrowserApplyPlan -Current @(Get-ZidBrowserPolicy -Target $script:Targets -Hive $script:Hive) -Mode secure -Template $script:Tpl)
        Invoke-ZidBrowserAction -Action $plan -Hive $script:Hive -WhatIf
        @(Get-ZidBrowserPolicy -Target $script:Targets -Hive $script:Hive | ForEach-Object Mode) | Should -Be @('', '')
    }
}

Describe 'Backup-ZidBrowserPolicy / Restore-ZidBrowserPolicy' {
    BeforeEach {
        $env:ZID_DATA_DIR = Join-Path $TestDrive ('data-' + [guid]::NewGuid().ToString('N'))
        Mock Write-ZidLog { }
    }
    It 'backup disimpen di backup\browser\, bukan di folder backup DNS (dns off terakhir mindahin semua file di situ)' {
        Backup-ZidBrowserPolicy -Current @((Get-FakePolicy chrome -Mode secure -Templates $script:Tpl), (Get-FakePolicy edge)) -Confirm:$false | Out-Null
        Get-ZidBrowserBackupPath | Should -Be (Join-Path $env:ZID_DATA_DIR 'backup\browser\browser-backup.json')
        $b = Get-ZidBrowserBackup
        @($b.browsers | ForEach-Object Id) | Should -Be @('chrome', 'edge')
        $b.browsers[0].Mode | Should -Be 'secure'
        $b.browsers[1].Mode | Should -BeExactly ''
    }
    It 'backup yang belum di-restore NGGAK ditimpa' {
        Backup-ZidBrowserPolicy -Current @(Get-FakePolicy chrome -Mode secure -Templates $script:Tpl) -Confirm:$false | Out-Null
        Backup-ZidBrowserPolicy -Current @(Get-FakePolicy chrome -Mode automatic -Templates $script:Tpl) -Confirm:$false | Out-Null
        (Get-ZidBrowserBackup).browsers[0].Mode | Should -Be 'secure'
    }
    It '-WhatIf -> nggak nulis backup' {
        Backup-ZidBrowserPolicy -Current @(Get-FakePolicy chrome) -WhatIf | Out-Null
        Get-ZidBrowserBackup | Should -BeNullOrEmpty
    }
    It 'restore -> plan restore dijalanin, backup diarsipin ke backup\browser\restored-*' {
        Backup-ZidBrowserPolicy -Current @(Get-FakePolicy edge) -Confirm:$false | Out-Null
        Mock Get-ZidBrowserPolicy { Get-FakePolicy edge -Mode automatic -Templates $script:Tpl }
        Mock Invoke-ZidBrowserAction { }
        $r = Restore-ZidBrowserPolicy -Confirm:$false
        $r.Changed | Should -Be 2
        Should -Invoke Invoke-ZidBrowserAction -Times 1 -Exactly -ParameterFilter { @($Action | Where-Object Kind -EQ 'RemovePolicyValue').Count -eq 2 }
        Get-ZidBrowserBackup | Should -BeNullOrEmpty
        @(Get-ChildItem -LiteralPath (Join-Path $env:ZID_DATA_DIR 'backup\browser') -Directory -Filter 'restored-*').Count | Should -Be 1
    }
    It 'restore -WhatIf -> backup tetap di tempat' {
        Backup-ZidBrowserPolicy -Current @(Get-FakePolicy edge) -Confirm:$false | Out-Null
        Mock Get-ZidBrowserPolicy { Get-FakePolicy edge -Mode automatic -Templates $script:Tpl }
        Mock Invoke-ZidBrowserAction { }
        Restore-ZidBrowserPolicy -WhatIf | Out-Null
        Get-ZidBrowserBackup | Should -Not -BeNullOrEmpty
    }
    It 'nggak ada backup -> $null, nggak ngapa-ngapain' {
        Mock Invoke-ZidBrowserAction { }
        Restore-ZidBrowserPolicy -Confirm:$false | Should -BeNullOrEmpty
        Should -Invoke Invoke-ZidBrowserAction -Times 0 -Exactly
    }
}

Describe 'Enable-ZidBrowserDns (zid browser on)' {
    BeforeAll {
        function Invoke-On([hashtable]$Splat = @{}) {
            $script:Thrown = $null
            $lines = New-Object -TypeName 'System.Collections.Generic.List[string]'
            try { Enable-ZidBrowserDns @Splat 6>&1 | ForEach-Object { $lines.Add([string]$_) } } catch { $script:Thrown = $_ }
            $lines -join "`n"
        }
    }
    BeforeEach {
        $script:Order = New-Object -TypeName 'System.Collections.Generic.List[string]'
        Mock Test-ZidDoh { $true }
        Mock Get-ZidBrowserPolicy { (Get-FakePolicy chrome -Mode secure -Templates $script:Tpl), (Get-FakePolicy edge) }
        Mock Backup-ZidBrowserPolicy { $script:Order.Add('backup') }
        Mock Invoke-ZidBrowserAction { $script:Order.Add('apply') }
        Mock Write-ZidLog { }
    }
    It 'default: automatic + template cloudflare-security, backup dulu baru apply' {
        $text = Invoke-On
        $script:Thrown | Should -BeNullOrEmpty
        @($script:Order) | Should -Be @('backup', 'apply')
        Should -Invoke Test-ZidDoh -ParameterFilter { $Template -eq $script:Tpl -and $Address -eq '1.1.1.2' }
        Should -Invoke Invoke-ZidBrowserAction -Times 1 -Exactly -ParameterFilter {
            (@($Action | ForEach-Object { '{0}:{1}={2}' -f $_.Browser, $_.Name, $_.Value }) -join ' ') -eq
            "chrome:DnsOverHttpsMode=automatic edge:DnsOverHttpsMode=automatic edge:DnsOverHttpsTemplates=$script:Tpl"
        }
        $text | Should -Match 'dikelola organisasi'
        $text | Should -Match 'reload policies'
    }
    It '-Strict -> secure' {
        Invoke-On -Splat @{ Strict = $true } | Out-Null
        Should -Invoke Invoke-ZidBrowserAction -ParameterFilter { @($Action | Where-Object { $_.Name -eq 'DnsOverHttpsMode' -and $_.Value -eq 'secure' }).Count -eq 1 }
    }
    It '-Strict + DoH nggak tembus di jaringan ini -> berhenti, nggak ada yang diubah' {
        Mock Test-ZidDoh { $false }
        $text = Invoke-On -Splat @{ Strict = $true }
        $script:Thrown.FullyQualifiedErrorId | Should -Be 'ZidHandled'
        $text | Should -Match 'nggak tembus'
        Should -Invoke Backup-ZidBrowserPolicy -Times 0 -Exactly
        Should -Invoke Invoke-ZidBrowserAction -Times 0 -Exactly
    }
    It 'automatic + DoH nggak tembus -> tetap dipasang (ada fallback) + peringatan' {
        Mock Test-ZidDoh { $false }
        $text = Invoke-On
        $script:Thrown | Should -BeNullOrEmpty
        $text | Should -Match 'mundur ke dns biasa'
        Should -Invoke Invoke-ZidBrowserAction -Times 1 -Exactly
    }
    It 'udah aktif -> nggak backup, nggak apply' {
        Mock Get-ZidBrowserPolicy { (Get-FakePolicy chrome -Mode automatic -Templates $script:Tpl), (Get-FakePolicy edge -Mode automatic -Templates $script:Tpl) }
        Invoke-On | Should -Match 'udah aktif'
        @($script:Order).Count | Should -Be 0
    }
    It '-WhatIf -> backup + apply dikirim pakai -WhatIf' {
        Invoke-On -Splat @{ WhatIf = $true } | Should -Match '-WhatIf'
        Should -Invoke Backup-ZidBrowserPolicy -ParameterFilter { $WhatIfPreference -or $WhatIf }
        Should -Invoke Invoke-ZidBrowserAction -ParameterFilter { $WhatIfPreference -or $WhatIf }
    }
    It '-Provider quad9 (bawaan Windows) -> template dibaca dari tabel doh windows, nggak di-hardcode' {
        Mock Get-ZidDohServerTable {
            foreach ($ip in '9.9.9.9', '149.112.112.112') {
                [pscustomobject]@{ ServerAddress = $ip; DohTemplate = 'https://dns.quad9.net/dns-query'; AllowFallbackToUdp = $false; AutoUpgrade = $false }
            }
        }
        Invoke-On -Splat @{ Provider = 'quad9' } | Out-Null
        Should -Invoke Invoke-ZidBrowserAction -ParameterFilter { @($Action | Where-Object { $_.Value -eq 'https://dns.quad9.net/dns-query' }).Count -eq 2 }
    }
}

Describe 'Disable-ZidBrowserDns (zid browser off)' {
    BeforeEach { Mock Write-ZidLog { } }
    It 'nggak ada backup -> aman, bilang policy nggak pernah diubah zid' {
        Mock Get-ZidBrowserBackup { $null }
        Mock Restore-ZidBrowserPolicy { }
        (Disable-ZidBrowserDns 6>&1 | ForEach-Object { [string]$_ }) -join "`n" | Should -Match 'nggak pernah diubah zid'
        Should -Invoke Restore-ZidBrowserPolicy -Times 0 -Exactly
    }
    It 'ada backup -> restore, sebutin kondisi tiap browser sesudahnya' {
        Mock Get-ZidBrowserBackup { [pscustomobject]@{ browsers = @((Get-FakePolicy chrome -Mode secure -Templates $script:Tpl), (Get-FakePolicy edge)) } }
        Mock Restore-ZidBrowserPolicy { [pscustomobject]@{ Changed = 3; Archive = 'x' } }
        $text = (Disable-ZidBrowserDns -Confirm:$false 6>&1 | ForEach-Object { [string]$_ }) -join "`n"
        $text | Should -Match 'policy browser dibalikin - 3 nilai'
        $text | Should -Match 'Chrome - balik ke secure'
        $text | Should -Match 'Edge - balik ke setelan browser sendiri'
    }
}

Describe 'Get-ZidBrowserDnsStatus (zid browser status)' {
    It 'belum diatur -> info + saran browser on' {
        Mock Get-ZidBrowserPolicy { (Get-FakePolicy chrome), (Get-FakePolicy edge) }
        Mock Get-ZidBrowserBackup { $null }
        $text = (Get-ZidBrowserDnsStatus 6>&1 | ForEach-Object { [string]$_ }) -join "`n"
        $text | Should -Match 'Chrome - secure dns nggak diatur policy'
        $text | Should -Match 'zid\.ps1 browser on$'
    }
    It 'diatur zid -> ok per browser + info cara balikin' {
        Mock Get-ZidBrowserPolicy { (Get-FakePolicy chrome -Mode automatic -Templates $script:Tpl), (Get-FakePolicy edge -Mode automatic -Templates $script:Tpl) }
        Mock Get-ZidBrowserBackup { [pscustomobject]@{ createdAt = '2026-12-02T16:00:00'; browsers = @() } }
        $text = (Get-ZidBrowserDnsStatus 6>&1 | ForEach-Object { [string]$_ }) -join "`n"
        $text | Should -Match '\+ Edge - automatic - https://security\.cloudflare-dns\.com/dns-query'
        $text | Should -Match 'browser off'
        $text | Should -Not -Match 'zid\.ps1 browser on'
    }
    It 'policy off -> peringatan' {
        Mock Get-ZidBrowserPolicy { (Get-FakePolicy chrome -Mode off), (Get-FakePolicy edge -Mode automatic -Templates $script:Tpl) }
        Mock Get-ZidBrowserBackup { $null }
        (Get-ZidBrowserDnsStatus 6>&1 | ForEach-Object { [string]$_ }) -join "`n" | Should -Match '! Chrome - secure dns dimatiin policy'
    }
}
