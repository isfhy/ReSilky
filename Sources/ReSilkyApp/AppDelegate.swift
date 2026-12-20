// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Foundation
import ReSilkyCore
import ReSilkyPlatform
import ServiceManagement

@MainActor
enum AppPreferencesStore {
    private static let storageKey = "com.isfhy.resilky.preferences.v1"

    struct StoredPreferences {
        var themeMode: String = "auto"
        var languageMode: String = "auto"
        var hideRealHostnameByDefault: Bool = true
        var rememberSelection: Bool = true
        var includeDockInDefaultSafe: Bool = true
        var skipConfirm: Bool = false
        var dynamicThresholdMB: Int = 50
        var ignoredBundleIDs: [String] = []
        var hasSavedSelection: Bool = false
        var savedSelectedTargetIDs: [String] = []
        var explicitIncludedTargetIDs: [String] = []
        var explicitExcludedTargetIDs: [String] = []
        var selectionSchemaVersion: Int = 2
        var tier1CustomKeys: [String] = []
        var tier1ExcludedBuiltinIDs: [String] = []
        var tier1BatchActions: [String: String] = [:]
        var lockedTargetKeys: [String] = []
        var autoLockedOnceKeys: [String] = []
        var disabledRuleIDs: [String] = []
        var menuBarResidencyEnabled: Bool = true
        var hideDockIcon: Bool = false

        func toSelectionPreferences(disabledRuleIDs overrideDisabled: Set<String>? = nil) -> TargetSelectionPreferences {
            TargetSelectionPreferences(
                rememberSelection: rememberSelection,
                includeDockInDefaultSafe: includeDockInDefaultSafe,
                hasSavedSelection: hasSavedSelection,
                savedSelectedTargetIDs: Set(savedSelectedTargetIDs),
                explicitIncludedTargetIDs: Set(explicitIncludedTargetIDs),
                explicitExcludedTargetIDs: Set(explicitExcludedTargetIDs),
                tier1CustomKeys: Set(tier1CustomKeys),
                tier1ExcludedBuiltinIDs: Set(tier1ExcludedBuiltinIDs),
                ignoredBundleIDs: Set(ignoredBundleIDs),
                tier1BatchActions: tier1BatchActions,
                disabledRuleIDs: overrideDisabled ?? Set(disabledRuleIDs)
            )
        }
    }

    static func load() -> StoredPreferences {
        guard let dict = UserDefaults.standard.dictionary(forKey: storageKey) else {
            return StoredPreferences()
        }
        var out = StoredPreferences()
        if let v = dict["themeMode"] as? String { out.themeMode = v }
        if let v = dict["languageMode"] as? String { out.languageMode = v }
        if let v = dict["hideRealHostnameByDefault"] as? Bool { out.hideRealHostnameByDefault = v }
        if let v = dict["rememberSelection"] as? Bool { out.rememberSelection = v }
        if let v = dict["includeDockInDefaultSafe"] as? Bool { out.includeDockInDefaultSafe = v }
        if let v = dict["skipConfirm"] as? Bool { out.skipConfirm = v }
        if let v = dict["dynamicThresholdMB"] as? Int { out.dynamicThresholdMB = v }
        if let v = dict["ignoredBundleIDs"] as? [String] { out.ignoredBundleIDs = v }
        if let v = dict["savedSelectedTargetIDs"] as? [String] { out.savedSelectedTargetIDs = v }
        if let v = dict["explicitIncludedTargetIDs"] as? [String] { out.explicitIncludedTargetIDs = v }
        if let v = dict["explicitExcludedTargetIDs"] as? [String] { out.explicitExcludedTargetIDs = v }
        if let v = dict["selectionSchemaVersion"] as? Int {
            out.selectionSchemaVersion = v
        } else {
            out.selectionSchemaVersion = 1
        }
        if let v = dict["hasSavedSelection"] as? Bool {
            out.hasSavedSelection = v
        } else {
            out.hasSavedSelection = !out.savedSelectedTargetIDs.isEmpty
        }
        if let v = dict["tier1CustomKeys"] as? [String] { out.tier1CustomKeys = v }
        if let v = dict["tier1ExcludedBuiltinIDs"] as? [String] { out.tier1ExcludedBuiltinIDs = v }
        if let v = dict["tier1BatchActions"] as? [String: String] { out.tier1BatchActions = v }
        if let v = dict["lockedTargetKeys"] as? [String] { out.lockedTargetKeys = v }
        if let v = dict["autoLockedOnceKeys"] as? [String] { out.autoLockedOnceKeys = v }
        if let v = dict["disabledRuleIDs"] as? [String] { out.disabledRuleIDs = v }
        if let v = dict["menuBarResidencyEnabled"] as? Bool { out.menuBarResidencyEnabled = v }
        if let v = dict["hideDockIcon"] as? Bool { out.hideDockIcon = v }
        return sanitized(out)
    }

    private static func rawDict(_ clean: StoredPreferences) -> [String: Any] {
        [
            "themeMode": clean.themeMode,
            "languageMode": clean.languageMode,
            "hideRealHostnameByDefault": clean.hideRealHostnameByDefault,
            "rememberSelection": clean.rememberSelection,
            "includeDockInDefaultSafe": clean.includeDockInDefaultSafe,
            "skipConfirm": clean.skipConfirm,
            "dynamicThresholdMB": clean.dynamicThresholdMB,
            "ignoredBundleIDs": clean.ignoredBundleIDs,
            "hasSavedSelection": clean.hasSavedSelection,
            "savedSelectedTargetIDs": clean.savedSelectedTargetIDs,
            "explicitIncludedTargetIDs": clean.explicitIncludedTargetIDs,
            "explicitExcludedTargetIDs": clean.explicitExcludedTargetIDs,
            "selectionSchemaVersion": 2,
            "tier1CustomKeys": clean.tier1CustomKeys,
            "tier1ExcludedBuiltinIDs": clean.tier1ExcludedBuiltinIDs,
            "tier1BatchActions": clean.tier1BatchActions,
            "lockedTargetKeys": clean.lockedTargetKeys,
            "autoLockedOnceKeys": clean.autoLockedOnceKeys,
            "disabledRuleIDs": clean.disabledRuleIDs,
            "menuBarResidencyEnabled": clean.menuBarResidencyEnabled,
            "hideDockIcon": clean.hideDockIcon
        ]
    }

    static func save(_ prefs: StoredPreferences) {
        UserDefaults.standard.set(rawDict(sanitized(prefs)), forKey: storageKey)
    }

    private static func sanitizeStringKeys(_ list: [String], limit: Int) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in list {
            guard !raw.isEmpty, raw.count <= 128, raw.allSatisfy(\.isASCII), seen.insert(raw).inserted else {
                continue
            }
            result.append(raw)
            if result.count >= limit { break }
        }
        return result
    }

    static func sanitized(_ prefs: StoredPreferences) -> StoredPreferences {
        var out = prefs
        if !["auto", "light", "dark"].contains(out.themeMode) {
            out.themeMode = "auto"
        }
        if !["auto", "zh-Hans", "zh-Hant", "en"].contains(out.languageMode) {
            out.languageMode = "auto"
        }
        out.dynamicThresholdMB = min(500, max(50, out.dynamicThresholdMB))
        out.ignoredBundleIDs = sanitizeStringKeys(out.ignoredBundleIDs, limit: 100).sorted()
        out.tier1CustomKeys = sanitizeStringKeys(out.tier1CustomKeys, limit: 64)
        out.tier1ExcludedBuiltinIDs = sanitizeStringKeys(out.tier1ExcludedBuiltinIDs, limit: 16)
        out.lockedTargetKeys = sanitizeStringKeys(out.lockedTargetKeys, limit: 64)
        out.autoLockedOnceKeys = sanitizeStringKeys(out.autoLockedOnceKeys, limit: 64)
        out.disabledRuleIDs = sanitizeStringKeys(out.disabledRuleIDs, limit: 64).sorted()
        var cleanActions: [String: String] = [:]
        for (k, v) in out.tier1BatchActions where !k.isEmpty && k.count <= 128 && k.allSatisfy(\.isASCII) && (v == "quit" || v == "restart") {
            cleanActions[k] = v
            if cleanActions.count >= 64 { break }
        }
        out.tier1BatchActions = cleanActions
        out.savedSelectedTargetIDs = sanitizeStringKeys(out.savedSelectedTargetIDs.filter {
            $0.count <= 64 && $0.allSatisfy { ch in ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_") }
        }, limit: 64)
        out.explicitIncludedTargetIDs = sanitizeStringKeys(out.explicitIncludedTargetIDs.filter {
            $0.count <= 64 && $0.allSatisfy { ch in ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_") }
        }, limit: 64)
        out.explicitExcludedTargetIDs = sanitizeStringKeys(out.explicitExcludedTargetIDs.filter {
            $0.count <= 64 && $0.allSatisfy { ch in ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_") }
        }, limit: 64)
        out.selectionSchemaVersion = 2
        // Anti-lockout invariant: Dock icon cannot be hidden unless menu bar residency is enabled
        if !out.menuBarResidencyEnabled {
            out.hideDockIcon = false
        }
        return out
    }

    static func applyGlobalAppearance(themeMode: String) {
        switch themeMode {
        case "light":
            NSApp.appearance = NSAppearance(named: .aqua)
        case "dark":
            NSApp.appearance = NSAppearance(named: .darkAqua)
        default:
            NSApp.appearance = nil
        }
    }

    static func resolvedTheme(for themeMode: String) -> String {
        switch themeMode {
        case "light": return "light"
        case "dark": return "dark"
        default:
            let best = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            return best == .darkAqua ? "dark" : "light"
        }
    }

    static func resolvedLanguage(for languageMode: String) -> String {
        if ["zh-Hans", "zh-Hant", "en"].contains(languageMode) {
            return languageMode
        }
        let primary = Locale.preferredLanguages.first ?? "zh-Hans"
        if primary.contains("Hant") || primary.contains("TW") || primary.contains("HK") || primary.contains("MO") {
            return "zh-Hant"
        }
        if primary.hasPrefix("en") {
            return "en"
        }
        return "zh-Hans"
    }

    static func queryLaunchAtLoginState() -> (enabled: Bool, status: String) {
        switch SMAppService.mainApp.status {
        case .enabled:
            return (true, "enabled")
        case .requiresApproval:
            return (true, "requiresApproval")
        case .notRegistered:
            return (false, "notRegistered")
        case .notFound:
            return (false, "notFound")
        @unknown default:
            return (false, "unavailable")
        }
    }

    static func toDict(_ prefs: StoredPreferences) -> [String: Any] {
        let clean = sanitized(prefs)
        let login = queryLaunchAtLoginState()
        var d = rawDict(clean)
        d["resolvedTheme"] = resolvedTheme(for: clean.themeMode)
        d["resolvedLanguage"] = resolvedLanguage(for: clean.languageMode)
        d["launchAtLoginEnabled"] = login.enabled
        d["launchAtLoginStatus"] = login.status
        return d
    }
}

@MainActor
enum OperationLedgerStore {
    private static let storageKey = "com.isfhy.resilky.ledger.v1"
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
    private static let measuredTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func loadDict() -> [String: Any] {
        let dict: [String: Any]?
        if let stored = UserDefaults.standard.dictionary(forKey: storageKey) {
            dict = stored
        } else if let data = UserDefaults.standard.data(forKey: storageKey),
                  let legacy = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            dict = legacy
        } else {
            dict = nil
        }
        guard let dict else {
            return [
                "refreshCount": 0,
                "totalSavedMiB": 0,
                "lastMeasuredHasResult": false,
                "lastMeasuredComparable": false,
                "entries": [[String: Any]]()
            ]
        }
        let refreshCount = max(0, (dict["refreshCount"] as? Int) ?? 0)
        let totalSavedMiB = max(0, (dict["totalSavedMiB"] as? Int) ?? 0)
        let lastHas = (dict["lastMeasuredHasResult"] as? Bool) ?? false
        let lastComp = (dict["lastMeasuredComparable"] as? Bool) ?? false
        let rawEntries = (dict["entries"] as? [[String: Any]]) ?? []
        let parsed: [[String: Any]] = rawEntries.prefix(200).compactMap { item in
            guard let date = item["date"] as? String,
                  let time = item["time"] as? String,
                  let cat = item["cat"] as? String,
                  let title = item["title"] as? String,
                  let sub = item["sub"] as? String else {
                return nil
            }
            var entry: [String: Any] = [
                "date": date,
                "time": time,
                "cat": cat,
                "title": title,
                "sub": sub,
                "freedMB": max(0, (item["freedMB"] as? Int) ?? 0)
            ]
            if let rtid = item["recoveryTargetID"] as? String {
                entry["recoveryTargetID"] = rtid
            }
            return entry
        }
        var out: [String: Any] = [
            "refreshCount": refreshCount,
            "totalSavedMiB": totalSavedMiB,
            "lastMeasuredHasResult": lastHas,
            "lastMeasuredComparable": lastComp,
            "entries": parsed
        ]
        if lastHas, let t = dict["lastMeasuredTime"] as? String, !t.isEmpty {
            out["lastMeasuredTime"] = t
        }
        if lastHas && lastComp,
           let delta = (dict["lastMeasuredDeltaMiB"] as? Double) ?? (dict["lastMeasuredDeltaMiB"] as? NSNumber)?.doubleValue,
           delta.isFinite {
            out["lastMeasuredDeltaMiB"] = abs(delta) < 0.05 ? 0.0 : ((delta * 10).rounded() / 10)
        }
        return out
    }

    static func appendEntry(
        to ledgerDict: inout [String: Any],
        cat: String,
        title: String,
        sub: String,
        freedMB: Int = 0,
        incrementRefreshCount: Bool = false,
        recoveryTargetID: String? = nil,
        measuredResult: (comparable: Bool, deltaMiB: Double?)? = nil
    ) {
        let now = Date()
        var entry: [String: Any] = [
            "date": dateFormatter.string(from: now),
            "time": timeFormatter.string(from: now),
            "cat": cat,
            "title": title,
            "sub": sub,
            "freedMB": max(0, freedMB)
        ]
        if let recoveryTargetID { entry["recoveryTargetID"] = recoveryTargetID }
        let existing = (ledgerDict["entries"] as? [[String: Any]]) ?? []
        let nextEntries = [entry] + existing.prefix(199)
        let nextCount = max(0, (ledgerDict["refreshCount"] as? Int) ?? 0) + (incrementRefreshCount ? 1 : 0)
        let nextSaved = max(0, (ledgerDict["totalSavedMiB"] as? Int) ?? 0) + max(0, freedMB)
        var nextLedger: [String: Any] = [
            "refreshCount": nextCount,
            "totalSavedMiB": nextSaved,
            "entries": nextEntries
        ]
        if let measuredResult {
            nextLedger["lastMeasuredHasResult"] = true
            nextLedger["lastMeasuredTime"] = measuredTimeFormatter.string(from: now)
            if measuredResult.comparable, let rawDelta = measuredResult.deltaMiB, rawDelta.isFinite {
                let rounded = abs(rawDelta) < 0.05 ? 0.0 : ((rawDelta * 10).rounded() / 10)
                nextLedger["lastMeasuredComparable"] = true
                nextLedger["lastMeasuredDeltaMiB"] = rounded
            } else {
                nextLedger["lastMeasuredComparable"] = false
            }
        } else {
            let prevHas = (ledgerDict["lastMeasuredHasResult"] as? Bool) ?? false
            let prevComp = (ledgerDict["lastMeasuredComparable"] as? Bool) ?? false
            nextLedger["lastMeasuredHasResult"] = prevHas
            nextLedger["lastMeasuredComparable"] = prevComp
            if prevHas, let prevTime = ledgerDict["lastMeasuredTime"] as? String, !prevTime.isEmpty {
                nextLedger["lastMeasuredTime"] = prevTime
            }
            if prevHas && prevComp,
               let prevDelta = (ledgerDict["lastMeasuredDeltaMiB"] as? Double) ?? (ledgerDict["lastMeasuredDeltaMiB"] as? NSNumber)?.doubleValue,
               prevDelta.isFinite {
                nextLedger["lastMeasuredDeltaMiB"] = prevDelta
            }
        }
        ledgerDict = nextLedger
        UserDefaults.standard.set(ledgerDict, forKey: storageKey)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, WebDashboardDelegate, NSMenuDelegate, NSPopoverDelegate {
    private let ruleLoadResult: RuleLoadResult
    private let executor: SafeExecutor
    private let sessionChecker: MacOSSessionChecker

    private var preferences: AppPreferencesStore.StoredPreferences
    private var ledgerDict: [String: Any]
    private var windowGenerationCounter: UInt64 = 0
    private var dashboardWindow: WebDashboardWindow?
    private var statusItem: NSStatusItem?
    private var menuBarPopover: NSPopover?
    private var currentActivationPolicy: NSApplication.ActivationPolicy = .regular
    private struct PendingRefreshRoute {
        let windowGeneration: UInt64
        let presetSafe: Bool
        let requestedTargetIDs: [String]
        let hadExplicitTargets: Bool
        let strippedUnsafeParams: [String]
        let source: String
    }

    private var windowReadyForRoutes: Bool = false
    private var pendingURLRoute: [String: Any]?
    private var pendingRefreshRoute: PendingRefreshRoute?
    private var pendingInvalidRouteMessage: String?
    private var lastSnapshot: SystemSnapshot?
    private var latestSnapshotSeq: UInt64 = 0
    private var lastCachedPayloadDict: [String: Any]?
    private var lastDoneSummaryText: String?
    private var popoverRefreshSeq: UInt64 = 0
    private var popoverIsRefreshing: Bool = false
    private var popoverDisplayedSnapshot: SystemSnapshot?
    private var popoverDisplayedSnapshotID: UInt64?
    private var popoverDisplayedAnchor: Date?
    private var lastHeadlessFeedback: MenuBarFeedbackBanner?
    private var statusFlashTask: Task<Void, Never>?
    private var selectionState = SessionSelectionState()
    private var lastHandledClientSelectionRev: UInt64 = 0
    private var confirmationRequestSeq: UInt64 = 0
    private var pendingConfirmationSeq: UInt64?
    private var isPreparingConfirmation: Bool = false
    private var activeExecutionTask: Task<Void, Never>?
    private var hostnameAutoHideTask: Task<Void, Never>?
    private var shouldTerminateWhenExecutionCompletes: Bool = false
    private var pendingTerminationReply: Bool = false
    private var recoveryURLsByTargetID: [String: URL] = [:]
    private var reopenableURLsByTargetID: [String: URL] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var appearanceObserver: NSObjectProtocol?
    private var detailPopoverText: String?
    private var detailPopover: NSPopover?

    init(
        ruleLoadResult: RuleLoadResult,
        executor: SafeExecutor,
        sessionChecker: MacOSSessionChecker
    ) {
        self.ruleLoadResult = ruleLoadResult
        self.executor = executor
        self.sessionChecker = sessionChecker
        let loaded = AppPreferencesStore.load()
        self.preferences = loaded
        self.ledgerDict = OperationLedgerStore.loadDict()
        self.currentActivationPolicy = (loaded.menuBarResidencyEnabled && loaded.hideDockIcon) ? .accessory : .regular
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let disabledSet = Set(preferences.disabledRuleIDs)
        Task {
            await executor.setDisabledRuleIDs(disabledSet)
        }
        AppPreferencesStore.applyGlobalAppearance(themeMode: preferences.themeMode)
        applyResidencyAndActivationPolicy(restoreWindowFocus: false)
        setupMenus()
        installWorkspaceObservers()
        installAppearanceObserver()
        if preferences.menuBarResidencyEnabled && preferences.hideDockIcon {
            refreshBackgroundSnapshot()
        } else {
            openOrFocusDashboard()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        let parsed = ReSilkyURLRouter.parse(url)

        switch parsed.action {
        case .invalid(let reason):
            openOrFocusDashboard()
            let msg = L("忽略无效唤起链接（", "忽略無效喚起連結（", "Ignored invalid URL (") + reason + L("）。", "）。", ").")
            if windowReadyForRoutes, let win = dashboardWindow {
                sendNotice(win, "warn", msg)
            } else {
                pendingInvalidRouteMessage = msg
            }

        case .openTab(let tab, let subtab):
            let mappedTab: String
            switch tab {
            case .home, .overview:
                mappedTab = "overview"
            case .status:
                switch subtab {
                case .protected: mappedTab = "targets"
                case .logs: mappedTab = "logs"
                case .overview, nil: mappedTab = "overview"
                }
            case .targets:
                mappedTab = "targets"
            case .rescue:
                mappedTab = "rescue"
            case .logs:
                mappedTab = "logs"
            case .settings:
                mappedTab = "settings"
            }
            let openedFresh = (dashboardWindow == nil)
            openOrFocusDashboard(initialTab: mappedTab)
            if !openedFresh || subtab != nil {
                dispatchOrQueueURLRoute(UIPayloadMapper.urlRouteDict(
                    kind: "openTab",
                    tab: mappedTab,
                    subtab: subtab?.rawValue,
                    presetSafe: false,
                    targetIDs: [],
                    focusTargetID: nil,
                    strippedUnsafeParams: parsed.strippedUnsafeParams,
                    source: "urlScheme"
                ))
            }

        case .prepareRefresh(let presetSafe, let requestedIDs, let hadExplicitTargets):
            enqueueOrDispatchRefreshRoute(
                presetSafe: presetSafe,
                requestedTargetIDs: requestedIDs,
                hadExplicitTargets: hadExplicitTargets,
                strippedUnsafeParams: parsed.strippedUnsafeParams,
                source: "urlScheme"
            )

        case .prepareRepair(let targetID):
            openOrFocusDashboard(initialTab: "rescue")
            let validTarget = ReSilkyURLRouter.validateRepairTargetID(targetID, against: ruleLoadResult.catalog)
            dispatchOrQueueURLRoute(UIPayloadMapper.urlRouteDict(
                kind: "prepareRepair",
                tab: "rescue",
                subtab: nil,
                presetSafe: false,
                targetIDs: [],
                focusTargetID: validTarget,
                strippedUnsafeParams: parsed.strippedUnsafeParams,
                source: "urlScheme"
            ))
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if preferences.menuBarResidencyEnabled && preferences.hideDockIcon {
                if menuBarPopover?.isShown != true {
                    toggleMenuBarPopover()
                }
            } else {
                openOrFocusDashboard()
            }
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        if activeExecutionTask != nil {
            shouldTerminateWhenExecutionCompletes = !preferences.menuBarResidencyEnabled
            return false
        }
        return !preferences.menuBarResidencyEnabled
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if activeExecutionTask != nil {
            pendingTerminationReply = true
            return .terminateLater
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        hostnameAutoHideTask?.cancel()
        hostnameAutoHideTask = nil
        statusFlashTask?.cancel()
        statusFlashTask = nil
        closeMenuBarPopover()
        let nc = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            nc.removeObserver(token)
        }
        workspaceObservers.removeAll()
        let dnc = DistributedNotificationCenter.default()
        for token in distributedObservers {
            dnc.removeObserver(token)
        }
        distributedObservers.removeAll()
        if let appearanceObserver {
            dnc.removeObserver(appearanceObserver)
            self.appearanceObserver = nil
        }
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        dashboardWindow?.teardown()
        dashboardWindow = nil
        AppIconResolver.shared.clearCache()
    }

    // MARK: - Localization & Appearance

    private var currentLang: String {
        AppPreferencesStore.resolvedLanguage(for: preferences.languageMode)
    }

    @inline(never)
    private func L(_ zhHans: String, _ zhHant: String, _ en: String) -> String {
        switch currentLang {
        case "zh-Hant": return zhHant
        case "en": return en
        default: return zhHans
        }
    }

    @inline(never)
    private func sendNotice(_ win: WebDashboardWindow?, _ level: String, _ message: String, resetRunning: Bool = false) {
        win?.sendToJS(functionName: "__onNotice", jsonObject: ["level": level, "message": message, "resetRunning": resetRunning])
    }

    private var effectivePopoverAppearance: NSAppearance? {
        switch preferences.themeMode {
        case "light": return NSAppearance(named: .aqua)
        case "dark": return NSAppearance(named: .darkAqua)
        default: return nil
        }
    }

    // MARK: - Menu & Lifecycle

    private func setupMenus() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("显示主窗口", "顯示主視窗", "Show Main Window"), action: #selector(menuShowWindow), keyEquivalent: "")
        appMenu.addItem(withTitle: L("重新体检", "重新體檢", "Rescan System"), action: #selector(menuRefreshSnapshot), keyEquivalent: "r")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: L("关闭窗口", "關閉視窗", "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: L("退出 ReSilky", "結束 ReSilky", "Quit ReSilky"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: L("撤销", "還原", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: L("重做", "重做", "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: L("剪切", "剪下", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L("复制", "複製", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L("粘贴", "貼上", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("全选", "全選", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    private func installWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let checker = sessionChecker
        let names: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.sessionDidResignActiveNotification,
            NSWorkspace.sessionDidBecomeActiveNotification
        ]
        for name in names {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                checker.incrementWakeEpoch()
            }
            workspaceObservers.append(token)
        }
        let dnc = DistributedNotificationCenter.default()
        for lockName in [Notification.Name("com.apple.screenIsLocked"), Notification.Name("com.apple.screenIsUnlocked")] {
            let token = dnc.addObserver(forName: lockName, object: nil, queue: .main) { _ in
                checker.incrementWakeEpoch()
            }
            distributedObservers.append(token)
        }
    }

    private func installAppearanceObserver() {
        appearanceObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.preferences.themeMode == "auto" else { return }
                AppPreferencesStore.applyGlobalAppearance(themeMode: "auto")
                self.dashboardWindow?.applyThemeMode("auto")
                let prefsDict = AppPreferencesStore.toDict(self.preferences)
                if let snap = self.lastSnapshot {
                    self.lastCachedPayloadDict = self.buildPayloadDict(for: snap, prefsDict: prefsDict, isStalePreInjected: false)
                }
                self.dashboardWindow?.sendToJS(functionName: "__onPreferences", jsonObject: prefsDict)
            }
        }
    }

    private func applyResidencyAndActivationPolicy(restoreWindowFocus: Bool) {
        if preferences.menuBarResidencyEnabled {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                if let btn = item.button {
                    btn.image = makeMenuBarIcon()
                    btn.imagePosition = .imageLeading
                    btn.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
                    btn.target = self
                    btn.action = #selector(handleStatusItemClick(_:))
                    btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
                    btn.toolTip = "ReSilky"
                }
                statusItem = item
            }
            updateStatusItemTitle()
        } else {
            closeMenuBarPopover()
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        }

        let targetPolicy: NSApplication.ActivationPolicy = (preferences.menuBarResidencyEnabled && preferences.hideDockIcon) ? .accessory : .regular
        if NSApp.activationPolicy() != targetPolicy || targetPolicy != currentActivationPolicy {
            NSApp.setActivationPolicy(targetPolicy)
            currentActivationPolicy = targetPolicy
            if targetPolicy == .regular {
                setupMenus()
            }
        }
        if restoreWindowFocus && dashboardWindow != nil {
            dashboardWindow?.showAndActivate()
            DispatchQueue.main.async { [weak self] in
                self?.dashboardWindow?.showAndActivate()
            }
        }
    }

    private func updateStatusItemTitle() {
        guard let btn = statusItem?.button else { return }
        if let metrics = lastSnapshot?.availability.metrics {
            btn.title = " \(metrics.memoryFreePercent)%"
        } else {
            btn.title = ""
        }
    }

    private func flashStatusItem(symbol: String, durationSeconds: Double = 3.5) {
        statusFlashTask?.cancel()
        statusFlashTask = nil
        guard let btn = statusItem?.button else { return }
        btn.title = " \(symbol)"
        let ns = UInt64(max(0.5, durationSeconds) * 1_000_000_000)
        statusFlashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled, let self else { return }
            self.updateStatusItemTitle()
        }
    }

    private func currentSelectionSnapshot(
        for targets: [TargetSnapshot],
        generation: UInt64,
        at now: Date = Date()
    ) -> SessionSelectionSnapshot {
        selectionState.effectiveSelection(
            targets: targets,
            preferences: preferences.toSelectionPreferences(),
            generation: generation,
            at: now
        )
    }

    private func buildPayloadDict(
        for snap: SystemSnapshot,
        prefsDict: [String: Any],
        isStalePreInjected: Bool = false,
        at now: Date = Date()
    ) -> [String: Any] {
        let gen = dashboardWindow?.windowGeneration ?? windowGenerationCounter
        let selSnapshot = currentSelectionSnapshot(for: snap.targets, generation: gen, at: now)
        var payload = UIPayloadMapper.mapSnapshotDict(
            snap,
            ruleLoadResult: ruleLoadResult,
            preferencesDict: prefsDict,
            ledgerDict: ledgerDict,
            isStalePreInjected: isStalePreInjected,
            selectionState: selSnapshot,
            nativeSelectionEpoch: selectionState.nativeSelectionEpoch,
            appliedClientSelectionRev: lastHandledClientSelectionRev
        )
        if !preferences.hideRealHostnameByDefault {
            payload["defaultHostName"] = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        }
        return payload
    }

    private func prefsDictForJS(_ base: [String: Any]) -> [String: Any] {
        var out = base
        out["nativeSelectionEpoch"] = NSNumber(value: selectionState.nativeSelectionEpoch)
        out["appliedClientSelectionRev"] = NSNumber(value: lastHandledClientSelectionRev)
        return out
    }

    private func pushSelectionSnapshotToUI(forGeneration generation: UInt64, notice: String? = nil) {
        if let snap = lastSnapshot {
            let prefsDict = AppPreferencesStore.toDict(preferences)
            let payloadDict = buildPayloadDict(for: snap, prefsDict: prefsDict, isStalePreInjected: false)
            lastCachedPayloadDict = payloadDict
            if let win = dashboardWindow, win.windowGeneration == generation {
                win.sendToJS(functionName: "__onPreferences", jsonObject: prefsDictForJS(prefsDict))
                win.sendToJS(functionName: "__onSnapshot", jsonObject: payloadDict)
                if let notice {
                    sendNotice(win, "warn", notice, resetRunning: true)
                }
            }
        } else if let notice, let win = dashboardWindow, win.windowGeneration == generation {
            sendNotice(win, "warn", notice, resetRunning: true)
        }
        rebuildShownPopoverIfNeeded()
    }

    private func rebuildShownPopoverIfNeeded() {
        guard let pop = menuBarPopover, pop.isShown else { return }
        pop.contentViewController = makePopoverController(
            snapshot: popoverIsRefreshing ? nil : popoverDisplayedSnapshot,
            isRefreshing: popoverIsRefreshing,
            snapshotID: popoverIsRefreshing ? nil : popoverDisplayedSnapshotID,
            snapshotAnchor: popoverIsRefreshing ? nil : popoverDisplayedAnchor
        )
    }

    private func makePopoverController(
        snapshot: SystemSnapshot?,
        isRefreshing: Bool,
        snapshotID: UInt64?,
        snapshotAnchor: Date?
    ) -> MenuBarPopoverController {
        let now = Date()
        let isDark = AppPreferencesStore.resolvedTheme(for: preferences.themeMode) == "dark"
        let gen = dashboardWindow?.windowGeneration ?? windowGenerationCounter
        let didExpire = selectionState.expireExternalIfNeeded(forGeneration: gen, at: now)
        let selSnapshot: SessionSelectionSnapshot?
        if !isRefreshing, let snapshot {
            selSnapshot = currentSelectionSnapshot(for: snapshot.targets, generation: gen, at: now)
        } else {
            selSnapshot = nil
        }
        if didExpire, let win = dashboardWindow, win.windowGeneration == gen {
            pushSelectionSnapshotToUI(forGeneration: gen, notice: L("临时预选已过期，已清空勾选；可点击「恢复普通选择」或重新勾选。", "臨時預選已過期，已清空勾選；可點擊「恢復一般選擇」或重新勾選。", "Temporary preselection expired and was cleared. Restore normal selection or pick items again."))
        }
        let extActive = selSnapshot?.isExternalActive ?? (selectionState.activeExternal(forGeneration: gen, at: now) != nil)
        let extExpired = selSnapshot?.externalExpired ?? selectionState.isExternalExpired(forGeneration: gen)
        let vc = MenuBarPopoverController(
            snapshot: snapshot,
            preferences: preferences,
            lang: currentLang,
            isDark: isDark,
            isRefreshing: isRefreshing,
            snapshotID: snapshotID,
            snapshotAnchor: snapshotAnchor,
            recentFeedback: lastHeadlessFeedback,
            resolvedBatchSelection: selSnapshot?.resolved,
            isExternalSelectionActive: extActive,
            isExternalSelectionExpired: extExpired
        )
        vc.onAction = { [weak self] kind, ids, overrides, snapID, anchor in
            self?.handlePopoverAction(kind: kind, ids: ids, overrides: overrides, snapshotID: snapID, snapshotAnchor: anchor)
        }
        vc.onDismissFeedback = { [weak self] in
            guard let self else { return }
            self.lastHeadlessFeedback = nil
            self.rebuildShownPopoverIfNeeded()
        }
        return vc
    }

    private func makeMenuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            NSColor.labelColor.setFill()

            // Three tapered flowing silk streamlines matching the ReSilky brand mark
            let topWave = NSBezierPath()
            topWave.move(to: NSPoint(x: 1.5, y: 9.1))
            topWave.curve(to: NSPoint(x: 16.5, y: 12.1),
                          controlPoint1: NSPoint(x: 6.8, y: 8.6),
                          controlPoint2: NSPoint(x: 11.4, y: 16.6))
            topWave.curve(to: NSPoint(x: 15.6, y: 11.7),
                          controlPoint1: NSPoint(x: 16.7, y: 11.8),
                          controlPoint2: NSPoint(x: 16.2, y: 11.5))
            topWave.curve(to: NSPoint(x: 1.5, y: 9.1),
                          controlPoint1: NSPoint(x: 11.8, y: 13.7),
                          controlPoint2: NSPoint(x: 6.4, y: 7.4))
            topWave.close()
            topWave.fill()

            let midWave = NSBezierPath()
            midWave.move(to: NSPoint(x: 2.3, y: 5.8))
            midWave.curve(to: NSPoint(x: 15.3, y: 8.0),
                          controlPoint1: NSPoint(x: 7.2, y: 5.4),
                          controlPoint2: NSPoint(x: 11.0, y: 12.1))
            midWave.curve(to: NSPoint(x: 14.5, y: 7.7),
                          controlPoint1: NSPoint(x: 15.5, y: 7.8),
                          controlPoint2: NSPoint(x: 15.0, y: 7.5))
            midWave.curve(to: NSPoint(x: 2.3, y: 5.8),
                          controlPoint1: NSPoint(x: 11.1, y: 9.6),
                          controlPoint2: NSPoint(x: 6.7, y: 4.3))
            midWave.close()
            midWave.fill()

            let lowWave = NSBezierPath()
            lowWave.move(to: NSPoint(x: 4.3, y: 3.3))
            lowWave.curve(to: NSPoint(x: 13.1, y: 5.1),
                          controlPoint1: NSPoint(x: 7.8, y: 3.2),
                          controlPoint2: NSPoint(x: 10.4, y: 7.7))
            lowWave.curve(to: NSPoint(x: 12.4, y: 4.9),
                          controlPoint1: NSPoint(x: 13.2, y: 4.9),
                          controlPoint2: NSPoint(x: 12.8, y: 4.7))
            lowWave.curve(to: NSPoint(x: 4.3, y: 3.3),
                          controlPoint1: NSPoint(x: 10.1, y: 5.8),
                          controlPoint2: NSPoint(x: 7.3, y: 2.4))
            lowWave.close()
            lowWave.fill()

            return true
        }
        img.isTemplate = true
        return img
    }

    @objc private func handleStatusItemClick(_ sender: Any?) {
        let ev = NSApp.currentEvent
        let isRight = (ev?.type == .rightMouseUp) || (ev?.modifierFlags.contains(.control) == true)
        if isRight {
            closeMenuBarPopover()
            presentStatusItemMenu()
        } else {
            toggleMenuBarPopover()
        }
    }

    private func toggleMenuBarPopover() {
        if let pop = menuBarPopover, pop.isShown {
            closeMenuBarPopover()
            return
        }
        guard let btn = statusItem?.button else {
            openOrFocusDashboard()
            return
        }
        popoverRefreshSeq &+= 1
        let seq = popoverRefreshSeq
        popoverIsRefreshing = true
        popoverDisplayedSnapshot = nil
        popoverDisplayedSnapshotID = nil
        popoverDisplayedAnchor = nil
        let vc = makePopoverController(snapshot: nil, isRefreshing: true, snapshotID: nil, snapshotAnchor: nil)

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.appearance = effectivePopoverAppearance
        pop.contentViewController = vc
        pop.delegate = self
        menuBarPopover = pop
        pop.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
        refreshBackgroundSnapshot(forPopoverSeq: seq)
    }

    private func showHeadlessFeedbackPopover() {
        guard preferences.menuBarResidencyEnabled,
              dashboardWindow == nil,
              let btn = statusItem?.button else {
            return
        }
        if let existing = menuBarPopover, existing.isShown {
            rebuildShownPopoverIfNeeded()
            return
        }
        popoverIsRefreshing = false
        popoverDisplayedSnapshot = lastSnapshot
        popoverDisplayedSnapshotID = lastSnapshot?.snapshotID
        popoverDisplayedAnchor = lastSnapshot?.capturedAt
        let vc = makePopoverController(
            snapshot: lastSnapshot,
            isRefreshing: false,
            snapshotID: lastSnapshot?.snapshotID,
            snapshotAnchor: lastSnapshot?.capturedAt
        )
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.appearance = effectivePopoverAppearance
        pop.contentViewController = vc
        pop.delegate = self
        menuBarPopover = pop
        pop.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
    }

    private func consumePendingRoutesIfNeeded(snapshot: SystemSnapshot, to win: WebDashboardWindow) {
        if let invalidMsg = pendingInvalidRouteMessage {
            pendingInvalidRouteMessage = nil
            sendNotice(win, "warn", invalidMsg)
        }
        if let refreshReq = pendingRefreshRoute {
            pendingRefreshRoute = nil
            if refreshReq.windowGeneration == win.windowGeneration {
                dispatchResolvedRefreshRoute(refreshReq, snapshot: snapshot, to: win)
            }
        } else if let routeDict = pendingURLRoute {
            pendingURLRoute = nil
            win.sendToJS(functionName: "__onURLRoute", jsonObject: routeDict)
        }
    }

    private func refreshBackgroundSnapshot(forPopoverSeq seq: UInt64? = nil) {
        guard activeExecutionTask == nil else { return }
        latestSnapshotSeq &+= 1
        let snapSeq = latestSnapshotSeq
        Task { @MainActor [weak self] in
            guard let self else { return }
            let gen = self.dashboardWindow?.windowGeneration ?? self.windowGenerationCounter
            let snapshot = await self.executor.captureSnapshot(windowGeneration: gen)
            guard snapSeq == self.latestSnapshotSeq else { return }
            let prefsDict = AppPreferencesStore.toDict(self.preferences)
            let payloadDict = self.buildPayloadDict(for: snapshot, prefsDict: prefsDict, isStalePreInjected: false)
            self.lastSnapshot = snapshot
            self.lastCachedPayloadDict = payloadDict
            self.updateStatusItemTitle()
            if let win = self.dashboardWindow, win.windowGeneration == gen {
                win.sendToJS(functionName: "__onSnapshot", jsonObject: payloadDict)
                self.windowReadyForRoutes = snapshot.canExecute
                self.consumePendingRoutesIfNeeded(snapshot: snapshot, to: win)
            }
            if let seq,
               seq == self.popoverRefreshSeq,
               let currentPop = self.menuBarPopover,
               currentPop.isShown {
                self.popoverIsRefreshing = false
                self.popoverDisplayedSnapshot = snapshot
                self.popoverDisplayedSnapshotID = snapshot.snapshotID
                self.popoverDisplayedAnchor = snapshot.capturedAt
                currentPop.contentViewController = self.makePopoverController(
                    snapshot: snapshot,
                    isRefreshing: false,
                    snapshotID: snapshot.snapshotID,
                    snapshotAnchor: snapshot.capturedAt
                )
            }
        }
    }

    private func closeMenuBarPopover() {
        popoverRefreshSeq &+= 1
        popoverIsRefreshing = false
        popoverDisplayedSnapshot = nil
        popoverDisplayedSnapshotID = nil
        popoverDisplayedAnchor = nil
        menuBarPopover?.performClose(nil)
        menuBarPopover?.contentViewController = nil
        menuBarPopover = nil
    }

    nonisolated func popoverDidClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            popoverRefreshSeq &+= 1
            popoverIsRefreshing = false
            popoverDisplayedSnapshot = nil
            popoverDisplayedSnapshotID = nil
            popoverDisplayedAnchor = nil
            menuBarPopover?.contentViewController = nil
            menuBarPopover = nil
        }
    }

    private func presentStatusItemMenu() {
        guard let item = statusItem, let btn = item.button else { return }
        let menu = NSMenu()
        menu.delegate = self

        let summaryTitle: String
        if let metrics = lastSnapshot?.availability.metrics {
            summaryTitle = "ReSilky · " + L("可用内存 ", "可用記憶體 ", "Free RAM ") + "\(metrics.memoryFreePercent)%"
        } else {
            summaryTitle = L("ReSilky · 就绪", "ReSilky · 就緒", "ReSilky · Ready")
        }
        let header = NSMenuItem(title: summaryTitle, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(NSMenuItem.separator())

        menu.addItem(withTitle: L("打开 ReSilky 面板", "開啟 ReSilky 面板", "Open ReSilky"), action: #selector(menuShowWindow), keyEquivalent: "")
        menu.addItem(withTitle: L("快速轻刷（安全项）", "快速輕整理（安全項）", "Quick Refresh (Safe)"), action: #selector(menuQuickRefreshSafe), keyEquivalent: "")
        menu.addItem(withTitle: L("重新体检", "重新體檢", "Rescan System"), action: #selector(menuRescanFromBar), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())

        let hideDockItem = NSMenuItem(title: L("隐藏 Dock 图标", "隱藏 Dock 圖示", "Hide Dock Icon"), action: #selector(menuToggleHideDock), keyEquivalent: "")
        hideDockItem.state = preferences.hideDockIcon ? .on : .off
        menu.addItem(hideDockItem)
        menu.addItem(withTitle: L("设置…", "設定…", "Settings…"), action: #selector(menuOpenSettings), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: L("退出 ReSilky", "結束 ReSilky", "Quit ReSilky"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        item.menu = menu
        btn.performClick(nil)
    }

    nonisolated func menuDidClose(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            statusItem?.menu = nil
        }
    }

    private func handlePopoverAction(
        kind: String,
        ids: [String],
        overrides: [String: String],
        snapshotID: UInt64?,
        snapshotAnchor: Date?
    ) {
        closeMenuBarPopover()
        let gen = dashboardWindow?.windowGeneration ?? windowGenerationCounter
        if kind == "recover" {
            guard let id = ids.first else { return }
            performManualLaunch(targetID: id, isUndoReopen: false, generation: dashboardWindow?.windowGeneration)
            return
        }
        if kind == "reopen" {
            guard let id = ids.first else { return }
            performManualLaunch(targetID: id, isUndoReopen: true, generation: dashboardWindow?.windowGeneration)
            return
        }
        if kind == "batch" || kind == "singleQuit" || kind == "repair" {
            guard let reqSnapID = snapshotID,
                  reqSnapID > 0,
                  let anchor = snapshotAnchor,
                  let liveSnap = lastSnapshot,
                  liveSnap.canExecute,
                  liveSnap.snapshotID == reqSnapID,
                  anchor == liveSnap.capturedAt else {
                lastHeadlessFeedback = MenuBarFeedbackBanner(
                    tone: "warn",
                    title: L("列表已更新", "清單已更新", "List Updated"),
                    detail: L("状态已刷新，请确认最新列表后再点击操作。", "狀態已重新整理，請確認最新清單後再點擊操作。", "Status refreshed; please review the latest list before acting."),
                    items: lastHeadlessFeedback?.items ?? []
                )
                flashStatusItem(symbol: "!")
                showHeadlessFeedbackPopover()
                refreshBackgroundSnapshot()
                return
            }
        }
        let isExtActive = (selectionState.activeExternal(forGeneration: gen, at: Date()) != nil)
        switch kind {
        case "batch":
            handleRequestExecute(ids: ids, mode: "batch", actionOverrides: overrides, fromExternalPreselection: isExtActive, generation: gen, allowHeadless: true, expectedSnapshotID: snapshotID, expectedSnapshotAnchor: snapshotAnchor)
        case "singleQuit":
            guard let id = ids.first else { return }
            handleRequestExecute(ids: [id], mode: "singleQuit", actionOverrides: [id: "quit"], fromExternalPreselection: false, generation: gen, allowHeadless: true, expectedSnapshotID: snapshotID, expectedSnapshotAnchor: snapshotAnchor)
        case "repair":
            guard let id = ids.first else { return }
            handleRequestExecute(ids: [id], mode: "repair", actionOverrides: [:], fromExternalPreselection: false, generation: gen, allowHeadless: true, expectedSnapshotID: snapshotID, expectedSnapshotAnchor: snapshotAnchor)
        default:
            openTabFromMenuBar(ids.first ?? "overview")
        }
    }

    private func openTabFromMenuBar(_ tab: String) {
        if let existing = dashboardWindow {
            dispatchOrQueueURLRoute(UIPayloadMapper.urlRouteDict(
                kind: "openTab",
                tab: tab,
                subtab: nil,
                presetSafe: false,
                targetIDs: [],
                focusTargetID: nil,
                strippedUnsafeParams: [],
                source: "menuBar"
            ))
            DispatchQueue.main.async {
                existing.showAndActivate()
            }
        } else {
            openOrFocusDashboard(initialTab: tab)
        }
    }

    @objc private func menuShowWindow() {
        openOrFocusDashboard()
    }

    private func enqueueOrDispatchRefreshRoute(
        presetSafe: Bool,
        requestedTargetIDs: [String],
        hadExplicitTargets: Bool,
        strippedUnsafeParams: [String],
        source: String
    ) {
        let alreadyReady = (dashboardWindow != nil && windowReadyForRoutes && lastSnapshot != nil && lastSnapshot?.canExecute == true)
        openOrFocusDashboard(initialTab: "targets")
        guard let win = dashboardWindow else { return }
        let req = PendingRefreshRoute(
            windowGeneration: win.windowGeneration,
            presetSafe: presetSafe,
            requestedTargetIDs: requestedTargetIDs,
            hadExplicitTargets: hadExplicitTargets,
            strippedUnsafeParams: strippedUnsafeParams,
            source: source
        )
        if alreadyReady, let snap = lastSnapshot {
            dispatchResolvedRefreshRoute(req, snapshot: snap, to: win)
        } else {
            pendingRefreshRoute = req
        }
    }

    private func dispatchResolvedRefreshRoute(
        _ req: PendingRefreshRoute,
        snapshot: SystemSnapshot,
        to win: WebDashboardWindow
    ) {
        guard snapshot.availability.isAvailable else {
            pendingConfirmationSeq = nil
            selectionState.applyExternalPreselection(
                windowGeneration: win.windowGeneration,
                resolved: ResolvedExternalPreselection(selectedTargetIDs: [], focusedTargetID: nil, skippedDisabledOrUnavailableIDs: req.requestedTargetIDs),
                source: req.source,
                at: Date()
            )
            sendNotice(win, "warn", L("当前系统指标不可用，未能应用外部预选。", "目前系統指標不可用，未能套用外部預選。", "System metrics unavailable; external preselection skipped."))
            rebuildShownPopoverIfNeeded()
            return
        }
        pendingConfirmationSeq = nil
        let dynIDs = Set(snapshot.targets.filter { $0.sourceKind == .dynamicApp }.map(\.id))
        let safeIDs = ReSilkyURLRouter.filterRefreshTargetIDs(
            req.requestedTargetIDs,
            against: ruleLoadResult.catalog,
            availableDynamicIDs: dynIDs
        )
        let effectivePresetSafe = req.hadExplicitTargets ? false : req.presetSafe
        let resolved = TargetSelectionResolver.resolveExternalPreselection(
            targets: snapshot.targets,
            presetSafe: effectivePresetSafe,
            requestedTargetIDs: safeIDs,
            hadExplicitTargets: req.hadExplicitTargets,
            preferences: preferences.toSelectionPreferences()
        )
        let extState = selectionState.applyExternalPreselection(
            windowGeneration: win.windowGeneration,
            resolved: resolved,
            source: req.source,
            at: Date()
        )
        rebuildShownPopoverIfNeeded()
        win.sendToJS(functionName: "__onURLRoute", jsonObject: UIPayloadMapper.urlRouteDict(
            kind: "prepareRefresh",
            tab: "targets",
            subtab: nil,
            presetSafe: effectivePresetSafe,
            targetIDs: resolved.selectedTargetIDs,
            focusTargetID: resolved.focusedTargetID,
            strippedUnsafeParams: req.strippedUnsafeParams,
            source: req.source,
            isExternalPreselection: true,
            hadExplicitTargets: req.hadExplicitTargets,
            externalOriginTargetIDs: extState.originTargetIDs.sorted(),
            externalPreselectionExpired: false,
            nativeSelectionEpoch: selectionState.nativeSelectionEpoch,
            appliedClientSelectionRev: lastHandledClientSelectionRev
        ))
    }

    @objc private func menuQuickRefreshSafe() {
        enqueueOrDispatchRefreshRoute(
            presetSafe: true,
            requestedTargetIDs: [],
            hadExplicitTargets: false,
            strippedUnsafeParams: [],
            source: "menuBar"
        )
    }

    @objc private func menuRescanFromBar() {
        if windowReadyForRoutes, let win = dashboardWindow {
            win.showAndActivate()
            refreshAndPushSnapshot(forGeneration: win.windowGeneration, recordScanLog: true)
        } else {
            openOrFocusDashboard()
        }
    }

    @objc private func menuToggleHideDock() {
        dashboardDidUpdatePreferences(["hideDockIcon": !preferences.hideDockIcon], generation: dashboardWindow?.windowGeneration ?? 0)
    }

    @objc private func menuOpenSettings() {
        openTabFromMenuBar("settings")
    }

    private func dispatchOrQueueURLRoute(_ routeDict: [String: Any]) {
        if windowReadyForRoutes, let win = dashboardWindow {
            win.sendToJS(functionName: "__onURLRoute", jsonObject: routeDict)
        } else {
            pendingURLRoute = routeDict
        }
    }

    @objc private func menuRefreshSnapshot() {
        guard let win = dashboardWindow else {
            openOrFocusDashboard()
            return
        }
        refreshAndPushSnapshot(forGeneration: win.windowGeneration, recordScanLog: true)
    }

    private func openOrFocusDashboard(initialTab: String? = nil) {
        if let existing = dashboardWindow {
            existing.showAndActivate()
            return
        }

        guard let htmlURL = AppResourceLoader.resourceURL(name: "ui", ext: "html") else {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = L("找不到界面资源 ui.html", "找不到介面資源 ui.html", "Missing ui.html resource")
            alert.informativeText = L("请重新构建或恢复 ReSilky.app 资源完整性。", "請重新建置或還原 ReSilky.app 資源完整性。", "Please rebuild or restore ReSilky.app bundle resources.")
            alert.addButton(withTitle: L("退出", "結束", "Quit"))
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        windowReadyForRoutes = false
        windowGenerationCounter &+= 1
        let gen = windowGenerationCounter
        var preload = lastCachedPayloadDict ?? ["isStalePreInjected": true]
        preload["preferences"] = AppPreferencesStore.toDict(preferences)
        preload["ledger"] = ledgerDict
        if let initialTab, !initialTab.isEmpty {
            preload["initialTab"] = initialTab
        }
        let win = WebDashboardWindow(
            generation: gen,
            htmlURL: htmlURL,
            preloadedPayloadDict: preload,
            themeMode: preferences.themeMode,
            autosaveFrame: true
        )
        win.dashboardDelegate = self
        dashboardWindow = win
        // Present once JS completes first-frame render (with short fallback to stay snappy)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, let cur = self.dashboardWindow, cur.windowGeneration == gen, cur.underlyingWindow?.isVisible != true else { return }
            cur.showAndActivate()
        }
    }

    // MARK: - WebDashboardDelegate

    func dashboardDidBecomeReady(generation: UInt64) {
        if let win = dashboardWindow, win.windowGeneration == generation {
            if let cached = lastCachedPayloadDict {
                var warm = cached
                warm["isStalePreInjected"] = true
                if var warmSnap = warm["snapshot"] as? [String: Any] {
                    warmSnap["canExecute"] = false
                    warmSnap["snapshotID"] = NSNumber(value: UInt64(0))
                    warm["snapshot"] = warmSnap
                }
                warm["preferences"] = AppPreferencesStore.toDict(preferences)
                warm["ledger"] = ledgerDict
                if !preferences.hideRealHostnameByDefault {
                    warm["defaultHostName"] = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
                }
                win.sendToJS(functionName: "__onSnapshot", jsonObject: warm)
                // Cached first frame is display-only; routes & execution unlock only after a live snapshot arrives.
            }
            if activeExecutionTask != nil {
                win.sendToJS(functionName: "__onExecutionStarted", jsonObject: ["windowGeneration": generation, "mode": "batch"])
            }
            win.showAndActivate()
        }
        refreshAndPushSnapshot(forGeneration: generation, recordScanLog: false)
    }

    func dashboardDidRejectInvalidRequest(reason: String, generation: UInt64) {
        guard let win = dashboardWindow, win.windowGeneration == generation else { return }
        switch reason {
        case "too_many_targets":
            sendNotice(win, "warn", L("单次最多同时选择 64 项目标，请精简后再试。", "單次最多同時選擇 64 項目標，請精簡後再試。", "Up to 64 targets can be selected at once."), resetRunning: true)
        case "missing_snapshot_id":
            sendNotice(win, "warn", L("列表状态尚未同步完成或已过期，请刷新后重试。", "清單狀態尚未同步完成或已過期，請重新整理後重試。", "Snapshot is stale or not synced; please refresh and try again."), resetRunning: true)
        case "invalid_target_id":
            sendNotice(win, "warn", L("包含无效目标标识，已拒绝本次请求。", "包含無效目標識別，已拒絕本次請求。", "Invalid target identifier rejected."), resetRunning: true)
        case "invalid_action_override":
            sendNotice(win, "warn", L("批量动作参数异常，已拒绝本次请求，请刷新后核对。", "批次動作參數異常，已拒絕本次請求，請重新整理後核對。", "Invalid batch action override rejected; please review and retry."), resetRunning: true)
        case "invalid_selection_sync":
            pushSelectionSnapshotToUI(forGeneration: generation, notice: L("勾选同步数据异常，已恢复当前有效清单。", "勾選同步資料異常，已還原目前有效清單。", "Invalid selection sync payload; restored current valid list."))
        default:
            break
        }
    }

    func dashboardDidRequestRefresh(generation: UInt64) {
        refreshAndPushSnapshot(forGeneration: generation, recordScanLog: true)
    }

    func dashboardDidRequestExecute(
        ids: [String],
        mode: String,
        actionOverrides: [String: String],
        fromExternalPreselection: Bool,
        snapshotID: UInt64?,
        generation: UInt64
    ) {
        handleRequestExecute(
            ids: ids,
            mode: mode,
            actionOverrides: actionOverrides,
            fromExternalPreselection: fromExternalPreselection,
            generation: generation,
            allowHeadless: false,
            expectedSnapshotID: snapshotID
        )
    }

    func dashboardDidToggleHostname(reveal: Bool, generation: UInt64) {
        guard let win = dashboardWindow, win.windowGeneration == generation else { return }
        hostnameAutoHideTask?.cancel()
        hostnameAutoHideTask = nil

        if reveal {
            let realName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
            win.sendToJS(
                functionName: "__onHostnameReveal",
                jsonObject: ["revealed": true, "displayName": realName]
            )
            hostnameAutoHideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.pushSanitizedMachineName(forGeneration: generation)
            }
        } else {
            pushSanitizedMachineName(forGeneration: generation)
        }
    }

    func dashboardDidRequestRecovery(targetID: String, generation: UInt64) {
        guard let win = dashboardWindow, win.windowGeneration == generation else { return }
        performManualLaunch(targetID: targetID, isUndoReopen: false, generation: generation)
    }

    func dashboardDidRequestReopenApp(targetID: String, generation: UInt64) {
        guard let win = dashboardWindow, win.windowGeneration == generation else { return }
        performManualLaunch(targetID: targetID, isUndoReopen: true, generation: generation)
    }

    private func performManualLaunch(targetID: String, isUndoReopen: Bool, generation: UInt64?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let cached = isUndoReopen
                ? (self.reopenableURLsByTargetID[targetID] ?? self.fallbackInstalledURL(forTargetID: targetID))
                : (self.recoveryURLsByTargetID[targetID] ?? self.fallbackInstalledURL(forTargetID: targetID))
            let verdict = await self.executor.verifyManualLaunchTarget(targetID: targetID, candidateURL: cached)
            let activeWin: WebDashboardWindow?
            if let generation, let win = self.dashboardWindow, win.windowGeneration == generation {
                activeWin = win
            } else {
                activeWin = nil
            }
            switch verdict {
            case .success(let verifiedURL):
                self.launchApplicationURL(verifiedURL, for: activeWin, generation: generation, isUndoReopen: isUndoReopen, targetID: targetID)
            case .failure(let reason):
                let msg = self.manualLaunchDeniedMessage(reason)
                if let activeWin {
                    self.sendNotice(activeWin, "warn", msg)
                } else {
                    self.lastHeadlessFeedback = MenuBarFeedbackBanner(
                        tone: "warn",
                        title: self.L("无法恢复应用", "無法還原應用", "Cannot Relaunch App"),
                        detail: msg,
                        items: self.lastHeadlessFeedback?.items ?? []
                    )
                    self.flashStatusItem(symbol: "!")
                    self.showHeadlessFeedbackPopover()
                }
            }
        }
    }

    private func fallbackInstalledURL(forTargetID targetID: String) -> URL? {
        guard let rule = ruleLoadResult.catalog.targets.first(where: { $0.id == targetID }),
              !rule.identity.isApplePlatform else {
            return nil
        }
        var found: [URL] = []
        var seen = Set<String>()
        for bid in rule.identity.allBundleIDs {
            for url in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bid) {
                let std = url.standardizedFileURL
                if seen.insert(std.path).inserted {
                    found.append(std)
                }
            }
        }
        return found.count == 1 ? found[0] : nil
    }

    private func manualLaunchDeniedMessage(_ reason: SkipReason) -> String {
        switch reason {
        case .sessionInvalidated:
            return L("当前会话已锁屏或切换，已暂停打开应用。", "目前工作階段已鎖屏或切換，已暫停開啟應用。", "Session locked or switched; launch cancelled.")
        case .bundleConflictOrUpgrading:
            return L("原应用副本缺失、正在升级或签名核验未通过，请从访达确认后手动打开。", "原應用副本缺失、正在升級或簽章核驗未通過，請從 Finder 確認後手動開啟。", "App bundle changed or signature check failed; please open it manually.")
        default:
            return L("未找到该应用的可信原安装副本路径，请从访达或启动台手动打开。", "未找到該 App 的可信原安裝路徑，請從 Finder 或啟動台手動開啟。", "Trusted original app path not found; please open it manually.")
        }
    }

    private func localizedTargetDisplayName(forTargetID id: String, snapshot: SystemSnapshot?) -> String {
        if let t = snapshot?.targets.first(where: { $0.id == id }) {
            switch currentLang {
            case "zh-Hant": return t.i18nZhHant.name.isEmpty ? t.i18nZh.name : t.i18nZhHant.name
            case "en": return t.i18nEn.name.isEmpty ? t.i18nZh.name : t.i18nEn.name
            default: return t.i18nZh.name
            }
        }
        if let rule = ruleLoadResult.catalog.targets.first(where: { $0.id == id }) {
            switch currentLang {
            case "zh-Hant": return rule.zhHantI18n.name
            case "en": return rule.enI18n.name
            default: return rule.zhI18n.name
            }
        }
        if let url = recoveryURLsByTargetID[id] ?? reopenableURLsByTargetID[id] {
            return url.deletingPathExtension().lastPathComponent
        }
        return id
    }

    private func remainingFeedbackAfterHandling(
        targetID: String,
        kind: MenuBarRecoveryItem.Kind,
        okDetail: String
    ) -> MenuBarFeedbackBanner {
        let prev = lastHeadlessFeedback
        let remaining = (prev?.items ?? []).filter { !($0.targetID == targetID && $0.kind == kind) }
        if remaining.isEmpty {
            return MenuBarFeedbackBanner(
                tone: "ok",
                title: L("恢复成功", "還原成功", "Relaunched"),
                detail: okDetail,
                items: []
            )
        }
        let hasRecover = remaining.contains { $0.kind == .recover }
        return MenuBarFeedbackBanner(
            tone: hasRecover ? "err" : "ok",
            title: prev?.title ?? L("还有可恢复项", "還有可還原項", "More Items to Recover"),
            detail: okDetail + L("（剩余 \(remaining.count) 项）", "（剩餘 \(remaining.count) 項）", " (\(remaining.count) left)"),
            items: remaining
        )
    }

    private func launchApplicationURL(
        _ url: URL,
        for win: WebDashboardWindow?,
        generation: UInt64?,
        isUndoReopen: Bool,
        targetID: String
    ) {
        let liveSession = sessionChecker.currentSessionState()
        guard liveSession.callerUID > 0, !liveSession.isScreenLocked else {
            let msg = manualLaunchDeniedMessage(.sessionInvalidated)
            if let win {
                sendNotice(win, "warn", msg)
            } else {
                var items = lastHeadlessFeedback?.items ?? []
                if !items.contains(where: { $0.targetID == targetID && $0.kind == (isUndoReopen ? .reopen : .recover) }) {
                    items.insert(MenuBarRecoveryItem(
                        targetID: targetID,
                        displayName: url.deletingPathExtension().lastPathComponent,
                        kind: isUndoReopen ? .reopen : .recover
                    ), at: 0)
                }
                lastHeadlessFeedback = MenuBarFeedbackBanner(
                    tone: "warn",
                    title: L("会话已锁定", "工作階段已鎖定", "Session Locked"),
                    detail: msg,
                    items: items
                )
                flashStatusItem(symbol: "!")
                showHeadlessFeedbackPopover()
            }
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.allowsRunningApplicationSubstitution = false
        NSWorkspace.shared.openApplication(at: url, configuration: config) { [weak self] app, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let currentWin: WebDashboardWindow?
                if let generation, let live = self.dashboardWindow, live.windowGeneration == generation {
                    currentWin = live
                } else {
                    currentWin = nil
                }
                if app != nil && error == nil {
                    if isUndoReopen {
                        let appName = url.deletingPathExtension().lastPathComponent
                        OperationLedgerStore.appendEntry(
                            to: &self.ledgerDict,
                            cat: "single",
                            title: self.L("撤销退出并重开：", "還原結束並重開：", "Reopened: ") + appName,
                            sub: self.L("已从快捷结果栏重新打开原应用", "已從快捷結果列重新開啟原應用", "Reopened original app from result banner"),
                            freedMB: 0
                        )
                        self.reopenableURLsByTargetID.removeValue(forKey: targetID)
                        currentWin?.sendToJS(functionName: "__onLedger", jsonObject: self.ledgerDict)
                    } else {
                        self.recoveryURLsByTargetID.removeValue(forKey: targetID)
                    }
                    let okMsg = self.L("已重新打开：", "已重新開啟：", "Reopened: ") + url.lastPathComponent
                    if let currentWin {
                        if isUndoReopen, let gen = generation {
                            self.refreshAndPushSnapshot(forGeneration: gen, recordScanLog: false)
                        }
                        self.sendNotice(currentWin, "ok", okMsg)
                    } else {
                        self.lastHeadlessFeedback = self.remainingFeedbackAfterHandling(
                            targetID: targetID,
                            kind: isUndoReopen ? .reopen : .recover,
                            okDetail: okMsg
                        )
                        self.flashStatusItem(symbol: "✓")
                        self.refreshBackgroundSnapshot()
                        self.showHeadlessFeedbackPopover()
                    }
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                    let warnMsg = self.L("后台拉起失败，已在访达中为您定位：", "背景重開失敗，已在 Finder 中為您定位：", "Relaunch failed; revealed in Finder: ") + url.lastPathComponent
                    if let currentWin {
                        self.sendNotice(currentWin, "warn", warnMsg)
                    } else {
                        var items = self.lastHeadlessFeedback?.items ?? []
                        if !items.contains(where: { $0.targetID == targetID && $0.kind == .recover }) {
                            items.removeAll { $0.targetID == targetID }
                            items.insert(MenuBarRecoveryItem(
                                targetID: targetID,
                                displayName: url.deletingPathExtension().lastPathComponent,
                                kind: .recover
                            ), at: 0)
                        }
                        self.lastHeadlessFeedback = MenuBarFeedbackBanner(
                            tone: "err",
                            title: self.L("后台重开失败", "背景重開失敗", "Relaunch Failed"),
                            detail: warnMsg,
                            items: items
                        )
                        self.flashStatusItem(symbol: "!")
                        self.showHeadlessFeedbackPopover()
                    }
                }
            }
        }
    }

    func dashboardDidRequestCopySanitizedReport(generation: UInt64) {
        guard let win = dashboardWindow, win.windowGeneration == generation else { return }
        let reportText = buildSanitizedReportText()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(reportText, forType: .string)
        sendNotice(win, "ok", L("已复制脱敏体检报告到剪贴板（不含主机名与命令行参数）。", "已複製脫敏體檢報告到剪貼簿（不含主機名稱與指令列參數）。", "Copied sanitized health report to clipboard."))
    }

    func dashboardDidRequestCopySharePosterText(generation: UInt64) {
        guard let win = dashboardWindow, win.windowGeneration == generation else { return }
        let rawMachine = lastSnapshot?.availability.metrics?.hardwareModelName ?? "Mac"
        let machine = UIPayloadMapper.sanitizeCleanMachineName(rawMachine)
        let sec = lastSnapshot?.availability.metrics?.uptimeSeconds ?? 0
        let days = sec / 86400
        let hours = (sec % 86400) / 3600
        let uptimeText = days > 0
            ? L("\(days) 天 \(hours) 小时", "\(days) 天 \(hours) 小時", "\(days)d \(hours)h")
            : L("\(hours) 小时", "\(hours) 小時", "\(hours)h")
        let refreshCount = (ledgerDict["refreshCount"] as? Int) ?? 0
        let lastHas = (ledgerDict["lastMeasuredHasResult"] as? Bool) ?? false
        let lastComp = (ledgerDict["lastMeasuredComparable"] as? Bool) ?? false
        let lastDelta = (ledgerDict["lastMeasuredDeltaMiB"] as? Double) ?? (ledgerDict["lastMeasuredDeltaMiB"] as? NSNumber)?.doubleValue
        let measuredTextZh: String
        let measuredTextHant: String
        let measuredTextEn: String
        if lastHas && lastComp, let delta = lastDelta, delta.isFinite {
            let sign = delta > 0.05 ? "+" : (delta < -0.05 ? "-" : "")
            let absVal = abs(delta)
            let formatted = absVal >= 1024.0
                ? String(format: "%.2f GB", absVal / 1024.0)
                : "\(Int(absVal.rounded())) MB"
            let valStr = abs(delta) < 0.05 ? "0 MB" : "\(sign)\(formatted)"
            measuredTextZh = "上次实测变化 \(valStr)"
            measuredTextHant = "上次實測變化 \(valStr)"
            measuredTextEn = "last measured RSS \(valStr)"
        } else if lastHas {
            measuredTextZh = "上次实测无可比较变化"
            measuredTextHant = "上次實測無可比較變化"
            measuredTextEn = "last run had no comparable RSS"
        } else {
            measuredTextZh = "暂未执行实测刷新"
            measuredTextHant = "暫未執行實測整理"
            measuredTextEn = "no measured run yet"
        }
        let text: String
        switch currentLang {
        case "zh-Hant":
            text = "ReSilky 運行摘要（\(machine)）：已連續運行 \(uptimeText) 未重啟，累計執行輕整理 \(refreshCount) 次，\(measuredTextHant)（7 項系統禁區零觸碰）。"
        case "en":
            text = "ReSilky Summary (\(machine)): up \(uptimeText) without reboot, \(refreshCount) refreshes, \(measuredTextEn) (7 protected cores untouched)."
        default:
            text = "ReSilky 运行摘要（\(machine)）：已连续运行 \(uptimeText) 未重启，累计执行轻刷 \(refreshCount) 次，\(measuredTextZh)（7 项系统禁区零触碰）。"
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        sendNotice(win, "ok", L("已复制运行状态摘要（已自动脱敏）。", "已複製運行狀態摘要（已自動脫敏）。", "Copied sanitized status summary."))
    }

    func dashboardDidRequestCopyPresetURL(preset: String, generation: UInt64) {
        guard let win = dashboardWindow, win.windowGeneration == generation else { return }
        let urlString: String
        switch preset {
        case "safe":
            urlString = "resilky://refresh?preset=safe"
        case "finder":
            urlString = "resilky://repair?target=finder"
        default:
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(urlString, forType: .string)
        sendNotice(win, "ok", L("已复制快捷唤起链接：", "已複製快速喚起連結：", "Copied URL shortcut: ") + urlString)
    }

    func dashboardDidRecordConfigLog(title: String, sub: String, generation: UInt64) {
        OperationLedgerStore.appendEntry(to: &ledgerDict, cat: "config", title: title, sub: sub)
        if let win = dashboardWindow, win.windowGeneration == generation {
            win.sendToJS(functionName: "__onLedger", jsonObject: ledgerDict)
        }
    }

    func dashboardDidRequestCheckForUpdates(generation: UInt64) {
        let currentVer = (Bundle.main.object(forInfoDictionaryKey: "ReSilkyDisplayVersion") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? "1.0.0"
        let endpoint = URL(string: "https://api.github.com/repos/isfhy/ReSilky/releases/latest")!
        var req = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6.0)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("ReSilky/\(currentVer)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var result: [String: Any] = [
                    "currentVersion": currentVer,
                    "ok": false,
                    "hasUpdate": false,
                    "latestVersion": currentVer,
                    "releaseURL": "https://github.com/isfhy/ReSilky/releases",
                    "notes": "",
                    "error": ""
                ]

                if let error {
                    result["error"] = error.localizedDescription
                } else if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                          let data,
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let tag = obj["tag_name"] as? String {
                    let cleanTag = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                    let hasNew = Self.isVersion(cleanTag, newerThan: currentVer)
                    let htmlURL = (obj["html_url"] as? String).flatMap {
                        $0.hasPrefix("https://github.com/isfhy/ReSilky/releases") ? $0 : nil
                    } ?? "https://github.com/isfhy/ReSilky/releases"
                    let body = String(((obj["body"] as? String) ?? "").prefix(240))
                    result["ok"] = true
                    result["hasUpdate"] = hasNew
                    result["latestVersion"] = cleanTag
                    result["releaseURL"] = htmlURL
                    result["notes"] = body
                } else if let http = response as? HTTPURLResponse {
                    result["error"] = "HTTP \(http.statusCode)"
                    if http.statusCode == 404 {
                        result["notPublishedYet"] = true
                    }
                } else {
                    result["error"] = self.L("无法解析发布信息", "無法解析發佈資訊", "Invalid response")
                }

                let logSub: String
                if (result["ok"] as? Bool) == true {
                    let latest = (result["latestVersion"] as? String) ?? currentVer
                    if (result["hasUpdate"] as? Bool) == true {
                        logSub = self.L("发现新版本 ", "發現新版本 ", "New version ") + "v\(latest)"
                    } else {
                        logSub = "v\(currentVer) " + self.L("已是最新稳定版", "已是最新穩定版", "is up to date")
                    }
                } else if (result["notPublishedYet"] as? Bool) == true {
                    logSub = self.L("公开仓库尚未发布正式稳定版（可前往 Releases 查看预发布版本）", "公開倉庫尚未發佈正式穩定版（可前往 Releases 查看預發佈版本）", "No stable GitHub Release published yet (check Releases for pre-releases)")
                } else {
                    logSub = self.L("离线或网络受限：", "離線或網路受限：", "Offline: ") + ((result["error"] as? String) ?? "")
                }
                OperationLedgerStore.appendEntry(
                    to: &self.ledgerDict,
                    cat: "config",
                    title: self.L("手动检查更新", "手動檢查更新", "Check for Updates"),
                    sub: logSub
                )

                if let win = self.dashboardWindow, win.windowGeneration == generation {
                    win.sendToJS(functionName: "__onLedger", jsonObject: self.ledgerDict)
                    win.sendToJS(functionName: "__onUpdateCheckResult", jsonObject: result)
                }
            }
        }.resume()
    }

    private static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        AppVersionComparator.isNewer(candidate, than: current)
    }

    func dashboardDidRequestOpenReleasePage(urlString: String, generation: UInt64) {
        let target = urlString.isEmpty ? "https://github.com/isfhy/ReSilky/releases" : urlString
        guard target.hasPrefix("https://github.com/isfhy/ReSilky/releases"),
              let url = URL(string: target) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func dashboardDidUpdatePreferences(_ updates: [String: Any], generation: UInt64) {
        let now = Date()
        let reqSelectionRev = (updates["__selectionRev"] as? NSNumber)?.uint64Value
        let expectedNativeEpoch = (updates["__expectedNativeEpoch"] as? NSNumber)?.uint64Value
        let atomicSelectionIDs = updates["__sessionSelectionIDs"] as? [String]
        let atomicSelectionIsExternal = (updates["__sessionSelectionIsExternal"] as? Bool) ?? false
        let hasAtomicSelection = (atomicSelectionIDs != nil)
        let touchesSelection = hasAtomicSelection
            || (updates["hasSavedSelection"] != nil)
            || (updates["savedSelectedTargetIDs"] != nil)
            || (updates["explicitIncludedTargetIDs"] != nil)
            || (updates["explicitExcludedTargetIDs"] != nil)

        if hasAtomicSelection || reqSelectionRev != nil || expectedNativeEpoch != nil {
            guard let win = dashboardWindow, win.windowGeneration == generation else { return }
        }
        let isStaleClientRev: Bool
        if let rev = reqSelectionRev {
            if rev < lastHandledClientSelectionRev {
                isStaleClientRev = true
            } else {
                isStaleClientRev = false
                lastHandledClientSelectionRev = rev
            }
        } else {
            isStaleClientRev = false
        }
        let isStaleNativeEpoch = (expectedNativeEpoch != nil && expectedNativeEpoch! < selectionState.nativeSelectionEpoch)
        let resetSelection = (updates["resetSelection"] as? Bool) == true

        let didExpireNow = selectionState.expireExternalIfNeeded(forGeneration: generation, at: now)
        if didExpireNow && !resetSelection && touchesSelection {
            pushSelectionSnapshotToUI(forGeneration: generation, notice: L("临时预选已过期，已清空勾选；可点击「恢复普通选择」或重新勾选。", "臨時預選已過期，已清空勾選；可點擊「恢復一般選擇」或重新勾選。", "Temporary preselection expired and was cleared. Restore normal selection or pick items again."))
            return
        }

        let oldLang = currentLang
        let oldDock = preferences.includeDockInDefaultSafe
        var next = preferences
        let prefOrigin = updates["preferenceOrigin"] as? String
        if let v = updates["themeMode"] as? String { next.themeMode = v }
        if let v = updates["languageMode"] as? String { next.languageMode = v }
        if let v = updates["hideRealHostnameByDefault"] as? Bool { next.hideRealHostnameByDefault = v }
        if let v = updates["rememberSelection"] as? Bool { next.rememberSelection = v }
        if let v = updates["skipConfirm"] as? Bool { next.skipConfirm = v }
        if let v = updates["dynamicThresholdMB"] as? Int {
            next.dynamicThresholdMB = v
        } else if let v = updates["dynamicThresholdMB"] as? Double {
            next.dynamicThresholdMB = Int(v.rounded())
        }
        if let v = updates["ignoredBundleIDs"] as? [String] { next.ignoredBundleIDs = v }
        let skipSelectionMutation = !resetSelection && (isStaleClientRev || isStaleNativeEpoch)
        if resetSelection {
            pendingConfirmationSeq = nil
            selectionState.resetAll()
            next.hasSavedSelection = false
            next.savedSelectedTargetIDs = []
            next.explicitIncludedTargetIDs = []
            next.explicitExcludedTargetIDs = []
        }
        if let v = updates["includeDockInDefaultSafe"] as? Bool, !skipSelectionMutation || prefOrigin == "settings" {
            if resetSelection || selectionState.shouldAcceptDockPreferenceWrite(
                generation: generation,
                rememberSelection: next.rememberSelection,
                preferenceOrigin: prefOrigin,
                at: now
            ) {
                next.includeDockInDefaultSafe = v
            }
        }
        if let v = updates["tier1CustomKeys"] as? [String] { next.tier1CustomKeys = v }
        if let v = updates["tier1ExcludedBuiltinIDs"] as? [String] { next.tier1ExcludedBuiltinIDs = v }
        if let v = updates["tier1BatchActions"] as? [String: String] { next.tier1BatchActions = v }
        if let v = updates["lockedTargetKeys"] as? [String] { next.lockedTargetKeys = v }
        if let v = updates["autoLockedOnceKeys"] as? [String] { next.autoLockedOnceKeys = v }
        // disabledRuleIDs is intentionally never writable from WebView preferences updates.
        if let v = updates["menuBarResidencyEnabled"] as? Bool { next.menuBarResidencyEnabled = v }
        if let v = updates["hideDockIcon"] as? Bool { next.hideDockIcon = v }

        var loginMessage: String?
        if let wantLogin = updates["launchAtLoginEnabled"] as? Bool {
            do {
                if wantLogin {
                    try SMAppService.mainApp.register()
                    if SMAppService.mainApp.status == .requiresApproval {
                        loginMessage = L("已请求开机自启，请在「系统设置 → 登录项」中允许 ReSilky。", "已請求開機自動啟動，請在「系統設定 → 登入項目」中允許 ReSilky。", "Approval needed in System Settings → Login Items.")
                    }
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                loginMessage = L("无法更新开机自启（请将 ReSilky 放入应用程序目录后重试）。", "無法更新開機自動啟動（請將 ReSilky 放入應用程式資料夾後重試）。", "Could not update Login Item (move ReSilky to Applications and retry).")
            }
        }

        next = AppPreferencesStore.sanitized(next)

        // Atomically apply dock & session selection changes before computing the authoritative snapshot & saved list.
        selectionState.handleDockPreferenceChange(
            oldIncludeDock: oldDock,
            newIncludeDock: next.includeDockInDefaultSafe,
            generation: generation,
            at: now
        )
        if !resetSelection && !skipSelectionMutation, let selIDs = atomicSelectionIDs {
            selectionState.syncFromClient(
                ids: selIDs,
                isExternal: atomicSelectionIsExternal,
                targets: lastSnapshot?.targets,
                preferences: next.toSelectionPreferences(),
                generation: generation,
                at: now
            )
        }
        let selSnapshot: SessionSelectionSnapshot?
        if let snap = lastSnapshot {
            selSnapshot = selectionState.effectiveSelection(
                targets: snap.targets,
                preferences: next.toSelectionPreferences(),
                generation: generation,
                at: now
            )
        } else {
            selSnapshot = nil
        }

        if !resetSelection && !skipSelectionMutation {
            let extActiveNow = selectionState.activeExternal(forGeneration: generation, at: now) != nil
            let extExpiredNow = selectionState.isExternalExpired(forGeneration: generation)
            let allowPersistSelection = next.rememberSelection && !extActiveNow && !extExpiredNow
            if allowPersistSelection {
                if let v = updates["hasSavedSelection"] as? Bool { next.hasSavedSelection = v }
                if let v = updates["explicitIncludedTargetIDs"] as? [String] { next.explicitIncludedTargetIDs = v }
                if let v = updates["explicitExcludedTargetIDs"] as? [String] { next.explicitExcludedTargetIDs = v }
                if (updates["hasSavedSelection"] as? Bool) == true || updates["savedSelectedTargetIDs"] != nil {
                    if let selSnapshot {
                        next.savedSelectedTargetIDs = selSnapshot.resolved.selectedTargetIDs
                    } else if let v = updates["savedSelectedTargetIDs"] as? [String] {
                        next.savedSelectedTargetIDs = v
                    }
                }
                next = AppPreferencesStore.sanitized(next)
            }
        }

        preferences = next
        AppPreferencesStore.save(next)
        AppPreferencesStore.applyGlobalAppearance(themeMode: next.themeMode)
        applyResidencyAndActivationPolicy(restoreWindowFocus: true)
        dashboardWindow?.applyThemeMode(next.themeMode)
        rebuildShownPopoverIfNeeded()

        if currentLang != oldLang {
            setupMenus()
        }

        if next.hideRealHostnameByDefault {
            hostnameAutoHideTask?.cancel()
            hostnameAutoHideTask = nil
            pushSanitizedMachineName(forGeneration: generation)
        } else {
            hostnameAutoHideTask?.cancel()
            hostnameAutoHideTask = nil
            let realName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
            dashboardWindow?.sendToJS(
                functionName: "__onHostnameReveal",
                jsonObject: ["revealed": true, "displayName": realName, "isDefaultVisible": true]
            )
        }

        let prefsDict = AppPreferencesStore.toDict(next)
        if let snap = lastSnapshot, let selSnapshot {
            var payload = UIPayloadMapper.mapSnapshotDict(
                snap,
                ruleLoadResult: ruleLoadResult,
                preferencesDict: prefsDict,
                ledgerDict: ledgerDict,
                isStalePreInjected: false,
                selectionState: selSnapshot,
                nativeSelectionEpoch: selectionState.nativeSelectionEpoch,
                appliedClientSelectionRev: lastHandledClientSelectionRev
            )
            if !next.hideRealHostnameByDefault {
                payload["defaultHostName"] = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
            }
            lastCachedPayloadDict = payload
        }

        if let win = dashboardWindow, win.windowGeneration == generation {
            win.sendToJS(functionName: "__onPreferences", jsonObject: prefsDictForJS(prefsDict))
            if let cached = lastCachedPayloadDict, lastSnapshot != nil {
                win.sendToJS(functionName: "__onSnapshot", jsonObject: cached)
            }
            if let loginMessage {
                sendNotice(win, "warn", loginMessage)
            }
        }
    }

    func dashboardDidRequestOpenLoginItemsSettings(generation: UInt64) {
        SMAppService.openSystemSettingsLoginItems()
    }

    func dashboardDidSyncSessionSelection(ids: [String], isExternal: Bool, generation: UInt64) {
        dashboardDidSyncSessionSelection(
            ids: ids,
            isExternal: isExternal,
            selectionRev: nil,
            expectedNativeEpoch: nil,
            generation: generation
        )
    }

    func dashboardDidSyncSessionSelection(
        ids: [String],
        isExternal: Bool,
        selectionRev: UInt64?,
        expectedNativeEpoch: UInt64?,
        generation: UInt64
    ) {
        guard let win = dashboardWindow, win.windowGeneration == generation else { return }
        if let rev = selectionRev {
            if rev < lastHandledClientSelectionRev {
                pushSelectionSnapshotToUI(forGeneration: generation)
                return
            }
            lastHandledClientSelectionRev = rev
        }
        if let epoch = expectedNativeEpoch, epoch < selectionState.nativeSelectionEpoch {
            pushSelectionSnapshotToUI(forGeneration: generation)
            return
        }
        let now = Date()
        let didExpire = selectionState.expireExternalIfNeeded(forGeneration: generation, at: now)
        if didExpire {
            pushSelectionSnapshotToUI(forGeneration: generation, notice: L("临时预选已过期，已清空勾选；可点击「恢复普通选择」或重新勾选。", "臨時預選已過期，已清空勾選；可點擊「恢復一般選擇」或重新勾選。", "Temporary preselection expired and was cleared. Restore normal selection or pick items again."))
            return
        }
        selectionState.syncFromClient(
            ids: ids,
            isExternal: isExternal,
            targets: lastSnapshot?.targets,
            preferences: preferences.toSelectionPreferences(),
            generation: generation,
            at: now
        )
        pushSelectionSnapshotToUI(forGeneration: generation)
        _ = win
    }

    func dashboardDidClearExternalPreselection(generation: UInt64) {
        pendingConfirmationSeq = nil
        selectionState.clearExternalToNormalSelection()
        pushSelectionSnapshotToUI(forGeneration: generation)
    }

    func dashboardDidClose(generation: UInt64) {
        hostnameAutoHideTask?.cancel()
        hostnameAutoHideTask = nil
        selectionState.handleWindowClosed(generation: generation)
        if let req = pendingRefreshRoute, req.windowGeneration <= generation {
            pendingRefreshRoute = nil
        }
        if dashboardWindow?.windowGeneration == generation {
            windowReadyForRoutes = false
            pendingURLRoute = nil
            pendingInvalidRouteMessage = nil
            pendingConfirmationSeq = nil
            lastHandledClientSelectionRev = 0
            isPreparingConfirmation = false
            dashboardWindow = nil
            AppIconResolver.shared.clearCache()
        }
        windowGenerationCounter = max(windowGenerationCounter, generation &+ 1)
        Task {
            await executor.invalidateWindowGeneration(generation)
        }
    }

    // MARK: - Snapshot & Execution

    private func pushSanitizedMachineName(forGeneration generation: UInt64) {
        guard let win = dashboardWindow, win.windowGeneration == generation else { return }
        let rawMachine = lastSnapshot?.availability.metrics?.hardwareModelName ?? "Mac"
        let generic = UIPayloadMapper.sanitizeCleanMachineName(rawMachine)
        win.sendToJS(
            functionName: "__onHostnameReveal",
            jsonObject: ["revealed": false, "displayName": generic]
        )
    }

    private func refreshAndPushSnapshot(forGeneration generation: UInt64, recordScanLog: Bool) {
        guard activeExecutionTask == nil else { return }
        latestSnapshotSeq &+= 1
        let snapSeq = latestSnapshotSeq
        Task { @MainActor [weak self] in
            guard let self else { return }
            let snapshot = await self.executor.captureSnapshot(windowGeneration: generation)
            guard snapSeq == self.latestSnapshotSeq else { return }
            let prefsDict = AppPreferencesStore.toDict(self.preferences)
            if recordScanLog && snapshot.availability.isAvailable {
                let freePct = snapshot.availability.metrics?.memoryFreePercent ?? 0
                let safeCount = snapshot.targets.filter { $0.tier == .safe && $0.running }.count
                let appCount = snapshot.targets.filter { $0.tier == .optional && $0.running }.count
                let scanSub: String
                switch self.currentLang {
                case "zh-Hant": scanSub = "可用記憶體 \(freePct)% · \(safeCount) 項基礎服務 / \(appCount) 項第三方軟體"
                case "en": scanSub = "Free RAM \(freePct)% · \(safeCount) services / \(appCount) apps"
                default: scanSub = "可用内存 \(freePct)% · \(safeCount) 项基础服务 / \(appCount) 项第三方软件"
                }
                OperationLedgerStore.appendEntry(
                    to: &self.ledgerDict,
                    cat: "scan",
                    title: self.L("完成系统体检", "完成系統體檢", "System Scan Complete"),
                    sub: scanSub
                )
            }
            let payloadDict = self.buildPayloadDict(for: snapshot, prefsDict: prefsDict, isStalePreInjected: false)
            self.lastSnapshot = snapshot
            self.lastCachedPayloadDict = payloadDict
            self.updateStatusItemTitle()
            guard let currentWin = self.dashboardWindow, currentWin.windowGeneration == generation else { return }
            currentWin.sendToJS(functionName: "__onSnapshot", jsonObject: payloadDict)
            self.windowReadyForRoutes = snapshot.canExecute
            self.consumePendingRoutesIfNeeded(snapshot: snapshot, to: currentWin)
        }
    }

    private func handleRequestExecute(
        ids: [String],
        mode: String,
        actionOverrides: [String: String],
        fromExternalPreselection: Bool,
        generation: UInt64,
        allowHeadless: Bool,
        expectedSnapshotID: UInt64? = nil,
        expectedSnapshotAnchor: Date? = nil
    ) {
        let now = Date()
        let win = dashboardWindow
        if !allowHeadless {
            guard let win, win.underlyingWindow != nil, win.windowGeneration == generation else { return }
        }
        guard activeExecutionTask == nil && !isPreparingConfirmation else {
            sendNotice(win, "info", L("已有操作正在准备或执行中，请稍候。", "已有操作正在準備或執行中，請稍候。", "An operation is already in progress."))
            return
        }

        // Strict displayed-snapshot binding: never backfill lastSnapshot for missing or stale requests.
        guard let reqSnapID = expectedSnapshotID,
              reqSnapID > 0,
              let liveSnap = lastSnapshot,
              liveSnap.canExecute,
              liveSnap.snapshotID == reqSnapID,
              (expectedSnapshotAnchor == nil || expectedSnapshotAnchor == liveSnap.capturedAt) else {
            let msg = L("列表已更新，请确认最新列表后再点击操作。", "清單已更新，請確認最新清單後再點擊操作。", "List updated; please review the latest state before acting.")
            if allowHeadless && win == nil {
                lastHeadlessFeedback = MenuBarFeedbackBanner(
                    tone: "warn",
                    title: L("列表已更新", "清單已更新", "List Updated"),
                    detail: msg,
                    items: lastHeadlessFeedback?.items ?? []
                )
                flashStatusItem(symbol: "!")
                showHeadlessFeedbackPopover()
                refreshBackgroundSnapshot()
            } else {
                sendNotice(win, "warn", msg, resetRunning: true)
            }
            return
        }
        let capturedAnchor = liveSnap.capturedAt

        let selPrefs = preferences.toSelectionPreferences()
        let disabledSet = selPrefs.disabledRuleIDs
        let cachedTargets = liveSnap.targets
        let ruleByID = Dictionary(uniqueKeysWithValues: ruleLoadResult.catalog.targets.map { ($0.id, $0) })
        let targetByID = Dictionary(uniqueKeysWithValues: cachedTargets.map { ($0.id, $0) })

        func isTargetDisabled(_ id: String) -> Bool {
            if disabledSet.contains(id) { return true }
            if let t = targetByID[id] {
                return TargetSelectionResolver.isDisabled(t, preferences: selPrefs)
            }
            if let r = ruleByID[id] {
                return r.identity.allBundleIDs.contains { disabledSet.contains($0) }
            }
            return false
        }

        let filteredIDs: [String]
        let confirmedRepairIDs: Set<String>
        var effectiveOverrides: [String: TargetActionOverride] = [:]
        var requiresExternalConfirm = false

        if mode == "repair" {
            guard ids.count == 1,
                  let singleID = ids.first,
                  let rule = ruleByID[singleID],
                  rule.tier == .repair,
                  !isTargetDisabled(singleID) else {
                sendNotice(win, "warn", L("该急救目标不可用或已停用。", "該急救目標不可用或已停用。", "Rescue target is unavailable or disabled."), resetRunning: true)
                return
            }
            filteredIDs = [singleID]
            confirmedRepairIDs = [singleID]
        } else if mode == "singleRefresh" {
            guard ids.count == 1,
                  let singleID = ids.first,
                  let rule = ruleByID[singleID],
                  rule.tier == .safe,
                  !isTargetDisabled(singleID) else {
                sendNotice(win, "warn", L("该服务不支持单项轻刷或已停用。", "該服務不支援單項輕整理或已停用。", "Target is disabled or does not support single refresh."), resetRunning: true)
                return
            }
            filteredIDs = [singleID]
            confirmedRepairIDs = []
        } else if mode == "singleQuit" || mode == "singleRestart" {
            guard ids.count == 1,
                  let singleID = ids.first,
                  singleID.hasPrefix("dyn_") || (ruleByID[singleID]?.tier == .optional),
                  !isTargetDisabled(singleID) else {
                sendNotice(win, "warn", L("该目标不支持单点应用退出/重启或已停用。", "該目標不支援單點應用結束/重啟或已停用。", "Target is disabled or does not support quit/restart."), resetRunning: true)
                return
            }
            filteredIDs = [singleID]
            confirmedRepairIDs = []
            effectiveOverrides[singleID] = (mode == "singleQuit") ? .quitOnly : .restart
        } else {
            let decision = selectionState.validateBatchSubmission(
                ids: ids,
                fromExternalFlag: fromExternalPreselection,
                targets: cachedTargets,
                preferences: selPrefs,
                generation: generation,
                at: now
            )
            switch decision {
            case .rejectedExpiredExternal:
                let msg = L("临时预选已过期，已清空勾选；请恢复普通选择或重新勾选。", "臨時預選已過期，已清空勾選；請恢復一般選擇或重新勾選。", "Temporary preselection expired and was cleared. Restore normal selection or pick items again.")
                pushSelectionSnapshotToUI(forGeneration: generation, notice: msg)
                if allowHeadless && win == nil {
                    lastHeadlessFeedback = MenuBarFeedbackBanner(
                        tone: "warn",
                        title: L("预选已过期", "預選已過期", "Preselection Expired"),
                        detail: msg,
                        items: lastHeadlessFeedback?.items ?? []
                    )
                    flashStatusItem(symbol: "!")
                    showHeadlessFeedbackPopover()
                }
                return
            case .rejectedSelectionMismatch:
                let msg = L("勾选状态已变化或包含不可用项，请重新核对后再操作。", "勾選狀態已變化或包含不可用項，請重新核對後再操作。", "Selection changed or contains ineligible items; please review and retry.")
                pushSelectionSnapshotToUI(forGeneration: generation, notice: msg)
                if allowHeadless && win == nil {
                    lastHeadlessFeedback = MenuBarFeedbackBanner(
                        tone: "warn",
                        title: L("请重新核对勾选", "請重新核對勾選", "Review Selection"),
                        detail: msg,
                        items: lastHeadlessFeedback?.items ?? []
                    )
                    flashStatusItem(symbol: "!")
                    showHeadlessFeedbackPopover()
                }
                return
            case .rejectedEmptySelection:
                sendNotice(win, "warn", L("请至少勾选一项可轻刷目标。", "請至少勾選一項可輕整理目標。", "Please select at least one eligible target to refresh."), resetRunning: true)
                return
            case .allowed(let validIDs, let mustConfirm, let authoritativeOverrides):
                guard TargetSelectionResolver.validateBatchActionOverrides(
                    clientOverrides: actionOverrides,
                    authoritativeOverrides: authoritativeOverrides,
                    validIDs: validIDs
                ) else {
                    let msg = L("批量动作配置已变化或不一致，请重新核对后再操作。", "批次動作設定已變化或不一致，請重新核對後再操作。", "Batch action settings changed or mismatched; please review and retry.")
                    pushSelectionSnapshotToUI(forGeneration: generation, notice: msg)
                    if allowHeadless && win == nil {
                        lastHeadlessFeedback = MenuBarFeedbackBanner(
                            tone: "warn",
                            title: L("请重新核对动作", "請重新核對動作", "Review Actions"),
                            detail: msg,
                            items: lastHeadlessFeedback?.items ?? []
                        )
                        flashStatusItem(symbol: "!")
                        showHeadlessFeedbackPopover()
                    }
                    return
                }
                filteredIDs = validIDs
                requiresExternalConfirm = mustConfirm
                for id in validIDs {
                    if let authAction = authoritativeOverrides[id] {
                        effectiveOverrides[id] = (authAction == "restart") ? .restart : .quitOnly
                    }
                }
            }
            confirmedRepairIDs = []
        }

        let lockedSet = Set(preferences.lockedTargetKeys)
        let hasUserLockedTarget = filteredIDs.contains { id in
            if lockedSet.contains(id) { return true }
            if let bid = targetByID[id]?.bundleIdentifier, lockedSet.contains(bid) {
                return true
            }
            return false
        }
        // Native-authoritative external preselection: stays required across cancel/retry and subset edits
        // until explicitly confirmed into execution, cleared, or window closes.
        let forceConfirm = (mode == "repair") || hasUserLockedTarget || requiresExternalConfirm
        let capturedPreselectionID: UInt64? = (mode == "batch")
            ? selectionState.activeExternal(forGeneration: generation, at: now)?.id
            : nil
        confirmationRequestSeq &+= 1
        let confirmSeq = confirmationRequestSeq
        pendingConfirmationSeq = confirmSeq

        isPreparingConfirmation = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let effGen = self.dashboardWindow?.windowGeneration ?? generation
            await self.executor.setDisabledRuleIDs(disabledSet)
            if allowHeadless {
                let hasSnap = await self.executor.latestSnapshot() != nil
                let liveGen = await self.executor.currentGeneration()
                if !hasSnap || liveGen != effGen {
                    if self.pendingConfirmationSeq == confirmSeq {
                        self.pendingConfirmationSeq = nil
                    }
                    if self.pendingConfirmationSeq == nil {
                        self.isPreparingConfirmation = false
                    }
                    self.lastHeadlessFeedback = MenuBarFeedbackBanner(
                        tone: "warn",
                        title: self.L("列表已更新", "清單已更新", "List Updated"),
                        detail: self.L("状态已刷新，请确认最新列表后再点击操作。", "狀態已重新整理，請確認最新清單後再點擊操作。", "Status refreshed; please review the latest list before acting."),
                        items: self.lastHeadlessFeedback?.items ?? []
                    )
                    self.flashStatusItem(symbol: "!")
                    self.showHeadlessFeedbackPopover()
                    self.refreshBackgroundSnapshot()
                    return
                }
            }
            var preferredURLs: [String: URL] = [:]
            for t in cachedTargets where !t.hasMultiCopyConflict {
                if let bound = t.boundBundleURL {
                    preferredURLs[t.id] = bound
                }
            }
            let planResult = await self.executor.preparePlan(
                selectedTargetIDs: filteredIDs,
                confirmedRepairTargetIDs: confirmedRepairIDs,
                confirmedSingleAppTargetIDs: [],
                preferredBundleURLs: preferredURLs,
                actionOverrides: effectiveOverrides,
                windowGeneration: effGen,
                sourceIsMainFrame: true,
                expectedSnapshotID: reqSnapID,
                expectedSnapshotCapturedAt: capturedAnchor
            )

            if !allowHeadless {
                guard let currentWin = self.dashboardWindow,
                      currentWin.underlyingWindow != nil,
                      currentWin.windowGeneration == generation else {
                    if self.pendingConfirmationSeq == confirmSeq {
                        self.pendingConfirmationSeq = nil
                    }
                    if self.pendingConfirmationSeq == nil {
                        self.isPreparingConfirmation = false
                    }
                    return
                }
            }

            guard self.pendingConfirmationSeq == confirmSeq else {
                if self.pendingConfirmationSeq == nil {
                    self.isPreparingConfirmation = false
                }
                return
            }

            switch planResult {
            case .failure(let reason):
                self.pendingConfirmationSeq = nil
                self.isPreparingConfirmation = false
                let msg = self.L("无法生成安全执行计划（", "無法產生安全執行計畫（", "Cannot prepare plan (") + reason.rawValue + self.L("），请先重新体检。", "），請先重新體檢。", "); please rescan first.")
                if let win = self.dashboardWindow {
                    self.sendNotice(win, "warn", msg, resetRunning: true)
                } else {
                    self.lastHeadlessFeedback = MenuBarFeedbackBanner(
                        tone: "warn",
                        title: self.L("操作未执行", "操作未執行", "Action Not Run"),
                        detail: msg,
                        items: self.lastHeadlessFeedback?.items ?? []
                    )
                    self.flashStatusItem(symbol: "!")
                    self.showHeadlessFeedbackPopover()
                }
            case .success(let plan):
                if self.preferences.skipConfirm && !forceConfirm {
                    self.pendingConfirmationSeq = nil
                    self.isPreparingConfirmation = false
                    if mode == "batch" {
                        let startCheck = self.selectionState.validateExternalBeforeStart(
                            expectedPreselectionID: capturedPreselectionID,
                            generation: effGen,
                            at: Date()
                        )
                        if startCheck != .allowed {
                            self.handleRejectedBatchStart(startCheck, generation: effGen, allowHeadless: allowHeadless)
                            return
                        }
                    }
                    self.startPlanExecution(
                        plan: plan,
                        mode: mode,
                        generation: effGen,
                        expectedPreselectionID: capturedPreselectionID
                    )
                } else {
                    self.presentConfirmationAlert(
                        plan: plan,
                        mode: mode,
                        forceConfirm: forceConfirm,
                        generation: effGen,
                        window: self.dashboardWindow?.underlyingWindow,
                        confirmSeq: confirmSeq,
                        expectedPreselectionID: capturedPreselectionID
                    )
                }
            }
        }
    }

    private func handleRejectedBatchStart(_ check: BatchStartValidation, generation: UInt64, allowHeadless: Bool) {
        let win = dashboardWindow
        if check == .rejectedExpiredExternal {
            let msg = L("临时预选已过期，已清空勾选；请恢复普通选择或重新勾选。", "臨時預選已過期，已清空勾選；請恢復一般選擇或重新勾選。", "Temporary preselection expired and was cleared. Restore normal selection or pick items again.")
            pushSelectionSnapshotToUI(forGeneration: generation, notice: msg)
            if allowHeadless && win == nil {
                lastHeadlessFeedback = MenuBarFeedbackBanner(
                    tone: "warn",
                    title: L("预选已过期", "預選已過期", "Preselection Expired"),
                    detail: msg,
                    items: lastHeadlessFeedback?.items ?? []
                )
                flashStatusItem(symbol: "!")
                showHeadlessFeedbackPopover()
            }
        } else {
            let msg = L("预选状态已变化，旧确认已失效，请核对当前列表后再操作。", "預選狀態已變化，舊確認已失效，請核對目前清單後再操作。", "Preselection changed; previous confirmation cancelled. Please review the current list.")
            if let win, win.windowGeneration == generation {
                sendNotice(win, "warn", msg, resetRunning: true)
            } else if allowHeadless && win == nil {
                lastHeadlessFeedback = MenuBarFeedbackBanner(
                    tone: "warn",
                    title: L("旧确认已失效", "舊確認已失效", "Confirmation Cancelled"),
                    detail: msg,
                    items: lastHeadlessFeedback?.items ?? []
                )
                flashStatusItem(symbol: "!")
                showHeadlessFeedbackPopover()
            }
        }
    }

    @inline(never)
    private func makeAlertLabel(
        _ text: String,
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        color: NSColor = .labelColor,
        align: NSTextAlignment = .left,
        truncateHead: Bool = false,
        frame: NSRect
    ) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = weight == .regular ? NSFont.systemFont(ofSize: size) : NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        lbl.textColor = color
        lbl.alignment = align
        lbl.lineBreakMode = truncateHead ? .byTruncatingHead : .byTruncatingTail
        lbl.frame = frame
        return lbl
    }

    @inline(never)
    private func makeConfirmationAccessoryView(
        rows: [(String, String, String, Int)],
        detailLines: [String]
    ) -> NSView {
        let width: CGFloat = 360
        let rowH: CGFloat = 38
        let listH = max(rowH, CGFloat(rows.count) * rowH)
        let cardH = rows.isEmpty ? 0 : min(228, listH)
        let triggerH: CGFloat = detailLines.isEmpty ? 0 : 24
        let totalH = cardH + (cardH > 0 ? 8 : 0) + 16 + (triggerH > 0 ? (4 + triggerH) : 0)
        let root = FlippedAlertView(frame: NSRect(x: 0, y: 0, width: width, height: totalH))

        if !rows.isEmpty {
            let cardBox = NSBox(frame: NSRect(x: 0, y: 0, width: width, height: cardH))
            cardBox.boxType = .custom
            cardBox.cornerRadius = 10
            cardBox.borderWidth = 1
            cardBox.borderColor = .separatorColor
            cardBox.fillColor = NSColor.controlBackgroundColor.withAlphaComponent(0.55)
            cardBox.contentViewMargins = .zero

            let listView = FlippedAlertView(frame: NSRect(x: 0, y: 0, width: width, height: listH))
            for (idx, item) in rows.enumerated() {
                let isRun = item.3 > 0
                let dotColor: NSColor = item.3 == 0 ? .tertiaryLabelColor : (item.3 == 2 ? .systemOrange : .systemGreen)
                let rowView = FlippedAlertView(frame: NSRect(x: 0, y: CGFloat(idx) * rowH, width: width, height: rowH))
                rowView.addSubview(makeAlertLabel("●", size: 8.5, color: dotColor, frame: NSRect(x: 11, y: 12, width: 12, height: 14)))
                let nameLbl = makeAlertLabel(item.0, size: 12.5, color: isRun ? .labelColor : .secondaryLabelColor, frame: NSRect(x: 25, y: 4, width: 224, height: 16))
                nameLbl.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
                rowView.addSubview(nameLbl)
                rowView.addSubview(makeAlertLabel(item.1, size: 10.5, color: isRun ? .secondaryLabelColor : .tertiaryLabelColor, frame: NSRect(x: 25, y: 20, width: 224, height: 14)))
                rowView.addSubview(makeAlertLabel(item.2, size: 11.5, weight: .medium, color: isRun ? .labelColor : .tertiaryLabelColor, align: .right, truncateHead: true, frame: NSRect(x: 252, y: 11, width: 96, height: 16)))

                if idx < rows.count - 1 {
                    let sep = NSBox(frame: NSRect(x: 12, y: rowH - 1, width: width - 24, height: 1))
                    sep.boxType = .separator
                    rowView.addSubview(sep)
                }
                listView.addSubview(rowView)
            }

            if rows.count > 6 {
                let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: cardH))
                scroll.hasVerticalScroller = true
                scroll.borderType = .noBorder
                scroll.drawsBackground = false
                scroll.documentView = listView
                cardBox.addSubview(scroll)
            } else {
                cardBox.addSubview(listView)
            }
            root.addSubview(cardBox)
        }

        let hintY = cardH + (cardH > 0 ? 8 : 0)
        root.addSubview(makeAlertLabel(L("按回车默认「取消」，点击右侧按钮才会执行", "按 Enter 預設「取消」，點擊右側按鈕才會執行", "Enter selects Cancel; click the right button to proceed"), size: 11, color: .secondaryLabelColor, frame: NSRect(x: 2, y: hintY, width: width - 4, height: 16)))

        if !detailLines.isEmpty {
            detailPopoverText = detailLines.joined(separator: "\n")
            let btn = NSButton(title: L("查看绑定路径与校验明细 ▸", "查看綁定路徑與校驗明細 ▸", "View bound paths & verification ▸"), target: self, action: #selector(toggleAlertDetailPopover(_:)))
            btn.bezelStyle = .inline
            btn.isBordered = false
            btn.font = .systemFont(ofSize: 11.5, weight: .medium)
            btn.contentTintColor = .linkColor
            btn.frame = NSRect(x: 0, y: hintY + 20, width: 260, height: triggerH)
            root.addSubview(btn)
        } else {
            detailPopoverText = nil
        }
        return root
    }

    @objc private func toggleAlertDetailPopover(_ sender: NSButton) {
        if let existing = detailPopover, existing.isShown {
            existing.performClose(sender)
            return
        }
        let vc = NSViewController()
        let width: CGFloat = 430
        let height: CGFloat = 170
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 10, height: 10)
        tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.textColor = .labelColor
        tv.string = detailPopoverText ?? ""
        scroll.documentView = tv
        vc.view = scroll

        let pop = NSPopover()
        pop.behavior = .transient
        pop.appearance = effectivePopoverAppearance
        pop.contentSize = NSSize(width: width, height: height)
        pop.contentViewController = vc
        pop.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        detailPopover = pop
    }

    private func presentConfirmationAlert(
        plan: ExecutionPlan,
        mode: String,
        forceConfirm: Bool,
        generation: UInt64,
        window: NSWindow?,
        confirmSeq: UInt64,
        expectedPreselectionID: UInt64?
    ) {
        let isRepair = (mode == "repair")
        let alert = NSAlert()
        alert.alertStyle = isRepair ? .critical : .informational
        alert.window.appearance = effectivePopoverAppearance

        var rows: [(String, String, String, Int)] = []
        var detailLines: [String] = []
        var actionableCount = 0
        var totalActionableMB = 0.0
        var singleTitleName = ""

        let cachedTargets = lastSnapshot?.targets ?? []
        var skipRows: [(String, String, String, Int)] = []

        for id in plan.orderedTargetIDs {
            guard let group = plan.targetSelections[id] else { continue }
            let rule = group.rule
            let targetSnap = cachedTargets.first(where: { $0.id == id })
            let name: String
            let note: String
            switch currentLang {
            case "zh-Hant":
                name = targetSnap?.i18nZhHant.name ?? rule.zhHantI18n.name
                note = targetSnap?.i18nZhHant.impactNote ?? rule.zhHantI18n.impactNote
            case "en":
                name = targetSnap?.i18nEn.name ?? rule.enI18n.name
                note = targetSnap?.i18nEn.impactNote ?? rule.enI18n.impactNote
            default:
                name = targetSnap?.i18nZh.name ?? rule.zhI18n.name
                note = targetSnap?.i18nZh.impactNote ?? rule.zhI18n.impactNote
            }
            if singleTitleName.isEmpty { singleTitleName = name }

            if group.processes.isEmpty {
                let skipDesc: String
                switch group.conflictReason {
                case .bundleConflictOrUpgrading:
                    skipDesc = L("多副本或签名冲突 · 安全跳过", "多副本或簽章衝突 · 安全略過", "Multi-copy/signature conflict · Skip")
                case .protectedByHardcodedPolicy:
                    skipDesc = L("受保护目标 · 自动跳过", "受保護目標 · 自動略過", "Protected · Auto-skip")
                case .identityChanged:
                    skipDesc = L("实例已变化 · 请重检", "實例已變化 · 請重檢", "Instance changed · Rescan")
                default:
                    skipDesc = L("未运行 · 自动跳过", "未執行 · 自動略過", "Not running · Auto-skip")
                }
                skipRows.append((name, skipDesc, L("跳过", "略過", "Skip"), 0))
            } else {
                let totalMiB = group.processes.compactMap(\.beforeRSSMiB).reduce(0.0, +)
                actionableCount += 1
                totalActionableMB += totalMiB
                let isQuitOnly = group.processes.contains { $0.actionMode == .gracefulQuitOnly }
                let isReopen = group.processes.contains { $0.actionMode == .gracefulQuitAndReopen }
                let shortHint: String
                if isQuitOnly {
                    shortHint = L("请求正常退出（未保存内容由应用询问）", "請求正常結束（未儲存內容由應用詢問）", "Normal quit (app may prompt to save)")
                } else if isReopen {
                    shortHint = L("请求正常退出并重开", "請求正常結束並重開", "Normal quit & reopen")
                } else if isRepair {
                    shortHint = note
                } else {
                    shortHint = note.components(separatedBy: " · ").first ?? note
                }
                let mbText = "\(Int(totalMiB.rounded())) MB"
                let rightLabel = group.processes.count > 1 ? "\(group.processes.count) " + L("进程", "進程", "p") + " · \(mbText)" : mbText
                let tone = (isRepair || isReopen || id == "dock" || id == "synology_drive") ? 2 : 1
                rows.append((name, shortHint, rightLabel, tone))

                detailLines.append("[\(name)]")
                for proc in group.processes {
                    detailLines.append("  PID \(proc.snapshotIdentity.pid) · \(proc.snapshotIdentity.signature?.signingIdentifier ?? proc.expectedBundleID)")
                    detailLines.append("  \(proc.boundBundleURL?.path ?? proc.snapshotIdentity.execPath)")
                }
            }
        }
        rows.append(contentsOf: skipRows)

        let confirmTitle: String
        switch mode {
        case "repair":
            alert.messageText = L("确认急救：", "確認急救：", "Confirm Rescue: ") + singleTitleName + L("？", "？", "?")
            alert.informativeText = L("将重启此系统组件以恢复响应；请确认当前没有正在进行的关联任务。", "將重啟此系統元件以恢復回應；請確認目前沒有正在進行的關聯任務。", "Restarts this system component; ensure no related task is active.")
            confirmTitle = L("确认急救执行", "確認急救執行", "Run Rescue")
        case "singleRefresh":
            alert.messageText = L("轻刷服务：", "輕整理服務：", "Refresh Service: ") + singleTitleName + L("？", "？", "?")
            alert.informativeText = L("将向该内置后台服务发送温和退出信号并按需自动恢复。", "將向該內建背景服務傳送溫和結束訊號並按需自動恢復。", "Sends a soft exit signal to this built-in service so it respawns cleanly.")
            confirmTitle = L("确认轻刷", "確認輕整理", "Refresh")
        case "singleQuit":
            alert.messageText = L("正常退出：", "正常結束：", "Normal Quit: ") + singleTitleName + L("？", "？", "?")
            alert.informativeText = L("发送系统级正常退出请求；若有未保存工作，目标应用可弹出确认框，绝不强杀。", "傳送系統級正常結束請求；若有未儲存工作，目標應用可彈出確認框，絕不強殺。", "Sends standard quit request; app may prompt to save work and is never force-killed.")
            confirmTitle = L("确认退出", "確認結束", "Confirm Quit")
        case "singleRestart":
            alert.messageText = L("重启一次：", "重啟一次：", "Restart Once: ") + singleTitleName + L("？", "？", "?")
            alert.informativeText = L("先请求应用正常退出（请先保存未存工作），退出确认后再重新打开。", "先請求應用正常結束（請先儲存未存工作），結束確認後再重新開啟。", "Requests normal quit first (save work beforehand), then reopens once exited.")
            confirmTitle = L("确认重启", "確認重啟", "Restart")
        default:
            alert.messageText = actionableCount > 0
                ? L("确认轻刷第一档 ", "確認輕整理第一檔 ", "Confirm Batch Refresh (") + "\(actionableCount)" + L(" 项？", " 項？", ")?")
                : L("确认执行第一档轻刷？", "確認執行第一檔輕整理？", "Confirm Batch Refresh?")
            alert.informativeText = actionableCount > 0
                ? L("以下项目将按当前配置执行（约 ", "以下項目將依目前設定執行（約 ", "Items below run safely (~") + "\(Int(totalActionableMB.rounded())) MB" + L("）。系统绝对禁区始终锁定。", "）。系統絕對禁區始終鎖定。", " total). System cores stay locked.")
                : L("所选项目当前均未运行或受保护，将自动跳过。", "所選項目目前均未執行或受保護，將自動略過。", "Selected targets are idle or protected and will be skipped.")
            confirmTitle = L("确认轻刷", "確認輕整理", "Refresh Now")
        }

        if !rows.isEmpty || !detailLines.isEmpty {
            alert.accessoryView = makeConfirmationAccessoryView(rows: rows, detailLines: detailLines)
        }

        if !forceConfirm {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = L(
                "以后不再弹窗确认（手动上锁项与卡顿急救除外）",
                "以後不再彈窗確認（手動上鎖項與卡頓急救除外）",
                "Don't ask again (except locked items & Rescue)"
            )
            alert.suppressionButton?.state = preferences.skipConfirm ? .on : .off
        }

        let cancelBtn = alert.addButton(withTitle: L("取消", "取消", "Cancel"))
        cancelBtn.keyEquivalent = "\r"
        let confirmBtn = alert.addButton(withTitle: confirmTitle)
        confirmBtn.keyEquivalent = ""
        if isRepair {
            confirmBtn.hasDestructiveAction = true
        }

        let handleResponse: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.detailPopover?.performClose(nil)
                self.detailPopover = nil
                let isCurrentConfirm = (self.pendingConfirmationSeq == confirmSeq)
                if isCurrentConfirm {
                    self.pendingConfirmationSeq = nil
                }
                if self.pendingConfirmationSeq == nil {
                    self.isPreparingConfirmation = false
                }
                guard response == .alertSecondButtonReturn else {
                    if isCurrentConfirm {
                        self.sendNotice(self.dashboardWindow, "info", self.L("已取消本次操作（未向任何进程发送指令）。", "已取消本次操作（未向任何進程發送指令）。", "Cancelled (no action sent to any process)."), resetRunning: true)
                    }
                    return
                }
                guard isCurrentConfirm else {
                    self.handleRejectedBatchStart(.rejectedSupersededExternal, generation: generation, allowHeadless: window == nil)
                    return
                }
                if window != nil {
                    guard let curWin = self.dashboardWindow,
                          curWin.underlyingWindow != nil,
                          curWin.windowGeneration == generation else {
                        return
                    }
                }
                if mode == "batch" {
                    let startCheck = self.selectionState.validateExternalBeforeStart(
                        expectedPreselectionID: expectedPreselectionID,
                        generation: generation,
                        at: Date()
                    )
                    if startCheck != .allowed {
                        self.handleRejectedBatchStart(startCheck, generation: generation, allowHeadless: window == nil)
                        return
                    }
                }
                if !forceConfirm, alert.suppressionButton?.state == .on, !self.preferences.skipConfirm {
                    self.preferences.skipConfirm = true
                    AppPreferencesStore.save(self.preferences)
                    let prefsDict = AppPreferencesStore.toDict(self.preferences)
                    self.dashboardWindow?.sendToJS(functionName: "__onPreferences", jsonObject: self.prefsDictForJS(prefsDict))
                }
                self.startPlanExecution(
                    plan: plan,
                    mode: mode,
                    generation: generation,
                    expectedPreselectionID: expectedPreselectionID
                )
            }
        }

        if let window {
            alert.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            NSApp.activate()
            let resp = alert.runModal()
            handleResponse(resp)
        }
    }

    private func startPlanExecution(
        plan: ExecutionPlan,
        mode: String,
        generation: UInt64,
        expectedPreselectionID: UInt64? = nil
    ) {
        guard activeExecutionTask == nil else { return }
        // Re-verify preselection identity & expiry and consume only the matching preselection.
        if mode == "batch" {
            let startCheck = selectionState.validateExternalBeforeStart(
                expectedPreselectionID: expectedPreselectionID,
                generation: generation,
                at: Date()
            )
            guard startCheck == .allowed else {
                handleRejectedBatchStart(startCheck, generation: generation, allowHeadless: dashboardWindow == nil)
                return
            }
            _ = selectionState.consumeExternalOnBatchExecutionStart(
                generation: generation,
                expectedPreselectionID: expectedPreselectionID
            )
        }
        dashboardWindow?.sendToJS(
            functionName: "__onExecutionStarted",
            jsonObject: ["windowGeneration": generation, "mode": mode]
        )

        activeExecutionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let started = Date()
            let beforeSnap = self.lastSnapshot
            defer {
                self.activeExecutionTask = nil
                self.finishPendingLifecycleIfNeeded()
            }

            let report = await self.executor.executePlan(
                tokenID: plan.token.id,
                windowGeneration: generation,
                sourceIsMainFrame: true,
                onProgress: { [weak self] event in
                    Task { @MainActor [weak self] in
                        guard let self, let win = self.dashboardWindow else { return }
                        win.sendToJS(functionName: "__onProgress", jsonObject: UIPayloadMapper.mapProgressDict(event))
                    }
                }
            )

            var recoverItems: [MenuBarRecoveryItem] = []
            var reopenItems: [MenuBarRecoveryItem] = []
            var seenRecover = Set<String>()
            var seenReopen = Set<String>()

            for step in report.steps {
                if case .failedOrUnconfirmed(.reopenFailed(let recoveryURL)) = step.outcome,
                   let recoveryURL {
                    self.recoveryURLsByTargetID[step.targetID] = recoveryURL
                    if seenRecover.insert(step.targetID).inserted {
                        recoverItems.append(MenuBarRecoveryItem(
                            targetID: step.targetID,
                            displayName: self.localizedTargetDisplayName(forTargetID: step.targetID, snapshot: beforeSnap),
                            kind: .recover
                        ))
                    }
                } else if step.outcome == .quitConfirmedOnly,
                          let bound = await self.executor.boundBundleURL(forTargetID: step.targetID) {
                    self.reopenableURLsByTargetID[step.targetID] = bound
                    if seenReopen.insert(step.targetID).inserted && !seenRecover.contains(step.targetID) {
                        reopenItems.append(MenuBarRecoveryItem(
                            targetID: step.targetID,
                            displayName: self.localizedTargetDisplayName(forTargetID: step.targetID, snapshot: beforeSnap),
                            kind: .reopen
                        ))
                    }
                } else if step.outcome.isActionExecutedAndObserved {
                    self.recoveryURLsByTargetID.removeValue(forKey: step.targetID)
                    self.reopenableURLsByTargetID.removeValue(forKey: step.targetID)
                }
            }
            // Preserve any previously unresolved reopen failures
            for (prevID, _) in self.recoveryURLsByTargetID.sorted(by: { $0.key < $1.key }) where seenRecover.insert(prevID).inserted {
                recoverItems.append(MenuBarRecoveryItem(
                    targetID: prevID,
                    displayName: self.localizedTargetDisplayName(forTargetID: prevID, snapshot: beforeSnap),
                    kind: .recover
                ))
            }
            let combinedRecoveryItems = recoverItems + reopenItems

            let finalGen = self.dashboardWindow?.windowGeneration ?? generation
            let afterSnapshot = await self.executor.captureSnapshot(windowGeneration: finalGen)
            let prefsDict = AppPreferencesStore.toDict(self.preferences)
            let freedMiB = max(0, Int((-(report.summary.deltaRSSMiB ?? 0.0)).rounded()))
            self.recordExecutionToLedger(plan: plan, mode: mode, report: report, freedMB: freedMiB)

            let ledgerSnapshot = self.ledgerDict
            let selSnapshot = self.currentSelectionSnapshot(for: afterSnapshot.targets, generation: finalGen)
            let updatedPayloadDict = UIPayloadMapper.mapSnapshotDict(
                afterSnapshot,
                ruleLoadResult: self.ruleLoadResult,
                preferencesDict: prefsDict,
                ledgerDict: ledgerSnapshot,
                isStalePreInjected: false,
                selectionState: selSnapshot,
                nativeSelectionEpoch: self.selectionState.nativeSelectionEpoch,
                appliedClientSelectionRev: self.lastHandledClientSelectionRev
            )
            var finalPayload = updatedPayloadDict
            if !self.preferences.hideRealHostnameByDefault {
                finalPayload["defaultHostName"] = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
            }
            self.lastSnapshot = afterSnapshot
            self.lastCachedPayloadDict = finalPayload
            self.updateStatusItemTitle()

            let duration = ((Date().timeIntervalSince(started) * 10).rounded()) / 10
            let afterSnapDict = (finalPayload["snapshot"] as? [String: Any]) ?? [:]
            let doneDict = UIPayloadMapper.mapExecutionDoneDict(
                windowGeneration: finalGen,
                mode: mode,
                report: report,
                orderedTargetIDs: plan.orderedTargetIDs,
                durationSeconds: duration,
                ledgerDict: ledgerSnapshot,
                afterSnapshotDict: afterSnapDict,
                selectionState: selSnapshot,
                nativeSelectionEpoch: self.selectionState.nativeSelectionEpoch,
                appliedClientSelectionRev: self.lastHandledClientSelectionRev
            )
            self.lastDoneSummaryText = "\(self.localizedSummaryHeadline(report.summary))（\(duration)s）"

            if let win = self.dashboardWindow {
                win.sendToJS(functionName: "__onDone", jsonObject: doneDict)
                self.windowReadyForRoutes = afterSnapshot.canExecute
                self.consumePendingRoutesIfNeeded(snapshot: afterSnapshot, to: win)
            } else {
                let headline = self.localizedSummaryHeadline(report.summary)
                let rejected = report.rejectedReason != nil
                let hasFail = report.summary.failedCount > 0 || rejected || !recoverItems.isEmpty
                let hasSkip = report.summary.skippedCount > 0
                let tone = hasFail ? "err" : (hasSkip ? "warn" : "ok")
                let title: String
                if rejected {
                    title = self.L("执行已拒绝", "執行已拒絕", "Execution Rejected")
                } else if hasFail {
                    title = self.L("存在未确认或重开失败项", "存在未確認或重開失敗項", "Unconfirmed or Relaunch Failed")
                } else if report.summary.completedCount == 0 {
                    title = self.L("本次未执行任何目标", "本次未執行任何目標", "Nothing Executed")
                } else if hasSkip {
                    title = self.L("已完成（含跳过项）", "已完成（含略過項）", "Completed (With Skips)")
                } else {
                    title = self.L("轻刷完成", "輕整理完成", "Refresh Complete")
                }
                self.lastHeadlessFeedback = MenuBarFeedbackBanner(
                    tone: tone,
                    title: title,
                    detail: "\(headline)（\(duration)s）",
                    items: combinedRecoveryItems
                )
                self.flashStatusItem(symbol: hasFail || report.summary.completedCount == 0 ? "!" : "✓")
                if hasFail || hasSkip || report.summary.completedCount == 0 || !combinedRecoveryItems.isEmpty {
                    self.showHeadlessFeedbackPopover()
                }
            }
        }
    }

    private func localizedSummaryHeadline(_ summary: ExecutionSummary) -> String {
        let c = summary.completedCount
        let s = summary.skippedCount
        let f = summary.failedCount
        if summary.hasComparableResult, let delta = summary.deltaRSSMiB {
            let sign = delta > 0 ? "+" : ""
            let deltaStr = "\(sign)\(String(format: "%.1f", delta)) MiB"
            switch currentLang {
            case "zh-Hant":
                let failPart = f > 0 ? "，未確認 \(f) 項" : ""
                return "完成 \(c) 項，略過 \(s) 項\(failPart)，實測記憶體變化 \(deltaStr)"
            case "en":
                let failPart = f > 0 ? ", \(f) unconfirmed" : ""
                return "\(c) completed, \(s) skipped\(failPart); measured RSS change \(deltaStr)"
            default:
                return summary.headline
            }
        }
        switch currentLang {
        case "zh-Hant":
            let failPart = f > 0 ? "，未確認 \(f) 項" : ""
            return "完成 \(c) 項，略過 \(s) 項\(failPart)（無可比較結果）"
        case "en":
            let failPart = f > 0 ? ", \(f) unconfirmed" : ""
            return "\(c) completed, \(s) skipped\(failPart) (no comparable RSS)"
        default:
            return summary.headline
        }
    }

    private func recordExecutionToLedger(plan: ExecutionPlan, mode: String, report: ExecutionReport, freedMB: Int) {
        let firstID = plan.orderedTargetIDs.first ?? ""
        let firstRule = plan.targetSelections[firstID]?.rule
        let cachedSnap = lastSnapshot?.targets.first(where: { $0.id == firstID })
        let targetName: String
        switch currentLang {
        case "zh-Hant":
            targetName = cachedSnap?.i18nZhHant.name ?? firstRule?.zhHantI18n.name ?? firstID
        case "en":
            targetName = cachedSnap?.i18nEn.name ?? firstRule?.enI18n.name ?? firstID
        default:
            targetName = cachedSnap?.i18nZh.name ?? firstRule?.zhI18n.name ?? firstID
        }
        let recoveryID = report.steps.first(where: {
            if case .failedOrUnconfirmed(.reopenFailed(let u)) = $0.outcome { return u != nil }
            return false
        })?.targetID

        let cat: String
        let title: String
        let incRefresh: Bool
        switch mode {
        case "repair":
            cat = "rescue"
            title = L("卡顿急救：", "卡頓急救：", "Rescue: ") + targetName
            incRefresh = false
        case "singleRefresh":
            cat = "single"
            title = L("单点轻刷：", "單點輕整理：", "Refresh: ") + targetName
            incRefresh = false
        case "singleQuit":
            cat = "single"
            title = L("单点退出：", "單點結束：", "Quit: ") + targetName
            incRefresh = false
        case "singleRestart":
            cat = "single"
            title = L("单点重启：", "單點重啟：", "Restart: ") + targetName
            incRefresh = false
        default:
            cat = "batch"
            let hasIssues = (report.summary.skippedCount > 0 || report.summary.failedCount > 0)
            if report.summary.completedCount == 0 {
                title = L("一键轻刷（未执行）", "一鍵輕整理（未執行）", "Batch Refresh (Skipped)")
            } else {
                title = hasIssues
                    ? L("一键轻刷（含跳过项）", "一鍵輕整理（含略過項）", "Batch Refresh (Partial)")
                    : L("一键轻刷", "一鍵輕整理", "Batch Refresh")
            }
            incRefresh = report.summary.completedCount > 0
        }
        let measured: (comparable: Bool, deltaMiB: Double?)? = report.summary.completedCount > 0
            ? (comparable: report.summary.hasComparableResult && report.summary.deltaRSSMiB != nil, deltaMiB: report.summary.deltaRSSMiB)
            : nil
        OperationLedgerStore.appendEntry(
            to: &ledgerDict,
            cat: cat,
            title: title,
            sub: localizedSummaryHeadline(report.summary),
            freedMB: freedMB,
            incrementRefreshCount: incRefresh,
            recoveryTargetID: recoveryID,
            measuredResult: measured
        )
    }

    private func finishPendingLifecycleIfNeeded() {
        if pendingTerminationReply {
            pendingTerminationReply = false
            NSApp.reply(toApplicationShouldTerminate: true)
            return
        }
        if shouldTerminateWhenExecutionCompletes && dashboardWindow == nil && !preferences.menuBarResidencyEnabled {
            shouldTerminateWhenExecutionCompletes = false
            NSApp.terminate(nil)
        }
    }

    private func buildSanitizedReportText() -> String {
        guard let snap = lastSnapshot else {
            return L("ReSilky 诊断报告：暂无可用快照。", "ReSilky 診斷報告：暫無可用快照。", "ReSilky Health Report: no snapshot available.")
        }
        let m = snap.availability.metrics
        let cleanMachine = UIPayloadMapper.sanitizeCleanMachineName(m?.hardwareModelName ?? "Mac")
        let bytesPerMiB: Double = 1_048_576.0
        let bytesPerGiB: Double = 1_073_741_824.0
        let memGB: Double
        let swapUsed: Int
        let swapTotal: Int
        if let m {
            let rawGB = Double(m.physicalMemoryBytes) / bytesPerGiB
            memGB = (rawGB * 10.0).rounded() / 10.0
            swapUsed = Int((Double(m.swapUsedBytes) / bytesPerMiB).rounded())
            swapTotal = Int((Double(m.swapTotalBytes) / bytesPerMiB).rounded())
        } else {
            memGB = 0.0
            swapUsed = 0
            swapTotal = 0
        }
        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        timeFmt.locale = Locale(identifier: "en_US_POSIX")
        let capturedStr = timeFmt.string(from: snap.capturedAt)
        var lines: [String] = []
        lines.append(L("=== ReSilky 脱敏体检报告 ===", "=== ReSilky 脫敏體檢報告 ===", "=== ReSilky Sanitized Health Report ==="))
        lines.append(L("采样时间: \(capturedStr) | 机型: \(cleanMachine) (\(UIPayloadMapper.archDisplayString)) | 系统: \(m?.osVersion ?? "--") | 核心: \(m?.cpuCores ?? 0)核 | 内存: \(memGB) GB",
                       "取樣時間: \(capturedStr) | 機型: \(cleanMachine) (\(UIPayloadMapper.archDisplayString)) | 系統: \(m?.osVersion ?? "--") | 核心: \(m?.cpuCores ?? 0)核 | 記憶體: \(memGB) GB",
                       "Captured: \(capturedStr) | Model: \(cleanMachine) (\(UIPayloadMapper.archDisplayString)) | OS: \(m?.osVersion ?? "--") | Cores: \(m?.cpuCores ?? 0) | RAM: \(memGB) GB"))
        if snap.availability.isAvailable, let m {
            lines.append(L("可用内存余量: \(m.memoryFreePercent)% | Swap: \(swapUsed)/\(swapTotal) MiB | 负载: \(m.load1m)/\(m.load5m)/\(m.load15m)",
                           "可用記憶體餘量: \(m.memoryFreePercent)% | Swap: \(swapUsed)/\(swapTotal) MiB | 負載: \(m.load1m)/\(m.load5m)/\(m.load15m)",
                           "Free RAM: \(m.memoryFreePercent)% | Swap: \(swapUsed)/\(swapTotal) MiB | Load: \(m.load1m)/\(m.load5m)/\(m.load15m)"))
            lines.append("WindowServer: \(m.windowServerCPUPercent)% CPU / \(Int(m.windowServerRSSMiB.rounded())) MiB")
        } else {
            lines.append(L("状态: 采集不可用（\(snap.availability.unavailableReason ?? "未知原因")）",
                           "狀態: 取樣不可用（\(snap.availability.unavailableReason ?? "未知原因")）",
                           "Status: Metrics unavailable (\(snap.availability.unavailableReason ?? "unknown"))"))
        }
        if !snap.clues.isEmpty {
            lines.append(L("资源线索:", "資源線索:", "Resource Clues:"))
            for clue in snap.clues {
                lines.append("  - [\(clue.category.rawValue)] \(clue.processName ?? "-") v1=\(clue.primaryValue ?? 0)")
            }
        }
        if let lastDoneSummaryText {
            lines.append(L("最近操作结果: ", "最近操作結果: ", "Last Action: ") + lastDoneSummaryText)
        }
        lines.append(L("系统绝对禁区 (Top \(min(7, snap.protected.count))):", "系統絕對禁區 (Top \(min(7, snap.protected.count))):", "Protected System Services (Top \(min(7, snap.protected.count))):"))
        for prot in snap.protected.prefix(7) {
            lines.append("  - \(prot.name): \(Int(prot.rssMiB.rounded())) MiB (\(prot.processCount)p)")
        }
        return lines.joined(separator: "\n")
    }
}

@MainActor
private final class FlippedAlertView: NSView {
    override var isFlipped: Bool { true }
}
