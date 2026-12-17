# NTSCRT-Hub / NTSCRT Web — Agent Onboarding & Handoff Guide

Read this file first before changing anything in this repository. It explains **what every directory is**, **what is deployed**, **how updates reach the live site**, **every technical invariant**, and **what still needs verification or future work**.

---

## 1. TL;DR — Do NOT Mix Up the Two Projects in This Repo

This repository (`akuncadangans1tu-beep/NTSCRT-Hub`) contains **two separate things**:

1. **Legacy root files (`.github/`, `scripts/`, `README.md`):**
   - Original `NTSCRT-Hub` setup that ran desktop `finnmckenty/NTSCRT` on GitHub-hosted Windows/macOS runners over RustDesk.
   - **Leave these untouched** unless the user specifically asks about them. (Also note the GitHub ToS warning in root `README.md` against remote-desktop use of GitHub Actions.)
2. **Active project (`web-ntscrt/` + `web-ntscrt.zip`):**
   - **NTSCRT Web**: a standalone **Rust/WASM + WebGPU** (with automatic **WebGL2 + CPU WASM** fallback) browser port of the **real `finnmckenty/NTSCRT` pipeline** — **no fake CSS/Canvas approximations**.
   - Built & deployed to GitHub Pages in a **separate repo**: **`akuncadangans1tu-beep/NTSCRT-Web`**.
   - `web-ntscrt.zip` at the repo root is a **force-added** (root `.gitignore` ignores `*.zip`), **root-relative** archive of `web-ntscrt/` used by the user to update `NTSCRT-Web`.

**Current branch / state at the time this guide was written:**
- Branch: `arena/e9ba05d7-ntscrt-hub`
- App code commit before adding this guide: **`a38c922018fc0ac2fbd4ae24b0a6db0b1ddfff78`** (`a38c922`)
- Current `web-ntscrt.zip`: `119,335` bytes, **22 clean files** (no `__pycache__/`, `Cargo.lock`, `upstream/`, `site/pkg/`, or `site/assets/`)
- Pinned `web-ntscrt.zip` URL (at `a38c922`):
  `https://raw.githubusercontent.com/akuncadangans1tu-beep/NTSCRT-Hub/a38c922018fc0ac2fbd4ae24b0a6db0b1ddfff78/web-ntscrt.zip`

---

## 2. Exact Repository Map

```text
NTSCRT-Hub/
├── AGENT_HANDOFF.md                       # This guide (NOT included inside web-ntscrt.zip)
├── README.md                              # Legacy desktop/RustDesk runner docs
├── .gitignore                             # Ignores *.zip (web-ntscrt.zip is force-added with git add -f)
├── .github/workflows/                     # Legacy windows-gui.yml / macos-gui.yml
├── scripts/                               # Legacy windows/ & macos/ scripts
├── web-ntscrt.zip                         # Force-added root-relative archive of web-ntscrt/ (22 files)
└── web-ntscrt/                            # ACTIVE PROJECT (deploys to akuncadangans1tu-beep/NTSCRT-Web)
    ├── .gitignore                         # Ignores upstream/, wasm-crate/{target,Cargo.lock}, site/{pkg,assets/}, __pycache__/
    ├── .github/workflows/
    │   └── build-and-deploy.yml           # CI: prepare upstream -> bundle presets -> pack shaders -> cargo wasm -> wasm-bindgen -> Pages
    ├── README.md                          # NTSCRT Web architecture, Stage 2 scope, patches, licenses
    ├── scripts/
    │   ├── prepare-upstream.py            # Clones pinned NTSCRT + librashader-v0.12.1 and applies 4 targeted patches
    │   ├── bundle-presets.py              # Copies 51 official presets/*.json, writes index.json (Screen Loop uses_howl: true), copies licenses
    │   └── pack-shaders.sh                # Builds librashader-cli and packs 7 CRT .slangp presets -> .wgsl.slangpkg
    ├── wasm-crate/
    │   ├── Cargo.toml                     # wgpu="30" (wgsl, webgpu, webgl), ntsc-rs default-features=false, opt-level=3, lto=true, codegen-units=1
    │   └── src/
    │       ├── lib.rs          (95 lines) # wasm-bindgen exports; declares mod cpu_compute; passes canvas_id into WebEngine::init
    │       ├── meta.rs        (319 lines) # UI metadata serialization for pipeline stages & shader params
    │       ├── blit.wgsl       (66 lines) # Fullscreen triangle aspect-fit blit, compare split, optional srgb_to_linear
    │       ├── engine.rs     (1691 lines) # Dual-backend WebEngine, TexSlot pool, caches, CRT shader load/validation, render & export_rgba
    │       └── cpu_compute.rs(2082 lines) # 1:1 Rust/WASM CPU ports of downscale.wgsl, vcr.wgsl, glitch.wgsl + CpuScratch reuse
    └── site/
        ├── index.html         (259 lines) # UI shell, video transport bar, Export Video modal, Info dialog (default tab: CRT)
        ├── styles.css        (1575 lines) # Dark broadcast-monitor theme + responsive mobile layout (<=900px, <=480px)
        ├── app.js            (2209 lines) # Frontend controller, preset browser, shader fallback, video playback/trim/export, DOM caches
        ├── video.js           (650 lines) # HTML5 <video> decode, frame grabber, seek, WebCodecs export (Opus/AAC), MediaRecorder fallback
        ├── param-ui.js        (195 lines) # Parameter control widgets (sliders, toggles, selects, shader sections)
        ├── sample.js          (137 lines) # Built-in SMPTE / convergence test patterns
        └── vendor/                        # Zero-dep pure-ESM MIT muxers (NO CDN / NO npm / NO COOP/COEP headers needed)
            ├── webm-muxer.mjs (64,944 B)  # webm-muxer 5.1.4 (V_VP9 / V_VP8 + A_OPUS)
            ├── webm-muxer.LICENSE
            ├── mp4-muxer.mjs  (69,011 B)  # mp4-muxer 5.2.2 (avc + aac, fastStart: "in-memory", firstTimestampBehavior: "offset")
            └── mp4-muxer.LICENSE
```

Note: `web-ntscrt/site/vendor/` is **intentionally committed** and **not** in `.gitignore`. `build-and-deploy.yml` uploads `path: site`, so `video.js` and `vendor/` deploy directly to GitHub Pages.

---

## 3. Core Architecture & Pinned Upstreams

### Real Pipeline (Identical Stage Order)
```text
Source (PNG / JPG / WebP  OR  MP4 / WebM / MOV Video)
  -> Crop                       (unmodified port/engine/src/crop.rs)
  -> Digital Video / Codec      (unmodified port/codec — real DCT + Video 1 + camera/sensor)
  -> NTSC                       (unmodified Vendor/ntsc-rs via YiqView + DeinterlaceMode::Bob)
  -> Downscale                  (downscale.wgsl on WebGPU; 1:1 CPU WASM port on WebGL2 fallback)
  -> VCR Tape / Deck            (vcr.{rs,wgsl} on WebGPU; 1:1 CPU WASM port on WebGL2 fallback)
  -> Glitch / TV Receiver       (glitch/stage.{rs,wgsl} on WebGPU; 1:1 CPU WASM port on WebGL2 fallback)
  -> CRT Shaders                (librashader-runtime-wgpu v0.12.1 — WebGPU or WebGL2)
  -> <canvas> / PNG Export / Offline WebCodecs Video Export
```

### Pinned Upstreams (`web-ntscrt/scripts/prepare-upstream.py`)
- **`finnmckenty/NTSCRT`**: commit `252d2c93c8fd9b032219638834dd107e0fa4283b` (MIT), including `Vendor/ntsc-rs` (`0.1.2`, built with `default-features = false` to drop `rayon`).
- **`SnowflakePowered/librashader`**: tag `librashader-v0.12.1` (`wgpu 30.0.2`).
- **4 minimal patches applied in CI by `prepare-upstream.py`:**
  1. `glitch/stage.rs`: `bind_group_layouts: &[&layout]` -> `&[Some(&layout)]` (`wgpu 30`).
  2. `glitch/stage.rs`: `#[cfg(not(target_arch = "wasm32"))]` around `std::thread::spawn` in `start_rerun` (+ explicit `result` type) so glitch runs synchronously in browser.
  3. `glitch/vcr.rs`: unwrap `get_mapped_range_mut()` (`Result` in `wgpu 30`).
  4. `librashader-runtime-wgpu/src/samplers.rs`: guard `border_color` behind `Features::ADDRESS_MODE_CLAMP_TO_BORDER` so `glow` / `hyllian` / `royale` samplers do not panic on WebGL2.

### Dual Graphics Backend (`engine.rs`)
1. **Primary (`WebGpu`):** Uses `navigator.gpu` hardware adapter; if unavailable, retries automatically with `force_fallback_adapter: true` (software WebGPU).
2. **Automatic Fallback (`WebGl2Compat`):** Zero browser flags needed. Works on older laptops such as **Intel HD Graphics 3000** and mobile browsers without WebGPU.
   - Runs exact 1:1 Rust/WASM CPU ports of `downscale.wgsl`, `vcr.wgsl`, and `glitch.wgsl` (`cpu_compute.rs`).
   - Runs CRT shaders through `wgpu`'s `webgl` (`Backends::GL` / WebGL2) backend with `force_no_mipmaps: true`.
   - Memory cap in CPU mode: `VCR_CPU_LIMIT_BYTES = 192 << 20` (192 MB).
   - Error handling: `on_uncaptured_error` keeps the **first** root-cause error (does not overwrite it with cascading `RenderPipeline is invalid` messages), and `load_shader_pack` validates via `clear_gpu_error()`/`take_gpu_error()` and clears `self.chain = None` on error.

### Packed CRT Shaders & Fallback Order
`pack-shaders.sh` packs 7 shaders:
- `aperture` (`crt/crt-aperture.slangp`)
- `easymode` (`crt/crt-easymode.slangp`)
- `glow_gauss` (`crt/crtglow_gauss.slangp`)
- `glow_lanczos` (`crt/crtglow_lanczos.slangp`)
- `hyllian` (`crt/crt-hyllian.slangp`)
- `royale` (`crt/crt-royale.slangp`)
- `sim` (`crt/crtsim.slangp`) — **broken upstream** (`librashader-reflect` `UnknownSemantics("PassFeedback0_")`).

Auto-selection & WebGL2 fallback order in `site/app.js`:
`["easymode", "aperture", "hyllian", "glow_gauss", "glow_lanczos", "royale"]` (`sim` intentionally excluded).

Debug query params in `site/app.js`:
- `?nocrt=1` — Safe Mode: disables CRT shaders on boot while keeping Crop/Digital/NTSC/Downscale/VCR/Glitch active.
- `?shader=<id>` — force a specific CRT shader on boot.

### Presets
- `bundle-presets.py` copies all **51 official `presets/*.json`** from upstream into `site/assets/presets/` and flags `Screen Loop/` (or `howl.enabled`) entries with `uses_howl: true`.

---

## 4. Feature Summary & Recent History (`arena/e9ba05d7-ntscrt-hub`)

| Commit | Summary |
|---|---|
| `788839d` | Preserve first WebGL2 validation error in `on_uncaptured_error`, validate CRT shader packs on load, improve multi-shader fallback diagnostics. (Confirmed working flag-free on Intel HD Graphics 3000.) |
| `ab5ff97` | **Stage 2 Video Support:** MP4/WebM/MOV import & drag-and-drop, transport bar (Play/Pause, `-1`/`+1` step, scrub, In/Out trim, FPS `15/24/29.97/30/60`, Loop, Mute, shortcuts `Space`/`←`/`→`/`I`/`O`), coalesced `requestVideoFrameCallback`/rAF live preview (960px cap in `webgl2-compat`, 1280px on WebGPU), `Frame PNG` kept, offline constant-FPS WebCodecs export via vendored `webm-muxer.mjs` & `mp4-muxer.mjs` with Opus/AAC audio muxing + progress/ETA/Cancel, and `MediaRecorder` fallback (`renderNow({ allowDuringExport: true })`). |
| `aaf11bf` | **Zero-compromise performance pass (exact math preserved):** `Cargo.toml` `opt-level = 3`, `CpuScratch` reusable VCR/composite/noise buffers & filter bank caches, row-major `downscale_area`/`downscale_separable_pass`, `cu_sincos` & 8-entry link LUT, per-line composite cache (`comp_buf`) & noise row cache (`row_ni`/`row_nq`), `TexSlot` GPU texture pooling, persistent `blit_ubuf`/`export_read_buf`/`yiq_scratch`, lazy Compare upload, skipped redundant CPU clones when `want_cpu_out == false`, DOM update caching in `app.js`, throttled 25 ms `setTimeout(0)` yield in `video.js`. |
| `9a6111a` | Fixed two Rust compile errors from `aaf11bf`: `bank_cache` key `u64` -> `u32` (`plan.deck.gap()` returns `f32`) and explicit `impl Default for TexSlot` (`wgpu::TextureUsages` has no `Default`). |
| `682afa1` | Fixed `mp4-muxer` throwing `TypeError: Invalid video frame rate: 29.97. Must be a positive integer.` — omit `video.frameRate` for non-integer FPS (lets `mp4-muxer` use `timescale = 57600`) and compute cumulative-drift-free per-frame `tsUs`/`durUs`. |
| `a38c922` | Mobile responsive layout fix (`styles.css` + `index.html`): proper stacked topbar, vertical scroll + 4:3 bounded `.canvas-stage` (`min-height: 190px; max-height: 46dvh`), horizontal swipeable `.pipeline-strip` and sticky `.stage-tabs`, neat telemetry row, bordered modal/transport `<select>`s, safe-area padding, and fixed HTML default active tab from `Crop` -> `CRT` (`data-tab="shader"`). |

Note: Video animation already works across real upstream stages because `glitch/stage.rs` advances simulation from `frame.time` (`cfg.glitch.time`) and `cfg.frame` increments per video frame.

---

## 5. How to Package & Deploy Updates to `NTSCRT-Web`

Because **Arena sandbox has no `rustc`/`cargo`/`wasm-pack`** and blocks `crates.io` / `raw.githubusercontent.com`, Rust compilation happens in **`akuncadangans1tu-beep/NTSCRT-Web` GitHub Actions**.

### After making edits inside `web-ntscrt/`
1. Run JS syntax checks (and Node ESM smoke tests if touching `video.js` or `vendor/`):
   ```bash
   node --check web-ntscrt/site/app.js
   node --check web-ntscrt/site/video.js
   node --check web-ntscrt/site/param-ui.js
   node --check web-ntscrt/site/sample.js
   ```
2. If you edited Rust files (`wasm-crate/src/*.rs`), carefully verify delimiter balance, struct fields, types, and borrows manually before pushing (since you cannot run `cargo check` in the sandbox).
3. Rebuild `web-ntscrt.zip` **root-relative to `web-ntscrt/`** (no `web-ntscrt/` prefix inside the zip, no `__pycache__`, `Cargo.lock`, `upstream/`, `site/pkg/`, or `site/assets/`):
   ```bash
   python3 - <<'PY'
   import os, zipfile
   root = "web-ntscrt"
   out_zip = "web-ntscrt.zip"
   exclude_dirs = {"__pycache__", "upstream", "target", ".git", "node_modules"}
   exclude_files = {".DS_Store", "Cargo.lock"}
   files = []
   for dirpath, dirnames, filenames in os.walk(root):
       dirnames[:] = sorted(d for d in dirnames if d not in exclude_dirs)
       for fn in sorted(filenames):
           if fn in exclude_files or fn.endswith(".pyc"):
               continue
           full = os.path.join(dirpath, fn)
           rel = os.path.relpath(full, root)
           if rel.startswith("site/pkg/") or rel.startswith("site/assets/"):
               continue
           files.append((full, rel))
   with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
       for full, rel in files:
           zf.write(full, arcname=rel)
   print(f"Wrote {out_zip}: {os.path.getsize(out_zip)} bytes, {len(files)} files")
   PY
   ```
4. Force-add the zip, commit, and push **to the active session branch only**:
   ```bash
   git add <changed files under web-ntscrt/>
   git add -f web-ntscrt.zip
   git commit -m "..."
   git push origin <current-branch>
   ```
5. Give the user the **full-commit-SHA-pinned** update command for their `NTSCRT-Web` Codespace/terminal (do **not** use a branch URL, because GitHub raw CDN caches it):
   ```bash
   curl -fsSL "https://raw.githubusercontent.com/akuncadangans1tu-beep/NTSCRT-Hub/<FULL_SHA>/web-ntscrt.zip" -o /tmp/web-ntscrt.zip && unzip -o /tmp/web-ntscrt.zip -d . && rm /tmp/web-ntscrt.zip && git add -A && git commit -m "..." && git push
   ```

---

## 6. Hard Constraints & Known Pitfalls

- **Never fake or approximate `NTSCRT` math** with CSS filters or Canvas 2D tricks; user explicitly demands real upstream `finnmckenty/NTSCRT` math and zero "AI slop / vibecoded" shortcuts.
- **No browser flags required:** Everything must stay flag-free on older laptops (Intel HD Graphics 3000) and mobile via automatic `WebGl2Compat`.
- **Keep `site/vendor/` self-contained:** Zero CDN imports, zero npm build step, zero COOP/COEP headers (GitHub Pages cannot send COOP/COEP).
- **`mp4-muxer` `frameRate` rule:** `options.video.frameRate` MUST be a positive integer or omitted (`undefined` -> `timescale = 57600`). Already fixed in `682afa1`.
- **Never use `MediaRecorder` as primary export:** `captureStream` + `MediaRecorder` produces wall-clock frame timestamps (turns slow CPU renders into ~3 fps). Always keep WebCodecs `VideoEncoder` + `webm-muxer`/`mp4-muxer` as primary; `MediaRecorder` is fallback-only.
- **Rust `wgpu 30` gotchas:**
  - `wgpu::TextureUsages` does **not** implement `Default` (use `wgpu::TextureUsages::empty()`).
  - `plan.deck.gap(i)` returns **`f32`** (so `.to_bits()` is `u32`, not `u64`).
  - `get_mapped_range_mut()` returns `Result`.
  - `bind_group_layouts` takes `&[Option<&_>]`.
- **Avoid parallel `edit_file` calls on the same file.**
- **Sandbox limits:** No `rustc`/`cargo`/`wasm-pack`; `crates.io`, `static.rust-lang.org`, and `raw.githubusercontent.com` are blocked. `git` and `gh` work with GitHub.

---

## 7. Current Verification Status & Open Backlog

### Confirmed Working by User
- Stage 1 (`788839d`) confirmed working flag-free on user's Intel HD Graphics 3000 laptop.
- Optimization + Rust compile fix (`9a6111a`) confirmed compiling and running cleanly (`"Hasilnya aman"`).
- Mobile screenshot (`WebGL2+CPU`, `aperture`, `960×720 → 320×240 → 1920×1440 (6×)`, `CPU 429ms`) confirmed real shaders run on the user's phone too (it fell back automatically from `easymode` to `aperture`).

### Pushed but NOT Yet User-Confirmed
- **`682afa1`**: `29.97 fps` MP4 export fix (verified via Node ESM mock test across `15 / 24 / 29.97 / 30 / 60 fps`, not yet confirmed in real browser WebCodecs export).
- **`a38c922`**: Mobile responsive layout fix + default `CRT` tab (CSS brace balance verified, not yet visually confirmed on the user's phone).

### Known Future / Optional Items
- `engine.rs` resets `self.digital_renderer = DigitalVideoRenderer::new();` on every frame (breaks inter-frame codec state carry-over during video).
- Investigate why `easymode` failed on WebGL2 on the user's phone and fell back to `aperture`.
- `sim` (`crtsim.slangp`) still hits upstream `librashader-reflect` `UnknownSemantics("PassFeedback0_")`.
- Multi-frame `Screen Loop/` (Howlaround) feedback pass.
- Timeline keyframes and GIF export.

---

## 8. First Steps for a New Agent
1. Check `git status` and `git log -n 5 --oneline` (and confirm which branch you are on; fetch `origin` if git history looks shallow).
2. Ask the user whether they have already deployed **`a38c922`** to `NTSCRT-Web` and confirm `29.97 fps` MP4 export + mobile layout.
3. For any change under `web-ntscrt/`, follow Section 5 strictly (syntax checks -> rebuild root-relative `web-ntscrt.zip` -> push -> give commit-pinned `curl` update command).
