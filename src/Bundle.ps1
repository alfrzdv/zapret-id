# Bundle.ps1 -- download zapret-win-bundle (commit di-pin) + verifikasi hash & signature. Fase 1.
#
# Jangkar kepercayaan: commit di-pin + SHA-256 tiap binary di config/bundle.lock.json.
# Signature driver = lapisan tambahan:
#   - Get-AuthenticodeSignature harus Valid (primary signature, file nggak diubah).
#   - Signer di lock.authenticode (Microsoft Windows Hardware Compatibility Publisher) harus
#     ada, entah sebagai primary atau NESTED signature, tanda tangannya sah, nutup digest
#     file yang sama dengan primary, dan rantainya nyambung ke root Microsoft.
#   Fakta 2026-12-01 (caf11b2): primary WinDivert64.sys = EV Sectigo atas nama perusahaan
#   Chengdu, Microsoft-nya nested (attestation). Leaf Microsoft udah expired tapi
#   di-timestamp, jadi validitas waktu diabaikan.

Set-StrictMode -Version Latest

Add-Type -AssemblyName System.Security
Add-Type -AssemblyName System.IO.Compression.FileSystem

$script:ZidRepoRoot = Split-Path -Parent $PSScriptRoot
$script:ZidBundleMarker = '.zid-bundle.json'
$script:ZidOidNestedSignature = '1.3.6.1.4.1.311.2.4.1'

function Get-ZidBundleLock {
    <#
    .SYNOPSIS
    Baca config/bundle.lock.json. Error kalau commitFull belum di-resolve.
    #>
    [CmdletBinding()]
    param(
        [string]$Path = (Join-Path -Path $script:ZidRepoRoot -ChildPath 'config\bundle.lock.json')
    )
    $lock = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
    $full = $lock.PSObject.Properties['commitFull']
    if (-not $full -or [string]$full.Value -notmatch '^[0-9a-f]{40}$') {
        throw "bundle.lock.json belum lengkap: commitFull kosong atau bukan SHA 40 hex ($Path)"
    }
    $lock
}

function Get-ZidBundlePath {
    <#
    .SYNOPSIS
    Folder bundle terpasang: <vendor>\zapret-win-bundle.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string]$VendorRoot = (Join-Path -Path $script:ZidRepoRoot -ChildPath 'vendor')
    )
    Join-Path -Path $VendorRoot -ChildPath 'zapret-win-bundle'
}

function Get-ZidPeSignature {
    <#
    .SYNOPSIS
    Semua signature PKCS#7 di tabel sertifikat PE: primary dulu, lalu nested. File bukan PE -> kosong.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -lt 0x40 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { return }
    $pe = [BitConverter]::ToInt32($bytes, 0x3C)
    if ($pe -lt 0 -or $pe + 24 + 2 -gt $bytes.Length) { return }
    if ([BitConverter]::ToUInt32($bytes, $pe) -ne 0x00004550) { return }

    # Data directory ke-4 (IMAGE_DIRECTORY_ENTRY_SECURITY); offset-nya file offset, bukan RVA.
    $magic = [BitConverter]::ToUInt16($bytes, $pe + 24)
    $dataDir = if ($magic -eq 0x20B) { $pe + 24 + 112 } else { $pe + 24 + 96 }
    if ($dataDir + 40 -gt $bytes.Length) { return }
    $offset = [BitConverter]::ToInt32($bytes, $dataDir + 32)
    $size = [BitConverter]::ToInt32($bytes, $dataDir + 36)
    if ($offset -le 0 -or $size -le 8 -or $offset + $size -gt $bytes.Length) { return }

    $pending = New-Object -TypeName 'System.Collections.Generic.Queue[System.Security.Cryptography.Pkcs.SignedCms]'
    $position = $offset
    while ($position + 8 -le $offset + $size) {
        $length = [BitConverter]::ToInt32($bytes, $position)
        if ($length -le 8 -or $position + $length -gt $offset + $size) { break }
        $blob = New-Object -TypeName 'byte[]' -ArgumentList ($length - 8)
        [Array]::Copy($bytes, $position + 8, $blob, 0, $length - 8)
        $cms = New-Object -TypeName 'System.Security.Cryptography.Pkcs.SignedCms'
        $cms.Decode($blob)
        $pending.Enqueue($cms)
        $position += [int]([Math]::Ceiling($length / 8.0) * 8)
    }

    while ($pending.Count -gt 0) {
        $cms = $pending.Dequeue()
        $cms
        foreach ($signer in $cms.SignerInfos) {
            foreach ($attribute in $signer.UnsignedAttributes) {
                if ($attribute.Oid.Value -ne $script:ZidOidNestedSignature) { continue }
                foreach ($value in $attribute.Values) {
                    $nested = New-Object -TypeName 'System.Security.Cryptography.Pkcs.SignedCms'
                    $nested.Decode($value.RawData)
                    $pending.Enqueue($nested)
                }
            }
        }
    }
}

function Get-ZidDriverSignature {
    <#
    .SYNOPSIS
    Verifikasi signature driver: primary Valid + signer -Publisher ada (primary/nested) dan sah.
    .OUTPUTS
    [pscustomobject] Status, PrimarySigner, Publisher, PublisherVerified, Reason. Nggak pernah throw.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Publisher = 'Microsoft Windows Hardware Compatibility Publisher'
    )
    $result = [ordered]@{
        Status            = 'Unknown'
        PrimarySigner     = ''
        Publisher         = $Publisher
        PublisherVerified = $false
        Reason            = ''
    }
    try {
        $authenticode = Get-AuthenticodeSignature -LiteralPath $Path
        $result.Status = [string]$authenticode.Status
        if ($authenticode.SignerCertificate) { $result.PrimarySigner = $authenticode.SignerCertificate.Subject }
        if ($authenticode.Status -ne 'Valid') {
            $result.Reason = "authenticode $($authenticode.Status)"
            return [pscustomobject]$result
        }

        $signatures = @(Get-ZidPeSignature -Path $Path)
        if ($signatures.Count -eq 0) {
            $result.Reason = 'nggak ada signature tertanam (mungkin catalog-signed)'
            return [pscustomobject]$result
        }
        $primaryContent = [Convert]::ToBase64String($signatures[0].ContentInfo.Content)
        $match = @($signatures | Where-Object { $_.SignerInfos[0].Certificate.Subject -like "CN=$Publisher,*" })
        if ($match.Count -eq 0) {
            $result.Reason = "signature $Publisher nggak ketemu"
            return [pscustomobject]$result
        }

        $reasons = New-Object -TypeName 'System.Collections.Generic.List[string]'
        foreach ($cms in $match) {
            try { $cms.CheckSignature($true) }
            catch { $reasons.Add('tanda tangan nggak sah'); continue }
            if ([Convert]::ToBase64String($cms.ContentInfo.Content) -ne $primaryContent) {
                $reasons.Add('digest beda dari primary'); continue
            }
            $chain = New-Object -TypeName 'System.Security.Cryptography.X509Certificates.X509Chain'
            $chain.ChainPolicy.RevocationMode = 'NoCheck'
            $chain.ChainPolicy.VerificationFlags = 'IgnoreNotTimeValid'
            $built = $chain.Build($cms.SignerInfos[0].Certificate)
            $root = $chain.ChainElements[$chain.ChainElements.Count - 1].Certificate.Subject
            if (-not $built) {
                $status = ($chain.ChainStatus | ForEach-Object { [string]$_.Status }) -join ','
                $reasons.Add("rantai gagal: $status"); continue
            }
            if ($root -notlike 'CN=Microsoft Root*') { $reasons.Add("root bukan Microsoft: $root"); continue }
            $result.PublisherVerified = $true
            break
        }
        if (-not $result.PublisherVerified) { $result.Reason = $reasons -join '; ' }
    }
    catch {
        $result.Reason = $_.Exception.Message
    }
    [pscustomobject]$result
}

function Test-ZidBundle {
    <#
    .SYNOPSIS
    Cek bundle: ada, commit = lock, SHA-256 tiap file cocok, signature driver terverifikasi.
    .NOTES
    Read-only, nggak butuh admin.
    #>
    [CmdletBinding()]
    param(
        [string]$Path = (Get-ZidBundlePath),
        [object]$Lock = (Get-ZidBundleLock)
    )
    $problems = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $files = New-Object -TypeName 'System.Collections.Generic.List[object]'
    $commit = $null
    $signature = $null
    $installed = Test-Path -LiteralPath $Path -PathType Container

    if (-not $installed) {
        $problems.Add('bundle belum ada')
    }
    else {
        $marker = Join-Path -Path $Path -ChildPath $script:ZidBundleMarker
        if (Test-Path -LiteralPath $marker -PathType Leaf) {
            $commit = [string](Get-Content -LiteralPath $marker -Raw -Encoding UTF8 | ConvertFrom-Json).commit
        }
        if ($commit -ne $Lock.commitFull) {
            $shown = if ($commit) { $commit.Substring(0, [Math]::Min(7, $commit.Length)) } else { 'nggak diketahui' }
            $problems.Add("commit beda dari lock ($shown)")
        }

        foreach ($entry in $Lock.files.PSObject.Properties) {
            $file = Join-Path -Path $Path -ChildPath ($entry.Name -replace '/', '\')
            $leaf = Split-Path -Leaf $file
            if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
                $problems.Add("$leaf nggak ada")
                $files.Add([pscustomobject]@{ Name = $entry.Name; Ok = $false })
                continue
            }
            $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
            $ok = $hash -eq [string]$entry.Value
            if (-not $ok) { $problems.Add("$leaf hash beda") }
            $files.Add([pscustomobject]@{ Name = $entry.Name; Ok = $ok })
        }

        $authenticode = $Lock.PSObject.Properties['authenticode']
        if ($authenticode -and $authenticode.Value) {
            foreach ($entry in $authenticode.Value.PSObject.Properties) {
                $file = Join-Path -Path $Path -ChildPath ($entry.Name -replace '/', '\')
                if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { continue }
                $signature = Get-ZidDriverSignature -Path $file -Publisher ([string]$entry.Value)
                if (-not $signature.PublisherVerified) {
                    $problems.Add("signature $(Split-Path -Leaf $file): $($signature.Reason)")
                }
            }
        }
    }

    [pscustomobject]@{
        Path      = $Path
        Installed = $installed
        Commit    = $commit
        Files     = $files.ToArray()
        Signature = $signature
        Problems  = $problems.ToArray()
        Ok        = $installed -and $problems.Count -eq 0
    }
}

function Save-ZidBundleArchive {
    <#
    .SYNOPSIS
    Download archive bundle. Dipisah biar bisa di-mock di test.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string]$OutFile
    )
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    # Progress bar Invoke-WebRequest di PS 5.1 bikin download berkali-kali lebih lambat.
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing -TimeoutSec 600
}

function Expand-ZidBundleArchive {
    <#
    .SYNOPSIS
    Extract zip ke -Destination. Folder root tunggal (gaya GitHub) dibuang biar path pendek.
    Entry yang nyoba keluar folder tujuan (zip slip) ditolak.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ZipPath,
        [Parameter(Mandatory)][string]$Destination
    )
    $destinationFull = [IO.Path]::GetFullPath($Destination).TrimEnd('\')
    $archive = [IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        # Zip GitHub pakai '/', zip bikinan .NET Framework / tool Windows bisa pakai '\'.
        $roots = @($archive.Entries | ForEach-Object { (($_.FullName -replace '\\', '/') -split '/')[0] } | Select-Object -Unique)
        $strip = if ($roots.Count -eq 1) { $roots[0].Length + 1 } else { 0 }
        foreach ($entry in $archive.Entries) {
            $name = $entry.FullName -replace '\\', '/'
            if ($name.Length -le $strip) { continue }
            $relative = $name.Substring($strip) -replace '/', '\'
            $target = [IO.Path]::GetFullPath((Join-Path -Path $destinationFull -ChildPath $relative))
            if (-not $target.StartsWith($destinationFull + '\', [StringComparison]::OrdinalIgnoreCase)) {
                throw "entry zip keluar folder tujuan: $($entry.FullName)"
            }
            if ($name.EndsWith('/')) {
                [void](New-Item -ItemType Directory -Path $target -Force)
                continue
            }
            [void](New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force)
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
        }
    }
    finally {
        $archive.Dispose()
    }
}

function Install-ZidBundle {
    <#
    .SYNOPSIS
    Perintah `zid setup`: download commit di-pin, extract ke staging, verifikasi, baru dipasang.
    .NOTES
    Non-admin. Idempoten: bundle valid nggak di-download ulang. Kalau verifikasi gagal,
    bundle lama nggak disentuh dan file sementara dibersihin.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$VendorRoot = (Join-Path -Path $script:ZidRepoRoot -ChildPath 'vendor'),
        [object]$Lock = (Get-ZidBundleLock)
    )
    $mode = Get-ZidUiMode
    $target = Get-ZidBundlePath -VendorRoot $VendorRoot
    $short = $Lock.commitFull.Substring(0, 7)

    if ((Test-ZidBundle -Path $target -Lock $Lock).Ok) {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Ok -Text 'bundle udah terpasang' -Detail $short, 'hash + signature cocok' -Mode $mode)
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Command '.\zid.ps1 doctor' -Mode $mode)
        return
    }
    if (-not $PSCmdlet.ShouldProcess($target, "download + verifikasi zapret-win-bundle $short")) { return }

    $url = 'https://github.com/{0}/archive/{1}.zip' -f $Lock.repo, $Lock.commitFull
    $tag = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $zip = Join-Path -Path $VendorRoot -ChildPath ".download-$tag.zip"
    $staging = Join-Path -Path $VendorRoot -ChildPath ".staging-$tag"
    $old = Join-Path -Path $VendorRoot -ChildPath ".old-$tag"
    if (-not (Test-Path -LiteralPath $VendorRoot)) { [void](New-Item -ItemType Directory -Path $VendorRoot) }

    try {
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Info -Text "download $($Lock.repo)" -Detail $short, 'bisa 1-2 menit' -Mode $mode)
        Write-ZidLog -Command 'setup' -Message "download $url"
        Save-ZidBundleArchive -Url $url -OutFile $zip
        Unblock-File -LiteralPath $zip
        Expand-ZidBundleArchive -ZipPath $zip -Destination $staging

        $marker = [ordered]@{
            commit      = $Lock.commitFull
            repo        = $Lock.repo
            source      = $url
            installedAt = (Get-Date).ToString('o')
        }
        $marker | ConvertTo-Json | Set-Content -LiteralPath (Join-Path -Path $staging -ChildPath $script:ZidBundleMarker) -Encoding UTF8

        $check = Test-ZidBundle -Path $staging -Lock $Lock
        if (-not $check.Ok) {
            throw ('verifikasi bundle gagal: ' + ($check.Problems -join '; '))
        }
        $fileCount = @($check.Files).Count
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Ok -Text 'sha-256 cocok' -Detail "$fileCount file" -Mode $mode)
        if ($check.Signature) {
            Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Ok -Text 'driver windivert signed' -Detail 'microsoft hardware compatibility' -Mode $mode)
            Write-ZidLog -Command 'setup' -Message "signature primary: $($check.Signature.PrimarySigner)"
        }

        # Tukar: target lama -> .old, staging -> target. Gagal di tengah -> balikin target lama.
        if (Test-Path -LiteralPath $target) {
            Rename-Item -LiteralPath $target -NewName (Split-Path -Leaf $old)
        }
        try {
            Rename-Item -LiteralPath $staging -NewName (Split-Path -Leaf $target)
        }
        catch {
            if (Test-Path -LiteralPath $old) { Rename-Item -LiteralPath $old -NewName (Split-Path -Leaf $target) }
            throw
        }

        Write-ZidLog -Command 'setup' -Message "terpasang $($Lock.commitFull) di $target"
        Write-ZidUi -Mode $mode -Segment (Format-ZidStatusLine -Status Ok -Text 'bundle terpasang' -Detail $short, $target -Mode $mode)
        Write-ZidUi -Mode $mode -Segment (Format-ZidNext -Command '.\zid.ps1 doctor' -Mode $mode)
    }
    finally {
        foreach ($leftover in $zip, $staging, $old) {
            if (Test-Path -LiteralPath $leftover) {
                Remove-Item -LiteralPath $leftover -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
