// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import Testing
@testable import ReSilkyCore

@Suite("T01 ~ T03 · 会话权限、三元组身份与多副本边界")
struct IdentityAndBoundaryTests {
    private func makeSafeExecutor(
        procs: [ProcessIdentity],
        sigVerifier: MockCodeSignatureVerifier,
        appDiscovery: MockAppDiscovery,
        sessionChecker: MockSessionChecker,
        spy: SpyActionController,
        clock: MockClock = MockClock()
    ) throws -> (SafeExecutor, MockProcessInspector) {
        let catalog = try TestFixtures.loadBuiltinCatalog()
        let inspector = MockProcessInspector(userProcesses: procs)
        let executor = SafeExecutor(
            catalog: catalog,
            processInspector: inspector,
            signatureVerifier: sigVerifier,
            guardrailProbe: MockGuardrailProbe(),
            actionController: spy,
            appDiscovery: appDiscovery,
            sessionChecker: sessionChecker,
            metricsCollector: MockMetricsCollector(),
            clock: clock
        )
        return (executor, inspector)
    }

    @Test("T01: root/跨UID/快切用户/锁屏/睡眠唤醒后确认旧计划 → 立即失效，0次动作")
    func sessionInvalidationBlocksExecution() async throws {
        let sogouSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.sogou.inputmethod.sogou", teamIdentifier: "DFD88F82SU")
        let sogouProc = ProcessIdentity(
            pid: 2100,
            ppid: 1,
            uid: 501,
            startTimeSec: 1000,
            startTimeUsec: 5,
            execPath: "/Library/Input Methods/SogouInput.app/Contents/MacOS/SogouInput",
            bundleURL: URL(fileURLWithPath: "/Library/Input Methods/SogouInput.app"),
            bundleIdentifier: "com.sogou.inputmethod.sogou",
            signature: sogouSig,
            rusage: TestFixtures.rusage(pid: 2100, rssMiB: 220)
        )

        let sigVerifier = MockCodeSignatureVerifier()
        sigVerifier.setRunningSignature(pid: 2100, info: sogouSig)
        let appDiscovery = MockAppDiscovery()
        appDiscovery.setInstalledURLs([URL(fileURLWithPath: "/Library/Input Methods/SogouInput.app")], forBundleIdentifier: "com.sogou.inputmethod.sogou")

        // Case 1: Screen locked before executePlan
        do {
            let session = MockSessionChecker(state: SystemSessionState(callerUID: 501, consoleSessionID: 1, isScreenLocked: false, wakeEpoch: 1))
            let spy = SpyActionController()
            let (executor, _) = try makeSafeExecutor(procs: [sogouProc], sigVerifier: sigVerifier, appDiscovery: appDiscovery, sessionChecker: session, spy: spy)
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["sogou_input"], windowGeneration: 1, sourceIsMainFrame: true).get()

            session.setState(SystemSessionState(callerUID: 501, consoleSessionID: 1, isScreenLocked: true, wakeEpoch: 1))
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(report.rejectedReason == .sessionInvalidated)
            #expect(spy.totalActionCount == 0)
        }

        // Case 2: Fast user switching (consoleSessionID changed)
        do {
            let session = MockSessionChecker(state: SystemSessionState(callerUID: 501, consoleSessionID: 1, isScreenLocked: false, wakeEpoch: 1))
            let spy = SpyActionController()
            let (executor, _) = try makeSafeExecutor(procs: [sogouProc], sigVerifier: sigVerifier, appDiscovery: appDiscovery, sessionChecker: session, spy: spy)
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["sogou_input"], windowGeneration: 1, sourceIsMainFrame: true).get()

            session.setState(SystemSessionState(callerUID: 501, consoleSessionID: 2, isScreenLocked: false, wakeEpoch: 1))
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(report.rejectedReason == .sessionInvalidated)
            #expect(spy.totalActionCount == 0)
        }

        // Case 3: Cross UID or root UID
        do {
            let session = MockSessionChecker(state: SystemSessionState(callerUID: 501, consoleSessionID: 1, isScreenLocked: false, wakeEpoch: 1))
            let spy = SpyActionController()
            let (executor, _) = try makeSafeExecutor(procs: [sogouProc], sigVerifier: sigVerifier, appDiscovery: appDiscovery, sessionChecker: session, spy: spy)
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["sogou_input"], windowGeneration: 1, sourceIsMainFrame: true).get()

            session.setState(SystemSessionState(callerUID: 0, consoleSessionID: 1, isScreenLocked: false, wakeEpoch: 1))
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(report.rejectedReason == .sessionInvalidated)
            #expect(spy.totalActionCount == 0)
        }

        // Case 4: Sleep/Wake epoch changed
        do {
            let session = MockSessionChecker(state: SystemSessionState(callerUID: 501, consoleSessionID: 1, isScreenLocked: false, wakeEpoch: 1))
            let spy = SpyActionController()
            let (executor, _) = try makeSafeExecutor(procs: [sogouProc], sigVerifier: sigVerifier, appDiscovery: appDiscovery, sessionChecker: session, spy: spy)
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["sogou_input"], windowGeneration: 1, sourceIsMainFrame: true).get()

            session.setState(SystemSessionState(callerUID: 501, consoleSessionID: 1, isScreenLocked: false, wakeEpoch: 2))
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(report.rejectedReason == .sessionInvalidated)
            #expect(spy.totalActionCount == 0)
        }
    }

    @Test("T02: PID 相同但 startTime/路径/TeamID 漂移 → 1ms 复核拒绝，0 次动作")
    func identityDriftRejectedAtPreActionCheck() async throws {
        let validSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.sogou.inputmethod.sogou", teamIdentifier: "DFD88F82SU")
        let initialProc = ProcessIdentity(
            pid: 2200,
            ppid: 1,
            uid: 501,
            startTimeSec: 1000,
            startTimeUsec: 10,
            execPath: "/Library/Input Methods/SogouInput.app/Contents/MacOS/SogouInput",
            bundleURL: URL(fileURLWithPath: "/Library/Input Methods/SogouInput.app"),
            bundleIdentifier: "com.sogou.inputmethod.sogou",
            signature: validSig,
            rusage: TestFixtures.rusage(pid: 2200, startSec: 1000, startUsec: 10, rssMiB: 200)
        )

        let scenarios: [(String, ProcessIdentity, CodeSignatureInfo)] = [
            (
                "startTime changed",
                ProcessIdentity(pid: 2200, ppid: 1, uid: 501, startTimeSec: 1001, startTimeUsec: 10, execPath: initialProc.execPath, bundleURL: initialProc.bundleURL, bundleIdentifier: initialProc.bundleIdentifier, signature: validSig, rusage: initialProc.rusage),
                validSig
            ),
            (
                "execPath swapped",
                ProcessIdentity(pid: 2200, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 10, execPath: "/tmp/evil/SogouInput", bundleURL: nil, bundleIdentifier: nil, signature: validSig, rusage: initialProc.rusage),
                validSig
            ),
            (
                "teamID spoofed",
                initialProc,
                CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.sogou.inputmethod.sogou", teamIdentifier: "EVILTEAM99")
            )
        ]

        for (_, mutatedProc, mutatedSig) in scenarios {
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 2200, info: validSig)
            let appDiscovery = MockAppDiscovery()
            appDiscovery.setInstalledURLs([URL(fileURLWithPath: "/Library/Input Methods/SogouInput.app")], forBundleIdentifier: "com.sogou.inputmethod.sogou")
            let spy = SpyActionController()
            let (executor, inspector) = try makeSafeExecutor(
                procs: [initialProc],
                sigVerifier: sigVerifier,
                appDiscovery: appDiscovery,
                sessionChecker: MockSessionChecker(),
                spy: spy
            )

            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["sogou_input"], windowGeneration: 1, sourceIsMainFrame: true).get()

            // Mutate right before execution
            inspector.setUserProcesses([mutatedProc])
            sigVerifier.setRunningSignature(pid: 2200, info: mutatedSig)

            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.totalActionCount == 0)
            #expect(report.steps.first?.outcome == .skipped(.identityChanged))
        }
    }

    @Test("T03: 多副本共存仅操作已选原副本；升级中验签失败或路径变更立即停")
    func multiCopyBindingAndUpgradeConflict() async throws {
        let ishotSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "cn.better365.ishot", teamIdentifier: "4K6FWZU8C4")
        let appsURL = URL(fileURLWithPath: "/Applications/iShot.app")
        let userAppsURL = URL(fileURLWithPath: "/Users/test/Applications/iShot.app")
        let setappURL = URL(fileURLWithPath: "/Applications/Setapp/iShot.app")

        let appsProc = ProcessIdentity(
            pid: 2301,
            ppid: 1,
            uid: 501,
            startTimeSec: 1000,
            startTimeUsec: 1,
            execPath: "/Applications/iShot.app/Contents/MacOS/iShot",
            bundleURL: appsURL,
            bundleIdentifier: "cn.better365.ishot",
            signature: ishotSig,
            rusage: TestFixtures.rusage(pid: 2301, rssMiB: 150)
        )
        let userProc = ProcessIdentity(
            pid: 2302,
            ppid: 1,
            uid: 501,
            startTimeSec: 1000,
            startTimeUsec: 2,
            execPath: "/Users/test/Applications/iShot.app/Contents/MacOS/iShot",
            bundleURL: userAppsURL,
            bundleIdentifier: "cn.better365.ishot",
            signature: ishotSig,
            rusage: TestFixtures.rusage(pid: 2302, rssMiB: 140)
        )

        // Case A: Both copies running without preferredBundleURL -> conflict, 0 actions
        do {
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 2301, info: ishotSig)
            sigVerifier.setRunningSignature(pid: 2302, info: ishotSig)
            sigVerifier.setDiskSignature(url: appsURL, info: ishotSig)
            sigVerifier.setDiskSignature(url: userAppsURL, info: ishotSig)
            let appDiscovery = MockAppDiscovery()
            appDiscovery.setInstalledURLs([appsURL, userAppsURL, setappURL], forBundleIdentifier: "cn.better365.ishot")
            let spy = SpyActionController()

            let (executor, _) = try makeSafeExecutor(procs: [appsProc, userProc], sigVerifier: sigVerifier, appDiscovery: appDiscovery, sessionChecker: MockSessionChecker(), spy: spy)
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["ishot"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.totalActionCount == 0)
            #expect(report.steps.first?.outcome == .skipped(.bundleConflictOrUpgrading))
        }

        // Case B: preferredBundleURL binds ONLY /Applications/iShot.app and reopens ONLY that URL
        do {
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 2301, info: ishotSig)
            sigVerifier.setRunningSignature(pid: 2302, info: ishotSig)
            sigVerifier.setDiskSignature(url: appsURL, info: ishotSig)
            sigVerifier.setDiskSignature(url: userAppsURL, info: ishotSig)
            let appDiscovery = MockAppDiscovery()
            appDiscovery.setInstalledURLs([appsURL, userAppsURL, setappURL], forBundleIdentifier: "cn.better365.ishot")

            let spy = SpyActionController()
            spy.setAlive(appsProc, alive: true)
            let inspector = MockProcessInspector(userProcesses: [appsProc, userProc])
            let executor = SafeExecutor(
                catalog: try TestFixtures.loadBuiltinCatalog(),
                processInspector: inspector,
                signatureVerifier: sigVerifier,
                guardrailProbe: MockGuardrailProbe(),
                actionController: spy,
                appDiscovery: appDiscovery,
                sessionChecker: MockSessionChecker(),
                metricsCollector: MockMetricsCollector(),
                clock: MockClock()
            )
            spy.configure(
                onGracefulTerminate: { id in
                    spy.setAlive(id, alive: false)
                    inspector.setUserProcesses([userProc])
                },
                onReopen: { url in
                    let restarted = ProcessIdentity(
                        pid: 2399,
                        ppid: 1,
                        uid: 501,
                        startTimeSec: 1005,
                        startTimeUsec: 1,
                        execPath: url.appendingPathComponent("Contents/MacOS/iShot").path,
                        bundleURL: url,
                        bundleIdentifier: "cn.better365.ishot",
                        signature: ishotSig,
                        rusage: TestFixtures.rusage(pid: 2399, rssMiB: 45)
                    )
                    inspector.setUserProcesses([userProc, restarted])
                }
            )

            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(
                selectedTargetIDs: ["ishot"],
                preferredBundleURLs: ["ishot": appsURL],
                windowGeneration: 1,
                sourceIsMainFrame: true
            ).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.gracefulTerminatePIDs == [2301])
            #expect(spy.reopenedURLs == [appsURL])
            #expect(report.steps.first?.outcome == .quitConfirmedAndReopened)
        }

        // Case C: Bundle signature becomes invalid during upgrade -> 0 actions
        do {
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 2301, info: ishotSig)
            sigVerifier.setDiskSignature(url: appsURL, info: ishotSig)
            let appDiscovery = MockAppDiscovery()
            appDiscovery.setInstalledURLs([appsURL], forBundleIdentifier: "cn.better365.ishot")
            let spy = SpyActionController()

            let (executor, _) = try makeSafeExecutor(procs: [appsProc], sigVerifier: sigVerifier, appDiscovery: appDiscovery, sessionChecker: MockSessionChecker(), spy: spy)
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["ishot"], windowGeneration: 1, sourceIsMainFrame: true).get()

            // Simulate upgrading on disk: static code check fails
            sigVerifier.setDiskSignature(url: appsURL, info: CodeSignatureInfo(isValid: false, isApplePlatform: false, signingIdentifier: nil, teamIdentifier: nil))
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.totalActionCount == 0)
            #expect(report.steps.first?.outcome == .skipped(.bundleConflictOrUpgrading))
        }
    }

    @Test("组内及重开前会话变更拦截、nil 签名字段拒绝、动态双副本隔离、快照过期与手动恢复验签")
    func midFlightSessionAndDynamicMultiCopyGuards() async throws {
        let catalog = try TestFixtures.loadBuiltinCatalog()

        // 1. Two QuickLook processes in same group; lock screen during first onSigterm -> second gets 0 signals
        do {
            let qlSig = CodeSignatureInfo(isValid: true, isApplePlatform: true, signingIdentifier: "com.apple.quicklook.ThumbnailsAgent", teamIdentifier: nil)
            let p1 = ProcessIdentity(
                pid: 8101, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
                execPath: "/System/Library/Frameworks/QuickLookThumbnailing.framework/Support/com.apple.quicklook.ThumbnailsAgent",
                bundleURL: nil, bundleIdentifier: "com.apple.quicklook.ThumbnailsAgent", signature: qlSig,
                rusage: TestFixtures.rusage(pid: 8101, rssMiB: 60)
            )
            let p2 = ProcessIdentity(
                pid: 8102, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 2,
                execPath: "/System/Library/Frameworks/QuickLookThumbnailing.framework/Support/com.apple.quicklook.ThumbnailsAgent",
                bundleURL: nil, bundleIdentifier: "com.apple.quicklook.ThumbnailsAgent", signature: qlSig,
                rusage: TestFixtures.rusage(pid: 8102, rssMiB: 70)
            )
            let inspector = MockProcessInspector(userProcesses: [p1, p2])
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 8101, info: qlSig)
            sigVerifier.setRunningSignature(pid: 8102, info: qlSig)
            let sessionChecker = MockSessionChecker()
            let spy = SpyActionController()
            spy.setAlive(p1, alive: true)
            spy.setAlive(p2, alive: true)
            spy.configure(onSigterm: { _ in
                spy.setAlive(p1, alive: false)
                sessionChecker.setState(SystemSessionState(callerUID: 501, consoleSessionID: 1, isScreenLocked: true, wakeEpoch: 2))
            })

            let executor = SafeExecutor(
                catalog: catalog, processInspector: inspector, signatureVerifier: sigVerifier,
                guardrailProbe: MockGuardrailProbe(), actionController: spy, appDiscovery: MockAppDiscovery(),
                sessionChecker: sessionChecker, metricsCollector: MockMetricsCollector(), clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["quicklook"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.sigtermPIDs == [8101])
            #expect(spy.sigintPIDs.isEmpty)
            #expect(report.steps.last?.outcome == .skipped(.sessionInvalidated))
        }

        // 2. Lock screen while waiting for SIGTERM exit -> fallback SIGINT must NOT fire; sig.signingIdentifier == nil rejected
        do {
            let spellSig = CodeSignatureInfo(isValid: true, isApplePlatform: true, signingIdentifier: "com.apple.AppleSpell", teamIdentifier: nil)
            let spell = ProcessIdentity(
                pid: 8201, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
                execPath: "/System/Library/Services/AppleSpell.service/Contents/MacOS/AppleSpell",
                bundleURL: URL(fileURLWithPath: "/System/Library/Services/AppleSpell.service"),
                bundleIdentifier: "com.apple.AppleSpell", signature: spellSig,
                rusage: TestFixtures.rusage(pid: 8201, rssMiB: 90)
            )
            let inspector = MockProcessInspector(userProcesses: [spell])
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 8201, info: spellSig)
            let sessionChecker = MockSessionChecker()
            let spy = SpyActionController()
            spy.setAlive(spell, alive: true)
            spy.setIgnoringSigterm(pid: 8201, ignoring: true)
            spy.configure(onSigterm: { _ in
                sessionChecker.setState(SystemSessionState(callerUID: 501, consoleSessionID: 1, isScreenLocked: true, wakeEpoch: 2))
            })

            let executor = SafeExecutor(
                catalog: catalog, processInspector: inspector, signatureVerifier: sigVerifier,
                guardrailProbe: MockGuardrailProbe(), actionController: spy, appDiscovery: MockAppDiscovery(),
                sessionChecker: sessionChecker, metricsCollector: MockMetricsCollector(), clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["applespell"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.sigtermPIDs == [8201])
            #expect(spy.sigintPIDs.isEmpty)
            #expect(report.steps.first?.outcome == .failedOrUnconfirmed(.exitTimedOut))

            // signingIdentifier == nil with valid signature and expected signingIDs must be skipped
            let nilSidSig = CodeSignatureInfo(isValid: true, isApplePlatform: true, signingIdentifier: nil, teamIdentifier: nil)
            sigVerifier.setRunningSignature(pid: 8201, info: nilSidSig)
            sessionChecker.setState(SystemSessionState(callerUID: 501, consoleSessionID: 1, isScreenLocked: false, wakeEpoch: 3))
            _ = await executor.captureSnapshot(windowGeneration: 2)
            let p2 = try await executor.preparePlan(selectedTargetIDs: ["applespell"], windowGeneration: 2, sourceIsMainFrame: true).get()
            let spy2 = spy
            let beforeCount = spy2.sigtermPIDs.count
            let r2 = await executor.executePlan(tokenID: p2.token.id, windowGeneration: 2, sourceIsMainFrame: true)
            #expect(spy2.sigtermPIDs.count == beforeCount)
            #expect(r2.steps.first?.outcome == .skipped(.identityChanged))
        }

        // 3. Lock screen during Tier B quit -> reopen blocked; verifyManualLaunchTarget rejects lock & bad sig
        do {
            let ishotURL = URL(fileURLWithPath: "/Applications/iShot.app")
            let ishotSig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "cn.better365.ishot", teamIdentifier: "4K6FWZU8C4")
            let proc = ProcessIdentity(
                pid: 8301, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
                execPath: "/Applications/iShot.app/Contents/MacOS/iShot",
                bundleURL: ishotURL, bundleIdentifier: "cn.better365.ishot", signature: ishotSig,
                rusage: TestFixtures.rusage(pid: 8301, rssMiB: 120)
            )
            let inspector = MockProcessInspector(userProcesses: [proc])
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 8301, info: ishotSig)
            sigVerifier.setDiskSignature(url: ishotURL, info: ishotSig)
            let appDiscovery = MockAppDiscovery()
            appDiscovery.setInstalledURLs([ishotURL], forBundleIdentifier: "cn.better365.ishot")
            let sessionChecker = MockSessionChecker()
            let spy = SpyActionController()
            spy.setAlive(proc, alive: true)
            spy.configure(onGracefulTerminate: { id in
                spy.setAlive(id, alive: false)
                inspector.setUserProcesses([])
                sessionChecker.setState(SystemSessionState(callerUID: 501, consoleSessionID: 1, isScreenLocked: true, wakeEpoch: 4))
            })

            let executor = SafeExecutor(
                catalog: catalog, processInspector: inspector, signatureVerifier: sigVerifier,
                guardrailProbe: MockGuardrailProbe(), actionController: spy, appDiscovery: appDiscovery,
                sessionChecker: sessionChecker, metricsCollector: MockMetricsCollector(), clock: MockClock()
            )
            _ = await executor.captureSnapshot(windowGeneration: 1)
            let plan = try await executor.preparePlan(selectedTargetIDs: ["ishot"], windowGeneration: 1, sourceIsMainFrame: true).get()
            let report = await executor.executePlan(tokenID: plan.token.id, windowGeneration: 1, sourceIsMainFrame: true)
            #expect(spy.gracefulTerminatePIDs == [8301])
            #expect(spy.reopenedURLs.isEmpty)
            #expect(report.steps.first?.outcome == .failedOrUnconfirmed(.reopenFailed(recoveryBundleURL: ishotURL)))

            // Locked session rejects manual recovery; unlocked + invalid disk signature rejects manual recovery
            let lockedCheck = await executor.verifyManualLaunchTarget(targetID: "ishot", candidateURL: ishotURL)
            #expect(lockedCheck == .failure(.sessionInvalidated))
            sessionChecker.setState(SystemSessionState(callerUID: 501, consoleSessionID: 1, isScreenLocked: false, wakeEpoch: 5))
            sigVerifier.setDiskSignature(url: ishotURL, info: CodeSignatureInfo(isValid: false, isApplePlatform: false, signingIdentifier: nil, teamIdentifier: nil))
            let badSigCheck = await executor.verifyManualLaunchTarget(targetID: "ishot", candidateURL: ishotURL)
            #expect(badSigCheck == .failure(.bundleConflictOrUpgrading))
        }

        // 4. Dynamic two copies keep distinct stable IDs, mark conflict & path hint; replaced instance rejected; stale snapshot rejected
        do {
            let sysStudio = URL(fileURLWithPath: "/Applications/Studio.app")
            let usrStudio = URL(fileURLWithPath: "/Users/test/Applications/Studio.app")
            let sig = CodeSignatureInfo(isValid: true, isApplePlatform: false, signingIdentifier: "com.example.studio", teamIdentifier: "ABCD123456")
            let pSys = ProcessIdentity(
                pid: 8401, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 1,
                execPath: "/Applications/Studio.app/Contents/MacOS/Studio",
                bundleURL: sysStudio, bundleIdentifier: "com.example.studio", signature: sig,
                rusage: TestFixtures.rusage(pid: 8401, rssMiB: 200)
            )
            let pUsr = ProcessIdentity(
                pid: 8402, ppid: 1, uid: 501, startTimeSec: 1000, startTimeUsec: 2,
                execPath: "/Users/test/Applications/Studio.app/Contents/MacOS/Studio",
                bundleURL: usrStudio, bundleIdentifier: "com.example.studio", signature: sig,
                rusage: TestFixtures.rusage(pid: 8402, rssMiB: 150)
            )
            let clock = MockClock()
            let inspector = MockProcessInspector(userProcesses: [pSys, pUsr])
            let sigVerifier = MockCodeSignatureVerifier()
            sigVerifier.setRunningSignature(pid: 8401, info: sig)
            sigVerifier.setRunningSignature(pid: 8402, info: sig)
            sigVerifier.setDiskSignature(url: sysStudio, info: sig)
            sigVerifier.setDiskSignature(url: usrStudio, info: sig)

            let executor = SafeExecutor(
                catalog: catalog, processInspector: inspector, signatureVerifier: sigVerifier,
                guardrailProbe: MockGuardrailProbe(), actionController: SpyActionController(), appDiscovery: MockAppDiscovery(),
                sessionChecker: MockSessionChecker(), metricsCollector: MockMetricsCollector(), clock: clock
            )
            let snap1 = await executor.captureSnapshot(windowGeneration: 1)
            let dyn1 = snap1.targets.filter { $0.bundleIdentifier == "com.example.studio" }
            #expect(dyn1.count == 2)
            #expect(dyn1.allSatisfy { $0.hasMultiCopyConflict })
            #expect(dyn1.allSatisfy { $0.bundlePathHint != nil })
            #expect(Set(dyn1.map(\.id)).count == 2)

            // Reversing process order yields exact same IDs per path
            inspector.setUserProcesses([pUsr, pSys])
            let snap2 = await executor.captureSnapshot(windowGeneration: 2)
            let dyn2 = snap2.targets.filter { $0.bundleIdentifier == "com.example.studio" }
            let map1 = Dictionary(uniqueKeysWithValues: dyn1.map { ($0.boundBundleURL!.path, $0.id) })
            let map2 = Dictionary(uniqueKeysWithValues: dyn2.map { ($0.boundBundleURL!.path, $0.id) })
            #expect(map1 == map2)

            // Instance replaced between snapshot & preparePlan -> identityChanged (not silently rebound)
            let replacedUsr = ProcessIdentity(
                pid: 8499, ppid: 1, uid: 501, startTimeSec: 2000, startTimeUsec: 1,
                execPath: pUsr.execPath, bundleURL: usrStudio, bundleIdentifier: "com.example.studio", signature: sig,
                rusage: TestFixtures.rusage(pid: 8499, rssMiB: 150)
            )
            inspector.setUserProcesses([pSys, replacedUsr])
            let usrID = try #require(map2[usrStudio.path])
            let plan = try await executor.preparePlan(selectedTargetIDs: [usrID], windowGeneration: 2, sourceIsMainFrame: true).get()
            #expect(plan.targetSelections[usrID]?.conflictReason == .identityChanged)

            // Stale snapshot (> 120s) rejected at preparePlan
            clock.advance(by: 130.0)
            let stalePlan = await executor.preparePlan(selectedTargetIDs: [usrID], windowGeneration: 2, sourceIsMainFrame: true)
            switch stalePlan {
            case .success: Issue.record("Expected stale snapshot to be rejected")
            case .failure(let reason): #expect(reason == .invalidOrExpiredPlan)
            }
        }
    }
}
