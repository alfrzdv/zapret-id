# zapret-id

CLI PowerShell buat Windows yang ngebuka situs yang diblok di level jaringan Indonesia (DNS + DPI/SNI) **tanpa VPN**. Engine-nya [zapret](https://github.com/bol-van/zapret-win-bundle) (`winws.exe`). Tool ini cuma ngatur DoH, probe strategi, service, dan rollback.

> **Status: Fase 5.** `help`, `doctor`, `setup`, `dns on/off/status`, dan `probe` udah lolos checkpoint di mesin asli. `probe` di hotspot Telkomsel nemu preset P3b dan nyimpen profilnya. `on/off` udah jadi, nunggu checkpoint di mesin asli. `status/uninstall` masih nampilin `belum jadi · masuk fase 6`. Rencana lengkap ada di `CLAUDE.md` bagian 12.

## Syarat

- Windows 11 x64 (Windows 10: DoH sistem nggak didukung, sisanya jalan)
- Windows PowerShell 5.1 (bawaan)
- Admin buat `dns on/off`, `probe`, `on/off`, `uninstall`

## Pakai

```powershell
.\zid.ps1 help      # daftar perintah
.\zid.ps1 setup     # download + verifikasi bundle zapret ke vendor\
.\zid.ps1 doctor    # cek sistem, software bentrok, bundle
.\zid.ps1 dns on    # (admin) DoH sistem: probe -> backup -> apply -> verifikasi, rollback kalau gagal
.\zid.ps1 dns off   # (admin) balikin DNS dari backup
.\zid.ps1 dns status
.\zid.ps1 probe -Domains situs.example         # (admin) preset cepat, fallback blockcheck, simpan profil jaringan
.\zid.ps1 probe -Full -Domains situs.example   # (admin) langsung blockcheck penuh, bisa puluhan menit
.\zid.ps1 on        # (admin) pasang + start service zapret-id pakai profil jaringan ini
.\zid.ps1 on -WinwsLog   # (admin) sama, plus log debug winws ke logs\winws-debug.log (cepet gede, cabut pakai on biasa)
.\zid.ps1 off       # (admin) stop service, startup jadi manual. DNS nggak disentuh
```

Semua perintah yang ngubah sistem bisa dicoba dulu pakai `-WhatIf`.

Service `zapret-id` jalan sebagai SYSTEM dari salinan engine di `C:\Program Files\zapret-id\`, bukan dari `vendor\`. Folder `vendor\` ada di bawah Documents, dan program apa pun yang jalan sebagai user bisa nulis ke situ. Service ikut nyala pas boot pakai profil jaringan waktu `on` terakhir dijalanin. Kalau pindah jaringan, jalanin `on` lagi.

Output bisa diatur lewat env var:

| Env var | Efek |
|---|---|
| `NO_COLOR` | matiin warna |
| `ZID_COLOR=none\|basic\|truecolor` | paksa mode warna |
| `ZID_ASCII=1` | glyph ASCII (`+ x ->`) |
| `ZID_DATA_DIR` | ganti folder data (default `%ProgramData%\zapret-id`) |

## Development

```powershell
Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser -Force -SkipPublisherCheck
Install-Module PSScriptAnalyzer -Scope CurrentUser
Invoke-Pester .\tests    # unit test + lint + konvensi, non-admin
```

## Disclaimer

Tool ini cuma ngebalikin akses yang diblok di level jaringan. Riset nggak nemu aturan yang mempidanakan pemakaian DoH atau alat bypass DPI itu sendiri, tapi **tanggung jawab atas konten yang diakses tetap di user**. Judi online, pornografi, dan konten sejenis tetap ilegal menurut UU ITE.

Filter TrustPositif ikut ke-bypass, jadi situs phishing/scam juga ikut kebuka. Karena itu DoH default-nya `cloudflare-security`, resolver yang punya filter malware.
