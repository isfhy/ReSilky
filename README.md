<div align="center">
  <img src="assets/AppIcon-1024.png" width="88" height="88" alt="ReSilky" />
  <h1>ReSilky</h1>
  <p>面向 macOS 14+ 的轻量原生后台轻刷新与资源线索工具，长开机不重启也能保持顺滑。</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-14.0%2B-111827?style=flat-square" alt="macOS 14.0+" />
    <img src="https://img.shields.io/badge/Swift-6-111827?style=flat-square" alt="Swift 6" />
    <img src="https://img.shields.io/badge/License-GPL--3.0%20%2F%20MIT-10B981?style=flat-square" alt="License" />
    <a href="https://github.com/isfhy/ReSilky/actions/workflows/ci-release.yml"><img src="https://github.com/isfhy/ReSilky/actions/workflows/ci-release.yml/badge.svg" alt="CI" /></a>
    <a href="https://github.com/isfhy/ReSilky/releases"><img src="https://img.shields.io/github/v/release/isfhy/ReSilky?include_prereleases&style=flat-square&label=release&color=0D9488" alt="Release" /></a>
  </p>
  <p>
    <strong>简体中文</strong> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.en.md">English</a>
  </p>
</div>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/overview-zh-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/screenshots/overview-zh-light.png" />
    <img src="assets/screenshots/overview-zh-light.png" alt="ReSilky 概览界面" width="860" />
  </picture>
</p>

## 为什么做 ReSilky

Mac 连开一两周不重启，物理内存明明还剩一半，切窗口、呼出输入法或者按空格预览文件还是会发粘。很多时候不是内存不够，而是几个无状态外围服务挂久了状态积压，或者 Spotlight、`WindowServer`、Swap 正在吃负载。

拿 `sudo purge` 暴力清缓存只会让文件系统刚清完更慢，拿 `pkill` 盲杀又容易弄丢未保存草稿或打断云盘同步。ReSilky 的思路很克制：先把真实的卡顿线索摆出来，再对核验过内核路径与代码签名的安全目标做轻刷新，完成后按 `后值 - 前值` 如实给出 MiB 变化（反弹 `+MiB` 也照实显示）。

---

## 三档分组与安全边界

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/targets-zh-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/screenshots/targets-zh-light.png" />
    <img src="assets/screenshots/targets-zh-light.png" alt="ReSilky 清理项与三档分级" width="860" />
  </picture>
</p>

| 分级 | 覆盖范围 | 处理方式 |
| :--- | :--- | :--- |
| **第一档 · 一键轻刷** | 默认收录 6 项内置安全服务（`QuickLook`、`AppleSpell`、`NotificationCenter`、`SogouInput`、`SCIM`、`Dock`），另有 4 项可选工具与 4 项卡顿急救目标。 | 一键批量轻刷无状态服务；第二档的第三方应用可拖入此档一起处理。浏览器、IDE、办公软件等主力应用首次移入时会自动上锁，每次执行前仍需确认。 |
| **第二档 · 手动单点** | 自动发现 `/Applications`、`~/Applications` 与 Homebrew Caskroom 下运行中的独立第三方 `.app`（内核底线 `20 MiB`，界面滑块筛选 `50–500 MiB` 且支持展开门槛外应用）。 | 默认仅发送标准 `NSRunningApplication.terminate()` 优雅退出（未保存内容由软件自己弹窗挽留），绝不对第三方应用发送 `SIGTERM`/`SIGINT`/`SIGKILL`。可选单次重开或加锁保护。 |
| **第三档 · 系统绝对禁区** | 7 类编译期硬锁进程：`WindowServer`、`loginwindow`、`mds_stores`、`fileproviderd`/`cloudd`/`bird`/`FileProvider.appex`、群晖 `FinderHelper`/`FinderSync`/`SynologyDriveFileProvider`、`WebKit`、无窗 CLI Agent（`agy`/`codex`/`claude`）、`ReSilky` 自身以及 root/跨 UID 进程。 | 直接写死在二进制中，任何外部规则或界面设置都无法解锁。 |

### 工程实现要点

- **零 `sudo`、零 `pkill`**：全程在当前用户态（`getuid()`）运行。通过 `proc_pidpath`、`proc_bsdinfo`（UID 与启动时间）和 `Security.framework` `SecCode` 锁定进程身份，每次动作与重开前都在 `0.25s` 单调耗时上限内再次复核五元组、签名与实时锁屏会话状态。
- **群晖四重防打断**：`Synology Drive` 动作前同时检查 `t0 → t1` CPU（`> 1.0%`）、磁盘 I/O（`> 0`）、`daemon.log` 可读性与 60 秒写入冷静期；任一条件触发或日志不可读立刻跳过，永不碰 Finder 扩展。
- **离线前端与轻驻内存**：严格离线 CSP（`default-src 'none'`）、零 `innerHTML`、零遥测（仅手动点击「检查更新」时请求 GitHub Releases）。开启菜单栏常驻后，关闭主窗同步销毁 `WKWebView`（`phys_footprint <= 30 MB`、0 渲染残留）；Universal 双架构整包约 `2.0 MB`（`2.5 MB` 软警报 / `3.0 MB` 硬上限）。
- **默认隐私与三语**：支持简体中文、繁體中文、English 与浅色 / 深色 / 跟随系统主题；默认用通用型号名代替真实主机名，复制诊断报告自动脱敏。

---

## 安装与构建

### 从源码构建（推荐）

需要 `macOS 14.0+` 与 Xcode（或仅装 Command Line Tools + `node` + `python3`；只有重新生成 `assets/AppIcon*` 时才需要 `Pillow`）。本地编出来的 `.app` 没有下载隔离属性，双击直接运行。

```bash
git clone https://github.com/isfhy/ReSilky.git
cd ReSilky
bash scripts/build.sh
open ReSilky.app
```

### 下载预编译包

目前 Releases 里的 Universal `.dmg` / `.zip` 属于未经过 Apple 公证的 `ad-hoc` 签名开源包：

1. 从 [GitHub Releases](https://github.com/isfhy/ReSilky/releases) 下载 `ReSilky-<version>-universal.dmg`（或 `.zip`）以及 `SHA256SUMS.txt`，先核对摘要：
   ```bash
   shasum -a 256 -c --ignore-missing SHA256SUMS.txt
   ```
2. 将 `ReSilky.app` 拖进 `/Applications`。

> [!WARNING]
> **macOS 15+ 首次打开免公证版本：** 右键「打开」已不再绕过 Gatekeeper，且必须先触发一次拦截才会出现放行按钮。先双击 `ReSilky.app` 并点击 **完成**（切勿点击「移到废纸篓」），再到 **系统设置 → 隐私与安全性 → 安全性** 里点击 **仍要打开** 并输入登录密码。

> [!NOTE]
> Homebrew Tap（`isfhy/homebrew-tap`）会在后续接入 Apple Developer ID 公证后提供。

---

## 折叠参考

<details>
<summary><code>resilky://</code> URL Scheme（Raycast / 快捷指令 / 终端唤起）</summary>

`ReSilkyURLRouter` 会主动剥离 `auto`、`force`、`silent`、`kill` 等越权参数。卡顿急救与上锁应用始终强制确认；第一档批量默认确认，仅在设置里开启「跳过确认」后才会直出。

| URL | 行为说明 |
| :--- | :--- |
| `resilky://`、`resilky://open`、`resilky://home`、`resilky://overview` | 唤起主窗口并打开概览页 |
| `resilky://targets`、`resilky://cleanup` | 跳转清理项列表 |
| `resilky://rescue` | 跳转卡顿急救页 |
| `resilky://logs` | 跳转操作记录页 |
| `resilky://settings` | 跳转设置页 |
| `resilky://status?subtab=overview\|protected\|logs` | 兼容别名：分别映射至概览、清理项（展开系统禁区）或操作记录 |
| `resilky://refresh?preset=safe` | 打开清理项并预选内置 `safe` 服务等待确认 |
| `resilky://refresh?targets=quicklook,dock` | 预选白名单内的指定目标等待确认 |
| `resilky://repair?target=finder` | 打开卡顿急救并聚焦 `finder`、`control_center`、`system_ui_server` 或 `pboard` |

</details>

<details>
<summary>目录结构与本地全量门禁</summary>

```text
ReSilky/
├── Package.swift                 # SwiftPM 6.0 工程定义（macOS 14.0+，零外部依赖）
├── Sources/
│   ├── ReSilkyCore/              # [GPL-3.0-only] 纯 Swift 安全内核（零 UI/WebKit 导入）
│   ├── ReSilkyPlatform/          # [GPL-3.0-only] libproc、SecCode、t0→t1 护栏、NSWorkspace
│   └── ReSilkyApp/               # [GPL-3.0-only] AppKit 宿主、菜单栏浮层、WKWebView、ui.html
├── assets/                       # 应用图标、安装指引与 README 截图
├── rules/                        # [MIT] 社区规则目录（Schema v2，只降权不提权）
├── tests/                        # Swift Testing 安全回归测试与产物门禁校验
└── scripts/                      # 双架构编译、DMG/ZIP 打包、隐私扫描与门禁脚本
```

```bash
# 提交级门禁（内核纯净度 + Swift Testing + 双架构编译 + 引擎自测 + 隐私扫描）
bash scripts/test_all.sh

# 发版级全量门禁（追加 50 轮 WebKit 开关窗与 <= 30 MB 驻留压测）
bash scripts/test_all.sh --full

# 打包 Universal DMG + ZIP + SHA256SUMS.txt
bash scripts/package_dmg.sh
```

</details>

---

## 协议、商标与参与贡献

- **核心源码（`Sources/`、`tests/`、`scripts/`）：** [`GPL-3.0-only`](LICENSE)
- **规则目录（`rules/`）：** [`MIT License`](rules/LICENSE-MIT)
- **商标声明：** 详见 [`TRADEMARKS.md`](TRADEMARKS.md)。`ReSilky` 名称、应用图标与 `com.isfhy.resilky` 标识归 **imFei (`@isfhy`)** 保留；二次修改或衍生分发需更换名称、图标与 Bundle ID。
- **规则 PR（免签 CLA）：** 欢迎向 `rules/builtin_rules.json` 提交新软件规则或字段修正（随 PR 同步的镜像 `Sources/ReSilkyApp/Resources/builtin_rules.json` 豁免于内核限制），请在实机核验签名后按 [`CONTRIBUTING.md`](CONTRIBUTING.md) 提交。
- **内核仅收 Issue：** 为保证进程安全不变量与单作者维护清晰度，`Sources/`、`tests/`、`scripts/`、`Package.swift` 不直接合并外部代码 PR。请直接提交 Issue 描述复现步骤与线索，确认修复后会在 Release Notes 正式署名致谢；安全漏洞请走 [`SECURITY.md`](SECURITY.md) 私密通告。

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
