# Log.ps1 -- log aksi ke %ProgramData%\zapret-id\logs\zid-yyyyMMdd.log. Fase 0.
#
# Aturan:
#   - Satu entri = satu baris: <ISO timestamp> <LEVEL> [<perintah>] <pesan>
#   - Plain text UTF-8 tanpa BOM. Escape ANSI dibuang, multi-baris digabung pakai ' | '.
#   - Gagal nulis log nggak boleh bikin perintah gagal. Cukup warning sekali per sesi.
#   - Akses ditolak = diem, tanpa warning (usulan S4, disetujui Faris 2026-12-02). Kasus nyata: file log
#     hari ini dibikin proses admin, terus perintah non-admin (`status`, `dns status`, `doctor`) cuma
#     dapet ReadAndExecute (ACL default ProgramData). Itu kondisi normal, bukan masalah.
#   - ZID_DATA_DIR override lokasi data (dipakai test & dev).

Set-StrictMode -Version Latest

$script:ZidUtf8NoBom = New-Object -TypeName 'System.Text.UTF8Encoding' -ArgumentList $false
$script:ZidLogWarned = $false

function Get-ZidDataRoot {
    <#
    .SYNOPSIS
    Folder data runtime: $env:ZID_DATA_DIR kalau di-set, selain itu %ProgramData%\zapret-id.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if ($env:ZID_DATA_DIR) { return $env:ZID_DATA_DIR }
    Join-Path -Path $env:ProgramData -ChildPath 'zapret-id'
}

function Get-ZidLogPath {
    <#
    .SYNOPSIS
    Path file log harian.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [DateTimeOffset]$Date = [DateTimeOffset]::Now
    )
    $name = 'zid-{0}.log' -f $Date.ToString('yyyyMMdd')
    Join-Path -Path (Join-Path -Path (Get-ZidDataRoot) -ChildPath 'logs') -ChildPath $name
}

function Format-ZidLogLine {
    <#
    .SYNOPSIS
    Satu baris log. Murni.
    .EXAMPLE
    Format-ZidLogLine -Level Info -Command doctor -Message 'mulai'
    # -> 2026-12-01T10:22:33.123+07:00 INFO  [doctor] mulai
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [ValidateSet('Debug', 'Info', 'Warn', 'Error')][string]$Level = 'Info',
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message,
        [string]$Command = '-',
        [DateTimeOffset]$Timestamp = [DateTimeOffset]::Now
    )
    $clean = $Message -replace "$([char]27)\[[0-9;]*m", ''
    $clean = ($clean -split '\r?\n') -join ' | '
    '{0} {1,-5} [{2}] {3}' -f $Timestamp.ToString('yyyy-MM-ddTHH:mm:ss.fffzzz'), $Level.ToUpperInvariant(), $Command, $clean
}

function Write-ZidLog {
    <#
    .SYNOPSIS
    Append satu entri ke log harian. Nggak pernah throw.
    #>
    [CmdletBinding()]
    param(
        [ValidateSet('Debug', 'Info', 'Warn', 'Error')][string]$Level = 'Info',
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message,
        [string]$Command = '-',
        [string]$Path = (Get-ZidLogPath)
    )
    $line = Format-ZidLogLine -Level $Level -Message $Message -Command $Command
    try {
        $dir = Split-Path -Parent $Path
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
            [void](New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop)
        }
        [IO.File]::AppendAllText($Path, $line + "`r`n", $script:ZidUtf8NoBom)
    }
    catch {
        # Exception .NET dibungkus MethodInvocationException, jadi rantainya ditelusurin.
        for ($inner = $_.Exception; $inner; $inner = $inner.InnerException) {
            if ($inner -is [UnauthorizedAccessException]) { return }
        }
        if (-not $script:ZidLogWarned) {
            $script:ZidLogWarned = $true
            $mode = Get-ZidUiMode
            Write-ZidUi -Mode $mode -Segment (
                Format-ZidStatusLine -Status Warn -Text 'log nggak bisa ditulis' -Detail $Path, $_.Exception.Message -Mode $mode
            )
        }
    }
}
