# Service.Tests.ps1 -- Pester 5. Service.ps1. Service beneran butuh admin, jadi bagian sistem di-mock.

BeforeAll {
    foreach ($file in 'Ui', 'Log', 'Bundle', 'Strategy', 'Engine', 'Environment', 'Network', 'Blockcheck', 'Probe', 'Dns', 'Browser', 'Service') {
        . (Join-Path $PSScriptRoot "..\src\$file.ps1")
    }
    $script:SavedEnv = @{ ZID_COLOR = $env:ZID_COLOR; ZID_ASCII = $env:ZID_ASCII; ZID_DATA_DIR = $env:ZID_DATA_DIR }
    $env:ZID_COLOR = 'none'
    $env:ZID_ASCII = '1'
    $env:ZID_DATA_DIR = Join-Path $TestDrive 'data'
    function Get-FakeState {
        param([bool]$Exists = $true, [string]$State = 'Running', [string]$StartMode = 'Auto',
            [string]$PathName = '"C:\Program Files\zapret-id\zapret-winws\winws.exe" --wf-tcp=443', [string]$Description = 'profil rumah (k1)')
        [pscustomobject]@{ Exists = $Exists; State = $State; StartMode = $StartMode; PathName = $PathName; ProcessId = 0; Description = $Description }
    }
    $script:Wanted = @{
        BinaryPath = '"C:\Program Files\zapret-id\zapret-winws\winws.exe" --wf-tcp=443'
        Description = 'profil rumah (k1)'
        BundlePath = 'C:\zid\vendor\zapret-win-bundle'
        InstallRoot = 'C:\Program Files\zapret-id'
    }
    function Get-PlanKind([object[]]$Plan) { @($Plan | ForEach-Object { $_.Kind }) }
    # Output layar (Write-Host, stream 6) + error ZidHandled, tanpa putus walau perintahnya gagal.
    function Get-CommandRun([scriptblock]$Script) {
        $lines = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $failure = $null
        try { & $Script 6>&1 | ForEach-Object { $lines.Add([string]$_) } }
        catch { $failure = $_ }
        [pscustomobject]@{ Text = ($lines -join "`n"); Error = $failure }
    }
}

AfterAll {
    foreach ($name in $script:SavedEnv.Keys) {
        Set-Item -Path "Env:$name" -Value $script:SavedEnv[$name] -ErrorAction SilentlyContinue
        if ($null -eq $script:SavedEnv[$name]) { Remove-Item -Path "Env:$name" -ErrorAction SilentlyContinue }
    }
}

Describe 'Get-ZidInstallRoot' {
    It 'Program Files asli + zapret-id' {
        Get-ZidInstallRoot | Should -BeExactly (Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'zapret-id')
    }
    It 'nggak ikut env var (keputusan 1: env user bisa diisi program lain)' {
        $saved = $env:ProgramFiles
        try {
            $env:ProgramFiles = 'C:\Users\Public\jebakan'
            Get-ZidInstallRoot | Should -Not -BeLike 'C:\Users\Public\jebakan*'
        }
        finally { $env:ProgramFiles = $saved }
    }
}

Describe 'Get-ZidServiceState' {
    It 'service belum ada -> Exists false, field lain kosong' {
        Mock Get-CimInstance { $null }
        $s = Get-ZidServiceState
        $s.Exists | Should -BeFalse
        $s.State | Should -BeExactly ''
        $s.PathName | Should -BeExactly ''
    }
    It 'service ada -> field dari Win32_Service' {
        Mock Get-CimInstance {
            [pscustomobject]@{ State = 'Running'; StartMode = 'Auto'; PathName = '"C:\p\winws.exe" --x'; ProcessId = 4321; Description = 'd' }
        }
        $s = Get-ZidServiceState
        $s.Exists | Should -BeTrue
        $s.State | Should -Be 'Running'
        $s.StartMode | Should -Be 'Auto'
        $s.ProcessId | Should -Be 4321
        $s.Description | Should -Be 'd'
    }
}

Describe 'Test-ZidEngineCopy' {
    BeforeAll {
        $script:Root = Join-Path $TestDrive 'install'
        $folder = Join-Path $script:Root 'zapret-winws'
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $folder 'winws.exe') -Value 'a' -NoNewline -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $folder 'cygwin1.dll') -Value 'b' -NoNewline -Encoding ASCII
        function Get-Sha([string]$Text) {
            $bytes = [Text.Encoding]::ASCII.GetBytes($Text)
            (-join ([Security.Cryptography.SHA256]::Create().ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }))
        }
        $script:Lock = [pscustomobject]@{
            files = [pscustomobject]@{
                'zapret-winws/winws.exe'           = (Get-Sha 'a')
                'zapret-winws/cygwin1.dll'         = (Get-Sha 'b')
                'blockcheck/zapret/nfq/winws.exe'  = 'nggak-dicek-di-salinan'
            }
        }
    }
    It 'semua file zapret-winws cocok -> Ok, file blockcheck nggak ikut dicek' {
        $r = Test-ZidEngineCopy -Root $script:Root -Lock $script:Lock
        $r.Ok | Should -BeTrue
        $r.Problems | Should -BeNullOrEmpty
    }
    It 'hash beda -> nggak Ok, file disebut' {
        $lock = [pscustomobject]@{ files = [pscustomobject]@{ 'zapret-winws/winws.exe' = ('0' * 64) } }
        $r = Test-ZidEngineCopy -Root $script:Root -Lock $lock
        $r.Ok | Should -BeFalse
        $r.Problems | Should -Contain 'winws.exe hash beda'
    }
    It 'salinan belum ada -> nggak Ok' {
        $r = Test-ZidEngineCopy -Root (Join-Path $TestDrive 'kosong') -Lock $script:Lock
        $r.Ok | Should -BeFalse
        $r.Problems | Should -Contain 'winws.exe nggak ada'
    }
}

Describe 'ConvertTo-ZidServiceBinaryPath' {
    It 'path winws di-quote (Program Files ada spasi), argumen langsung di belakangnya' {
        ConvertTo-ZidServiceBinaryPath -WinwsPath 'C:\Program Files\zapret-id\zapret-winws\winws.exe' `
            -Argument '--wf-tcp=443', '--hostlist="C:\Program Data\h.txt"', '--dpi-desync-fake-tls=!' |
            Should -BeExactly '"C:\Program Files\zapret-id\zapret-winws\winws.exe" --wf-tcp=443 --hostlist="C:\Program Data\h.txt" --dpi-desync-fake-tls=!'
    }
}

Describe 'ConvertTo-ZidServicePlan' {
    It 'service belum ada, salinan belum ada -> salin, pasang, start' {
        $plan = ConvertTo-ZidServicePlan -State (Get-FakeState -Exists $false -State '' -StartMode '' -PathName '') -EngineCopyOk $false @script:Wanted
        Get-PlanKind $plan | Should -Be @('CopyEngine', 'CreateService', 'StartService')
    }
    It 'CreateService bawa binPath + description, CopyEngine bawa sumber + tujuan' {
        $plan = ConvertTo-ZidServicePlan -State (Get-FakeState -Exists $false -State '' -StartMode '' -PathName '') -EngineCopyOk $false @script:Wanted
        $create = $plan | Where-Object Kind -EQ 'CreateService'
        $create.BinaryPath | Should -BeExactly $script:Wanted.BinaryPath
        $create.ServiceDescription | Should -BeExactly 'profil rumah (k1)'
        $copy = $plan | Where-Object Kind -EQ 'CopyEngine'
        $copy.Source | Should -BeExactly 'C:\zid\vendor\zapret-win-bundle\zapret-winws'
        $copy.Destination | Should -BeExactly 'C:\Program Files\zapret-id\zapret-winws'
    }
    It 'udah jalan pakai binPath + description yang sama, startup auto -> plan kosong' {
        @(ConvertTo-ZidServicePlan -State (Get-FakeState) -EngineCopyOk $true @script:Wanted) | Should -BeNullOrEmpty
    }
    It 'jalan tapi binPath beda -> stop, ganti, start' {
        $plan = ConvertTo-ZidServicePlan -State (Get-FakeState -PathName '"C:\x\winws.exe" --lama') -EngineCopyOk $true @script:Wanted
        Get-PlanKind $plan | Should -Be @('StopService', 'ChangeService', 'StartService')
        ($plan | Where-Object Kind -EQ 'ChangeService').BinaryPath | Should -BeExactly $script:Wanted.BinaryPath
    }
    It 'cuma description beda (argumen sama, jaringan lain) -> ganti tanpa restart' {
        Get-PlanKind (ConvertTo-ZidServicePlan -State (Get-FakeState -Description 'profil kantor (k2)') -EngineCopyOk $true @script:Wanted) |
            Should -Be @('ChangeService')
    }
    It 'jalan tapi salinan engine rusak -> stop dulu (file kekunci), salin, start' {
        Get-PlanKind (ConvertTo-ZidServicePlan -State (Get-FakeState) -EngineCopyOk $false @script:Wanted) |
            Should -Be @('StopService', 'CopyEngine', 'StartService')
    }
    It 'habis off (stopped + manual) -> startup auto + start' {
        Get-PlanKind (ConvertTo-ZidServicePlan -State (Get-FakeState -State 'Stopped' -StartMode 'Manual') -EngineCopyOk $true @script:Wanted) |
            Should -Be @('SetStartAutomatic', 'StartService')
    }
    It "state transisi (Start Pending) dianggap aktif: binPath beda tetap di-stop dulu" {
        Get-PlanKind (ConvertTo-ZidServicePlan -State (Get-FakeState -State 'Start Pending' -PathName 'x') -EngineCopyOk $true @script:Wanted) |
            Should -Be @('StopService', 'ChangeService', 'StartService')
    }
    It 'tiap aksi punya Target dan Description buat -WhatIf' {
        $plan = ConvertTo-ZidServicePlan -State (Get-FakeState -Exists $false -State '' -StartMode '' -PathName '') -EngineCopyOk $false @script:Wanted
        @($plan | Where-Object { -not $_.Target -or -not $_.Description }) | Should -BeNullOrEmpty
    }
}

Describe 'ConvertTo-ZidServiceStopPlan' {
    It 'service belum ada -> plan kosong' {
        @(ConvertTo-ZidServiceStopPlan -State (Get-FakeState -Exists $false -State '' -StartMode '')) | Should -BeNullOrEmpty
    }
    It 'jalan + auto -> stop, startup manual' {
        Get-PlanKind (ConvertTo-ZidServiceStopPlan -State (Get-FakeState)) | Should -Be @('StopService', 'SetStartManual')
    }
    It 'udah stopped + manual -> plan kosong (idempoten)' {
        @(ConvertTo-ZidServiceStopPlan -State (Get-FakeState -State 'Stopped' -StartMode 'Manual')) | Should -BeNullOrEmpty
    }
    It 'stopped tapi masih auto (misal habis probe) -> cuma startup manual' {
        Get-PlanKind (ConvertTo-ZidServiceStopPlan -State (Get-FakeState -State 'Stopped')) | Should -Be @('SetStartManual')
    }
    It 'disabled dibiarin (udah nggak bakal nyala sendiri)' {
        @(ConvertTo-ZidServiceStopPlan -State (Get-FakeState -State 'Stopped' -StartMode 'Disabled')) | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-ZidServiceAction' {
    BeforeAll {
        $script:Calls = New-Object -TypeName 'System.Collections.Generic.List[string]'
        Mock Stop-ZidService { $script:Calls.Add('stop') }
        Mock Copy-ZidEngine { $script:Calls.Add("copy $Destination") }
        Mock Install-ZidService { $script:Calls.Add("install $BinaryPath | $Description") }
        Mock Set-Service { $script:Calls.Add("startup $StartupType") }
        Mock Start-ZidService { $script:Calls.Add('start') }
        Mock Write-ZidLog { }
    }
    BeforeEach { $script:Calls.Clear() }
    It 'jalanin plan sesuai urutan, data aksi diterusin' {
        $plan = ConvertTo-ZidServicePlan -State (Get-FakeState -PathName 'lama' -StartMode 'Manual') -EngineCopyOk $false @script:Wanted
        Invoke-ZidServiceAction -Action $plan -Confirm:$false
        @($script:Calls) | Should -Be @(
            'stop'
            'copy C:\Program Files\zapret-id\zapret-winws'
            "install $($script:Wanted.BinaryPath) | profil rumah (k1)"
            'startup Automatic'
            'start'
        )
        Should -Invoke Write-ZidLog -Times 5 -Exactly
    }
    It 'plan off -> stop + startup manual' {
        Invoke-ZidServiceAction -Action @(ConvertTo-ZidServiceStopPlan -State (Get-FakeState)) -Command 'off' -Confirm:$false
        @($script:Calls) | Should -Be @('stop', 'startup Manual')
    }
    It '-WhatIf -> nggak ada yang dijalanin' {
        $plan = ConvertTo-ZidServicePlan -State (Get-FakeState -Exists $false -State '' -StartMode '' -PathName '') -EngineCopyOk $false @script:Wanted
        Invoke-ZidServiceAction -Action $plan -WhatIf
        $script:Calls.Count | Should -Be 0
    }
    It 'aksi gagal -> berhenti di situ, aksi berikutnya nggak jalan' {
        Mock Copy-ZidEngine { throw 'hash beda' }
        $plan = ConvertTo-ZidServicePlan -State (Get-FakeState -Exists $false -State '' -StartMode '' -PathName '') -EngineCopyOk $false @script:Wanted
        { Invoke-ZidServiceAction -Action $plan -Confirm:$false } | Should -Throw '*hash beda*'
        $script:Calls.Count | Should -Be 0
    }
}

Describe 'Install-ZidService' {
    BeforeAll {
        Mock New-Service { }
        Mock Invoke-CimMethod { [pscustomobject]@{ ReturnValue = 0 } }
        Mock Set-Service { }
    }
    It 'belum ada -> New-Service dengan binPath persis, startup otomatis' {
        Mock Get-ZidServiceState { Get-FakeState -Exists $false -State '' -StartMode '' -PathName '' -Description '' }
        Install-ZidService -BinaryPath '"C:\p q\winws.exe" --a="x y"' -Description 'd' -Confirm:$false
        Should -Invoke New-Service -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'zapret-id' -and $BinaryPathName -ceq '"C:\p q\winws.exe" --a="x y"' -and
            $StartupType -eq 'Automatic' -and $DisplayName -eq 'zapret-id DPI bypass' -and $Description -eq 'd'
        }
        Should -Invoke Invoke-CimMethod -Times 0 -Exactly
    }
    It 'binPath beda -> Win32_Service.Change PathName' {
        Mock Get-ZidServiceState { Get-FakeState -PathName 'lama' -Description 'd' }
        Install-ZidService -BinaryPath 'baru' -Description 'd' -Confirm:$false
        Should -Invoke Invoke-CimMethod -Times 1 -Exactly -ParameterFilter {
            $Query -eq "SELECT * FROM Win32_Service WHERE Name='zapret-id'" -and $MethodName -eq 'Change' -and $Arguments.PathName -ceq 'baru'
        }
        Should -Invoke Set-Service -Times 0 -Exactly
    }
    It 'Change nggak nemu service (hasil kosong) -> throw, bukan dianggap sukses' {
        Mock Get-ZidServiceState { Get-FakeState -PathName 'lama' }
        Mock Invoke-CimMethod { }
        { Install-ZidService -BinaryPath 'baru' -Description 'd' -Confirm:$false } | Should -Throw '*Change gagal*'
    }
    It 'Change balikin kode selain 0 -> throw dengan kodenya' {
        Mock Get-ZidServiceState { Get-FakeState -PathName 'lama' }
        Mock Invoke-CimMethod { [pscustomobject]@{ ReturnValue = 2 } }
        { Install-ZidService -BinaryPath 'baru' -Description 'd' -Confirm:$false } | Should -Throw '*kode 2*'
    }
    It 'cuma description beda -> Set-Service -Description, binPath nggak disentuh' {
        Mock Get-ZidServiceState { Get-FakeState -PathName 'sama' -Description 'lama' }
        Install-ZidService -BinaryPath 'sama' -Description 'baru' -Confirm:$false
        Should -Invoke Invoke-CimMethod -Times 0 -Exactly
        Should -Invoke Set-Service -Times 1 -Exactly -ParameterFilter { $Description -eq 'baru' }
    }
}

Describe 'Start-ZidService' {
    BeforeAll {
        Mock Start-Sleep { }
        Mock Get-WinEvent { }
    }
    It 'start + masih Running sesudah jeda -> sukses' {
        Mock Start-Service { }
        Mock Get-ZidServiceState { Get-FakeState -State 'Running' }
        { Start-ZidService -Confirm:$false } | Should -Not -Throw
    }
    It 'winws keluar duluan (service balik Stopped) -> throw, pesan event log ikut' {
        Mock Start-Service { }
        Mock Get-ZidServiceState { Get-FakeState -State 'Stopped' }
        Mock Get-WinEvent { [pscustomobject]@{ Message = "The zapret-id DPI bypass service terminated`r`nunexpectedly." } }
        { Start-ZidService -Confirm:$false } | Should -Throw '*berhenti sendiri*event log: The zapret-id DPI bypass service terminated unexpectedly.*'
    }
    It 'Start-Service gagal -> throw bawa pesannya' {
        Mock Start-Service { throw 'Failed to start service' }
        { Start-ZidService -Confirm:$false } | Should -Throw '*gagal jalan: Failed to start service*'
    }
}

Describe 'Stop-ZidService' {
    BeforeAll {
        Mock Stop-Process { }
        Mock Write-ZidLog { }
        function Get-FakeController([scriptblock]$Wait = {}) {
            $controller = [pscustomobject]@{ Stopped = $false }
            $controller | Add-Member -MemberType ScriptMethod -Name Stop -Value { $this.Stopped = $true }
            $controller | Add-Member -MemberType ScriptMethod -Name WaitForStatus -Value $Wait
            $controller
        }
    }
    It 'belum ada / udah Stopped -> nggak nyentuh apa pun' {
        Mock Get-Service { throw 'nggak boleh dipanggil' }
        Mock Get-ZidServiceState { Get-FakeState -Exists $false -State '' }
        { Stop-ZidService -Confirm:$false } | Should -Not -Throw
        Mock Get-ZidServiceState { Get-FakeState -State 'Stopped' }
        { Stop-ZidService -Confirm:$false } | Should -Not -Throw
    }
    It 'jalan -> Stop() + tunggu, nggak ada yang di-kill' {
        $script:Controller = Get-FakeController
        Mock Get-Service { $script:Controller }
        Mock Get-ZidServiceState { Get-FakeState -State 'Running' }
        Stop-ZidService -Confirm:$false
        $script:Controller.Stopped | Should -BeTrue
        Should -Invoke Stop-Process -Times 0 -Exactly
    }
    It 'nggak berhenti dalam batas waktu -> kill PID service itu aja' {
        Mock Get-Service { Get-FakeController -Wait { throw 'Time out has expired' } }
        Mock Get-ZidServiceState { $s = Get-FakeState -State 'Running'; $s.ProcessId = 4321; $s }
        Stop-ZidService -Confirm:$false
        Should -Invoke Stop-Process -Times 1 -Exactly -ParameterFilter { $Id -eq 4321 }
    }
}

Describe 'Copy-ZidEngine' {
    BeforeAll {
        $script:Source = Join-Path $TestDrive 'vendor\zapret-winws'
        New-Item -ItemType Directory -Path (Join-Path $script:Source 'windivert.filter') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:Source 'winws.exe') -Value 'a' -NoNewline -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $script:Source 'windivert.filter\quic.txt') -Value 'q' -NoNewline -Encoding ASCII
        $bytes = [Text.Encoding]::ASCII.GetBytes('a')
        $hash = -join ([Security.Cryptography.SHA256]::Create().ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') })
        $script:CopyLock = [pscustomobject]@{ files = [pscustomobject]@{ 'zapret-winws/winws.exe' = $hash } }
        $script:Destination = Join-Path $TestDrive 'pf\zapret-id\zapret-winws'
    }
    It 'salin utuh (subfolder ikut), hash dicek' {
        Copy-ZidEngine -Source $script:Source -Destination $script:Destination -Lock $script:CopyLock -Confirm:$false
        Test-Path -LiteralPath (Join-Path $script:Destination 'winws.exe') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:Destination 'windivert.filter\quic.txt') | Should -BeTrue
    }
    It 'file yang isinya udah sama nggak disentuh (WinDivert64.sys yang lagi di-load kernel kekunci)' {
        Set-Content -LiteralPath (Join-Path $script:Destination 'windivert.filter\quic.txt') -Value 'rusak' -NoNewline -Encoding ASCII
        # Image driver yang ke-map kernel: boleh dibaca, nggak boleh ditimpa / dihapus.
        $locked = [IO.File]::Open((Join-Path $script:Destination 'winws.exe'), 'Open', 'Read', 'Read')
        try {
            { Copy-ZidEngine -Source $script:Source -Destination $script:Destination -Lock $script:CopyLock -Confirm:$false } | Should -Not -Throw
        }
        finally { $locked.Dispose() }
        Get-Content -LiteralPath (Join-Path $script:Destination 'windivert.filter\quic.txt') -Raw | Should -BeExactly 'q'
    }
    It 'hasil salinan nggak cocok lock -> throw' {
        $lock = [pscustomobject]@{ files = [pscustomobject]@{ 'zapret-winws/winws.exe' = ('0' * 64) } }
        { Copy-ZidEngine -Source $script:Source -Destination $script:Destination -Lock $lock -Confirm:$false } | Should -Throw '*nggak cocok*'
    }
    It 'tujuan bukan ...\zapret-id\zapret-winws -> throw sebelum nulis apa pun' {
        $other = Join-Path $TestDrive 'penting'
        New-Item -ItemType Directory -Path $other -Force | Out-Null
        { Copy-ZidEngine -Source $script:Source -Destination $other -Lock $script:CopyLock -Confirm:$false } | Should -Throw '*nggak wajar*'
        @(Get-ChildItem -LiteralPath $other) | Should -BeNullOrEmpty
    }
}

Describe 'Enable-ZidBypass (zid on)' {
    BeforeAll {
        $script:Hostlist = Join-Path $TestDrive 'hostlist.txt'
        $script:Bypass = [pscustomobject]@{
            needBypass = $true; source = 'preset P3b'; domains = @('situs-a.example'); usesTs = $false
            profiles = @([pscustomobject]@{ Kind = 'tls'; Strategy = '--dpi-desync=fake,multidisorder --dpi-desync-fooling=badseq'; Source = 'preset P3b' })
        }
        Mock Write-ZidLog { }
        Mock Get-ZidNetworkKey { [pscustomobject]@{ Key = 'k1'; Name = 'hotspot 3' } }
        Mock Get-ZidHostlistPath { $script:Hostlist }
        Mock Get-ZidBundlePath { 'C:\zid\vendor\zapret-win-bundle' }
        Mock Test-ZidBundle { [pscustomobject]@{ Ok = $true; Problems = @() } }
        Mock Get-ZidConflict { @() }
        Mock Test-ZidAdmin { $true }
        Mock Test-ZidEngineArgument { [pscustomobject]@{ Ok = $true; ExitCode = 0; Output = 'command line parameters verified' } }
        Mock Test-ZidEngineCopy { [pscustomobject]@{ Ok = $false; Problems = @('winws.exe nggak ada') } }
        Mock Test-ZidSite { [pscustomobject]@{ Domain = $Domain; Status = 'OK'; Detail = 'http 200'; Attempts = 10; Ok = 10 } }
    }
    BeforeEach {
        Set-Content -LiteralPath $script:Hostlist -Value 'situs-a.example' -Encoding ASCII
        Mock Get-ZidNetworkProfile { $script:Bypass }
        Mock Get-ZidServiceState { Get-FakeState -Exists $false -State '' -StartMode '' -PathName '' -Description '' }
        Mock Invoke-ZidServiceAction { }
    }
    It 'belum ada profil -> gagal, suruh probe, service nggak disentuh' {
        Mock Get-ZidNetworkProfile { $null }
        $run = Get-CommandRun { Enable-ZidBypass -Confirm:$false }
        $run.Error.FullyQualifiedErrorId | Should -Be 'ZidHandled'
        $run.Text | Should -Match 'belum ada profil'
        $run.Text | Should -Match '\.\\zid\.ps1 probe'
        Should -Invoke Invoke-ZidServiceAction -Times 0 -Exactly
    }
    It 'F7: service + --dry-run dapet --nlm-filter jaringan profil (winws diem di jaringan lain)' {
        $run = Get-CommandRun { Enable-ZidBypass -Confirm:$false }
        $run.Error | Should -BeNullOrEmpty
        Should -Invoke Test-ZidEngineArgument -Times 1 -Exactly -ParameterFilter { $Argument -contains '--nlm-filter=hotspot 3' }
        Should -Invoke Invoke-ZidServiceAction -Times 1 -Exactly -ParameterFilter {
            ($Action | Where-Object Kind -EQ 'CreateService').BinaryPath.Contains('"--nlm-filter=hotspot 3"')
        }
        $run.Text | Should -Match 'service cuma aktif di jaringan hotspot 3'
    }
    It 'F7: nama jaringan ada koma -> filter dilewatin + peringatan' {
        Mock Get-ZidNetworkKey { [pscustomobject]@{ Key = 'k1'; Name = 'kafe, lt 2' } }
        $run = Get-CommandRun { Enable-ZidBypass -Confirm:$false }
        $run.Error | Should -BeNullOrEmpty
        Should -Invoke Test-ZidEngineArgument -Times 1 -Exactly -ParameterFilter { -not (($Argument -join ' ') -match 'nlm-filter') }
        $run.Text | Should -Match 'nama jaringan ada koma'
    }
    It 'F7: jaringan nggak butuh bypass + service dikunci ke jaringan lain -> cukup info, nggak nyaranin off' {
        Mock Get-ZidNetworkProfile { [pscustomobject]@{ needBypass = $false; source = 'tanpa bypass' } }
        Mock Get-ZidNetworkKey { [pscustomobject]@{ Key = 'k2'; Name = 'rumah' } }
        Mock Get-ZidServiceState { Get-FakeState -PathName '"C:\x\winws.exe" --comment=zapret-id "--nlm-filter=hotspot 3" --wf-tcp=443' }
        $run = Get-CommandRun { Enable-ZidBypass -Confirm:$false }
        $run.Text | Should -Match 'service cuma aktif di jaringan hotspot 3'
        $run.Text | Should -Not -Match '\.\\zid\.ps1 off'
        Should -Invoke Invoke-ZidServiceAction -Times 0 -Exactly
    }
    It 'jaringan nggak butuh bypass + service masih jalan -> nggak ngubah apa pun, saranin off' {
        Mock Get-ZidNetworkProfile { [pscustomobject]@{ needBypass = $false; source = 'tanpa bypass' } }
        Mock Get-ZidServiceState { Get-FakeState -Description 'zapret-id: winws pakai profil jaringan hotspot 3' }
        $run = Get-CommandRun { Enable-ZidBypass -Confirm:$false }
        $run.Error | Should -BeNullOrEmpty
        $run.Text | Should -Match 'nggak butuh bypass'
        $run.Text | Should -Match '\.\\zid\.ps1 off'
        Should -Invoke Invoke-ZidServiceAction -Times 0 -Exactly
    }
    It 'hostlist kosong -> gagal sebelum service disentuh' {
        Set-Content -LiteralPath $script:Hostlist -Value '# cuma komentar' -Encoding ASCII
        $run = Get-CommandRun { Enable-ZidBypass -Confirm:$false }
        $run.Error.FullyQualifiedErrorId | Should -Be 'ZidHandled'
        $run.Text | Should -Match 'hostlist kosong'
        Should -Invoke Invoke-ZidServiceAction -Times 0 -Exactly
    }
    It 'winws lain jalan -> gagal, pid disebut, nggak di-kill' {
        Mock Get-ZidConflict { [pscustomobject]@{ Label = 'winws'; Kind = 'WinDivert'; Source = 'proses'; Name = 'winws'; Running = $true; ProcessId = 999 } }
        Mock Stop-Process { }
        $run = Get-CommandRun { Enable-ZidBypass -Confirm:$false }
        $run.Error.FullyQualifiedErrorId | Should -Be 'ZidHandled'
        $run.Text | Should -Match 'winws \(pid 999\)'
        Should -Invoke Stop-Process -Times 0 -Exactly
        Should -Invoke Invoke-ZidServiceAction -Times 0 -Exactly
    }
    It '--dry-run nolak -> gagal sebelum service disentuh' {
        Mock Test-ZidEngineArgument { [pscustomobject]@{ Ok = $false; ExitCode = 1; Output = 'invalid option' } }
        $run = Get-CommandRun { Enable-ZidBypass -Confirm:$false }
        $run.Error.FullyQualifiedErrorId | Should -Be 'ZidHandled'
        $run.Text | Should -Match 'argumen ditolak --dry-run'
        Should -Invoke Invoke-ZidServiceAction -Times 0 -Exactly
    }
    It 'jalur normal: --dry-run pakai winws vendor, service pakai salinan Program Files' {
        $run = Get-CommandRun { Enable-ZidBypass -Confirm:$false }
        $run.Error | Should -BeNullOrEmpty
        Should -Invoke Test-ZidEngineArgument -Times 1 -Exactly -ParameterFilter {
            $WinwsPath -eq 'C:\zid\vendor\zapret-win-bundle\zapret-winws\winws.exe' -and ($Argument -join ' ') -match '--dpi-desync-fooling=badseq'
        }
        Should -Invoke Invoke-ZidServiceAction -Times 1 -Exactly -ParameterFilter {
            $kinds = @($Action | ForEach-Object { $_.Kind })
            $create = $Action | Where-Object Kind -EQ 'CreateService'
            ($kinds -join ',') -eq 'CopyEngine,CreateService,StartService' -and
            $create.BinaryPath.StartsWith('"' + (Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'zapret-id\zapret-winws\winws.exe') + '" ') -and
            $create.BinaryPath.Contains("--hostlist=$script:Hostlist") -and
            $create.ServiceDescription -match 'hotspot 3 \(k1\), preset P3b'
        }
        $run.Text | Should -Match '\+ situs-a\.example - OK - 10/10 ok'
        $run.Text | Should -Match '\.\\zid\.ps1 off'
    }
    It 'REGRESI 2026-12-01: verifikasi jalanin 10 percobaan penuh (sempat 1/3 OK kebetulan di Telkomsel)' {
        Mock Test-ZidSite { [pscustomobject]@{ Domain = $Domain; Status = 'DPI_RESET'; Detail = 'curl: (35) reset'; Attempts = 10; Ok = 4 } }
        $run = Get-CommandRun { Enable-ZidBypass -Confirm:$false }
        Should -Invoke Test-ZidSite -Scope It -ParameterFilter { $Attempts -eq 10 -and $AllAttempts }
        $run.Text | Should -Match 'x situs-a\.example - DPI_RESET - 4/10 ok'
        $run.Text | Should -Match 'strateginya mungkin udah basi'
    }
    It '-WinwsLog -> --debug=@(folder data)\logs\winws-debug.log ikut di binPath dan di --dry-run' {
        $log = Join-Path $env:ZID_DATA_DIR 'logs\winws-debug.log'
        $run = Get-CommandRun { Enable-ZidBypass -WinwsLog -Confirm:$false }
        $run.Error | Should -BeNullOrEmpty
        Should -Invoke Test-ZidEngineArgument -Times 1 -Exactly -Scope It -ParameterFilter { $Argument -contains "--debug=@$log" }
        Should -Invoke Invoke-ZidServiceAction -Times 1 -Exactly -Scope It -ParameterFilter {
            ($Action | Where-Object Kind -EQ 'CreateService').BinaryPath -match ([regex]::Escape(" --comment=zapret-id --debug=@$log "))
        }
        $run.Text | Should -Match 'log debug winws nyala'
    }
    It '-WinwsLog: folder data ber-spasi -> path debug di-quote' {
        $saved = $env:ZID_DATA_DIR
        try {
            $env:ZID_DATA_DIR = Join-Path $TestDrive 'data spasi'
            [void](Get-CommandRun { Enable-ZidBypass -WinwsLog -Confirm:$false })
            $log = Join-Path $env:ZID_DATA_DIR 'logs\winws-debug.log'
            Should -Invoke Test-ZidEngineArgument -Scope It -ParameterFilter { $Argument -contains ('--debug=@"{0}"' -f $log) }
        }
        finally { $env:ZID_DATA_DIR = $saved }
    }
    It 'tanpa -WinwsLog -> nggak ada --debug (log debug cepet gede, jangan nyala diam-diam)' {
        [void](Get-CommandRun { Enable-ZidBypass -Confirm:$false })
        Should -Invoke Invoke-ZidServiceAction -Times 1 -Exactly -Scope It -ParameterFilter {
            ($Action | Where-Object Kind -EQ 'CreateService').BinaryPath -notmatch '--debug'
        }
    }
    It 'udah jalan pakai profil yang sama -> nggak ada aksi, tetap verifikasi' {
        Mock Test-ZidEngineCopy { [pscustomobject]@{ Ok = $true; Problems = @() } }
        $script:Captured = $null
        Mock Invoke-ZidServiceAction { $script:Captured = $Action }
        # Ambil binPath + description yang bakal diminta dari run pertama (service belum ada).
        [void](Get-CommandRun { Enable-ZidBypass -Confirm:$false })
        $create = $script:Captured | Where-Object Kind -EQ 'CreateService'
        Mock Get-ZidServiceState { Get-FakeState -PathName $create.BinaryPath -Description $create.ServiceDescription }
        Mock Invoke-ZidServiceAction { throw 'nggak boleh dipanggil' }
        $run = Get-CommandRun { Enable-ZidBypass -Confirm:$false }
        $run.Error | Should -BeNullOrEmpty
        $run.Text | Should -Match 'service udah jalan pakai profil ini'
        Should -Invoke Test-ZidSite -Scope It
    }
    It '-WhatIf -> plan diterusin pakai WhatIf, nggak ada verifikasi' {
        $run = Get-CommandRun { Enable-ZidBypass -WhatIf }
        $run.Error | Should -BeNullOrEmpty
        Should -Invoke Invoke-ZidServiceAction -Times 1 -Exactly -ParameterFilter { $WhatIf }
        Should -Invoke Test-ZidSite -Times 0 -Exactly -Scope It
    }
    It 'non-admin -WhatIf -> --dry-run dilewatin dan dibilang' {
        Mock Test-ZidAdmin { $false }
        $run = Get-CommandRun { Enable-ZidBypass -WhatIf }
        $run.Text | Should -Match '--dry-run dilewatin'
        Should -Invoke Test-ZidEngineArgument -Times 0 -Exactly -Scope It
    }
    It 'verifikasi DNS_BLOCKED -> saranin dns on' {
        Mock Test-ZidSite { [pscustomobject]@{ Domain = $Domain; Status = 'DNS_BLOCKED'; Detail = 'resolve ke ip blokir'; Attempts = 1; Ok = 0 } }
        $run = Get-CommandRun { Enable-ZidBypass -Confirm:$false }
        $run.Text | Should -Match '\.\\zid\.ps1 dns on'
    }
    It 'service gagal start -> gagal + saranin probe (yang nampilin pesan winws)' {
        Mock Invoke-ZidServiceAction { throw 'service zapret-id gagal jalan: berhenti sendiri (state stopped)' }
        $run = Get-CommandRun { Enable-ZidBypass -Confirm:$false }
        $run.Error.FullyQualifiedErrorId | Should -Be 'ZidHandled'
        $run.Text | Should -Match 'berhenti sendiri'
        $run.Text | Should -Match '\.\\zid\.ps1 probe'
    }
}

Describe 'Disable-ZidBypass (zid off)' {
    BeforeAll {
        Mock Write-ZidLog { }
    }
    BeforeEach {
        Mock Invoke-ZidServiceAction { }
    }
    It 'belum pernah dipasang -> sukses, nggak ada aksi' {
        Mock Get-ZidServiceState { Get-FakeState -Exists $false -State '' -StartMode '' }
        $run = Get-CommandRun { Disable-ZidBypass -Confirm:$false }
        $run.Error | Should -BeNullOrEmpty
        $run.Text | Should -Match 'belum pernah dipasang'
        Should -Invoke Invoke-ZidServiceAction -Times 0 -Exactly
    }
    It 'jalan + auto -> stop + startup manual, DNS nggak disentuh' {
        Mock Get-ZidServiceState { Get-FakeState }
        $run = Get-CommandRun { Disable-ZidBypass -Confirm:$false }
        Should -Invoke Invoke-ZidServiceAction -Times 1 -Exactly -ParameterFilter {
            (@($Action | ForEach-Object { $_.Kind }) -join ',') -eq 'StopService,SetStartManual'
        }
        $run.Text | Should -Match 'bypass mati'
        $run.Text | Should -Match '\.\\zid\.ps1 dns off'
    }
    It 'udah stopped + manual -> bilang udah mati, nggak ada aksi' {
        Mock Get-ZidServiceState { Get-FakeState -State 'Stopped' -StartMode 'Manual' }
        $run = Get-CommandRun { Disable-ZidBypass -Confirm:$false }
        $run.Text | Should -Match 'bypass udah mati'
        Should -Invoke Invoke-ZidServiceAction -Times 0 -Exactly
    }
}

# Fase 6: belum diimplementasi. -Skip dicabut satu-satu pas diisi.
Describe 'ConvertTo-ZidNlmFilter / ConvertFrom-ZidNlmFilter (F7)' {
    It 'nama jaringan -> --nlm-filter=NAMA' {
        ConvertTo-ZidNlmFilter -NetworkName 'hotspot 3' | Should -BeExactly '--nlm-filter=hotspot 3'
    }
    It 'koma (pemisah daftar winws) / kosong -> string kosong' {
        ConvertTo-ZidNlmFilter -NetworkName 'kafe, lt 2' | Should -BeExactly ''
        ConvertTo-ZidNlmFilter -NetworkName '' | Should -BeExactly ''
    }
    It 'binPath -> nama jaringan, ber-quote maupun nggak' {
        ConvertFrom-ZidNlmFilter -PathName '"C:\x\winws.exe" --comment=zapret-id "--nlm-filter=hotspot 3" --wf-tcp=443' | Should -BeExactly 'hotspot 3'
        ConvertFrom-ZidNlmFilter -PathName '"C:\x\winws.exe" --nlm-filter=rumah --wf-tcp=443' | Should -BeExactly 'rumah'
    }
    It 'binPath tanpa filter (service versi lama) -> string kosong' {
        ConvertFrom-ZidNlmFilter -PathName '"C:\x\winws.exe" --wf-tcp=443' | Should -BeExactly ''
    }
}

Describe 'ConvertTo-ZidUninstallPlan (F6)' {
    BeforeAll {
        function Get-Plan {
            param([object]$State = (Get-FakeState), [object[]]$OwnProcess = @(), [object[]]$DriverService = @(),
                [bool]$InstallRootExists = $true, [bool]$RemoveDriver = $false, [bool]$OtherStack = $false)
            , @(ConvertTo-ZidUninstallPlan -State $State -OwnProcess $OwnProcess -DriverService $DriverService `
                    -InstallRoot 'C:\Program Files\zapret-id' -InstallRootExists $InstallRootExists -RemoveDriver $RemoveDriver -OtherStack $OtherStack)
        }
        function Get-Driver([string]$Name, [string]$State = 'Running') { [pscustomobject]@{ Name = $Name; State = $State } }
    }
    It 'service jalan + engine ada -> StopService, DeleteService, RemoveInstallRoot' {
        $plan = Get-Plan
        Get-PlanKind $plan | Should -Be @('StopService', 'DeleteService', 'RemoveInstallRoot')
        ($plan | Where-Object Kind -EQ 'RemoveInstallRoot').Path | Should -Be 'C:\Program Files\zapret-id'
    }
    It 'service udah Stopped -> nggak ada StopService' {
        Get-PlanKind (Get-Plan -State (Get-FakeState -State 'Stopped')) | Should -Be @('DeleteService', 'RemoveInstallRoot')
    }
    It 'udah bersih -> plan kosong (idempoten)' {
        (Get-Plan -State (Get-FakeState -Exists $false -State '') -InstallRootExists $false).Count | Should -Be 0
    }
    It 'winws zid nyisa -> StopProcess per PID, sebelum DeleteService (file engine nggak kekunci)' {
        $own = @([pscustomobject]@{ Id = 11; Name = 'winws'; Path = 'a' }, [pscustomobject]@{ Id = 22; Name = 'winws2'; Path = 'b' })
        $plan = Get-Plan -OwnProcess $own
        Get-PlanKind $plan | Should -Be @('StopService', 'StopProcess', 'StopProcess', 'DeleteService', 'RemoveInstallRoot')
        @($plan | Where-Object Kind -EQ 'StopProcess' | ForEach-Object Id) | Should -Be @(11, 22)
    }
    It '-RemoveDriver -> driver yang jalan di-stop dulu, semua yang kedaftar dihapus' {
        $plan = Get-Plan -RemoveDriver $true -DriverService @((Get-Driver 'WinDivert'), (Get-Driver 'WinDivert14' 'Stopped'))
        Get-PlanKind $plan | Should -Be @('StopService', 'DeleteService', 'RemoveInstallRoot', 'StopDriver', 'DeleteDriver', 'DeleteDriver')
        @($plan | Where-Object Kind -EQ 'DeleteDriver' | ForEach-Object Name) | Should -Be @('WinDivert', 'WinDivert14')
    }
    It '-RemoveDriver + stack lain jalan -> driver nggak masuk plan (U4)' {
        Get-PlanKind (Get-Plan -RemoveDriver $true -OtherStack $true -DriverService @(Get-Driver 'WinDivert')) |
            Should -Be @('StopService', 'DeleteService', 'RemoveInstallRoot')
    }
    It 'tanpa -RemoveDriver -> driver nggak disentuh' {
        Get-PlanKind (Get-Plan -DriverService @(Get-Driver 'WinDivert')) | Should -Not -Contain 'DeleteDriver'
    }
}

Describe 'Get-ZidOwnWinwsProcess (F6)' {
    BeforeEach {
        Mock Get-Process {
            @(
                [pscustomobject]@{ Id = 1; Name = 'winws'; Path = 'C:\Program Files\zapret-id\zapret-winws\winws.exe' }
                [pscustomobject]@{ Id = 2; Name = 'winws'; Path = 'C:\zid\vendor\zapret-win-bundle\blockcheck\zapret\nfq\winws.exe' }
                [pscustomobject]@{ Id = 3; Name = 'winws'; Path = 'C:\flowseal\bin\winws.exe' }
                [pscustomobject]@{ Id = 4; Name = 'winws2'; Path = 'C:\Program Files\zapret-id-palsu\winws2.exe' }
                [pscustomobject]@{ Id = 5; Name = 'winws'; Path = $null }
            )
        }
    }
    It 'cuma winws dari install root / vendor zid (U1); stack lain, folder mirip, path nggak kebaca -> nggak ikut' {
        $own = @(Get-ZidOwnWinwsProcess -Root 'C:\Program Files\zapret-id', 'C:\zid\vendor\zapret-win-bundle\')
        @($own | ForEach-Object Id) | Should -Be @(1, 2)
        Should -Invoke Get-Process -ParameterFilter { @($Name) -contains 'winws' -and @($Name) -contains 'winws2' }
    }
}

Describe 'Get-ZidDriverServiceState (F6)' {
    It 'service driver yang kedaftar -> Name + State, dari Win32_SystemDriver' {
        Mock Get-CimInstance { [pscustomobject]@{ Name = 'WinDivert'; State = 'Running' } }
        $d = @(Get-ZidDriverServiceState)
        $d[0].Name | Should -Be 'WinDivert'
        $d[0].State | Should -Be 'Running'
        Should -Invoke Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_SystemDriver' -and $Filter -match 'WinDivert14' -and $Filter -match 'monkey' }
    }
    It 'nggak ada yang kedaftar -> kosong, bukan error (WinDivert nggak permanen)' {
        Mock Get-CimInstance { }
        @(Get-ZidDriverServiceState).Count | Should -Be 0
    }
}

Describe 'Invoke-ZidServiceAction aksi uninstall (F6)' {
    BeforeEach {
        Mock Remove-ZidService { }
        Mock Stop-Process { }
        Mock Remove-Item { }
        Mock Invoke-ZidSc { [pscustomobject]@{ ExitCode = 0; Output = '' } }
        Mock Write-ZidLog { }
    }
    It 'plan uninstall dijalanin pakai fungsi yang bener' {
        $plan = @(ConvertTo-ZidUninstallPlan -State (Get-FakeState -State 'Stopped') -OwnProcess @([pscustomobject]@{ Id = 7; Name = 'winws' }) `
                -DriverService @([pscustomobject]@{ Name = 'WinDivert'; State = 'Running' }) -InstallRoot 'C:\Program Files\zapret-id' `
                -InstallRootExists $true -RemoveDriver $true -OtherStack $false)
        Invoke-ZidServiceAction -Action $plan -Command 'uninstall' -Confirm:$false
        Should -Invoke Stop-Process -Times 1 -Exactly -ParameterFilter { $Id -eq 7 -and $Force }
        Should -Invoke Remove-ZidService -Times 1 -Exactly
        Should -Invoke Remove-Item -Times 1 -Exactly -ParameterFilter { $LiteralPath -eq 'C:\Program Files\zapret-id' -and $Recurse }
        Should -Invoke Invoke-ZidSc -Times 1 -Exactly -ParameterFilter { ($Argument -join ' ') -eq 'stop WinDivert' }
        Should -Invoke Invoke-ZidSc -Times 1 -Exactly -ParameterFilter { ($Argument -join ' ') -eq 'delete WinDivert' }
    }
    It 'stop driver gagal -> cuma warning, delete tetap jalan (driver bisa ilang sesudah reboot)' {
        Mock Invoke-ZidSc { [pscustomobject]@{ ExitCode = 1052; Output = 'gagal' } } -ParameterFilter { $Argument[0] -eq 'stop' }
        $plan = @([pscustomobject]@{ Kind = 'StopDriver'; Target = 'driver WinDivert'; Description = 'stop driver'; Name = 'WinDivert' }
            [pscustomobject]@{ Kind = 'DeleteDriver'; Target = 'driver WinDivert'; Description = 'hapus'; Name = 'WinDivert' })
        { Invoke-ZidServiceAction -Action $plan -Command 'uninstall' -Confirm:$false } | Should -Not -Throw
        Should -Invoke Write-ZidLog -ParameterFilter { $Level -eq 'Warn' -and $Message -match '1052' }
        Should -Invoke Invoke-ZidSc -Times 1 -Exactly -ParameterFilter { $Argument[0] -eq 'delete' }
    }
    It 'delete driver: udah nggak ada (1060) -> aman; error lain -> throw' {
        $plan = @([pscustomobject]@{ Kind = 'DeleteDriver'; Target = 'driver WinDivert'; Description = 'hapus'; Name = 'WinDivert' })
        Mock Invoke-ZidSc { [pscustomobject]@{ ExitCode = 1060; Output = '' } }
        { Invoke-ZidServiceAction -Action $plan -Command 'uninstall' -Confirm:$false } | Should -Not -Throw
        Mock Invoke-ZidSc { [pscustomobject]@{ ExitCode = 5; Output = 'Access is denied.' } }
        { Invoke-ZidServiceAction -Action $plan -Command 'uninstall' -Confirm:$false } | Should -Throw '*5*'
    }
}

Describe 'Remove-ZidService (F6)' {
    BeforeEach {
        Mock Write-ZidLog { }
        Mock Start-Sleep { }
    }
    It 'service belum ada -> sc.exe nggak dipanggil' {
        Mock Get-ZidServiceState { Get-FakeState -Exists $false -State '' }
        Mock Invoke-ZidSc { }
        Remove-ZidService -Confirm:$false
        Should -Invoke Invoke-ZidSc -Times 0 -Exactly
    }
    It 'sc.exe delete sukses -> tunggu sampai ilang' {
        $script:Polls = 0
        Mock Get-ZidServiceState { $script:Polls++; Get-FakeState -Exists ($script:Polls -lt 3) -State 'Stopped' }
        Mock Invoke-ZidSc { [pscustomobject]@{ ExitCode = 0; Output = '[SC] DeleteService SUCCESS' } }
        Remove-ZidService -Confirm:$false
        Should -Invoke Invoke-ZidSc -Times 1 -Exactly -ParameterFilter { ($Argument -join ' ') -eq 'delete zapret-id' }
        $script:Polls | Should -Be 3
    }
    It 'ditandain hapus (1072) dan masih kedaftar sampai timeout -> warning, nggak throw' {
        Mock Get-ZidServiceState { Get-FakeState -State 'Stopped' }
        Mock Invoke-ZidSc { [pscustomobject]@{ ExitCode = 1072; Output = 'marked for deletion' } }
        { Remove-ZidService -TimeoutSeconds 1 -Confirm:$false } | Should -Not -Throw
        Should -Invoke Write-ZidLog -ParameterFilter { $Level -eq 'Warn' -and $Message -match 'ditandain hapus' }
    }
    It 'error lain -> throw bawa kode + pesan sc.exe' {
        Mock Get-ZidServiceState { Get-FakeState -State 'Stopped' }
        Mock Invoke-ZidSc { [pscustomobject]@{ ExitCode = 5; Output = 'Access is denied.' } }
        { Remove-ZidService -Confirm:$false } | Should -Throw '*Access is denied*'
    }
}

# Cek admin dilakuin zid.ps1 (perintah Admin = $true ditolak kecuali -WhatIf), bukan di sini.
Describe 'Uninstall-ZidAll (F6)' {
    BeforeEach {
        $script:Root = Join-Path $TestDrive ('pf-' + [guid]::NewGuid().ToString('N'))
        [void](New-Item -ItemType Directory -Path $script:Root)
        Mock Get-ZidInstallRoot { $script:Root }
        Mock Get-ZidBundlePath { 'C:\zid\vendor\zapret-win-bundle' }
        Mock Get-ZidServiceState { Get-FakeState -State 'Stopped' -StartMode 'Manual' }
        Mock Get-ZidOwnWinwsProcess { }
        Mock Get-ZidConflict { }
        Mock Get-ZidDriverServiceState { }
        Mock Get-ZidDnsBackup { [pscustomobject]@{ adapters = @([pscustomobject]@{ NetworkName = 'rumah'; InterfaceAlias = 'Wi-Fi' }) } }
        Mock Restore-ZidDnsState { [pscustomobject]@{ Restored = 1; Remaining = @() } }
        Mock Invoke-ZidServiceAction { if (-not $WhatIfPreference) { Get-ZidServiceState | Out-Null } }
        Mock Get-ZidBrowserBackup { $null }
        Mock Restore-ZidBrowserPolicy { [pscustomobject]@{ Changed = 3; Archive = 'x' } }
        Mock Write-ZidLog { }
    }
    It 'policy browser pernah dipasang zid -> ikut dibalikin (rollback total)' {
        Mock Get-ZidBrowserBackup { [pscustomobject]@{ browsers = @() } }
        $run = Get-CommandRun { Uninstall-ZidAll -Confirm:$false }
        Should -Invoke Restore-ZidBrowserPolicy -Times 1 -Exactly
        $run.Text | Should -Match 'policy browser dibalikin - 3 nilai'
    }
    It 'cuma policy browser yang nyisa -> belum "udah bersih", policy tetap dibalikin' {
        Mock Get-ZidServiceState { Get-FakeState -Exists $false -State '' }
        Remove-Item -LiteralPath $script:Root
        Mock Get-ZidDnsBackup { $null }
        Mock Get-ZidBrowserBackup { [pscustomobject]@{ browsers = @() } }
        $run = Get-CommandRun { Uninstall-ZidAll -Confirm:$false }
        $run.Text | Should -Not -Match 'udah bersih'
        Should -Invoke Restore-ZidBrowserPolicy -Times 1 -Exactly
    }
    It 'jalur normal: service + engine dihapus, dns dibalikin, %ProgramData% disimpen dan path-nya ditampilin (U3)' {
        # Sebelum uninstall service ada (Stopped), sesudahnya udah ilang.
        $script:First = $true
        Mock Get-ZidServiceState {
            if ($script:First) { $script:First = $false; return (Get-FakeState -State 'Stopped') }
            Get-FakeState -Exists $false -State ''
        }
        $run = Get-CommandRun { Uninstall-ZidAll -Confirm:$false }
        $run.Error | Should -BeNullOrEmpty
        Should -Invoke Invoke-ZidServiceAction -Times 1 -Exactly -ParameterFilter {
            (@($Action | ForEach-Object Kind) -join ',') -eq 'DeleteService,RemoveInstallRoot' -and $Command -eq 'uninstall'
        }
        Should -Invoke Restore-ZidDnsState -Times 1 -Exactly
        $run.Text | Should -Match 'service zapret-id dihapus'
        $run.Text | Should -Match 'dns jaringan ini dibalikin'
        $run.Text | Should -Match ([regex]::Escape($env:ZID_DATA_DIR))
        $run.Text | Should -Match 'zid udah dicabut'
    }
    It '-WhatIf -> aksi service + dns dikirim pakai -WhatIf, nggak ada ringkasan "dihapus"' {
        $run = Get-CommandRun { Uninstall-ZidAll -WhatIf }
        Should -Invoke Invoke-ZidServiceAction -Times 1 -Exactly -ParameterFilter { $WhatIfPreference -or $WhatIf }
        Should -Invoke Restore-ZidDnsState -Times 1 -Exactly -ParameterFilter { $WhatIfPreference -or $WhatIf }
        $run.Text | Should -Match '-WhatIf'
        $run.Text | Should -Not -Match 'dihapus'
    }
    It 'backup dns masih punya jaringan lain -> dikasih tau nama jaringannya + dns off (U2)' {
        Mock Restore-ZidDnsState { [pscustomobject]@{ Restored = 1; Remaining = @([pscustomobject]@{ NetworkName = 'hotspot 3'; InterfaceAlias = 'Wi-Fi' }) } }
        $run = Get-CommandRun { Uninstall-ZidAll -Confirm:$false }
        $run.Text | Should -Match 'jaringan lain masih pakai dns zid - hotspot 3'
        $run.Text | Should -Match 'sambung ke hotspot 3, terus: \.\\zid\.ps1 dns off'
        $run.Text | Should -Not -Match 'zid udah dicabut'
    }
    It 'CHECKPOINT 2026-12-02: -WhatIf, jaringan ini udah nggak ada di backup -> nggak bilang "dibalikin"' {
        Mock Restore-ZidDnsState { [pscustomobject]@{ Restored = 0; Remaining = @([pscustomobject]@{ NetworkName = 'hotspot 3'; InterfaceAlias = 'Wi-Fi' }) } }
        $text = (Get-CommandRun { Uninstall-ZidAll -WhatIf }).Text
        $text | Should -Not -Match 'dns jaringan ini dibalikin'
        $text | Should -Match 'jaringan ini nggak diubah zid'
    }
    It '-WhatIf + backup punya jaringan lain -> jaringan sisanya udah disebut' {
        Mock Restore-ZidDnsState { [pscustomobject]@{ Restored = 1; Remaining = @([pscustomobject]@{ NetworkName = 'hotspot 3'; InterfaceAlias = 'Wi-Fi' }) } }
        (Get-CommandRun { Uninstall-ZidAll -WhatIf }).Text | Should -Match 'jaringan lain masih pakai dns zid - hotspot 3'
    }
    It 'kedua kalinya -> "udah bersih", nggak ada aksi' {
        Mock Get-ZidServiceState { Get-FakeState -Exists $false -State '' }
        Remove-Item -LiteralPath $script:Root
        Mock Get-ZidDnsBackup { $null }
        $run = Get-CommandRun { Uninstall-ZidAll -Confirm:$false }
        $run.Text | Should -Match 'udah bersih'
        Should -Invoke Invoke-ZidServiceAction -Times 0 -Exactly
        Should -Invoke Restore-ZidDnsState -Times 0 -Exactly
    }
    It 'service gagal dihapus -> dns TETAP dibalikin, perintah gagal (ZidHandled)' {
        Mock Invoke-ZidServiceAction { throw 'sc.exe delete zapret-id gagal (5): Access is denied.' }
        $run = Get-CommandRun { Uninstall-ZidAll -Confirm:$false }
        Should -Invoke Restore-ZidDnsState -Times 1 -Exactly
        $run.Text | Should -Match 'service/engine gagal dihapus'
        $run.Error.FullyQualifiedErrorId | Should -Be 'ZidHandled'
    }
    It '-RemoveDriver + stack lain jalan -> driver dilewatin + peringatan; winws punya zid nggak dihitung stack lain' {
        Mock Get-ZidOwnWinwsProcess { [pscustomobject]@{ Id = 7; Name = 'winws'; Path = 'x' } }
        Mock Get-ZidDriverServiceState { [pscustomobject]@{ Name = 'WinDivert'; State = 'Running' } }
        Mock Get-ZidConflict {
            [pscustomobject]@{ Kind = 'WinDivert'; Source = 'proses'; Name = 'winws'; Running = $true; ProcessId = 7 }
            [pscustomobject]@{ Kind = 'WinDivert'; Source = 'service'; Name = 'GoodbyeDPI'; Running = $true; ProcessId = $null }
        }
        $run = Get-CommandRun { Uninstall-ZidAll -RemoveDriver -Confirm:$false }
        $run.Text | Should -Match 'driver windivert nggak dihapus - GoodbyeDPI'
        Should -Invoke Invoke-ZidServiceAction -ParameterFilter { @($Action | Where-Object Kind -Like '*Driver').Count -eq 0 }
    }
    It '-RemoveDriver, cuma winws punya zid -> driver ikut dihapus, info reboot' {
        Mock Get-ZidOwnWinwsProcess { [pscustomobject]@{ Id = 7; Name = 'winws'; Path = 'x' } }
        Mock Get-ZidDriverServiceState { [pscustomobject]@{ Name = 'WinDivert'; State = 'Running' } }
        Mock Get-ZidConflict { [pscustomobject]@{ Kind = 'WinDivert'; Source = 'proses'; Name = 'winws'; Running = $true; ProcessId = 7 } }
        $run = Get-CommandRun { Uninstall-ZidAll -RemoveDriver -Confirm:$false }
        Should -Invoke Invoke-ZidServiceAction -ParameterFilter { @($Action | Where-Object Kind -EQ 'DeleteDriver').Count -eq 1 }
        $run.Text | Should -Match 'reboot'
    }
}
