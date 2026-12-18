// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum RuleLoadSource: String, Sendable, Equatable {
    case builtin
    case externalDowngraded
    case builtinFallback
}

public struct RuleLoadResult: Sendable, Equatable {
    public let catalog: RuleCatalog
    public let source: RuleLoadSource
    public let rejectionReason: String?

    public init(catalog: RuleCatalog, source: RuleLoadSource, rejectionReason: String? = nil) {
        self.catalog = catalog
        self.source = source
        self.rejectionReason = rejectionReason
    }
}

public enum RuleRegistry {
    public static let supportedSchemaVersion = 2
    public static let supportedGuards: Set<String> = [
        "requireExplicitConfirmation",
        "skipIfActiveInputSourceHasVisibleWindow",
        "synologyFourFactorFailClosed"
    ]

    public static func validateAndDecode(data: Data) throws -> RuleCatalog {
        try StrictJSONValidator.validateNoDuplicateKeysAndForbiddenFields(in: data)

        let catalog: RuleCatalog
        do {
            catalog = try JSONDecoder().decode(RuleCatalog.self, from: data)
        } catch {
            throw RuleValidationError.invalidJSON(error.localizedDescription)
        }

        guard catalog.schemaVersion == supportedSchemaVersion else {
            throw RuleValidationError.unsupportedSchemaVersion(catalog.schemaVersion)
        }

        var seenIDs = Set<String>()
        for rule in catalog.targets {
            if rule.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
               !rule.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) {
                throw RuleValidationError.invalidField("Invalid rule id '\(rule.id)'")
            }
            if !seenIDs.insert(rule.id).inserted {
                throw RuleValidationError.duplicateTargetID(rule.id)
            }
            try validateRule(rule)
        }

        return catalog
    }

    private static func validateRule(_ rule: TargetRule) throws {
        if let conflict = HardcodedProtectionPolicy.isRuleTargetProtected(rule) {
            throw RuleValidationError.hardcodedProtectionConflict(targetID: rule.id, reason: conflict)
        }

        // Minimum OS >= 14.0
        let osParts = rule.os.min.split(separator: ".").compactMap { Int($0) }
        guard let major = osParts.first, major >= 14 else {
            throw RuleValidationError.invalidField("Rule '\(rule.id)' os.min must be >= 14.0")
        }

        if rule.tier != .safe && rule.defaultChecked {
            throw RuleValidationError.invalidField("Rule '\(rule.id)' with tier '\(rule.tier.rawValue)' cannot be defaultChecked=true")
        }

        if rule.tier == .repair && !rule.guards.contains("requireExplicitConfirmation") {
            throw RuleValidationError.invalidField("Repair rule '\(rule.id)' must require explicit confirmation guard")
        }

        if rule.thresholdMB < 0 {
            throw RuleValidationError.invalidField("Rule '\(rule.id)' thresholdMB must be >= 0")
        }

        for g in rule.guards where !Self.supportedGuards.contains(g) {
            throw RuleValidationError.invalidField("Rule '\(rule.id)' declares unsupported guard '\(g)'")
        }

        if rule.identity.bundleId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw RuleValidationError.invalidField("Rule '\(rule.id)' bundleId cannot be empty")
        }

        if !rule.identity.isApplePlatform {
            guard let teamId = rule.identity.teamId, isValidTeamID(teamId) else {
                throw RuleValidationError.invalidField("Non-Apple rule '\(rule.id)' requires a valid 10-char Team ID")
            }
        }

        guard !rule.identity.processes.isEmpty else {
            throw RuleValidationError.invalidField("Rule '\(rule.id)' must declare at least one process spec")
        }

        var hasActionableProcess = false
        for proc in rule.identity.processes {
            if proc.onRefresh != .neverTouch && proc.onRefresh != .observeOnly {
                hasActionableProcess = true
            }

            if let rel = proc.relExec {
                try validateRelativeExecPath(rel, ruleID: rule.id)
            }
            if let sysPath = proc.exactSystemPath {
                guard rule.identity.isApplePlatform else {
                    throw RuleValidationError.invalidField("Rule '\(rule.id)' exactSystemPath is only permitted for Apple platform targets")
                }
                try validateExactSystemPath(sysPath, ruleID: rule.id)
            }
            if proc.relExec == nil && proc.exactSystemPath == nil {
                throw RuleValidationError.invalidField("Rule '\(rule.id)' process spec must define relExec or exactSystemPath")
            }

            if rule.adapterId == .statelessSigtermRespawn && proc.onRefresh == .gracefulQuitReopenCompatCheck {
                throw RuleValidationError.invalidField("Invalid action mode for stateless_sigterm_respawn")
            }
            if (rule.adapterId == .gracefulQuitReopen || rule.adapterId == .synologyFailClosedQuit) && proc.onRefresh == .sigterm {
                throw RuleValidationError.invalidField("Invalid action mode 'sigterm' for \(rule.adapterId.rawValue)")
            }
            if !rule.identity.isApplePlatform &&
               proc.onRefresh != .neverTouch &&
               proc.onRefresh != .observeOnly &&
               (rule.adapterId == .statelessSigtermRespawn || proc.onRefresh == .sigterm) {
                guard HardcodedProtectionPolicy.isApprovedNonAppleSigtermRule(rule, process: proc) else {
                    throw RuleValidationError.hardcodedProtectionConflict(
                        targetID: rule.id,
                        reason: "非 Apple 信号动作仅允许通过编译期核准的输入法规则（role == inputMethodMain）"
                    )
                }
            }
        }

        if !hasActionableProcess {
            throw RuleValidationError.invalidField("Rule '\(rule.id)' has no actionable process")
        }
    }

    private static func isValidTeamID(_ teamId: String) -> Bool {
        guard teamId.count == 10 else { return false }
        return teamId.unicodeScalars.allSatisfy {
            ("A"..."Z").contains($0) || ("0"..."9").contains($0)
        }
    }

    private static func validateRelativeExecPath(_ rel: String, ruleID: String) throws {
        let trimmed = rel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.contains(".."),
              !trimmed.contains("*"),
              !trimmed.contains("?"),
              !trimmed.contains("\0") else {
            throw RuleValidationError.invalidField("Rule '\(ruleID)' has unsafe or empty relExec '\(rel)'")
        }
    }

    private static func validateExactSystemPath(_ path: String, ruleID: String) throws {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              (trimmed.hasPrefix("/System/Library/") || trimmed.hasPrefix("/usr/libexec/")),
              !trimmed.contains(".."),
              !trimmed.contains("*"),
              !trimmed.contains("?"),
              !trimmed.contains("\0") else {
            throw RuleValidationError.invalidField("Rule '\(ruleID)' has invalid exactSystemPath '\(path)'")
        }
    }

    public static func load(externalData: Data?, builtinData: Data) throws -> RuleLoadResult {
        let builtin = try validateAndDecode(data: builtinData)
        guard let externalData else {
            return RuleLoadResult(catalog: builtin, source: .builtin)
        }

        do {
            let external = try validateAndDecode(data: externalData)
            let merged = try mergeDowngradeOnly(builtin: builtin, external: external)
            return RuleLoadResult(catalog: merged, source: .externalDowngraded)
        } catch {
            return RuleLoadResult(
                catalog: builtin,
                source: .builtinFallback,
                rejectionReason: String(describing: error)
            )
        }
    }

    private static func mergeDowngradeOnly(builtin: RuleCatalog, external: RuleCatalog) throws -> RuleCatalog {
        let builtinByID = Dictionary(uniqueKeysWithValues: builtin.targets.map { ($0.id, $0) })

        for extRule in external.targets {
            guard let base = builtinByID[extRule.id] else {
                throw RuleValidationError.privilegeEscalationAttempt(
                    targetID: extRule.id,
                    reason: "External rules cannot add new executable target IDs"
                )
            }

            if extRule.adapterId != base.adapterId {
                throw RuleValidationError.privilegeEscalationAttempt(
                    targetID: extRule.id,
                    reason: "External rules cannot change adapterId"
                )
            }

            // Tier can only stay same or become stricter (safe -> optional -> repair)
            if extRule.tier < base.tier {
                throw RuleValidationError.privilegeEscalationAttempt(
                    targetID: extRule.id,
                    reason: "External rules cannot promote tier from '\(base.tier.rawValue)' to '\(extRule.tier.rawValue)'"
                )
            }

            if extRule.defaultChecked && !base.defaultChecked {
                throw RuleValidationError.privilegeEscalationAttempt(
                    targetID: extRule.id,
                    reason: "External rules cannot promote defaultChecked to true"
                )
            }

            if extRule.alwaysShow && !base.alwaysShow {
                throw RuleValidationError.privilegeEscalationAttempt(
                    targetID: extRule.id,
                    reason: "External rules cannot promote alwaysShow to true"
                )
            }

            if extRule.identity != base.identity {
                throw RuleValidationError.privilegeEscalationAttempt(
                    targetID: extRule.id,
                    reason: "External rules cannot alter verified identity or processes"
                )
            }

            let baseGuards = Set(base.guards)
            let extGuards = Set(extRule.guards)
            if !baseGuards.isSubset(of: extGuards) {
                throw RuleValidationError.privilegeEscalationAttempt(
                    targetID: extRule.id,
                    reason: "External rules cannot remove built-in guards"
                )
            }

            if extRule.thresholdMB < base.thresholdMB {
                throw RuleValidationError.privilegeEscalationAttempt(
                    targetID: extRule.id,
                    reason: "External rules cannot lower thresholdMB below built-in baseline"
                )
            }
        }

        // Only targets retained in external remain active (allows disabling targets safely),
        // keeping built-in ordering and verified identity.
        let externalByID = Dictionary(uniqueKeysWithValues: external.targets.map { ($0.id, $0) })
        let downgradedTargets: [TargetRule] = builtin.targets.compactMap { base in
            guard let ext = externalByID[base.id] else { return nil }
            return TargetRule(
                id: base.id,
                adapterId: base.adapterId,
                tier: ext.tier,
                defaultChecked: ext.defaultChecked,
                alwaysShow: ext.alwaysShow,
                os: base.os,
                identity: base.identity,
                guards: Array(Set(base.guards).union(ext.guards)).sorted(),
                thresholdMB: ext.thresholdMB,
                i18n: base.i18n
            )
        }

        return RuleCatalog(schemaVersion: builtin.schemaVersion, targets: downgradedTargets)
    }
}

private extension ProcessRefreshAction {
    static var gracefulQuitReopenCompatCheck: ProcessRefreshAction { .gracefulQuitAndReopen }
}
