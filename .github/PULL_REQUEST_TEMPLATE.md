## Summary / 变更说明

<!-- Briefly describe what this PR changes and why. -->

## Change Type / 变更类型

- [ ] Rules catalog update (`rules/builtin_rules.json` + synced mirror `Sources/ReSilkyApp/Resources/builtin_rules.json` — MIT, no CLA required)
- [ ] Documentation typo / translation fix (`README*`, `CONTRIBUTING.md`, etc.)

> **Core Engine Policy (`Sources/`, `tests/`, `scripts/`, `Package.swift`)**: To preserve strict process-safety invariants and clean single-author copyright stewardship across `ReSilky` (`GPL-3.0-only`) without imposing CLAs, we follow an **Issue-First Policy** and do not merge external code PRs into core engine files (`Sources/ReSilkyApp/Resources/builtin_rules.json` synced directly from `rules/builtin_rules.json` is explicitly exempt when submitting a `rules/` PR). Please open an Issue (or a private advisory via `SECURITY.md`) with reproduction steps and diagnostic findings instead — all verified reports are credited in official release notes! / 核心引擎文件遵循「仅收 Issue、维护者统一净室实现」策略（免除 CLA 摩擦；随 `rules/` PR 同步更新的 `Sources/ReSilkyApp/Resources/builtin_rules.json` 镜像明确豁免），请提交 Issue 反馈现象与复现线索（勿贴大段补丁代码），有效报告者均列入发行致谢。

## Safety & Verification Checklist / 安全与门禁核对

- [ ] Ran `bash scripts/test_all.sh` locally and verified all gates pass (`ALL_GATES_PASSED`)
- [ ] Zero `sudo`, `pkill`, `killall`, or command-line substring matching introduced
- [ ] `ReSilkyCore` contains zero `AppKit`, `Cocoa`, `WebKit`, or `ServiceManagement` imports
- [ ] UI keeps strict offline CSP (`default-src 'none'`), zero external URLs, and zero `innerHTML`
- [ ] Universal `.app` logical size stays `<= 3,000,000 B` (`2,500,000 B` soft warning)

## For `rules/` Contributions (MIT · No CLA) / 规则贡献核对

- [ ] Verified `bundleId`, `teamId`, and `relExec` against a real macOS installation (`codesign -dv --verbose=4`)
- [ ] Target is NOT a browser, IM app, AI client, IDE/terminal, note app, media player, File Provider cloud drive, or macOS core daemon
- [ ] Added/updated `zh-Hans`, `zh-Hant`, and `en` descriptions accurately

## Contributor Origin Confirmation (DCO) / 原创与授权确认

> **Never pre-checked; please confirm manually before submitting.**

- [ ] **DCO Sign-off (`Signed-off-by`)**: I certify that I wrote or otherwise have the legal right to submit this contribution under its applicable license (`MIT` for `rules/`, or `MIT` / `CC0-1.0` for minor documentation fixes).
