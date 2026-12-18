# ReSilky

[English](README.md) | **简体中文**

> *长开机免重启，一键轻刷新找回顺滑体验。*  
> 一款专为 macOS 14.0+ 设计的轻量级原生后台轻刷新与资源线索监测工具（Swift + AppKit + 严格离线 `WKWebView`）。

---

## 为什么做 ReSilky？

连续开机数天不重启后，即使物理内存仍剩一半，Mac 在切换窗口、呼出输入法或预览缩略图时仍常出现粘滞感与微卡顿，主因往往来自长期驻留的无状态/半状态外围服务积压。

与动辄执行 `sudo purge`（暴力清空系统文件缓存反而越清越卡）的重型清理套件、或只给曲线不解决问题的纯监控工具不同，**ReSilky** 坚持：

- **零提权免 `sudo`**：所有探测与操作严格限定在当前交互用户态（`getuid()`），绝不索要管理员或 root 权限。
- **诚实资源线索**：不空口承诺“必提速多少”，而是先客观揭示当前负载诱因（`WindowServer`、Spotlight `mds_stores`/`photoanalysisd` 索引、Swap 压力或孤儿高占 CLI），再对安全目标精准轻刷新，如实展示 `后值 - 前值` MiB 变化（含 `+MiB` 反弹）。
- **验证级安全轻刷新**：默认仅对 6 项无状态外围服务（`QuickLook`、`AppleSpell`、`NotificationCenter`、`SogouInput` / 原生 `SCIM`、`Dock`）与 4 项附带专属/签名校验的可选工具（`Synology Drive`、`iShot`、`Bob`、`Edison Mail`）精确复核后轻刷，并支持对 4 项卡顿急救目标进行显式二次确认复位；运行中的独立第三方应用可在第二档按需单点优雅退出或重启，或由用户自愿移入第一档并自选批量动作，但**静态规则严禁覆写主力软件，且对第三方软件严禁任何强杀信号**。

---

## 核心安全与工程保障

1. **三层进程身份绑定 + 执行前即时复核**
   - 彻底废除 `pkill`、`killall` 与可伪造的命令行参数匹配；通过 `proc_pidpath` + `proc_bsdinfo`（`uid`、`startTime`）+ `Security.framework` `SecCode`（`Apple Anchor` / `Team ID` / `Signing ID`）锁定目标，并在执行前现取 `(pid, uid, startTimeSec, startTimeUsec, execPath)` 五元组与签名复核（每个动作、等待及重开前均重验会话锁屏状态），任何漂移或中断立即跳过。

2. **三档灵活分组与系统绝对禁区（`ReSilkyCore`）**
   - **第三档系统绝对禁区（7 类编译硬锁）**（`WindowServer`、`mds_stores`、`loginwindow`、`fileproviderd`、`cloudd`、`bird`、`FileProvider.appex`、`WebKit`、群晖 `FinderHelper`/`FinderSync`/`SynologyDriveFileProvider`、无窗 CLI Agent `agy`/`codex`/`claude`、`ReSilky` 自身与 root/跨 UID 进程）：编译进二进制，任何外部规则或用户操作永不可解锁。
   - **第一档一键轻刷 & 第二档手动单点**：第一档默认包含 6 项内置安全服务（支持将第二档运行中第三方软件拖拽移入并自选批量退出或重启）；第二档自动发现位于 `/Applications`、`~/Applications` 或 Homebrew Caskroom 且 RSS ≥ `20 MiB` 的运行中独立第三方应用（界面滑块默认筛选 50–500 MiB，支持一键展开门槛外 20 MiB+ 应用），默认仅通过 `NSRunningApplication.terminate()` 发送标准优雅退出（由目标应用自行处理未保存确认，绝不升级 `SIGTERM`/`SIGINT`/`SIGKILL` 强杀），支持按需重启一次或上锁为每次必须确认。静态规则禁止覆写核心主力软件且只降权不提权。

3. **Synology Drive 四重 Fail-Closed `OR` 护栏**
   - 校验 `t0 → t1` 瞬时 CPU（`> 1.0%`）、磁盘 IO（`> 0` 字节）、`daemon.log` 可读性及 60 秒写入冷静期——任一条件触发即自动跳过，绝不强杀，永不触碰 `FinderHelper` / `FinderSync`。

4. **严格离线 WebKit 生命周期与轻量硬预算**
   - 静态离线 CSP（`default-src 'none'`）、零外部请求、零 `innerHTML`、`WeakScriptMessageProxy`、主框架锁定及执行期 `.terminateLater` 收尾保护。
   - 可选**菜单栏轻驻模式**：关窗同步彻底销毁 `WKWebView`，宿主 `phys_footprint ≤ 30 MB`（`30,000,000 B`）且零残留 WebKit `WebContent` 渲染进程。
   - Universal 双架构整包（`arm64 + x86_64`，`macOS 14.0+`）软警报 **`2,500,000 B`** / 硬红线 **`≤ 3,000,000 B`**（当前实测约 2.0 MB）。

5. **默认隐私脱敏与本地化体验**
   - 零遥测、零统计 SDK；日常操作全部在本地离线完成（仅用户在设置页主动点击「检查更新」时请求 GitHub Releases 元数据）；默认以通用硬件型号（如 `MacBook Pro`）替代真实主机名，复制体检报告自动脱敏。
   - 支持**简体中文 / 繁體中文 / English**、**浅色 / 深色 / 跟随系统**主题，以及 WAI-ARIA 键盘导航与无障碍语义标签。

---

## 安装与本地构建

### 方式一：从源码本地自建（推荐）

需 `macOS 14.0+` 及 Xcode（或免 Xcode 的 Xcode Command Line Tools + `node` + `python3`；仅重新运行 `scripts/build_icon.py` 生成图标资产时需额外安装 `Pillow`，常规构建无需）。本机自建产物无下载隔离属性，体验最顺滑：

```bash
git clone https://github.com/isfhy/ReSilky.git
cd ReSilky
bash scripts/build.sh
open ReSilky.app
```

### 方式二：下载 GitHub Releases 免证书分发包

预编译的 Universal `.dmg` / `.zip` 目前采用 `ad-hoc` 签名（尚未经过 Apple 公证）：

1. 从 [GitHub Releases](https://github.com/isfhy/ReSilky/releases) 下载 `ReSilky-<version>-universal.dmg`（或 `.zip`）及 `SHA256SUMS.txt`，并与 Release 页面摘要交叉核验：
   ```bash
   shasum -a 256 -c --ignore-missing SHA256SUMS.txt
   ```
2. 将 `ReSilky.app` 拖入「应用程序（`/Applications`）」。
3. 首次打开若遇系统提示未识别开发者，请按 **macOS 官方三步放行流程**操作：
   - **第一步**：先双击打开一次 `ReSilky.app`，弹出「Apple 无法验证」提示时点击 **完成**（请勿点击「移到废纸篓」）。
   - **第二步**：打开 **系统设置 → 隐私与安全性**，向下滚动至 **安全性** 区域。
   - **第三步**：点击 `ReSilky.app` 旁的 **仍要打开**，并输入本机登录密码确认。
   - *（注：macOS 15 起右键「打开」已不再绕过拦截，且仅在完成第一步触发拦截后，「仍要打开」按钮才会显现。）*

> 说明：Homebrew Tap（`isfhy/homebrew-tap`）将在后续启用 Apple Developer ID 公证后提供。

---

## `resilky://` 生态唤起协议

`ReSilky` 免费开放 `resilky://` URL Scheme，供 Raycast、快捷指令或终端一键唤起。解析器会自动剥离 `auto`、`force`、`silent`、`kill` 等越权参数——**卡顿急救与上锁软件始终强制弹窗确认；常规批量轻刷默认弹窗确认，仅当用户在设置中开启快捷直出时可免二次确认**。

| URL 示例 | 行为说明 |
| :--- | :--- |
| `resilky://`、`resilky://open`、`resilky://home` 或 `resilky://overview` | 唤起主窗口并切换到概览页 |
| `resilky://targets` 或 `resilky://cleanup` | 跳转清理项列表 |
| `resilky://rescue` | 跳转卡顿急救页 |
| `resilky://logs` | 跳转操作记录页 |
| `resilky://settings` | 跳转设置页 |
| `resilky://status?subtab=overview\|protected\|logs` | 兼容别名：映射至概览 / 清理项（展开系统禁区）/ 操作记录 |
| `resilky://refresh?preset=safe` | 打开清理项并仅预选内置 `safe` 服务等待确认 |
| `resilky://refresh?targets=quicklook,dock` | 预选白名单内的指定目标等待确认 |
| `resilky://repair?target=finder` | 打开卡顿急救页并聚焦指定急救目标（如 `finder`、`control_center`、`system_ui_server`、`pboard`） |

---

## 工程结构与本地验证

```text
ReSilky/
├── Package.swift                 # SwiftPM 6.0 工程定义（macOS 14.0+，零第三方依赖）
├── Sources/
│   ├── ReSilkyCore/              # [GPL-3.0-only] 纯 Swift 安全内核（零 UI/WebKit 导入）
│   ├── ReSilkyPlatform/          # [GPL-3.0-only] libproc、SecCode、t0→t1 护栏、NSWorkspace
│   └── ReSilkyApp/               # [GPL-3.0-only] AppKit 宿主、菜单栏轻驻、WKWebView、ui.html
├── assets/                       # 品牌图标资产（AppIcon.icns 与 1024px 母版 PNG）
├── rules/                        # [MIT] 社区规则目录（Schema v2，只降权不提权）
├── tests/                        # Swift Testing 安全回归测试与包体门禁校验
└── scripts/                      # 双架构编译、DMG/ZIP 打包、隐私扫描与全量门禁脚本
```

本地一键运行全套自动化门禁（同时兼容完整 Xcode 与免 Xcode CLT 环境）：

```bash
# 提交级门禁（内核纯净度 + Swift Testing + 双架构编译 + 引擎自测 + 隐私扫描）
bash scripts/test_all.sh

# 发版级全量门禁（额外运行 50 轮 WebKit 开关窗与 <= 30 MB 轻驻压测）
bash scripts/test_all.sh --full

# 打包 Universal DMG + ZIP + SHA256SUMS.txt
bash scripts/package_dmg.sh
```

---

## 开源许可与商标声明

- **核心源码**（`Sources/`、`tests/`、`scripts/`）：[`GPL-3.0-only`](LICENSE)
- **规则目录**（`rules/`）：[`MIT License`](rules/LICENSE-MIT)
- **品牌与商标**：详见 [`TRADEMARKS.md`](TRADEMARKS.md)。`ReSilky` 名称、应用图标与 `com.isfhy.resilky` 标识归 **imFei (`@isfhy`)** 保留；任何衍生分发必须更改应用名称、图标与 Bundle ID。

## 参与贡献与安全反馈

- 为 `rules/builtin_rules.json` 新增或修正规则**无需签署 CLA**，请按 [`CONTRIBUTING.md`](CONTRIBUTING.md) 在实机核验签名后提交 PR。
- **核心引擎（`Sources/`、`tests/`、`scripts/`）采用免 CLA 的「仅收 Issue」策略**（不合并外部核心代码 PR）：如遇缺陷或异常线索，请通过 GitHub Issue 反馈复现与诊断信息，由维护者净室统一实现并在发行说明中正式署名致谢（详见 [`CONTRIBUTING.md`](CONTRIBUTING.md)）。
- 如发现安全漏洞，请勿公开发布 Issue，请按 [`SECURITY.md`](SECURITY.md) 通过 GitHub 私密安全通告联系。
