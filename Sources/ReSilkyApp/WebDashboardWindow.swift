// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Foundation
import WebKit

@MainActor
protocol WebDashboardDelegate: AnyObject {
    func dashboardDidBecomeReady(generation: UInt64)
    func dashboardDidRequestRefresh(generation: UInt64)
    func dashboardDidRequestExecute(
        ids: [String],
        mode: String,
        actionOverrides: [String: String],
        fromExternalPreselection: Bool,
        snapshotID: UInt64?,
        generation: UInt64
    )
    func dashboardDidToggleHostname(reveal: Bool, generation: UInt64)
    func dashboardDidRequestRecovery(targetID: String, generation: UInt64)
    func dashboardDidRequestReopenApp(targetID: String, generation: UInt64)
    func dashboardDidRequestCopySanitizedReport(generation: UInt64)
    func dashboardDidRequestCopySharePosterText(generation: UInt64)
    func dashboardDidRequestCopyPresetURL(preset: String, generation: UInt64)
    func dashboardDidRecordConfigLog(title: String, sub: String, generation: UInt64)
    func dashboardDidRequestCheckForUpdates(generation: UInt64)
    func dashboardDidRequestOpenReleasePage(urlString: String, generation: UInt64)
    func dashboardDidUpdatePreferences(_ updates: [String: Any], generation: UInt64)
    func dashboardDidSyncSessionSelection(ids: [String], isExternal: Bool, generation: UInt64)
    func dashboardDidSyncSessionSelection(ids: [String], isExternal: Bool, selectionRev: UInt64?, expectedNativeEpoch: UInt64?, generation: UInt64)
    func dashboardDidClearExternalPreselection(generation: UInt64)
    func dashboardDidRequestOpenLoginItemsSettings(generation: UInt64)
    func dashboardDidRejectInvalidRequest(reason: String, generation: UInt64)
    func dashboardDidClose(generation: UInt64)
}

extension WebDashboardDelegate {
    func dashboardDidSyncSessionSelection(ids: [String], isExternal: Bool, selectionRev: UInt64?, expectedNativeEpoch: UInt64?, generation: UInt64) {
        dashboardDidSyncSessionSelection(ids: ids, isExternal: isExternal, generation: generation)
    }
}

@MainActor
private protocol WeakScriptMessageProxyTarget: AnyObject {
    func handleScriptMessage(_ message: WKScriptMessage)
}

private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    private weak var target: (any WeakScriptMessageProxyTarget)?

    init(target: any WeakScriptMessageProxyTarget) {
        self.target = target
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            target?.handleScriptMessage(message)
        }
    }
}

private final class WindowDragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
            if action == "Minimize" {
                window.miniaturize(self)
            } else if action != "None" {
                window.zoom(self)
            }
            return
        }
        window.performDrag(with: event)
    }
}

@MainActor
final class WebDashboardWindow: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WeakScriptMessageProxyTarget {
    let windowGeneration: UInt64
    private let expectedHTMLURL: URL
    weak var dashboardDelegate: (any WebDashboardDelegate)?

    private var window: NSWindow?
    private var webView: WKWebView?
    private var bridgeProxy: WeakScriptMessageProxy?
    private var isActive: Bool = true
    private var contentRecoveryAttempts: Int = 0
    private let maxContentRecoveryAttempts: Int = 2

    var underlyingWindow: NSWindow? { window }
    var underlyingWebView: WKWebView? { webView }
    var onDidFinishNavigation: (() -> Void)?

    @inline(never)
    init(
        generation: UInt64,
        htmlURL: URL,
        preloadedPayloadDict: [String: Any]?,
        themeMode: String = "auto",
        autosaveFrame: Bool = true
    ) {
        self.windowGeneration = generation
        self.expectedHTMLURL = htmlURL.resolvingSymlinksInPath().standardizedFileURL
        super.init()

        let contentRect = NSRect(x: 0, y: 0, width: 996, height: 650)
        let win = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 840, height: 580)
        win.title = "ReSilky"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.center()
        if autosaveFrame {
            win.setFrameAutosaveName("ReSilkyMainWindowFrame")
        }
        win.delegate = self

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let userContentController = WKUserContentController()
        if let preloadedPayloadDict,
           let scriptSource = UIPayloadMapper.encodeSafePreloadScript(payloadDict: preloadedPayloadDict) {
            let userScript = WKUserScript(
                source: scriptSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .page
            )
            userContentController.addUserScript(userScript)
        }

        let proxy = WeakScriptMessageProxy(target: self)
        userContentController.add(proxy, contentWorld: .page, name: "bridge")
        config.userContentController = userContentController

        let container = NSView(frame: contentRect)
        container.autoresizingMask = [.width, .height]

        let wv = WKWebView(frame: contentRect, configuration: config)
        wv.translatesAutoresizingMaskIntoConstraints = false
        wv.navigationDelegate = self
        wv.uiDelegate = self
        container.addSubview(wv)

        // Native drag overlay zones (avoid overlapping right-side header buttons and top floating banner)
        let sidebarTopDragView = WindowDragView(frame: .zero)
        sidebarTopDragView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(sidebarTopDragView)

        let sidebarBrandDragView = WindowDragView(frame: .zero)
        sidebarBrandDragView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(sidebarBrandDragView)

        let canvasTopEdgeDragView = WindowDragView(frame: .zero)
        canvasTopEdgeDragView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(canvasTopEdgeDragView)

        NSLayoutConstraint.activate([
            wv.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            wv.topAnchor.constraint(equalTo: container.topAnchor),
            wv.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            sidebarTopDragView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 78),
            sidebarTopDragView.widthAnchor.constraint(equalToConstant: 142),
            sidebarTopDragView.topAnchor.constraint(equalTo: container.topAnchor),
            sidebarTopDragView.heightAnchor.constraint(equalToConstant: 44),

            sidebarBrandDragView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            sidebarBrandDragView.widthAnchor.constraint(equalToConstant: 220),
            sidebarBrandDragView.topAnchor.constraint(equalTo: container.topAnchor, constant: 44),
            sidebarBrandDragView.heightAnchor.constraint(equalToConstant: 50),

            canvasTopEdgeDragView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 220),
            canvasTopEdgeDragView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            canvasTopEdgeDragView.topAnchor.constraint(equalTo: container.topAnchor),
            canvasTopEdgeDragView.heightAnchor.constraint(equalToConstant: 14)
        ])

        win.contentView = container

        self.window = win
        self.webView = wv
        self.bridgeProxy = proxy

        applyThemeMode(themeMode)

        // Narrow read access strictly to the single ui.html file
        wv.loadFileURL(expectedHTMLURL, allowingReadAccessTo: expectedHTMLURL)
    }

    func applyThemeMode(_ themeMode: String) {
        guard let win = window, let wv = webView else { return }
        let isDark: Bool
        switch themeMode {
        case "light":
            win.appearance = NSAppearance(named: .aqua)
            wv.appearance = NSAppearance(named: .aqua)
            isDark = false
        case "dark":
            win.appearance = NSAppearance(named: .darkAqua)
            wv.appearance = NSAppearance(named: .darkAqua)
            isDark = true
        default:
            win.appearance = nil
            wv.appearance = nil
            isDark = (NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        }
        let bg = isDark
            ? NSColor(srgbRed: 0.137, green: 0.153, blue: 0.188, alpha: 1.0)
            : NSColor(srgbRed: 0.953, green: 0.961, blue: 0.973, alpha: 1.0)
        win.backgroundColor = bg
        wv.underPageBackgroundColor = bg
    }

    func showAndActivate() {
        guard isActive, let window else { return }
        window.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate()
    }

    @inline(never)
    func sendToJS(functionName: String, jsonObject: Any) {
        guard isActive, let webView else { return }
        let script = "if (typeof window[fn] === 'function') { window[fn](payload); }"
        webView.callAsyncJavaScript(
            script,
            arguments: ["fn": functionName, "payload": jsonObject],
            in: nil,
            in: .page
        ) { _ in }
    }

    func teardown() {
        let wasActive = isActive
        isActive = false

        if let wv = webView {
            wv.stopLoading()
            wv.navigationDelegate = nil
            wv.uiDelegate = nil
            wv.configuration.userContentController.removeScriptMessageHandler(forName: "bridge", contentWorld: .page)
            wv.configuration.userContentController.removeAllScriptMessageHandlers()
            wv.configuration.userContentController.removeAllUserScripts()
            wv.removeFromSuperview()
        }

        if let win = window {
            win.delegate = nil
            win.contentView = nil
            win.orderOut(nil)
        }

        webView = nil
        bridgeProxy = nil
        window = nil

        if wasActive {
            dashboardDelegate?.dashboardDidClose(generation: windowGeneration)
        }
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        teardown()
    }

    // MARK: - WeakScriptMessageProxyTarget

    private static func isValidTargetIdentifier(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 64 && s.allSatisfy { ch in ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_") }
    }

    private static func parsePositiveSnapshotID(_ raw: Any?) -> UInt64? {
        guard let num = parseNonNegativeUInt64(raw), num > 0 else { return nil }
        return num
    }

    private static func parseNonNegativeUInt64(_ raw: Any?) -> UInt64? {
        guard let num = raw as? NSNumber else { return nil }
        if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
        let dbl = num.doubleValue
        guard dbl.isFinite, dbl >= 0, dbl <= 9_007_199_254_740_991.0, dbl.rounded() == dbl else {
            return nil
        }
        return UInt64(dbl)
    }

    private static func parseStrictActionOverrides(_ raw: Any?) -> [String: String]? {
        guard let raw, !(raw is NSNull) else { return [:] }
        guard let dict = raw as? [String: Any] else { return nil }
        var overrides: [String: String] = [:]
        for (k, v) in dict {
            guard isValidTargetIdentifier(k),
                  let str = v as? String,
                  (str == "quit" || str == "restart") else {
                return nil
            }
            overrides[k] = str
        }
        return overrides
    }

    fileprivate func handleScriptMessage(_ message: WKScriptMessage) {
        guard isActive,
              let webView,
              message.webView === webView,
              message.name == "bridge",
              message.frameInfo.isMainFrame,
              message.frameInfo.request.url?.resolvingSymlinksInPath().standardizedFileURL == expectedHTMLURL,
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else {
            return
        }

        switch action {
        case "ready":
            dashboardDelegate?.dashboardDidBecomeReady(generation: windowGeneration)

        case "refresh":
            dashboardDelegate?.dashboardDidRequestRefresh(generation: windowGeneration)

        case "requestExecute":
            let rawMode = (body["mode"] as? String) ?? "batch"
            let mode: String
            switch rawMode {
            case "repair", "singleQuit", "singleRestart", "singleRefresh":
                mode = rawMode
            default:
                mode = "batch"
            }
            guard let rawIDs = body["ids"] as? [String],
                  !rawIDs.isEmpty else {
                return
            }
            guard rawIDs.count <= 64 else {
                dashboardDelegate?.dashboardDidRejectInvalidRequest(reason: "too_many_targets", generation: windowGeneration)
                return
            }
            let sanitizedIDs = rawIDs.filter { Self.isValidTargetIdentifier($0) }
            guard !sanitizedIDs.isEmpty, sanitizedIDs.count == rawIDs.count else {
                dashboardDelegate?.dashboardDidRejectInvalidRequest(reason: "invalid_target_id", generation: windowGeneration)
                return
            }
            guard let snapshotID = Self.parsePositiveSnapshotID(body["snapshotID"]) else {
                dashboardDelegate?.dashboardDidRejectInvalidRequest(reason: "missing_snapshot_id", generation: windowGeneration)
                return
            }

            guard let overrides = Self.parseStrictActionOverrides(body["actionOverrides"]) else {
                dashboardDelegate?.dashboardDidRejectInvalidRequest(reason: "invalid_action_override", generation: windowGeneration)
                return
            }
            let fromExternal = (body["fromExternalPreselection"] as? Bool) ?? false
            dashboardDelegate?.dashboardDidRequestExecute(
                ids: sanitizedIDs,
                mode: mode,
                actionOverrides: overrides,
                fromExternalPreselection: fromExternal,
                snapshotID: snapshotID,
                generation: windowGeneration
            )

        case "toggleHostname":
            let reveal = (body["reveal"] as? Bool) ?? false
            dashboardDelegate?.dashboardDidToggleHostname(reveal: reveal, generation: windowGeneration)

        case "revealRecoveryApp":
            guard let targetID = body["targetID"] as? String,
                  Self.isValidTargetIdentifier(targetID) else {
                return
            }
            dashboardDelegate?.dashboardDidRequestRecovery(targetID: targetID, generation: windowGeneration)

        case "reopenApp":
            guard let targetID = body["targetID"] as? String,
                  Self.isValidTargetIdentifier(targetID) else {
                return
            }
            dashboardDelegate?.dashboardDidRequestReopenApp(targetID: targetID, generation: windowGeneration)

        case "copySanitizedReport":
            dashboardDelegate?.dashboardDidRequestCopySanitizedReport(generation: windowGeneration)

        case "copySharePosterText":
            dashboardDelegate?.dashboardDidRequestCopySharePosterText(generation: windowGeneration)

        case "copyPresetURL":
            guard let preset = body["preset"] as? String,
                  preset == "safe" || preset == "finder" else {
                return
            }
            dashboardDelegate?.dashboardDidRequestCopyPresetURL(preset: preset, generation: windowGeneration)

        case "recordConfigLog":
            guard let title = body["title"] as? String,
                  let sub = body["sub"] as? String else {
                return
            }
            let cleanTitle = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            let cleanSub = String(sub.trimmingCharacters(in: .whitespacesAndNewlines).prefix(180))
            guard !cleanTitle.isEmpty else { return }
            dashboardDelegate?.dashboardDidRecordConfigLog(title: cleanTitle, sub: cleanSub, generation: windowGeneration)

        case "checkForUpdates":
            dashboardDelegate?.dashboardDidRequestCheckForUpdates(generation: windowGeneration)

        case "openReleasePage":
            guard let urlString = body["url"] as? String,
                  urlString.count <= 256 else {
                return
            }
            dashboardDelegate?.dashboardDidRequestOpenReleasePage(urlString: urlString, generation: windowGeneration)

        case "updatePreferences":
            guard let rawUpdates = body["preferences"] as? [String: Any] else { return }
            var updates = rawUpdates.filter { !$0.key.hasPrefix("__") }
            if let revRaw = body["selectionRev"], !(revRaw is NSNull) {
                guard let rev = Self.parseNonNegativeUInt64(revRaw) else {
                    dashboardDelegate?.dashboardDidRejectInvalidRequest(reason: "invalid_selection_sync", generation: windowGeneration)
                    return
                }
                updates["__selectionRev"] = NSNumber(value: rev)
            }
            if let epochRaw = body["expectedNativeEpoch"], !(epochRaw is NSNull) {
                guard let epoch = Self.parseNonNegativeUInt64(epochRaw) else {
                    dashboardDelegate?.dashboardDidRejectInvalidRequest(reason: "invalid_selection_sync", generation: windowGeneration)
                    return
                }
                updates["__expectedNativeEpoch"] = NSNumber(value: epoch)
            }
            if let rawSel = body["sessionSelectionIDs"], !(rawSel is NSNull) {
                guard let rawIDs = rawSel as? [String], rawIDs.count <= 64 else {
                    dashboardDelegate?.dashboardDidRejectInvalidRequest(reason: "invalid_selection_sync", generation: windowGeneration)
                    return
                }
                let sanitizedIDs = rawIDs.filter { Self.isValidTargetIdentifier($0) }
                guard sanitizedIDs.count == rawIDs.count else {
                    dashboardDelegate?.dashboardDidRejectInvalidRequest(reason: "invalid_selection_sync", generation: windowGeneration)
                    return
                }
                updates["__sessionSelectionIDs"] = sanitizedIDs
                updates["__sessionSelectionIsExternal"] = (body["sessionSelectionIsExternal"] as? Bool) ?? false
            }
            dashboardDelegate?.dashboardDidUpdatePreferences(updates, generation: windowGeneration)

        case "syncSessionSelection":
            guard let rawIDs = body["ids"] as? [String], rawIDs.count <= 64 else { return }
            let sanitizedIDs = rawIDs.filter { Self.isValidTargetIdentifier($0) }
            guard sanitizedIDs.count == rawIDs.count else { return }
            let isExternal = (body["isExternal"] as? Bool) ?? false
            let rev = Self.parseNonNegativeUInt64(body["selectionRev"])
            let epoch = Self.parseNonNegativeUInt64(body["expectedNativeEpoch"])
            dashboardDelegate?.dashboardDidSyncSessionSelection(
                ids: sanitizedIDs,
                isExternal: isExternal,
                selectionRev: rev,
                expectedNativeEpoch: epoch,
                generation: windowGeneration
            )

        case "clearExternalPreselection":
            dashboardDelegate?.dashboardDidClearExternalPreselection(generation: windowGeneration)

        case "openLoginItemsSettings":
            dashboardDelegate?.dashboardDidRequestOpenLoginItemsSettings(generation: windowGeneration)

        default:
            break
        }
    }

    // MARK: - WKNavigationDelegate & WKUIDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let isAllowedMainFrame = (navigationAction.targetFrame?.isMainFrame == true)
        let isExpectedFile = (navigationAction.request.url?.resolvingSymlinksInPath().standardizedFileURL == expectedHTMLURL)
        let isOtherNav = (navigationAction.navigationType == .other)

        if isActive && webView === self.webView && isAllowedMainFrame && isExpectedFile && isOtherNav {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard isActive, webView === self.webView else { return }
        onDidFinishNavigation?()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        presentNavigationErrorAlert(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        presentNavigationErrorAlert(error)
    }

    private static func localizedAlertText(_ zhHans: String, _ zhHant: String, _ en: String) -> String {
        let primary = Locale.preferredLanguages.first ?? "zh-Hans"
        if primary.contains("Hant") || primary.contains("TW") || primary.contains("HK") || primary.contains("MO") {
            return zhHant
        }
        if primary.hasPrefix("en") {
            return en
        }
        return zhHans
    }

    private func presentNavigationErrorAlert(_ error: Error) {
        guard isActive else { return }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = Self.localizedAlertText("界面加载失败", "介面載入失敗", "Failed to Load Interface")
        alert.informativeText = Self.localizedAlertText(
            "无法加载本地界面文件（\(error.localizedDescription)）。请检查 ReSilky.app 资源完整性。",
            "無法載入本地介面檔案（\(error.localizedDescription)）。請檢查 ReSilky.app 資源完整性。",
            "Could not load local interface file (\(error.localizedDescription)). Please verify ReSilky.app bundle resources."
        )
        alert.addButton(withTitle: Self.localizedAlertText("知道了", "知道了", "OK"))
        if let window {
            alert.beginSheetModal(for: window, completionHandler: nil)
        } else {
            alert.runModal()
        }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard isActive, webView === self.webView else { return }
        contentRecoveryAttempts += 1
        if contentRecoveryAttempts <= maxContentRecoveryAttempts {
            // Re-load only the read-only view; never replay any execution plan
            webView.loadFileURL(expectedHTMLURL, allowingReadAccessTo: expectedHTMLURL)
        } else if let window {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = Self.localizedAlertText("界面渲染进程多次异常退出", "介面算繪進程多次異常結束", "Web Renderer Terminated Repeatedly")
            alert.informativeText = Self.localizedAlertText(
                "为保护系统安全，已停止自动重载；正在运行的后台安全收尾不受影响。您可关闭并重新打开窗口。",
                "為保護系統安全，已停止自動重新載入；正在執行的背景安全收尾不受影響。您可關閉並重新開啟視窗。",
                "Automatic reload paused for safety; active background tasks are unaffected. Close and reopen the window."
            )
            alert.addButton(withTitle: Self.localizedAlertText("知道了", "知道了", "OK"))
            alert.beginSheetModal(for: window, completionHandler: nil)
        }
    }
}
