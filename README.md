# NTSCRT-Hub

Menjalankan aplikasi GUI **[NTSCRT](https://github.com/finnmckenty/NTSCRT)** di **GitHub-hosted runner** (bukan self-hosted) pada **Windows** dan **macOS**, dengan akses remote desktop privat melalui **Tailscale**.

Workflow ini langsung mengunduh **rilis resmi prebuilt** dari `finnmckenty/NTSCRT` (`NTSCRT-*-windows-x64.zip` dan `NTSCRT-*.dmg`) serta memverifikasi checksum SHA-256 yang disediakan GitHub Releases API, sehingga sesi bisa siap dipakai dalam hitungan puluhan detik tanpa menunggu proses kompilasi Rust/Swift.

> **Peringatan repo publik & kebijakan penggunaan:** Repository ini bersifat **publik**, sehingga log dan artifact dapat dilihat siapa saja. Selalu simpan kredensial di **GitHub Secrets**, biarkan `upload_exports` tetap `false` untuk media pribadi, gunakan sesi secukupnya sesuai *GitHub Actions Acceptable Use Policy*, dan ingat bahwa semua file di VM runner akan terhapus permanen begitu job selesai.

---

## Struktur Repository

```text
.
├── .github/workflows/
│   ├── windows-gui.yml             # Windows runner (Tailscale + RDP + NTSCRT DX12 WARP)
│   └── macos-gui.yml               # macOS runner (Tailscale + Screen Sharing/VNC + NTSCRT)
├── scripts/
│   ├── windows/
│   │   ├── install-ntscrt.ps1      # Unduh rilis resmi Windows x64, cek SHA-256, atur DX12 WARP & shortcut
│   │   └── setup-rdp.ps1           # Akun RDP lokal (NLA aktif) + firewall khusus Tailscale (100.64.0.0/10)
│   └── macos/
│       ├── install-ntscrt.sh       # Unduh rilis resmi DMG, cek SHA-256, pasang ke /Applications
│       └── setup-vnc.sh            # Atur password, Screen Sharing/VNC, TCC, dan diagnostik display
├── tailnet-policy.example.hujson   # Contoh ACL Tailscale agar hanya Anda yang bisa mengakses tag:ci
└── README.md
```

---

## Persiapan (Sekali Saja)

### 1. Atur Tailscale (OAuth atau Auth Key)

1. Pasang [Tailscale](https://tailscale.com/download) di perangkat yang akan dipakai untuk remote dan masuk ke tailnet Anda.
2. *(Disarankan)* Salin aturan dari [`tailnet-policy.example.hujson`](tailnet-policy.example.hujson) ke **Tailscale Admin Console → Access Controls** (ganti `you@example.com` dengan akun Tailscale Anda). Aturan ini membatasi runner ber-tag `tag:ci` agar hanya bisa menerima koneksi TCP `3389` (RDP) dan `5900` (VNC) dari perangkat Anda.
3. Pilih **salah satu** metode autentikasi Tailscale:
   - **OAuth Client (direkomendasikan, tidak kedaluwarsa):** buat di **Settings → OAuth clients** dengan scope write **`auth_keys`** dan tag **`tag:ci`**.
   - **Auth Key (lebih cepat dicoba):** buat key **reusable**, **ephemeral**, dan ber-tag **`tag:ci`** di **Settings → Keys**. (Aktifkan *pre-approved* jika tailnet memakai *Device Approval*.)

### 2. Tambahkan GitHub Secrets

Buka **Settings → Secrets and variables → Actions → New repository secret**:

| Secret | Wajib untuk | Keterangan |
| :--- | :--- | :--- |
| `TS_OAUTH_CLIENT_ID` | Windows & macOS *(opsi OAuth)* | Client ID OAuth Tailscale. |
| `TS_OAUTH_SECRET` | Windows & macOS *(opsi OAuth)* | Client Secret OAuth Tailscale. |
| `TS_AUTHKEY` | Windows & macOS *(opsi Auth Key)* | Alternatif jika tidak memakai OAuth client. |
| `RDP_PASSWORD` | Windows | Password akun RDP lokal. Minimal **12 karakter** dan memenuhi aturan kompleksitas Windows Server (huruf besar, kecil, angka, simbol). |
| `VNC_PASSWORD` | macOS | Password akun macOS / Screen Sharing. Minimal **8 karakter**. Autentikasi VNC lama hanya membaca 8 karakter pertama; Apple Screen Sharing, TigerVNC 1.14+, dan bVNC (Apple DH) memakai password penuh. |

---

## Cara Menjalankan

### Windows GUI (Tailscale + RDP)

1. Buka tab **Actions → Windows GUI (NTSCRT via Tailscale RDP) → Run workflow**.
2. Sesuaikan input bila perlu:
   - `duration_minutes`: durasi maksimal sesi (`5`–`330` menit, default `60`).
   - `runner`: `windows-latest`, `windows-2025`, atau `windows-2022`.
   - `ntscrt_version`: `latest` atau tag rilis tertentu (mis. `v0.30.4`).
   - `rdp_username`: nama akun RDP lokal (default `ntscrt`).
   - `grant_admin`: default `false` (akun standar non-admin dengan akses penuh ke `C:\NTSCRT`).
   - `media_url`: opsional, URL `http(s)` gambar/video untuk langsung diunduh ke `C:\NTSCRT\Media`.
   - `upload_exports`: default `false`. Jika dicentang, isi `C:\NTSCRT\Exports` diunggah sebagai Artifact saat job selesai (disimpan 1 hari — **ingat, repo ini publik**).
   - `ts_tags`: tag untuk autentikasi OAuth Tailscale (default `tag:ci`).
3. Setelah step **Publish connection summary** selesai, buka halaman **Summary** workflow untuk melihat **Tailscale IPv4** (atau MagicDNS).
4. Pastikan Tailscale aktif di perangkat Anda, lalu sambungkan **Remote Desktop / Windows App** ke IP tersebut menggunakan username `.\ntscrt` (atau sesuai `rdp_username`) dan password dari secret `RDP_PASSWORD`.
5. Di Desktop tersedia shortcut:
   - **NTSCRT** — menjalankan `ntscrt.exe` dengan `NTSCRT_BACKEND=dx12`, `WGPU_BACKEND=dx12`, dan `graphics.txt` = `dx12`.
   - **NTSCRT CLI** — terminal siap pakai untuk `ntscrt-cli.exe`.
   - **NTSCRT Exports** — folder `C:\NTSCRT\Exports`.
   - **Stop Runner Session** — menghentikan sesi secara bersih tanpa menunggu timeout.

### macOS GUI (Tailscale + Screen Sharing / VNC)

1. Buka tab **Actions → macOS GUI (NTSCRT via Tailscale VNC) → Run workflow**.
2. Sesuaikan input (`duration_minutes`, `runner`: `macos-15` / `macos-latest` / `macos-15-intel`, `ntscrt_version`, `media_url`, `upload_exports`, `ts_tags`).
3. Setelah step **Publish connection summary** selesai, buka **Summary** workflow untuk melihat alamat `vnc://<tailscale-ip>:5900`, username (`runner`), dan status display.
4. Sambungkan dengan klien VNC yang kompatibel dengan protokol RFB 003.889 Apple:
   - **macOS:** aplikasi bawaan **Screen Sharing** (`open vnc://<tailscale-ip>:5900`)
   - **Windows / Linux:** **TigerVNC 1.14+**
   - **Android / iOS:** **bVNC** (pilih mode VNC/Apple)
   - *(Catatan: RealVNC Viewer tidak mendukung protokol Apple RFB 003.889.)*
5. Di Desktop tersedia:
   - **Open NTSCRT.command** — membuka `/Applications/NTSCRT.app`.
   - **Stop Session.command** — menghentikan sesi secara bersih.
   - Folder `NTSCRT-Media` dan `NTSCRT-Exports`.

---

## Catatan Penting & Keterbatasan

- **Performa Windows (tanpa GPU fisik):** Runner `windows-*` GitHub-hosted tidak memiliki GPU fisik sehingga NTSCRT memakai **Microsoft WARP (DirectX 12 software rendering)**. UI dan hasil shader akurat, tetapi shader berat seperti `crt-royale` dan playback video real-time akan lebih lambat dibanding GPU asli.
- **Perilaku macOS Screen Sharing di VM:** Skrip `setup-vnc.sh` mengaktifkan `com.apple.screensharing` langsung via `launchd` (tanpa mengaktifkan `ARDAgent` yang memaksa *view-only* di macOS 10.14+) serta menambahkan izin TCC (`kTCCServiceScreenCapture` dan `kTCCServicePostEvent`) saat SIP nonaktif. Namun, pada sebagian host VM macOS tanpa display aktif atau jika kebijakan image runner berubah di masa depan, VNC bisa menampilkan layar hitam atau hanya *view-only*; cek status display di **Summary** dan batalkan/jalankan ulang jika perlu.
- **Batas waktu & biaya runner:** Batas keras job GitHub-hosted adalah 6 jam (`timeout-minutes: 350`, durasi sesi dibatasi `5`–`330` menit). Jika repository ini diubah menjadi **private** (atau di-fork ke repo private), menit runner **macOS dihitung 10× lebih cepat** dari kuota bulanan GitHub Actions.
- **Menghentikan sesi:** Gunakan shortcut **Stop Runner Session** / **Stop Session.command** di Desktop (agar cleanup & upload Artifact opsional sempat berjalan), atau klik **Cancel workflow** di tab Actions.
- **Keamanan:** Workflow tidak pernah mencetak password maupun kunci Tailscale ke log, memvalidasi semua input via environment variable (bukan interpolasi shell), membatasi firewall RDP Windows khusus subnet Tailscale `100.64.0.0/10` dengan NLA aktif, dan memakai node Tailscale ephemeral yang otomatis logout saat job selesai.
