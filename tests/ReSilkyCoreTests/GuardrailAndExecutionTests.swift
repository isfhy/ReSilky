// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import Testing
@testable import ReSilkyCore

@Suite("T05 ~ T07 · 群晖四重护栏、采集隔离与可观察退出")
struct GuardrailAndExecutionTests {
    @Test("T05: 群晖四重 Fail-Closed OR 护栏全情景跳过，绿灯时仅优雅退出 UI 不碰扩展")
    func synologyFourFactorGuardrails() async throws {
        let synologyBundle = URL(fileURLWithPath: "/Users/test/Library/Application Support/SynologyDrive/SynologyDrive.app")
        let uiSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.synology.CloudStationUI", teamIdentifier: "X85BAK35Y4")
        let daemonSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "cloud-drive-daemon", teamIdentifier: "X85BAK35Y4")

        let uiProc = ProcessIdentity(
            pid: 4100,
            ppid: 1,
            uid: 501,
            startTimeSec: 1000,
            startTimeUsec: 1,
            execPath: "\(synologyBundle.path)/Contents/MacOS/cloud-drive-ui",
            bundleURL: synologyBundle,
            bundleIdentifier: "com.synology.CloudStationUI",
            signature: uiSig,
            rusage: TestFixtures.rusage(pid: 4100, startSec: 1000, startUsec: 1, rssMiB: 280)
        )
        let finderHelperProc = ProcessIdentity(
            pid: 4101,
            ppid: 1,
            uid: 501,
            startTimeSec: 1000,
            startTimeUsec: 2,
            execPath: "\(synologyBundle.path)/Contents/Resources/FinderHelper.app/Contents/MacOS/FinderHelper",
            bundleURL: synologyBundle.appendingPathComponent("Contents/Resources/FinderHelper.app"),
            bundleIdentifier: "com.synology.SynologyDrive.FinderHelper",
            signature: CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.synology.SynologyDrive.FinderHelper", teamIdentifier: "X85BAK35Y4"),
            rusage: TestFixtures.rusage(pid: 4101, startSec: 1000, startUsec: 2, rssMiB: 45)
        )
        let daemonT0 = TestFixtures.rusage(pid: 4102, startSec: 1000, startUsec: 3, cpuNs: 100_000_000, diskRead: 1000, diskWrite: 500, rssMiB: 90)
        let catalog = try TestFixtures.loadBuiltinCatalog()

        func runSynologyScenario(
            t0Log: SynologyLogStat,
            t1Log: SynologyLogStat,
            t1Daemons: [ProcessRusagePoint],
            advanceSeconds: TimeInterval = 2.0
        ) async throws -> (ExecutionReport, SpyActionController) {
            let clock = MockClock()
            let probe = MockGuardrailProbe()
            probe.setLogStat(t0Log)

            let inspector = MockProcessInspector(userProcesses: [uiProc, finderHelperProc], synologyDaemons: [daemonT0])
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 4100, info: uiSig)
            sigVerifier.setRunningSignature(pid: 4101, info: finderHelperProc.signature)
            sigVerifier.setRunningSignature(pid: 4102, info: daemonSig)
            sigVerifier.setDiskSignature(url: synologyBundle, info: uiSig)

            let appDiscovery = MockAppDiscovery()
            appDiscovery.setInstalledURLs([synologyBundle], forBundleIdentifier: "com.synology.CloudStationUI")
            let spy = SpyActionController()
            spy.setAlive(uiProc, alive: true)
            spy.configure(onGracefulTerminate: { id in
                spy.setAlive(id, alive: false)
                inspector.setUserProcesses([finderHelperProc])
            }, onReopen: { _ in
                let newUI = ProcessIdentity(
                    pid: 4199,
                    ppid: 1,
                    uid: 501,
                    startTimeSec: 1005,
                    startTimeUsec: 1,
                    execPath: uiProc.execPath,
                    bundleURL: synologyBundle,
                    bundleIdentifier: "com.synology.CloudStationUI",
                    signature: uiSig,
                    rusage: TestFixtures.rusage(pid: 4199, startSec: 1005, startUsec: 1, rssMiB: 110)
                )
                inspector.setUserProcesses([finderHelperProc, newUI])
            })

            let executor = SafeExecutor(
                catalog: catalog,
                processInspector: inspector,
                signatureVerifier: sigVerifier,
                guardrailProbe: probe,
                actionController: spy,
                appDiscovery: appDiscovery,
                sessionChecker: MockSessionChecker(),
                metricsCollector: MockMetricsCollector(),
                clock: clock
            )

            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["synology_drive"], windowGeneration: 1, sourceIsMainFrame: true).get()

            clock.advance(by: advanceSeconds)
            probe.setLogStat(t1Log)
            inspector.setSynologyDaemons(t1Daemons)

            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            return (report, spy)
        }

        let baseNow = MockClock().now()
        let calmLog = SynologyLogStat(status: .available, modificationDate: baseNow.addingTimeInterval(-180), inode: 99, sizeBytes: 4096)

        // 1. Missing log
        let (r1, s1) = try await runSynologyScenario(t0Log: .missing, t1Log: .missing, t1Daemons: [daemonT0])
        #expect(s1.totalActionCount == 0)
        #expect(r1.steps.first?.outcome == .skipped(.synologyLogUnavailable))

        // 2. Unreadable log
        let (r2, s2) = try await runSynologyScenario(t0Log: calmLog, t1Log: .unreadable, t1Daemons: [daemonT0])
        #expect(s2.totalActionCount == 0)
        #expect(r2.steps.first?.outcome == .skipped(.synologyLogUnavailable))

        // 3. Modified within 60s
        let recentLog = SynologyLogStat(status: .available, modificationDate: baseNow.addingTimeInterval(-10), inode: 99, sizeBytes: 4096)
        let (r3, s3) = try await runSynologyScenario(t0Log: recentLog, t1Log: recentLog, t1Daemons: [daemonT0])
        #expect(s3.totalActionCount == 0)
        #expect(r3.steps.first?.outcome == .skipped(.synologyLogRecentlyModified))

        // 4. Future timestamp
        let futureLog = SynologyLogStat(status: .available, modificationDate: baseNow.addingTimeInterval(600), inode: 99, sizeBytes: 4096)
        let (r4, s4) = try await runSynologyScenario(t0Log: futureLog, t1Log: futureLog, t1Daemons: [daemonT0])
        #expect(s4.totalActionCount == 0)
        #expect(r4.steps.first?.outcome == .skipped(.synologyLogRecentlyModified))

        // 5. Log rotated between t0 -> t1
        let rotatedLog = SynologyLogStat(status: .available, modificationDate: baseNow.addingTimeInterval(-180), inode: 100, sizeBytes: 128)
        let (r5, s5) = try await runSynologyScenario(t0Log: calmLog, t1Log: rotatedLog, t1Daemons: [daemonT0])
        #expect(s5.totalActionCount == 0)
        #expect(r5.steps.first?.outcome == .skipped(.synologyLogRotatedOrChanged))

        // 6. Low CPU but disk IO > 0
        let ioDaemon = TestFixtures.rusage(pid: 4102, startSec: 1000, startUsec: 3, cpuNs: 100_000_000, diskRead: 1000, diskWrite: 512, rssMiB: 90)
        let (r6, s6) = try await runSynologyScenario(t0Log: calmLog, t1Log: calmLog, t1Daemons: [ioDaemon])
        #expect(s6.totalActionCount == 0)
        #expect(r6.steps.first?.outcome == .skipped(.synologyDaemonDiskIOActive))

        // 7. High CPU (> 1%) with zero disk IO (over 2.0s window, +50_000_000 ns = 2.5% CPU)
        let busyDaemon = TestFixtures.rusage(pid: 4102, startSec: 1000, startUsec: 3, cpuNs: 150_000_000, diskRead: 1000, diskWrite: 500, rssMiB: 90)
        let (r7, s7) = try await runSynologyScenario(t0Log: calmLog, t1Log: calmLog, t1Daemons: [busyDaemon], advanceSeconds: 2.0)
        #expect(s7.totalActionCount == 0)
        #expect(r7.steps.first?.outcome == .skipped(.synologyDaemonBusyCPU))

        // 8. Burst new daemon appearing in t0 -> t1
        let burstDaemon = TestFixtures.rusage(pid: 4109, startSec: 1001, startUsec: 9, cpuNs: 10_000_000, diskRead: 0, diskWrite: 0, rssMiB: 30)
        let (r8, s8) = try await runSynologyScenario(t0Log: calmLog, t1Log: calmLog, t1Daemons: [daemonT0, burstDaemon])
        #expect(s8.totalActionCount == 0)
        #expect(r8.steps.first?.outcome == .skipped(.synologyBurstOrMissingSample))

        // 9. All 4 checks green (0.5% CPU, 0 IO, calm log > 60s): ONLY graceful quit cloud-drive-ui + reopen; FinderHelper NEVER touched
        let calmDaemonT1 = TestFixtures.rusage(pid: 4102, startSec: 1000, startUsec: 3, cpuNs: 105_000_000, diskRead: 1000, diskWrite: 500, rssMiB: 90)
        let (r9, s9) = try await runSynologyScenario(t0Log: calmLog, t1Log: calmLog, t1Daemons: [calmDaemonT1], advanceSeconds: 2.0)
        #expect(s9.sigtermPIDs.isEmpty) // never falls back to SIGTERM
        #expect(s9.gracefulTerminatePIDs == [4100]) // never touches 4101 FinderHelper or 4102 daemon
        #expect(s9.reopenedURLs == [synologyBundle])
        #expect(r9.steps.first?.outcome == .quitConfirmedAndReopened)
    }

    @Test("T06: 采集故障返回 .unavailable 并禁用执行，绝不给出假 99 分")
    func collectionFailureExplicitUnavailable() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()
        let metricsCollector = MockMetricsCollector(availability: .unavailable(reason: "memory_pressure 超时 (> 1.5s)"))
        let executor = SafeExecutor(
            catalog: catalog,
            processInspector: MockProcessInspector(),
            signatureVerifier: MockCodeSignatureVerifier(),
            guardrailProbe: MockGuardrailProbe(),
            actionController: SpyActionController(),
            appDiscovery: MockAppDiscovery(),
            sessionChecker: MockSessionChecker(),
            metricsCollector: metricsCollector,
            clock: MockClock()
        )

        let snap = await executor.captureSnapshot(windowGeneration: 1)
        #expect(snap.canExecute == false)
        #expect(snap.healthScore == nil)
        #expect(snap.availability.isAvailable == false)

        let planResult = await executor.preparePlan(selectedTargetIDs: ["quicklook"], windowGeneration: 1, sourceIsMainFrame: true)
        switch planResult {
        case .success:
            Issue.record("Expected preparePlan to fail when snapshot is unavailable")
        case .failure(let reason):
            #expect(reason == .invalidOrExpiredPlan)
        }
    }

    @Test("T07: 拒退绝不强杀、已自动重建不重复重开、重开失败给出恢复入口、按需服务退出等待重拉")
    func exitAndReopenObservation() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()
        let ishotURL = URL(fileURLWithPath: "/Applications/iShot.app")
        let ishotSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "cn.better365.ishot", teamIdentifier: "4K6FWZU8C4")
        let ishotProc = ProcessIdentity(
            pid: 5100,
            ppid: 1,
            uid: 501,
            startTimeSec: 1000,
            startTimeUsec: 1,
            execPath: "/Applications/iShot.app/Contents/MacOS/iShot",
            bundleURL: ishotURL,
            bundleIdentifier: "cn.better365.ishot",
            signature: ishotSig,
            rusage: TestFixtures.rusage(pid: 5100, rssMiB: 160)
        )

        // 1. Quit declined / timeout -> NO sigterm fallback
        do {
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 5100, info: ishotSig)
            sigVerifier.setDiskSignature(url: ishotURL, info: ishotSig)
            let appDiscovery = MockAppDiscovery()
            appDiscovery.setInstalledURLs([ishotURL], forBundleIdentifier: "cn.better365.ishot")
            let spy = SpyActionController()
            spy.setAlive(ishotProc, alive: true)
            spy.configure(gracefulTerminateSucceeds: false)

            let executor = SafeExecutor(
                catalog: catalog,
                processInspector: MockProcessInspector(userProcesses: [ishotProc]),
                signatureVerifier: sigVerifier,
                guardrailProbe: MockGuardrailProbe(),
                actionController: spy,
                appDiscovery: appDiscovery,
                sessionChecker: MockSessionChecker(),
                metricsCollector: MockMetricsCollector(),
                clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["ishot"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.gracefulTerminatePIDs == [5100])
            #expect(spy.sigtermPIDs.isEmpty)
            #expect(spy.reopenedURLs.isEmpty)
            #expect(report.steps.first?.outcome == .failedOrUnconfirmed(.quitDeclinedOrTimedOut))
        }

        // 2. Auto-restarted by launcher/system after quit -> do NOT call reopenApplication twice
        do {
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 5100, info: ishotSig)
            sigVerifier.setDiskSignature(url: ishotURL, info: ishotSig)
            let appDiscovery = MockAppDiscovery()
            appDiscovery.setInstalledURLs([ishotURL], forBundleIdentifier: "cn.better365.ishot")
            let inspector = MockProcessInspector(userProcesses: [ishotProc])
            let spy = SpyActionController()
            spy.setAlive(ishotProc, alive: true)
            spy.configure(onGracefulTerminate: { id in
                spy.setAlive(id, alive: false)
                let autoRespawned = ProcessIdentity(
                    pid: 5105, ppid: 1, uid: 501, startTimeSec: 1002, startTimeUsec: 1,
                    execPath: ishotProc.execPath, bundleURL: ishotURL, bundleIdentifier: "cn.better365.ishot",
                    signature: ishotSig, rusage: TestFixtures.rusage(pid: 5105, rssMiB: 50)
                )
                inspector.setUserProcesses([autoRespawned])
            })

            let executor = SafeExecutor(
                catalog: catalog,
                processInspector: inspector,
                signatureVerifier: sigVerifier,
                guardrailProbe: MockGuardrailProbe(),
                actionController: spy,
                appDiscovery: appDiscovery,
                sessionChecker: MockSessionChecker(),
                metricsCollector: MockMetricsCollector(),
                clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["ishot"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.gracefulTerminatePIDs == [5100])
            #expect(spy.reopenedURLs.isEmpty)
            #expect(report.steps.first?.outcome == .quitConfirmedAndReopened)
        }

        // 3. Reopen failed -> returns recoveryBundleURL
        do {
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 5100, info: ishotSig)
            sigVerifier.setDiskSignature(url: ishotURL, info: ishotSig)
            let appDiscovery = MockAppDiscovery()
            appDiscovery.setInstalledURLs([ishotURL], forBundleIdentifier: "cn.better365.ishot")
            let inspector = MockProcessInspector(userProcesses: [ishotProc])
            let spy = SpyActionController()
            spy.setAlive(ishotProc, alive: true)
            spy.configure(reopenSucceeds: false, onGracefulTerminate: { id in
                spy.setAlive(id, alive: false)
                inspector.setUserProcesses([])
            })

            let executor = SafeExecutor(
                catalog: catalog,
                processInspector: inspector,
                signatureVerifier: sigVerifier,
                guardrailProbe: MockGuardrailProbe(),
                actionController: spy,
                appDiscovery: appDiscovery,
                sessionChecker: MockSessionChecker(),
                metricsCollector: MockMetricsCollector(),
                clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["ishot"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(report.steps.first?.outcome == .failedOrUnconfirmed(.reopenFailed(recoveryBundleURL: ishotURL)))
        }

        // 4. On-demand service (AppleSpell) exited and did not immediately respawn -> .exitedAwaitingDemand
        do {
            let spellSig = CodeSignatureInfo(isValid: true, isApplePlatform: true, signingIdentifier: "com.apple.AppleSpell", teamIdentifier: nil)
            let spellProc = ProcessIdentity(
                pid: 5200,
                ppid: 1,
                uid: 501,
                startTimeSec: 1000,
                startTimeUsec: 1,
                execPath: "/System/Library/Services/AppleSpell.service/Contents/MacOS/AppleSpell",
                bundleURL: URL(fileURLWithPath: "/System/Library/Services/AppleSpell.service"),
                bundleIdentifier: "com.apple.AppleSpell",
                signature: spellSig,
                rusage: TestFixtures.rusage(pid: 5200, rssMiB: 165)
            )
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 5200, info: spellSig)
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
                clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["applespell"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.sigtermPIDs == [5200])
            #expect(report.steps.first?.outcome == .exitedAwaitingDemand)
        }
    }

    @Test("Apple 系统服务忽略 SIGTERM 时先复核三元组再发 SIGINT，三方应用绝不回退 SIGINT")
    func applePlatformSigtermIgnoredFallsBackToSigintAfterReverify() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()
        let spellSig = CodeSignatureInfo(isValid: true, isApplePlatform: true, signingIdentifier: "com.apple.AppleSpell", teamIdentifier: nil)
        let spellProc = ProcessIdentity(
            pid: 5300,
            ppid: 1,
            uid: 501,
            startTimeSec: 1000,
            startTimeUsec: 1,
            execPath: "/System/Library/Services/AppleSpell.service/Contents/MacOS/AppleSpell",
            bundleURL: URL(fileURLWithPath: "/System/Library/Services/AppleSpell.service"),
            bundleIdentifier: "com.apple.AppleSpell",
            signature: spellSig,
            rusage: TestFixtures.rusage(pid: 5300, rssMiB: 120)
        )

        // 1. AppleSpell ignoring SIGTERM -> SIGTERM times out -> 1ms re-verify passes -> SIGINT succeeds
        do {
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 5300, info: spellSig)
            let inspector = MockProcessInspector(userProcesses: [spellProc])
            let spy = SpyActionController()
            spy.setAlive(spellProc, alive: true)
            spy.setIgnoringSigterm(pid: 5300, ignoring: true)
            spy.configure(onSigint: { _ in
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
                clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["applespell"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.sigtermPIDs == [5300])
            #expect(spy.sigintPIDs == [5300])
            #expect(report.steps.first?.outcome == .exitedAwaitingDemand)
            #expect(report.summary.completedCount == 1)
            #expect(report.summary.failedCount == 0)
        }

        // 2. Identity drifts during SIGTERM wait -> SIGINT must NOT be sent
        do {
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 5300, info: spellSig)
            let inspector = MockProcessInspector(userProcesses: [spellProc])
            let spy = SpyActionController()
            spy.setAlive(spellProc, alive: true)
            spy.setIgnoringSigterm(pid: 5300, ignoring: true)
            spy.configure(onSigterm: { _ in
                let replaced = ProcessIdentity(
                    pid: 5300,
                    ppid: 1,
                    uid: 501,
                    startTimeSec: 2000,
                    startTimeUsec: 9,
                    execPath: spellProc.execPath,
                    bundleURL: spellProc.bundleURL,
                    bundleIdentifier: spellProc.bundleIdentifier,
                    signature: spellSig,
                    rusage: spellProc.rusage
                )
                inspector.setUserProcesses([replaced])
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
                clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["applespell"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.sigtermPIDs == [5300])
            #expect(spy.sigintPIDs.isEmpty)
            #expect(report.steps.first?.outcome == .skipped(.identityChanged))
        }

        // 3. Third-party app (SogouInput) ignoring SIGTERM -> NEVER calls sendInterruptToAppleService
        do {
            let sogouURL = URL(fileURLWithPath: "/Library/Input Methods/SogouInput.app")
            let sogouSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.sogou.inputmethod.sogou", teamIdentifier: "DFD88F82SU")
            let sogouProc = ProcessIdentity(
                pid: 5400,
                ppid: 1,
                uid: 501,
                startTimeSec: 1000,
                startTimeUsec: 1,
                execPath: "/Library/Input Methods/SogouInput.app/Contents/MacOS/SogouInput",
                bundleURL: sogouURL,
                bundleIdentifier: "com.sogou.inputmethod.sogou",
                signature: sogouSig,
                rusage: TestFixtures.rusage(pid: 5400, rssMiB: 260)
            )
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 5400, info: sogouSig)
            let appDiscovery = MockAppDiscovery()
            appDiscovery.setInstalledURLs([sogouURL], forBundleIdentifier: "com.sogou.inputmethod.sogou")
            let spy = SpyActionController()
            spy.setAlive(sogouProc, alive: true)
            spy.setIgnoringSigterm(pid: 5400, ignoring: true)

            let executor = SafeExecutor(
                catalog: catalog,
                processInspector: MockProcessInspector(userProcesses: [sogouProc]),
                signatureVerifier: sigVerifier,
                guardrailProbe: MockGuardrailProbe(),
                actionController: spy,
                appDiscovery: appDiscovery,
                sessionChecker: MockSessionChecker(),
                metricsCollector: MockMetricsCollector(),
                clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["sogou_input"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.sigtermPIDs == [5400])
            #expect(spy.sigintPIDs.isEmpty)
            #expect(report.steps.first?.outcome == .failedOrUnconfirmed(.exitTimedOut))
        }
    }

    @Test("QuickLook 多进程各自按独立 execPath 核算 post-RSS 不串算，且按目标汇总不互相覆盖")
    func multiProcessQuickLookIndependentPostRSSAndSummarization() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()
        let agentPath = "/System/Library/Frameworks/QuickLookThumbnailing.framework/Support/com.apple.quicklook.ThumbnailsAgent"
        let extPath = "/System/Library/ExtensionKit/Extensions/ImageThumbnailExtension.appex/Contents/MacOS/ImageThumbnailExtension"
        let agentSig = CodeSignatureInfo(isValid: true, isApplePlatform: true, signingIdentifier: "com.apple.quicklook.ThumbnailsAgent", teamIdentifier: nil)
        let extSig = CodeSignatureInfo(isValid: true, isApplePlatform: true, signingIdentifier: "com.apple.quicklook.thumbnail.ImageExtension", teamIdentifier: nil)

        let agentProc = ProcessIdentity(
            pid: 5501, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
            execPath: agentPath, bundleURL: nil, bundleIdentifier: nil,
            signature: agentSig, rusage: TestFixtures.rusage(pid: 5501, startSec: 1000, startUsec: 1, rssMiB: 16.0)
        )
        let extProc = ProcessIdentity(
            pid: 5502, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 2,
            execPath: extPath,
            bundleURL: URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions/ImageThumbnailExtension.appex"),
            bundleIdentifier: "com.apple.quicklook.thumbnail.ImageExtension",
            signature: extSig, rusage: TestFixtures.rusage(pid: 5502, startSec: 1000, startUsec: 2, rssMiB: 6.0)
        )

        let sigVerifier = MockCodeSignatureVerifier()
        sigVerifier.setRunningSignature(pid: 5501, info: agentSig)
        sigVerifier.setRunningSignature(pid: 5502, info: extSig)
        let inspector = MockProcessInspector(userProcesses: [agentProc, extProc])
        let spy = SpyActionController()
        spy.setAlive(agentProc, alive: true)
        spy.setAlive(extProc, alive: true)
        spy.setIgnoringSigterm(pid: 5501, ignoring: true)

        // Scenario: ImageThumbnailExtension exits cleanly (and stays exited, 0 MiB); ThumbnailsAgent fails/times out (remains 16 MiB)
        spy.configure(onSigterm: { pid in
            if pid == 5502 {
                spy.setAlive(extProc, alive: false)
                inspector.setUserProcesses([agentProc])
            }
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
            clock: MockClock()
        )

        _ = await executor.captureSnapshot(windowGeneration: 1)
        let plan = try await executor.preparePlan(selectedTargetIDs: ["quicklook"], windowGeneration: 1, sourceIsMainFrame: true).get()
        let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)

        let extStep = report.steps.first(where: { $0.instanceKey == extProc.instanceKey })
        let agentStep = report.steps.first(where: { $0.instanceKey == agentProc.instanceKey })
        #expect(extStep?.outcome == .exitedAwaitingDemand)
        #expect(extStep?.afterRSSMiB == 0.0) // Must NOT include ThumbnailsAgent's 16 MiB!
        #expect(agentStep?.outcome == .failedOrUnconfirmed(.exitTimedOut))

        let summarized = ResultReducer.summarizeByTarget(steps: report.steps, orderedTargetIDs: ["quicklook"])
        #expect(summarized.count == 1)
        #expect(summarized[0].beforeRSSMiB == 6.0)
        #expect(summarized[0].afterRSSMiB == 0.0)
        #expect(summarized[0].message.contains("部分完成"))
    }

    @Test("群晖 t1 空样本或守护进程集合变动严格 Fail-Closed 跳过")
    func synologyEmptyOrChangedT1DaemonsBlocked() async throws {
        let synologyBundle = URL(fileURLWithPath: "/Users/test/Library/Application Support/SynologyDrive/SynologyDrive.app")
        let uiSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.synology.CloudStationUI", teamIdentifier: "X85BAK35Y4")
        let uiProc = ProcessIdentity(
            pid: 7100, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
            execPath: "\(synologyBundle.path)/Contents/MacOS/cloud-drive-ui",
            bundleURL: synologyBundle, bundleIdentifier: "com.synology.CloudStationUI",
            signature: uiSig, rusage: TestFixtures.rusage(pid: 7100, startSec: 1000, startUsec: 1, rssMiB: 250)
        )
        let daemonA = TestFixtures.rusage(pid: 7101, startSec: 1000, startUsec: 2, cpuNs: 100_000_000, rssMiB: 80)
        let daemonB = TestFixtures.rusage(pid: 7102, startSec: 1000, startUsec: 3, cpuNs: 100_000_000, rssMiB: 60)
        let baseNow = MockClock().now()
        let calmLog = SynologyLogStat(status: .available, modificationDate: baseNow.addingTimeInterval(-180), inode: 88, sizeBytes: 2048)
        let catalog = try TestFixtures.loadBuiltinCatalog()

        func run(t0Daemons: [ProcessRusagePoint], t1Daemons: [ProcessRusagePoint]) async throws -> (ExecutionReport, SpyActionController) {
            let clock = MockClock()
            let probe = MockGuardrailProbe()
            probe.setLogStat(calmLog)
            let inspector = MockProcessInspector(userProcesses: [uiProc], synologyDaemons: t0Daemons)
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 7100, info: uiSig)
            sigVerifier.setDiskSignature(url: synologyBundle, info: uiSig)
            let appDiscovery = MockAppDiscovery()
            appDiscovery.setInstalledURLs([synologyBundle], forBundleIdentifier: "com.synology.CloudStationUI")
            let spy = SpyActionController()
            spy.setAlive(uiProc, alive: true)

            let executor = SafeExecutor(
                catalog: catalog,
                processInspector: inspector,
                signatureVerifier: sigVerifier,
                guardrailProbe: probe,
                actionController: spy,
                appDiscovery: appDiscovery,
                sessionChecker: MockSessionChecker(),
                metricsCollector: MockMetricsCollector(),
                clock: clock
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["synology_drive"], windowGeneration: 1, sourceIsMainFrame: true).get()
            clock.advance(by: 2.0)
            inspector.setSynologyDaemons(t1Daemons)
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            return (report, spy)
        }

        // Case 1: t0 non-empty, t1 empty -> blocked
        let (rEmpty, sEmpty) = try await run(t0Daemons: [daemonA], t1Daemons: [])
        #expect(sEmpty.totalActionCount == 0)
        #expect(rEmpty.steps.first?.outcome == .skipped(.synologyBurstOrMissingSample))

        // Case 2: t0 has 2 daemons, t1 drops 1 daemon -> blocked
        let (rChurn, sChurn) = try await run(t0Daemons: [daemonA, daemonB], t1Daemons: [daemonA])
        #expect(sChurn.totalActionCount == 0)
        #expect(rChurn.steps.first?.outcome == .skipped(.synologyBurstOrMissingSample))
    }

    @Test("执行后 rusage 缺样或枚举异常绝不记零虚报释放，ps 采样异常返回 .unavailable")
    func missingPostRusageAndRuntimeSampleFailureAreHonest() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()

        // 1. Reopened app exists in post snapshot with rusage == nil -> afterRSSMiB must be nil (NOT -160 MiB)
        do {
            let ishotURL = URL(fileURLWithPath: "/Applications/iShot.app")
            let ishotSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "cn.better365.ishot", teamIdentifier: "4K6FWZU8C4")
            let beforeProc = ProcessIdentity(
                pid: 7200, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
                execPath: "/Applications/iShot.app/Contents/MacOS/iShot",
                bundleURL: ishotURL, bundleIdentifier: "cn.better365.ishot",
                signature: ishotSig, rusage: TestFixtures.rusage(pid: 7200, rssMiB: 160)
            )
            let afterMissingRusage = ProcessIdentity(
                pid: 7209, ppid: 1, uid: 501, startTimeSec: 1005, startTimeUsec: 1,
                execPath: beforeProc.execPath,
                bundleURL: ishotURL, bundleIdentifier: "cn.better365.ishot",
                signature: ishotSig, rusage: nil
            )
            let inspector = MockProcessInspector(userProcesses: [beforeProc])
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 7200, info: ishotSig)
            sigVerifier.setDiskSignature(url: ishotURL, info: ishotSig)
            let appDiscovery = MockAppDiscovery()
            appDiscovery.setInstalledURLs([ishotURL], forBundleIdentifier: "cn.better365.ishot")
            let spy = SpyActionController()
            spy.setAlive(beforeProc, alive: true)
            spy.configure(
                onGracefulTerminate: { id in
                    spy.setAlive(id, alive: false)
                    inspector.setUserProcesses([])
                },
                onReopen: { _ in
                    inspector.setUserProcesses([afterMissingRusage])
                }
            )

            let executor = SafeExecutor(
                catalog: catalog,
                processInspector: inspector,
                signatureVerifier: sigVerifier,
                guardrailProbe: MockGuardrailProbe(),
                actionController: spy,
                appDiscovery: appDiscovery,
                sessionChecker: MockSessionChecker(),
                metricsCollector: MockMetricsCollector(),
                clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["ishot"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(report.steps.first?.outcome == .quitConfirmedAndReopened)
            #expect(report.steps.first?.afterRSSMiB == nil)
            #expect(report.summary.completedCount == 1)
            #expect(report.summary.hasComparableResult == false)
            #expect(report.summary.deltaRSSMiB == nil)
        }

        // 2. Multi-process same execPath where one respawned process lacks rusage -> afterRSSMiB must be nil
        do {
            let spellPath = "/System/Library/Services/AppleSpell.service/Contents/MacOS/AppleSpell"
            let spellSig = CodeSignatureInfo(isValid: true, isApplePlatform: true, signingIdentifier: "com.apple.AppleSpell", teamIdentifier: nil)
            let beforeSpell = ProcessIdentity(
                pid: 7300, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
                execPath: spellPath, bundleURL: URL(fileURLWithPath: "/System/Library/Services/AppleSpell.service"),
                bundleIdentifier: "com.apple.AppleSpell", signature: spellSig,
                rusage: TestFixtures.rusage(pid: 7300, rssMiB: 120)
            )
            let respawnWithRusage = ProcessIdentity(
                pid: 7301, ppid: 1, uid: 501, startTimeSec: 1002, startTimeUsec: 1,
                execPath: spellPath, bundleURL: beforeSpell.bundleURL,
                bundleIdentifier: "com.apple.AppleSpell", signature: spellSig,
                rusage: TestFixtures.rusage(pid: 7301, rssMiB: 40)
            )
            let respawnNoRusage = ProcessIdentity(
                pid: 7302, ppid: 1, uid: 501, startTimeSec: 1002, startTimeUsec: 2,
                execPath: spellPath, bundleURL: beforeSpell.bundleURL,
                bundleIdentifier: "com.apple.AppleSpell", signature: spellSig,
                rusage: nil
            )
            let inspector = MockProcessInspector(userProcesses: [beforeSpell])
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 7300, info: spellSig)
            let spy = SpyActionController()
            spy.setAlive(beforeSpell, alive: true)
            spy.configure(onSigterm: { _ in
                spy.setAlive(beforeSpell, alive: false)
                inspector.setUserProcesses([respawnWithRusage, respawnNoRusage])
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
                clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["applespell"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(report.steps.first?.outcome == .quitConfirmedAndReopened)
            #expect(report.steps.first?.afterRSSMiB == nil)
            #expect(report.summary.hasComparableResult == false)
        }

        // 3. Post-execution process enumeration throws error -> exitedAwaitingDemand gets afterRSSMiB == nil
        do {
            let spellPath = "/System/Library/Services/AppleSpell.service/Contents/MacOS/AppleSpell"
            let spellSig = CodeSignatureInfo(isValid: true, isApplePlatform: true, signingIdentifier: "com.apple.AppleSpell", teamIdentifier: nil)
            let beforeSpell = ProcessIdentity(
                pid: 7400, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
                execPath: spellPath, bundleURL: URL(fileURLWithPath: "/System/Library/Services/AppleSpell.service"),
                bundleIdentifier: "com.apple.AppleSpell", signature: spellSig,
                rusage: TestFixtures.rusage(pid: 7400, rssMiB: 95)
            )
            let inspector = MockProcessInspector(userProcesses: [beforeSpell])
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 7400, info: spellSig)
            let spy = SpyActionController()
            spy.setAlive(beforeSpell, alive: true)
            spy.configure(onSigterm: { _ in
                spy.setAlive(beforeSpell, alive: false)
                inspector.setListError(NSError(domain: "Test", code: 5))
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
                clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["applespell"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(report.steps.first?.outcome == .exitedAwaitingDemand)
            #expect(report.steps.first?.afterRSSMiB == nil)
            #expect(report.summary.hasComparableResult == false)
        }

        // 4. ps runtime sample error -> captureSnapshot returns .unavailable and disables execution
        do {
            let inspector = MockProcessInspector()
            inspector.setRuntimeSampleError(NSError(domain: "Test", code: 99, userInfo: [NSLocalizedDescriptionKey: "ps 超时"]))
            let executor = SafeExecutor(
                catalog: catalog,
                processInspector: inspector,
                signatureVerifier: MockCodeSignatureVerifier(),
                guardrailProbe: MockGuardrailProbe(),
                actionController: SpyActionController(),
                appDiscovery: MockAppDiscovery(),
                sessionChecker: MockSessionChecker(),
                metricsCollector: MockMetricsCollector(),
                clock: MockClock()
            )
            let snap = await executor.captureSnapshot(windowGeneration: 1)
            #expect(snap.availability.isAvailable == false)
            #expect(snap.canExecute == false)
            #expect(snap.healthScore == nil)
        }
    }

    @Test("群晖缺 daemon 与长间隔拒绝、输入法窗口未知 Fail-Closed、退出状态未知禁止误判成功")
    func synologyRoleInputFailClosedAndLivenessUnknown() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()

        // 1. Only cloud-drive-ui sample (missing cloud-drive-daemon) -> blocked Fail-Closed
        do {
            let synologyBundle = URL(fileURLWithPath: "/Users/test/Library/Application Support/SynologyDrive/SynologyDrive.app")
            let uiSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.synology.CloudStationUI", teamIdentifier: "X85BAK35Y4")
            let uiProc = ProcessIdentity(
                pid: 4200, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
                execPath: "\(synologyBundle.path)/Contents/MacOS/cloud-drive-ui",
                bundleURL: synologyBundle, bundleIdentifier: "com.synology.CloudStationUI", signature: uiSig,
                rusage: TestFixtures.rusage(pid: 4200, rssMiB: 260, executableName: "cloud-drive-ui")
            )
            let uiOnlySample = TestFixtures.rusage(pid: 4200, cpuNs: 10_000_000, rssMiB: 260, executableName: "cloud-drive-ui")
            let baseNow = MockClock().now()
            let calmLog = SynologyLogStat(status: .available, modificationDate: baseNow.addingTimeInterval(-180), inode: 99, sizeBytes: 4096)

            let clock = MockClock()
            let probe = MockGuardrailProbe()
            probe.setLogStat(calmLog)
            let inspector = MockProcessInspector(userProcesses: [uiProc], synologyDaemons: [uiOnlySample])
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 4200, info: uiSig)
            sigVerifier.setDiskSignature(url: synologyBundle, info: uiSig)
            let appDiscovery = MockAppDiscovery()
            appDiscovery.setInstalledURLs([synologyBundle], forBundleIdentifier: "com.synology.CloudStationUI")
            let spy = SpyActionController()
            spy.setAlive(uiProc, alive: true)

            let executor = SafeExecutor(
                catalog: catalog, processInspector: inspector, signatureVerifier: sigVerifier,
                guardrailProbe: probe, actionController: spy, appDiscovery: appDiscovery,
                sessionChecker: MockSessionChecker(), metricsCollector: MockMetricsCollector(), clock: clock
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["synology_drive"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.totalActionCount == 0)
            #expect(report.steps.first?.outcome == .skipped(.synologyBurstOrMissingSample))

            // Evaluator rejects overly long dt (600s) directly to prevent CPU dilution
            let t0 = SynologyBaselineSnapshot(capturedAt: baseNow, logStat: calmLog, daemonSamples: [TestFixtures.rusage(pid: 4202, cpuNs: 100_000_000)])
            let t1 = [TestFixtures.rusage(pid: 4202, cpuNs: 180_000_000)]
            let staleEval = GuardrailEvaluator.evaluateSynology(t0: t0, t1LogStat: calmLog, t1Daemons: t1, now: baseNow.addingTimeInterval(600))
            #expect(!staleEval.allow)
            #expect(staleEval.skipReason == .synologyBurstOrMissingSample)
        }

        // 2. Input method window probe .unavailable -> Fail-Closed skip
        do {
            let sogouURL = URL(fileURLWithPath: "/Library/Input Methods/SogouInput.app")
            let sogouSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.sogou.inputmethod.sogou", teamIdentifier: "DFD88F82SU")
            let sogouProc = ProcessIdentity(
                pid: 4300, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
                execPath: "/Library/Input Methods/SogouInput.app/Contents/MacOS/SogouInput",
                bundleURL: sogouURL, bundleIdentifier: "com.sogou.inputmethod.sogou", signature: sogouSig,
                rusage: TestFixtures.rusage(pid: 4300, rssMiB: 220)
            )
            let probe = MockGuardrailProbe()
            probe.setInputProbeResult(.unavailable, for: "com.sogou.inputmethod.sogou")
            let inspector = MockProcessInspector(userProcesses: [sogouProc])
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 4300, info: sogouSig)
            let spy = SpyActionController()
            spy.setAlive(sogouProc, alive: true)

            let executor = SafeExecutor(
                catalog: catalog, processInspector: inspector, signatureVerifier: sigVerifier,
                guardrailProbe: probe, actionController: spy, appDiscovery: MockAppDiscovery(),
                sessionChecker: MockSessionChecker(), metricsCollector: MockMetricsCollector(), clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["sogou_input"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.totalActionCount == 0)
            #expect(report.steps.first?.outcome == .skipped(.activeInputWindowVisible))
        }

        // 3. Process liveness returns .unknown (e.g., EPERM/transient error) -> must NOT reopen or claim exited
        do {
            let ishotURL = URL(fileURLWithPath: "/Applications/iShot.app")
            let ishotSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "cn.better365.ishot", teamIdentifier: "4K6FWZU8C4")
            let ishotProc = ProcessIdentity(
                pid: 4400, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
                execPath: "/Applications/iShot.app/Contents/MacOS/iShot",
                bundleURL: ishotURL, bundleIdentifier: "cn.better365.ishot", signature: ishotSig,
                rusage: TestFixtures.rusage(pid: 4400, rssMiB: 150)
            )
            let inspector = MockProcessInspector(userProcesses: [ishotProc])
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 4400, info: ishotSig)
            sigVerifier.setDiskSignature(url: ishotURL, info: ishotSig)
            let appDiscovery = MockAppDiscovery()
            appDiscovery.setInstalledURLs([ishotURL], forBundleIdentifier: "cn.better365.ishot")
            let spy = SpyActionController()
            spy.setLiveness(ishotProc, liveness: .unknown)

            let executor = SafeExecutor(
                catalog: catalog, processInspector: inspector, signatureVerifier: sigVerifier,
                guardrailProbe: MockGuardrailProbe(), actionController: spy, appDiscovery: appDiscovery,
                sessionChecker: MockSessionChecker(), metricsCollector: MockMetricsCollector(), clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["ishot"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.gracefulTerminatePIDs == [4400])
            #expect(spy.reopenedURLs.isEmpty)
            #expect(report.steps.first?.outcome == .failedOrUnconfirmed(.quitDeclinedOrTimedOut))
            #expect(report.summary.completedCount == 0)
            #expect(report.summary.failedCount == 1)
            #expect(report.summary.hasComparableResult == false)
        }
    }

    @Test("群晖 t0 单调时钟紧贴计数器采样，前置采样耗时 0.5s 绝不稀释 1.2% 繁忙 CPU")
    func synologyT0BoundToCounterReadResistsPreSamplingDelay() async throws {
        final class SlowMetricsCollector: SystemMetricsCollecting, @unchecked Sendable {
            let clock: MockClock
            let inner = MockMetricsCollector()
            init(clock: MockClock) { self.clock = clock }
            func collectMetrics(from processes: [ProcessIdentity]) -> SnapshotAvailability {
                clock.advance(by: 0.5)
                return inner.collectMetrics(from: processes)
            }
            func collectMetrics(from processes: [ProcessIdentity], runtimeSamples: [Int32: ProcessRuntimeSample]) -> SnapshotAvailability {
                clock.advance(by: 0.5)
                return inner.collectMetrics(from: processes, runtimeSamples: runtimeSamples)
            }
        }

        let catalog = try TestFixtures.loadBuiltinCatalog()
        let synologyBundle = URL(fileURLWithPath: "/Users/test/Library/Application Support/SynologyDrive/SynologyDrive.app")
        let uiSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.synology.CloudStationUI", teamIdentifier: "X85BAK35Y4")
        let uiProc = ProcessIdentity(
            pid: 4500, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
            execPath: "\(synologyBundle.path)/Contents/MacOS/cloud-drive-ui",
            bundleURL: synologyBundle, bundleIdentifier: "com.synology.CloudStationUI", signature: uiSig,
            rusage: TestFixtures.rusage(pid: 4500, rssMiB: 240, executableName: "cloud-drive-ui")
        )
        let d0 = TestFixtures.rusage(pid: 4501, startSec: 1000, startUsec: 2, cpuNs: 100_000_000)
        let d1 = TestFixtures.rusage(pid: 4501, startSec: 1000, startUsec: 2, cpuNs: 112_000_000) // +12ms over 1.0s = 1.2% > 1.0%

        let clock = MockClock()
        let calmLog = SynologyLogStat(status: .available, modificationDate: clock.now().addingTimeInterval(-180), inode: 77, sizeBytes: 1024)
        let probe = MockGuardrailProbe()
        probe.setLogStat(calmLog)
        let inspector = MockProcessInspector(userProcesses: [uiProc], synologyDaemons: [d0])
        let sigVerifier = MockCodeSignatureVerifier()
        sigVerifier.setRunningSignature(pid: 4500, info: uiSig)
        sigVerifier.setDiskSignature(url: synologyBundle, info: uiSig)
        let appDiscovery = MockAppDiscovery()
        appDiscovery.setInstalledURLs([synologyBundle], forBundleIdentifier: "com.synology.CloudStationUI")
        let spy = SpyActionController()
        spy.setAlive(uiProc, alive: true)

        let executor = SafeExecutor(
            catalog: catalog,
            processInspector: inspector,
            signatureVerifier: sigVerifier,
            guardrailProbe: probe,
            actionController: spy,
            appDiscovery: appDiscovery,
            sessionChecker: MockSessionChecker(),
            metricsCollector: SlowMetricsCollector(clock: clock),
            clock: clock
        )

        _ = await executor.captureSnapshot(windowGeneration: 1)
        let plan = try await executor.preparePlan(selectedTargetIDs: ["synology_drive"], windowGeneration: 1, sourceIsMainFrame: true).get()
        // Advance 1.0s between t0 and t1 while CPU rises by 12ms (1.2%)
        clock.advance(by: 1.0)
        inspector.setSynologyDaemons([d1])
        let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
        #expect(spy.totalActionCount == 0)
        #expect(report.steps.first?.outcome == .skipped(.synologyDaemonBusyCPU))
    }
}
