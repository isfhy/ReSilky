// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum HardwareModelMapper {
    private static let appleSiliconMiniModels: Set<String> = [
        "mac14,3", "mac14,12", "mac16,10", "mac16,11"
    ]
    private static let appleSiliconStudioModels: Set<String> = [
        "mac13,1", "mac13,2", "mac14,13", "mac14,14", "mac15,14", "mac16,9"
    ]
    private static let appleSiliconProDesktopModels: Set<String> = [
        "mac14,8"
    ]
    private static let appleSiliconIMacModels: Set<String> = [
        "mac15,4", "mac15,5", "mac16,2", "mac16,3"
    ]
    private static let appleSiliconAirModels: Set<String> = [
        "mac14,2", "mac14,15", "mac15,12", "mac15,13", "mac16,12", "mac16,13"
    ]
    private static let appleSiliconProLaptopModels: Set<String> = [
        "mac14,5", "mac14,6", "mac14,7", "mac14,9", "mac14,10",
        "mac15,3", "mac15,6", "mac15,7", "mac15,8", "mac15,9", "mac15,10", "mac15,11",
        "mac16,1", "mac16,5", "mac16,6", "mac16,7", "mac16,8"
    ]

    public static func genericDisplayName(forHwModel hwModel: String) -> String {
        let lower = hwModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if appleSiliconMiniModels.contains(lower) || lower.hasPrefix("macmini9,") {
            return "Mac mini (Apple Silicon)"
        }
        if lower.hasPrefix("macmini") {
            return "Mac mini"
        }
        if appleSiliconStudioModels.contains(lower) || lower.hasPrefix("macstudio") {
            return "Mac Studio"
        }
        if appleSiliconProDesktopModels.contains(lower) {
            return "Mac Pro (Apple Silicon)"
        }
        if lower.hasPrefix("macpro") {
            return "Mac Pro"
        }
        if appleSiliconIMacModels.contains(lower) || lower.hasPrefix("imac21,") {
            return "iMac (Apple Silicon)"
        }
        if lower.hasPrefix("imac") {
            return "iMac"
        }
        if appleSiliconAirModels.contains(lower) || lower.hasPrefix("macbookair10,") {
            return "MacBook Air (Apple Silicon)"
        }
        if lower.hasPrefix("macbookair") {
            return "MacBook Air"
        }
        if appleSiliconProLaptopModels.contains(lower)
            || lower.hasPrefix("macbookpro17,")
            || lower.hasPrefix("macbookpro18,") {
            return "MacBook Pro (Apple Silicon)"
        }
        if lower.hasPrefix("macbookpro") {
            return "MacBook Pro"
        }
        if lower.hasPrefix("macbook") {
            return "MacBook"
        }
        if lower.hasPrefix("mac") && lower.dropFirst(3).first?.isNumber == true {
            return "Mac (Apple Silicon)"
        }
        if lower.hasPrefix("mac") {
            return "Mac"
        }
        return "Mac Workstation"
    }
}

public enum SelfTestRunner {
    public static func sanitizeBundleURLForSelfTest(
        _ url: URL,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    ) -> String {
        let stdPath = url.standardizedFileURL.path
        let cleanHome = homeDirectory.hasSuffix("/") && homeDirectory.count > 1
            ? String(homeDirectory.dropLast())
            : homeDirectory
        if !cleanHome.isEmpty && (stdPath == cleanHome || stdPath.hasPrefix(cleanHome + "/")) {
            return "~" + String(stdPath.dropFirst(cleanHome.count))
        }
        if stdPath.hasPrefix("/Users/") {
            let suffix = stdPath.dropFirst("/Users/".count)
            if let slashIdx = suffix.firstIndex(of: "/") {
                return "~" + String(suffix[slashIdx...])
            }
            return "~"
        }
        if stdPath.hasPrefix("/Volumes/") {
            let suffix = stdPath.dropFirst("/Volumes/".count)
            if let slashIdx = suffix.firstIndex(of: "/") {
                return "<volume>" + String(suffix[slashIdx...])
            }
            return "<volume>"
        }
        return stdPath
    }

    private static func i18nDict(_ entry: RuleI18nEntry) -> [String: String] {
        [
            "impactNote": entry.impactNote,
            "name": entry.name,
            "subtitle": entry.subtitle
        ]
    }

    public static func runJSON(
        executor: SafeExecutor,
        ruleLoadResult: RuleLoadResult,
        windowGeneration: UInt64 = 1
    ) async throws -> String {
        let snapshot = await executor.captureSnapshot(windowGeneration: windowGeneration)
        let capturedAt = ISO8601DateFormatter().string(from: snapshot.capturedAt)

        let availabilityDict: [String: Any]
        switch snapshot.availability {
        case .available(let m):
            availabilityDict = [
                "available": [
                    "_0": [
                        "cpuCores": m.cpuCores,
                        "hardwareModelCode": m.hardwareModelCode,
                        "hardwareModelName": m.hardwareModelName,
                        "load15m": m.load15m,
                        "load1m": m.load1m,
                        "load5m": m.load5m,
                        "memoryFreePercent": m.memoryFreePercent,
                        "osVersion": m.osVersion,
                        "physicalMemoryBytes": NSNumber(value: m.physicalMemoryBytes),
                        "swapTotalBytes": NSNumber(value: m.swapTotalBytes),
                        "swapUsedBytes": NSNumber(value: m.swapUsedBytes),
                        "totalProcessCount": m.totalProcessCount,
                        "uptimeSeconds": m.uptimeSeconds,
                        "windowServerCPUPercent": m.windowServerCPUPercent,
                        "windowServerRSSMiB": m.windowServerRSSMiB
                    ]
                ]
            ]
        case .unavailable(let reason):
            availabilityDict = [
                "unavailable": [
                    "reason": reason
                ]
            ]
        }

        let targets: [[String: Any]] = snapshot.targets.map { t in
            var d: [String: Any] = [
                "alwaysShow": t.alwaysShow,
                "defaultChecked": t.defaultChecked,
                "hasDedicatedGuardrail": t.hasDedicatedGuardrail,
                "hasMultiCopyConflict": t.hasMultiCopyConflict,
                "i18nEn": i18nDict(t.i18nEn),
                "i18nZh": i18nDict(t.i18nZh),
                "i18nZhHant": i18nDict(t.i18nZhHant),
                "id": t.id,
                "installed": t.installed,
                "processCount": t.processCount,
                "rssMiB": t.rssMiB,
                "running": t.running,
                "sourceKind": t.sourceKind.rawValue,
                "tier": t.tier.rawValue
            ]
            if let bid = t.bundleIdentifier { d["bundleIdentifier"] = bid }
            if let url = t.boundBundleURL { d["boundBundlePath"] = sanitizeBundleURLForSelfTest(url) }
            if let hint = t.bundlePathHint { d["bundlePathHint"] = hint }
            if let elapsed = t.maxElapsedSeconds { d["maxElapsedSeconds"] = elapsed }
            return d
        }

        let protected: [[String: Any]] = snapshot.protected.map { p in
            [
                "id": p.id,
                "name": p.name,
                "processCount": p.processCount,
                "protectionLevel": p.protectionLevel.rawValue,
                "reason": p.reason,
                "rssMiB": p.rssMiB
            ]
        }

        let clues: [[String: Any]] = snapshot.clues.map { c in
            var d: [String: Any] = [
                "category": c.category.rawValue,
                "detail": c.detail,
                "title": c.title
            ]
            if let pname = c.processName { d["processName"] = pname }
            if let pid = c.pid { d["pid"] = Int(pid) }
            if let v1 = c.primaryValue { d["primaryValue"] = v1 }
            if let v2 = c.secondaryValue { d["secondaryValue"] = v2 }
            return d
        }

        let sessionDict: [String: Any] = [
            "callerUID": NSNumber(value: snapshot.sessionState.callerUID),
            "consoleSessionID": NSNumber(value: snapshot.sessionState.consoleSessionID),
            "isScreenLocked": snapshot.sessionState.isScreenLocked,
            "wakeEpoch": NSNumber(value: snapshot.sessionState.wakeEpoch)
        ]

        var snapDict: [String: Any] = [
            "availability": availabilityDict,
            "canExecute": snapshot.canExecute,
            "capturedAt": capturedAt,
            "clues": clues,
            "healthLabel": snapshot.healthLabel,
            "protected": protected,
            "sessionState": sessionDict,
            "targets": targets,
            "windowGeneration": NSNumber(value: snapshot.windowGeneration)
        ]
        if let score = snapshot.healthScore {
            snapDict["healthScore"] = score
        }

        let root: [String: Any] = [
            "appName": "ReSilky",
            "bundleId": "com.isfhy.resilky",
            "loadedRuleCount": ruleLoadResult.catalog.targets.count,
            "ruleLoadSource": ruleLoadResult.source.rawValue,
            "schemaVersion": ruleLoadResult.catalog.schemaVersion,
            "snapshot": snapDict
        ]

        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}
