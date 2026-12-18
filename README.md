<div align="center">
  <img src="assets/AppIcon-1024.png" width="88" height="88" alt="ReSilky" />
  <h1>ReSilky</h1>
  <p>A lightweight macOS 14+ utility for refreshing sluggish background services and reading real resource clues without rebooting.</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-14.0%2B-111827?style=flat-square" alt="macOS 14.0+" />
    <img src="https://img.shields.io/badge/Swift-6-111827?style=flat-square" alt="Swift 6" />
    <img src="https://img.shields.io/badge/License-GPL--3.0%20%2F%20MIT-10B981?style=flat-square" alt="License" />
    <a href="https://github.com/isfhy/ReSilky/actions/workflows/ci-release.yml"><img src="https://github.com/isfhy/ReSilky/actions/workflows/ci-release.yml/badge.svg" alt="CI" /></a>
    <a href="https://github.com/isfhy/ReSilky/releases"><img src="https://img.shields.io/github/v/release/isfhy/ReSilky?include_prereleases&style=flat-square&label=release&color=0D9488" alt="Release" /></a>
  </p>
  <p>
    <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a>
  </p>
</div>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/overview-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/screenshots/overview-light.png" />
    <img src="assets/screenshots/overview-light.png" alt="ReSilky Overview" width="860" />
  </picture>
</p>

## Why I Built ReSilky

After a Mac stays up for a week or two without rebooting, half your RAM can still be free while window switching, input methods, or QuickLook previews start dragging. Most of the time you are not out of memory; a few stateless peripheral helpers have piled up stale state, or Spotlight, `WindowServer`, and swap pressure are quietly chewing through CPU.

Running `sudo purge` only flushes useful filesystem caches and makes the machine slower right after. Blind `pkill` scripts break active sync clients or kill unsaved work. ReSilky takes a calmer route: it surfaces real bottlenecks first, verifies every target's kernel path and code signature right before acting, refreshes only safe helpers, and reports `after - before` MiB changes honestly (including `+MiB` rebounds).

---

## Tiers & Safety Boundaries

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/targets-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/screenshots/targets-light.png" />
    <img src="assets/screenshots/targets-light.png" alt="ReSilky Targets and Three-Tier Grouping" width="860" />
  </picture>
</p>

| Tier | Scope | How It Acts |
| :--- | :--- | :--- |
| **Tier 1 · Batch Refresh** | Defaults to 6 built-in helpers (`QuickLook`, `AppleSpell`, `NotificationCenter`, `SogouInput`, `SCIM`, `Dock`). Also ships 4 optional tools and 4 Quick Rescue items. | One-click refresh for stateless daemons; drag Tier 2 apps here if you want them in a batch. Primary apps (browsers, IDEs, office suites, mail) auto-lock for confirmation the first time they are moved in. |
| **Tier 2 · Manual Single** | Running third-party `.app` bundles under `/Applications`, `~/Applications`, and Homebrew Caskroom (`>= 20 MiB` kernel floor; UI slider filters `50–500 MiB` with an option to show smaller apps). | Standard `NSRunningApplication.terminate()` only so apps handle unsaved prompts themselves. Never escalates to `SIGTERM`, `SIGINT`, or `SIGKILL`. Optional one-shot reopen or always-confirm lock. |
| **Tier 3 · System Locks** | 7 compiled-in locks: `WindowServer`, `loginwindow`, `mds_stores`, `fileproviderd`/`cloudd`/`bird`/`FileProvider.appex`, Synology `FinderHelper`/`FinderSync`/`SynologyDriveFileProvider`, `WebKit`, headless CLI agents (`agy`/`codex`/`claude`), `ReSilky` itself, plus root and cross-UID processes. | Hard-coded into the binary. Cannot be unlocked by external rules or user settings. |

### Under the Hood

- **No `sudo`, no `pkill`:** Everything runs strictly under your current `getuid()`. Targets are bound via `proc_pidpath`, `proc_bsdinfo` (`uid` and start time), and `Security.framework` `SecCode` (`Apple Anchor` / `Team ID` / `Signing ID`), then re-checked within a `0.25s` monotonic budget alongside live session lock state right before every action or reopen.
- **Synology Drive 4-factor guard:** Checks `t0 → t1` CPU (`> 1.0%`), disk I/O (`> 0` bytes), `daemon.log` readability, and a 60-second log write cooldown. If any check trips or is unreadable, Synology Drive is skipped without touching Finder extensions.
- **Offline UI & small footprint:** Strict offline CSP (`default-src 'none'`), zero `innerHTML`, and zero telemetry (GitHub Releases is contacted only when you manually click Check Updates). Optional Menu Bar mode destroys `WKWebView` synchronously on window close (`phys_footprint <= 30 MB`, `0` leftover renderer processes). Universal `arm64 + x86_64` bundle stays around `2.0 MB` (`2.5 MB` soft warning / `3.0 MB` hard cap).
- **Privacy & localization:** Built-in English, Simplified Chinese, and Traditional Chinese UI with Light / Dark / System themes. Masks real hostnames behind a generic model label by default and strips sensitive details from copied reports.

---

## Install

### Build from Source (Recommended)

Requires `macOS 14.0+` and Xcode (or Command Line Tools + `node` + `python3`; `Pillow` is only needed if you regenerate `assets/AppIcon*` via `scripts/build_icon.py`). Local builds skip Gatekeeper quarantine prompts completely.

```bash
git clone https://github.com/isfhy/ReSilky.git
cd ReSilky
bash scripts/build.sh
open ReSilky.app
```

### Download Prebuilt Release

Prebuilt Universal `.dmg` and `.zip` packages are ad-hoc signed open-source builds:

1. Grab `ReSilky-<version>-universal.dmg` (or `.zip`) and `SHA256SUMS.txt` from [GitHub Releases](https://github.com/isfhy/ReSilky/releases), then verify the checksum:
   ```bash
   shasum -a 256 -c --ignore-missing SHA256SUMS.txt
   ```
2. Drag `ReSilky.app` into `/Applications`.

> [!WARNING]
> **First launch of an unnotarized build on macOS 15+:** Right-click Open no longer bypasses Gatekeeper, and **Open Anyway** stays hidden until macOS blocks the app once. Double-click `ReSilky.app`, click **Done** (do **not** move to Trash), open **System Settings → Privacy & Security → Security**, then click **Open Anyway** and confirm with your password.

> [!NOTE]
> A Homebrew Cask tap (`isfhy/homebrew-tap`) is planned once Apple Developer ID notarization is enabled.

---

## Reference

<details>
<summary><code>resilky://</code> URL Scheme (Raycast, Shortcuts, Terminal)</summary>

All bypass parameters (`auto`, `force`, `silent`, `kill`, etc.) are stripped by `ReSilkyURLRouter`. Quick Rescue and locked items always ask for confirmation; batch refresh asks by default unless Skip Confirm is enabled in Settings.

| URL | Behavior |
| :--- | :--- |
| `resilky://`, `resilky://open`, `resilky://home`, `resilky://overview` | Open window on Overview |
| `resilky://targets`, `resilky://cleanup` | Jump to Targets |
| `resilky://rescue` | Jump to Quick Rescue |
| `resilky://logs` | Jump to Activity Logs |
| `resilky://settings` | Jump to Settings |
| `resilky://status?subtab=overview\|protected\|logs` | Legacy alias mapped to Overview, Targets (Protected drawer), or Activity Logs |
| `resilky://refresh?preset=safe` | Preselect built-in `safe` services on Targets for confirmation |
| `resilky://refresh?targets=quicklook,dock` | Preselect specific whitelisted target IDs for manual confirmation |
| `resilky://repair?target=finder` | Open Quick Rescue focused on `finder`, `control_center`, `system_ui_server`, or `pboard` |

</details>

<details>
<summary>Project Structure & Local Quality Gates</summary>

```text
ReSilky/
├── Package.swift                 # SwiftPM 6.0 manifest (macOS 14.0+, zero external dependencies)
├── Sources/
│   ├── ReSilkyCore/              # [GPL-3.0-only] Pure Swift kernel (zero UI/WebKit imports)
│   ├── ReSilkyPlatform/          # [GPL-3.0-only] libproc, SecCode, t0→t1 guardrails, NSWorkspace
│   └── ReSilkyApp/               # [GPL-3.0-only] AppKit host, NSStatusItem, WKWebView, ui.html
├── assets/                       # AppIcon, InstallGuide.html, and README screenshots
├── rules/                        # [MIT] Community rule catalog (Schema v2, de-escalation only)
├── tests/                        # Swift Testing regression suite & bundle verification
└── scripts/                      # Universal build, DMG/ZIP packager, privacy scan, gate runner
```

```bash
# Core purity, Swift Testing, Universal build, selftest, and privacy scan
bash scripts/test_all.sh

# Full release gates (adds 50-round WebKit lifecycle & <= 30 MB footprint stress test)
bash scripts/test_all.sh --full

# Package Universal DMG + ZIP + SHA256SUMS.txt
bash scripts/package_dmg.sh
```

</details>

---

## License, Trademarks & Contributing

- **Code (`Sources/`, `tests/`, `scripts/`):** [`GPL-3.0-only`](LICENSE)
- **Rules (`rules/`):** [`MIT License`](rules/LICENSE-MIT)
- **Trademarks:** See [`TRADEMARKS.md`](TRADEMARKS.md). The `ReSilky` name, app icon, and `com.isfhy.resilky` identifier are reserved by **imFei (`@isfhy`)**; modified builds and forks must use a different name, icon, and Bundle ID.
- **Rules PRs (No CLA):** Additions or fixes to `rules/builtin_rules.json` (plus its auto-synced mirror `Sources/ReSilkyApp/Resources/builtin_rules.json`) are welcome under `MIT` with a real-Mac signature check; see [`CONTRIBUTING.md`](CONTRIBUTING.md).
- **Engine Policy (Issue-First):** External PRs are not merged into `Sources/`, `tests/`, `scripts/`, or `Package.swift`. Open a GitHub Issue with reproduction details so verified fixes can be implemented cleanly and credited in release notes. Report security vulnerabilities privately via [`SECURITY.md`](SECURITY.md).

<!-- Star History: uncomment once the repository reaches 30+ stars
<details>
<summary>Star History</summary>

<a href="https://www.star-history.com/#isfhy/ReSilky&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=isfhy/ReSilky&type=Date&theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=isfhy/ReSilky&type=Date" />
    <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=isfhy/ReSilky&type=Date" />
  </picture>
</a>
</details>
-->
