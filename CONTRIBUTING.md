# Contributing to ReSilky / 参与贡献指南

**English** | [简体中文](#简体中文)

Thank you for helping make `ReSilky` safer and more reliable for macOS users!  
We separate **Rules (`rules/`, MIT)** from **Core Code (`Sources/`, GPL-3.0-only)** so community rule PRs have near-zero friction while keeping the execution engine strictly verifiable.

---

## English

### 1. Contributing Rules (`rules/builtin_rules.json` · MIT, No CLA Required)

The `rules/` directory is licensed under the [`MIT License`](rules/LICENSE-MIT). Contributing new app definitions or fixing bundle metadata **does not require signing any CLA**.

Before submitting a rule PR, verify every identifier on a **real macOS installation** of that app (never guess or fabricate `teamId` values):

```bash
# 1. Inspect Bundle ID
defaults read "/Applications/YourApp.app/Contents/Info.plist" CFBundleIdentifier

# 2. Inspect TeamIdentifier and Signing Identifier
codesign -dv --verbose=4 "/Applications/YourApp.app" 2>&1 | grep -E "Identifier=|TeamIdentifier=|Authority="

# 3. Verify the exact relative executable path inside the .app bundle
ls -la "/Applications/YourApp.app/Contents/MacOS/"
```

**Strict Rule Constraints (Schema v2 — De-escalation Only):**
- **Never** submit rules for browsers, messaging apps, AI clients, IDEs, terminals, media players, note-taking apps, File Provider cloud drives, or macOS core daemons — `HardcodedProtectionPolicy` in `ReSilkyCore` enforces compiled system protections and blocks static rules from overriding primary apps.
- **Never** add arbitrary filesystem paths, wildcard suffixes, or force-kill flags. Stateful apps may only use `gracefulQuitAndReopen`.
- Include trilingual (`zh-Hans`, `zh-Hant`, `en`) descriptions with accurate impact notes.
- Run `bash scripts/build.sh` (or sync `Sources/ReSilkyApp/Resources/builtin_rules.json` from `rules/builtin_rules.json`) and then run `bash scripts/test_all.sh` locally to verify `builtin_rules.json` schema parity and byte checks. **Note**: Updating the synchronized mirror file `Sources/ReSilkyApp/Resources/builtin_rules.json` alongside a `rules/` PR is explicitly exempt from the `Sources/` Issue-First restriction, and local/CI rule-count assertions dynamically read `rules/builtin_rules.json` (no edits to `tests/` or `scripts/` are needed when adding a rule).

---

### 2. Core Engine Policy, Guardrails & Local Verification (`Sources/`, `tests/`, `scripts/` · GPL-3.0-only — Issue-First)

To uphold live-process safety guarantees and maintain clean single-author copyright stewardship across `ReSilky` (`GPL-3.0-only`) without asking contributors to sign CLAs or grant additional licensing terms, we follow an **Issue-First Policy** and do not merge external code PRs into `Sources/`, `tests/`, `scripts/`, or `Package.swift`.

- If you find a bug, edge case, or safety issue, please open a **GitHub Issue** (or a private advisory via [`SECURITY.md`](SECURITY.md)) describing your macOS version, affected target, reproduction steps, and root-cause findings — please avoid pasting large ready-made code patches so maintainer clean-room implementation stays unambiguous.
- Every verified bug report or root-cause analysis is formally credited in our official release notes!

#### Engineering Guardrails
1. **Zero privilege escalation**: Strictly current user UID (`getuid()`); never request `sudo`, `pkill`, `killall`, or argv substring matching.
2. **Three-tier layer isolation**: `Sources/ReSilkyCore` must remain pure Swift with **zero** imports of `AppKit`, `Cocoa`, `WebKit`, or `ServiceManagement`.
3. **Fail-Closed safety & honest reporting**: Identity verification (`proc_pidpath` + `proc_bsdinfo` + `SecCode`) must run right before action; stateful apps use `NSRunningApplication.terminate()` only; UI must stay offline CSP with zero `innerHTML`.
4. **Hard budgets**:
   - Universal `.app` (`arm64 + x86_64`, `macOS 14.0+`) total logical bytes **≤ 3,000,000 B** (`2,500,000 B` soft warning)
   - `AppIcon.icns` **≤ 500,000 B**
   - Menu bar residency host `phys_footprint` **≤ 30 MB (30,000,000 B)** with **0** residual WebKit `WebContent` processes after window close.

#### Local Verification (Works with Xcode or Xcode Command Line Tools)
```bash
# Standard submission gates (Core purity + Swift Testing + Universal build + engine selftest + privacy scan)
bash scripts/test_all.sh

# Full release gates (adds 50-round WebKit lifecycle & footprint stress test)
bash scripts/test_all.sh --full
```

#### DCO for Rule & Documentation PRs (No CLA)
When submitting `rules/` updates or minor documentation fixes, the Pull Request template asks you to manually check (never pre-checked) the **Developer Certificate of Origin (DCO)** box, confirming that you wrote or otherwise have the right to submit the change under `MIT` (`rules/`) or `MIT` / `CC0-1.0` (documentation).

---

## 简体中文

感谢你帮助 `ReSilky` 变得更安全、更好用！  
本仓库将**规则目录（`rules/`，MIT 协议）**与**核心代码（`Sources/`，GPL-3.0-only）**明确分离，使软件规则适配 PR 保持零 CLA 摩擦，同时确保执行内核具备最高安全审计标准。

### 1. 贡献软件规则（`rules/builtin_rules.json` · MIT，免签 CLA）

`rules/` 目录采用 [`MIT License`](rules/LICENSE-MIT)。新增或修正规则**无需签署任何 CLA**。

提交规则 PR 前，必须在**真实安装该软件的 macOS 实机**上核验以下全部字段（严禁编造或猜测 `teamId`）：

```bash
# 1. 查看真实 Bundle ID
defaults read "/Applications/YourApp.app/Contents/Info.plist" CFBundleIdentifier

# 2. 查看 TeamIdentifier 与 Signing Identifier
codesign -dv --verbose=4 "/Applications/YourApp.app" 2>&1 | grep -E "Identifier=|TeamIdentifier=|Authority="

# 3. 核对 .app 内部精确相对可执行文件路径
ls -la "/Applications/YourApp.app/Contents/MacOS/"
```

**规则硬约束（Schema v2 · 只降权不提权）：**
- **严禁**提交浏览器、即时通讯、AI 客户端、IDE、终端、影音播放器、笔记软件、File Provider 网盘或系统核心守护进程——`ReSilkyCore` 中的 `HardcodedProtectionPolicy` 已在编译期硬锁系统绝对禁区，并禁止静态规则覆写主力工作软件；
- **严禁**包含任意磁盘路径、宽泛后缀匹配或强杀字段；有状态应用仅允许 `gracefulQuitAndReopen`；
- 请补齐简体中文（`zh-Hans`）、繁体中文（`zh-Hant`）与英文（`en`）文案及准确的影响提示；
- 提交前先运行 `bash scripts/build.sh`（或将 `rules/builtin_rules.json` 同步到 `Sources/ReSilkyApp/Resources/builtin_rules.json`），再运行 `bash scripts/test_all.sh` 确保规则哈希同步与 Schema 校验全绿。**说明**：随 `rules/` 规则 PR 同步更新镜像副本 `Sources/ReSilkyApp/Resources/builtin_rules.json` 明确豁免于 `Sources/` 的 Issue-First 限制；测试与门禁脚本会自动动态读取 `rules/builtin_rules.json` 的规则条目数，新增规则无需改动 `tests/` 或 `scripts/`。

### 2. 核心引擎策略、工程红线与本地验证（`Sources/`、`tests/`、`scripts/` · GPL-3.0-only —— 仅收 Issue 统一实现）

为守住实时进程操作的最高安全确定性，并在不向社区增设任何 CLA 摩擦的前提下保持 `ReSilky`（`GPL-3.0-only`）清晰统一的单一作者维护与版权边界，核心引擎代码（`Sources/`、`tests/`、`scripts/`、`Package.swift`）采取 **「仅收 Issue、由维护者统一净室实现」** 策略，原则上不直接合并外部源码 PR：

- 如发现故障、兼容性问题或安全边界缺陷，欢迎直接提交 **GitHub Issue**（安全漏洞请走 [`SECURITY.md`](SECURITY.md) 私密通告），附上 macOS 版本、复现步骤与现象/根因线索即可——**请尽量避免直接贴入大段现成补丁代码**，以便维护者保持清晰的净室重构与实现记录；
- 每一份有效问题报告与排障定位，均会在对应版本 Release Notes 中正式署名致谢！

#### 工程红线
1. **零提权零盲杀**：严格限定当前用户态（`getuid()`），严禁 `sudo`、`pkill`、`killall` 或命令行参数子串匹配；
2. **三层隔离**：`Sources/ReSilkyCore` 必须保持纯 Swift，**严禁**导入 `AppKit`、`Cocoa`、`WebKit` 或 `ServiceManagement`；
3. **Fail-Closed 与诚实呈现**：执行前必须经过即时三元组、签名与单调时效复核，并在发送动作与重开前实时复验会话；有状态应用仅用 `NSRunningApplication.terminate()`；UI 保持离线严格 CSP 与零 `innerHTML`；
4. **刚性预算**：Universal 双架构整包逻辑字节 **≤ 3,000,000 B**（`2,500,000 B` 软警报）、图标 **≤ 500,000 B**、关窗轻驻 `phys_footprint` **≤ 30 MB（30,000,000 B）** 且零残留 WebKit `WebContent` 渲染进程。

#### 本地全量验证（兼容完整 Xcode 与免 Xcode CLT）
```bash
# 提交级全套门禁（内核纯净度 + 单元测试 + 双架构打包 + 引擎自测 + 隐私合规扫描）
bash scripts/test_all.sh

# 发版级全套门禁（额外包含 50 轮 WebKit 开关窗与内存驻留压测）
bash scripts/test_all.sh --full
```

#### 规则与文档勘误 PR 的原创确认（DCO，无 CLA）
提交 `rules/` 软件规则或文档勘误 PR 时，请在 PR 模板中**手动勾选**（绝不默认预勾选）DCO 来源声明，确认该提交为本人原创或有权依据对应协议（`rules/` 适用 `MIT`，文档勘误适用 `MIT` / `CC0-1.0`）合入。
