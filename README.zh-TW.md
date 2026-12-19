<div align="center">
  <img src="assets/AppIcon-1024.png" width="88" height="88" alt="ReSilky" />
  <h1>ReSilky</h1>
  <p>專為 macOS 14+ 設計的輕量原生背景輕刷與資源線索工具，長時開機免重開也能保持流暢。</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-14.0%2B-111827?style=flat-square" alt="macOS 14.0+" />
    <img src="https://img.shields.io/badge/Swift-6-111827?style=flat-square" alt="Swift 6" />
    <img src="https://img.shields.io/badge/License-GPL--3.0%20%2F%20MIT-10B981?style=flat-square" alt="License" />
    <a href="https://github.com/isfhy/ReSilky/actions/workflows/ci-release.yml"><img src="https://github.com/isfhy/ReSilky/actions/workflows/ci-release.yml/badge.svg" alt="CI" /></a>
    <a href="https://github.com/isfhy/ReSilky/releases"><img src="https://img.shields.io/github/v/release/isfhy/ReSilky?include_prereleases&style=flat-square&label=release&color=0D9488" alt="Release" /></a>
  </p>
  <p>
    <a href="README.md">简体中文</a> · <strong>繁體中文</strong> · <a href="README.en.md">English</a>
  </p>
</div>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/overview-zh-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/screenshots/overview-zh-light.png" />
    <img src="assets/screenshots/overview-zh-light.png" alt="ReSilky 概覽介面" width="860" />
  </picture>
</p>

## 為什麼做 ReSilky

Mac 連續開機一兩週不重啟，實體記憶體明明還剩一半，切換視窗、呼叫輸入法或按空白鍵預覽檔案時卻開始覺得卡頓。多半不是記憶體見底，而是幾個無狀態的背景輔助服務掛久了累積狀態，或是 Spotlight、`WindowServer` 與 Swap 正在消耗效能。

用 `sudo purge` 暴力清快取只會讓檔案系統剛清完更慢，寫 `pkill` 腳本盲殺又容易弄丟未儲存草稿或打斷雲端同步。ReSilky 的做法比較保守：先把真實的負載線索列出來，再對核對過核心路徑與程式碼簽章的安全目標做輕量重新整理，執行後依 `後值 - 前值` 如實呈現 MiB 變化（反彈 `+MiB` 也會照實顯示）。

---

## 三檔分級與安全邊界

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/targets-zh-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/screenshots/targets-zh-light.png" />
    <img src="assets/screenshots/targets-zh-light.png" alt="ReSilky 清理項目與三檔分級" width="860" />
  </picture>
</p>

| 分級 | 涵蓋範圍 | 處理方式 |
| :--- | :--- | :--- |
| **第一檔 · 一鍵輕刷** | 預設收錄 6 項內建安全服務（`QuickLook`、`AppleSpell`、`NotificationCenter`、`SogouInput`、`SCIM`、`Dock`），另有 4 項選用工具與 4 項卡頓急救項目。 | 一鍵批次重新整理無狀態背景服務；第二檔的第三方 App 可拖曳至此檔一併處理。瀏覽器、IDE、文書軟體等主力程式首次移入時會自動上鎖，每次執行前仍須確認。 |
| **第二檔 · 手動單點** | 自動偵測 `/Applications`、`~/Applications` 與 Homebrew Caskroom 下執行中的獨立第三方 `.app`（核心底線 `20 MiB`，介面滑桿篩選 `50–500 MiB` 並可展開門檻外 App）。 | 預設僅發送標準 `NSRunningApplication.terminate()` 優雅退出（未儲存內容由應用程式自行跳出提示），絕不對第三方軟體發送 `SIGTERM`/`SIGINT`/`SIGKILL`。可選單次重開或上鎖確認。 |
| **第三檔 · 系統絕對禁區** | 7 類編譯期硬鎖進程：`WindowServer`、`loginwindow`、`mds_stores`、`fileproviderd`/`cloudd`/`bird`/`FileProvider.appex`、Synology `FinderHelper`/`FinderSync`/`SynologyDriveFileProvider`、`WebKit`、無視窗 CLI Agent（`agy`/`codex`/`claude`）、`ReSilky` 本身以及 root/跨 UID 進程。 | 直接寫死在執行檔內，任何外部規則或使用者設定皆無法解鎖。 |

### 工程設計細節

- **零 `sudo`、零 `pkill`**：全程嚴格限制於目前使用者權限（`getuid()`）。透過 `proc_pidpath`、`proc_bsdinfo`（UID 與啟動時間）與 `Security.framework` `SecCode` 鎖定進程身分，每次動作與重開前均在 `0.25s` 單調耗時上限內再次複驗五元組、簽章與即時鎖屏工作階段狀態。
- **Synology Drive 四重防打斷**：執行前同時檢查 `t0 → t1` CPU（`> 1.0%`）、磁碟 I/O（`> 0`）、`daemon.log` 可讀性及 60 秒寫入冷卻期；任一條件觸發或日誌無法讀取立即略過，絕不觸碰 Finder 延伸模組。
- **離線前端與輕駐記憶體**：採用嚴格離線 CSP（`default-src 'none'`）、零 `innerHTML`、零遙測（僅手動點擊「檢查更新」時連線 GitHub Releases）。開啟選單列常駐後，關閉主視窗會同步銷毀 `WKWebView`（`phys_footprint <= 30 MB`、0 殘留渲染進程）；Universal 雙架構整包約 `2.0 MB`（`2.5 MB` 軟警報 / `3.0 MB` 硬上限）。
- **預設隱私與三語支援**：內建繁體中文、簡體中文與 English 介面，支援淺色 / 深色 / 跟隨系統主題；預設以通用硬體型號替代真實主機名稱，複製診斷報告自動去識別化。

---

## 安裝與建置

### 從原始碼本機建置（推薦）

需 `macOS 14.0+` 與 Xcode（或免安裝 Xcode 的 Command Line Tools + `node` + `python3`；僅重新產生 `assets/AppIcon*` 時才需安裝 `Pillow`）。本機建置的 `.app` 不帶下載隔離屬性，可立即開啟使用。

```bash
git clone https://github.com/isfhy/ReSilky.git
cd ReSilky
bash scripts/build.sh
open ReSilky.app
```

### 下載預先編譯發行版

目前 Releases 提供的 Universal `.dmg` / `.zip` 屬於未經 Apple 公證的 `ad-hoc` 簽章開源組建：

1. 前往 [GitHub Releases](https://github.com/isfhy/ReSilky/releases) 下載 `ReSilky-<version>-universal.dmg`（或 `.zip`）與 `SHA256SUMS.txt`，先核對雜湊值：
   ```bash
   shasum -a 256 -c --ignore-missing SHA256SUMS.txt
   ```
2. 將 `ReSilky.app` 拖入「應用程式」（`/Applications`）。

> [!WARNING]
> **macOS 15+ 首次開啟未公證版本：** 右鍵「打開」已無法略過 Gatekeeper，且必須先觸發一次阻擋才會出現允許按鈕。請先按兩下開啟 `ReSilky.app` 並點擊 **完成**（切勿點「丟到垃圾桶」），再到 **系統設定 → 隱私權與安全性 → 安全性** 點擊 **強制打開** 並輸入登入密碼確認。

> [!NOTE]
> Homebrew Tap（`isfhy/homebrew-tap`）將於後續啟用 Apple Developer ID 公證後提供。

---

## 摺疊參考

<details>
<summary><code>resilky://</code> URL Scheme（Raycast / 捷徑 / 終端機喚起）</summary>

`ReSilkyURLRouter` 會自動剝離 `auto`、`force`、`silent`、`kill` 等越權參數。卡頓急救與上鎖軟體一律強制確認；第一檔批次預設彈窗確認，僅在設定中開啟「跳過確認」時才會直接執行。

| URL | 行為說明 |
| :--- | :--- |
| `resilky://`、`resilky://open`、`resilky://home`、`resilky://overview` | 喚起主視窗並切換至概覽頁 |
| `resilky://targets`、`resilky://cleanup` | 跳轉清理項目清單 |
| `resilky://rescue` | 跳轉卡頓急救頁 |
| `resilky://logs` | 跳轉操作記錄頁 |
| `resilky://settings` | 跳轉設定頁 |
| `resilky://status?subtab=overview\|protected\|logs` | 相容別名：分別對應概覽、清理項目（展開系統禁區）或操作記錄 |
| `resilky://refresh?preset=safe` | 開啟清理項目並預選內建 `safe` 服務等待確認 |
| `resilky://refresh?targets=quicklook,dock` | 預選白名單內的指定目標等待確認 |
| `resilky://repair?target=finder` | 開啟卡頓急救並聚焦 `finder`、`control_center`、`system_ui_server` 或 `pboard` |

</details>

<details>
<summary>專案結構與本機品質門檻</summary>

```text
ReSilky/
├── Package.swift                 # SwiftPM 6.0 專案定義（macOS 14.0+，零外部相依套件）
├── Sources/
│   ├── ReSilkyCore/              # [GPL-3.0-only] 純 Swift 安全核心（零 UI/WebKit 匯入）
│   ├── ReSilkyPlatform/          # [GPL-3.0-only] libproc、SecCode、t0→t1 護欄、NSWorkspace
│   └── ReSilkyApp/               # [GPL-3.0-only] AppKit 宿主、選單列彈窗、WKWebView、ui.html
├── assets/                       # 應用圖示、安裝指引與 README 螢幕截圖
├── rules/                        # [MIT] 社群規則目錄（Schema v2，只降權不提權）
├── tests/                        # Swift Testing 安全回歸測試與產物門檻驗證
└── scripts/                      # 雙架構編譯、DMG/ZIP 打包、隱私掃描與門檻腳本
```

```bash
# 提交級門檻（核心純淨度 + Swift Testing + 雙架構編譯 + 引擎自測 + 隱私掃描）
bash scripts/test_all.sh

# 發版級全量門檻（額外執行 50 輪 WebKit 開關視窗與 <= 30 MB 駐留壓測）
bash scripts/test_all.sh --full

# 打包 Universal DMG + ZIP + SHA256SUMS.txt
bash scripts/package_dmg.sh
```

</details>

---

## 授權條款、商標與參與貢獻

- **核心原始碼（`Sources/`、`tests/`、`scripts/`）：** [`GPL-3.0-only`](LICENSE)
- **規則目錄（`rules/`）：** [`MIT License`](rules/LICENSE-MIT)
- **商標聲明：** 詳見 [`TRADEMARKS.md`](TRADEMARKS.md)。`ReSilky` 名稱、應用圖示與 `com.isfhy.resilky` 識別碼由 **imFei (`@isfhy`)** 保留；任何修改版或衍生分發必須更換名稱、圖示與 Bundle ID。
- **規則 PR（免簽 CLA）：** 歡迎向 `rules/builtin_rules.json` 提交新軟體規則或欄位修正（隨 PR 同步的鏡像 `Sources/ReSilkyApp/Resources/builtin_rules.json` 豁免於核心限制），請在實機核驗簽章後依 [`CONTRIBUTING.md`](CONTRIBUTING.md) 提交。
- **核心引擎僅收 Issue：** 為守住進程安全不變量與單一作者維護清晰度，`Sources/`、`tests/`、`scripts/`、`Package.swift` 不直接合併外部程式碼 PR。請透過 GitHub Issue 回報重現步驟與線索，經確認修復後會於 Release Notes 正式署名致謝；安全漏洞請走 [`SECURITY.md`](SECURITY.md) 私密通報。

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
