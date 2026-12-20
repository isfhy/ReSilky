// SPDX-License-Identifier: GPL-3.0-only

import CoreGraphics
import Foundation
import Testing
@testable import ReSilkyCore
@testable import ReSilkyPlatform

private final class SwitchingInputGuardrailProbe: GuardrailProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [InputWindowProbeResult]
    private var callIndex = 0

    init(results: [InputWindowProbeResult]) {
        self.results = results
    }

    var totalCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return callIndex
    }

    func statSynologyDaemonLog() -> SynologyLogStat {
        .missing
    }

    func hasVisibleInputMethodWindow(bundleId: String) -> Bool {
        probeVisibleInputMethodWindow(bundleId: bundleId) != .clear
    }

    func probeVisibleInputMethodWindow(bundleId: String) -> InputWindowProbeResult {
        lock.lock()
        defer { lock.unlock() }
        guard !results.isEmpty else { return .clear }
        let idx = min(callIndex, results.count - 1)
        callIndex += 1
        return results[idx]
    }
}

private final class CallbackInputGuardrailProbe: GuardrailProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [InputWindowProbeResult]
    private var callbacks: [Int: @Sendable () -> Void]
    private var callIndex = 0

    init(
        results: [InputWindowProbeResult],
        callbacks: [Int: @Sendable () -> Void] = [:]
    ) {
        self.results = results
        self.callbacks = callbacks
    }

    var totalCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return callIndex
    }

    func statSynologyDaemonLog() -> SynologyLogStat {
        .missing
    }

    func hasVisibleInputMethodWindow(bundleId: String) -> Bool {
        probeVisibleInputMethodWindow(bundleId: bundleId) != .clear
    }

    func probeVisibleInputMethodWindow(bundleId: String) -> InputWindowProbeResult {
        let idx: Int
        let result: InputWindowProbeResult
        let cb: (@Sendable () -> Void)?
        lock.lock()
        idx = callIndex
        result = results.isEmpty ? .clear : results[min(idx, results.count - 1)]
        cb = callbacks[idx]
        callIndex += 1
        lock.unlock()
        cb?()
        return result
    }
}

@Suite("统一选择引擎、外部预选隔离与输入法窗口归属护栏")
struct SelectionAndGuardrailTests {
    private static func makeTarget(
        id: String,
        tier: RuleTier = .safe,
        bundleID: String? = nil,
        defaultChecked: Bool = true,
        running: Bool = true,
        rssMiB: Double = 80.0,
        hasMultiCopyConflict: Bool = false
    ) -> TargetSnapshot {
        let label = RuleI18nEntry(name: id, subtitle: "", impactNote: "")
        return TargetSnapshot(
            id: id,
            tier: tier,
            sourceKind: tier == .optional ? .dynamicApp : .verifiedRule,
            hasDedicatedGuardrail: false,
            bundleIdentifier: bundleID,
            defaultChecked: defaultChecked,
            alwaysShow: true,
            installed: true,
            running: running,
            rssMiB: rssMiB,
            processCount: running ? 1 : 0,
            boundBundleURL: nil,
            hasMultiCopyConflict: hasMultiCopyConflict,
            i18nZh: label,
            i18nZhHant: label,
            i18nEn: label
        )
    }

    @Test("默认勾选严格尊重 defaultChecked、显式空选、降级迁移与禁用列表")
    func tier1SelectionRespectsDefaultsAndMigrations() {
        let targets: [TargetSnapshot] = [
            Self.makeTarget(id: "quicklook", bundleID: "com.apple.quicklook.ThumbnailsAgent", defaultChecked: true, rssMiB: 100),
            Self.makeTarget(id: "applespell", bundleID: "com.apple.AppleSpell", defaultChecked: true, rssMiB: 50),
            Self.makeTarget(id: "notification_center", bundleID: "com.apple.notificationcenterui", defaultChecked: true, rssMiB: 60),
            Self.makeTarget(id: "dock", bundleID: "com.apple.dock", defaultChecked: true, rssMiB: 90),
            Self.makeTarget(id: "sogou_input", bundleID: "com.sogou.inputmethod.sogou", defaultChecked: false, rssMiB: 140),
            Self.makeTarget(id: "apple_scim", bundleID: "com.apple.SCIM-Container", defaultChecked: false, rssMiB: 70),
            Self.makeTarget(id: "dyn_editor", tier: .optional, bundleID: "com.example.editor", defaultChecked: false, rssMiB: 200)
        ]

        // 1. New user with both IMEs defaultChecked=false selects exactly 4
        let freshPrefs = TargetSelectionPreferences(
            rememberSelection: true,
            includeDockInDefaultSafe: true,
            hasSavedSelection: false
        )
        let fresh = TargetSelectionResolver.resolveTier1Selection(targets: targets, preferences: freshPrefs)
        #expect(fresh.selectedTargetIDs == ["quicklook", "applespell", "notification_center", "dock"])
        #expect(fresh.selectedTotalRSSMiB == 300.0)

        // 2. Saved empty selection stays empty
        let emptySavedPrefs = TargetSelectionPreferences(
            rememberSelection: true,
            includeDockInDefaultSafe: true,
            hasSavedSelection: true,
            savedSelectedTargetIDs: []
        )
        let emptyRes = TargetSelectionResolver.resolveTier1Selection(targets: targets, preferences: emptySavedPrefs)
        #expect(emptyRes.selectedTargetIDs.isEmpty)

        // 3. Downgraded rule is dropped from legacy saved selection unless explicitly included
        let downgradedPrefs = TargetSelectionPreferences(
            rememberSelection: true,
            includeDockInDefaultSafe: false,
            hasSavedSelection: true,
            savedSelectedTargetIDs: ["quicklook", "dock", "sogou_input", "apple_scim", "dyn_editor"],
            explicitIncludedTargetIDs: ["apple_scim"],
            tier1CustomKeys: ["com.example.editor"],
            tier1BatchActions: ["com.example.editor": "restart"],
            disabledRuleIDs: []
        )
        let migrated = TargetSelectionResolver.resolveTier1Selection(targets: targets, preferences: downgradedPrefs)
        #expect(migrated.selectedTargetIDs == ["quicklook", "apple_scim", "dyn_editor"])
        #expect(migrated.batchActionOverrides["dyn_editor"] == "restart")

        // 4. Emergency disabledRuleIDs excludes target from both selection and batch sanitization
        var disabledPrefs = freshPrefs
        disabledPrefs.disabledRuleIDs = ["quicklook"]
        let disabledSel = TargetSelectionResolver.resolveTier1Selection(targets: targets, preferences: disabledPrefs)
        #expect(!disabledSel.selectedTargetIDs.contains("quicklook"))
        let sanitized = TargetSelectionResolver.sanitizeBatchSubmission(
            ids: ["quicklook", "applespell", "dock", "finder"],
            targets: targets + [Self.makeTarget(id: "finder", tier: .repair, defaultChecked: false)],
            preferences: disabledPrefs
        )
        #expect(sanitized == ["applespell", "dock"])
    }

    @Test("外部预选隔离：显式目标全失效不扩大范围，Dock 关闭仅聚焦，presetSafe 遵循 defaultChecked")
    func externalPreselectionDoesNotWidenScope() {
        let targets: [TargetSnapshot] = [
            Self.makeTarget(id: "quicklook", defaultChecked: true),
            Self.makeTarget(id: "dock", defaultChecked: true),
            Self.makeTarget(id: "sogou_input", defaultChecked: false)
        ]
        let prefsDockOff = TargetSelectionPreferences(
            rememberSelection: true,
            includeDockInDefaultSafe: false,
            hasSavedSelection: true,
            savedSelectedTargetIDs: []
        )

        // Explicit invalid target must NOT expand to safe preset
        let invalidExplicit = TargetSelectionResolver.resolveExternalPreselection(
            targets: targets,
            presetSafe: true,
            requestedTargetIDs: ["nonexistent_target"],
            hadExplicitTargets: true,
            preferences: prefsDockOff
        )
        #expect(invalidExplicit.selectedTargetIDs.isEmpty)
        #expect(invalidExplicit.focusedTargetID == nil)

        // Explicit dock when dock toggle is off focuses dock instead of selecting it
        let dockFocus = TargetSelectionResolver.resolveExternalPreselection(
            targets: targets,
            presetSafe: false,
            requestedTargetIDs: ["dock"],
            hadExplicitTargets: true,
            preferences: prefsDockOff
        )
        #expect(dockFocus.selectedTargetIDs.isEmpty)
        #expect(dockFocus.focusedTargetID == "dock")

        // presetSafe respects defaultChecked and Dock toggle
        let preset = TargetSelectionResolver.resolveExternalPreselection(
            targets: targets,
            presetSafe: true,
            requestedTargetIDs: [],
            hadExplicitTargets: false,
            preferences: prefsDockOff
        )
        #expect(preset.selectedTargetIDs == ["quicklook"])
    }

    @Test("GuardrailProbe 同 UID 过滤、最外层 .app 子组件匹配与读取失败 Fail-Closed")
    func guardrailProbeWindowOwnership() {
        func makeWin(pid: Int32, layer: Int = 0, w: Double = 180, h: Double = 100) -> [String: Any] {
            [
                kCGWindowOwnerPID as String: pid,
                kCGWindowLayer as String: layer,
                kCGWindowIsOnscreen as String: true,
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: ["Width": w, "Height": h]
            ]
        }

        // Cross-UID and exited windows do not cause false positives
        let crossUIDResult = GuardrailProbe.evaluateWindowOwnership(
            entries: [makeWin(pid: 100), makeWin(pid: 101)],
            bundleId: "com.sogou.inputmethod.sogou",
            currentUID: 501,
            inspectOwner: { pid in pid == 100 ? .otherUID : .exited },
            lookupBundles: { _ in .noBundle }
        )
        #expect(crossUIDResult == .clear)

        // Same-UID unreadable owner fails closed
        let unreadableResult = GuardrailProbe.evaluateWindowOwnership(
            entries: [makeWin(pid: 200)],
            bundleId: "com.sogou.inputmethod.sogou",
            currentUID: 501,
            inspectOwner: { _ in .unreadable },
            lookupBundles: { _ in .noBundle }
        )
        #expect(unreadableResult == .unavailable)

        // Same-UID helper inside outer IME .app matches outer bundle ID
        let helperMatch = GuardrailProbe.evaluateWindowOwnership(
            entries: [makeWin(pid: 300)],
            bundleId: "com.sogou.inputmethod.sogou",
            currentUID: 501,
            inspectOwner: { _ in .sameUID(execPath: "/Library/Input Methods/SogouInput.app/Contents/XPCServices/CandidateHelper.xpc/Contents/MacOS/CandidateHelper") },
            lookupBundles: { _ in .matched(["com.sogou.candidate.helper", "com.sogou.inputmethod.sogou"]) }
        )
        #expect(helperMatch == .visibleWindow)

        // Same-UID unreadable Info.plist fails closed
        let unreadablePlist = GuardrailProbe.evaluateWindowOwnership(
            entries: [makeWin(pid: 301)],
            bundleId: "com.sogou.inputmethod.sogou",
            currentUID: 501,
            inspectOwner: { _ in .sameUID(execPath: "/Applications/Mystery.app/Contents/MacOS/Mystery") },
            lookupBundles: { _ in .unreadable }
        )
        #expect(unreadablePlist == .unavailable)
    }

    @Test("Apple 平台输入法备用 SIGINT 前二次复核窗口护栏，变为活跃或不可读时中止中断")
    func fallbackInterruptRechecksInputWindowGuard() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()
        let scimRule = try #require(catalog.targets.first(where: { $0.id == "apple_scim" }))
        let scimPath = try #require(scimRule.identity.processes.first?.exactSystemPath)
        let scimSig = CodeSignatureInfo(
            isValid: true,
            isApplePlatform: true,
            signingIdentifier: "com.apple.SCIM-Container",
            teamIdentifier: nil
        )
        let scimProc = ProcessIdentity(
            pid: 5500,
            ppid: 1,
            uid: 501,
            startTimeSec: 2000,
            startTimeUsec: 11,
            execPath: scimPath,
            bundleURL: URL(fileURLWithPath: "/System/Library/Input Methods/SCIM.app"),
            bundleIdentifier: "com.apple.SCIM-Container",
            signature: scimSig,
            rusage: TestFixtures.rusage(pid: 5500, startSec: 2000, startUsec: 11, rssMiB: 95)
        )

        let inspector = MockProcessInspector(userProcesses: [scimProc])
        let sigVerifier = MockCodeSignatureVerifier()
        sigVerifier.setRunningSignature(pid: 5500, info: scimSig)

        let probe = SwitchingInputGuardrailProbe(results: [.clear, .visibleWindow])
        let spy = SpyActionController()
        spy.setAlive(scimProc, alive: true)
        spy.setIgnoringSigterm(pid: 5500, ignoring: true)

        let executor = SafeExecutor(
            catalog: catalog,
            processInspector: inspector,
            signatureVerifier: sigVerifier,
            guardrailProbe: probe,
            actionController: spy,
            appDiscovery: MockAppDiscovery(),
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: MockClock()
        )

        _ = await executor.captureSnapshot(windowGeneration: 1)
        let plan = try await executor.preparePlan(
            selectedTargetIDs: ["apple_scim"],
            windowGeneration: 1,
            sourceIsMainFrame: true
        ).get()
        let report = await executor.executePlan(
            tokenID: plan.token.id,
            windowGeneration: 1,
            sourceIsMainFrame: true
        )

        let sigintCount = spy.sigintPIDs.count
        let outcome = report.steps.first?.outcome
        let probeCalls = probe.totalCalls
        #expect(sigintCount == 0)
        #expect(probeCalls >= 2)
        #expect(outcome == .skipped(.activeInputWindowVisible))
    }

    @Test("P0-1 回归：二次输入法窗口探测期间发生锁屏、用户切换、退出、换启动时间、签变或超时均中止 SIGINT，正常对照与搜狗边界正确")
    func fallbackInterruptFinalRecheckAfterWindowProbe() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()
        let scimRule = try #require(catalog.targets.first(where: { $0.id == "apple_scim" }))
        let scimPath = try #require(scimRule.identity.processes.first?.exactSystemPath)
        let scimSig = CodeSignatureInfo(
            isValid: true,
            isApplePlatform: true,
            signingIdentifier: "com.apple.SCIM-Container",
            teamIdentifier: nil
        )
        let scimProc = ProcessIdentity(
            pid: 5501,
            ppid: 1,
            uid: 501,
            startTimeSec: 2000,
            startTimeUsec: 11,
            execPath: scimPath,
            bundleURL: URL(fileURLWithPath: "/System/Library/Input Methods/SCIM.app"),
            bundleIdentifier: "com.apple.SCIM-Container",
            signature: scimSig,
            rusage: TestFixtures.rusage(pid: 5501, startSec: 2000, startUsec: 11, rssMiB: 95)
        )

        func runScenario(
            secondProbeResult: InputWindowProbeResult,
            mutateDuringSecondProbe: @escaping @Sendable (MockProcessInspector, MockCodeSignatureVerifier, MockSessionChecker, MockClock) -> Void
        ) async throws -> (sigintCount: Int, outcome: StepOutcome?) {
            let inspector = MockProcessInspector(userProcesses: [scimProc])
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 5501, info: scimSig)
            let session = MockSessionChecker()
            let clock = MockClock()
            let probe = CallbackInputGuardrailProbe(
                results: [.clear, secondProbeResult],
                callbacks: [
                    1: { mutateDuringSecondProbe(inspector, sigVerifier, session, clock) }
                ]
            )
            let spy = SpyActionController()
            spy.setAlive(scimProc, alive: true)
            spy.setIgnoringSigterm(pid: 5501, ignoring: true)
            let executor = SafeExecutor(
                catalog: catalog,
                processInspector: inspector,
                signatureVerifier: sigVerifier,
                guardrailProbe: probe,
                actionController: spy,
                appDiscovery: MockAppDiscovery(),
                sessionChecker: session,
                metricsCollector: MockMetricsCollector(),
                clock: clock
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(
                selectedTargetIDs: ["apple_scim"],
                windowGeneration: 1,
                sourceIsMainFrame: true
            ).get()
            let report = await executor.executePlan(
                tokenID: plan.token.id,
                windowGeneration: 1,
                sourceIsMainFrame: true
            )
            return (spy.sigintPIDs.count, report.steps.first?.outcome)
        }

        // 1. Visible window during second probe
        let sVisible = try await runScenario(secondProbeResult: .visibleWindow) { _, _, _, _ in }
        #expect(sVisible.sigintCount == 0)

        // 2. Unavailable probe result
        let sUnavail = try await runScenario(secondProbeResult: .unavailable) { _, _, _, _ in }
        #expect(sUnavail.sigintCount == 0)

        // 3. Screen locked before probe returns .clear
        let sLocked = try await runScenario(secondProbeResult: .clear) { _, _, session, _ in
            session.setState(SystemSessionState(callerUID: 501, consoleSessionID: 1, isScreenLocked: true, wakeEpoch: 1))
        }
        #expect(sLocked.sigintCount == 0)

        // 4. Console user switched before probe returns .clear
        let sSwitched = try await runScenario(secondProbeResult: .clear) { _, _, session, _ in
            session.setState(SystemSessionState(callerUID: 501, consoleSessionID: 2, isScreenLocked: false, wakeEpoch: 1))
        }
        #expect(sSwitched.sigintCount == 0)

        // 5. Original process exited before probe returns .clear
        let sExited = try await runScenario(secondProbeResult: .clear) { inspector, _, _, _ in
            inspector.setUserProcesses([])
        }
        #expect(sExited.sigintCount == 0)

        // 6. Same PID replaced with different start time
        let sReused = try await runScenario(secondProbeResult: .clear) { inspector, _, _, _ in
            let replaced = ProcessIdentity(
                pid: 5501,
                ppid: 1,
                uid: 501,
                startTimeSec: 2001,
                startTimeUsec: 99,
                execPath: scimPath,
                bundleURL: scimProc.bundleURL,
                bundleIdentifier: scimProc.bundleIdentifier,
                signature: scimSig,
                rusage: scimProc.rusage
            )
            inspector.setUserProcesses([replaced])
        }
        #expect(sReused.sigintCount == 0)

        // 7. Code signature changed before probe returns .clear
        let sSigChanged = try await runScenario(secondProbeResult: .clear) { _, sigVerifier, _, _ in
            sigVerifier.setRunningSignature(
                pid: 5501,
                info: CodeSignatureInfo(isValid: false, isApplePlatform: false, signingIdentifier: "com.evil", teamIdentifier: "BAD")
            )
        }
        #expect(sSigChanged.sigintCount == 0)

        // 8. Monotonic clock advances 0.30s (> 0.25s cap)
        let sTimeout = try await runScenario(secondProbeResult: .clear) { _, _, _, clock in
            clock.advanceMonotonicOnly(by: 0.30)
        }
        #expect(sTimeout.sigintCount == 0)

        // 9. Clean control still fires exactly 1 SIGINT
        let sControl = try await runScenario(secondProbeResult: .clear) { _, _, _, _ in }
        #expect(sControl.sigintCount == 1)

        // 10. Sogou (non-Apple) must never enter Apple SIGINT fallback path
        let sogouRule = try #require(catalog.targets.first(where: { $0.id == "sogou_input" }))
        let sogouBundle = URL(fileURLWithPath: "/Library/Input Methods/SogouInput.app")
        let sogouExec = sogouBundle.appendingPathComponent("Contents/MacOS/SogouInput").path
        let sogouSig = CodeSignatureInfo(
            isValid: true,
            isApplePlatform: false,
            signingIdentifier: "com.sogou.inputmethod.sogou",
            teamIdentifier: sogouRule.identity.teamId
        )
        let sogouProc = ProcessIdentity(
            pid: 5600,
            ppid: 1,
            uid: 501,
            startTimeSec: 2100,
            startTimeUsec: 5,
            execPath: sogouExec,
            bundleURL: sogouBundle,
            bundleIdentifier: "com.sogou.inputmethod.sogou",
            signature: sogouSig,
            rusage: TestFixtures.rusage(pid: 5600, startSec: 2100, startUsec: 5, rssMiB: 120)
        )
        let sgInspector = MockProcessInspector(userProcesses: [sogouProc])
        let sgSig = MockCodeSignatureVerifier()
        sgSig.setRunningSignature(pid: 5600, info: sogouSig)
        sgSig.setDiskSignature(url: sogouBundle, info: sogouSig)
        let sgDisc = MockAppDiscovery()
        sgDisc.setInstalledURLs([sogouBundle], forBundleIdentifier: "com.sogou.inputmethod.sogou")
        let sgSpy = SpyActionController()
        sgSpy.setAlive(sogouProc, alive: true)
        sgSpy.setIgnoringSigterm(pid: 5600, ignoring: true)
        let sgExec = SafeExecutor(
            catalog: catalog,
            processInspector: sgInspector,
            signatureVerifier: sgSig,
            guardrailProbe: MockGuardrailProbe(),
            actionController: sgSpy,
            appDiscovery: sgDisc,
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: MockClock()
        )
        _ = await sgExec.captureSnapshot(windowGeneration: 1)
        let sgPlan = try await sgExec.preparePlan(selectedTargetIDs: ["sogou_input"], windowGeneration: 1, sourceIsMainFrame: true).get()
        _ = await sgExec.executePlan(tokenID: sgPlan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
        #expect(sgSpy.sigintPIDs.isEmpty)
    }

    @Test("P0-4 回归：内置规则准备计划时拒绝换绑同路径替代实例（6101 -> 6102）")
    func builtinRulePlanRejectsReplacementInstance() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()
        let ishotRule = try #require(catalog.targets.first(where: { $0.id == "ishot" }))
        let bundleURL = URL(fileURLWithPath: "/Applications/iShot.app")
        let execPath = bundleURL.appendingPathComponent("Contents/MacOS/iShot").path
        let sig = CodeSignatureInfo(
            isValid: true,
            isApplePlatform: false,
            signingIdentifier: ishotRule.identity.bundleId,
            teamIdentifier: ishotRule.identity.teamId
        )
        let proc6101 = ProcessIdentity(
            pid: 6101,
            ppid: 1,
            uid: 501,
            startTimeSec: 3000,
            startTimeUsec: 1,
            execPath: execPath,
            bundleURL: bundleURL,
            bundleIdentifier: ishotRule.identity.bundleId,
            signature: sig,
            rusage: TestFixtures.rusage(pid: 6101, startSec: 3000, startUsec: 1, rssMiB: 120)
        )
        let proc6102 = ProcessIdentity(
            pid: 6102,
            ppid: 1,
            uid: 501,
            startTimeSec: 3050,
            startTimeUsec: 2,
            execPath: execPath,
            bundleURL: bundleURL,
            bundleIdentifier: ishotRule.identity.bundleId,
            signature: sig,
            rusage: TestFixtures.rusage(pid: 6102, startSec: 3050, startUsec: 2, rssMiB: 125)
        )
        let inspector = MockProcessInspector(userProcesses: [proc6101])
        let sigVerifier = MockCodeSignatureVerifier()
        sigVerifier.setRunningSignature(pid: 6101, info: sig)
        sigVerifier.setRunningSignature(pid: 6102, info: sig)
        sigVerifier.setDiskSignature(url: bundleURL, info: sig)
        let discovery = MockAppDiscovery()
        discovery.setInstalledURLs([bundleURL], forBundleIdentifier: ishotRule.identity.bundleId)
        let spy = SpyActionController()
        spy.setAlive(proc6102, alive: true)

        let executor = SafeExecutor(
            catalog: catalog,
            processInspector: inspector,
            signatureVerifier: sigVerifier,
            guardrailProbe: MockGuardrailProbe(),
            actionController: spy,
            appDiscovery: discovery,
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: MockClock()
        )
        let snap = await executor.captureSnapshot(windowGeneration: 1)
        inspector.setUserProcesses([proc6102])
        let plan = try await executor.preparePlan(
            selectedTargetIDs: ["ishot"],
            preferredBundleURLs: ["ishot": bundleURL],
            actionOverrides: ["ishot": .quitOnly],
            windowGeneration: 1,
            sourceIsMainFrame: true
        ).get()
        let group = try #require(plan.targetSelections["ishot"])
        #expect(group.processes.isEmpty)
        #expect(group.conflictReason == .identityChanged)
        _ = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
        #expect(spy.totalActionCount == 0)
        _ = snap
    }

    @Test("P1-1 回归：缺少透明度/边界/层级字段及第 25 层紧凑候选窗不可直接放行，透明/零尺寸/小菜单图标仍放行")
    func guardrailProbeWindowFieldsAndLayer25() {
        let missingAlpha: [String: Any] = [
            kCGWindowOwnerPID as String: Int32(400),
            kCGWindowLayer as String: 0,
            kCGWindowIsOnscreen as String: true,
            kCGWindowBounds as String: ["Width": 180.0, "Height": 100.0]
        ]
        let layer25Compact: [String: Any] = [
            kCGWindowOwnerPID as String: Int32(401),
            kCGWindowLayer as String: 25,
            kCGWindowIsOnscreen as String: true,
            kCGWindowAlpha as String: NSNumber(value: 1.0),
            kCGWindowBounds as String: ["Width": 90.0, "Height": 35.0]
        ]
        let transparentPlaceholder: [String: Any] = [
            kCGWindowOwnerPID as String: Int32(402),
            kCGWindowLayer as String: 2147483629,
            kCGWindowIsOnscreen as String: true,
            kCGWindowAlpha as String: NSNumber(value: 0.0),
            kCGWindowBounds as String: ["Width": 36.0, "Height": 36.0]
        ]
        let zeroSize: [String: Any] = [
            kCGWindowOwnerPID as String: Int32(403),
            kCGWindowLayer as String: 25,
            kCGWindowIsOnscreen as String: true,
            kCGWindowAlpha as String: NSNumber(value: 1.0),
            kCGWindowBounds as String: ["Width": 0.0, "Height": 0.0]
        ]
        let smallMenuIcon: [String: Any] = [
            kCGWindowOwnerPID as String: Int32(404),
            kCGWindowLayer as String: 25,
            kCGWindowIsOnscreen as String: true,
            kCGWindowAlpha as String: NSNumber(value: 1.0),
            kCGWindowBounds as String: ["Width": 28.0, "Height": 22.0]
        ]

        let resMissingAlpha = GuardrailProbe.evaluateWindowOwnership(
            entries: [missingAlpha],
            bundleId: "com.sogou.inputmethod.sogou",
            currentUID: 501,
            inspectOwner: { _ in .sameUID(execPath: "/Library/Input Methods/SogouInput.app/Contents/MacOS/SogouInput") },
            lookupBundles: { _ in .matched(["com.sogou.inputmethod.sogou"]) }
        )
        #expect(resMissingAlpha == .visibleWindow)

        let resLayer25 = GuardrailProbe.evaluateWindowOwnership(
            entries: [layer25Compact],
            bundleId: "com.sogou.inputmethod.sogou",
            currentUID: 501,
            inspectOwner: { _ in .sameUID(execPath: "/Library/Input Methods/SogouInput.app/Contents/MacOS/SogouInput") },
            lookupBundles: { _ in .matched(["com.sogou.inputmethod.sogou"]) }
        )
        #expect(resLayer25 == .visibleWindow)

        let resControls = GuardrailProbe.evaluateWindowOwnership(
            entries: [transparentPlaceholder, zeroSize, smallMenuIcon],
            bundleId: "com.sogou.inputmethod.sogou",
            currentUID: 501,
            inspectOwner: { _ in .sameUID(execPath: "/Library/Input Methods/SogouInput.app/Contents/MacOS/SogouInput") },
            lookupBundles: { _ in .matched(["com.sogou.inputmethod.sogou"]) }
        )
        #expect(resControls == .clear)
    }

    @Test("P1-2 & P0-3 B2 回归：批量资格校验剔除非第一档/忽略/禁用 Dock 项；关闭记忆忽略显式排除列表")
    func sanitizeBatchAndRememberDisabled() {
        let targets: [TargetSnapshot] = [
            Self.makeTarget(id: "quicklook", bundleID: "com.apple.quicklook.ThumbnailsAgent", defaultChecked: true),
            Self.makeTarget(id: "applespell", bundleID: "com.apple.AppleSpell", defaultChecked: true),
            Self.makeTarget(id: "dock", bundleID: "com.apple.dock", defaultChecked: true),
            Self.makeTarget(id: "bob", tier: .optional, bundleID: "com.hezongyidev.Bob", defaultChecked: false)
        ]
        let prefs = TargetSelectionPreferences(
            rememberSelection: false,
            includeDockInDefaultSafe: false,
            hasSavedSelection: false,
            savedSelectedTargetIDs: [],
            explicitIncludedTargetIDs: [],
            explicitExcludedTargetIDs: ["quicklook"],
            tier1CustomKeys: [],
            tier1ExcludedBuiltinIDs: ["quicklook"],
            ignoredBundleIDs: ["com.apple.AppleSpell"],
            tier1BatchActions: [:],
            disabledRuleIDs: []
        )
        let sanitized = TargetSelectionResolver.sanitizeBatchSubmission(
            ids: ["quicklook", "applespell", "dock", "bob"],
            targets: targets,
            preferences: prefs
        )
        #expect(sanitized.isEmpty)

        let noRememberPrefs = TargetSelectionPreferences(
            rememberSelection: false,
            includeDockInDefaultSafe: true,
            hasSavedSelection: false,
            savedSelectedTargetIDs: [],
            explicitIncludedTargetIDs: [],
            explicitExcludedTargetIDs: ["quicklook"]
        )
        let resolved = TargetSelectionResolver.resolveTier1Selection(
            targets: [Self.makeTarget(id: "quicklook", bundleID: "com.apple.quicklook.ThumbnailsAgent", defaultChecked: true)],
            preferences: noRememberPrefs
        )
        #expect(resolved.selectedTargetIDs == ["quicklook"])

        // Mixed external preselection (Tier 1 + Tier 2 Bob): Tier 2 is focus-only and never enters batch selection
        let bobMixed = TargetSelectionResolver.resolveExternalPreselection(
            targets: targets,
            presetSafe: false,
            requestedTargetIDs: ["quicklook", "bob"],
            hadExplicitTargets: true,
            preferences: TargetSelectionPreferences(rememberSelection: true, includeDockInDefaultSafe: true)
        )
        #expect(bobMixed.selectedTargetIDs == ["quicklook"])
        #expect(bobMixed.focusedTargetID == "bob")

        // Sanitization strictly requires Tier 1 eligibility with no Tier 2 exemption
        let extSanitized = TargetSelectionResolver.sanitizeBatchSubmission(
            ids: ["bob", "quicklook", "applespell", "dock"],
            targets: targets,
            preferences: prefs
        )
        #expect(extSanitized.isEmpty)

        // validateBatchSubmission rejects submissions containing any unauthorized or ineligible target
        let strictReject = TargetSelectionResolver.validateBatchSubmission(
            ids: ["quicklook", "applespell"],
            authorizedSelectedIDs: ["quicklook"],
            targets: targets,
            preferences: TargetSelectionPreferences(rememberSelection: true, includeDockInDefaultSafe: true)
        )
        #expect(strictReject == .rejected(invalidIDs: ["applespell"]))
    }

    @Test("P0-2 & P0-3 B3 回归：外部预选状态跨子集/取消仍需确认、不扩圈、新窗口失效；重采样不静默加回目标")
    func externalStateAndSessionReconcile() {
        let now = Date(timeIntervalSince1970: 1_765_800_000)
        var ext = ExternalPreselectionState(
            windowGeneration: 7,
            originTargetIDs: ["quicklook", "applespell", "notification_center", "sogou_input", "apple_scim", "dock"],
            source: "urlScheme",
            createdAt: now,
            maxAgeSeconds: 300
        )
        // Subset edit (6 -> 5) keeps confirmation requirement active
        ext.updateSelection(from: ["quicklook", "notification_center", "sogou_input", "apple_scim", "dock"])
        #expect(ext.selectedTargetIDs.count == 5)
        #expect(ext.requiresConfirmation(forWindowGeneration: 7))

        // Attempted widening beyond originTargetIDs is rejected
        ext.updateSelection(from: ["quicklook", "bob"])
        #expect(ext.selectedTargetIDs == ["quicklook"])
        #expect(ext.requiresConfirmation(forWindowGeneration: 7))

        // New window generation is completely isolated from old preselection
        #expect(!ext.requiresConfirmation(forWindowGeneration: 8))
        #expect(!ext.isExpired(at: now.addingTimeInterval(120)))
        #expect(ext.isExpired(at: now.addingTimeInterval(301)))

        // Resampling when QuickLook disappears then returns must keep 4 items (never silently re-add)
        let fiveRunning = [
            Self.makeTarget(id: "quicklook", bundleID: "com.apple.quicklook.ThumbnailsAgent"),
            Self.makeTarget(id: "applespell", bundleID: "com.apple.AppleSpell"),
            Self.makeTarget(id: "notification_center", bundleID: "com.apple.notificationcenterui"),
            Self.makeTarget(id: "sogou_input", bundleID: "com.sogou.inputmethod.sogou"),
            Self.makeTarget(id: "apple_scim", bundleID: "com.apple.SCIM-Container"),
            Self.makeTarget(id: "dock", bundleID: "com.apple.dock")
        ]
        let prefsDockOff = TargetSelectionPreferences(rememberSelection: true, includeDockInDefaultSafe: false)
        let initial = TargetSelectionResolver.reconcileSessionSelection(
            initialized: false,
            currentSelectedIDs: [],
            targets: fiveRunning,
            preferences: prefsDockOff
        )
        #expect(initial.selectedTargetIDs.count == 5)

        let quickLookGone = fiveRunning.filter { $0.id != "quicklook" }
        let afterGone = TargetSelectionResolver.reconcileSessionSelection(
            initialized: true,
            currentSelectedIDs: Set(initial.selectedTargetIDs),
            targets: quickLookGone,
            preferences: prefsDockOff
        )
        #expect(afterGone.selectedTargetIDs.count == 4)

        let afterReturn = TargetSelectionResolver.reconcileSessionSelection(
            initialized: true,
            currentSelectedIDs: Set(afterGone.selectedTargetIDs),
            targets: fiveRunning,
            preferences: prefsDockOff
        )
        #expect(afterReturn.selectedTargetIDs.count == 4)
        #expect(!afterReturn.selectedTargetIDs.contains("quicklook"))
    }

    @Test("P0-4 & P1-1 & P1-2 回归：快照锚点校验、部分 bundle 读取未确认、SafeExecutor 紧急停用覆盖批量/单项/急救")
    func anchorPartialBundleAndEmergencyDisable() async throws {
        // 1. Partial bundle read (outer readable non-target, inner missing Info.plist) must fail closed
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("resilky_partial_bundle_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        let outerApp = tmpRoot.appendingPathComponent("Outer.app")
        let innerXPC = outerApp.appendingPathComponent("Contents/XPCServices/Inner.xpc")
        let innerExecDir = innerXPC.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: innerExecDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outerApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let outerPlist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.unrelated.outer"],
            format: .xml,
            options: 0
        )
        try outerPlist.write(to: outerApp.appendingPathComponent("Contents/Info.plist"))
        let execFile = innerExecDir.appendingPathComponent("Inner")
        try Data("#!/bin/sh\n".utf8).write(to: execFile)

        let lookup = GuardrailProbe.bundleIdentifiers(forExecutablePath: execFile.path)
        #expect(lookup == .partialMatched(["com.unrelated.outer"]))

        let partialUnavail = GuardrailProbe.evaluateWindowOwnership(
            entries: [[
                kCGWindowOwnerPID as String: Int32(777),
                kCGWindowLayer as String: 0,
                kCGWindowIsOnscreen as String: true,
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: ["Width": 180.0, "Height": 100.0]
            ]],
            bundleId: "com.sogou.inputmethod.sogou",
            currentUID: 501,
            inspectOwner: { _ in .sameUID(execPath: execFile.path) }
        )
        #expect(partialUnavail == .unavailable)

        let partialHit = GuardrailProbe.evaluateWindowOwnership(
            entries: [[
                kCGWindowOwnerPID as String: Int32(778),
                kCGWindowLayer as String: 0,
                kCGWindowIsOnscreen as String: true,
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowBounds as String: ["Width": 180.0, "Height": 100.0]
            ]],
            bundleId: "com.unrelated.outer",
            currentUID: 501,
            inspectOwner: { _ in .sameUID(execPath: execFile.path) }
        )
        #expect(partialHit == .visibleWindow)

        // Missing bounds / layer must not be treated as clear
        let missingBounds = GuardrailProbe.evaluateWindowOwnership(
            entries: [[
                kCGWindowOwnerPID as String: Int32(779),
                kCGWindowLayer as String: 0,
                kCGWindowIsOnscreen as String: true,
                kCGWindowAlpha as String: NSNumber(value: 1.0)
            ]],
            bundleId: "com.sogou.inputmethod.sogou",
            currentUID: 501,
            inspectOwner: { _ in .unreadable }
        )
        #expect(missingBounds == .unavailable)

        // 2. Snapshot anchor mismatch & emergency disabledRuleIDs on SafeExecutor (both prepare & execute)
        let catalog = try TestFixtures.loadBuiltinCatalog()
        let finderRule = try #require(catalog.targets.first(where: { $0.id == "finder" }))
        let finderPath = try #require(finderRule.identity.processes.first?.exactSystemPath)
        let finderSig = CodeSignatureInfo(isValid: true, isApplePlatform: true, signingIdentifier: "com.apple.finder", teamIdentifier: nil)
        let finderProc = ProcessIdentity(
            pid: 6200,
            ppid: 1,
            uid: 501,
            startTimeSec: 4000,
            startTimeUsec: 1,
            execPath: finderPath,
            bundleURL: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"),
            bundleIdentifier: "com.apple.finder",
            signature: finderSig,
            rusage: TestFixtures.rusage(pid: 6200, startSec: 4000, startUsec: 1, rssMiB: 180)
        )
        let inspector = MockProcessInspector(userProcesses: [finderProc])
        let sigVerifier = MockCodeSignatureVerifier()
        sigVerifier.setRunningSignature(pid: 6200, info: finderSig)
        let spy = SpyActionController()
        let clock = MockClock()
        let executor = SafeExecutor(
            catalog: catalog,
            processInspector: inspector,
            signatureVerifier: sigVerifier,
            guardrailProbe: MockGuardrailProbe(),
            actionController: spy,
            appDiscovery: MockAppDiscovery(),
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: clock
        )
        let snap = await executor.captureSnapshot(windowGeneration: 1)

        // Wrong anchor rejected
        let anchorMismatch = await executor.preparePlan(
            selectedTargetIDs: ["finder"],
            confirmedRepairTargetIDs: ["finder"],
            windowGeneration: 1,
            sourceIsMainFrame: true,
            expectedSnapshotCapturedAt: snap.capturedAt.addingTimeInterval(-1.0)
        )
        if case .failure(let reason) = anchorMismatch {
            #expect(reason == .invalidOrExpiredPlan)
        } else {
            Issue.record("Expected snapshot anchor mismatch rejection")
        }

        // Disabled after preparePlan must still be blocked at executePlan
        let plan = try await executor.preparePlan(
            selectedTargetIDs: ["finder"],
            confirmedRepairTargetIDs: ["finder"],
            windowGeneration: 1,
            sourceIsMainFrame: true,
            expectedSnapshotCapturedAt: snap.capturedAt
        ).get()
        await executor.setDisabledRuleIDs(["finder"])
        let execReport = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
        #expect(execReport.steps.first?.outcome == .skipped(.protectedByHardcodedPolicy))
        #expect(spy.totalActionCount == 0)

        // Disabled before preparePlan produces empty processes
        let disabledPlan = try await executor.preparePlan(
            selectedTargetIDs: ["finder"],
            confirmedRepairTargetIDs: ["finder"],
            windowGeneration: 1,
            sourceIsMainFrame: true,
            expectedSnapshotCapturedAt: snap.capturedAt
        ).get()
        #expect(disabledPlan.targetSelections["finder"]?.processes.isEmpty == true)
        #expect(disabledPlan.targetSelections["finder"]?.conflictReason == .protectedByHardcodedPolicy)
    }

    @Test("跨入口选择状态机回归：显式空预选刷新保持 0、仅停用项保持 0、混合预选仅定位第二档、加选受限、空选拒止、301s 过期清空、临时取消 Dock 不写回偏好")
    func docs17SelectionStateMachineRegressions() {
        let baseNow = Date(timeIntervalSince1970: 1_766_000_000)
        let sixSafe = [
            Self.makeTarget(id: "quicklook", bundleID: "com.apple.quicklook.ThumbnailsAgent"),
            Self.makeTarget(id: "applespell", bundleID: "com.apple.AppleSpell"),
            Self.makeTarget(id: "notification_center", bundleID: "com.apple.notificationcenterui"),
            Self.makeTarget(id: "sogou_input", bundleID: "com.sogou.inputmethod.sogou"),
            Self.makeTarget(id: "apple_scim", bundleID: "com.apple.SCIM-Container"),
            Self.makeTarget(id: "dock", bundleID: "com.apple.dock")
        ]
        let bob = Self.makeTarget(id: "bob", tier: .optional, bundleID: "com.hezongyidev.Bob", defaultChecked: false)
        let allTargets = sixSafe + [bob]
        let defaultPrefs = TargetSelectionPreferences(rememberSelection: true, includeDockInDefaultSafe: true, hasSavedSelection: false)

        // 1. Invalid explicit target stays 0 across Main Window, Menu Bar, and subsequent refreshes
        var sInvalid = SessionSelectionState()
        let emptyRes = TargetSelectionResolver.resolveExternalPreselection(
            targets: allTargets, presetSafe: false, requestedTargetIDs: [], hadExplicitTargets: true, preferences: defaultPrefs
        )
        sInvalid.applyExternalPreselection(windowGeneration: 1, resolved: emptyRes, source: "urlScheme", at: baseNow)
        let snap1 = sInvalid.effectiveSelection(targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow)
        let snap2 = sInvalid.effectiveSelection(targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow.addingTimeInterval(5))
        #expect(snap1.resolved.selectedTargetIDs.isEmpty && snap1.isExternalActive)
        #expect(snap2.resolved.selectedTargetIDs.isEmpty && snap2.isExternalActive)
        // Explicit exit restores normal 6
        sInvalid.clearExternalToNormalSelection()
        let restored = sInvalid.effectiveSelection(targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow.addingTimeInterval(6))
        #expect(restored.resolved.selectedTargetIDs.count == 6 && !restored.isExternalActive)

        // 2. Disabled-only explicit target stays 0 instead of pulling in remaining 5
        var disabledPrefs = defaultPrefs
        disabledPrefs.disabledRuleIDs = ["quicklook"]
        var sDisabled = SessionSelectionState()
        let disRes = TargetSelectionResolver.resolveExternalPreselection(
            targets: allTargets, presetSafe: false, requestedTargetIDs: ["quicklook"], hadExplicitTargets: true, preferences: disabledPrefs
        )
        #expect(disRes.selectedTargetIDs.isEmpty)
        sDisabled.applyExternalPreselection(windowGeneration: 1, resolved: disRes, source: "urlScheme", at: baseNow)
        let disAfter = sDisabled.effectiveSelection(targets: allTargets, preferences: disabledPrefs, generation: 1, at: baseNow.addingTimeInterval(10))
        #expect(disAfter.resolved.selectedTargetIDs.isEmpty && disAfter.isExternalActive)

        // 3. Mixed preselection (quicklook + Tier 2 bob): only quicklook enters batch; bob is focus-only
        var sMixed = SessionSelectionState()
        let mixedRes = TargetSelectionResolver.resolveExternalPreselection(
            targets: allTargets, presetSafe: false, requestedTargetIDs: ["quicklook", "bob"], hadExplicitTargets: true, preferences: defaultPrefs
        )
        #expect(mixedRes.selectedTargetIDs == ["quicklook"])
        #expect(mixedRes.focusedTargetID == "bob")
        sMixed.applyExternalPreselection(windowGeneration: 1, resolved: mixedRes, source: "urlScheme", at: baseNow)
        let mixedSnap = sMixed.effectiveSelection(targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow)
        #expect(mixedSnap.resolved.selectedTargetIDs == ["quicklook"])
        // Unchecking quicklook leaves 0 on both endpoints (no residual bob)
        sMixed.syncFromClient(ids: [], isExternal: true, targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow)
        #expect(sMixed.effectiveSelection(targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow).resolved.selectedTargetIDs.isEmpty)

        // 4. Attempting to widen external preselection with applespell is blocked on sync and submit
        var sNarrow = SessionSelectionState()
        let qRes = TargetSelectionResolver.resolveExternalPreselection(
            targets: allTargets, presetSafe: false, requestedTargetIDs: ["quicklook"], hadExplicitTargets: true, preferences: defaultPrefs
        )
        sNarrow.applyExternalPreselection(windowGeneration: 1, resolved: qRes, source: "urlScheme", at: baseNow)
        sNarrow.syncFromClient(ids: ["quicklook", "applespell"], isExternal: true, targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow)
        #expect(sNarrow.effectiveSelection(targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow).resolved.selectedTargetIDs == ["quicklook"])
        let widenedDecision = sNarrow.validateBatchSubmission(
            ids: ["quicklook", "applespell"], fromExternalFlag: true, targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow
        )
        #expect(widenedDecision == .rejectedSelectionMismatch(invalidIDs: ["applespell"]))
        // Dock preference writes from target list during external preselection are denied; settings origin is allowed
        let allowTargetListDock = sNarrow.shouldAcceptDockPreferenceWrite(generation: 1, rememberSelection: true, preferenceOrigin: nil, at: baseNow)
        let allowSettingsDock = sNarrow.shouldAcceptDockPreferenceWrite(generation: 1, rememberSelection: true, preferenceOrigin: "settings", at: baseNow)
        #expect(!allowTargetListDock)
        #expect(allowSettingsDock)

        // 5. Explicit empty saved normal selection rejects unauthorized quicklook submit
        var sEmptyNormal = SessionSelectionState()
        let emptyNormalPrefs = TargetSelectionPreferences(rememberSelection: true, includeDockInDefaultSafe: true, hasSavedSelection: true, savedSelectedTargetIDs: [])
        let emptyDecision = sEmptyNormal.validateBatchSubmission(
            ids: ["quicklook"], fromExternalFlag: false, targets: allTargets, preferences: emptyNormalPrefs, generation: 1, at: baseNow
        )
        #expect(emptyDecision == .rejectedSelectionMismatch(invalidIDs: ["quicklook"]))

        // 6. Expiry at +301s revokes preselection, clears list to 0, rejects submission, and waits for explicit restore
        var sExpire = SessionSelectionState()
        let safeRes = TargetSelectionResolver.resolveExternalPreselection(
            targets: allTargets, presetSafe: true, requestedTargetIDs: [], hadExplicitTargets: false, preferences: defaultPrefs
        )
        sExpire.applyExternalPreselection(windowGeneration: 1, resolved: safeRes, source: "urlScheme", at: baseNow)
        let expiredDecision = sExpire.validateBatchSubmission(
            ids: safeRes.selectedTargetIDs, fromExternalFlag: false, targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow.addingTimeInterval(301)
        )
        #expect(expiredDecision == .rejectedExpiredExternal)
        let postExpireSnap = sExpire.effectiveSelection(targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow.addingTimeInterval(301))
        #expect(postExpireSnap.resolved.selectedTargetIDs.isEmpty)
        #expect(!postExpireSnap.isExternalActive && postExpireSnap.externalExpired)
        sExpire.clearExternalToNormalSelection()
        let afterRestore = sExpire.effectiveSelection(targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow.addingTimeInterval(302))
        #expect(afterRestore.resolved.selectedTargetIDs.count == 6 && !afterRestore.externalExpired)
    }

    @Test("跨采样快照序号防换绑回归：拒绝旧请求（6101 -> 6102 与同 PID 启动微秒漂移）")
    func docs17CrossSnapshotIDRejectsStaleRequest() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()
        let ishotRule = try #require(catalog.targets.first(where: { $0.id == "ishot" }))
        let bundleURL = URL(fileURLWithPath: "/Applications/iShot.app")
        let execPath = bundleURL.appendingPathComponent("Contents/MacOS/iShot").path
        let sig = CodeSignatureInfo(
            isValid: true,
            isApplePlatform: false,
            signingIdentifier: ishotRule.identity.bundleId,
            teamIdentifier: ishotRule.identity.teamId
        )
        func makeIshot(pid: Int32, startSec: Int64, startUsec: Int32) -> ProcessIdentity {
            ProcessIdentity(
                pid: pid,
                ppid: 1,
                uid: 501,
                startTimeSec: startSec,
                startTimeUsec: startUsec,
                execPath: execPath,
                bundleURL: bundleURL,
                bundleIdentifier: ishotRule.identity.bundleId,
                signature: sig,
                rusage: TestFixtures.rusage(pid: pid, startSec: startSec, startUsec: startUsec, rssMiB: 120)
            )
        }
        let procA = makeIshot(pid: 6101, startSec: 3000, startUsec: 1)
        let procB = makeIshot(pid: 6102, startSec: 3050, startUsec: 2)
        let procSamePIDNewUsec = makeIshot(pid: 6101, startSec: 3000, startUsec: 2)

        let inspector = MockProcessInspector(userProcesses: [procA])
        let sigVerifier = MockCodeSignatureVerifier()
        sigVerifier.setRunningSignature(pid: 6101, info: sig)
        sigVerifier.setRunningSignature(pid: 6102, info: sig)
        sigVerifier.setDiskSignature(url: bundleURL, info: sig)
        let discovery = MockAppDiscovery()
        discovery.setInstalledURLs([bundleURL], forBundleIdentifier: ishotRule.identity.bundleId)
        let spy = SpyActionController()
        let clock = MockClock()
        let executor = SafeExecutor(
            catalog: catalog,
            processInspector: inspector,
            signatureVerifier: sigVerifier,
            guardrailProbe: MockGuardrailProbe(),
            actionController: spy,
            appDiscovery: discovery,
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: clock
        )

        let snapA = await executor.captureSnapshot(windowGeneration: 1)
        #expect(snapA.snapshotID > 0)

        // Advance clock, replace PID 6101 -> 6102, capture snapshot B
        clock.advance(by: 1.0)
        inspector.setUserProcesses([procB])
        let snapB = await executor.captureSnapshot(windowGeneration: 1)
        #expect(snapB.snapshotID > snapA.snapshotID)

        // Stale request referencing snapA.snapshotID must be rejected even though snapB is current
        let stalePlan = await executor.preparePlan(
            selectedTargetIDs: ["ishot"],
            preferredBundleURLs: ["ishot": bundleURL],
            actionOverrides: ["ishot": .quitOnly],
            windowGeneration: 1,
            sourceIsMainFrame: true,
            expectedSnapshotID: snapA.snapshotID,
            expectedSnapshotCapturedAt: snapA.capturedAt
        )
        if case .failure(let reason) = stalePlan {
            #expect(reason == .invalidOrExpiredPlan)
        } else {
            Issue.record("Expected stale snapshotID plan rejection")
        }

        // Zero snapshotID (stale pre-injected frame) must be rejected
        let zeroPlan = await executor.preparePlan(
            selectedTargetIDs: ["ishot"],
            preferredBundleURLs: ["ishot": bundleURL],
            actionOverrides: ["ishot": .quitOnly],
            windowGeneration: 1,
            sourceIsMainFrame: true,
            expectedSnapshotID: 0
        )
        if case .failure(let reason) = zeroPlan {
            #expect(reason == .invalidOrExpiredPlan)
        } else {
            Issue.record("Expected zero snapshotID plan rejection")
        }

        // Same PID with changed startTimeUsec after resample C must reject snapB request
        clock.advance(by: 1.0)
        inspector.setUserProcesses([procSamePIDNewUsec])
        let snapC = await executor.captureSnapshot(windowGeneration: 1)
        #expect(snapC.snapshotID > snapB.snapshotID)
        let staleUsecPlan = await executor.preparePlan(
            selectedTargetIDs: ["ishot"],
            preferredBundleURLs: ["ishot": bundleURL],
            actionOverrides: ["ishot": .quitOnly],
            windowGeneration: 1,
            sourceIsMainFrame: true,
            expectedSnapshotID: snapB.snapshotID
        )
        if case .failure(let reason) = staleUsecPlan {
            #expect(reason == .invalidOrExpiredPlan)
        } else {
            Issue.record("Expected stale startTimeUsec snapshotID plan rejection")
        }

        // Old window generation rejected even with latest snapshotID
        let oldGenPlan = await executor.preparePlan(
            selectedTargetIDs: ["ishot"],
            preferredBundleURLs: ["ishot": bundleURL],
            actionOverrides: ["ishot": .quitOnly],
            windowGeneration: 0,
            sourceIsMainFrame: true,
            expectedSnapshotID: snapC.snapshotID
        )
        if case .failure(let reason) = oldGenPlan {
            #expect(reason == .staleWindowGeneration)
        } else {
            Issue.record("Expected stale window generation plan rejection")
        }
        #expect(spy.totalActionCount == 0)
    }

    @Test("预选独立标识、旧确认隔离、跨期复核、批量动作校验与选择恢复边界")
    func preselectionIdentityActionsAndRestoreBoundaries() throws {
        let baseNow = Date(timeIntervalSince1970: 1_766_000_000)
        let allTargets: [TargetSnapshot] = [
            Self.makeTarget(id: "quicklook", bundleID: "com.apple.quicklook.ThumbnailsAgent"),
            Self.makeTarget(id: "applespell", bundleID: "com.apple.AppleSpell"),
            Self.makeTarget(id: "notification_center", bundleID: "com.apple.notificationcenterui"),
            Self.makeTarget(id: "sogou_input", bundleID: "com.sogou.inputmethod.sogou"),
            Self.makeTarget(id: "apple_scim", bundleID: "com.apple.SCIM-Container"),
            Self.makeTarget(id: "dock", bundleID: "com.apple.dock"),
            Self.makeTarget(id: "bob", tier: .optional, bundleID: "com.hezongyidev.Bob", defaultChecked: false)
        ]

        // 1. Consecutive uncheck Bob -> QuickLook -> recheck QuickLook -> demote Bob -> Dock excluded
        var rememberPrefs = TargetSelectionPreferences(
            rememberSelection: true,
            includeDockInDefaultSafe: true,
            tier1CustomKeys: ["com.hezongyidev.Bob"],
            tier1BatchActions: ["com.hezongyidev.Bob": "quit"]
        )
        var sSeq = SessionSelectionState()
        let initial = sSeq.effectiveSelection(targets: allTargets, preferences: rememberPrefs, generation: 1, at: baseNow)
        #expect(Set(initial.resolved.selectedTargetIDs).count == 7)
        #expect(initial.resolved.batchActionOverrides == ["bob": "quit"])

        let afterUncheckBob = ["apple_scim", "applespell", "dock", "notification_center", "quicklook", "sogou_input"]
        sSeq.syncFromClient(ids: afterUncheckBob, isExternal: false, targets: allTargets, preferences: rememberPrefs, generation: 1, at: baseNow)
        let s1 = sSeq.effectiveSelection(targets: allTargets, preferences: rememberPrefs, generation: 1, at: baseNow)
        #expect(Set(s1.resolved.selectedTargetIDs) == Set(afterUncheckBob))

        let afterUncheckQL = ["apple_scim", "applespell", "dock", "notification_center", "sogou_input"]
        sSeq.syncFromClient(ids: afterUncheckQL, isExternal: false, targets: allTargets, preferences: rememberPrefs, generation: 1, at: baseNow)
        let s2 = sSeq.effectiveSelection(targets: allTargets, preferences: rememberPrefs, generation: 1, at: baseNow)
        #expect(Set(s2.resolved.selectedTargetIDs) == Set(afterUncheckQL))

        // Recheck QuickLook without pulling Bob back
        sSeq.syncFromClient(ids: afterUncheckBob, isExternal: false, targets: allTargets, preferences: rememberPrefs, generation: 1, at: baseNow)
        let s3 = sSeq.effectiveSelection(targets: allTargets, preferences: rememberPrefs, generation: 1, at: baseNow)
        #expect(Set(s3.resolved.selectedTargetIDs) == Set(afterUncheckBob))

        // Demoting Bob removes it even if client proposes it
        rememberPrefs.tier1CustomKeys = []
        sSeq.syncFromClient(ids: afterUncheckBob + ["bob"], isExternal: false, targets: allTargets, preferences: rememberPrefs, generation: 1, at: baseNow)
        #expect(!sSeq.effectiveSelection(targets: allTargets, preferences: rememberPrefs, generation: 1, at: baseNow).resolved.selectedTargetIDs.contains("bob"))

        // Dock disabled cannot be checked via sync
        rememberPrefs.includeDockInDefaultSafe = false
        sSeq.syncFromClient(ids: ["dock", "quicklook"], isExternal: false, targets: allTargets, preferences: rememberPrefs, generation: 1, at: baseNow)
        #expect(sSeq.effectiveSelection(targets: allTargets, preferences: rememberPrefs, generation: 1, at: baseNow).resolved.selectedTargetIDs == ["quicklook"])

        // 2. Preselection identity: new empty route supersedes old confirmation and is never cleared by it
        let defaultPrefs = TargetSelectionPreferences(rememberSelection: true, includeDockInDefaultSafe: true)
        var sConfirm = SessionSelectionState()
        let qlRes = TargetSelectionResolver.resolveExternalPreselection(
            targets: allTargets, presetSafe: false, requestedTargetIDs: ["quicklook"], hadExplicitTargets: true, preferences: defaultPrefs
        )
        let ext1 = sConfirm.applyExternalPreselection(windowGeneration: 1, resolved: qlRes, source: "urlScheme", at: baseNow)
        let emptyRes = ResolvedExternalPreselection(selectedTargetIDs: [], focusedTargetID: nil, skippedDisabledOrUnavailableIDs: ["missing"])
        let ext2 = sConfirm.applyExternalPreselection(windowGeneration: 1, resolved: emptyRes, source: "urlScheme", at: baseNow.addingTimeInterval(2))
        #expect(ext2.id > ext1.id)
        let supersededCheck = sConfirm.validateExternalBeforeStart(expectedPreselectionID: ext1.id, generation: 1, at: baseNow.addingTimeInterval(3))
        let consumedOld = sConfirm.consumeExternalOnBatchExecutionStart(generation: 1, expectedPreselectionID: ext1.id)
        #expect(supersededCheck == .rejectedSupersededExternal)
        #expect(!consumedOld)
        let stillEmpty = sConfirm.effectiveSelection(targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow.addingTimeInterval(4))
        #expect(stillEmpty.isExternalActive && stillEmpty.resolved.selectedTargetIDs.isEmpty)

        // Normal confirmation invalidated if an external preselection arrives while waiting
        var sNormalWait = SessionSelectionState()
        _ = sNormalWait.effectiveSelection(targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow)
        let extArrived = sNormalWait.applyExternalPreselection(windowGeneration: 1, resolved: emptyRes, source: "urlScheme", at: baseNow.addingTimeInterval(1))
        let normalSuperseded = sNormalWait.validateExternalBeforeStart(expectedPreselectionID: nil, generation: 1, at: baseNow.addingTimeInterval(2))
        let normalConsumed = sNormalWait.consumeExternalOnBatchExecutionStart(generation: 1, expectedPreselectionID: nil)
        let activeAfterNormal = sNormalWait.activeExternal(forGeneration: 1, at: baseNow.addingTimeInterval(2))
        #expect(normalSuperseded == .rejectedSupersededExternal)
        #expect(!normalConsumed)
        #expect(activeAfterNormal?.id == extArrived.id)

        // 3. Confirmation crossing 300s boundary is rejected and cleared to expired empty state
        var sCross300 = SessionSelectionState()
        let ext3 = sCross300.applyExternalPreselection(windowGeneration: 1, resolved: qlRes, source: "urlScheme", at: baseNow)
        let before300 = sCross300.validateExternalBeforeStart(expectedPreselectionID: ext3.id, generation: 1, at: baseNow.addingTimeInterval(299))
        let after300 = sCross300.validateExternalBeforeStart(expectedPreselectionID: ext3.id, generation: 1, at: baseNow.addingTimeInterval(301))
        #expect(before300 == .allowed)
        #expect(after300 == .rejectedExpiredExternal)
        let afterCross = sCross300.effectiveSelection(targets: allTargets, preferences: defaultPrefs, generation: 1, at: baseNow.addingTimeInterval(301))
        #expect(afterCross.resolved.selectedTargetIDs.isEmpty && afterCross.externalExpired && !afterCross.isExternalActive)

        // 4. Authoritative batch action overrides reject missing, conflicting, extra safe, out-of-range, and invalid actions
        var bobQuitPrefs = TargetSelectionPreferences(
            rememberSelection: true,
            includeDockInDefaultSafe: true,
            tier1CustomKeys: ["com.hezongyidev.Bob"],
            tier1BatchActions: ["com.hezongyidev.Bob": "quit"]
        )
        var sAction = SessionSelectionState()
        _ = sAction.effectiveSelection(targets: allTargets, preferences: bobQuitPrefs, generation: 1, at: baseNow)
        let gate = sAction.validateBatchSubmission(
            ids: ["bob"], fromExternalFlag: false, targets: allTargets, preferences: bobQuitPrefs, generation: 1, at: baseNow
        )
        guard case .allowed(let validIDs, let mustConfirm, let authOverrides) = gate else {
            Issue.record("Expected bob batch submission allowed")
            return
        }
        #expect(validIDs == ["bob"] && !mustConfirm && authOverrides == ["bob": "quit"])
        #expect(!TargetSelectionResolver.validateBatchActionOverrides(clientOverrides: [:], authoritativeOverrides: authOverrides, validIDs: validIDs))
        #expect(!TargetSelectionResolver.validateBatchActionOverrides(clientOverrides: ["bob": "restart"], authoritativeOverrides: authOverrides, validIDs: validIDs))
        #expect(!TargetSelectionResolver.validateBatchActionOverrides(clientOverrides: ["bob": "quit", "quicklook": "quit"], authoritativeOverrides: authOverrides, validIDs: validIDs))
        #expect(!TargetSelectionResolver.validateBatchActionOverrides(clientOverrides: ["bob": "quit", "ishot": "quit"], authoritativeOverrides: authOverrides, validIDs: validIDs))
        #expect(!TargetSelectionResolver.validateBatchActionOverrides(clientOverrides: ["bob": "forceKill"], authoritativeOverrides: authOverrides, validIDs: validIDs))
        #expect(TargetSelectionResolver.validateBatchActionOverrides(clientOverrides: ["bob": "quit"], authoritativeOverrides: authOverrides, validIDs: validIDs))
        #expect(TargetSelectionResolver.validateBatchActionOverrides(clientOverrides: [:], authoritativeOverrides: [:], validIDs: ["quicklook"]))
        bobQuitPrefs.tier1BatchActions = ["com.hezongyidev.Bob": "restart"]
        let restartGate = sAction.validateBatchSubmission(
            ids: ["bob"], fromExternalFlag: false, targets: allTargets, preferences: bobQuitPrefs, generation: 1, at: baseNow
        )
        guard case .allowed(_, _, let restartAuth) = restartGate else {
            Issue.record("Expected bob restart gate allowed")
            return
        }
        #expect(restartAuth == ["bob": "restart"])

        // 5. Restore prior normal session when exiting consecutive external preselections (rememberSelection = false)
        let noRemPrefs = TargetSelectionPreferences(rememberSelection: false, includeDockInDefaultSafe: true)
        var sRestore = SessionSelectionState()
        _ = sRestore.effectiveSelection(targets: allTargets, preferences: noRemPrefs, generation: 1, at: baseNow)
        let fiveIDs = ["apple_scim", "applespell", "dock", "notification_center", "sogou_input"]
        sRestore.syncFromClient(ids: fiveIDs, isExternal: false, targets: allTargets, preferences: noRemPrefs, generation: 1, at: baseNow)
        sRestore.applyExternalPreselection(windowGeneration: 1, resolved: qlRes, source: "urlScheme", at: baseNow.addingTimeInterval(1))
        sRestore.applyExternalPreselection(windowGeneration: 1, resolved: emptyRes, source: "urlScheme", at: baseNow.addingTimeInterval(2))
        sRestore.clearExternalToNormalSelection()
        let restoredFive = sRestore.effectiveSelection(targets: allTargets, preferences: noRemPrefs, generation: 1, at: baseNow.addingTimeInterval(3))
        #expect(Set(restoredFive.resolved.selectedTargetIDs) == Set(fiveIDs))

        // 6. Expiry reselect only clears expiry when selection is actually valid; window close clears expired flag for new windows
        var sExp = SessionSelectionState()
        sExp.applyExternalPreselection(windowGeneration: 1, resolved: qlRes, source: "urlScheme", at: baseNow)
        let didExpireExp = sExp.expireExternalIfNeeded(forGeneration: 1, at: baseNow.addingTimeInterval(301))
        #expect(didExpireExp)
        let epochAtExpire = sExp.nativeSelectionEpoch
        var dockOffPrefs = defaultPrefs
        dockOffPrefs.includeDockInDefaultSafe = false
        sExp.syncFromClient(ids: ["dock"], isExternal: false, targets: allTargets, preferences: dockOffPrefs, generation: 1, at: baseNow.addingTimeInterval(302))
        #expect(sExp.isExternalExpired(forGeneration: 1))
        sExp.syncFromClient(ids: ["quicklook"], isExternal: false, targets: allTargets, preferences: dockOffPrefs, generation: 1, at: baseNow.addingTimeInterval(303))
        #expect(!sExp.isExternalExpired(forGeneration: 1))
        #expect(sExp.nativeSelectionEpoch > epochAtExpire)
        let reselected = sExp.effectiveSelection(targets: allTargets, preferences: dockOffPrefs, generation: 1, at: baseNow.addingTimeInterval(303))
        #expect(reselected.resolved.selectedTargetIDs == ["quicklook"])

        // Direct window close while expired must not leak expired state to generation 2
        var sClose = SessionSelectionState()
        sClose.applyExternalPreselection(windowGeneration: 1, resolved: qlRes, source: "urlScheme", at: baseNow)
        let didExpireClose = sClose.expireExternalIfNeeded(forGeneration: 1, at: baseNow.addingTimeInterval(301))
        #expect(didExpireClose)
        #expect(sClose.isExternalExpired(forGeneration: 1))
        sClose.handleWindowClosed(generation: 1)
        #expect(!sClose.externalPreselectionExpired)
        #expect(!sClose.isExternalExpired(forGeneration: 1))
        #expect(!sClose.isExternalExpired(forGeneration: 2))
        let freshGen2 = sClose.effectiveSelection(targets: allTargets, preferences: defaultPrefs, generation: 2, at: baseNow.addingTimeInterval(305))
        #expect(!freshGen2.externalExpired && freshGen2.resolved.selectedTargetIDs.count == 6)
    }

    @Test("同 PID 同采样时间仅启动微秒变化（10 -> 11）：重采前 0 可执行实例，重采后旧序号拒止、新序号可计划")
    func samePIDSameTimestampStartTimeUsecDrift() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()
        let bobRule = try #require(catalog.targets.first(where: { $0.id == "bob" }))
        let bundleURL = URL(fileURLWithPath: "/Applications/Bob.app")
        let execPath = bundleURL.appendingPathComponent("Contents/MacOS/Bob").path
        let sig = CodeSignatureInfo(
            isValid: true,
            isApplePlatform: false,
            signingIdentifier: bobRule.identity.bundleId,
            teamIdentifier: bobRule.identity.teamId
        )
        func makeBob(usec: Int32) -> ProcessIdentity {
            ProcessIdentity(
                pid: 6119,
                ppid: 1,
                uid: 501,
                startTimeSec: 4000,
                startTimeUsec: usec,
                execPath: execPath,
                bundleURL: bundleURL,
                bundleIdentifier: bobRule.identity.bundleId,
                signature: sig,
                rusage: TestFixtures.rusage(pid: 6119, startSec: 4000, startUsec: usec, rssMiB: 90)
            )
        }

        let inspector = MockProcessInspector(userProcesses: [makeBob(usec: 10)])
        let sigVerifier = MockCodeSignatureVerifier()
        sigVerifier.setRunningSignature(pid: 6119, info: sig)
        sigVerifier.setDiskSignature(url: bundleURL, info: sig)
        let discovery = MockAppDiscovery()
        discovery.setInstalledURLs([bundleURL], forBundleIdentifier: bobRule.identity.bundleId)
        let spy = SpyActionController()
        let clock = MockClock()
        let executor = SafeExecutor(
            catalog: catalog,
            processInspector: inspector,
            signatureVerifier: sigVerifier,
            guardrailProbe: MockGuardrailProbe(),
            actionController: spy,
            appDiscovery: discovery,
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: clock
        )

        let snapA = await executor.captureSnapshot(windowGeneration: 1)
        // Mutate only startTimeUsec 10 -> 11 without advancing snapshot clock
        inspector.setUserProcesses([makeBob(usec: 11)])
        let beforeResample = await executor.preparePlan(
            selectedTargetIDs: ["bob"],
            preferredBundleURLs: ["bob": bundleURL],
            actionOverrides: ["bob": .quitOnly],
            windowGeneration: 1,
            sourceIsMainFrame: true,
            expectedSnapshotID: snapA.snapshotID,
            expectedSnapshotCapturedAt: snapA.capturedAt
        )
        if case .success(let plan) = beforeResample {
            let group = try #require(plan.targetSelections["bob"])
            #expect(group.processes.isEmpty)
            #expect(group.conflictReason == .identityChanged)
        } else {
            Issue.record("Expected plan with 0 actionable processes before resample")
        }

        let snapB = await executor.captureSnapshot(windowGeneration: 1)
        #expect(snapB.capturedAt == snapA.capturedAt)
        #expect(snapB.snapshotID > snapA.snapshotID)

        let staleResult = await executor.preparePlan(
            selectedTargetIDs: ["bob"],
            preferredBundleURLs: ["bob": bundleURL],
            actionOverrides: ["bob": .quitOnly],
            windowGeneration: 1,
            sourceIsMainFrame: true,
            expectedSnapshotID: snapA.snapshotID,
            expectedSnapshotCapturedAt: snapA.capturedAt
        )
        if case .failure(let reason) = staleResult {
            #expect(reason == .invalidOrExpiredPlan)
        } else {
            Issue.record("Expected invalidOrExpiredPlan for stale snapshotID on same-timestamp resample")
        }

        let freshResult = await executor.preparePlan(
            selectedTargetIDs: ["bob"],
            preferredBundleURLs: ["bob": bundleURL],
            actionOverrides: ["bob": .quitOnly],
            windowGeneration: 1,
            sourceIsMainFrame: true,
            expectedSnapshotID: snapB.snapshotID,
            expectedSnapshotCapturedAt: snapB.capturedAt
        )
        if case .success(let plan) = freshResult {
            let group = try #require(plan.targetSelections["bob"])
            #expect(group.processes.count == 1)
            #expect(group.processes.first?.actionMode == .gracefulQuitOnly)
        } else {
            Issue.record("Expected fresh plan to allow gracefulQuitOnly")
        }
        #expect(spy.totalActionCount == 0)
    }
}
