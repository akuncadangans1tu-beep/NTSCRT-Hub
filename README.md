# NTSCRT-Hub

Run the **[NTSCRT](https://github.com/finnmckenty/NTSCRT)** GUI application on **GitHub-hosted runners** (not self-hosted) across **Windows** and **macOS**, accessed through **[RustDesk](https://rustdesk.com/download)** — **no Tailscale and no VPN required** (connect via the [RustDesk Web Client](https://rustdesk.com/web) in your browser or the RustDesk app; RustDesk's public server requires a free Google/GitHub login on the controller side).

These workflows download the **official prebuilt releases** from `finnmckenty/NTSCRT` and `rustdesk/rustdesk` with SHA-256 checksum verification via the GitHub Releases API so sessions start quickly.

> **GitHub Terms of Service (ToS) Warning — RISK OF SUSPENSION / BAN:** Under the **[GitHub Terms for Additional Products and Features](https://docs.github.com/en/site-policy/github-terms/github-terms-for-additional-products-and-features)** (effective **August 27, 2026**), GitHub **explicitly prohibits** using GitHub Actions (both *GitHub-hosted* and *self-hosted* runners) for **remote desktop** (*"Use as a remote desktop or to provision remote desktop services headless or otherwise"*), and prohibits using *GitHub-hosted runners* for any activity unrelated to the production, testing, deployment, or publication of the software project associated with the repository. Excessive usage in public repositories or misuse of Actions can result in job termination, restricted Actions access, disabling of the repository, or **suspension/termination of your GitHub account**.
>
> - **Do not create extra free accounts** to spread risk or work around limits — the **[GitHub Terms of Service](https://docs.github.com/en/site-policy/github-terms/github-terms-for-service)** allow only one free account per person.
> - **Safe alternatives:** Run the official [NTSCRT](https://github.com/finnmckenty/NTSCRT) release directly on your local PC/Mac, or use a dedicated cloud VM that permits remote desktop access.
> - **If your account has already been restricted or suspended:** Use the official **[GitHub Appeal and Reinstatement](https://docs.github.com/en/site-policy/acceptable-use-policies/github-appeal-and-reinstatement)** process (within 6 months of the enforcement decision).

> **Public repository notice:** This repository is **public**, so the RustDesk ID displayed in the workflow **Summary** is visible to anyone. Session security depends entirely on the **`RUSTDESK_PASSWORD`** secret — use a strong, random password (at least 12 characters, never reuse a personal password), leave `upload_exports` set to `false` for private media, and stop the session as soon as you are done.

---

## Repository Structure

```text
.
├── .github/workflows/
│   ├── windows-gui.yml             # Windows runner + NTSCRT (DX12 WARP) + RustDesk
│   └── macos-gui.yml               # macOS runner + NTSCRT + RustDesk
├── scripts/
│   ├── windows/
│   │   ├── install-ntscrt.ps1      # Download official Windows x64 release, verify SHA-256, configure DX12 WARP & shortcuts
│   │   ├── setup-rustdesk.ps1      # Install RustDesk MSI, set password from secret, retrieve ID
│   │   └── prepare-desktop.ps1     # Minimize runner console & auto-launch NTSCRT
│   └── macos/
│       ├── install-ntscrt.sh       # Download official DMG, verify SHA-256, install to /Applications
│       └── setup-rustdesk.sh       # Install RustDesk (arm64/x86_64), configure TCC permissions, password & ID
├── .gitignore
└── README.md
```

---

## Setup (Fork Your Own Copy + 1 Secret)

You cannot run workflows directly on someone else's repository, so if you still choose to experiment with this (after reading the **GitHub ToS Warning** above), set up your own copy:

1. **Fork this repository** by clicking **Fork** in the top-right corner → **Create fork**. *(A fork of a public repository is also public, so anyone can see the RustDesk ID printed in your workflow Summary. If you prefer a standalone private copy instead of a public fork, note that private repositories consume your account's Actions allowance—macOS minutes are billed at 10× the Linux rate—and GitHub still monitors private repositories for ToS violations.)*
2. **Enable Actions on your fork:** open the **Actions** tab in your forked repository and click **I understand my workflows, go ahead and enable them**. *(GitHub disables workflows on new forks by default.)*
3. **Add 1 secret in your fork:** go to **Settings → Secrets and variables → Actions → New repository secret** and add:
   - Name: `RUSTDESK_PASSWORD`
   - Value: your chosen password (**at least 12 characters**, unique and random).
4. **Connect from your device:** open the **[RustDesk Web Client](https://rustdesk.com/web)** directly in your browser (no installation needed), or install the **[RustDesk](https://rustdesk.com/download)** app on your PC, Mac, or phone. *(Note: RustDesk's public server requires signing in with a free Google or GitHub account on the controller side.)*

> **Tip:** Once finished, you can disable workflows in **Actions → select workflow → `⋯` → Disable workflow** or delete your fork.

---

## Usage

### Windows GUI (`windows-gui.yml`)

1. Open **Actions → Windows GUI (NTSCRT via RustDesk) → Run workflow**.
2. Adjust inputs as needed:
   - `duration_minutes`: maximum session length (`5`–`330` minutes, default `60`).
   - `runner`: `windows-latest`, `windows-2025`, or `windows-2022`.
   - `ntscrt_version`: `latest` or a specific release tag (e.g., `v0.30.4`).
   - `media_url`: optional **direct** `http(s)` image/video file URL (not a Google Drive/viewer HTML page) to download into `C:\NTSCRT\Media`. Download status is shown in the workflow **Summary** (if a link returns HTML or fails, a warning is shown without blocking the session).
   - `upload_exports`: default `false`. If enabled, the contents of `C:\NTSCRT\Exports` are uploaded as an Artifact when the job ends (retained for 1 day — **remember, this repository is public**).
3. Wait for the **Publish connection summary** step to finish, then open the workflow **Summary** page to get your **RustDesk ID**.
4. Open RustDesk on your device → enter the **RustDesk ID** → click **Connect** → enter `RUSTDESK_PASSWORD`.
5. The runner console (`C:\ProgramData\GitHub\Host...`) is minimized automatically (**do not close it!**), and **NTSCRT** launches automatically. Desktop shortcuts (**NTSCRT**, **NTSCRT CLI**, **NTSCRT Media**, **NTSCRT Exports**, **Stop Runner Session**) are also available.

### macOS GUI (`macos-gui.yml`)

1. Open **Actions → macOS GUI (NTSCRT via RustDesk) → Run workflow**.
2. Adjust inputs as needed (`duration_minutes`, `runner`: **`macos-15`** Apple Silicon is recommended — `macos-latest` now points to macOS 26 Tahoe, while `macos-15-intel` is only for Intel testing and is scheduled for retirement in August 2027; `ntscrt_version`, `media_url`, `upload_exports`).
3. After **Publish connection summary** finishes, copy the **RustDesk ID** from the workflow **Summary** page (and check the reported display status).
4. Open RustDesk on your device → enter the **RustDesk ID** → click **Connect** → enter `RUSTDESK_PASSWORD`.
5. **NTSCRT** launches automatically; **Open NTSCRT.command**, **Stop Session.command**, `NTSCRT-Media`, and `NTSCRT-Exports` are also available on the Desktop.

---

## Notes & Limitations

- **Windows performance (no physical GPU):** GitHub-hosted `windows-*` runners do not have physical GPUs, so NTSCRT uses **Microsoft WARP (DirectX 12 software rendering)**. The UI and shader output are accurate, though heavy shaders such as `crt-royale` and real-time video playback run slower than on a hardware GPU.
- **macOS permissions & display:** `setup-rustdesk.sh` automatically grants TCC permissions (`kTCCServiceScreenCapture`, `kTCCServiceAccessibility`, `kTCCServicePostEvent`, `kTCCServiceListenEvent`, `kTCCServiceLocalNetwork`) for both the lowercase `codesign` bundle ID and binary path while SIP is disabled on the runner image. If a VM host has no active display or runner image policies change in the future, the screen may appear black — check the display status in **Summary** and cancel/re-run if needed.
- **Time limits & runner minutes:** The hard limit for GitHub-hosted jobs is 6 hours (`timeout-minutes: 350`, session duration `5`–`330` minutes). If this repository is made **private** or forked to a private repository, **macOS** runner minutes are billed at **10×** the Linux rate.
- **Stopping a session:** Use the **Stop Runner Session** / **Stop Session.command** shortcut on the Desktop (so cleanup and optional Artifact upload can finish cleanly), or click **Cancel workflow** in the Actions tab. All files on the VM are automatically wiped when the job ends.
- **Security:** The workflows never print `RUSTDESK_PASSWORD` to logs, pass all inputs/secrets through environment variables, verify SHA-256 checksums for downloads from GitHub Releases, and stop the RustDesk service during cleanup.

---

## Development Notes

Parts of this repository—including the workflows, setup scripts, and documentation—were drafted with AI assistance. Requirements, design decisions, and revisions were directed by me, with behavior grounded in upstream documentation, issue reports, and workflow runs where available.

The entire setup is just two workflow files and five readable scripts, so everything is easy to inspect. If you spot a bug, edge case, or a cleaner approach, issues and pull requests are welcome.
