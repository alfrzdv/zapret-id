# CLAUDE.md — zapret-id

> Wrapper PowerShell buat zapret (winws) di Windows, biar situs yang diblokir Komdigi bisa diakses **tanpa VPN**.
> Pemilik project: Faris. Bahasa ngobrol: Indonesia santai (lo/gw). Istilah teknis, kode, flag, path tetap apa adanya.

## Aturan respons

- **Setiap respons diawali "ok ris."**
- Jujur dan langsung. Kalau ide/kode Faris ada masalah, bilang.
- Kerja **per fase dengan checkpoint** (lihat "Rencana fase"). Jangan lompat fase. Tiap fase mulai dari **skeleton + TODO**, baru diisi setelah Faris oke.
- Di akhir tiap fase: rangkum apa yang jadi, kasih **perintah uji yang harus Faris jalankan sendiri**, lalu berhenti dan tunggu hasilnya.

---

## 1. Tujuan & batasan

### Yang dibikin
Satu CLI `zid.ps1` yang ngorkestrasi:
1. **DNS terenkripsi (DoH)** di Windows 11, biar lolos dari bajak port 53 + daftar TrustPositif.
2. **Bypass DPI/SNI** pakai `winws.exe` dari [bol-van/zapret-win-bundle](https://github.com/bol-van/zapret-win-bundle), cuma untuk domain di `hostlist.txt`.
3. **Probe strategi** otomatis (preset cepat → blockcheck penuh), hasil disimpan per jaringan.
4. **Rollback total**: satu perintah balikin DNS, service, dan driver ke kondisi semula.

### Yang BUKAN scope (jangan dikerjain)
- Bikin engine bypass sendiri. Engine = zapret, titik.
- Nembus blokir **IP murni**. Itu ga mungkin tanpa VPN/proxy. Tool cukup **mendeteksi** dan bilang ke user.
- GUI / tray icon. CLI doang.
- Dukungan Linux/macOS/ARM64.

### Mental model blokir di Indonesia (ringkas)
| Lapis | Mekanisme | Ditangani oleh |
|---|---|---|
| DNS | ISP membelokkan semua port 53 ke resolver sendiri, jawab IP block page / EDE 15 trustpositif / CNAME internetpositif.id | `dns` (DoH) |
| DoH/DoT | Sebagian ISP (Smartfren, Moratel, Lintasarta, Netciti, JSN) juga blok resolver DoH tertentu | probe kandidat DoH + fallback |
| DPI terpusat (TKPPSE) | Cek SNI/Host, kirim **RST palsu ke client DAN server** (grup Telkom, XL, Tri, dll), HTTP di-302 ke `lamanlabuh.aduankonten.id` | `winws` desync |
| IP | Blok IP langsung | ❌ ga bisa, cuma dideteksi |

Konsekuensi: **DNS dulu, baru DPI.** Drop RST di sisi client aja ga cukup di jaringan grup Telkom; desync harus bikin DPI gagal baca SNI.

---

## 2. Aturan keras buat Claude Code

Ini nggak boleh dilanggar walaupun kelihatannya lebih cepat:

1. **Jangan jalanin apa pun yang butuh admin** di mesin ini: `sc.exe create/delete/start/stop`, nulis `HKLM`, `Set-DnsClientServerAddress`, `*-DnsClientDohServerAddress`, `netsh`, `bcdedit`, start `winws.exe` beneran, blockcheck. Tulis script-nya, terus kasih perintahnya ke Faris.
2. **Jangan pernah otomatis mematikan** Windows Defender, Secure Boot, Memory Integrity (HVCI), firewall, atau antivirus apa pun. Kalau driver gagal load, tampilkan instruksi dan alasannya, biar Faris yang mutusin.
3. **Binary cuma dari `bol-van/zapret-win-bundle`** di commit yang di-pin + hash SHA-256 cocok. Jangan dari Flowseal, fork "Indonesia", catbox, Telegram, atau mirror mana pun.
4. **Jangan uncomment / modifikasi script bawaan bundle** (`service*_create.cmd` dkk). Wrapper bikin service-nya sendiri.
5. **Jangan hardcode daftar situs diblok** di kode. Domain uji dan hostlist diisi Faris.
6. Yang **boleh** dijalankan Claude Code: tulis/edit file di repo, unit test Pester, parser terhadap fixture log, `PSScriptAnalyzer`, download bundle ke `vendor/` + verifikasi hash (non-admin), `winws.exe --dry-run` (kalau ternyata minta admin, stop dan kasih ke Faris).
7. Sebelum install modul PowerShell (Pester 5, PSScriptAnalyzer) tanya Faris dulu, dan pakai `-Scope CurrentUser`.

---

## 3. Lingkungan target

- **Windows 11 x64** (build ≥ 22000) = jalur utama. **Windows 10** = DoH sistem dimatikan, tool cuma ngasih instruksi Secure DNS browser, sisanya (winws) tetap jalan.
- **Windows PowerShell 5.1** (bawaan). Kode harus kompatibel 5.1, jangan pakai fitur khusus PS7 (`??`, `?.`, `ForEach-Object -Parallel`, ternary).
- `curl.exe` bawaan Windows dipakai buat uji koneksi.
- Test: **Pester 5**. Lint: **PSScriptAnalyzer**.

---

## 4. Struktur repo

```
zapret-id/
├── CLAUDE.md
├── README.md                 # cara pakai + disclaimer hukum
├── PSScriptAnalyzerSettings.psd1  # aturan lint, dipakai tests/Lint.Tests.ps1
├── zid.ps1                   # entry point CLI, cuma parsing argumen + dispatch
├── src/
│   ├── ZapretId.psm1         # load semua modul di bawah
│   ├── Environment.ps1       # Get-ZidEnvironment, Test-ZidAdmin, Get-ZidConflict
│   ├── Bundle.ps1            # Install-ZidBundle, Test-ZidBundle (hash + Authenticode)
│   ├── Network.ps1           # Get-ZidActiveAdapter, Get-ZidNetworkKey
│   ├── Dns.ps1               # Enable-ZidSecureDns, Disable-ZidSecureDns, Test-ZidDoh, Backup/Restore
│   ├── Browser.ps1           # Enable/Disable-ZidBrowserDns, Get-ZidBrowserDnsStatus (Secure DNS Chrome+Edge lewat policy)
│   ├── Probe.ps1             # Test-ZidSite, Invoke-ZidPresetProbe
│   ├── Blockcheck.ps1        # Invoke-ZidBlockcheck, ConvertFrom-ZidBlockcheckLog
│   ├── Strategy.ps1          # ConvertTo-ZidWinwsArgument, Select-ZidBestStrategy
│   ├── Engine.ps1            # Start/Stop-ZidEngineForeground (debug), Test-ZidEngineArgument
│   ├── Service.ps1           # Install/Remove/Start/Stop-ZidService
│   ├── Ui.ps1                # tema output Monolith: Format-ZidStatusLine, Write-ZidUi, dkk
│   └── Log.ps1               # Write-ZidLog
├── config/
│   ├── presets.json          # preset kandidat Indonesia (lihat §7)
│   ├── doh-providers.json    # kandidat DoH (lihat §6)
│   ├── block-signatures.json # IP/CNAME DNS blokir + host block page (lihat §6, §9)
│   └── bundle.lock.json      # commit SHA bundle + hash tiap binary
├── tests/
│   ├── fixtures/             # contoh blockcheck.log (format baru, lama, abort, kosong)
│   └── *.Tests.ps1
└── vendor/                   # bundle hasil download (gitignore)
```

**Data runtime** (bukan di repo): `%ProgramData%\zapret-id\`
```
config.json          # engine, provider DoH terpilih, path hostlist
hostlist.txt         # domain target, satu per baris, diisi Faris
profiles\<networkKey>.json   # strategi terpilih per jaringan
backup\dns-backup.json, backup\doh-<guid8>.reg, backup\dns-snapshot-<guid8>.txt   # belum di-restore
backup\restored-<waktu>\     # backup yang udah dipakai dns off / rollback
backup\browser\browser-backup.json   # policy Secure DNS Chrome/Edge sebelum `browser on` (subfolder: dns off terakhir mindahin semua FILE di backup\)
logs\zid-YYYYMMDD.log, logs\blockcheck-<timestamp>.log
winws-args\<networkKey>.txt  # argumen winws final, satu per baris (CATATAN; @file rusak di bundle ini, lihat §7)
probe\hostlist-probe.txt     # hostlist sementara waktu uji preset/kandidat
fake\*.bin                   # fake payload yang dirujuk strategi blockcheck
```
**Engine service**: `%ProgramFiles%\zapret-id\zapret-winws\`, salinan `vendor\...\zapret-winws\` yang hash-nya dicek (§7).

---

## 5. Perintah CLI

| Perintah | Admin? | Fungsi |
|---|---|---|
| `zid doctor` | tidak | Cek OS/build, arsitektur, admin, VM NAT, HVCI, software bentrok, status bundle, status service. Output checklist `✓` / `!` / `✕` (tanpa emoji, lihat §11). |
| `zid setup` | tidak | Download bundle commit yang di-pin ke `vendor/`, `Unblock-File`, verifikasi hash + signature. |
| `zid dns on [-Provider <id>]` | ya | Backup → probe kandidat DoH → aktifkan yang tembus → verifikasi. |
| `zid dns off` | ya | Restore dari backup. Idempoten. |
| `zid dns status` | tidak | Provider aktif, DohFlags per adapter, hasil uji resolve. |
| `zid browser on [-Provider <id>] [-Strict]` | ya | Policy `DnsOverHttpsMode` + `DnsOverHttpsTemplates` Chrome + Edge (HKLM), berlaku di semua jaringan. Default `automatic`, `-Strict` = `secure` (cuma kalau probe DoH tembus). Backup dulu. |
| `zid browser off` | ya | Balikin policy browser dari backup. Idempoten. |
| `zid browser status` | tidak | Isi policy Secure DNS Chrome + Edge. |
| `zid probe [-Full] [-Domains a,b]` | ya | Coba preset cepat; kalau semua gagal atau `-Full`, jalanin blockcheck. Simpan profil untuk jaringan sekarang. |
| `zid on [-WinwsLog]` | ya | Install/start service pakai profil jaringan sekarang, dikunci ke jaringan itu (`--nlm-filter`, §7). Kalau belum ada profil, suruh `probe` dulu. `-WinwsLog` masang `--debug=@<data>\logs\winws-debug.log` (log tiap koneksi, cepet gede), dan `on` tanpa opsi itu nyabut lagi. |
| `zid off` | ya | Stop service (DNS tetap). |
| `zid status` | tidak | Service jalan? Jaringan apa? Uji tiap domain di hostlist → `OK` / `DNS_BLOCKED` / `DPI_RESET` / `HTTP_REDIRECT` / `IP_BLOCKED?` / `TIMEOUT`. |
| `zid uninstall [-RemoveDriver]` | ya | `off` + hapus service + `dns off` + `browser off` + opsional hapus driver WinDivert. |

Semua perintah yang ngubah sistem: `[CmdletBinding(SupportsShouldProcess)]`, jadi `-WhatIf` wajib jalan dan nampilin apa yang bakal diubah.

---

## 6. Detail teknis: DNS (Windows 11)

Fakta (sumber: MS Learn, woshub, helgeklein/Win-DNS-DoH-PoSh):

- DoH bawaan Windows cuma jalan kalau **IP resolver + template** udah terdaftar. Bawaan: Cloudflare `1.1.1.1/1.0.0.1`, Google `8.8.8.8/8.8.4.4`, Quad9 `9.9.9.9/149.112.112.112` (+ IPv6-nya). Baca template bawaan saat runtime pakai `Get-DnsClientDohServerAddress`, jangan hardcode.
- Provider lain ditambah:
  `Add-DnsClientDohServerAddress -ServerAddress <ip> -DohTemplate <url> -AllowFallbackToUdp $false -AutoUpgrade $true`
- ⚠️ `Set-DnsClientDohServerAddress` **mereset** `AutoUpgrade` & `AllowFallbackToUdp` ke False kalau nggak dikirim. **Selalu kirim ketiganya.**
- Adapter diarahkan: `Set-DnsClientServerAddress -InterfaceIndex <n> -ServerAddresses @(...)`. Balik DHCP: `-ResetServerAddresses`.
- **Langkah yang sering kelupaan:** flag per adapter di registry, tanpa ini DoH tetap mati:
  ```
  HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\InterfaceSpecificParameters\{InterfaceGuid}\DohInterfaceSettings\Doh\<IPv4>
  HKLM:\...\DohInterfaceSettings\Doh6\<IPv6>
  DohFlags (REG_QWORD) = 1  → automatic template (provider bawaan)
  DohFlags (REG_QWORD) = 2  + DohTemplate (REG_SZ) → manual template (provider non-bawaan)
  ```
  Pakai `2` + `DohTemplate` untuk provider non-bawaan, karena DDR bisa menimpa template "automatic".
- Habis itu `Clear-DnsClientCache`. Restart Dnscache nggak perlu.
- ⚠️ DoH Windows **cuma** berlaku buat aplikasi yang pakai resolver Windows. Browser Chromium/Firefox punya DNS client sendiri, dan karena ISP ngebajak port 53 ke IP mana pun, browser harus diset Secure DNS sendiri (lihat §13, temuan 2026-12-01).
  - **`zid browser on` (2026-12-02, Faris milih "cara 1"):** zid nulis policy `DnsOverHttpsMode` + `DnsOverHttpsTemplates` (REG_SZ) ke `HKLM\SOFTWARE\Policies\Google\Chrome` dan `...\Microsoft\Edge`, view 64-bit. Ini berlaku di semua jaringan, jadi situs yang cuma diblok DNS kebuka di mana pun tanpa `dns on` per jaringan. Keputusan B1–B5 ada di header `src/Browser.ps1`.
  - Default `automatic`: kata learn.microsoft.com, artinya "with insecure fallback", dan template yang diisi itu yang dipakai. Sejalan sama `dns on` yang nolak DoH strict kalau resolver nggak tembus.
  - Firefox belum diatur (policy-nya beda format). Cuma ada instruksi manual.
- **Jangan pakai** `EnableAutoDoh` (knob Insider 2020, udah nggak berlaku). **Jangan sentuh** policy `DoHPolicy`.

### `config/doh-providers.json` (kandidat, urutan prioritas)
| id | IPv4 | Template | Catatan |
|---|---|---|---|
| `cloudflare-security` | 1.1.1.2, 1.0.0.2 | `https://security.cloudflare-dns.com/dns-query` | **default**: ada filter malware/phishing, penting karena filter TrustPositif ikut ke-bypass |
| `quad9` | 9.9.9.9, 149.112.112.112 | bawaan | 149.112.112.112 dilaporkan lolos blackhole Moratel |
| `adguard` | 94.140.14.14, 94.140.15.15 | `https://dns.adguard-dns.com/dns-query` | |
| `cloudflare` | 1.1.1.1, 1.0.0.1 | bawaan | Komdigi pernah ngancam blok Cloudflare (Nov 2025) |
| `google` | 8.8.8.8, 8.8.4.4 | bawaan | sering diblok di Smartfren/Moratel |

### Alur `dns on`
⚠️ Setelan DNS Wi-Fi di Windows 11 itu **per jaringan (SSID)**, `DohFlags` per adapter (§13). Jadi `dns on` berlaku buat jaringan yang lagi nyambung aja; jaringan baru harus `dns on` lagi. Backup dikunci (adapter, jaringan).
1. Cek build ≥ 22000 dan `Get-Command Add-DnsClientDohServerAddress`. Kalau gagal → mode Windows 10: print instruksi Secure DNS Chrome/Edge/Firefox, stop.
2. Pilih adapter aktif: default route `0.0.0.0/0` metric terendah ∩ `Get-NetAdapter -Physical | Where Status -eq Up`. Key pakai `InterfaceGuid`, bukan ifIndex.
3. **Backup sebelum perubahan pertama**: server DNS per adapter + status DHCP/static, `reg export` subtree `DohInterfaceSettings`, snapshot `Get-DnsClientDohServerAddress`, dan file teks `dns-snapshot-*.txt` (`netsh interface ip/ipv6 show dnsservers` + tabel DoH + perintah balikin manual). `netsh dnsclient dump` **nggak dipakai**, karena outputnya kosong di Win11 26300 (dicek 2026-12-01). **Jangan timpa backup yang belum di-restore**; adapter baru di-append.
4. **Probe endpoint DoH** sebelum commit: `%SystemRoot%\System32\curl.exe -sS --max-time 5 --doh-url <template> --resolve <host-template>:443:<ip-resolver> https://example.com -o NUL -w "%{http_code}"` per kandidat (non-admin, aman). `--resolve` wajib: tanpa itu hostname template di-resolve lewat DNS ISP yang dibajak, padahal Windows konek langsung ke IP. Pakai path System32, karena `curl.exe` di PATH bisa curl lain (di laptop Faris: msys64). Pilih yang pertama tembus. Probe jalan **sebelum** backup, jadi kalau semua gagal nggak ada yang diubah sama sekali.
   IPv6 provider (`ipv6` di config) cuma dipasang kalau adapter punya DNS/konektivitas IPv6.
5. Kalau **semua kandidat gagal** → **jangan aktifkan DoH strict** (semua resolusi bakal mati). Kasih tau Faris + saran Secure DNS browser.
6. Terapkan (Add/Set DoH server → Set adapter → DohFlags → flush).
7. Verifikasi: rule firewall sementara blok outbound UDP/TCP 53 → `Resolve-DnsName example.com` → hapus rule. Kalau resolve gagal → **auto-rollback**.

### Deteksi jawaban DNS yang diblok
IP block page: `103.155.26.29`, `103.94.168.168`, `158.140.186.3`, `202.3.218.137`, `103.145.125.18`, `202.169.44.80` (dari DNS ISP rumah Faris, dicek 2026-12-01: IP ini langsung nolak koneksi, di browser jadi `ERR_CONNECTION_REFUSED`). CNAME ke `internetpositif.id` / `internetsehatku.com`. EDE 15 yang nyebut `trustpositif.komdigi.go.id`. Taruh daftar ini di config, jangan di kode.

---

## 7. Detail teknis: zapret bundle & winws

### Engine v1 = `winws.exe` (zapret1)
zapret1 resminya **EOL** (bugfix doang), zapret2/`winws2` yang aktif. Tapi v1 tool ini sengaja pakai **winws1** karena: semua preset Indonesia yang beredar bersintaks zapret1, format SUMMARY blockcheck1 lebih jelas, dan dokumentasinya lebih matang. Simpan field `engine` di `config.json` biar migrasi ke winws2 jadi fase terpisah nanti (Fase 8).

### Bundle
- Pin commit `caf11b2d799325453e7eb9faa7217f771a268bfb` (25 Nov 2026, di-resolve 2026-12-01 lewat `api.github.com`, udah di `bundle.lock.json`). Download lewat `https://github.com/bol-van/zapret-win-bundle/archive/<fullsha>.zip` (±18.6 MB, 602 entry, satu folder root yang di-strip waktu extract).
- Hash SHA-256 di commit itu (verifikasi ulang waktu download, update lock kalau beda dan Faris setuju):
  | File (`zapret-winws\`) | SHA-256 |
  |---|---|
  | `winws.exe` | `2da71e80878dc270ac83f5893ecbb841f9752a57f1da8ff9325636b4346bc632` |
  | `winws2.exe` | `9118b6b67c9f666f22c86f79323937b8f0d79f4358f1eec96f6c00cbdd61bed6` |
  | `WinDivert64.sys` (2.2.2) | `8da085332782708d8767bcace5327a6ec7283c17cfb85e40b03cd2323a90ddc2` |
  | `WinDivert.dll` | `16abd6a029e65557c6a309bea7b13bf81fff4e193567582e1cddbf6719f323e0` |
  | `cygwin1.dll` | `103104a52e5293ce418944725df19e2bf81ad9269b9a120d71d39028e821499b` |
- Juga cek signature `WinDivert64.sys` (`Get-ZidDriverSignature`). **Fakta 2026-12-01:** primary signer-nya **bukan** Microsoft, tapi EV Sectigo atas nama `成都密思听科技有限公司` (perusahaan di Chengdu). "Microsoft Windows Hardware Compatibility Publisher" ada sebagai **nested signature** (attestation). Jadi cek yang bener:
  1. `Get-AuthenticodeSignature` → `Valid` (primary, file nggak diubah).
  2. Signature Microsoft (primary atau nested) sah (`SignedCms.CheckSignature`), nutup digest file yang sama dengan primary, dan rantainya nyambung ke `Microsoft Root Certificate Authority 2010`. Leaf Microsoft udah expired tapi di-timestamp, jadi `NotTimeValid` diabaikan.
  Jangkar kepercayaan utama tetap SHA-256 di lock. Signature cuma lapisan tambahan.
- `cygwin1.dll` **harus tetap di samping** `winws.exe`. Jangan pindahin binary keluar folder `zapret-winws\`.
- Folder penting: `zapret-winws\` (winws, winws2, WinDivert, `files\`, `lua\`, `windivert.filter\`), `blockcheck\` (`blockcheck.cmd`, `zapret\blog.sh`, `zapret\files\fake\*.bin`), `cygwin\`. **Nggak ada** `task_*.cmd` lagi.

### Parameter winws yang dipakai
- WinDivert global: `--wf-tcp=80,443`, QUIC lewat `--wf-raw-part=@"<bundle>\zapret-winws\windivert.filter\windivert_part.quic_initial_ietf.txt"` (lebih hemat CPU daripada `--wf-udp=443`).
- Profil dipisah `--new`, first-match. Filter: `--filter-tcp=`, `--filter-udp=`, `--filter-l7=http|tls|quic`, `--hostlist=`, `--hostlist-exclude=`, `--hostlist-auto=`.
- `--dpi-desync=` maks 3 mode, urut per fase: (0) `syndata` → (1) `fake`/`rst` → (2) `multisplit`/`multidisorder`/`fakedsplit`/`fakeddisorder`/`hostfakesplit`. Alias lama masih jalan: `split2`=`multisplit`, `disorder2`=`multidisorder`, `split`=`fakedsplit`, `disorder`=`fakeddisorder`.
- `--dpi-desync-split-pos=` marker: `1`, `host`, `midsld`, `sniext`, `marker±N`.
- `--dpi-desync-fooling=md5sig|badsum|badseq|datanoack|ts`. ⚠️ `ts` butuh TCP timestamps (default **mati** di Windows). `md5sig` biasanya cuma efektif ke server Linux.
- `--dpi-desync-autottl=2` artinya delta **−2**. Delta positif wajib pakai `+`.
- Validasi: `winws.exe --dry-run <args>` → exit 0 kalau valid.
- ~~Argumen final dipanggil `winws.exe @"<path>\winws-args\<key>.txt"`~~ **TERNYATA RUSAK (2026-12-01):**
  - winws v72.12 di bundle ini nolak file argumen zid dengan `failed to split command line options from file`.
  - Kode zapret di commit `5cc46a98`: isi file (≤16 KB) di-load, `\n` `\r` `\t` diganti spasi, terus `wordexp(buf, WRDE_NOCMD)`. Isi file zid nggak ngandung karakter terlarang.
  - Dugaan (belum kebukti): `wordexp` versi Cygwin/newlib manggil `/bin/bash`, yang nggak ada di root cygwin `zapret-winws\`.
  - **Keputusan:** zid manggil winws pakai **argumen langsung** (kayak blockcheck dan preset bawaan bundle, yang kebukti jalan). `winws-args\<key>.txt` tetap disimpen sebagai catatan. binPath service juga berisi argumen langsung (lihat "Service" di bawah).

### Scoping wajib
Semua profil desync **wajib** dibatasi `--hostlist=` (hostlist Faris). Jangan pernah desync semua trafik 443. Profil QUIC terpisah dan bisa dimatikan (data QUIC Indonesia belum ada; fallback = saran matiin QUIC di browser).

### `config/presets.json`: kandidat Indonesia
⚠️ Semua diturunkan dari laporan komunitas **2022–2024**. Ini cuma titik awal biar ga perlu blockcheck penuh tiap kali. Yang udah dites di 2026: P3b tembus di Telkomsel, P1/P2/P3 nggak (§13).
| id | Profil HTTPS (`--filter-tcp=443 --filter-l7=tls --hostlist=...` + ↓) | Asal laporan |
|---|---|---|
| `P1` | `--dpi-desync=multisplit` (+ profil 80: `--hostcase`) | zapret `split2 --hostcase`, Smartfren/XL |
| `P2` | `--dpi-desync=fake --dpi-desync-fooling=badsum` | gist Smartfren Mar 2024 |
| `P3` | `--dpi-desync=fake,multidisorder --dpi-desync-split-pos=1,midsld --dpi-desync-fooling=md5sig` | analog GoodbyeDPI `-6 --auto-ttl`, ISP RST dua arah (IndiHome/Telkomsel/XL/Tri) |
| `P3b` | sama dengan P3 tapi `--dpi-desync-fooling=badseq` | fallback P3 |
| `P4` | `--dpi-desync=multisplit --dpi-desync-split-pos=1` | analog GoodbyeDPI `-f 1 -e 1 --native-frag` |

### Service
- Nama service: **`zapret-id`**, display name `zapret-id DPI bypass`, jalan sebagai LocalSystem.
- **Engine service = salinan di `%ProgramFiles%\zapret-id\zapret-winws\`**, bukan `vendor\` (disetujui Faris 2026-12-01). `vendor\` ada di Documents dan bisa ditulis program apa pun yang jalan sebagai user, jadi binary yang diganti di situ bakal jalan sebagai SYSTEM. Isi `zapret-winws\` disalin utuh, terus hash dicek ulang lawan entri `zapret-winws/*` di lock. Path diambil dari `[Environment]::GetFolderPath('ProgramFiles')`, dan **nggak boleh** bisa dioverride lewat env var.
- Bikin service pakai `New-Service -BinaryPathName`, ganti binPath pakai `Win32_Service.Change` (CIM). **Jangan `sc.exe create/config`**: PS 5.1 nggak nge-escape tanda kutip di dalam argumen program native, jadi `binPath= "\"...\" ..."` gampang rusak.
  binPath = `"<install>\zapret-winws\winws.exe" <argumen langsung>`. SCM nyerahin string ini ke parser argv Cygwin (§13).
- Description service = nama + key jaringan profilnya. `status` bisa baca dari situ.
- `on` = startup Automatic + start. `off` = stop + startup **Manual**, biar nggak nyala lagi sendiri pas reboot.
- Service tetap pakai profil jaringan waktu `on` dijalanin, termasuk sesudah reboot di jaringan lain.
- **Fase 7, keputusan 9 (2026-12-02):** binPath dapet `--nlm-filter=<nama jaringan profil>`. Kata `docs/windows.md` zapret, filter ini nyalain winws cuma selama jaringan NLM itu nyambung, terus nyalain lagi pas balik. Jadi di jaringan lain service diem sendiri.
  - Dipilih ketimbang task SYSTEM yang nulis ulang service tiap pindah jaringan. Task kayak gitu bakal baca profil di `%ProgramData%` tanpa ada admin yang nyalain, padahal user biasa bisa bikin file baru di sana.
  - Nama = nama NLM dari `Get-NetConnectionProfile` (peka huruf besar/kecil). Nama ada koma → filter dilewatin + `!`.
  - Batasan: satu service = satu jaringan. `on` di jaringan kedua yang butuh bypass mindahin profil service ke sana. Upgrade kalau nanti perlu: satu service per jaringan (`zapret-id-<key>`), sesuai saran docs zapret.
  - `status` nganggep service yang diem di jaringan lain itu normal (`·`), bukan masalah (`!`).
- winws nanganin `SERVICE_CONTROL_STOP`, jadi `Stop-Service zapret-id` berhenti bersih.
- **Sebelum install**: deteksi stack lain yang pegang WinDivert: service `winws1`, `winws2`, `zapret` (Flowseal), `GoodbyeDPI`, proses `winws.exe`/`winws2.exe`/`goodbyedpi.exe`. Kalau ada → stop, kasih tau Faris, jangan lanjut. **Cuma boleh satu stack.**
- **Uninstall** (keputusan Fase 6, disetujui Faris 2026-12-02): semua lewat plan (`ConvertTo-ZidUninstallPlan`), jadi `-WhatIf` nampilin persis yang bakal dihapus.
  1. Stop service → kill `winws`/`winws2` yang exe-nya di install root atau `vendor\` zid → `sc.exe delete zapret-id` → hapus `%ProgramFiles%\zapret-id`. **Bukan** `taskkill /IM winws.exe`: itu ikut matiin stack lain (Flowseal dkk), padahal stack lain nggak boleh di-kill.
  2. `-RemoveDriver`: `sc.exe stop` (kalau jalan) + `sc.exe delete` buat `WinDivert`, `WinDivert14`, `monkey` yang kedaftar. Service driver yang nggak kedaftar itu normal (§13). Ada stack lain yang jalan → driver dilewatin + `!`. Driver bisa baru hilang setelah reboot.
  3. DNS: `Restore-ZidDnsState`, jadi cuma jaringan yang lagi nyambung yang dibalikin. Jaringan lain yang masih di backup disebut namanya + suruh `dns off` di sana. Langkah DNS tetap jalan walau langkah service gagal.
  4. `%ProgramData%\zapret-id` (hostlist, profil, log, backup) **disimpen**, path-nya ditampilin.

---

## 8. Detail teknis: blockcheck

### Cara jalanin (dari PowerShell yang **udah elevated**)
Jangan lewat `blockcheck.cmd` / `elevator.exe` (belum jelas env var diteruskan). Panggil langsung:
```
<bundle>\cygwin\bin\bash.exe -i <path-cygwin-ke>/blockcheck/zapret/blog.sh
```
`-i` wajib (biar `/etc/bash.bashrc` naruh curl bundel di depan PATH). Path script dikirim dalam format campuran `C:/Users/.../blog.sh`, sama kayak `blockcheck.cmd` sendiri (`cygpath -m`). Nggak perlu `cygpath -u`.
**Dicek 2026-12-01** pakai bash bundle + script dummy (bukan blockcheck): env var nyampe, path dengan folder `-alfrzdv` aman, `-i` naruh `/usr/local/bin/curl` (8.10.1 cygwin) di depan, exit code kebaca. Noise "no job control" + daftar alias dari bashrc itu normal.
Blockcheck pakai binary sendiri di `blockcheck\zapret\nfq\` (winws, WinDivert64.sys identik sama `zapret-winws\`, tapi `WinDivert.dll`-nya build beda). Semuanya plus `bash.exe`/`cygpath.exe`/`blockcheck.sh`/`blog.sh` udah di-pin di `bundle.lock.json`.

Env var yang **wajib di-set eksplisit** (semuanya, biar ga ada prompt):
```
BATCH=1
DOMAINS="<dari -Domains atau 3 domain pertama hostlist>"   # dipisah spasi; JANGAN rutracker.org/reddit.com
IPVS=4
ENABLE_HTTP=1  ENABLE_HTTPS_TLS12=1  ENABLE_HTTPS_TLS13=1  ENABLE_HTTP3=0
REPEATS=5            # bukan 2: DPI Telkomsel bocor ±30%, REPEATS=2 lolos kebetulan 9% per strategi (§13)
SCANLEVEL=quick      # -Full → standard
SKIP_DNSCHECK=1  SECURE_DNS=1     # DNSCHECK bawaan isinya domain Rusia
```

### Sebelum & sesudah run
- **Sebelum**: stop service `zapret-id`, kill semua `winws*`/`goodbyedpi`, minta Faris matiin VPN, catat status TCP timestamps (`netsh interface tcp show global`).
- **Sesudah / abort / timeout**: **kill `winws.exe` sisa** (blockcheck1 ga punya guard timer). Kalau timestamps tadinya mati dan strategi terpilih nggak pakai `ts` → tawarin balikin (`netsh interface tcp set global timestamps=disabled`).
- Blockcheck di Cygwin **selalu** jalanin `netsh interface tcp set global timestamps=enabled` (`blockcheck.sh` baris 406–408). Jadi "catat sebelum, tawarin balikin sesudah" itu wajib.
- Exit code `7` = blockcheck ga nemu DoH yang jalan. **Tapi exit code ini hilang** karena `blog.sh` = `blockcheck.sh | tee` lalu `unix2dos`. Status run dibaca dari isi log: `could not find working DoH server`, dan ada/nggaknya `* SUMMARY`.
- Log ada di `<bundle>\blockcheck\blockcheck.log`, **CRLF**, **ditimpa tiap run**. Hapus dulu sebelum run (biar log basi nggak ke-parse), terus copy ke `logs\blockcheck-<timestamp>.log`, juga kalau di-abort.
- Durasi bisa puluhan menit. Tampilkan progres (tail log) dan estimasi.

### Parse `* SUMMARY`, bukan baris `!!!!!`
Baris `!!!!! ... working strategy found ... !!!!!` cuma pemenang pertama dan bagian `--wf-*`-nya kebuang. Ambil **kemunculan terakhir** `* SUMMARY` sampai baris kosong / `* COMMON` / EOF.

| Tujuan | Regex |
|---|---|
| Format baru (v71+) | `^(curl_test_(?:http\|https_tls12\|https_tls13\|http3)) ipv([46]) (\S+) : (.+)$` |
| Format lama | `^ipv([46]) (\S+) (curl_test_\S+) : (.+)$` |
| COMMON | `^(curl_test_\S+) ipv([46]) : (winws2? .+)$` |

Simpan hanya nilai yang diawali `winws `. Nilai lain (`working without bypass`, `test aborted...`) dicatat sebagai status, bukan strategi. ⚠️ **Jebakan:** `winws not working` (dari `report_strategy`) juga diawali `winws `, jadi harus dicek duluan sebelum aturan "diawali winws".

Format SUMMARY di atas **udah dicocokin ke kode `blockcheck.sh` commit caf11b2** (2026-12-01): `report_append` nyimpen `"<testf> ipv<N> <domain> : <nilai>"`, COMMON `"<testf> ipv<N> : <nilai>"`, nilai strategi = `winws --wf-l3=ipvN --wf-tcp|udp=PORT <strategi>`. Path fake di strategi berformat `/cygdrive/c/...`. Tapi tetap **belum pernah dilihat dari log Windows asli** → checkpoint Fase 3.

### Konversi summary → argumen winws produksi
1. Buang `winws` dan `--wf-l3=... --wf-tcp=...` milik blockcheck.
2. Bungkus jadi profil sesuai tes:
   | Tes | WF global | Filter profil |
   |---|---|---|
   | `curl_test_http` | `--wf-tcp=80` | `--filter-tcp=80 --filter-l7=http` |
   | `curl_test_https_tls12/13` | `--wf-tcp=443` | `--filter-tcp=443 --filter-l7=tls` |
   | `curl_test_http3` | raw-part QUIC | `--filter-udp=443 --filter-l7=quic` |
3. Tambah `--hostlist="<ProgramData>\zapret-id\hostlist.txt"` di tiap profil (pengganti ipset sementara blockcheck).
4. Path `/cygdrive/c/...` → path Windows (`cygpath -w`). File `blockcheck\zapret\files\fake\*.bin` yang dirujuk **di-copy** ke `%ProgramData%\zapret-id\fake\` (karena nggak ada di `zapret-winws\files\`).
5. Validasi pakai `--dry-run`.

**Fakta dari log asli Telkomsel (2026-12-01, `tests/fixtures/real-telkomsel-strategies.log`, 56 strategi), wajib ditangani konverter Fase 4:**
- Nilai khusus `--dpi-desync-fake-tls=0x00000000` dan `--dpi-desync-fake-tls=!` (bisa dua kali di satu strategi), plus `--dpi-desync-fake-tls-mod=rnd,rndsni,dupsid,padencap`. Jangan di-quote atau di-escape sembarangan di file `@args`.
- Path `--dpi-desync-fake-syndata=/cygdrive/c/.../blockcheck/zapret/files/fake/tls_clienthello_iana_org.bin` → konversi ke path Windows + salin `.bin`-nya.
- Opsi HTTP non-desync juga muncul sebagai strategi: `--hostcase`, `--hostspell=hoSt`, `--methodeol`.
- Cuma 1/56 yang butuh fooling `ts` (http `hostfakesplit`), jadi aturan "tanpa ts" di pemilihan gampang dipenuhin.

### Pemilihan strategi (`Select-ZidBestStrategy`)
Rencana awal: kerja di **tls12 DAN tls13** untuk semua domain uji → tanpa fooling `ts` → mode desync paling sedikit → `repeats` paling kecil.
⚠️ **Data asli 2026-12-01 (Telkomsel): irisan tls1.2 ∩ tls1.3 = NOL** (19 vs 18 strategi, beda varian parameter). winws juga nggak bisa bedain 1.2/1.3 (`--filter-l7=tls`). Aturan yang dipakai:
1. Kandidat TLS: maks 5 dari **tls1.3** dulu (ClientHello browser modern nawarin 1.3), yang juga ada di tls1.2 diranking paling atas. Habis itu maks 5 dari **tls1.2** yang belum kepilih. Hasil akhir ditentuin verifikasi 10/10 di trafik asli. Sebelum 2026-12-01 19:17 kandidat cuma diambil dari tls1.3, jadi strategi tls1.2 yang lolos 5/5 nggak pernah dicoba.
2. Lanjut: tanpa `ts` → mode desync paling sedikit → `repeats` paling kecil → **urutan blockcheck** (jangan pakai "token paling sedikit": itu sempat bikin `syndata` urutan ke-18 naik ke posisi #1).
3. Strategi harus kerja di **semua** domain uji (irisan per domain).
4. **5 kandidat teratas diverifikasi beneran** (`Invoke-ZidProfileTrial`: winws nyala + `Test-ZidSite`, harus OK 10/10). Yang pertama lolos disimpen bareng alasannya. http pakai kandidat http teratas tanpa verifikasi (`Test-ZidSite` cuma https).

---

## 9. Detail teknis: probe cepat & status

`Test-ZidSite <domain>` pakai `curl.exe -sS -o NUL -w "%{http_code} %{redirect_url}" --max-time 8 https://<domain>`, lalu klasifikasi:
- resolve ke IP block page / CNAME internetpositif → `DNS_BLOCKED`
- curl exit 35/56 / "connection reset" → `DPI_RESET`
- 302 ke `lamanlabuh.aduankonten.id` atau `internetbaik.telkomsel.com/block` → `HTTP_REDIRECT` (taruh daftar host block page di config)
- connect timeout padahal DNS bener dan semua preset gagal → `IP_BLOCKED?` (pakai tanda tanya, ini dugaan)
- 2xx/3xx normal → `OK`

Tambahan dari data asli 2026-12-01:
- Respons HTTP **apa pun** (termasuk `403` dari server) = `OK`, kecuali redirect ke host block page. Daftar IP/CNAME/host blokir ada di `config/block-signatures.json`.
- DPI Telkomsel nggak konsisten dan **bocor ±30%** (tanpa bypass OK 3/10, data 2026-12-01). Karena itu tiap domain dites **10×** (`$script:ZidSiteAttempts` di `Probe.ps1`):
  - Preset/kandidat cuma lolos kalau 10/10. Berhentinya di gagal pertama, jadi preset jelek tetap cepet. Peluang lolos kebetulan 0,3¹⁰ ≈ 0,0006%. Sebelumnya pakai 3×, peluangnya 2,7% per preset, dan P3b sempat kesimpen gara-gara itu.
  - Baseline tanpa bypass dan verifikasi `on` jalanin 10 percobaan penuh (`-AllAttempts`), terus nampilin `x/10 ok`. Berhenti duluan kalau kena `DNS_BLOCKED` atau `TIMEOUT`.
- curl `7` dengan DNS bener → `IP_BLOCKED?`. Kalau curl `7` karena DNS ngasih IP blokir, itu ketangkep duluan sebagai `DNS_BLOCKED`.

`zid status` (keputusan Fase 6, disetujui Faris 2026-12-02):
- Tiap domain di hostlist dites **3×** pakai `-AllAttempts` (`$script:ZidStatusAttempts`), tampil `x/3 ok`. Status cuma buat cek cepet. Aturan 10/10 tetap dipakai buat milih strategi.
- Profil yang dipakai service dibaca dari Description service. Kalau beda sama key jaringan sekarang, muncul `!` + saran `on`.
- Satu saran per status (`ConvertTo-ZidStatusAdvice`): `DNS_BLOCKED` → `dns on` (saran lain ditahan, DNS dulu); `DPI_RESET`/`HTTP_REDIRECT` → `on` kalau service mati, `probe` kalau service jalan; `IP_BLOCKED?` → zid nggak bisa (butuh VPN/proxy); `TIMEOUT` → `dns status`.
- Log yang gagal ditulis karena akses ditolak (log harian dibikin proses admin, user biasa cuma bisa baca) = diem, tanpa `!`.

`Invoke-ZidPresetProbe`:
1. Cek tanpa winws dulu. Kalau semua `OK`, jaringan ini nggak butuh bypass (profil kosong disimpen). Kalau ada `DNS_BLOCKED`, berhenti dan suruh `dns on` (winws nggak bisa benerin DNS).
2. Tiap preset: `--dry-run` → start winws foreground (hostlist sementara = domain uji) → tunggu 2 detik → `Test-ZidSite` → stop.
3. Preset pertama yang bikin semua `OK` → dipakai. Kalau nggak ada → blockcheck `quick` + verifikasi kandidat (`-Full` = langsung blockcheck `standard`).
4. Argumen final pakai hostlist **asli**, dicek `--dry-run`, terus disimpen ke `profiles\<key>.json` + `winws-args\<key>.txt`.

### Profil per jaringan
`Get-ZidNetworkKey` = hash dari SSID (atau nama profil NLM kalau kabel) + gateway MAC + prefix /16 IP publik kalau bisa didapat. Prefix penting: Telkomsel dengan IP `114.x` dilaporkan beda perilaku. Kalau `zid on` jalan di jaringan tanpa profil → minta `zid probe`.

---

## 10. Environment check (`zid doctor`)

| Cek | Cara | Kalau gagal |
|---|---|---|
| Windows build | `[Environment]::OSVersion` / `Get-CimInstance Win32_OperatingSystem` | < 22000 → mode Win10 (DoH sistem off) |
| Arsitektur | `$env:PROCESSOR_ARCHITECTURE` | ARM64 → `✕`, jelasin butuh testsigning, **jangan** `bcdedit` |
| Admin | `WindowsPrincipal.IsInRole(Administrator)` | info aja |
| VM | `Win32_ComputerSystem.Model` (VirtualBox/VMware) | `!` trik paket biasanya gagal di NAT VM |
| HVCI | `HKLM\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity\Enabled` | `!` belum pasti WinDivert bisa load; kalau gagal muncul "A driver can't load on this device" |
| Software bentrok | service/proses: Killer, Intel Connectivity Network Service, AdguardSvc, Check Point (`TracSrvWrapper`, `EPWD`), SmartByte, GoodbyeDPI, VPN client, service `winws1`/`winws2`/`zapret` | `!` sebutin satu-satu |
| Bundle | `Test-ZidBundle` | suruh `zid setup` |
| Path non-Latin | cek path bundle | `!` pindahin ke path ASCII |

---

## 11. Konvensi kode

- Tiap file: `Set-StrictMode -Version Latest`; `$ErrorActionPreference = 'Stop'` di entry point.
- Nama fungsi `Verb-ZidNoun` dengan verb resmi PowerShell (`Get-Verb`). **Tanpa alias** (`sc`, `%`, `?`, `ls`).
- Fungsi pengubah sistem: `SupportsShouldProcess`, idempoten, dan punya pasangan rollback.
- Fungsi parsing/konversi **murni** (input string → output object), biar gampang dites tanpa admin.
- Semua aksi dicatat `Write-ZidLog` ke `logs\` (timestamp, level, perintah, hasil).
- Pesan ke user pakai bahasa Indonesia santai, pendek, dan **selalu kasih langkah berikutnya**.
- Output ke layar **cuma lewat `Ui.ps1`** (tema Monolith): judul section UPPERCASE, baris lowercase gaya log (`bundle · caf11b2 · hash cocok`), glyph `✓ ! ✕ → ·`, **tanpa emoji**. Warna cuma di glyph status, teks tetap abu. Hormati `NO_COLOR`; override pakai `ZID_COLOR=none|basic|truecolor` dan `ZID_ASCII=1`.
- File `.ps1` **ASCII-only**. Karakter non-ASCII dibangun dari codepoint (`[char]0x2713`), karena PS 5.1 baca file tanpa BOM pakai codepage ANSI.
- Path pakai `Join-Path`, selalu di-quote. Hati-hati spasi di `C:\Program Files`.

---

## 12. Rencana fase

Tiap fase: skeleton + TODO dulu → Faris review → implementasi → test lokal (non-admin) → **checkpoint: perintah uji buat Faris** → stop.

| Fase | Isi | Checkpoint (Faris jalanin) |
|---|---|---|
| **0** | Skeleton semua file di §4, `zid.ps1` dispatch + help, `Write-ZidLog`, setup Pester/PSScriptAnalyzer | `.\zid.ps1 help`, `Invoke-Pester` |
| **1** | `Environment.ps1`, `Bundle.ps1`, `zid doctor`, `zid setup`, `bundle.lock.json` | `.\zid.ps1 setup`, `.\zid.ps1 doctor` → kirim output |
| **2** | `Network.ps1`, `Dns.ps1`, `zid dns on/off/status` + backup/rollback + probe DoH | (admin) `dns on -WhatIf` → `dns on` → `dns status` → `dns off` → cek DNS balik normal |
| **3** | `Blockcheck.ps1` runner + parser. Fixture awal dari kode, lalu **minta Faris jalanin blockcheck sekali dan kirim log aslinya** buat fixture beneran | (admin) `probe -Full -Domains <1 domain>` → kirim `blockcheck-*.log` |
| **4** | `Strategy.ps1` konverter + pemilihan, `Engine.ps1` (foreground + `--dry-run`), `Probe.ps1` + `presets.json` | (admin) `probe` → lihat preset mana yang tembus |
| **5** | `Service.ps1`, `zid on/off`, deteksi konflik stack | (admin) `on` → buka situs di browser → `off` |
| **6** | `zid status` + klasifikasi, `zid uninstall` | `status`, lalu `uninstall -WhatIf`, `uninstall` → pastikan bersih |
| **7** | Profil per jaringan + `README.md` + disclaimer | ganti WiFi ↔ hotspot, `on` minta probe di jaringan baru |
| **8** *(opsional)* | Engine `winws2` + `blockcheck2` (`--lua-init=@lua\zapret-lib.lua --lua-init=@lua\zapret-antidpi.lua`, `--wf-tcp-out`, `--lua-desync=...`). Catatan: `--dry-run` winws2 **nggak ngecek Lua** → health check pakai start sebentar + `--debug=@log`. | bandingin hasil winws vs winws2 |

---

## 13. Hal yang belum terverifikasi (cek di mesin asli)

- Format `* SUMMARY` blockcheck dari log Windows asli → **checkpoint Fase 3**. Udah dicocokin ke kode (lihat §8), fixture awal di `tests/fixtures/*.log` diturunin dari kode.
  - ✓ **2026-12-01, log asli pertama** (Win11 26300, Wi-Fi rumah Faris, DoH aktif): CRLF, baris status `curl_test_<x> ipv4 <domain> : working without bypass` persis sesuai parser. Fixture disamarkan: `tests/fixtures/real-win11-26300-no-bypass.log`. Runner jalan ujung ke ujung (bash, env, DoH blockcheck, copy log, parse).
  - **Belum:** baris **strategi** (`... : winws --wf-... --dpi-desync=...`) dari log asli. Butuh domain yang diblok DPI.
- ✓ **Telkomsel via hotspot iPhone (2026-12-01, 1 domain):**
  - DNS dibajak ke `202.3.218.137` (ada di daftar §6). HTTP lewat IP itu di-302 ke `internetbaik.telkomsel.com/block?orig_url=...`, jadi **domain ini juga block page**, tambahin ke klasifikasi `HTTP_REDIRECT` §9.
  - Dengan DNS dibuang (curl `--doh-url` + `--resolve`): DPI HTTP **ada tapi nggak konsisten**. Request ke IP asli kadang lolos (`301`), kadang disuntik `302` ke `lamanlabuh.aduankonten.id`.
  - Baseline blockcheck (curl OpenSSL, REPEATS=2): http 2× `302` lamanlabuh, tls1.2 1× tembus + 1× **reset (curl 35)**, tls1.3 2× **reset**. Jadi **DPI SNI ada** dan nggak konsisten. Tes curl Schannel yang 2× `403` itu cuma kebetulan lolos, jangan disimpulin dari 1–2 percobaan.
  - Strategi pertama yang tembus: http `--hostcase`, tls1.2 `--dpi-desync=multisplit --dpi-desync-split-pos=2`, tls1.3 `--dpi-desync=multidisorder --dpi-desync-split-pos=1` (run masih jalan waktu dicatat).
  - Hotspot punya IPv6 (`example.com` keluar lewat IPv6).
- ✓ **BUG Fase 2, ketemu & dibenerin 2026-12-01:** Windows 11 nyimpen DNS Wi-Fi **per jaringan**, bukan per adapter.
  - Nilai di level `Tcpip\Parameters\Interfaces\{GUID}` = config **live** jaringan aktif (`DhcpNetworkHint` = SSID di-hex dengan nibble ditukar, misal "contoh" → `36F6E647F686`).
  - Subkey `...\{GUID}\<hint>` = simpenan jaringan lain, ditulis Windows waktu pindah jaringan. `Tcpip6` sama. `DohFlags` (`DohInterfaceSettings`) per adapter, dipakai bareng semua jaringan.
  - Fix:
    - backup v2 dikunci (adapter, `NetworkHint`), dan snapshot `DohFlags` diambil sekali per adapter di level backup (`dohFlags`)
    - `dns off` cuma balikin jaringan yang lagi nyambung; selama masih ada jaringan lain di backup, `DohFlags` + tabel DoH dibiarin dan backup disimpen, plus dikasih tau harus nyambung ke mana
    - entri backup v1 (tanpa hint) dianggap jaringan sekarang
  - **Belum dites di mesin asli**, butuh checkpoint pindah jaringan. Opsi nulis langsung ke subkey jaringan lain **sengaja nggak dipakai**: perilaku Windows-nya nggak terdokumentasi.
- ✓ **Checkpoint Fase 4 langkah A (2026-12-01, Wi-Fi rumah):** `probe -Domains <1 domain>` → baseline 3× OK → "nggak butuh winws", profil `tanpa bypass` disimpen (key `3278743ae275`, sama kayak `Get-ZidNetworkKey` di Fase 2). winws **nggak** sempat jalan, jadi format `@args` + load WinDivert masih nunggu langkah B (hotspot).
- ✓ **2026-12-01 17:00, checkpoint Fase 4 langkah B lolos** (hotspot iPhone Telkomsel, key `519edada19b5`, DoH nyala, 1 domain):
  - `--dry-run` + winws foreground (argumen langsung) + WinDivert jalan. Nggak ada `winws` yang nyisa sesudahnya.
  - Preset, 2 run berturut-turut dengan hasil sama: P1 `DPI_RESET`, P2 `TIMEOUT`, P3 `TIMEOUT`, **P3b `OK`**. Artinya `fake,multidisorder` + fooling `badseq` tembus, sedangkan `md5sig` (P3) dan `badsum` (P2) nggak. P4 nggak dicoba karena probe berhenti di pemenang pertama. Probe sampai P3b makan ±30 detik.
  - Profil yang disimpen cuma TLS, karena P3b nggak punya profil http.
- ✓ **2026-12-01, `-WhatIf` bocor ke autoload modul bawaan:** di proses baru, `on -WhatIf` nampilin 12 baris "What if: Set Alias" dari `CimCmdlets` dan 2 baris "New Alias" dari `NetTCPIP`. Sekarang `zid.ps1` nge-load dua modul itu duluan dengan WhatIf dimatiin **di scope script**, karena kalau dimatiin di child scope (`& { ... }`), `NetTCPIP` tetap bocor. Modul lain yang dipakai zid (DnsClient, NetAdapter, NetConnection, NetSecurity, dll) udah dicek dan nggak bocor. Kemungkinan `dns on -WhatIf` dari awal juga kena, cuma nggak ketahuan.
- **2026-12-01 17:37, checkpoint Fase 5 putaran 1** (hotspot Telkomsel, DoH nyala, profil P3b):
  - ✓ `on` nyalin engine, `New-Service` nyimpen binPath **persis** (`sc.exe qc`: `"C:\Program Files\zapret-id\zapret-winws\winws.exe" --comment=zapret-id --wf-tcp=443 ... --dpi-desync-fooling=badseq`, LocalSystem, AUTO_START), dan service jalan (proses `winws.exe` dari Program Files).
  - ✓ `off` → `Stopped` + `Manual`.
  - ✕ `on -WhatIf` (admin) gagal di `--dry-run`: WhatIf kebawa ke `Start-ZidWinwsProcess`, jadi winws nggak di-start dan `$null.WaitForExit()` meledak. Udah dibenerin (`--dry-run` + bersihin folder sementara jalan dengan `-WhatIf:$false`), ada test regresinya.
  - Verifikasi sesudah `on`: `DPI_RESET` (1 sampel). Dijawab putaran 2 di bawah.
- **2026-12-01 ±17:50, checkpoint Fase 5 putaran 2** (hotspot, DoH nyala, `Test-ZidSite` 10× per mode, 1 domain):
  - Tanpa bypass OK **3/10**, winws foreground P3b **3/10**, service P3b **4/10**. `on -WhatIf` udah jalan normal sesudah fix.
  - Service sama aja kayak foreground, dan dua-duanya nggak beda dari tanpa bypass. **P3b nggak efektif.** 3/3 OK waktu probe 17:00 kemungkinan cuma untung. winws foreground kebukti nyentuh trafik, karena P2/P3 konsisten `TIMEOUT` (beda dari tanpa bypass).
  - **DPI Telkomsel bocor ±30%** (1 sampel 10×, rentang ketidakpastiannya lebar). Akibatnya:
    - Kriteria probe "3× OK" bisa lolos kebetulan dengan peluang 0,3³ ≈ 2,7% per preset.
    - blockcheck `REPEATS=2` lolos kebetulan 9% per strategi. Dugaan kuat: sebagian besar dari 56 strategi di log Telkomsel itu kebetulan, dan itu cocok sama irisan tls1.2 ∩ tls1.3 yang nol.
  - Belum kebukti: winws mode service beneran nge-desync. Butuh strategi yang efektif dulu.
  - Edge (Secure DNS) **kebuka** selama service jalan (Faris, 1 sampel). Belum dibandingin sama kondisi service mati, jadi belum ngebuktiin P3b jalan: curl tanpa bypass aja tembus 3/10, browser ngulang koneksi yang di-reset, dan Edge bisa lewat QUIC (UDP 443), yang nggak dicakup profil.
  - Belum: reboot sesudah `off`. QUIC belum ditangani (profil cuma TCP 443).
- **2026-12-01 19:07, probe ulang pakai aturan 10/10 + REPEATS=5** (hotspot, DoH nyala, 1 domain):
  - Preset: P1 `DPI_RESET`, P2/P3 `TIMEOUT`, **P3b `DPI_RESET` (2/3 ok)**, P4 `DPI_RESET`. Aturan 10/10 ngebuang P3b yang sebelumnya lolos kebetulan.
  - Blockcheck quick, REPEATS=5, 9,7 menit. Satu strategi per tes, semuanya 5/5: http `--hostcase`, tls1.2 `multisplit --dpi-desync-split-pos=host+1`, tls1.3 `fake,multisplit --dpi-desync-ttl=1 --dpi-desync-split-pos=1,midsld`.
  - Waktu itu kandidat cuma diambil dari tls1.3, dan kandidat itu gagal di percobaan ke-2. tls1.2 `host+1` nggak pernah diuji, jadi aturannya dibenerin (§8). Catatan: fake TTL 1 lewat hotspot kemungkinan mati di hop pertama (iPhone), jadi kemungkinan nggak pernah nyampe ke DPI.
  - Baseline tanpa bypass cuma tampil di layar, belum masuk log. Sekarang udah dicatat.
  - Profil hotspot masih P3b (probe gagal, jadi nggak ditimpa). Jangan `on` di hotspot sebelum probe ulang lolos.
  - TCP timestamps nyala sejak blockcheck 13:52 (sebelumnya mati) dan belum dibalikin.
- **2026-12-01 20:43, Wi-Fi rumah:** `probe` → tanpa bypass OK **10/10**. Profil `tanpa bypass` sekarang kebukti pakai aturan baru.
- **2026-12-01 20:46, hotspot, probe ketiga** (10/10, REPEATS=5, kandidat tls1.3 + tls1.2):
  - Tanpa bypass `DPI_RESET (6/10 ok)`. **Bocornya naik dari 3/10 jadi 6/10 dalam 3 jam.**
  - Preset: P1 2/3, P2/P3 `TIMEOUT` (P2/P3 udah 4 run berturut-turut timeout), P3b 1/2, P4 0/1.
  - Blockcheck quick 26,8 menit. tls1.2 baru nemu strategi di percobaan strategi ke-712. Dari ±800 percobaan curl tls1.2, cuma **98 (±12%)** yang tembus, sisanya reset, `SSL_ERROR_SYSCALL`, atau timeout. Strategi yang ketemu (`fake,multisplit` / `fake` + `datanoack` + fake-tls mod) **beda total** dari run 19:17.
  - Verifikasi: kandidat tls1.3 4/5 lalu reset, kandidat tls1.2 0/1. Nggak ada profil yang disimpen.
  - **Kesimpulan:** DPI Telkomsel bocornya naik-turun dan kayaknya datang berkelompok (bursty), jadi strategi apa pun bisa lolos 5× berturut-turut pas DPI lagi longgar. Untuk domain ini di hotspot belum ada strategi TCP yang terbukti jalan. Catatan: blockcheck pakai curl OpenSSL, sedangkan `Test-ZidSite` pakai curl Schannel, jadi ClientHello-nya beda.
  - **Keputusan Faris 2026-12-01:** perburuan strategi Telkomsel **distop dulu**. `probe -Full` belum dijalanin.
- **2026-12-01 21:48, checkpoint Fase 5 putaran 3** (`on -WinwsLog`, hotspot, profil P3b):
  - ✓ winws mode service: hostlist ke-load (`Loaded 1 hosts`), profil P3b kebaca, WinDivert nangkep paket, `off` berhenti bersih (`QUIT requested`).
  - ✕ Belum kebukti desync di service: selama ±12 detik service jalan, **nggak ada SYN ke IP domain uji**. Yang ada cuma DoH ke Cloudflare dan trafik latar. Semuanya "profile 0 matches, reinject unmodified", sesuai harapan.
  - Verifikasi `TIMEOUT (0/1)` kemungkinan karena **DoH macet**, bukan winws: SYN ke `1.1.1.2:443` dikirim ulang (seq sama) tanpa SYN-ACK, dan paket DoH IPv6 juga dikirim ulang. Masalahnya, `ConvertTo-ZidSiteStatus` ngebuang pesan curl buat exit 28, jadi timeout waktu resolve nggak bisa dibedain dari timeout waktu konek.
- **2026-12-01 21:52–22:59, putaran 4 + pindah jaringan** (dibaca dari `zid-20261201.log` dan `winws-debug.log` tanggal 2026-12-02):
  - `on -WinwsLog` di hotspot. Service jalan 40 menit (21:52–22:32), dan di tengahnya Faris pindah ke Wi-Fi rumah 5 GHz. Debug log 35.672 baris: 41 paket dari IP hotspot, 3.384 dari Wi-Fi rumah. **Desync nol**, dan domain uji nggak pernah muncul sebagai hostname. Desync mode service masih belum kebukti.
  - Di log, `StartService` 21:52:34, tapi "service jalan" baru 22:01:53. Di kode, di antara dua baris itu cuma ada tulis ke layar, dan baris verifikasi/"selesai" nggak pernah ketulis. Dugaan: console ke-pause (QuickEdit) lalu di-Ctrl+C. Nggak bisa dipastiin dari log.
  - `dns on` gagal 3× selama service masih nyala (22:02, 22:28, 22:29: semua kandidat DoH nggak tembus). Habis `off` 22:32, `dns on` 22:57 tembus. Debug log nunjukin winws nahan ClientHello yang kepecah 2 segmen buat dicek ke hostlist (157×, termasuk ke `1.1.1.2`). **Baru korelasi**, belum kebukti winws penyebabnya.
  - ✕ **Bug pindah jaringan kejadian beneran.** Pindah dari hotspot ke Wi-Fi rumah 5 GHz (belum pernah di-backup), Windows ikut bawa `NameServer` static `1.1.1.2,1.0.0.2` dari hotspot. `dns on` 22:57 nyatet itu sebagai kondisi asli, terus `dns off` 22:59 "balikin" ke static `1.1.1.2`. Fix: backup nganggep DNS static yang isinya IP provider zid sebagai DHCP kalau adapter itu masih punya backup jaringan lain (`Test-ZidProviderDns`). ✓ **Dites Faris 2026-12-02** (Wi-Fi rumah 5 GHz): `dns on` nyatet `kebawa ... dicatat dhcp`, `dns off` cuma `ResetAdapterDns`, DNS balik `192.168.0.1`.
- ✓ **2026-12-02, ISP rumah = Biznet, Chrome nyasar ke `https://www.biznetnetworks.com/safesurf`** padahal `dns on` aktif:
  - Resolver Windows (DoH) ngasih IP asli. Query biasa UDP 53 ke `1.1.1.2` dibajak jadi `202.169.44.80`. Chrome pakai DNS client sendiri (kayak Edge, temuan 2026-12-01) dan Secure DNS-nya belum diset.
  - `202.169.44.80` port 443 nolak koneksi (curl 7), port 80 jawab `302 https://www.biznetnetworks.com/safesurf`. Jadi Chrome gagal HTTPS, mundur ke HTTP, terus diarahin ke block page.
  - HTTP ke IP asli dijawab `301` ke https situsnya sendiri: **nggak ada DPI HTTP** di Biznet, blokirnya cuma DNS.
  - `www.biznetnetworks.com` ditambah ke `httpBlockHosts`.
  - Toggle Secure DNS Chrome **disabled**: ada policy dari aplikasi lain (`HKLM\SOFTWARE\Policies\Google\Chrome\ExternalProtocolDialogShowAlwaysOpenCheckbox=1`), jadi Chrome nganggep dirinya "managed". Edge nggak punya policy, makanya bisa diset. Mesin nggak join domain, parental control mati.
  - ✓ Fix: Faris pasang policy `DnsOverHttpsMode=secure` + `DnsOverHttpsTemplates=https://security.cloudflare-dns.com/dns-query` di key yang sama (dicek di registry 2026-12-02, Faris lapor beres). Balikin: `Remove-ItemProperty` dua nilai itu. Ide fitur (belum disetujui): zid ngatur DoH browser lewat policy.
- ✓ **2026-12-02, reboot sesudah `off` lolos:** `off` 2026-12-01 22:32, boot 2026-12-02 09:26. Service `Stopped` + `Manual`, nggak ada proses `winws`, dan event log SCM nggak nyatet start `zapret-id` sesudah boot.
- **2026-12-02, service driver `WinDivert` nggak permanen:** event 7045 nyatet `WinDivert` di-install 2× (13:52 dari `blockcheck\zapret\nfq\`, 22:17 dari `%ProgramFiles%\zapret-id\zapret-winws\`), tapi sesudah reboot `Get-Service WinDivert` nggak nemu apa-apa. Buat `uninstall -RemoveDriver` (Fase 6): service driver yang nggak ada itu kondisi normal, bukan error.
- ✓ **2026-12-02, Fase 6 dicoba non-admin di mesin Faris (Wi-Fi rumah 5 GHz):** `status` jalan (service mati, DoH aktif, domain uji `OK 3/3`). `uninstall -RemoveDriver -WhatIf`: plan 2 aksi (hapus service, hapus salinan engine), service driver WinDivert nggak kedaftar, DNS cuma jaringan sekarang, 2 jaringan sisa di backup disebut. Sesudahnya service tetap `Stopped`/`Manual` dan `%ProgramFiles%\zapret-id` masih ada.
- ✓ **2026-12-02, checkpoint Fase 6 lolos** (Faris, admin, Wi-Fi rumah 5 GHz): `uninstall` → `service zapret-id dihapus`, `salinan engine dihapus`, `dns jaringan ini dibalikin`, `data disimpen`, `!` 2 jaringan sisa. Dicek sesudahnya: service nggak ada, `%ProgramFiles%\zapret-id` nggak ada, nggak ada `winws`, DNS `192.168.0.1` (DHCP). `DohFlags` 1.1.1.2/1.0.0.2 sengaja masih ada buat 2 jaringan sisa. `status` sesudahnya: `service belum dipasang`, `doh mati`, domain uji `DNS_BLOCKED` → saran `dns on`. `uninstall -WhatIf` kedua kalinya: 0 aksi. Bug ketemu dan dibenerin: ringkasan `-WhatIf` bilang "dns jaringan ini dibalikin" padahal jaringan ini udah nggak ada di backup.
- ✓ **2026-12-02 15:48, TELKOMSEL (hotspot iPhone) PAKAI PROXY TCP TRANSPARAN.** Dites non-admin, service zid mati, dibandingin sama Wi-Fi rumah (Biznet) pakai IP yang sama:
  - Server jauh: ping (ICMP, nggak di-proxy) 236–373 ms, tapi `time_connect` curl cuma **18–86 ms** (IPv4 + IPv6). Di Wi-Fi rumah `time_connect` ≈ ping (contoh `www.gnu.org` 257 vs 292 ms). Jadi SYN-ACK di hotspot dijawab mesin operator yang deket, bukan server.
  - Alamat TEST-NET yang nggak ada di internet (`198.51.100.10`, `203.0.113.10`, `2001:db8::10`) **nyambung** di port 22, 25, 80, 443, 853, 5555, 8080, 9999, 50000. Di Wi-Fi rumah timeout. Berarti **semua koneksi TCP** (IPv4 + IPv6) diterminasi proxy operator.
  - Ke alamat yang nggak ada, SNI/Host yang diblok cuma timeout. Nggak ada reset, nggak ada 302. Jadi DPI nggak ngeliat sisi laptop → proxy. DPI ngeliat aliran yang dikirim ulang proxy ke server asli.
  - **Akibatnya:** trik winws yang mainan paket TCP dari laptop nggak pernah nyampe ke DPI. Fake (badseq/badsum/TTL) dibuang stack TCP proxy, split/disorder dirakit ulang. Yang bisa lolos cuma perubahan ISI aliran, misal `--hostcase` buat HTTP polos (cocok sama blockcheck yang nemu http `--hostcase`). Buat TLS, SNI nggak bisa diubah tanpa ngerusak koneksi.
  - Ini ngejelasin: semua "strategi tembus" di hotspot = DPI lagi bocor (3/10, 6/10, datang berkelompok), irisan tls1.2 ∩ tls1.3 nol, strategi beda total tiap run, P2/P3 `TIMEOUT`, SYN-ACK TTL 253, MSS 536, sama FIN sebelum ClientHello.
  - Situs uji nggak punya record HTTPS di DNS (nggak ada ECH/HTTP3), dan servernya `ddos-guard`. Jadi di Telkomsel **zid nggak bisa bantu situs ini**. Pilihan realistisnya VPN/proxy (di luar scope) atau pakai jaringan lain.
  - Script uji: `tcp-probe.ps1` (scratchpad sesi 2026-12-02, belum masuk repo).
- **2026-12-02, `zid browser on/off/status` (fitur sesudah Fase 7):** Faris pengen "web yang diblok otomatis kebuka" di Wi-Fi rumah, di Chrome + Edge. Dites non-admin di mesin Faris:
  - `browser status`: Chrome `secure` + template (dipasang manual siang tadi), Edge nggak diatur policy.
  - `browser on -WhatIf`: probe `cloudflare-security` tembus, plan 3 aksi (Chrome mode → `automatic`, Edge mode + template).
  - **Belum:** `browser on` beneran (admin). UAC yang dibuka Claude ke-cancel.
- **Fase 7, belum dites di mesin asli:** (1) winws service (SYSTEM) nerima `--nlm-filter=<nama NLM>` yang ada spasinya, dan namanya cocok sama `Get-NetConnectionProfile.Name`. (2) winws beneran diem di jaringan lain dan nyala lagi pas balik. Cara cek: `on -WinwsLog` di hotspot → pindah ke Wi-Fi rumah → balik, terus liat `winws-debug.log`. Pesan winws v72.12 (dari string di binary): `LOGICAL NETWORK FILTER:`, `logical network is not present. waiting it to appear.`, `logical network now present`, `logical network disappeared. deinitializing windivert.`. Jadi di jaringan lain WinDivert dilepas, nggak cuma dibiarin lewat. Kalau nama nggak cocok, winws nunggu terus dan bypass nggak pernah aktif. Cadangannya: GUID dari `winws --nlm-list`.
  - ✓ 2026-12-02 (non-admin): `on -WhatIf` di Wi-Fi rumah 5 GHz yang belum punya profil → `belum ada profil buat jaringan ini` + saran `probe`.
  - **2026-12-02 14:07, checkpoint Fase 7 putaran 1** (`on -WinwsLog` di hotspot, dibaca dari log):
    - ✓ Key hotspot masih `519edada19b5` (prefix IP nggak ganti kali ini). binPath nyimpen `"--nlm-filter=musdar 3"`, service jalan.
    - ✓ Nama NLM cocok: di hotspot WinDivert langsung aktif dan nangkep trafik `172.20.10.4`.
    - ✓ Pindah ke Wi-Fi rumah: `logical network disappeared. deinitializing windivert.` → `logical network is not present. waiting it to appear.`
    - Belum: balik ke hotspot (`logical network now present`).
    - ✕ Desync tetap nol (Fase 5 masih kebuka). Verifikasi `on` `TIMEOUT 0/1`: 2 koneksi ke IP situs cuma SYN + kirim ulang, **nggak ada SYN-ACK**, jadi ClientHello nggak pernah keluar. 2 koneksi lain belakangan dapet SYN-ACK, tapi ClientHello nggak ada sampai jaringan dipindah.
    - DoH di hotspot juga banyak kirim ulang (SYN ke `1.1.1.2` 45×, SYN-ACK 22×; `1.0.0.2` 40/12). Belum bisa dibedain apakah ini winws atau jalur hotspot yang lagi jelek. Perbandingan service nyala vs mati belum dijalanin.
    - SYN-ACK IPv4 di hotspot TTL-nya 253 buat semua server (104×), jadi itu bawaan jalur hotspot, bukan tanda khusus situs ini.
  - ✓ **2026-12-02 ±14:15–14:20, putaran 2: checkpoint Fase 7 lolos + desync mode service KEBUKTI (Fase 5 ketutup)** (balik ke hotspot, dibaca dari `winws-debug.log`):
    - ✓ `logical network now present` → `windivert initialized`. Jadi service nyala lagi sendiri pas balik ke jaringan profilnya.
    - ✓ Desync beneran jalan di mode service: `hostname: rule34video.com` → `hostlist check ... positive` → `desync profile 1 matches` → `dpi desync src=172.20.10.4:45021 dst=190.115.31.243:443` → `multisplit pos: 1 346` → `sending fake[1]` → `sending multisplit part 3 / 2 / 1` (urutan kebalik = multidisorder). Persis profil P3b. Cuma kejadian 1×, pas sebelum `QUIT requested` (`off`).
    - Temuan jalur hotspot (belum tau penyebabnya):
      - ClientHello dipotong per **536 byte** (MSS kecil). ClientHello 1,8–2,3 KB jadi 4–5 segmen, dan winws nahan segmen pertama (`DELAY desync until reasm is complete`, 24×) buat nyari SNI di **semua** koneksi TLS, bukan cuma yang di hostlist.
      - SYN-ACK IPv4 selalu TTL 253 (2 hop dari laptop), tapi FIN dari server yang sama TTL 52. Dugaan: ada middlebox/proxy TCP operator yang jawab SYN. Kalau bener, trik yang mainan segmen TCP (multisplit/disorder, fake badseq) bisa dirakit ulang dulu sebelum nyampe DPI. Itu bakal ngejelasin kenapa nggak ada strategi yang stabil di Telkomsel. Pemotongan di level record TLS (`--tlsrec`) itu opsi `tpws` (proxy, Linux), **bukan** winws. Dicek 2026-12-02: nggak ada di winws v72.12, dan di Lua winws2 (`zapret-antidpi.lua`) juga nggak ada fungsi siap pakainya. Jadi belum ada kandidat yang jelas.
      - Server nutup koneksi (FIN) **sebelum** ClientHello keluar di DoH `1.0.0.2` 6/28, `1.1.1.2` 4/29, IP situs 3/7. Bukan khusus situs ini. Belum bisa dibedain winws atau jalur hotspot, soalnya output `curl` nyala-vs-mati belum dikirim (nggak ada di log zid).
- **Risiko key jaringan (dugaan, belum ada data):** `Get-ZidNetworkKey` ikut nge-hash prefix /16 IP publik. Di hotspot seluler prefix-nya bisa ganti, jadi key berubah dan `on` minta `probe` lagi walau jaringannya sama. Kalau ini kejadian, opsinya: prefix dikeluarin dari key dan cuma disimpen sebagai info di profil.
- winws1 v72.12 dukung `--debug=0|1|syslog|@<filename>`. Isi log-nya antara lain `dpi desync src=... dst=...`, `sending fake[...]`, `multisplit pos`, dan `matching desync profile not found`. Bisa dipakai buat ngebuktiin winws mode service nge-desync tanpa nunggu strategi yang ampuh.
- **Jaringan rumah Faris (2026-12-01, 1 sampel):** domain yang diblok DNS tembus semua tes (http/tls1.2/tls1.3) tanpa bypass setelah DoH. Belum ketemu blokir DPI di jaringan ini. Coba hotspot HP (Telkomsel/XL/Tri) buat ngetes DPI.
- Parser `netsh interface tcp show global` (`ConvertFrom-ZidTcpGlobal`) ngasih `unknown` di Win11 26300, padahal blockcheck nyalain timestamps. Regex-nya kebukti bener lawan teks asli (`RFC 1323 Timestamps : enabled/disabled`, 2026-12-01). Dugaan penyebabnya output netsh ter-redirect jadi UTF-16 yang ke-decode IBM437 (ada NUL), jadi sekarang NUL dibuang dulu. ✓ **Dikonfirmasi 2026-12-01:** setelah fix, `Get-ZidTcpTimestamp` di mesin Faris ngasih `disabled` (sesuai state). Cadangan lewat baris log `enabling tcp timestamps` tetap dipertahanin.
- ✓ **2026-12-01, ISP rumah Faris ngebajak SEMUA UDP 53 secara transparan:** query biasa ke `1.1.1.2`, `8.8.8.8`, `9.9.9.9` semuanya dijawab `202.169.44.80`. Cuma resolver Windows (DoH) yang dapet IP asli.
- ✓ **2026-12-01, Edge nge-bypass DoH Windows:** walaupun `dns on` sukses dan curl tembus, Edge tetap `ERR_CONNECTION_REFUSED`, dan clear host cache + flush socket **nggak** nolong. Penyebabnya DNS client bawaan Chromium kirim query biasa ke server adapter (`1.1.1.2:53`), terus kebajak ISP. Solusinya Secure DNS di browser (`dns on` sekarang ngingetin + kasih instruksinya). ✓ Edge + Secure DNS `security.cloudflare-dns.com` → situs tembus (Faris, 2026-12-01). Belum dicek: Chrome/Firefox, dan policy Edge `BuiltInDnsClientEnabled=0` (biar Edge ikut resolver Windows).
- ✓ WinDivert 2.2.2 load dengan Memory Integrity ON: **iya** (blockcheck di mesin Faris, HVCI on, 2026-12-01; lihat di bawah).
- Nilai `DohFlags` selain 1 dan 2. Cara cek: toggle di Settings → baca registry.
- Deteksi DHCP vs static dari `NameServer` vs `DhcpNameServer` di `HKLM\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\{GUID}`.
  - ✓ **2026-12-01, kasus DHCP** (Wi-Fi laptop Faris): `NameServer` kosong, `DhcpNameServer = 192.168.0.1`. Kasus **static** belum dites.
- Restore adapter dengan campuran static/DHCP per family (plan: `-ResetServerAddresses` dulu, baru set family yang static). Belum dites di mesin asli.
- ✓ **2026-12-01:** `Get-DnsClientDohServerAddress` **nggak butuh admin**. Buktinya, Faris jalanin `dns on -WhatIf` dari PowerShell non-admin dan alurnya lewat tahap baca tabel DoH sampai nampilin plan 7 aksi. `dns status` tetap punya jalur "tabel doh nggak kebaca" buat jaga-jaga.
- ✓ **2026-12-01, checkpoint Fase 2 (Faris, admin, Wi-Fi DHCP, build 26300):** `dns on` jalan penuh:
  - DoH server baru (`Add-DnsClientDohServerAddress` + 3 parameter), `Set-DnsClientServerAddress`, dan `DohFlags=2` + `DohTemplate` per IPv4 kepasang.
  - Verifikasi strict (blok outbound 53) lolos, `dns status` nampilin "doh aktif · fallback udp mati".
  - `dns off` bersih: `DohInterfaceSettings` adapter hilang, `NameServer` kosong lagi, 1.1.1.2/1.0.0.2 dihapus dari tabel, rule firewall nggak nyisa, backup diarsipin.
  - Service CloudflareWARP + TurboVPN jalan (WARP nggak connect) dan nggak ganggu.
- Preset P1–P4 di ISP Faris tahun 2026: Telkomsel (hotspot) cuma P3b yang tembus (lihat checkpoint Fase 4 langkah B). Wi-Fi rumah nggak butuh bypass. ISP lain belum dicoba.
- Perilaku DPI Indonesia terhadap QUIC (UDP 443).
- ✓ **2026-12-01:** `winws.exe --dry-run` **butuh admin**: manifest `requestedExecutionLevel="requireAdministrator"`, dan Windows nolak start non-admin ("requires elevation"). Help di binary: `@<config_file> ... must be the only argument`, jadi `--dry-run` ditulis di dalam file argumen. `--dpi-desync-fake-tls=!` = fake bawaan (valid).
- ✕ **2026-12-01, `@file` gagal di mesin asli** (`failed to split ...`, lihat §7). zid pindah ke argumen langsung.
  - `--dry-run` versi lama sempat **lolos palsu** (exit code doang). Sekarang dinilai dari exit code **dan** output, plus handle proses di-cache biar `ExitCode` nggak `$null`.
  - ✓ Argumen langsung + `--dry-run` versi baru jalan di mesin asli (checkpoint Fase 4 langkah B, di bawah).
  - ✓ **2026-12-01, parser argv Cygwin:** `cygwin1.dll` di `zapret-winws\` sama persis dengan yang di `cygwin\bin\` (hash sama). `printf.exe` bundle (non-admin) nerima command line dari `Start-ZidWinwsProcess` utuh: path ber-spasi yang di-quote (quote-nya dilepas), `fake-tls=!`, `wf-raw-part=@path`, `autottl=+2`. Udah dikunci di `tests/Engine.Tests.ps1`. `binPath=` service di Fase 5 lewat parser yang sama.
- ✓ **2026-12-01, WinDivert 2.2.2 bisa load dengan Memory Integrity (HVCI) nyala:** blockcheck di mesin Faris (HVCI on) jalanin winws dan 56 strategi tembus.
- **2026-12-01, ada `winws.exe` yang bukan dari zid** (elevated, mulai 14:17:23, induknya udah nutup, nggak ada jejak di log zid). Kemungkinan dari `preset1_example.cmd` bundle, yang profilnya **tanpa hostlist**. Proses itu jalan barengan waktu `probe`. Sekarang `Invoke-ZidEnginePreflight` (kill winws nyasar, cek stack lain) jalan sebelum preset probe **dan** blockcheck.
- Tampilan output di conhost **Windows 10** (glyph `✓ ✕ → ·` + ANSI truecolor). Default Win10 sekarang Basic + ASCII (aman). Kalau dites jalan, naikin kayak Win11.
  - ✓ **2026-12-01, Windows Terminal (PS 5.1 ConsoleHost):** glyph Unicode + ANSI truecolor tampil, padahal `[Console]::OutputEncoding` = IBM437. Akibatnya: kalau output di-redirect ke file, glyph jadi `?`, jadi `Get-ZidUiMode` cuma pilih Unicode kalau output **nggak** di-redirect.
  - ✓ **2026-12-01, conhost Windows 11 build 26300** (font Consolas, IBM437): VT processing nyala (console mode 7), glyph tampil lewat font fallback, truecolor kebaca. Dicek pakai screenshot `PrintWindow`. Default conhost Win11 dinaikin ke TrueColor + Unicode. Host selain ConsoleHost (ISE dkk) tetap Basic.
- ✓ **2026-12-01:** `curl.exe` bawaan (System32, 8.22.0 Schannel) **support** `--doh-url`, dan `--resolve` kepake request DoH-nya (pin ke IP palsu → timeout resolve). Dari jaringan Faris, `cloudflare-security` (1.1.1.2, 1.0.0.2) dan `adguard` (94.140.14.14, 94.140.15.15) tembus. Provider bawaan belum di-probe karena template-nya harus dibaca dari tabel DoH Windows.

Kalau nemu jawaban salah satu poin ini, update section ini + catat tanggal & ISP-nya.

---

## 14. Disclaimer (masuk README)

Tool ini cuma ngebalikin akses yang diblok di level jaringan. Riset nggak nemu aturan yang mempidanakan pemakaian DoH / alat bypass DPI itu sendiri, tapi **tanggung jawab atas konten yang diakses tetap di user** (judi online, pornografi, dll tetap ilegal menurut UU ITE). Karena filter TrustPositif ikut ke-bypass, situs phishing/scam juga ikut kebuka. Makanya default DoH-nya pakai resolver yang ada filter malware.
