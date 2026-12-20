// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Foundation
import ReSilkyCore
import ReSilkyPlatform
import WebKit

private final class SendableResultBox<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}

@MainActor
private final class HydrationProbeDelegate: WebDashboardDelegate {
    var readyReceived = false
    weak var windowRef: WebDashboardWindow?
    let payloadDict: [String: Any]?

    init(payloadDict: [String: Any]?) {
        self.payloadDict = payloadDict
    }

    func dashboardDidBecomeReady(generation: UInt64) {
        readyReceived = true
        if let payloadDict {
            windowRef?.sendToJS(functionName: "__onSnapshot", jsonObject: payloadDict)
        }
    }

    func dashboardDidRequestRefresh(generation: UInt64) {}
    func dashboardDidRequestExecute(ids: [String], mode: String, actionOverrides: [String: String], fromExternalPreselection: Bool, snapshotID: UInt64?, generation: UInt64) {}
    func dashboardDidToggleHostname(reveal: Bool, generation: UInt64) {}
    func dashboardDidRequestRecovery(targetID: String, generation: UInt64) {}
    func dashboardDidRequestReopenApp(targetID: String, generation: UInt64) {}
    func dashboardDidRequestCopySanitizedReport(generation: UInt64) {}
    func dashboardDidRequestCopySharePosterText(generation: UInt64) {}
    func dashboardDidRequestCopyPresetURL(preset: String, generation: UInt64) {}
    func dashboardDidRecordConfigLog(title: String, sub: String, generation: UInt64) {}
    func dashboardDidRequestCheckForUpdates(generation: UInt64) {}
    func dashboardDidRequestOpenReleasePage(urlString: String, generation: UInt64) {}
    func dashboardDidUpdatePreferences(_ updates: [String: Any], generation: UInt64) {}
    func dashboardDidSyncSessionSelection(ids: [String], isExternal: Bool, generation: UInt64) {}
    func dashboardDidClearExternalPreselection(generation: UInt64) {}
    func dashboardDidRequestOpenLoginItemsSettings(generation: UInt64) {}
    func dashboardDidRejectInvalidRequest(reason: String, generation: UInt64) {}
    func dashboardDidClose(generation: UInt64) {}
}

private func parseLifecycleRoundsArgument() -> Int {
    for arg in CommandLine.arguments {
        if arg.hasPrefix("--rounds="),
           let parsed = Int(arg.dropFirst("--rounds=".count)) {
            return min(100, max(1, parsed))
        }
    }
    return 5
}

private func runBlockingAsync<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
    let box = SendableResultBox<T>()
    let sem = DispatchSemaphore(value: 0)
    Task.detached {
        do {
            let value = try await body()
            box.result = .success(value)
        } catch {
            box.result = .failure(error)
        }
        sem.signal()
    }
    sem.wait()
    return try box.result!.get()
}

@MainActor
private func runLifecycleSelfTest(rounds: Int) -> Int32 {
    guard let htmlURL = AppResourceLoader.resourceURL(name: "ui", ext: "html") else {
        fputs("Missing ui.html in bundle resources\n", stderr)
        return 1
    }

    _ = NSApplication.shared
    let beforeSnap: (webContentPIDs: Set<Int32>, allWebKitPIDs: Set<Int32>)
    do {
        beforeSnap = try ProcInspector.currentUserWebKitProcessSnapshotOrThrow()
    } catch {
        let errReport: [String: Any] = [
            "rounds": rounds,
            "completedReadyRounds": 0,
            "hydratedRounds": 0,
            "enumerationOK": false,
            "error": "before-enumeration failed: \(error.localizedDescription)",
            "ok": false
        ]
        if let data = try? JSONSerialization.data(withJSONObject: errReport, options: [.prettyPrinted, .sortedKeys]) {
            print(String(decoding: data, as: UTF8.self))
        }
        return 1
    }

    // 1. End-to-end WebKit load + JS ready + __onSnapshot DOM hydration verification
    var renderedAndHydrated = false
    do {
        let (loadResult, executor, _) = try buildRuntimeDependencies()
        let snapshot = try runBlockingAsync {
            await executor.captureSnapshot(windowGeneration: 99)
        }
        let payloadDict = UIPayloadMapper.mapSnapshotDict(
            snapshot,
            ruleLoadResult: loadResult,
            preferencesDict: AppPreferencesStore.toDict(AppPreferencesStore.load()),
            ledgerDict: OperationLedgerStore.loadDict(),
            isStalePreInjected: false
        )

        weak var probeWeakWindow: NSWindow?
        weak var probeWeakWebView: WKWebView?

        autoreleasepool {
            let probeDelegate = HydrationProbeDelegate(payloadDict: payloadDict)
            let dashboard = WebDashboardWindow(
                generation: 99,
                htmlURL: htmlURL,
                preloadedPayloadDict: nil,
                themeMode: "auto",
                autosaveFrame: false
            )
            dashboard.dashboardDelegate = probeDelegate
            probeDelegate.windowRef = dashboard
            probeWeakWindow = dashboard.underlyingWindow
            probeWeakWebView = dashboard.underlyingWebView

            var didFinishNav = false
            dashboard.onDidFinishNavigation = {
                didFinishNav = true
            }

            let deadline = Date().addingTimeInterval(10.0)
            while Date() < deadline && !(didFinishNav && probeDelegate.readyReceived) {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            }

            if didFinishNav && probeDelegate.readyReceived, let wv = dashboard.underlyingWebView {
                // Allow __onSnapshot JS execution to mutate DOM
                let domDeadline = Date().addingTimeInterval(5.0)
                while Date() < domDeadline && !renderedAndHydrated {
                    var evalDone = false
                    var hydratedFlag = ""
                    var hostText = ""
                    wv.evaluateJavaScript("document.documentElement.dataset.hydrated + '|' + (document.getElementById('hostInfo')?.textContent || '')") { val, _ in
                        let s = (val as? String) ?? ""
                        let parts = s.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                        hydratedFlag = parts.first.map(String.init) ?? ""
                        hostText = parts.count > 1 ? String(parts[1]) : ""
                        evalDone = true
                    }
                    let evalDeadline = Date().addingTimeInterval(0.5)
                    while !evalDone && Date() < evalDeadline {
                        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
                    }
                    if hydratedFlag == "1" && !hostText.isEmpty && !hostText.contains("正在初始化") {
                        renderedAndHydrated = true
                        break
                    }
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
                }
            }

            dashboard.teardown()
            AppIconResolver.shared.clearCache()
            _ = probeDelegate
        }
        let probeReleaseDeadline = Date().addingTimeInterval(0.5)
        while (probeWeakWindow != nil || probeWeakWebView != nil) && Date() < probeReleaseDeadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        if probeWeakWindow != nil || probeWeakWebView != nil {
            renderedAndHydrated = false
        }
    } catch {
        fputs("Lifecycle hydration probe error: \(error)\n", stderr)
        return 1
    }

    // 2. N-round real navigation + ready + open/close weak reference zero-leak verification
    let roundDelegate = HydrationProbeDelegate(payloadDict: nil)
    var completedReadyRounds = 0
    var weakWindows: [() -> NSWindow?] = []
    var weakWebViews: [() -> WKWebView?] = []

    for idx in 1...rounds {
        autoreleasepool {
            roundDelegate.readyReceived = false
            let dashboard = WebDashboardWindow(
                generation: UInt64(idx),
                htmlURL: htmlURL,
                preloadedPayloadDict: nil,
                themeMode: "auto",
                autosaveFrame: false
            )
            dashboard.dashboardDelegate = roundDelegate
            weakWindows.append({ [weak w = dashboard.underlyingWindow] in w })
            weakWebViews.append({ [weak wv = dashboard.underlyingWebView] in wv })

            var didFinishNav = false
            dashboard.onDidFinishNavigation = {
                didFinishNav = true
            }
            let roundDeadline = Date().addingTimeInterval(8.0)
            while Date() < roundDeadline && !(didFinishNav && roundDelegate.readyReceived) {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.015))
            }
            if didFinishNav && roundDelegate.readyReceived {
                completedReadyRounds += 1
            }

            dashboard.teardown()
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
    }

    let minSettleDeadline = Date().addingTimeInterval(0.3)
    while Date() < minSettleDeadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    let maxWaitDeadline = Date().addingTimeInterval(8.0)
    var afterSnap: (webContentPIDs: Set<Int32>, allWebKitPIDs: Set<Int32>) = ([], [])
    var enumerationOK = true
    var enumerationError = ""
    do {
        afterSnap = try ProcInspector.currentUserWebKitProcessSnapshotOrThrow()
        var residualNewWebContentPIDs = afterSnap.webContentPIDs.subtracting(beforeSnap.webContentPIDs)
        while !residualNewWebContentPIDs.isEmpty && Date() < maxWaitDeadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            afterSnap = try ProcInspector.currentUserWebKitProcessSnapshotOrThrow()
            residualNewWebContentPIDs = afterSnap.webContentPIDs.subtracting(beforeSnap.webContentPIDs)
        }
    } catch {
        enumerationOK = false
        enumerationError = error.localizedDescription
    }

    let residualNewWebContentPIDs = afterSnap.webContentPIDs.subtracting(beforeSnap.webContentPIDs)
    let leakedWin = weakWindows.filter { $0() != nil }.count
    let leakedWV = weakWebViews.filter { $0() != nil }.count
    let footprintBytes = ProcInspector.currentProcessPhysicalFootprintBytes()
    let physFootprintMiB = footprintBytes.map {
        ((Double($0) / (1024.0 * 1024.0)) * 100.0).rounded() / 100.0
    }
    let directChildWebKitCount: Int
    do {
        directChildWebKitCount = try ProcInspector.countDirectChildWebKitProcessesOrThrow()
    } catch {
        enumerationOK = false
        enumerationError = error.localizedDescription
        directChildWebKitCount = -1
    }
    let observedNewWebKitPIDs = Array(afterSnap.allWebKitPIDs.subtracting(beforeSnap.allWebKitPIDs)).sorted()
    let footprintOK = (footprintBytes != nil && footprintBytes! > 0 && footprintBytes! <= 30_000_000)
    let ok = enumerationOK
        && renderedAndHydrated
        && (completedReadyRounds == rounds)
        && (leakedWin == 0)
        && (leakedWV == 0)
        && residualNewWebContentPIDs.isEmpty
        && (directChildWebKitCount == 0)
        && footprintOK
    var reportDict: [String: Any] = [
        "rounds": rounds,
        "completedReadyRounds": completedReadyRounds,
        "hydratedRounds": renderedAndHydrated ? 1 : 0,
        "enumerationOK": enumerationOK,
        "leakedWindows": leakedWin,
        "leakedWebViews": leakedWV,
        "renderedAndHydrated": renderedAndHydrated,
        "residualWebContentCount": residualNewWebContentPIDs.count,
        "directChildWebKitCount": directChildWebKitCount,
        "observedNewWebKitPIDs": observedNewWebKitPIDs.map { Int($0) },
        "ok": ok
    ]
    if !enumerationError.isEmpty { reportDict["enumerationError"] = enumerationError }
    if let scopeResp = ProcInspector.responsiblePID(for: Darwin.getpid()) {
        reportDict["scopeResponsiblePID"] = Int(scopeResp)
    }
    if let footprintBytes { reportDict["physFootprintBytes"] = NSNumber(value: footprintBytes) }
    if let physFootprintMiB { reportDict["physFootprintMiB"] = physFootprintMiB }

    if let data = try? JSONSerialization.data(withJSONObject: reportDict, options: [.prettyPrinted, .sortedKeys]),
       let text = String(data: data, encoding: .utf8) {
        print(text)
    }
    _ = roundDelegate
    return ok ? 0 : 1
}

private func buildRuntimeDependencies() throws -> (RuleLoadResult, SafeExecutor, MacOSSessionChecker) {
    guard let builtinURL = AppResourceLoader.resourceURL(name: "builtin_rules", ext: "json") else {
        throw NSError(domain: "ReSilkyApp", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing builtin_rules.json"])
    }
    let builtinData = try Data(contentsOf: builtinURL)
    // v1.0 仅加载随 .app 打包的内置 builtin_rules.json；外部只降权合并通道保留为后续签名规则扩展接口。
    let loadResult = try RuleRegistry.load(externalData: nil, builtinData: builtinData)

    let signatureVerifier = SecCodeVerifier()
    let processInspector = ProcInspector(signatureVerifier: signatureVerifier)
    let guardrailProbe = GuardrailProbe()
    let actionController = MacOSActionController()
    let appDiscovery = MacOSAppDiscovery()
    let sessionChecker = MacOSSessionChecker()
    let metricsCollector = SystemMetricsCollector()

    let executor = SafeExecutor(
        catalog: loadResult.catalog,
        processInspector: processInspector,
        signatureVerifier: signatureVerifier,
        guardrailProbe: guardrailProbe,
        actionController: actionController,
        appDiscovery: appDiscovery,
        sessionChecker: sessionChecker,
        metricsCollector: metricsCollector
    )
    return (loadResult, executor, sessionChecker)
}

do {
    if CommandLine.arguments.contains("--selftest-lifecycle") {
        let rounds = parseLifecycleRoundsArgument()
        let code = MainActor.assumeIsolated {
            runLifecycleSelfTest(rounds: rounds)
        }
        Foundation.exit(code)
    }

    if CommandLine.arguments.contains("--selftest-json") {
        let json = try runBlockingAsync {
            let (loadResult, executor, _) = try buildRuntimeDependencies()
            return try await SelfTestRunner.runJSON(executor: executor, ruleLoadResult: loadResult)
        }
        print(json)
        Foundation.exit(0)
    }

    // Synchronous main-thread AppKit run loop (never nest app.run() inside MainActor.run / async main)
    try MainActor.assumeIsolated {
        let (loadResult, executor, sessionChecker) = try buildRuntimeDependencies()
        let app = NSApplication.shared
        let initialPrefs = AppPreferencesStore.load()
        let initialPolicy: NSApplication.ActivationPolicy = (initialPrefs.menuBarResidencyEnabled && initialPrefs.hideDockIcon) ? .accessory : .regular
        app.setActivationPolicy(initialPolicy)
        let delegate = AppDelegate(
            ruleLoadResult: loadResult,
            executor: executor,
            sessionChecker: sessionChecker
        )
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
} catch {
    fputs("ReSilky error: \(error)\n", stderr)
    Foundation.exit(1)
}
