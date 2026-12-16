# NTSCRT-Hub

Menjalankan aplikasi GUI **[NTSCRT](https://github.com/finnmckenty/NTSCRT)** di **GitHub-hosted runner** (bukan self-hosted) pada **Windows** dan **macOS**, dengan remote desktop simpel memakai **[RustDesk](https://rustdesk.com/download)** — **tanpa Tailscale dan tanpa VPN** (bisa dibuka lewat [RustDesk Web Client](https://rustdesk.com/web) di browser atau aplikasi RustDesk; server publik RustDesk meminta login gratis Google/GitHub di sisi pengontrol).

Workflow ini langsung mengunduh **rilis resmi prebuilt** dari `finnmckenty/NTSCRT` serta rilis resmi `rustdesk/rustdesk` dengan verifikasi checksum SHA-256 dari GitHub Releases API, sehingga sesi cepat siap dipakai.

> **Peringatan Ketentuan Layanan (ToS) GitHub — RISIKO SUSPENSI / BAN:** Berdasarkan **[GitHub Terms for Additional Products and Features](https://docs.github.com/en/site-policy/github-terms/github-terms-for-additional-products-and-features)** (efektif **27 Agustus 2026**), GitHub **melarang secara eksplisit** penggunaan GitHub Actions (baik *GitHub-hosted* maupun *self-hosted*) untuk **remote desktop** (*"Use as a remote desktop or to provision remote desktop services headless or otherwise"*), serta melarang *GitHub-hosted runners* dipakai untuk aktivitas yang tidak terkait produksi, pengujian, deployment, atau publikasi proyek perangkat lunak di repository terkait. Pemakaian berlebih di repo publik atau penyalahgunaan Actions dapat berujung pada penghentian *job*, pembatasan akses Actions, penonaktifan repository, hingga **suspensi atau penghapusan akun GitHub**.
>
> - **Jangan membuat akun gratis tambahan** untuk membagi risiko atau menghindari pembatasan — **[GitHub Terms of Service](https://docs.github.com/en/site-policy/github-terms/github-terms-for-service)** hanya mengizinkan satu akun gratis per orang.
> - **Alternatif aman:** Jalankan rilis resmi [NTSCRT](https://github.com/finnmckenty/NTSCRT) langsung di PC/Mac lokal, atau gunakan VM cloud sungguhan yang memang mengizinkan akses remote desktop.
> - **Jika akun telanjur dibatasi/disuspend:** Gunakan jalur resmi **[GitHub Appeal and Reinstatement](https://docs.github.com/en/site-policy/acceptable-use-policies/github-appeal-and-reinstatement)** (maksimal 6 bulan sejak keputusan penindakan).

> **Peringatan repo publik:** Repository ini bersifat **publik**, sehingga RustDesk ID yang tampil di **Summary** bisa dilihat siapa saja. Keamanan sesi bergantung penuh pada secret **`RUSTDESK_PASSWORD`** — gunakan password acak yang kuat (min. 12 karakter, jangan pakai ulang password pribadi), biarkan `upload_exports` tetap `false` untuk media pribadi, dan matikan sesi begitu selesai.

---

## Struktur Repository

```text
.
├── .github/workflows/
│   ├── windows-gui.yml             # Windows runner + NTSCRT (DX12 WARP) + RustDesk
│   └── macos-gui.yml               # macOS runner + NTSCRT + RustDesk
├── scripts/
│   ├── windows/
│   │   ├── install-ntscrt.ps1      # Unduh rilis resmi Windows x64, cek SHA-256, atur DX12 WARP & shortcut
│   │   ├── setup-rustdesk.ps1      # Pasang RustDesk MSI, atur password dari secret, ambil ID
│   │   └── prepare-desktop.ps1     # Minimize terminal runner & auto-launch NTSCRT
│   └── macos/
│       ├── install-ntscrt.sh       # Unduh rilis resmi DMG, cek SHA-256, pasang ke /Applications
│       └── setup-rustdesk.sh       # Pasang RustDesk (arm64/x86_64), atur izin TCC, password & ID
├── .gitignore
└── README.md
```

---

## Cara Setup (Cuma 1 Secret!)

1. Buka **Settings → Secrets and variables → Actions → New repository secret**.
2. Tambahkan **1 secret saja**:
   - Name: `RUSTDESK_PASSWORD`
   - Value: password pilihan Anda (**minimal 12 karakter**, unik dan acak).
3. Untuk mengontrol runner dari perangkat Anda, pakai **[RustDesk Web Client](https://rustdesk.com/web)** langsung dari browser (tanpa install aplikasi), atau pasang aplikasi **[RustDesk](https://rustdesk.com/download)** di PC, Mac, atau HP Anda. *(Catatan: server publik RustDesk sekarang mewajibkan login gratis di sisi pengontrol memakai akun Google/GitHub.)*

---

## Cara Menjalankan

### Windows GUI (`windows-gui.yml`)

1. Buka tab **Actions → Windows GUI (NTSCRT via RustDesk) → Run workflow**.
2. Sesuaikan input bila perlu:
   - `duration_minutes`: durasi maksimal sesi (`5`–`330` menit, default `60`).
   - `runner`: `windows-latest`, `windows-2025`, atau `windows-2022`.
   - `ntscrt_version`: `latest` atau tag rilis tertentu (mis. `v0.30.4`).
   - `media_url`: opsional, URL `http(s)` gambar/video untuk langsung diunduh ke `C:\NTSCRT\Media`.
   - `upload_exports`: default `false`. Jika dicentang, isi `C:\NTSCRT\Exports` diunggah sebagai Artifact saat job selesai (disimpan 1 hari — **ingat, repo ini publik**).
3. Tunggu sampai step **Publish connection summary** selesai, lalu buka halaman **Summary** workflow untuk melihat **RustDesk ID**.
4. Buka RustDesk di perangkat Anda → masukkan **RustDesk ID** → klik **Connect** → masukkan `RUSTDESK_PASSWORD`.
5. Terminal runner (`C:\ProgramData\GitHub\Host...`) otomatis di-minimize (**jangan ditutup!**), dan **NTSCRT** otomatis terbuka. Shortcut Desktop (**NTSCRT**, **NTSCRT CLI**, **NTSCRT Exports**, **Stop Runner Session**) juga tetap tersedia.

### macOS GUI (`macos-gui.yml`)

1. Buka tab **Actions → macOS GUI (NTSCRT via RustDesk) → Run workflow**.
2. Sesuaikan input (`duration_minutes`, `runner`: disarankan **`macos-15`** Apple Silicon; `macos-latest` kini mengarah ke macOS 26 Tahoe sedangkan `macos-15-intel` hanya untuk uji Intel & dijadwalkan pensiun Agustus 2027, `ntscrt_version`, `media_url`, `upload_exports`).
3. Setelah step **Publish connection summary** selesai, salin **RustDesk ID** dari halaman **Summary** (sekaligus cek status display).
4. Buka RustDesk di perangkat Anda → masukkan **RustDesk ID** → klik **Connect** → masukkan `RUSTDESK_PASSWORD`.
5. **NTSCRT** sudah otomatis dibuka; di Desktop juga tersedia **Open NTSCRT.command**, **Stop Session.command**, serta folder `NTSCRT-Media` dan `NTSCRT-Exports`.

---

## Catatan Penting & Keterbatasan

- **Performa Windows (tanpa GPU fisik):** Runner `windows-*` GitHub-hosted tidak memiliki GPU fisik sehingga NTSCRT memakai **Microsoft WARP (DirectX 12 software rendering)**. UI dan hasil shader akurat, tetapi shader berat seperti `crt-royale` dan playback video real-time lebih lambat dibanding GPU asli.
- **Izin macOS & display:** `setup-rustdesk.sh` otomatis memasukkan izin TCC (`kTCCServiceScreenCapture`, `kTCCServiceAccessibility`, `kTCCServicePostEvent`, `kTCCServiceListenEvent`, `kTCCServiceLocalNetwork`) untuk bundle ID huruf kecil hasil `codesign` maupun binary path selama SIP nonaktif pada image runner. Jika suatu host VM tidak punya display aktif atau kebijakan image berubah di masa depan, layar bisa hitam — cek status display di **Summary** lalu batalkan/jalankan ulang jika perlu.
- **Batas waktu & biaya runner:** Batas keras job GitHub-hosted adalah 6 jam (`timeout-minutes: 350`, durasi sesi `5`–`330` menit). Jika repo dijadikan **private** atau di-fork ke repo private, menit runner **macOS dihitung 10× lebih cepat**.
- **Menghentikan sesi:** Gunakan shortcut **Stop Runner Session** / **Stop Session.command** di Desktop (agar cleanup & upload Artifact opsional sempat berjalan), atau klik **Cancel workflow** di tab Actions. Semua file pada VM otomatis terhapus saat job berakhir.
- **Keamanan:** Workflow tidak pernah mencetak `RUSTDESK_PASSWORD` ke log, meneruskan seluruh input/secret lewat environment variable, memverifikasi SHA-256 setiap unduhan dari GitHub Releases, dan mematikan layanan RustDesk saat cleanup.
