// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum ReSilkyTabID: String, Sendable, Equatable {
    case home
    case overview
    case status
    case targets
    case rescue
    case logs
    case settings
}

public enum ReSilkyStatusSubtabID: String, Sendable, Equatable {
    case overview
    case protected
    case logs
}

public enum ReSilkyURLRouteAction: Equatable, Sendable {
    case openTab(tab: ReSilkyTabID, subtab: ReSilkyStatusSubtabID?)
    case prepareRefresh(presetSafe: Bool, requestedTargetIDs: [String])
    case prepareRepair(targetID: String?)
    case invalid(reason: String)
}

public struct ReSilkyURLRoute: Equatable, Sendable {
    public let action: ReSilkyURLRouteAction
    public let strippedUnsafeParams: [String]
    public let requiresManualConfirmation: Bool = true

    public init(action: ReSilkyURLRouteAction, strippedUnsafeParams: [String] = []) {
        self.action = action
        self.strippedUnsafeParams = strippedUnsafeParams
    }
}

public enum ReSilkyURLRouter {
    private static let maxURLBytes = 512

    private static let forbiddenQueryKeys: Set<String> = [
        "auto",
        "silent",
        "force",
        "noconfirm",
        "confirm",
        "execute",
        "run",
        "kill",
        "sigkill",
        "bypass",
        "immediate"
    ]

    public static func parse(_ url: URL) -> ReSilkyURLRoute {
        let raw = url.absoluteString
        guard raw.utf8.count <= maxURLBytes else {
            return ReSilkyURLRoute(action: .invalid(reason: "url_too_long"))
        }
        guard !containsControlCharacters(raw) else {
            return ReSilkyURLRoute(action: .invalid(reason: "control_characters"))
        }
        guard url.scheme?.lowercased() == "resilky" else {
            return ReSilkyURLRoute(action: .invalid(reason: "invalid_scheme"))
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return ReSilkyURLRoute(action: .invalid(reason: "malformed_url"))
        }

        let path = components.percentEncodedPath
        if !path.isEmpty && path != "/" {
            return ReSilkyURLRoute(action: .invalid(reason: "invalid_path"))
        }

        var stripped: [String] = []
        var strippedSeen: Set<String> = []
        var safeQuery: [String: String] = [:]

        for item in components.queryItems ?? [] {
            let keyLower = item.name.lowercased()
            if forbiddenQueryKeys.contains(keyLower) {
                if !strippedSeen.contains(keyLower) {
                    strippedSeen.insert(keyLower)
                    stripped.append(keyLower)
                }
                continue
            }
            if containsControlCharacters(item.name) || (item.value.map(containsControlCharacters) ?? false) {
                return ReSilkyURLRoute(action: .invalid(reason: "control_characters"), strippedUnsafeParams: stripped)
            }
            safeQuery[keyLower] = item.value ?? ""
        }

        let host = (components.host ?? "").lowercased()
        switch host {
        case "", "open", "home":
            return ReSilkyURLRoute(action: .openTab(tab: .home, subtab: nil), strippedUnsafeParams: stripped)

        case "overview":
            return ReSilkyURLRoute(action: .openTab(tab: .overview, subtab: nil), strippedUnsafeParams: stripped)

        case "status":
            let subtab = safeQuery["subtab"].flatMap { ReSilkyStatusSubtabID(rawValue: $0.lowercased()) }
            return ReSilkyURLRoute(action: .openTab(tab: .status, subtab: subtab), strippedUnsafeParams: stripped)

        case "targets", "cleanup":
            return ReSilkyURLRoute(action: .openTab(tab: .targets, subtab: nil), strippedUnsafeParams: stripped)

        case "rescue":
            return ReSilkyURLRoute(action: .openTab(tab: .rescue, subtab: nil), strippedUnsafeParams: stripped)

        case "logs":
            return ReSilkyURLRoute(action: .openTab(tab: .logs, subtab: nil), strippedUnsafeParams: stripped)

        case "settings":
            return ReSilkyURLRoute(action: .openTab(tab: .settings, subtab: nil), strippedUnsafeParams: stripped)

        case "refresh":
            let presetFlag = (safeQuery["preset"]?.lowercased() == "safe")
            let hasExplicitTargets = !(safeQuery["targets"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            var targetIDs: [String] = []
            var seenIDs: Set<String> = []
            if let rawTargets = safeQuery["targets"], !rawTargets.isEmpty {
                for segment in rawTargets.split(separator: ",", omittingEmptySubsequences: true) {
                    if targetIDs.count >= 16 { break }
                    if let clean = sanitizeTargetID(String(segment)), !seenIDs.contains(clean) {
                        seenIDs.insert(clean)
                        targetIDs.append(clean)
                    }
                }
            }
            let effectivePresetSafe = presetFlag || !hasExplicitTargets
            return ReSilkyURLRoute(
                action: .prepareRefresh(presetSafe: effectivePresetSafe, requestedTargetIDs: targetIDs),
                strippedUnsafeParams: stripped
            )

        case "repair":
            let cleanTarget = safeQuery["target"].flatMap(sanitizeTargetID)
            return ReSilkyURLRoute(
                action: .prepareRepair(targetID: cleanTarget),
                strippedUnsafeParams: stripped
            )

        default:
            return ReSilkyURLRoute(action: .invalid(reason: "unsupported_route"), strippedUnsafeParams: stripped)
        }
    }

    public static func filterRefreshTargetIDs(
        _ requestedIDs: [String],
        against catalog: RuleCatalog,
        availableDynamicIDs: Set<String> = []
    ) -> [String] {
        let allowedRuleIDs = Set(
            catalog.targets
                .filter { $0.tier == .safe || $0.tier == .optional }
                .map(\.id)
        )
        var result: [String] = []
        var seen: Set<String> = []
        for raw in requestedIDs {
            guard let clean = sanitizeTargetID(raw), !seen.contains(clean) else { continue }
            if allowedRuleIDs.contains(clean) || (clean.hasPrefix("dyn_") && availableDynamicIDs.contains(clean)) {
                seen.insert(clean)
                result.append(clean)
            }
        }
        return result
    }

    public static func validateRepairTargetID(
        _ targetID: String?,
        against catalog: RuleCatalog
    ) -> String? {
        guard let targetID, let clean = sanitizeTargetID(targetID) else {
            return nil
        }
        let allowedRepairIDs = Set(
            catalog.targets
                .filter { $0.tier == .repair }
                .map(\.id)
        )
        return allowedRepairIDs.contains(clean) ? clean : nil
    }

    private static func sanitizeTargetID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return nil }
        guard !trimmed.hasPrefix("main_") else { return nil }
        let isValid = trimmed.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x5F
        }
        return isValid ? trimmed : nil
    }

    private static func containsControlCharacters(_ string: String) -> Bool {
        string.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F
        }
    }
}
