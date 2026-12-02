# ZapretId.psm1 -- load semua src/*.ps1 ke satu modul.
# Urutan load nggak penting: antar file nggak ada dependensi waktu load,
# fungsi baru di-resolve pas dipanggil.

Set-StrictMode -Version Latest

$sources = Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' | Sort-Object -Property Name
foreach ($source in $sources) {
    . $source.FullName
}

Export-ModuleMember -Function '*-Zid*'
