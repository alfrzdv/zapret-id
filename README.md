# zapret-id

CLI PowerShell buat Windows 11 yang ngebuka situs yang diblok di level jaringan Indonesia (DNS + DPI/SNI) **tanpa VPN**. Engine-nya [zapret](https://github.com/bol-van/zapret-win-bundle) (`winws.exe`) buatan bol-van. Repo ini **bukan fork**. Binary zapret diunduh dari repo resmi di commit yang di-pin, terus dicek SHA-256 + signature-nya sebelum dipakai. zid cuma ngatur DoH, nyari strategi, masang service, dan rollback.

> **Status: Fase 0–7 udah lolos checkpoint di mesin asli** (Fase 8, engine `winws2`, opsional). Yang belum ada: strategi DPI yang stabil buat hotspot Telkomsel. Desync-nya kebukti jalan, tapi belum ada strategi yang konsisten tembus. Rencana dan catatan lengkap ada di `CLAUDE.md`.

## Cara kerjanya

| Lapis blokir | Yang dilakuin ISP | Yang dilakuin zid |
|---|---|---|
| DNS | Semua query port 53 dibajak, dijawab IP halaman blokir | `dns on`: DoH bawaan Windows, default `cloudflare-security` |
| DPI | SNI/Host dibaca, koneksi di-reset atau diarahin ke halaman blokir | `probe` nyari strategi `winws` yang tembus, `on` masang service-nya |
| IP | IP situsnya diblok langsung | Nggak bisa ditembus tanpa VPN/proxy. `status` cuma ngasih tau (`IP_BLOCKED?`) |

Benerin DNS dulu, baru DPI. Di jaringan yang cuma blokir DNS (contohnya Wi-Fi rumah pembuatnya), `dns on` + Secure DNS browser udah cukup, `winws` nggak perlu.

## Syarat

- Windows 11 x64. Di Windows 10 DoH sistem nggak didukung, jadi zid cuma ngasih instruksi Secure DNS browser. Sisanya tetap jalan.
- Windows PowerShell 5.1 (bawaan).
- PowerShell admin buat `dns on/off`, `probe`, `on/off`, `uninstall`.

## Mulai

```powershell
.\zid.ps1 setup      # download + verifikasi bundle zapret ke vendor\
.\zid.ps1 doctor     # cek sistem, software bentrok, bundle

# isi domain yang mau dibuka, satu per baris
Add-Content -LiteralPath "$env:ProgramData\zapret-id\hostlist.txt" -Value 'situs.example'

.\zid.ps1 dns on     # (admin) DoH sistem, buat jaringan ini
.\zid.ps1 browser on # (admin) Secure DNS Chrome + Edge, berlaku di semua jaringan
.\zid.ps1 probe      # (admin) cari strategi buat jaringan ini, simpen profilnya
.\zid.ps1 on         # (admin) pasang service pakai profil itu
.\zid.ps1 status     # uji tiap domain di hostlist
```

Di jaringan yang cuma ngeblok DNS, `dns on` + `browser on` udah cukup buat **semua** situs, tanpa daftar. Kalau `probe` bilang jaringan ini nggak butuh bypass, `on` nggak perlu.

## Perintah

| Perintah | Admin | Isinya |
|---|---|---|
| `doctor` | | Cek OS, arsitektur, Memory Integrity, software bentrok, bundle, service |
| `setup` | | Download bundle commit yang di-pin, cek hash + signature |
| `dns on [-Provider <id>]` | ya | Probe resolver DoH → backup → pasang → verifikasi (port 53 diblok sementara). Gagal → rollback otomatis |
| `dns off` | ya | Balikin DNS jaringan ini dari backup |
| `dns status` | | Provider aktif, `DohFlags`, uji resolve |
| `browser on [-Provider <id>] [-Strict]` | ya | Secure DNS Chrome + Edge lewat policy, berlaku di semua jaringan. Default `automatic` (DoH gagal → mundur ke DNS biasa). `-Strict` = `secure`, cuma dipasang kalau DoH tembus |
| `browser off` | ya | Balikin policy browser persis kayak sebelum zid |
| `browser status` | | Isi policy Secure DNS Chrome + Edge |
| `probe [-Full] [-Domains a,b]` | ya | Preset cepat dulu, blockcheck kalau gagal semua. Strategi harus lolos 10/10 di trafik asli |
| `on [-WinwsLog]` | ya | Pasang + start service `zapret-id`, dikunci ke jaringan profilnya. `-WinwsLog` nyatet tiap koneksi ke `logs\winws-debug.log` (cepet gede, `on` biasa nyabut lagi) |
| `off` | ya | Stop service, startup jadi manual. DNS nggak disentuh |
| `status` | | Service, jaringan, DoH, uji tiap domain 3× (`OK` / `DNS_BLOCKED` / `DPI_RESET` / `HTTP_REDIRECT` / `IP_BLOCKED?` / `TIMEOUT`) + saran |
| `uninstall [-RemoveDriver]` | ya | Hapus service + salinan engine, balikin DNS jaringan ini + policy browser, opsional hapus driver WinDivert |

Semua perintah yang ngubah sistem bisa dicoba dulu pakai `-WhatIf`.

## Pindah jaringan

- **DNS itu per jaringan.** Windows 11 nyimpen setelan DNS Wi-Fi per SSID, jadi `dns on` berlaku buat jaringan yang lagi nyambung aja. Di jaringan baru, `dns on` lagi.
- **Profil strategi itu per jaringan.** `on` di jaringan yang belum punya profil bakal nyuruh `probe` dulu.
- **Service dikunci ke jaringan profilnya** (`--nlm-filter`). Di jaringan lain winws diem sendiri, dan pas balik ke jaringan itu dia nyala lagi. Nggak perlu `off`/`on` tiap pindah.
- Batasannya: satu service cuma buat satu jaringan. Kalau ada dua jaringan yang sama-sama butuh bypass, `on` di jaringan kedua bakal mindahin profil service ke sana.

## Browser

Chrome, Edge, dan Firefox punya DNS client sendiri. Mereka nanya ke DNS biasa (port 53) walau DoH Windows udah nyala, dan ISP ngebajak port 53. Akibatnya situs tetap keblok atau nyasar ke halaman blokir.

**Chrome + Edge: `.\zid.ps1 browser on`** (PowerShell admin). zid nulis policy `DnsOverHttpsMode` + `DnsOverHttpsTemplates` buat dua browser itu. Nilai lamanya dibackup dulu, dan `browser off` balikin persis.
- Berlaku di semua jaringan, nggak kayak DoH sistem yang per Wi-Fi.
- Bonus: situs di belakang Cloudflare yang dukung ECH ikut kesembunyi namanya dari DPI.
- Efek samping: browser nampilin "dikelola organisasi" (*managed by your organization*). Itu efek policy, bukan virus.
- Biar langsung kepake: buka `chrome://policy` / `edge://policy` → Reload policies, terus `chrome://net-internals/#dns` → Clear host cache.

**Firefox** belum diatur zid. Set manual: Settings → Privacy & Security → DNS over HTTPS → Max Protection → custom `https://security.cloudflare-dns.com/dns-query`.

## Cabut

```powershell
.\zid.ps1 uninstall -WhatIf   # liat dulu apa yang bakal dihapus
.\zid.ps1 uninstall           # (admin)
```

- Yang dihapus: service `zapret-id`, `C:\Program Files\zapret-id\`, proses `winws` yang dijalanin zid. Stack lain (GoodbyeDPI, zapret versi lain) nggak disentuh.
- Policy Secure DNS Chrome + Edge dibalikin kayak sebelum `browser on`.
- DNS dibalikin buat jaringan yang lagi nyambung. Kalau ada jaringan lain yang pernah `dns on`, zid nyebut namanya. Sambung ke situ, terus `.\zid.ps1 dns off`.
- `-RemoveDriver` ikut hapus service driver WinDivert, kecuali masih dipakai stack lain. Driver-nya bisa baru ilang sesudah reboot.
- `%ProgramData%\zapret-id\` (hostlist, profil, log, backup) **disimpen**. Hapus manual kalau udah nggak perlu.
- Blockcheck (`probe`) nyalain TCP timestamps Windows. Kalau mau dibalikin: `netsh interface tcp set global timestamps=disabled`.

## Keamanan

- Binary zapret cuma dari `bol-van/zapret-win-bundle` di commit yang di-pin. SHA-256 tiap file dicek lawan `config/bundle.lock.json`, signature driver WinDivert juga dicek.
- Service jalan sebagai SYSTEM dari salinan engine di `C:\Program Files\zapret-id\`, bukan dari `vendor\`. Folder `vendor\` ada di bawah Documents, jadi program apa pun yang jalan sebagai user bisa nulis ke situ. Hash salinannya dicek ulang.
- Desync cuma berlaku buat domain di `hostlist.txt`. Trafik lain lewat apa adanya.
- zid nggak pernah matiin Defender, Secure Boot, Memory Integrity, atau firewall. Kalau driver gagal load, zid cuma ngasih tau alasannya.
- DoH default-nya resolver yang punya filter malware, karena filter TrustPositif ikut ke-bypass.

## Batasan

- Blokir IP nggak bisa ditembus.
- QUIC (UDP 443) belum ditangani. Kalau browser masih gagal padahal `status` bilang `OK`, coba matiin QUIC (`chrome://flags/#enable-quic`, `edge://flags/#enable-quic`).
- DPI operator seluler bisa nggak konsisten (kadang lolos, kadang di-reset). Strategi yang tembus hari ini bisa basi besok, jadi kalau `status` mulai `DPI_RESET`, jalanin `probe` lagi.
- Cuma Windows x64. ARM64, Linux, dan macOS nggak didukung.

## Output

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
