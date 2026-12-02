# Engine.ps1 -- winws.exe foreground (debug & probe) + validasi --dry-run. Fase 4.
#
# Fakta (2026-12-01):
#   - Manifest winws.exe requestedExecutionLevel="requireAdministrator": winws, bahkan --dry-run,
#     cuma bisa di-start dari proses elevated.
#   - "@<config_file>" GAGAL di bundle ini: winws v72.12 (zapret 5cc46a98) di mesin Faris nolak file
#     argumen zid dengan "failed to split command line options from file". Kode zapret ngeganti
#     \n \r \t jadi spasi lalu wordexp(buf, WRDE_NOCMD); isi file nggak ngandung karakter terlarang.
#     Dugaan (belum kebukti): wordexp di Cygwin/newlib butuh /bin/bash yang nggak ada di root cygwin
#     zapret-winws\. Jadi zid manggil winws pakai ARGUMEN LANGSUNG, sama kayak blockcheck (yang
#     kebukti jalan di mesin Faris, termasuk dengan Memory Integrity nyala) dan preset bawaan bundle.
#   - --dry-run sempat ngasih lolos palsu (winws tetap di-start terus gagal), jadi hasilnya dinilai dari
#     exit code DAN output.

Set-StrictMode -Version Latest

$script:ZidWinwsErrorPattern = '(?i)\b(failed|could not|cannot|invalid|unrecognized|incompatible|must be|error)\b'

function Get-ZidWinwsPath {
    <#
    .SYNOPSIS
    Path winws.exe di bundle (zapret-winws\, harus satu folder sama cygwin1.dll).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string]$BundlePath = (Get-ZidBundlePath)
    )
    Join-Path -Path $BundlePath -ChildPath 'zapret-winws\winws.exe'
}

function ConvertTo-ZidCommandLine {
    <#
    .SYNOPSIS
    Argumen -> satu string command line. Argumen ber-spasi yang belum ada tanda kutipnya di-quote utuh. Murni.
    .NOTES
    Path ber-spasi udah di-quote ConvertTo-ZidWinwsArgument (--hostlist="C:\a b\x"), CRT winws yang ngelepas quote-nya.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string[]]$Argument
    )
    (@($Argument | ForEach-Object {
                if ($_ -match '\s' -and $_ -notmatch '"') { '"{0}"' -f $_ } else { $_ }
            })) -join ' '
}

function ConvertTo-ZidDryRunResult {
    <#
    .SYNOPSIS
    Nilai hasil --dry-run: Ok cuma kalau exit 0 DAN output nggak ngandung pesan error winws. Murni.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()][object]$ExitCode,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Output
    )
    $clean = ($Output -replace '\s+', ' ').Trim()
    $ok = ($null -ne $ExitCode) -and ([int]$ExitCode -eq 0) -and ($clean -notmatch $script:ZidWinwsErrorPattern)
    [pscustomobject]@{ Ok = $ok; ExitCode = $ExitCode; Output = $clean }
}

function Write-ZidArgumentFile {
    <#
    .SYNOPSIS
    Simpen argumen winws ke file (satu per baris) sebagai CATATAN. winws nggak dikasih file ini (@file rusak di bundle).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string[]]$Argument,
        [switch]$DryRun
    )
    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory)) { [void](New-Item -ItemType Directory -Path $directory -Force) }
    $text = ConvertTo-ZidArgumentFileText -Argument $Argument -DryRun:$DryRun
    [IO.File]::WriteAllText($Path, $text, (New-Object -TypeName 'System.Text.UTF8Encoding' -ArgumentList $false))
}

function Start-ZidWinwsProcess {
    <#
    .SYNOPSIS
    Start winws.exe dengan argumen langsung, stdout/stderr ke file di -Directory. Balikin proses (handle di-cache).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string[]]$Argument,
        [Parameter(Mandatory)][string]$Directory,
        [string]$WinwsPath = (Get-ZidWinwsPath)
    )
    if (-not $PSCmdlet.ShouldProcess('winws.exe', 'start')) { return }
    if (-not (Test-Path -LiteralPath $Directory)) { [void](New-Item -ItemType Directory -Path $Directory -Force) }
    $process = Start-Process -FilePath $WinwsPath -ArgumentList (ConvertTo-ZidCommandLine -Argument $Argument) -NoNewWindow -PassThru `
        -RedirectStandardOutput (Join-Path -Path $Directory -ChildPath 'stdout.txt') `
        -RedirectStandardError (Join-Path -Path $Directory -ChildPath 'stderr.txt')
    # Tanpa ini ExitCode bisa $null di PS 5.1 (handle nggak kesimpen; kejadian 2026-12-01: "exit ()").
    $null = $process.Handle
    $process
}

function Get-ZidWinwsOutput {
    <#
    .SYNOPSIS
    Isi stdout+stderr winws dari folder Start-ZidWinwsProcess.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Directory
    )
    (@('stderr.txt', 'stdout.txt') | ForEach-Object { Join-Path -Path $Directory -ChildPath $_ } |
        Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { Get-Content -LiteralPath $_ -Raw }) -join ' '
}

function Test-ZidEngineArgument {
    <#
    .SYNOPSIS
    Validasi argumen pakai `winws.exe --dry-run <argumen>`. Butuh admin.
    .OUTPUTS
    [pscustomobject] Ok, ExitCode, Output
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Argument,
        [string]$WinwsPath = (Get-ZidWinwsPath)
    )
    $directory = Join-Path -Path ([IO.Path]::GetTempPath()) -ChildPath ('zid-dryrun-{0}' -f [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        # --dry-run cuma validasi, jadi tetap jalan di tengah -WhatIf (`on -WhatIf` sempat gagal di sini, 2026-12-01).
        $process = Start-ZidWinwsProcess -Argument (@('--dry-run') + $Argument) -Directory $directory -WinwsPath $WinwsPath -Confirm:$false -WhatIf:$false
        if (-not $process.WaitForExit(15000)) {
            Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
            return [pscustomobject]@{ Ok = $false; ExitCode = $null; Output = 'winws --dry-run nggak selesai dalam 15 detik' }
        }
        ConvertTo-ZidDryRunResult -ExitCode $process.ExitCode -Output (Get-ZidWinwsOutput -Directory $directory)
    }
    catch {
        # Non-admin: Windows nolak start winws (manifest requireAdministrator).
        [pscustomobject]@{ Ok = $false; ExitCode = $null; Output = "winws nggak jalan (butuh powershell admin?): $($_.Exception.Message)" }
    }
    finally {
        Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction SilentlyContinue -WhatIf:$false
    }
}

function Start-ZidEngineForeground {
    <#
    .SYNOPSIS
    Start winws.exe (argumen langsung), tunggu sebentar. Keluar duluan -> error + pesannya.
    .NOTES
    Butuh admin (WinDivert). Kalau driver ditolak, pesan winws dibawa di error.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string[]]$Argument,
        [string]$WinwsPath = (Get-ZidWinwsPath),
        [ValidateRange(1, 30)][int]$WaitSeconds = 2
    )
    if (-not $PSCmdlet.ShouldProcess('winws.exe', 'start foreground')) { return }
    $directory = Join-Path -Path ([IO.Path]::GetTempPath()) -ChildPath ('zid-engine-{0}' -f [guid]::NewGuid().ToString('N').Substring(0, 8))
    $process = Start-ZidWinwsProcess -Argument $Argument -Directory $directory -WinwsPath $WinwsPath -Confirm:$false
    Start-Sleep -Seconds $WaitSeconds
    if ($process.HasExited) {
        $message = Get-ZidWinwsOutput -Directory $directory
        $exit = $process.ExitCode
        Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction SilentlyContinue
        throw ('winws keluar (exit {0}): {1}' -f $exit, (($message -replace '\s+', ' ').Trim()))
    }
    [pscustomobject]@{ Process = $process; Directory = $directory }
}

function Stop-ZidEngineForeground {
    <#
    .SYNOPSIS
    Stop winws yang di-start Start-ZidEngineForeground, bersihin file sementara.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][AllowNull()][object]$Engine
    )
    if (-not $Engine) { return }
    if (-not $PSCmdlet.ShouldProcess('winws.exe foreground', 'stop')) { return }
    $process = $Engine.Process
    if ($process -and -not $process.HasExited) {
        Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        [void]$process.WaitForExit(5000)
    }
    if ($Engine.Directory) { Remove-Item -LiteralPath $Engine.Directory -Recurse -Force -ErrorAction SilentlyContinue }
}
