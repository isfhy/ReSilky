# Security Policy / 安全政策

**English** | [简体中文](#简体中文)

## English

### Supported Versions
Security fixes are provided for the latest `1.x` release targeting **macOS 14.0 Sonoma and newer** (`arm64` & `x86_64`).

### Reporting a Vulnerability
**Please do not report security vulnerabilities through public GitHub Issues, Discussions, or Pull Requests.**

Report vulnerabilities privately via **GitHub Private Security Advisories**:
- https://github.com/isfhy/ReSilky/security/advisories/new

Please include:
1. Affected component (e.g. `ReSilkyCore`, `ReSilkyPlatform`, `ReSilkyApp`, `rules/builtin_rules.json`, or `ReSilkyURLRouter`);
2. Reproduction steps or minimal proof-of-concept (without posting private hostnames or sensitive local command arguments);
3. Expected vs. actual security boundary behavior.

We aim to acknowledge new private reports within **72 hours** and coordinate disclosure once a verified fix is ready.

### High-Priority Security Scope
- Bypassing `HardcodedProtectionPolicy` (touching system-forbidden daemons, overriding primary apps via static rules, or sending force-kill signals to third-party apps);
- Bypassing pre-action live `(pid, uid, startTime, execPath)` + `SecCode` identity recheck, monotonic staleness checks, or pre-action/pre-reopen session validation;
- Defeating the Synology Drive four-factor Fail-Closed `OR` guardrails or touching `FinderHelper` / `FinderSync` / `FileProvider`;
- `WKWebView` bridge escapes, non-main-frame message injection, CSP weakening, or `innerHTML` introduction;
- `resilky://` URL Scheme parameter injection or bypassing manual confirmation;
- Leaking real hostnames, command-line arguments, or local filesystem identifiers in sanitized reports.

### Non-Vulnerabilities / Intended Design Boundaries
- `ReSilky` never requests `sudo`/root privileges, never invokes `purge`, and never deletes user caches or documents.
- `ReSilky` does not ship Gatekeeper-bypass scripts; unnotarized open-source builds rely exclusively on macOS System Settings (`Privacy & Security → Open Anyway`) or local source builds.

---

## 简体中文

### 支持版本
安全修复面向当前最新的 `1.x` 发布分支，支持 **macOS 14.0 Sonoma 及以上系统**（`arm64` + `x86_64` Universal）。

### 漏洞私密上报方式
**请勿通过公开的 GitHub Issue、Discussion 或 Pull Request 披露安全漏洞。**

请通过 **GitHub Private Security Advisories（私密安全通告）** 提交：
- https://github.com/isfhy/ReSilky/security/advisories/new

提交时请尽量附带：
1. 受影响模块（如 `ReSilkyCore`、`ReSilkyPlatform`、`ReSilkyApp`、`rules/builtin_rules.json` 或 `ReSilkyURLRouter`）；
2. 复现步骤或最小验证用例（请先剔除真实主机名或私密命令行参数）；
3. 预期安全边界与实际偏差。

我们通常会在 **72 小时内** 响应确认，并在验证修复就绪后协调公开披露。

### 重点关注的安全边界
- 绕过 `HardcodedProtectionPolicy`（触碰系统绝对禁区、通过静态规则覆写主力软件或向第三方软件发送强杀信号）；
- 绕过执行前即时 `(pid, uid, startTime, execPath)` 与 `SecCode` 三层身份复核、单调耗时上限校验，或动作/重开前实时会话复验；
- 破坏 Synology Drive 四重 Fail-Closed `OR` 护栏，或触碰 `FinderHelper` / `FinderSync` / `FileProvider`；
- `WKWebView` 消息桥接越权、非主框架消息注入、离线 CSP 削弱或引入 `innerHTML`；
- `resilky://` URL Scheme 注入并绕过人工确认弹窗；
- 脱敏体检报告或自测输出意外泄露真实主机名或敏感命令行参数。

### 明确的非漏洞设计边界
- `ReSilky` 绝不索要 `sudo`/root 权限，绝不调用 `purge`，绝不清理用户文档或磁盘缓存。
- `ReSilky` 不提供任何绕过 Gatekeeper 的脚本；免证书开源版本仅使用 macOS 官方「系统设置 → 隐私与安全性 → 仍要打开」或本地源码自建。
