#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Repeatable bidirectional WKWebView + WebDashboardWindow + AppDelegate + MenuBarPopoverController probe.

Builds an isolated probe binary inside .resilky_build_tmp/ (outside git tracking)
that intercepts only UserDefaults persistence, modal alert presentation, window activation,
and real process actions while executing the real UI HTML, bridge parsing, selection state
machine, confirmation sequence guards, batch action override validation, and SafeExecutor
planning against mock fixtures.
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD_BASE = Path(os.environ.get("RESILKY_BUILD_TMP", str(ROOT / ".resilky_build_tmp")))
BUILD_BASE.mkdir(parents=True, exist_ok=True)
WORK = Path(tempfile.mkdtemp(prefix="ui_bridge_probe_", dir=str(BUILD_BASE)))


def copy_swift_sources(src_dir: Path, dst_dir: Path, prefix: str) -> list[Path]:
    out: list[Path] = []
    for p in sorted(src_dir.rglob("*.swift")):
        if p.name in ("main.swift", "resource_bundle_accessor.swift"):
            continue
        rel = p.relative_to(src_dir)
        dst = dst_dir / (prefix + "_".join(rel.parts))
        txt = p.read_text("utf-8")
        txt = re.sub(r"^import ReSilkyCore\s*$", "", txt, flags=re.M)
        txt = re.sub(r"^import ReSilkyPlatform\s*$", "", txt, flags=re.M)
        dst.write_text(txt, "utf-8")
        out.append(dst)
    return out


def main() -> int:
    try:
        src_out = WORK / "src"
        src_out.mkdir(parents=True)
        files: list[Path] = []
        files += copy_swift_sources(ROOT / "Sources" / "ReSilkyCore", src_out, "core_")
        files += copy_swift_sources(ROOT / "Sources" / "ReSilkyPlatform", src_out, "plat_")
        files += copy_swift_sources(ROOT / "Sources" / "ReSilkyApp", src_out, "app_")

        td_txt = (ROOT / "tests" / "ReSilkyCoreTests" / "TestDoubles.swift").read_text("utf-8")
        td_txt = re.sub(r"^@testable import .*\s*$", "", td_txt, flags=re.M)
        td_txt = re.sub(r"^import ReSilkyCore\s*$", "", td_txt, flags=re.M)
        td_out = src_out / "test_doubles.swift"
        td_out.write_text(td_txt, "utf-8")
        files.append(td_out)

        # Stub only external side effects in copied WebDashboardWindow.swift
        wdw = src_out / "app_WebDashboardWindow.swift"
        wtxt = wdw.read_text("utf-8")
        wtxt = wtxt.replace(
            """    func showAndActivate() {
        guard isActive, let window else { return }
        window.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate()
    }""",
            "    func showAndActivate() { /* probe: headless */ }",
        )
        wtxt = wtxt.replace(
            "func sendToJS(functionName: String, jsonObject: Any) {",
            "func sendToJS(functionName: String, jsonObject: Any) {\n        ProbeHooks.recordOutbound(fn: functionName, payload: jsonObject)",
        )
        wdw.write_text(wtxt, "utf-8")

        # Stub only external side effects in copied AppDelegate.swift
        ad = src_out / "app_AppDelegate.swift"
        atxt = ad.read_text("utf-8")
        atxt = atxt.replace(
            """    static func save(_ prefs: StoredPreferences) {
        UserDefaults.standard.set(rawDict(sanitized(prefs)), forKey: storageKey)
    }""",
            "    static func save(_ prefs: StoredPreferences) {\n        ProbeHooks.savedPrefs = sanitized(prefs)\n    }",
        )
        atxt = atxt.replace(
            """    static func load() -> StoredPreferences {
        guard let dict = UserDefaults.standard.dictionary(forKey: storageKey) else {
            return StoredPreferences()
        }""",
            """    static func load() -> StoredPreferences {
        if let injected = ProbeHooks.initialPrefs { return sanitized(injected) }
        guard false, let dict = UserDefaults.standard.dictionary(forKey: storageKey) else {
            return StoredPreferences()
        }""",
        )
        atxt = atxt.replace("UserDefaults.standard.set(ledgerDict, forKey: storageKey)", "// probe: no UserDefaults write")
        atxt = atxt.replace("private var preferences: AppPreferencesStore.StoredPreferences", "var preferences: AppPreferencesStore.StoredPreferences")
        atxt = atxt.replace("private var dashboardWindow: WebDashboardWindow?", "var dashboardWindow: WebDashboardWindow?")
        atxt = atxt.replace("private var selectionState = SessionSelectionState()", "var selectionState = SessionSelectionState()")
        atxt = atxt.replace("private var lastSnapshot: SystemSnapshot?", "var lastSnapshot: SystemSnapshot?")
        atxt = atxt.replace("private func makePopoverController(", "func makePopoverController(")
        atxt = atxt.replace("private func refreshBackgroundSnapshot(", "func refreshBackgroundSnapshot(")
        atxt = atxt.replace("private func enqueueOrDispatchRefreshRoute(", "func enqueueOrDispatchRefreshRoute(")
        atxt = atxt.replace("private func handlePopoverAction(", "func handlePopoverAction(")
        atxt = atxt.replace("private func openOrFocusDashboard(", "func openOrFocusDashboard(")
        atxt = atxt.replace("private func setupMenus() {", "private func setupMenus() { return;")
        atxt = atxt.replace("private func applyResidencyAndActivationPolicy(restoreWindowFocus: Bool) {", "private func applyResidencyAndActivationPolicy(restoreWindowFocus: Bool) { return;")
        atxt = atxt.replace("private func updateStatusItemTitle() {", "private func updateStatusItemTitle() { return;")
        atxt = atxt.replace("private func flashStatusItem(symbol: String, durationSeconds: Double = 3.5) {", "private func flashStatusItem(symbol: String, durationSeconds: Double = 3.5) { return;")
        atxt = atxt.replace("private func showHeadlessFeedbackPopover() {", "private func showHeadlessFeedbackPopover() { return;")
        atxt = atxt.replace(
            'guard let htmlURL = AppResourceLoader.resourceURL(name: "ui", ext: "html") else {',
            'guard let htmlURL = ProbeHooks.overrideHTMLURL ?? AppResourceLoader.resourceURL(name: "ui", ext: "html") else {',
        )
        old_present_tail = """        if let window {
            alert.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            NSApp.activate()
            let resp = alert.runModal()
            handleResponse(resp)
        }"""
        new_present_tail = """        ProbeHooks.confirmations.append(ProbeConfirmation(
            forceConfirm: forceConfirm,
            respond: { resp in handleResponse(resp) }
        ))"""
        assert old_present_tail in atxt, "presentConfirmationAlert tail missing"
        atxt = atxt.replace(old_present_tail, new_present_tail)

        old_start_exec = """        dashboardWindow?.sendToJS(
            functionName: "__onExecutionStarted",
            jsonObject: ["windowGeneration": generation, "mode": mode]
        )

        activeExecutionTask = Task { @MainActor [weak self] in"""
        new_start_exec = """        ProbeHooks.startedPlans.append(ProbeStartedPlan(
            orderedTargetIDs: plan.orderedTargetIDs,
            actions: plan.orderedTargetIDs.flatMap { id in (plan.targetSelections[id]?.processes ?? []).map { $0.actionMode.rawValue } }
        ))
        if true { return }
        activeExecutionTask = Task { @MainActor [weak self] in"""
        assert old_start_exec in atxt, "startPlanExecution hook missing"
        atxt = atxt.replace(old_start_exec, new_start_exec)
        ad.write_text(atxt, "utf-8")

        mb = src_out / "app_MenuBarPopoverController.swift"
        mtxt = mb.read_text("utf-8")
        mtxt = mtxt.replace("private var batchCandidateIDs: [String] = []", "var batchCandidateIDs: [String] = []")
        mtxt = mtxt.replace("private var batchActionOverrides: [String: String] = [:]", "var batchActionOverrides: [String: String] = [:]")
        mb.write_text(mtxt, "utf-8")

        probe_swift = src_out / "ProbeMain.swift"
        probe_swift.write_text(
            r'''
import AppKit
import Foundation
import WebKit

struct ProbeConfirmation {
    let forceConfirm: Bool
    let respond: (NSApplication.ModalResponse) -> Void
}

struct ProbeStartedPlan {
    let orderedTargetIDs: [String]
    let actions: [String]
}

@MainActor
enum ProbeHooks {
    static var overrideHTMLURL: URL?
    static var initialPrefs: AppPreferencesStore.StoredPreferences?
    static var savedPrefs: AppPreferencesStore.StoredPreferences?
    static var confirmations: [ProbeConfirmation] = []
    static var startedPlans: [ProbeStartedPlan] = []
    static var outboundNames: [String] = []

    static func recordOutbound(fn: String, payload: Any) {
        outboundNames.append(fn)
    }

    static func resetEvents() {
        confirmations.removeAll()
        startedPlans.removeAll()
        outboundNames.removeAll()
    }
}

func fail(_ msg: String) -> Never {
    fputs("UI_BRIDGE_PROBE_FAILED: \(msg)\n", stderr)
    exit(1)
}

func expect(_ cond: Bool, _ msg: String) {
    if !cond { fail(msg) }
}

@MainActor
func spin(_ seconds: Double = 0.08) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
}

@MainActor
func evalJS(_ wv: WKWebView, _ js: String) -> Any? {
    var done = false
    var result: Any?
    var errStr: String?
    wv.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { res in
        switch res {
        case .success(let val): result = val
        case .failure(let err): errStr = "\(err)"
        }
        done = true
    }
    let deadline = Date().addingTimeInterval(5.0)
    while !done && Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    if !done { fail("JS timeout: \(js)") }
    if let errStr { fail("JS error: \(errStr)") }
    return result
}

@MainActor
func waitFor(_ desc: String, timeout: Double = 5.0, _ pred: () -> Bool) {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if pred() { return }
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.015))
    }
    fail("Timeout waiting for \(desc)")
}

@MainActor
func domCheckedIDs(_ wv: WKWebView) -> [String] {
    (evalJS(wv, """
      return Array.from(document.querySelectorAll('#tier1List .t-row')).filter(function(r){
        var c = r.querySelector('[role="checkbox"]');
        return c && c.getAttribute('aria-checked') === 'true';
      }).map(function(r){ return r.getAttribute('data-target-id'); }).sort();
    """) as? [String]) ?? []
}

@MainActor
func domExtState(_ wv: WKWebView) -> (expired: Bool, dockDisabled: Bool) {
    let d = (evalJS(wv, """
      var b = document.getElementById('extSelectionBanner');
      var txt = document.getElementById('extSelectionText') ? document.getElementById('extSelectionText').textContent : '';
      var dc = document.querySelector('[data-target-id="dock"] [role="checkbox"]');
      return {
        bannerShown: Boolean(b && b.classList.contains('show')),
        text: txt,
        dockDisabled: Boolean(dc && dc.getAttribute('aria-disabled') === 'true')
      };
    """) as? [String: Any]) ?? [:]
    let shown = (d["bannerShown"] as? Bool) ?? false
    let txt = (d["text"] as? String) ?? ""
    return (shown && (txt.contains("过期") || txt.contains("expired") || txt.contains("過期")), (d["dockDisabled"] as? Bool) ?? false)
}

@MainActor
func clickCheckbox(_ wv: WKWebView, targetID: String) {
    let ok = (evalJS(wv, """
      var c = document.querySelector('[data-target-id="\(targetID)"] [role="checkbox"]');
      if (!c) return false;
      c.click();
      return true;
    """) as? Bool) ?? false
    expect(ok, "missing checkbox for \(targetID)")
    spin(0.14)
}

@MainActor
func menuSelection(_ delegate: AppDelegate) -> (ids: [String], overrides: [String: String]) {
    let vc = delegate.makePopoverController(
        snapshot: delegate.lastSnapshot,
        isRefreshing: false,
        snapshotID: delegate.lastSnapshot?.snapshotID,
        snapshotAnchor: delegate.lastSnapshot?.capturedAt
    )
    _ = vc.view
    return (vc.batchCandidateIDs.sorted(), vc.batchActionOverrides)
}

@MainActor
func nativeIDs(_ delegate: AppDelegate) -> [String] {
    guard let snap = delegate.lastSnapshot else { return [] }
    let gen = delegate.dashboardWindow?.windowGeneration ?? 0
    return delegate.selectionState.effectiveSelection(
        targets: snap.targets,
        preferences: delegate.preferences.toSelectionPreferences(),
        generation: gen,
        at: Date()
    ).resolved.selectedTargetIDs.sorted()
}

func makeFixture(catalog: RuleCatalog) -> (MockProcessInspector, MockCodeSignatureVerifier, MockAppDiscovery, SpyActionController) {
    var procs: [ProcessIdentity] = []
    let sigV = MockCodeSignatureVerifier()
    let disc = MockAppDiscovery()
    var nextPID: Int32 = 7001
    for id in ["quicklook", "applespell", "notification_center", "sogou_input", "apple_scim", "dock", "bob"] {
        guard let rule = catalog.targets.first(where: { $0.id == id }) else { continue }
        let spec = rule.identity.processes.first(where: { $0.onRefresh == .sigterm || $0.onRefresh == .gracefulQuitAndReopen })!
        let bundleURL = URL(fileURLWithPath: "/Applications/\(id).app")
        let execPath = spec.exactSystemPath ?? bundleURL.appendingPathComponent(spec.relExec!).standardizedFileURL.path
        let sig = CodeSignatureInfo(
            isValid: true,
            isApplePlatform: rule.identity.isApplePlatform,
            signingIdentifier: spec.signingId ?? rule.identity.bundleId,
            teamIdentifier: rule.identity.teamId
        )
        let pid = nextPID; nextPID += 1
        procs.append(ProcessIdentity(
            pid: pid, ppid: 1, uid: 501, startTimeSec: 5000, startTimeUsec: 10,
            execPath: execPath,
            bundleURL: rule.identity.isApplePlatform && spec.exactSystemPath != nil ? nil : bundleURL,
            bundleIdentifier: rule.identity.bundleId,
            signature: sig,
            rusage: TestFixtures.rusage(pid: pid, startSec: 5000, startUsec: 10, rssMiB: 100.0)
        ))
        sigV.setRunningSignature(pid: pid, info: sig)
        if spec.exactSystemPath == nil {
            sigV.setDiskSignature(url: bundleURL, info: sig)
            disc.setInstalledURLs([bundleURL], forBundleIdentifier: rule.identity.bundleId)
        }
    }
    return (MockProcessInspector(userProcesses: procs), sigV, disc, SpyActionController())
}

@main
struct ProbeMain {
    @MainActor static func main() {
        let args = CommandLine.arguments
        guard let htmlArg = args.first(where: { $0.hasPrefix("--html=") }),
              let rulesArg = args.first(where: { $0.hasPrefix("--rules=") }) else {
            fail("Usage: probe --html=<path> --rules=<path>")
        }
        let htmlURL = URL(fileURLWithPath: String(htmlArg.dropFirst("--html=".count))).resolvingSymlinksInPath().standardizedFileURL
        let rulesURL = URL(fileURLWithPath: String(rulesArg.dropFirst("--rules=".count)))
        let loadResult = try! RuleRegistry.load(externalData: nil, builtinData: try! Data(contentsOf: rulesURL))
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        ProbeHooks.overrideHTMLURL = htmlURL

        func setup(_ prefs: AppPreferencesStore.StoredPreferences) -> (AppDelegate, SpyActionController, WKWebView) {
            ProbeHooks.resetEvents()
            ProbeHooks.savedPrefs = nil
            ProbeHooks.initialPrefs = prefs
            let (inspector, sigV, disc, spy) = makeFixture(catalog: loadResult.catalog)
            let exec = SafeExecutor(
                catalog: loadResult.catalog,
                processInspector: inspector,
                signatureVerifier: sigV,
                guardrailProbe: MockGuardrailProbe(),
                actionController: spy,
                appDiscovery: disc,
                sessionChecker: MockSessionChecker(),
                metricsCollector: MockMetricsCollector(),
                clock: MockClock()
            )
            let del = AppDelegate(ruleLoadResult: loadResult, executor: exec, sessionChecker: MacOSSessionChecker())
            del.openOrFocusDashboard(initialTab: "targets")
            guard let wv = del.dashboardWindow?.underlyingWebView else { fail("missing webview") }
            waitFor("initial snapshot") {
                del.lastSnapshot != nil && (evalJS(wv, "return document.querySelectorAll('#tier1List .t-row').length > 0;") as? Bool == true)
            }
            spin(0.15)
            return (del, spy, wv)
        }

        // S1: Consecutive uncheck Bob -> QuickLook with native __onPreferences + __onSnapshot roundtrip
        do {
            var p = AppPreferencesStore.StoredPreferences()
            p.rememberSelection = true
            p.includeDockInDefaultSafe = true
            p.skipConfirm = true
            p.tier1CustomKeys = ["com.hezongyidev.Bob"]
            p.tier1BatchActions = ["com.hezongyidev.Bob": "quit"]
            let (del, spy, wv) = setup(p)
            ProbeHooks.outboundNames.removeAll()
            clickCheckbox(wv, targetID: "bob")
            expect(ProbeHooks.outboundNames.contains("__onPreferences") && ProbeHooks.outboundNames.contains("__onSnapshot"), "S1 must receive both __onPreferences and __onSnapshot")
            let exp6 = ["apple_scim", "applespell", "dock", "notification_center", "quicklook", "sogou_input"]
            expect(domCheckedIDs(wv) == exp6 && nativeIDs(del) == exp6 && menuSelection(del).ids == exp6, "S1 uncheck bob")
            expect((ProbeHooks.savedPrefs?.savedSelectedTargetIDs.sorted() ?? []) == exp6, "S1 saved 6")
            clickCheckbox(wv, targetID: "quicklook")
            let exp5 = ["apple_scim", "applespell", "dock", "notification_center", "sogou_input"]
            expect(domCheckedIDs(wv) == exp5 && nativeIDs(del) == exp5 && menuSelection(del).ids == exp5, "S1 uncheck ql")
            expect((ProbeHooks.savedPrefs?.savedSelectedTargetIDs.sorted() ?? []) == exp5, "S1 saved 5")
            let prevSnapID = del.lastSnapshot!.snapshotID
            del.refreshBackgroundSnapshot()
            waitFor("S1 resample") { (del.lastSnapshot?.snapshotID ?? 0) > prevSnapID }
            spin(0.1)
            let mAfter = menuSelection(del)
            expect(domCheckedIDs(wv) == exp5 && mAfter.ids == exp5, "S1 resample stays 5")
            del.handlePopoverAction(kind: "batch", ids: mAfter.ids, overrides: mAfter.overrides, snapshotID: del.lastSnapshot?.snapshotID, snapshotAnchor: del.lastSnapshot?.capturedAt)
            waitFor("S1 menu plan") { !ProbeHooks.startedPlans.isEmpty }
            expect(ProbeHooks.startedPlans.last!.orderedTargetIDs.sorted() == exp5, "S1 plan 5")
            expect(spy.totalActionCount == 0, "S1 zero real actions")
            del.dashboardWindow?.teardown()
            print("  [PASS] S1 consecutive uncheck Bob -> QuickLook + bidirectional callbacks + menu plan")
        }

        // S2: Default 6 -> 5 -> 4 -> 5
        do {
            var p = AppPreferencesStore.StoredPreferences()
            p.rememberSelection = true
            p.includeDockInDefaultSafe = true
            let (del, spy, wv) = setup(p)
            clickCheckbox(wv, targetID: "quicklook")
            let exp5 = ["apple_scim", "applespell", "dock", "notification_center", "sogou_input"]
            expect(domCheckedIDs(wv) == exp5 && nativeIDs(del) == exp5 && menuSelection(del).ids == exp5, "S2 6->5")
            clickCheckbox(wv, targetID: "applespell")
            let exp4 = ["apple_scim", "dock", "notification_center", "sogou_input"]
            expect(domCheckedIDs(wv) == exp4 && nativeIDs(del) == exp4 && menuSelection(del).ids == exp4, "S2 5->4")
            clickCheckbox(wv, targetID: "quicklook")
            let exp5b = ["apple_scim", "dock", "notification_center", "quicklook", "sogou_input"]
            expect(domCheckedIDs(wv) == exp5b && nativeIDs(del) == exp5b && menuSelection(del).ids == exp5b, "S2 4->5")
            expect(spy.totalActionCount == 0, "S2 zero real actions")
            del.dashboardWindow?.teardown()
            print("  [PASS] S2 default 6 -> 5 -> 4 -> 5 sync")
        }

        // S3: New empty route supersedes open confirm + crossing 300s boundary
        do {
            var p = AppPreferencesStore.StoredPreferences()
            p.rememberSelection = true
            p.includeDockInDefaultSafe = true
            p.skipConfirm = true
            let (del, spy, wv) = setup(p)
            del.enqueueOrDispatchRefreshRoute(presetSafe: false, requestedTargetIDs: ["quicklook"], hadExplicitTargets: true, strippedUnsafeParams: [], source: "urlScheme")
            spin(0.15)
            _ = evalJS(wv, "document.getElementById('btnRunBatchTargets').click(); return true;")
            waitFor("S3 confirm 1") { ProbeHooks.confirmations.count == 1 }
            expect(ProbeHooks.confirmations[0].forceConfirm, "S3 force confirm 1")
            ProbeHooks.confirmations[0].respond(.alertFirstButtonReturn)
            spin(0.1)
            _ = evalJS(wv, "document.getElementById('btnRunBatchTargets').click(); return true;")
            waitFor("S3 confirm 2") { ProbeHooks.confirmations.count == 2 }
            del.enqueueOrDispatchRefreshRoute(presetSafe: false, requestedTargetIDs: ["nonexistent_app"], hadExplicitTargets: true, strippedUnsafeParams: [], source: "urlScheme")
            spin(0.15)
            ProbeHooks.confirmations[1].respond(.alertSecondButtonReturn)
            spin(0.15)
            expect(ProbeHooks.startedPlans.isEmpty, "S3 old confirm blocked")
            let prevID = del.lastSnapshot!.snapshotID
            del.refreshBackgroundSnapshot()
            waitFor("S3 resample") { (del.lastSnapshot?.snapshotID ?? 0) > prevID }
            spin(0.1)
            expect(domCheckedIDs(wv).isEmpty && nativeIDs(del).isEmpty && menuSelection(del).ids.isEmpty, "S3 new empty route preserved")

            ProbeHooks.confirmations.removeAll()
            ProbeHooks.startedPlans.removeAll()
            del.enqueueOrDispatchRefreshRoute(presetSafe: false, requestedTargetIDs: ["quicklook"], hadExplicitTargets: true, strippedUnsafeParams: [], source: "urlScheme")
            spin(0.15)
            _ = evalJS(wv, "document.getElementById('btnRunBatchTargets').click(); return true;")
            waitFor("S3 confirm 3") { ProbeHooks.confirmations.count == 1 }
            if let ext = del.selectionState.externalPreselection {
                del.selectionState.applyExternalPreselection(
                    windowGeneration: ext.windowGeneration,
                    resolved: ResolvedExternalPreselection(selectedTargetIDs: ["quicklook"], focusedTargetID: nil, skippedDisabledOrUnavailableIDs: []),
                    source: "urlScheme",
                    at: Date().addingTimeInterval(-305)
                )
            }
            ProbeHooks.confirmations[0].respond(.alertSecondButtonReturn)
            spin(0.15)
            expect(ProbeHooks.startedPlans.isEmpty && domCheckedIDs(wv).isEmpty && domExtState(wv).expired, "S3 300s expiry blocked")
            expect(spy.totalActionCount == 0, "S3 zero real actions")
            del.dashboardWindow?.teardown()
            print("  [PASS] S3 confirm superseding + cancel/retry + crossing 300s expiry")
        }

        // S4: Strict batch action overrides via real bridge
        do {
            var p = AppPreferencesStore.StoredPreferences()
            p.rememberSelection = true
            p.includeDockInDefaultSafe = true
            p.skipConfirm = true
            p.tier1CustomKeys = ["com.hezongyidev.Bob"]
            p.tier1BatchActions = ["com.hezongyidev.Bob": "quit"]
            let (del, spy, wv) = setup(p)
            for id in ["apple_scim", "applespell", "dock", "notification_center", "quicklook", "sogou_input"] {
                clickCheckbox(wv, targetID: id)
            }
            let sid = del.lastSnapshot!.snapshotID
            for badPayload in [
                "{action:'requestExecute',mode:'batch',ids:['bob'],snapshotID:\(sid)}",
                "{action:'requestExecute',mode:'batch',ids:['bob'],actionOverrides:{bob:'restart'},snapshotID:\(sid)}",
                "{action:'requestExecute',mode:'batch',ids:['bob'],actionOverrides:{bob:'invalid'},snapshotID:\(sid)}",
                "{action:'requestExecute',mode:'batch',ids:['bob'],actionOverrides:{bob:123},snapshotID:\(sid)}"
            ] {
                _ = evalJS(wv, "window.webkit.messageHandlers.bridge.postMessage(\(badPayload)); return true;")
                spin(0.12)
                expect(ProbeHooks.startedPlans.isEmpty, "S4 rejected \(badPayload)")
            }
            _ = evalJS(wv, "document.getElementById('btnRunBatchTargets').click(); return true;")
            waitFor("S4 normal quit") { !ProbeHooks.startedPlans.isEmpty }
            expect(ProbeHooks.startedPlans[0].orderedTargetIDs == ["bob"] && ProbeHooks.startedPlans[0].actions == ["gracefulQuitOnly"], "S4 normal quit plan")
            expect(spy.totalActionCount == 0, "S4 zero real actions")
            del.dashboardWindow?.teardown()
            print("  [PASS] S4 batch action override strict validation")
        }

        // S5: Restore prior selection (remember=false), expiry reselect (on/off), expiry close, Dock disabled
        do {
            var p = AppPreferencesStore.StoredPreferences()
            p.rememberSelection = false
            p.includeDockInDefaultSafe = true
            let (del, _, wv) = setup(p)
            clickCheckbox(wv, targetID: "quicklook")
            let exp5 = ["apple_scim", "applespell", "dock", "notification_center", "sogou_input"]
            del.enqueueOrDispatchRefreshRoute(presetSafe: false, requestedTargetIDs: ["quicklook"], hadExplicitTargets: true, strippedUnsafeParams: [], source: "urlScheme")
            spin(0.15)
            _ = evalJS(wv, "document.getElementById('btnExitExtSelection').click(); return true;")
            spin(0.15)
            expect(domCheckedIDs(wv) == exp5 && nativeIDs(del) == exp5 && menuSelection(del).ids == exp5, "S5a restore prior 5")
            del.dashboardWindow?.teardown()

            for rememberFlag in [true, false] {
                var pr = AppPreferencesStore.StoredPreferences()
                pr.rememberSelection = rememberFlag
                pr.includeDockInDefaultSafe = true
                let (d2, _, w2) = setup(pr)
                d2.selectionState.applyExternalPreselection(
                    windowGeneration: d2.dashboardWindow!.windowGeneration,
                    resolved: ResolvedExternalPreselection(selectedTargetIDs: ["quicklook"], focusedTargetID: nil, skippedDisabledOrUnavailableIDs: []),
                    source: "urlScheme",
                    at: Date().addingTimeInterval(-305)
                )
                d2.refreshBackgroundSnapshot()
                spin(0.2)
                expect(domExtState(w2).expired && domCheckedIDs(w2).isEmpty, "S5b expired empty")
                clickCheckbox(w2, targetID: "quicklook")
                expect(domCheckedIDs(w2) == ["quicklook"] && nativeIDs(d2) == ["quicklook"] && menuSelection(d2).ids == ["quicklook"] && !domExtState(w2).expired, "S5b reselect remember=\(rememberFlag)")
                if rememberFlag {
                    expect((ProbeHooks.savedPrefs?.savedSelectedTargetIDs ?? []) == ["quicklook"], "S5b saved")
                } else {
                    expect(ProbeHooks.savedPrefs == nil, "S5b not saved")
                }
                d2.selectionState.applyExternalPreselection(
                    windowGeneration: d2.dashboardWindow!.windowGeneration,
                    resolved: ResolvedExternalPreselection(selectedTargetIDs: ["quicklook"], focusedTargetID: nil, skippedDisabledOrUnavailableIDs: []),
                    source: "urlScheme",
                    at: Date().addingTimeInterval(-305)
                )
                _ = d2.selectionState.expireExternalIfNeeded(forGeneration: d2.dashboardWindow!.windowGeneration, at: Date())
                d2.dashboardWindow?.teardown()
                spin(0.1)
                expect(!d2.selectionState.externalPreselectionExpired, "S5c close clears expired")
            }

            var pd = AppPreferencesStore.StoredPreferences()
            pd.rememberSelection = false
            pd.includeDockInDefaultSafe = false
            let (d3, _, w3) = setup(pd)
            let expNoDock = ["apple_scim", "applespell", "notification_center", "quicklook", "sogou_input"]
            expect(domExtState(w3).dockDisabled, "S5d dock disabled")
            clickCheckbox(w3, targetID: "dock")
            expect(domCheckedIDs(w3) == expNoDock && nativeIDs(d3) == expNoDock && menuSelection(d3).ids == expNoDock, "S5d dock blocked")
            d3.dashboardWindow?.teardown()
            print("  [PASS] S5 restore prior 5 + expiry reselect (on/off) + expiry close + dock disabled")
        }

        // S6: Demote Bob + reject stale __onPreferences / __onSnapshot callbacks
        do {
            var p = AppPreferencesStore.StoredPreferences()
            p.rememberSelection = true
            p.includeDockInDefaultSafe = true
            p.tier1CustomKeys = ["com.hezongyidev.Bob"]
            p.tier1BatchActions = ["com.hezongyidev.Bob": "quit"]
            let (del, _, wv) = setup(p)
            _ = evalJS(wv, """
              var more = document.querySelector('#tier1List [data-target-id="bob"] [aria-haspopup="menu"]');
              more.click();
              var item = document.querySelector('#tier1List [data-target-id="bob"] [role="menuitem"]');
              item.click();
              return true;
            """)
            spin(0.18)
            let exp6 = ["apple_scim", "applespell", "dock", "notification_center", "quicklook", "sogou_input"]
            expect(domCheckedIDs(wv) == exp6 && nativeIDs(del) == exp6 && menuSelection(del).ids == exp6, "S6 demote bob")

            var stalePayload = UIPayloadMapper.mapSnapshotDict(
                del.lastSnapshot!, ruleLoadResult: loadResult, preferencesDict: AppPreferencesStore.toDict(p),
                ledgerDict: [:], isStalePreInjected: false, selectionState: nil
            )
            stalePayload["resolvedTier1SelectedIDs"] = ["apple_scim","applespell","bob","dock","notification_center","quicklook","sogou_input"]
            stalePayload["nativeSelectionEpoch"] = NSNumber(value: del.selectionState.nativeSelectionEpoch)
            stalePayload["appliedClientSelectionRev"] = NSNumber(value: 0)
            var stalePrefs = AppPreferencesStore.toDict(p)
            stalePrefs["nativeSelectionEpoch"] = NSNumber(value: del.selectionState.nativeSelectionEpoch)
            stalePrefs["appliedClientSelectionRev"] = NSNumber(value: 0)
            del.dashboardWindow?.sendToJS(functionName: "__onPreferences", jsonObject: stalePrefs)
            del.dashboardWindow?.sendToJS(functionName: "__onSnapshot", jsonObject: stalePayload)
            spin(0.12)
            expect(domCheckedIDs(wv) == exp6, "S6 stale callbacks ignored")
            let bobInT1 = (evalJS(wv, "return document.querySelector('#tier1List [data-target-id=\"bob\"]') !== null;") as? Bool) ?? false
            expect(!bobInT1, "S6 bob stays in Tier 2")
            del.dashboardWindow?.teardown()
            print("  [PASS] S6 demote Bob + stale __onPreferences/__onSnapshot ignored")
        }

        print("UI_BRIDGE_PROBE_PASSED: \(htmlURL.lastPathComponent)")
    }
}
''',
            "utf-8",
        )
        files.append(probe_swift)

        bin_path = WORK / "ui_bridge_probe"
        cmd = [
            "swiftc", "-swift-version", "6",
            "-target", "arm64-apple-macosx14.0",
            "-framework", "AppKit", "-framework", "WebKit", "-framework", "Foundation", "-framework", "ServiceManagement",
            "-o", str(bin_path),
        ] + [str(f) for f in files]

        comp = subprocess.run(cmd, capture_output=True, text=True)
        if comp.returncode != 0:
            print(comp.stdout)
            print(comp.stderr, file=sys.stderr)
            return comp.returncode

        rules_path = ROOT / "rules" / "builtin_rules.json"
        targets = [
            ("SOURCE", ROOT / "Sources" / "ReSilkyApp" / "Resources" / "ui.html"),
        ]
        packed_html = ROOT / "ReSilky.app" / "Contents" / "Resources" / "ui.html"
        if packed_html.exists():
            targets.append(("PACKED", packed_html))

        for label, html_path in targets:
            print(f"=== Bidirectional WKWebView probe [{label}] ===")
            run = subprocess.run([str(bin_path), f"--html={html_path}", f"--rules={rules_path}"], capture_output=True, text=True, timeout=60)
            print(run.stdout, end="")
            if run.returncode != 0:
                print(run.stderr, file=sys.stderr)
                return run.returncode
        return 0
    finally:
        shutil.rmtree(WORK, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
