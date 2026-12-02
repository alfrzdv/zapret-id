# Bundle.Tests.ps1 -- Pester 5. Bundle palsu di TestDrive, download & signature di-mock.
# Satu test integrasi baca driver asli di vendor/ (di-skip kalau `zid setup` belum jalan).

BeforeDiscovery {
    $driver = Join-Path (Split-Path -Parent $PSScriptRoot) 'vendor\zapret-win-bundle\zapret-winws\WinDivert64.sys'
    $script:HasRealDriver = Test-Path -LiteralPath $driver
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..\src\Ui.ps1')
    . (Join-Path $PSScriptRoot '..\src\Log.ps1')
    . (Join-Path $PSScriptRoot '..\src\Bundle.ps1')

    $script:Saved = @{ ZID_COLOR = $env:ZID_COLOR; ZID_ASCII = $env:ZID_ASCII; ZID_DATA_DIR = $env:ZID_DATA_DIR }
    $env:ZID_COLOR = 'none'
    $env:ZID_ASCII = '1'
    $env:ZID_DATA_DIR = Join-Path $TestDrive 'data'

    $script:Sha = 'caf11b2d799325453e7eb9faa7217f771a268bfb'
    $script:Names = @(
        'zapret-winws/winws.exe', 'zapret-winws/winws2.exe', 'zapret-winws/WinDivert64.sys'
        'zapret-winws/WinDivert.dll', 'zapret-winws/cygwin1.dll'
    )

    function Initialize-FakeBundle([string]$Dir, [string]$Commit) {
        foreach ($name in $script:Names) {
            $file = Join-Path $Dir ($name -replace '/', '\')
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $file) | Out-Null
            Set-Content -LiteralPath $file -Value "isi $name" -NoNewline
        }
        if ($Commit) {
            @{ commit = $Commit } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $Dir '.zid-bundle.json')
        }
    }

    function Get-FakeLock([string]$Dir) {
        $files = [ordered]@{}
        foreach ($name in $script:Names) {
            $file = Join-Path $Dir ($name -replace '/', '\')
            $files[$name] = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
        }
        [pscustomobject]@{
            repo         = 'bol-van/zapret-win-bundle'
            commit       = 'caf11b2'
            commitFull   = $script:Sha
            files        = [pscustomobject]$files
            authenticode = [pscustomobject]@{ 'zapret-winws/WinDivert64.sys' = 'Microsoft Windows Hardware Compatibility Publisher' }
        }
    }

    # Zip gaya GitHub: satu folder root zapret-win-bundle-<sha>/.
    function Compress-FakeBundle([string]$SourceDir, [string]$ZipPath) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $wrap = Join-Path $TestDrive ('wrap-' + [guid]::NewGuid().ToString('N'))
        $root = Join-Path $wrap "zapret-win-bundle-$script:Sha"
        New-Item -ItemType Directory -Force -Path $root | Out-Null
        Copy-Item -Path (Join-Path $SourceDir '*') -Destination $root -Recurse
        [IO.Compression.ZipFile]::CreateFromDirectory($wrap, $ZipPath)
    }

    function Get-FakeSignature([bool]$Verified) {
        [pscustomobject]@{
            Status            = 'Valid'
            PrimarySigner     = 'CN=test'
            Publisher         = 'Microsoft Windows Hardware Compatibility Publisher'
            PublisherVerified = $Verified
            Reason            = $(if ($Verified) { '' } else { 'signature publisher nggak ketemu' })
        }
    }
}

AfterAll {
    $env:ZID_COLOR = $script:Saved.ZID_COLOR
    $env:ZID_ASCII = $script:Saved.ZID_ASCII
    $env:ZID_DATA_DIR = $script:Saved.ZID_DATA_DIR
}

Describe 'Get-ZidBundleLock' {
    It 'lock repo valid: commitFull 40 hex, minimal 5 binary inti' {
        $lock = Get-ZidBundleLock
        $lock.commitFull | Should -Match '^[0-9a-f]{40}$'
        @($lock.files.PSObject.Properties).Count | Should -BeGreaterOrEqual 5
    }
    It 'commitFull kosong -> error jelas' {
        $path = Join-Path $TestDrive 'lock-kosong.json'
        '{ "repo": "x/y", "commitFull": null, "files": {} }' | Set-Content -LiteralPath $path
        { Get-ZidBundleLock -Path $path } | Should -Throw '*commitFull*'
    }
}

Describe 'Test-ZidBundle' {
    BeforeEach {
        $script:Dir = Join-Path $TestDrive ('b-' + [guid]::NewGuid().ToString('N'))
        Initialize-FakeBundle -Dir $script:Dir -Commit $script:Sha
        $script:Lock = Get-FakeLock -Dir $script:Dir
        Mock Get-ZidDriverSignature { Get-FakeSignature -Verified $true }
    }

    It 'bundle lengkap -> Ok' {
        $r = Test-ZidBundle -Path $script:Dir -Lock $script:Lock
        $r.Installed | Should -BeTrue
        $r.Commit | Should -Be $script:Sha
        $r.Problems | Should -BeNullOrEmpty
        $r.Ok | Should -BeTrue
    }
    It 'folder nggak ada -> Installed false' {
        $r = Test-ZidBundle -Path (Join-Path $TestDrive 'nggak-ada') -Lock $script:Lock
        $r.Installed | Should -BeFalse
        $r.Ok | Should -BeFalse
    }
    It 'hash beda -> problem nyebut file-nya' {
        Set-Content -LiteralPath (Join-Path $script:Dir 'zapret-winws\winws.exe') -Value 'diubah'
        $r = Test-ZidBundle -Path $script:Dir -Lock $script:Lock
        $r.Ok | Should -BeFalse
        ($r.Problems -join ';') | Should -Match 'winws\.exe hash beda'
    }
    It 'file hilang -> problem' {
        Remove-Item -LiteralPath (Join-Path $script:Dir 'zapret-winws\cygwin1.dll')
        ($r = Test-ZidBundle -Path $script:Dir -Lock $script:Lock).Ok | Should -BeFalse
        ($r.Problems -join ';') | Should -Match 'cygwin1\.dll nggak ada'
    }
    It 'signature publisher nggak terverifikasi -> problem' {
        Mock Get-ZidDriverSignature { Get-FakeSignature -Verified $false }
        $r = Test-ZidBundle -Path $script:Dir -Lock $script:Lock
        $r.Ok | Should -BeFalse
        ($r.Problems -join ';') | Should -Match 'signature'
    }
    It 'commit beda dari lock -> problem' {
        @{ commit = 'deadbeef' } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $script:Dir '.zid-bundle.json')
        ($r = Test-ZidBundle -Path $script:Dir -Lock $script:Lock).Ok | Should -BeFalse
        ($r.Problems -join ';') | Should -Match 'commit'
    }
    It 'marker nggak ada -> problem commit' {
        Remove-Item -LiteralPath (Join-Path $script:Dir '.zid-bundle.json')
        ((Test-ZidBundle -Path $script:Dir -Lock $script:Lock).Problems -join ';') | Should -Match 'commit'
    }
}

Describe 'Expand-ZidBundleArchive' {
    It 'folder root zip dibuang' {
        $src = Join-Path $TestDrive 'src-expand'
        Initialize-FakeBundle -Dir $src -Commit $null
        $zip = Join-Path $TestDrive 'expand.zip'
        Compress-FakeBundle -SourceDir $src -ZipPath $zip
        $dest = Join-Path $TestDrive 'expanded'
        Expand-ZidBundleArchive -ZipPath $zip -Destination $dest
        Test-Path -LiteralPath (Join-Path $dest 'zapret-winws\winws.exe') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $dest "zapret-win-bundle-$script:Sha") | Should -BeFalse
    }
}

Describe 'Install-ZidBundle' {
    BeforeEach {
        $id = [guid]::NewGuid().ToString('N')
        $script:Vendor = Join-Path $TestDrive "vendor-$id"
        $src = Join-Path $TestDrive "src-$id"
        Initialize-FakeBundle -Dir $src -Commit $null
        $script:Lock = Get-FakeLock -Dir $src
        $script:Zip = Join-Path $TestDrive "zip-$id.zip"
        Compress-FakeBundle -SourceDir $src -ZipPath $script:Zip
        $script:Target = Join-Path $script:Vendor 'zapret-win-bundle'
        Mock Save-ZidBundleArchive { Copy-Item -LiteralPath $script:Zip -Destination $OutFile }
        Mock Get-ZidDriverSignature { Get-FakeSignature -Verified $true }
    }

    It 'download, verifikasi, pasang + marker, tanpa sisa file sementara' {
        Install-ZidBundle -VendorRoot $script:Vendor -Lock $script:Lock 6>$null
        Should -Invoke Save-ZidBundleArchive -Times 1 -Exactly
        Test-Path -LiteralPath (Join-Path $script:Target 'zapret-winws\winws.exe') | Should -BeTrue
        (Get-Content -LiteralPath (Join-Path $script:Target '.zid-bundle.json') -Raw | ConvertFrom-Json).commit | Should -Be $script:Sha
        @(Get-ChildItem -LiteralPath $script:Vendor -Force | Where-Object Name -NE 'zapret-win-bundle') | Should -BeNullOrEmpty
    }
    It 'download pakai URL archive commit yang di-pin' {
        Install-ZidBundle -VendorRoot $script:Vendor -Lock $script:Lock 6>$null
        Should -Invoke Save-ZidBundleArchive -ParameterFilter {
            $Url -eq "https://github.com/bol-van/zapret-win-bundle/archive/$script:Sha.zip"
        }
    }
    It 'udah terpasang dan valid -> nggak download lagi' {
        Install-ZidBundle -VendorRoot $script:Vendor -Lock $script:Lock 6>$null
        Install-ZidBundle -VendorRoot $script:Vendor -Lock $script:Lock 6>$null
        Should -Invoke Save-ZidBundleArchive -Times 1 -Exactly
    }
    It 'hash beda -> error, target nggak dibikin, sisa dibersihin' {
        $script:Lock.files.'zapret-winws/winws.exe' = ('0' * 64)
        { Install-ZidBundle -VendorRoot $script:Vendor -Lock $script:Lock 6>$null } | Should -Throw '*verifikasi*winws.exe*'
        Test-Path -LiteralPath $script:Target | Should -BeFalse
        @(Get-ChildItem -LiteralPath $script:Vendor -Force) | Should -BeNullOrEmpty
    }
    It 'verifikasi gagal -> bundle lama yang ada nggak disentuh' {
        Initialize-FakeBundle -Dir $script:Target -Commit 'lama'
        Set-Content -LiteralPath (Join-Path $script:Target 'penanda.txt') -Value 'lama'
        $script:Lock.files.'zapret-winws/winws.exe' = ('0' * 64)
        { Install-ZidBundle -VendorRoot $script:Vendor -Lock $script:Lock 6>$null } | Should -Throw
        Test-Path -LiteralPath (Join-Path $script:Target 'penanda.txt') | Should -BeTrue
    }
    It 'bundle rusak diganti yang baru' {
        Initialize-FakeBundle -Dir $script:Target -Commit 'lama'
        Set-Content -LiteralPath (Join-Path $script:Target 'penanda.txt') -Value 'lama'
        Install-ZidBundle -VendorRoot $script:Vendor -Lock $script:Lock 6>$null
        Test-Path -LiteralPath (Join-Path $script:Target 'penanda.txt') | Should -BeFalse
        (Test-ZidBundle -Path $script:Target -Lock $script:Lock).Ok | Should -BeTrue
    }
    It '-WhatIf -> nggak download, nggak bikin apa-apa' {
        Install-ZidBundle -VendorRoot $script:Vendor -Lock $script:Lock -WhatIf 6>$null
        Should -Invoke Save-ZidBundleArchive -Times 0 -Exactly
        Test-Path -LiteralPath $script:Target | Should -BeFalse
    }
}

Describe 'Get-ZidDriverSignature' {
    It 'file bukan PE -> PublisherVerified false, nggak throw' {
        $path = Join-Path $TestDrive 'bukan-driver.sys'
        Set-Content -LiteralPath $path -Value 'bukan PE'
        $r = Get-ZidDriverSignature -Path $path
        $r.PublisherVerified | Should -BeFalse
    }
    It 'WinDivert64.sys asli: primary Valid + nested Microsoft terverifikasi' -Skip:(-not $script:HasRealDriver) {
        $driver = Join-Path (Split-Path -Parent $PSScriptRoot) 'vendor\zapret-win-bundle\zapret-winws\WinDivert64.sys'
        $r = Get-ZidDriverSignature -Path $driver
        $r.Status | Should -Be 'Valid'
        $r.PublisherVerified | Should -BeTrue
    }
    It 'salinan driver asli diubah 1 byte -> ditolak' -Skip:(-not $script:HasRealDriver) {
        $driver = Join-Path (Split-Path -Parent $PSScriptRoot) 'vendor\zapret-win-bundle\zapret-winws\WinDivert64.sys'
        $bytes = [IO.File]::ReadAllBytes($driver)
        $bytes[0x400] = $bytes[0x400] -bxor 0xFF
        $tampered = Join-Path $TestDrive 'WinDivert64-tampered.sys'
        [IO.File]::WriteAllBytes($tampered, $bytes)
        $r = Get-ZidDriverSignature -Path $tampered
        $r.Status | Should -Not -Be 'Valid'
        $r.PublisherVerified | Should -BeFalse
    }
}
