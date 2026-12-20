// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import ReSilkyCore

private func safeNum(_ value: Double) -> Double {
    value.isFinite ? value : 0.0
}

enum UIPayloadMapper {
    static let archDisplayString: String = {
        #if arch(arm64)
        return "Apple Silicon"
        #else
        return "Intel"
        #endif
    }()

    static func sanitizeCleanMachineName(_ raw: String) -> String {
        let stripped = raw
            .replacingOccurrences(of: " (Apple Silicon)", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? "Mac" : stripped
    }

    static func urlRouteDict(
        kind: String,
        tab: String,
        subtab: String?,
        presetSafe: Bool,
        targetIDs: [String],
        focusTargetID: String?,
        strippedUnsafeParams: [String],
        source: String,
        isExternalPreselection: Bool = false,
        hadExplicitTargets: Bool = false,
        externalOriginTargetIDs: [String] = [],
        externalPreselectionExpired: Bool = false,
        nativeSelectionEpoch: UInt64? = nil,
        appliedClientSelectionRev: UInt64? = nil
    ) -> [String: Any] {
        var d: [String: Any] = [
            "kind": kind,
            "tab": tab,
            "presetSafe": presetSafe,
            "targetIDs": targetIDs,
            "strippedUnsafeParams": strippedUnsafeParams,
            "source": source,
            "isExternalPreselection": isExternalPreselection,
            "hadExplicitTargets": hadExplicitTargets,
            "externalOriginTargetIDs": externalOriginTargetIDs,
            "externalPreselectionExpired": externalPreselectionExpired
        ]
        if let nativeSelectionEpoch { d["nativeSelectionEpoch"] = NSNumber(value: nativeSelectionEpoch) }
        if let appliedClientSelectionRev { d["appliedClientSelectionRev"] = NSNumber(value: appliedClientSelectionRev) }
        if let subtab { d["subtab"] = subtab }
        if let focusTargetID { d["focusTargetID"] = focusTargetID }
        return d
    }

    @MainActor
    static func mapSnapshotDict(
        _ snap: SystemSnapshot,
        ruleLoadResult: RuleLoadResult,
        preferencesDict: [String: Any],
        ledgerDict: [String: Any],
        isStalePreInjected: Bool = false,
        selectionState: SessionSelectionSnapshot? = nil,
        nativeSelectionEpoch: UInt64? = nil,
        appliedClientSelectionRev: UInt64? = nil
    ) -> [String: Any] {
        let appVersion = (Bundle.main.object(forInfoDictionaryKey: "ReSilkyDisplayVersion") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? "1.0.0"
        var d: [String: Any] = [
            "appVersion": appVersion,
            "builtinRuleCount": ruleLoadResult.catalog.targets.count,
            "isStalePreInjected": isStalePreInjected,
            "ruleLoadSource": ruleLoadResult.source.rawValue,
            "preferences": preferencesDict,
            "ledger": ledgerDict,
            "snapshot": mapSnapshotOnlyDict(snap, forceDisableExecute: isStalePreInjected)
        ]
        if let selectionState {
            d["resolvedTier1SelectedIDs"] = selectionState.resolved.selectedTargetIDs
            d["isExternalPreselection"] = selectionState.isExternalActive
            d["externalOriginTargetIDs"] = selectionState.externalOriginTargetIDs
            d["externalPreselectionExpired"] = selectionState.externalExpired
        }
        if let nativeSelectionEpoch { d["nativeSelectionEpoch"] = NSNumber(value: nativeSelectionEpoch) }
        if let appliedClientSelectionRev { d["appliedClientSelectionRev"] = NSNumber(value: appliedClientSelectionRev) }
        if let reason = ruleLoadResult.rejectionReason {
            d["ruleRejectionReason"] = reason
        }
        return d
    }

    private static func i18nDict(_ e: RuleI18nEntry) -> [String: String] {
        ["name": e.name, "subtitle": e.subtitle, "impactNote": e.impactNote]
    }

    @MainActor
    static func mapSnapshotOnlyDict(_ snap: SystemSnapshot, forceDisableExecute: Bool = false) -> [String: Any] {
        let formatter = ISO8601DateFormatter()
        let metrics = snap.availability.metrics
        let resolver = AppIconResolver.shared

        let targets: [[String: Any]] = snap.targets.compactMap { t in
            guard t.alwaysShow || t.installed || t.running else { return nil }
            let allowNative = VisualIconClassifier.shouldAttemptNativeAppIcon(
                targetID: t.id,
                bundleURL: t.boundBundleURL
            )
            let resolved = resolver.resolve(bundleURL: t.boundBundleURL, allowNativeIcon: allowNative)
            let fallback = VisualIconClassifier.classifyTarget(
                id: t.id,
                bundleIdentifier: t.bundleIdentifier,
                displayName: t.i18nEn.name.isEmpty ? t.i18nZh.name : t.i18nEn.name,
                appCategoryType: resolved.appCategoryType
            )
            let autoLockOnTier1 = (t.tier != .safe && t.tier != .repair)
                && HardcodedProtectionPolicy.shouldAutoLockWhenPromotedToTier1(
                    bundleIdentifier: t.bundleIdentifier,
                    displayName: t.i18nEn.name.isEmpty ? t.i18nZh.name : t.i18nEn.name,
                    appCategoryType: resolved.appCategoryType
                )
            var d: [String: Any] = [
                "id": t.id,
                "tier": t.tier.rawValue,
                "sourceKind": t.sourceKind.rawValue,
                "hasDedicatedGuardrail": t.hasDedicatedGuardrail,
                "defaultChecked": t.defaultChecked,
                "alwaysShow": t.alwaysShow,
                "installed": t.installed,
                "running": t.running,
                "rssMiB": safeNum(t.rssMiB),
                "processCount": t.processCount,
                "hasMultiCopyConflict": t.hasMultiCopyConflict,
                "iconSpec": fallback.encodedSpec,
                "i18nZh": i18nDict(t.i18nZh),
                "i18nZhHant": i18nDict(t.i18nZhHant),
                "i18nEn": i18nDict(t.i18nEn)
            ]
            if autoLockOnTier1 { d["autoLockOnTier1"] = true }
            if let bid = t.bundleIdentifier { d["bundleIdentifier"] = bid }
            if let hint = t.bundlePathHint { d["bundlePathHint"] = hint }
            if let elapsed = t.maxElapsedSeconds { d["maxElapsedSeconds"] = elapsed }
            if let uri = resolved.iconDataURI { d["iconDataURI"] = uri }
            return d
        }

        let protected: [[String: Any]] = snap.protected.map { p in
            let fallback = VisualIconClassifier.classifyProtected(id: p.id)
            return [
                "id": p.id,
                "name": p.name,
                "reason": p.reason,
                "rssMiB": safeNum(p.rssMiB),
                "processCount": p.processCount,
                "protectionLevel": p.protectionLevel.rawValue,
                "iconSpec": fallback.encodedSpec
            ]
        }

        let clues: [[String: Any]] = snap.clues.map { c in
            var item: [String: Any] = [
                "category": c.category.rawValue
            ]
            if let pname = c.processName { item["processName"] = pname }
            if let pid = c.pid { item["pid"] = Int(pid) }
            if let v1 = c.primaryValue { item["v1"] = safeNum(v1) }
            if let v2 = c.secondaryValue { item["v2"] = safeNum(v2) }
            return item
        }

        let bytesPerMiB: Double = 1_048_576.0
        let bytesPerGiB: Double = 1_073_741_824.0
        let memGB: Double
        let swapUsed: Double
        let swapTotal: Double
        if let metrics {
            let rawGB = Double(metrics.physicalMemoryBytes) / bytesPerGiB
            memGB = (rawGB * 10.0).rounded() / 10.0
            let rawSwapUsed = Double(metrics.swapUsedBytes) / bytesPerMiB
            swapUsed = (rawSwapUsed * 10.0).rounded() / 10.0
            let rawSwapTotal = Double(metrics.swapTotalBytes) / bytesPerMiB
            swapTotal = (rawSwapTotal * 10.0).rounded() / 10.0
        } else {
            memGB = 0.0
            swapUsed = 0.0
            swapTotal = 0.0
        }
        let rawMachine = metrics?.hardwareModelName ?? "Mac"

        var d: [String: Any] = [
            "snapshotID": NSNumber(value: forceDisableExecute ? UInt64(0) : snap.snapshotID),
            "capturedAt": formatter.string(from: snap.capturedAt),
            "windowGeneration": NSNumber(value: snap.windowGeneration),
            "available": snap.availability.isAvailable,
            "canExecute": forceDisableExecute ? false : snap.canExecute,
            "displayMachineName": rawMachine,
            "cleanMachineName": sanitizeCleanMachineName(rawMachine),
            "archLabel": archDisplayString,
            "osVersion": metrics?.osVersion ?? "--",
            "uptimeSeconds": metrics?.uptimeSeconds ?? 0,
            "cpuCores": metrics?.cpuCores ?? 0,
            "physicalMemoryGB": safeNum(memGB),
            "memoryFreePercent": metrics?.memoryFreePercent ?? 0,
            "swapUsedMiB": safeNum(swapUsed),
            "swapTotalMiB": safeNum(swapTotal),
            "load1m": safeNum(metrics?.load1m ?? 0.0),
            "load5m": safeNum(metrics?.load5m ?? 0.0),
            "load15m": safeNum(metrics?.load15m ?? 0.0),
            "windowServerCPUPercent": safeNum(metrics?.windowServerCPUPercent ?? 0.0),
            "windowServerRSSMiB": safeNum(metrics?.windowServerRSSMiB ?? 0.0),
            "totalProcessCount": metrics?.totalProcessCount ?? 0,
            "healthLabel": snap.healthLabel,
            "targets": targets,
            "protected": protected,
            "clues": clues
        ]
        if let reason = snap.availability.unavailableReason { d["unavailableReason"] = reason }
        if let score = snap.healthScore { d["healthScore"] = score }
        return d
    }

    static func mapStepDict(_ step: StepExecutionResult) -> [String: Any] {
        let outcomeKind: String
        var skipReason: String?
        var failureKind: String?
        var hasRecovery = false
        var canUndoReopen = false

        switch step.outcome {
        case .notRequested:
            outcomeKind = "notRequested"
        case .skipped(let reason):
            outcomeKind = "skipped"
            skipReason = reason.rawValue
        case .quitConfirmedAndReopened:
            outcomeKind = "quitConfirmedAndReopened"
        case .quitConfirmedOnly:
            outcomeKind = "quitConfirmedOnly"
            canUndoReopen = true
        case .exitedAwaitingDemand:
            outcomeKind = "exitedAwaitingDemand"
        case .failedOrUnconfirmed(let reason):
            outcomeKind = "failedOrUnconfirmed"
            switch reason {
            case .quitDeclinedOrTimedOut:
                failureKind = "quitDeclinedOrTimedOut"
            case .exitTimedOut:
                failureKind = "exitTimedOut"
            case .signalFailed(let code):
                failureKind = "signalFailed(\(code))"
            case .reopenFailed(let recoveryURL):
                failureKind = "reopenFailed"
                hasRecovery = (recoveryURL != nil)
            case .snapshotUnavailable:
                failureKind = "snapshotUnavailable"
            }
        }

        var d: [String: Any] = [
            "targetID": step.targetID,
            "instanceKey": step.instanceKey,
            "outcomeKind": outcomeKind,
            "hasRecoveryAction": hasRecovery,
            "canUndoReopen": canUndoReopen,
            "message": step.message
        ]
        if let skipReason { d["skipReason"] = skipReason }
        if let failureKind { d["failureKind"] = failureKind }
        if let before = step.beforeRSSMiB { d["beforeRSSMiB"] = safeNum(before) }
        if let after = step.afterRSSMiB { d["afterRSSMiB"] = safeNum(after) }
        if step.outcome.isActionExecutedAndObserved,
           let before = step.beforeRSSMiB,
           let after = step.afterRSSMiB {
            d["deltaRSSMiB"] = safeNum(((after - before) * 10).rounded() / 10)
        }
        return d
    }

    static func mapProgressDict(_ event: ExecutionProgressEvent) -> [String: Any] {
        var d: [String: Any] = [
            "phase": event.phase,
            "targetID": event.targetID,
            "message": event.message,
            "level": event.level
        ]
        if let step = event.step {
            d["step"] = mapStepDict(step)
        }
        return d
    }

    static func mapExecutionDoneDict(
        windowGeneration: UInt64,
        mode: String,
        report: ExecutionReport,
        orderedTargetIDs: [String],
        durationSeconds: Double,
        ledgerDict: [String: Any],
        afterSnapshotDict: [String: Any],
        selectionState: SessionSelectionSnapshot? = nil,
        nativeSelectionEpoch: UInt64? = nil,
        appliedClientSelectionRev: UInt64? = nil
    ) -> [String: Any] {
        let targetSteps = ResultReducer.summarizeByTarget(
            steps: report.steps,
            orderedTargetIDs: orderedTargetIDs
        ).map(mapStepDict)
        var d: [String: Any] = [
            "windowGeneration": NSNumber(value: windowGeneration),
            "mode": mode,
            "completedCount": report.summary.completedCount,
            "skippedCount": report.summary.skippedCount,
            "failedCount": report.summary.failedCount,
            "comparableInstanceCount": report.summary.comparableInstanceCount,
            "hasComparableResult": report.summary.hasComparableResult,
            "headline": report.summary.headline,
            "durationSeconds": safeNum(durationSeconds),
            "steps": report.steps.map(mapStepDict),
            "targetSteps": targetSteps,
            "ledger": ledgerDict,
            "afterSnapshot": afterSnapshotDict
        ]
        if let selectionState {
            d["resolvedTier1SelectedIDs"] = selectionState.resolved.selectedTargetIDs
            d["isExternalPreselection"] = selectionState.isExternalActive
            d["externalOriginTargetIDs"] = selectionState.externalOriginTargetIDs
            d["externalPreselectionExpired"] = selectionState.externalExpired
        }
        if let nativeSelectionEpoch { d["nativeSelectionEpoch"] = NSNumber(value: nativeSelectionEpoch) }
        if let appliedClientSelectionRev { d["appliedClientSelectionRev"] = NSNumber(value: appliedClientSelectionRev) }
        if let rejected = report.rejectedReason?.rawValue { d["rejectedReason"] = rejected }
        if let before = report.summary.beforeRSSMiB { d["beforeRSSMiB"] = safeNum(before) }
        if let after = report.summary.afterRSSMiB { d["afterRSSMiB"] = safeNum(after) }
        if let delta = report.summary.deltaRSSMiB { d["deltaRSSMiB"] = safeNum(delta) }
        return d
    }

    static func encodeSafePreloadScript(payloadDict: [String: Any]) -> String? {
        var stale = payloadDict
        stale["isStalePreInjected"] = true
        if var snap = stale["snapshot"] as? [String: Any] {
            snap["canExecute"] = false
            snap["snapshotID"] = NSNumber(value: UInt64(0))
            stale["snapshot"] = snap
        }
        guard JSONSerialization.isValidJSONObject(stale),
              let data = try? JSONSerialization.data(withJSONObject: stale),
              var json = String(data: data, encoding: .utf8) else {
            return nil
        }
        json = json
            .replacingOccurrences(of: "&", with: "\\u0026")
            .replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: ">", with: "\\u003e")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return "window.__RESILKY_PRELOAD__ = \(json);"
    }
}
