# ReSilky

**English** | [简体中文](README.zh-CN.md)

> *Keep your long-uptime Mac silky smooth — without rebooting.*  
> A lightweight, native macOS 14.0+ background-service refresher and resource clue monitor built with Swift, AppKit, and an offline `WKWebView` dashboard.

---

## Why ReSilky?

After days of continuous uptime without rebooting, macOS devices often feel sluggish or laggy when switching windows, invoking input methods, or previewing QuickLook thumbnails — even when half of physical memory is still free.

Unlike heavy "Mac cleaner" suites that run `sudo purge` (destroying filesystem caches and making things slower right after) or pure sensor monitors that leave you hunting down PIDs manually, **ReSilky** focuses on:

- **Zero privilege escalation**: Runs strictly in your interactive user session (`getuid()`). Never requests `sudo` or root access.
- **Honest Resource Clues**: Explains real bottlenecks first (`WindowServer` load, Spotlight `mds_stores` / `photoanalysisd` indexing, swap pressure, or runaway background CLI tasks) instead of making fake speedup promises.
- **Verified Safe Refresh**: Defaults to 6 stateless built-in helpers (`QuickLook`, `AppleSpell`, `NotificationCenter`, `SogouInput` / macOS `SCIM`, `Dock`) plus 4 optional tools (`Synology Drive` with 4-factor guard, `iShot`, `Bob`, `Edison Mail`) and 4 explicitly confirmed Quick Rescue targets. Running standalone third-party apps appear in Tier 2 for manual quit/reopen or user-arranged Tier 1 batching, while **static rules never override core primary apps and ReSilky never sends force-kill signals to third-party apps**.

---

## Safety & Engineering Guarantees

1. **Three-Layer Identity Verification + Live Pre-Action Recheck**
   - Binds every target using `proc_pidpath` (kernel real path, never spoofable `argv`), `proc_bsdinfo` (`uid`, `startTime`), and `Security.framework` `SecCode` (`Apple Anchor` / `Team ID` / `Signing ID`), re-verifying `(pid, uid, startTimeSec, startTimeUsec, execPath)` and live session lock state before every action, fallback signal, and reopen.
   - Zero `pkill`, `killall`, or command-line substring matching.

2. **Three-Tier Grouping & Compiled Protection Policy (`ReSilkyCore`)**
   - **Tier 3 System Forbidden (7 compiled locks)** (`WindowServer`, `mds_stores`, `loginwindow`, `fileproviderd`, `cloudd`, `bird`, `FileProvider.appex`, `WebKit`, Synology `FinderHelper`/`FinderSync`/`SynologyDriveFileProvider`, headless CLI agents `agy`/`codex`/`claude`, `ReSilky` itself, and root/cross-UID processes): compiled into the binary and permanently untouchable.
   - **Tier 1 Batch & Tier 2 Manual Single Action**: Tier 1 defaults to 6 built-in safe helpers (users may drag Tier 2 apps in and choose batch quit/restart); Tier 2 discovers standalone third-party `.app` bundles running from `/Applications`, `~/Applications`, or Homebrew Caskroom above the kernel `20 MiB` floor (UI slider filters 50–500 MiB and lets you reveal 20+ MiB apps below the slider), defaulting to standard `NSRunningApplication.terminate()` only (so apps handle unsaved prompts; never `SIGTERM`/`SIGINT`/`SIGKILL`), optional single reopen, or always-confirm locks. External JSON rules can only de-escalate, never target primary apps or escalate privileges.

3. **Synology Drive Four-Factor Fail-Closed `OR` Guardrails**
   - Checks `t0 → t1` CPU (`> 1.0%`), disk I/O (`> 0` bytes), `daemon.log` readability, and 60s write cooldown. If **any** signal is active or missing, Synology Drive is skipped immediately — never force-killed and never touching `FinderHelper` / `FinderSync`.

4. **Strict Offline WebKit Lifecycle & Tiny Footprint**
   - Offline Content Security Policy (`default-src 'none'`), zero external URLs, zero `innerHTML`, `WeakScriptMessageProxy`, main-frame lock, and `.terminateLater` shutdown protection.
   - Optional **Menu Bar Residency** synchronously tears down `WKWebView` on window close (`phys_footprint ≤ 30 MB` / `30,000,000 B` with `0` residual WebKit `WebContent` renderer processes).
   - Universal Binary (`arm64 + x86_64`, `macOS 14.0+`) stays under **`3,000,000 B`** hard limit (`2,500,000 B` soft warning; currently ~2.0 MB).

5. **Privacy-First by Default**
   - Zero telemetry or analytics SDKs. Daily operations stay offline locally (GitHub Releases is contacted only when you manually click Check Updates). Real hostnames are masked behind generic hardware model labels (e.g., `MacBook Pro`) by default, and diagnostic exports redact hostnames and CLI arguments.
   - Supports **Simplified Chinese / Traditional Chinese / English** UI, **Light / Dark / System** themes, WAI-ARIA keyboard navigation, and accessibility labels.

---

## Installation & Building

### Option 1: Build Locally from Source (Recommended)

Requires macOS 14.0+ and Xcode (or Xcode Command Line Tools + `node` + `python3`; `Pillow` is only needed if regenerating icon assets via `scripts/build_icon.py`). Local builds run smoothly without Gatekeeper quarantine prompts.

```bash
git clone https://github.com/isfhy/ReSilky.git
cd ReSilky
bash scripts/build.sh
open ReSilky.app
```

### Option 2: Download from GitHub Releases (Unnotarized Open-Source Build)

Prebuilt Universal `.dmg` / `.zip` releases are currently ad-hoc signed rather than Apple-notarized.

1. Download `ReSilky-<version>-universal.dmg` (or `.zip`) and `SHA256SUMS.txt` from [GitHub Releases](https://github.com/isfhy/ReSilky/releases), and verify the archive you downloaded against the official release checksums:
   ```bash
   shasum -a 256 -c --ignore-missing SHA256SUMS.txt
   ```
2. Drag `ReSilky.app` into `/Applications`.
3. On first launch, if macOS blocks opening an unidentified developer app, use the **official macOS System Settings approval flow**:
   - **Step 1**: Double-click `ReSilky.app` once; when macOS displays the unidentified-developer prompt, click **Done** (do **not** move to Trash).
   - **Step 2**: Open **System Settings → Privacy & Security** and scroll down to the **Security** section.
   - **Step 3**: Click **Open Anyway** next to `ReSilky.app` and confirm with your login password.
   - *(Note: On macOS 15+, right-clicking "Open" no longer bypasses Gatekeeper, and the "Open Anyway" button only appears after Step 1.)*

> Note: A Homebrew Cask tap (`isfhy/homebrew-tap`) will be published once Apple Developer ID notarization is enabled.

---

## `resilky://` URL Scheme

`ReSilky` registers the free `resilky://` URL scheme for Raycast, Shortcuts, or terminal launchers. All execution bypass parameters (`auto`, `force`, `silent`, `kill`, etc.) are stripped — **Quick Rescue and locked items always confirm; batch refresh confirms by default unless Skip Confirm is enabled in Settings**.

| URL | Behavior |
| :--- | :--- |
| `resilky://`, `resilky://open`, `resilky://home`, or `resilky://overview` | Bring ReSilky to front on Overview |
| `resilky://targets` or `resilky://cleanup` | Jump to Targets |
| `resilky://rescue` | Jump to Quick Rescue |
| `resilky://logs` | Jump to Activity Logs |
| `resilky://settings` | Jump to Settings |
| `resilky://status?subtab=overview\|protected\|logs` | Legacy alias mapped to Overview / Targets (Protected drawer) / Activity Logs |
| `resilky://refresh?preset=safe` | Open Targets with built-in `safe` services pre-selected for confirmation |
| `resilky://refresh?targets=quicklook,dock` | Pre-select specific whitelisted target IDs for manual confirmation |
| `resilky://repair?target=finder` | Open Quick Rescue focused on a whitelisted repair target (e.g. `finder`, `control_center`, `system_ui_server`, `pboard`) |

---

## Architecture & Testing

```text
ReSilky/
├── Package.swift                 # SwiftPM 6.0 definition (macOS 14.0+, zero external deps)
├── Sources/
│   ├── ReSilkyCore/              # [GPL-3.0-only] Pure Swift kernel (zero UI/WebKit imports)
│   ├── ReSilkyPlatform/          # [GPL-3.0-only] libproc, SecCode, t0→t1 guardrails, NSWorkspace
│   └── ReSilkyApp/               # [GPL-3.0-only] AppKit host, NSStatusItem, WKWebView, ui.html
├── assets/                       # Brand icon assets (AppIcon.icns & 1024px PNG master)
├── rules/                        # [MIT] Community rule catalog (Schema v2, de-escalation only)
├── tests/                        # Swift Testing regression suite & bundle verification
└── scripts/                      # Universal build, DMG/ZIP packager, privacy scan & gate runner
```

Run the full quality gates locally (supports both full Xcode and Command Line Tools):

```bash
# Standard submission gates (Core purity, Swift Testing, Universal build, engine selftest, privacy scan)
bash scripts/test_all.sh

# Full release gates (also runs 50-round WebKit lifecycle & phys_footprint <= 30 MB stress test)
bash scripts/test_all.sh --full

# Package Universal DMG + ZIP + SHA256SUMS.txt
bash scripts/package_dmg.sh
```

---

## License & Trademarks

- **Core Source Code** (`Sources/`, `tests/`, `scripts/`): [`GPL-3.0-only`](LICENSE)
- **Rule Catalog** (`rules/`): [`MIT License`](rules/LICENSE-MIT)
- **Brand & Trademarks**: See [`TRADEMARKS.md`](TRADEMARKS.md). The `ReSilky` name, application icon, and `com.isfhy.resilky` identifier are reserved by **imFei (`@isfhy`)**; forks or derivative distributions must use a distinct app name, icon, and Bundle ID.

## Contributing & Security

- Rule PRs (`rules/builtin_rules.json`) require **no CLA** — please verify identifiers on a real Mac installation using [`CONTRIBUTING.md`](CONTRIBUTING.md).
- **Core engine (`Sources/`, `tests/`, `scripts/`) follows an Issue-First Policy** (no CLA, no external core code PR merges): please report bugs or diagnostic findings via GitHub Issues so the maintainer can implement verified fixes cleanly and credit reporters in release notes (see [`CONTRIBUTING.md`](CONTRIBUTING.md)).
- To report security issues privately, see [`SECURITY.md`](SECURITY.md).
