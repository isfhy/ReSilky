// SPDX-License-Identifier: GPL-3.0-only

import Darwin
import Foundation
import Testing
@testable import ReSilkyCore
@testable import ReSilkyPlatform

@Suite("T08 ~ T09 · 诚实收益归约、并发桥接锁与无害平台自测")
struct ReducerConcurrencyAndPlatformTests {
    @Test("T08: 诚实收益归约 —— 全跳过无可比较、反增保留正号、缺失后值不计入、实例去重")
    func honestResultReduction() {
        // 1. All skipped -> no comparable result
        let allSkipped = ResultReducer.reduce(steps: [
            StepExecutionResult(targetID: "synology_drive", instanceKey: "1:100", outcome: .skipped(.synologyDaemonDiskIOActive), beforeRSSMiB: 300, afterRSSMiB: 100, message: "skip"),
            StepExecutionResult(targetID: "ishot", instanceKey: "2:100", outcome: .skipped(.notRunning), beforeRSSMiB: nil, afterRSSMiB: nil, message: "skip")
        ])
        #expect(allSkipped.completedCount == 0)
        #expect(allSkipped.skippedCount == 2)
        #expect(allSkipped.hasComparableResult == false)
        #expect(allSkipped.deltaRSSMiB == nil)
        #expect(allSkipped.headline.contains("无可比较结果"))

        // 2. Partial success + memory increase (+MiB) + missing after sample + duplicate instanceKey
        let mixed = ResultReducer.reduce(steps: [
            StepExecutionResult(targetID: "sogou_input", instanceKey: "10:1", outcome: .quitConfirmedAndReopened, beforeRSSMiB: 400.0, afterRSSMiB: 60.0, message: "ok"),
            // Duplicate instanceKey must not be double-counted
            StepExecutionResult(targetID: "sogou_input", instanceKey: "10:1", outcome: .quitConfirmedAndReopened, beforeRSSMiB: 400.0, afterRSSMiB: 60.0, message: "dup"),
            // Rebounded higher (+20 MiB)
            StepExecutionResult(targetID: "applespell", instanceKey: "11:1", outcome: .quitConfirmedAndReopened, beforeRSSMiB: 40.0, afterRSSMiB: 60.0, message: "rebound"),
            // Missing after sample -> excluded from comparable sum
            StepExecutionResult(targetID: "quicklook", instanceKey: "12:1", outcome: .exitedAwaitingDemand, beforeRSSMiB: 100.0, afterRSSMiB: nil, message: "no after")
        ])
        #expect(mixed.completedCount == 3)
        #expect(mixed.comparableInstanceCount == 2)
        #expect(mixed.hasComparableResult == true)
        #expect(mixed.beforeRSSMiB == 440.0)
        #expect(mixed.afterRSSMiB == 120.0)
        #expect(mixed.deltaRSSMiB == -320.0)

        // 3. Net increase keeps explicit '+' sign
        let reboundOnly = ResultReducer.reduce(steps: [
            StepExecutionResult(targetID: "ishot", instanceKey: "20:1", outcome: .quitConfirmedAndReopened, beforeRSSMiB: 80.0, afterRSSMiB: 98.5, message: "ok")
        ])
        #expect(reboundOnly.deltaRSSMiB == 18.5)
        #expect(reboundOnly.headline.contains("+18.5 MiB"))

        // 4. Failed steps surface explicit failure count in headline
        let withFailure = ResultReducer.reduce(steps: [
            StepExecutionResult(targetID: "quicklook", instanceKey: "30:1", outcome: .exitedAwaitingDemand, beforeRSSMiB: 20.0, afterRSSMiB: 0.0, message: "ok"),
            StepExecutionResult(targetID: "applespell", instanceKey: "31:1", outcome: .failedOrUnconfirmed(.exitTimedOut), beforeRSSMiB: 100.0, afterRSSMiB: nil, message: "timeout")
        ])
        #expect(withFailure.failedCount == 1)
        #expect(withFailure.headline.contains("未确认 1 项"))
    }

    @Test("T09: 并发互斥、PlanToken 一次性防重放、旧窗口代次与非主框架拒绝")
    func concurrencyAndBridgeGuards() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()
        let spellSig = CodeSignatureInfo(isValid: true, isApplePlatform: true, signingIdentifier: "com.apple.AppleSpell", teamIdentifier: nil)
        let spellProc = ProcessIdentity(
            pid: 6100,
            ppid: 1,
            uid: 501,
            startTimeSec: 1000,
            startTimeUsec: 1,
            execPath: "/System/Library/Services/AppleSpell.service/Contents/MacOS/AppleSpell",
            bundleURL: URL(fileURLWithPath: "/System/Library/Services/AppleSpell.service"),
            bundleIdentifier: "com.apple.AppleSpell",
            signature: spellSig,
            rusage: TestFixtures.rusage(pid: 6100, rssMiB: 150)
        )

        let sigVerifier = MockCodeSignatureVerifier()
        sigVerifier.setRunningSignature(pid: 6100, info: spellSig)
        let inspector = MockProcessInspector(userProcesses: [spellProc])
        let spy = SpyActionController()
        spy.setAlive(spellProc, alive: true)
        spy.configure(onSigterm: { _ in
            spy.setAlive(spellProc, alive: false)
            inspector.setUserProcesses([])
        })

        let executor = SafeExecutor(
            catalog: catalog,
            processInspector: inspector,
            signatureVerifier: sigVerifier,
            guardrailProbe: MockGuardrailProbe(),
            actionController: spy,
            appDiscovery: MockAppDiscovery(),
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: SystemClock()
        )

        _ = await executor.captureSnapshot(windowGeneration: 1)

        // 1. Non-main frame rejected at preparePlan
        let nonMainPlan = await executor.preparePlan(selectedTargetIDs: ["applespell"], windowGeneration: 1, sourceIsMainFrame: false)
        switch nonMainPlan {
        case .success:
            Issue.record("Non-main frame must be rejected")
        case .failure(let reason):
            #expect(reason == .nonMainFrameRejected)
        }

        // 2. Valid plan -> execute once; replay & non-main & stale window rejected with 0 extra actions
        let plan = try await executor.preparePlan(selectedTargetIDs: ["applespell"], windowGeneration: 1, sourceIsMainFrame: true).get()

        let nonMainExec = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: false)
        #expect(nonMainExec.rejectedReason == .nonMainFrameRejected)
        #expect(spy.totalActionCount == 0)

        let staleExec = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 0, sourceIsMainFrame: true)
        #expect(staleExec.rejectedReason == .staleWindowGeneration)
        #expect(spy.totalActionCount == 0)

        let firstExec = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
        #expect(firstExec.rejectedReason == nil)
        #expect(spy.sigtermPIDs == [6100])

        let replayExec = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
        #expect(replayExec.rejectedReason == .invalidOrExpiredPlan)
        #expect(spy.sigtermPIDs == [6100])

        // 3. Concurrent double-click execution: only 1 runs, second gets .concurrentExecutionRejected
        inspector.setUserProcesses([spellProc])
        spy.setAlive(spellProc, alive: true)
        let spyConcurrent = SpyActionController()
        spyConcurrent.setAlive(spellProc, alive: true)
        // Keep alive slightly so first execution awaits clock.sleep
        let slowInspector = MockProcessInspector(userProcesses: [spellProc])
        let slowExecutor = SafeExecutor(
            catalog: catalog,
            processInspector: slowInspector,
            signatureVerifier: sigVerifier,
            guardrailProbe: MockGuardrailProbe(),
            actionController: spyConcurrent,
            appDiscovery: MockAppDiscovery(),
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: SystemClock()
        )
        _ = await slowExecutor.captureSnapshot(windowGeneration: 2)
        let pA = try await slowExecutor.preparePlan(selectedTargetIDs: ["applespell"], windowGeneration: 2, sourceIsMainFrame: true).get()
        let pB = try await slowExecutor.preparePlan(selectedTargetIDs: ["applespell"], windowGeneration: 2, sourceIsMainFrame: true).get()

        async let runA = slowExecutor.executePlan(tokenID: pA.token.id, windowGeneration: 2, sourceIsMainFrame: true)
        try? await Task.sleep(nanoseconds: 20_000_000)
        let runB = await slowExecutor.executePlan(tokenID: pB.token.id, windowGeneration: 2, sourceIsMainFrame: true)
        spyConcurrent.setAlive(spellProc, alive: false)
        let resA = await runA

        #expect(resA.rejectedReason == nil)
        #expect(runB.rejectedReason == .concurrentExecutionRejected)
        #expect(spyConcurrent.sigtermPIDs.count == 1)
    }

    @Test("平台无害集成自测：ProcInspector / SecCodeVerifier / SystemMetrics / 仅向测试自身 sleep 子进程发 SIGTERM")
    func harmlessPlatformIntegration() throws {
        let verifier = SecCodeVerifier()
        let inspector = ProcInspector(signatureVerifier: verifier)

        // 1. Inspect self PID via libproc & physical footprint probe
        let myPID = Darwin.getpid()
        let selfIdentity = inspector.inspectProcess(pid: myPID)
        #expect(selfIdentity != nil)
        #expect(selfIdentity?.uid == Darwin.getuid())
        #expect(selfIdentity?.rusage != nil)
        let footprint = ProcInspector.currentProcessPhysicalFootprintBytes()
        #expect(footprint != nil && footprint! > 0)

        // 2. Verify Dock.app Apple Platform signature on disk (read-only)
        let dockURL = URL(fileURLWithPath: "/System/Library/CoreServices/Dock.app")
        let dockSig = verifier.verifyBundleOnDisk(at: dockURL)
        #expect(dockSig?.isValid == true)
        #expect(dockSig?.isApplePlatform == true)
        #expect(dockSig?.signingIdentifier == "com.apple.dock")

        // 3. Collect live metrics via single-pass snapshot lists and verify hostname is sanitized
        let metricsCollector = SystemMetricsCollector()
        let lists = try inspector.captureProcessListsForSnapshot(uid: Darwin.getuid())
        #expect(!lists.user.isEmpty)
        #expect(lists.overview.count >= lists.user.count)
        let availability = metricsCollector.collectMetrics(from: lists.overview)
        guard case .available(let metrics) = availability else {
            Issue.record("Expected live SystemMetrics to be available: \(availability)")
            return
        }
        #expect(metrics.physicalMemoryBytes > 0)
        #expect((0...100).contains(metrics.memoryFreePercent))
        let realHost = ProcessInfo.processInfo.hostName
        #expect(!metrics.hardwareModelName.isEmpty)
        if !realHost.isEmpty {
            #expect(metrics.hardwareModelName != realHost)
        }

        // 4. Spawn a dedicated /bin/sleep sacrificial child process and cleanly terminate ONLY that child
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer {
            if child.isRunning {
                child.terminate()
            }
            child.waitUntilExit()
        }

        let childPID = child.processIdentifier
        let childIdentity = inspector.inspectProcess(pid: childPID)
        #expect(childIdentity != nil)
        #expect(childIdentity?.execPath.hasSuffix("/sleep") == true)

        let controller = MacOSActionController()
        let rc = controller.sendSigterm(pid: childPID)
        #expect(rc == 0)
        child.waitUntilExit()
        #expect(!child.isRunning)
    }

    @Test("关窗触发 invalidateWindowGeneration 立即推进代次并作废未执行计划")
    func windowGenerationInvalidationCancelsPendingPlans() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()
        let spellSig = CodeSignatureInfo(isValid: true, isApplePlatform: true, signingIdentifier: "com.apple.AppleSpell", teamIdentifier: nil)
        let spellProc = ProcessIdentity(
            pid: 6200,
            ppid: 1,
            uid: 501,
            startTimeSec: 1000,
            startTimeUsec: 1,
            execPath: "/System/Library/Services/AppleSpell.service/Contents/MacOS/AppleSpell",
            bundleURL: URL(fileURLWithPath: "/System/Library/Services/AppleSpell.service"),
            bundleIdentifier: "com.apple.AppleSpell",
            signature: spellSig,
            rusage: TestFixtures.rusage(pid: 6200, rssMiB: 120)
        )

        let sigVerifier = MockCodeSignatureVerifier()
        sigVerifier.setRunningSignature(pid: 6200, info: spellSig)
        let inspector = MockProcessInspector(userProcesses: [spellProc])
        let spy = SpyActionController()
        spy.setAlive(spellProc, alive: true)

        let executor = SafeExecutor(
            catalog: catalog,
            processInspector: inspector,
            signatureVerifier: sigVerifier,
            guardrailProbe: MockGuardrailProbe(),
            actionController: spy,
            appDiscovery: MockAppDiscovery(),
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: SystemClock()
        )

        _ = await executor.captureSnapshot(windowGeneration: 1)
        let plan = try await executor.preparePlan(selectedTargetIDs: ["applespell"], windowGeneration: 1, sourceIsMainFrame: true).get()

        await executor.invalidateWindowGeneration(1)
        let newGen = await executor.currentGeneration()
        #expect(newGen >= 2)

        let staleExec = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
        #expect(staleExec.rejectedReason == .staleWindowGeneration)

        let invalidatedExec = await executor.executePlan(tokenID: plan.token.id, windowGeneration: newGen, sourceIsMainFrame: true)
        #expect(invalidatedExec.rejectedReason == .invalidOrExpiredPlan)
        #expect(spy.totalActionCount == 0)
    }

    @Test("只读运行样本富化 WindowServer 与资源线索，且绝不污染可执行目标")
    func runtimeSamplesEnrichWindowServerAndCluesWithoutPollutingTargets() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()
        let spellSig = CodeSignatureInfo(isValid: true, isApplePlatform: true, signingIdentifier: "com.apple.AppleSpell", teamIdentifier: nil)
        let spellProc = ProcessIdentity(
            pid: 6301,
            ppid: 1,
            uid: 501,
            startTimeSec: 1000,
            startTimeUsec: 1,
            execPath: "/System/Library/Services/AppleSpell.service/Contents/MacOS/AppleSpell",
            bundleURL: URL(fileURLWithPath: "/System/Library/Services/AppleSpell.service"),
            bundleIdentifier: "com.apple.AppleSpell",
            signature: spellSig,
            rusage: TestFixtures.rusage(pid: 6301, rssMiB: 90)
        )
        let orphanCLI = ProcessIdentity(
            pid: 6302,
            ppid: 1,
            uid: 501,
            startTimeSec: 900,
            startTimeUsec: 1,
            execPath: "/usr/local/bin/orphan_build_tool",
            bundleURL: nil,
            bundleIdentifier: nil,
            signature: nil,
            rusage: TestFixtures.rusage(pid: 6302, rssMiB: 320)
        )

        let inspector = MockProcessInspector(userProcesses: [spellProc, orphanCLI])
        inspector.setRuntimeSamples([
            6301: ProcessRuntimeSample(pid: 6301, uid: 501, rssMiB: 90, cpuPercent: 0.2, elapsedSeconds: 3600, executablePath: spellProc.execPath),
            6302: ProcessRuntimeSample(pid: 6302, uid: 501, rssMiB: 320, cpuPercent: 85.0, elapsedSeconds: 2400, executablePath: orphanCLI.execPath),
            // Cross-UID WindowServer (UID 88) must appear in protected overview only, never in targets
            456: ProcessRuntimeSample(pid: 456, uid: 88, rssMiB: 245.5, cpuPercent: 22.0, elapsedSeconds: 90000, executablePath: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer")
        ])

        let metricsCollector = SystemMetricsCollector()
        let wsCheck = metricsCollector.collectMetrics(from: [], runtimeSamples: inspector.sampleReadOnlyRuntimeMetrics())
        if case .available(let liveM) = wsCheck {
            #expect(liveM.windowServerRSSMiB == 245.5)
            #expect(liveM.windowServerCPUPercent == 22.0)
        } else {
            Issue.record("Expected SystemMetricsCollector to aggregate WindowServer from runtimeSamples")
        }

        let executor = SafeExecutor(
            catalog: catalog,
            processInspector: inspector,
            signatureVerifier: MockCodeSignatureVerifier(),
            guardrailProbe: MockGuardrailProbe(),
            actionController: SpyActionController(),
            appDiscovery: MockAppDiscovery(),
            sessionChecker: MockSessionChecker(),
            metricsCollector: MockMetricsCollector(),
            clock: SystemClock()
        )

        let snap = await executor.captureSnapshot(windowGeneration: 1)
        let spellTarget = snap.targets.first(where: { $0.id == "applespell" })
        #expect(spellTarget?.maxElapsedSeconds == 3600)
        let hasWindowServer = snap.protected.contains { $0.name == "WindowServer" && $0.rssMiB == 245.5 }
        let hasLongRunningCLIClue = snap.clues.contains { $0.category == .longRunningCLI && $0.pid == 6302 }
        let hasProtectedInTargets = snap.targets.contains { $0.id.contains("windowserver") || $0.id.contains("orphan") }
        #expect(hasWindowServer)
        #expect(hasLongRunningCLIClue)
        #expect(!hasProtectedInTargets)
    }

    @Test("etime 时长解析与本机只读 sampleReadOnlyRuntimeMetrics 采集")
    func elapsedTimeParserAndLiveRuntimeSample() {
        let expectedHours: TimeInterval = 13 * 3600 + 4 * 60 + 17
        let expectedDays: TimeInterval = 3 * 86400 + 13 * 3600 + 4 * 60 + 17
        #expect(ProcInspector.parseElapsedSeconds("04:17") == 257)
        #expect(ProcInspector.parseElapsedSeconds("13:04:17") == expectedHours)
        #expect(ProcInspector.parseElapsedSeconds("03-13:04:17") == expectedDays)
        #expect(ProcInspector.parseElapsedSeconds("bad") == nil)

        let samples = ProcInspector().sampleReadOnlyRuntimeMetrics()
        #expect(!samples.isEmpty)
        let mySample = samples[Darwin.getpid()]
        #expect(mySample != nil)
        #expect(mySample?.uid == Darwin.getuid())
        #expect((mySample?.rssMiB ?? 0) > 0)
    }

    @Test("GuardrailProbe 过滤搜狗透明占位窗与 0x0 锚点，仅命中真实候选框/设置窗")
    func guardrailProbeFiltersHiddenInputMethodWindows() {
        let sogouGhostDot: [String: Any] = [
            "kCGWindowLayer": 2147483629,
            "kCGWindowAlpha": 0.0,
            "kCGWindowIsOnscreen": true,
            "kCGWindowBounds": ["Width": 36.0, "Height": 36.0]
        ]
        let sogouZeroAnchor: [String: Any] = [
            "kCGWindowLayer": 2147483629,
            "kCGWindowAlpha": 1.0,
            "kCGWindowIsOnscreen": true,
            "kCGWindowBounds": ["Width": 0.0, "Height": 0.0]
        ]
        let menuStatusIcon: [String: Any] = [
            "kCGWindowLayer": 25,
            "kCGWindowAlpha": 1.0,
            "kCGWindowIsOnscreen": true,
            "kCGWindowBounds": ["Width": 28.0, "Height": 22.0]
        ]
        let activeCandidateBar: [String: Any] = [
            "kCGWindowLayer": 2147483629,
            "kCGWindowAlpha": 1.0,
            "kCGWindowIsOnscreen": true,
            "kCGWindowBounds": ["Width": 320.0, "Height": 42.0]
        ]
        let preferenceWindow: [String: Any] = [
            "kCGWindowLayer": 0,
            "kCGWindowAlpha": 1.0,
            "kCGWindowIsOnscreen": true,
            "kCGWindowBounds": ["Width": 640.0, "Height": 480.0]
        ]

        #expect(GuardrailProbe.isRelevantVisibleInputMethodWindow(sogouGhostDot) == false)
        #expect(GuardrailProbe.isRelevantVisibleInputMethodWindow(sogouZeroAnchor) == false)
        #expect(GuardrailProbe.isRelevantVisibleInputMethodWindow(menuStatusIcon) == false)
        #expect(GuardrailProbe.isRelevantVisibleInputMethodWindow(activeCandidateBar) == true)
        #expect(GuardrailProbe.isRelevantVisibleInputMethodWindow(preferenceWindow) == true)
    }

    @Test("目标级汇总成对统计与全局归约口径一致，且无完成项时失败严格优先于跳过")
    func targetSummarizationPairsSamplesAndPrioritizesFailuresOrderIndependently() {
        let pairedStep = StepExecutionResult(
            targetID: "quicklook", instanceKey: "100:1", outcome: .quitConfirmedAndReopened,
            beforeRSSMiB: 100.0, afterRSSMiB: 80.0, message: "ok"
        )
        let unpairedStep = StepExecutionResult(
            targetID: "quicklook", instanceKey: "101:1", outcome: .quitConfirmedAndReopened,
            beforeRSSMiB: 50.0, afterRSSMiB: nil, message: "missing after"
        )
        let globalSummary = ResultReducer.reduce(steps: [pairedStep, unpairedStep])
        let targetSummary = ResultReducer.summarizeTargetSteps(targetID: "quicklook", steps: [pairedStep, unpairedStep])
        #expect(globalSummary.beforeRSSMiB == 100.0)
        #expect(globalSummary.afterRSSMiB == 80.0)
        #expect(targetSummary?.beforeRSSMiB == 100.0)
        #expect(targetSummary?.afterRSSMiB == 80.0)

        let skippedFirst = StepExecutionResult(
            targetID: "quicklook", instanceKey: "200:1", outcome: .skipped(.notRunning),
            beforeRSSMiB: nil, afterRSSMiB: nil, message: "skip"
        )
        let failedSecond = StepExecutionResult(
            targetID: "quicklook", instanceKey: "201:1", outcome: .failedOrUnconfirmed(.exitTimedOut),
            beforeRSSMiB: 90.0, afterRSSMiB: nil, message: "timeout"
        )
        let orderA = ResultReducer.summarizeTargetSteps(targetID: "quicklook", steps: [skippedFirst, failedSecond])
        let orderB = ResultReducer.summarizeTargetSteps(targetID: "quicklook", steps: [failedSecond, skippedFirst])
        #expect(orderA?.outcome == .failedOrUnconfirmed(.exitTimedOut))
        #expect(orderB?.outcome == .failedOrUnconfirmed(.exitTimedOut))
        #expect(orderA?.beforeRSSMiB == nil)
        #expect(orderB?.beforeRSSMiB == nil)
    }

    @Test("HardwareModelMapper 精准映射 Apple Silicon 全系机型不谎报 MacBook Pro")
    func hardwareModelMapperCoversAllAppleSiliconFamilies() {
        #expect(HardwareModelMapper.genericDisplayName(forHwModel: "Mac14,3") == "Mac mini (Apple Silicon)")
        #expect(HardwareModelMapper.genericDisplayName(forHwModel: "Mac16,10") == "Mac mini (Apple Silicon)")
        #expect(HardwareModelMapper.genericDisplayName(forHwModel: "Macmini9,1") == "Mac mini (Apple Silicon)")
        #expect(HardwareModelMapper.genericDisplayName(forHwModel: "Mac14,13") == "Mac Studio")
        #expect(HardwareModelMapper.genericDisplayName(forHwModel: "Mac15,14") == "Mac Studio")
        #expect(HardwareModelMapper.genericDisplayName(forHwModel: "Mac14,8") == "Mac Pro (Apple Silicon)")
        #expect(HardwareModelMapper.genericDisplayName(forHwModel: "Mac15,5") == "iMac (Apple Silicon)")
        #expect(HardwareModelMapper.genericDisplayName(forHwModel: "Mac14,2") == "MacBook Air (Apple Silicon)")
        #expect(HardwareModelMapper.genericDisplayName(forHwModel: "Mac16,12") == "MacBook Air (Apple Silicon)")
        #expect(HardwareModelMapper.genericDisplayName(forHwModel: "Mac15,6") == "MacBook Pro (Apple Silicon)")
        #expect(HardwareModelMapper.genericDisplayName(forHwModel: "MacBookPro18,1") == "MacBook Pro (Apple Silicon)")
        #expect(HardwareModelMapper.genericDisplayName(forHwModel: "Mac19,9") == "Mac (Apple Silicon)")
    }

    @Test("SemVer 预发布版本号比较顺序正确且自测路径自动脱敏用户目录")
    func semVerPreReleaseOrderingAndSelfTestPathSanitization() {
        #expect(AppVersionComparator.isNewer("1.0.0-rc.2", than: "1.0.0-rc.1"))
        #expect(AppVersionComparator.isNewer("1.0.0-rc.10", than: "1.0.0-rc.2"))
        #expect(AppVersionComparator.isNewer("1.0.0", than: "1.0.0-rc.1"))
        #expect(AppVersionComparator.isNewer("1.0.1", than: "1.0.0-rc.1"))
        #expect(!AppVersionComparator.isNewer("1.0.0-rc.1", than: "1.0.0"))
        #expect(!AppVersionComparator.isNewer("1.0.0-rc.1", than: "1.0.0-rc.1"))

        let homeURL = URL(fileURLWithPath: "/Users/alice/Applications/Demo.app")
        #expect(SelfTestRunner.sanitizeBundleURLForSelfTest(homeURL, homeDirectory: "/Users/alice") == "~/Applications/Demo.app")

        let otherUserURL = URL(fileURLWithPath: "/Users/bob/Applications/Demo.app")
        #expect(SelfTestRunner.sanitizeBundleURLForSelfTest(otherUserURL, homeDirectory: "/Users/alice") == "~/Applications/Demo.app")

        let volURL = URL(fileURLWithPath: "/").appendingPathComponent("Volumes/ExternalDisk/Apps/Demo.app")
        #expect(SelfTestRunner.sanitizeBundleURLForSelfTest(volURL, homeDirectory: "/Users/alice") == "<volume>/Apps/Demo.app")

        let sysAppsURL = URL(fileURLWithPath: "/Applications/Safari.app")
        #expect(SelfTestRunner.sanitizeBundleURLForSelfTest(sysAppsURL, homeDirectory: "/Users/alice") == "/Applications/Safari.app")
    }
}
