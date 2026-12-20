// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public struct TargetSelectionPreferences: Sendable, Equatable {
    public var rememberSelection: Bool
    public var includeDockInDefaultSafe: Bool
    public var hasSavedSelection: Bool
    public var savedSelectedTargetIDs: Set<String>
    public var explicitIncludedTargetIDs: Set<String>
    public var explicitExcludedTargetIDs: Set<String>
    public var tier1CustomKeys: Set<String>
    public var tier1ExcludedBuiltinIDs: Set<String>
    public var ignoredBundleIDs: Set<String>
    public var tier1BatchActions: [String: String]
    public var disabledRuleIDs: Set<String>

    public init(
        rememberSelection: Bool = true,
        includeDockInDefaultSafe: Bool = true,
        hasSavedSelection: Bool = false,
        savedSelectedTargetIDs: Set<String> = [],
        explicitIncludedTargetIDs: Set<String> = [],
        explicitExcludedTargetIDs: Set<String> = [],
        tier1CustomKeys: Set<String> = [],
        tier1ExcludedBuiltinIDs: Set<String> = [],
        ignoredBundleIDs: Set<String> = [],
        tier1BatchActions: [String: String] = [:],
        disabledRuleIDs: Set<String> = []
    ) {
        self.rememberSelection = rememberSelection
        self.includeDockInDefaultSafe = includeDockInDefaultSafe
        self.hasSavedSelection = hasSavedSelection
        self.savedSelectedTargetIDs = savedSelectedTargetIDs
        self.explicitIncludedTargetIDs = explicitIncludedTargetIDs
        self.explicitExcludedTargetIDs = explicitExcludedTargetIDs
        self.tier1CustomKeys = tier1CustomKeys
        self.tier1ExcludedBuiltinIDs = tier1ExcludedBuiltinIDs
        self.ignoredBundleIDs = ignoredBundleIDs
        self.tier1BatchActions = tier1BatchActions
        self.disabledRuleIDs = disabledRuleIDs
    }
}

public struct ResolvedTier1Selection: Sendable, Equatable {
    public let eligibleTargetIDs: [String]
    public let selectedTargetIDs: [String]
    public let selectedTotalRSSMiB: Double
    public let batchActionOverrides: [String: String]

    public init(
        eligibleTargetIDs: [String],
        selectedTargetIDs: [String],
        selectedTotalRSSMiB: Double,
        batchActionOverrides: [String: String]
    ) {
        self.eligibleTargetIDs = eligibleTargetIDs
        self.selectedTargetIDs = selectedTargetIDs
        self.selectedTotalRSSMiB = selectedTotalRSSMiB
        self.batchActionOverrides = batchActionOverrides
    }
}

public struct ResolvedExternalPreselection: Sendable, Equatable {
    public let selectedTargetIDs: [String]
    public let focusedTargetID: String?
    public let skippedDisabledOrUnavailableIDs: [String]

    public init(
        selectedTargetIDs: [String],
        focusedTargetID: String?,
        skippedDisabledOrUnavailableIDs: [String]
    ) {
        self.selectedTargetIDs = selectedTargetIDs
        self.focusedTargetID = focusedTargetID
        self.skippedDisabledOrUnavailableIDs = skippedDisabledOrUnavailableIDs
    }
}

public struct ExternalPreselectionState: Sendable, Equatable {
    public static let defaultMaxAgeSeconds: TimeInterval = 300.0

    public let id: UInt64
    public let windowGeneration: UInt64
    public let originTargetIDs: Set<String>
    public var selectedTargetIDs: Set<String>
    public let source: String
    public let createdAt: Date
    public let maxAgeSeconds: TimeInterval

    public init(
        id: UInt64 = 1,
        windowGeneration: UInt64,
        originTargetIDs: Set<String>,
        selectedTargetIDs: Set<String>? = nil,
        source: String,
        createdAt: Date,
        maxAgeSeconds: TimeInterval = ExternalPreselectionState.defaultMaxAgeSeconds
    ) {
        self.id = id
        self.windowGeneration = windowGeneration
        self.originTargetIDs = originTargetIDs
        self.selectedTargetIDs = (selectedTargetIDs ?? originTargetIDs).intersection(originTargetIDs)
        self.source = source
        self.createdAt = createdAt
        self.maxAgeSeconds = maxAgeSeconds
    }

    public func isValidForWindow(generation: UInt64) -> Bool {
        windowGeneration == generation
    }

    public func isExpired(at now: Date) -> Bool {
        let age = now.timeIntervalSince(createdAt)
        return !age.isFinite || age < 0 || age > maxAgeSeconds
    }

    public func isActive(forWindowGeneration generation: UInt64, at now: Date) -> Bool {
        isValidForWindow(generation: generation) && !isExpired(at: now)
    }

    public func requiresConfirmation(forWindowGeneration generation: UInt64) -> Bool {
        isValidForWindow(generation: generation)
    }

    public func requiresConfirmation(forWindowGeneration generation: UInt64, at now: Date) -> Bool {
        isActive(forWindowGeneration: generation, at: now)
    }

    public mutating func updateSelection(from proposedIDs: Set<String>) {
        // Users may narrow an external preselection, never widen it into unrequested targets
        selectedTargetIDs = proposedIDs.intersection(originTargetIDs)
    }
}

public enum BatchSubmissionValidation: Sendable, Equatable {
    case accepted([String])
    case rejected(invalidIDs: [String])
}

public struct SessionSelectionSnapshot: Sendable, Equatable {
    public let resolved: ResolvedTier1Selection
    public let isExternalActive: Bool
    public let externalOriginTargetIDs: [String]
    public let externalExpired: Bool

    public init(
        resolved: ResolvedTier1Selection,
        isExternalActive: Bool,
        externalOriginTargetIDs: [String],
        externalExpired: Bool
    ) {
        self.resolved = resolved
        self.isExternalActive = isExternalActive
        self.externalOriginTargetIDs = externalOriginTargetIDs
        self.externalExpired = externalExpired
    }
}

public enum BatchExecutionGateDecision: Sendable, Equatable {
    case allowed(ids: [String], requiresConfirmation: Bool, authoritativeOverrides: [String: String])
    case rejectedExpiredExternal
    case rejectedSelectionMismatch(invalidIDs: [String])
    case rejectedEmptySelection
}

public enum BatchStartValidation: Sendable, Equatable {
    case allowed
    case rejectedExpiredExternal
    case rejectedSupersededExternal
}

public struct SessionSelectionState: Sendable, Equatable {
    private struct NormalSessionBackup: Sendable, Equatable {
        let initialized: Bool
        var selectedIDs: Set<String>
    }

    private var preselectionIDCounter: UInt64 = 0
    private var externalExpiredWindowGeneration: UInt64?
    private var preExternalSessionBackup: NormalSessionBackup?

    public private(set) var nativeSelectionEpoch: UInt64 = 0
    public private(set) var sessionInitialized: Bool = false
    public private(set) var sessionSelectedTargetIDs: Set<String> = []
    public private(set) var externalPreselection: ExternalPreselectionState?
    public var externalPreselectionExpired: Bool { externalExpiredWindowGeneration != nil }

    public init() {}

    public func isExternalExpired(forGeneration generation: UInt64) -> Bool {
        externalExpiredWindowGeneration == generation
    }

    @discardableResult
    public mutating func expireExternalIfNeeded(forGeneration generation: UInt64, at now: Date) -> Bool {
        if let expGen = externalExpiredWindowGeneration, expGen < generation {
            externalExpiredWindowGeneration = nil
        }
        guard let ext = externalPreselection else { return false }
        if !ext.isValidForWindow(generation: generation) {
            externalPreselection = nil
            preExternalSessionBackup = nil
            return false
        }
        guard ext.isExpired(at: now) else { return false }
        externalPreselection = nil
        externalExpiredWindowGeneration = ext.windowGeneration
        sessionInitialized = true
        sessionSelectedTargetIDs = []
        nativeSelectionEpoch &+= 1
        return true
    }

    public mutating func activeExternal(forGeneration generation: UInt64, at now: Date) -> ExternalPreselectionState? {
        _ = expireExternalIfNeeded(forGeneration: generation, at: now)
        guard let ext = externalPreselection, ext.isActive(forWindowGeneration: generation, at: now) else {
            return nil
        }
        return ext
    }

    @discardableResult
    public mutating func applyExternalPreselection(
        windowGeneration: UInt64,
        resolved: ResolvedExternalPreselection,
        source: String,
        at now: Date,
        maxAgeSeconds: TimeInterval = ExternalPreselectionState.defaultMaxAgeSeconds
    ) -> ExternalPreselectionState {
        // Save the normal session snapshot only on the normal -> external transition
        // so consecutive links do not overwrite the user's prior normal selection.
        if externalPreselection == nil && !isExternalExpired(forGeneration: windowGeneration) {
            preExternalSessionBackup = NormalSessionBackup(
                initialized: sessionInitialized,
                selectedIDs: sessionSelectedTargetIDs
            )
        }
        preselectionIDCounter &+= 1
        if preselectionIDCounter == 0 { preselectionIDCounter = 1 }
        // Keep external preselection active even when resolved.selectedTargetIDs is empty
        // so refreshes and Menu Bar stay at 0 instead of silently falling back to normal defaults.
        let allowed = Set(resolved.selectedTargetIDs)
        let state = ExternalPreselectionState(
            id: preselectionIDCounter,
            windowGeneration: windowGeneration,
            originTargetIDs: allowed,
            selectedTargetIDs: allowed,
            source: source,
            createdAt: now,
            maxAgeSeconds: maxAgeSeconds
        )
        externalPreselection = state
        externalExpiredWindowGeneration = nil
        nativeSelectionEpoch &+= 1
        return state
    }

    public mutating func clearExternalToNormalSelection() {
        externalPreselection = nil
        externalExpiredWindowGeneration = nil
        if let backup = preExternalSessionBackup {
            sessionInitialized = backup.initialized
            sessionSelectedTargetIDs = backup.selectedIDs
            preExternalSessionBackup = nil
        } else {
            sessionInitialized = false
            sessionSelectedTargetIDs = []
        }
        nativeSelectionEpoch &+= 1
    }

    public mutating func validateExternalBeforeStart(
        expectedPreselectionID: UInt64?,
        generation: UInt64,
        at now: Date
    ) -> BatchStartValidation {
        let didExpire = expireExternalIfNeeded(forGeneration: generation, at: now)
        if let expectedID = expectedPreselectionID {
            if didExpire || isExternalExpired(forGeneration: generation) {
                return .rejectedExpiredExternal
            }
            guard let ext = externalPreselection,
                  ext.isActive(forWindowGeneration: generation, at: now),
                  ext.id == expectedID else {
                return .rejectedSupersededExternal
            }
            return .allowed
        }
        if didExpire || isExternalExpired(forGeneration: generation) || activeExternal(forGeneration: generation, at: now) != nil {
            return .rejectedSupersededExternal
        }
        return .allowed
    }

    @discardableResult
    public mutating func consumeExternalOnBatchExecutionStart(
        generation: UInt64,
        expectedPreselectionID: UInt64?
    ) -> Bool {
        guard let expectedID = expectedPreselectionID,
              let ext = externalPreselection,
              ext.windowGeneration == generation,
              ext.id == expectedID else {
            return false
        }
        externalPreselection = nil
        externalExpiredWindowGeneration = nil
        preExternalSessionBackup = nil
        nativeSelectionEpoch &+= 1
        return true
    }

    public mutating func handleWindowClosed(generation: UInt64) {
        var cleared = false
        if let ext = externalPreselection, ext.windowGeneration <= generation {
            externalPreselection = nil
            cleared = true
        }
        if let expGen = externalExpiredWindowGeneration, expGen <= generation {
            externalExpiredWindowGeneration = nil
            sessionInitialized = false
            sessionSelectedTargetIDs = []
            cleared = true
        }
        if cleared {
            preExternalSessionBackup = nil
            nativeSelectionEpoch &+= 1
        }
    }

    public mutating func resetAll() {
        externalPreselection = nil
        externalExpiredWindowGeneration = nil
        preExternalSessionBackup = nil
        sessionInitialized = false
        sessionSelectedTargetIDs = []
        nativeSelectionEpoch &+= 1
    }

    public mutating func handleDockPreferenceChange(
        oldIncludeDock: Bool,
        newIncludeDock: Bool,
        generation: UInt64,
        at now: Date
    ) {
        if !newIncludeDock {
            sessionSelectedTargetIDs.remove("dock")
            if var backup = preExternalSessionBackup {
                backup.selectedIDs.remove("dock")
                preExternalSessionBackup = backup
            }
            if var ext = externalPreselection {
                ext.selectedTargetIDs.remove("dock")
                externalPreselection = ext
            }
        } else if !oldIncludeDock {
            if activeExternal(forGeneration: generation, at: now) == nil,
               !isExternalExpired(forGeneration: generation),
               sessionInitialized {
                sessionSelectedTargetIDs.insert("dock")
            } else if var backup = preExternalSessionBackup, backup.initialized {
                backup.selectedIDs.insert("dock")
                preExternalSessionBackup = backup
            }
        }
    }

    public mutating func shouldAcceptDockPreferenceWrite(
        generation: UInt64,
        rememberSelection: Bool,
        preferenceOrigin: String?,
        at now: Date
    ) -> Bool {
        if preferenceOrigin == "settings" {
            return true
        }
        if activeExternal(forGeneration: generation, at: now) != nil || isExternalExpired(forGeneration: generation) {
            return false
        }
        return rememberSelection
    }

    public mutating func effectiveSelection(
        targets: [TargetSnapshot],
        preferences: TargetSelectionPreferences,
        generation: UInt64,
        at now: Date
    ) -> SessionSelectionSnapshot {
        if var ext = activeExternal(forGeneration: generation, at: now) {
            let reconciled = TargetSelectionResolver.reconcileExternalSelection(
                currentSelectedIDs: ext.selectedTargetIDs.intersection(ext.originTargetIDs),
                targets: targets,
                preferences: preferences
            )
            ext.selectedTargetIDs = Set(reconciled.selectedTargetIDs)
            externalPreselection = ext
            return SessionSelectionSnapshot(
                resolved: reconciled,
                isExternalActive: true,
                externalOriginTargetIDs: ext.originTargetIDs.sorted(),
                externalExpired: false
            )
        }
        if isExternalExpired(forGeneration: generation) {
            let reconciled = TargetSelectionResolver.reconcileSessionSelection(
                initialized: true,
                currentSelectedIDs: sessionSelectedTargetIDs,
                targets: targets,
                preferences: preferences
            )
            sessionSelectedTargetIDs = Set(reconciled.selectedTargetIDs)
            return SessionSelectionSnapshot(
                resolved: reconciled,
                isExternalActive: false,
                externalOriginTargetIDs: [],
                externalExpired: true
            )
        }
        let reconciled = TargetSelectionResolver.reconcileSessionSelection(
            initialized: sessionInitialized,
            currentSelectedIDs: sessionSelectedTargetIDs,
            targets: targets,
            preferences: preferences
        )
        sessionInitialized = true
        sessionSelectedTargetIDs = Set(reconciled.selectedTargetIDs)
        return SessionSelectionSnapshot(
            resolved: reconciled,
            isExternalActive: false,
            externalOriginTargetIDs: [],
            externalExpired: false
        )
    }

    public mutating func syncFromClient(
        ids: [String],
        isExternal: Bool,
        targets: [TargetSnapshot]?,
        preferences: TargetSelectionPreferences,
        generation: UInt64,
        at now: Date
    ) {
        if var ext = activeExternal(forGeneration: generation, at: now) {
            let narrowed = Set(ids).intersection(ext.originTargetIDs)
            if let targets {
                let reconciled = TargetSelectionResolver.reconcileExternalSelection(
                    currentSelectedIDs: narrowed,
                    targets: targets,
                    preferences: preferences
                )
                ext.selectedTargetIDs = Set(reconciled.selectedTargetIDs)
            } else {
                ext.updateSelection(from: narrowed)
            }
            externalPreselection = ext
            return
        }
        // Ignore stale external sync payloads once external preselection has expired or cleared
        guard !isExternal else { return }
        let proposed = Set(ids)
        if let targets {
            let reconciled = TargetSelectionResolver.reconcileSessionSelection(
                initialized: true,
                currentSelectedIDs: proposed,
                targets: targets,
                preferences: preferences
            )
            if isExternalExpired(forGeneration: generation) {
                guard !reconciled.selectedTargetIDs.isEmpty else {
                    sessionInitialized = true
                    sessionSelectedTargetIDs = []
                    return
                }
                externalExpiredWindowGeneration = nil
                preExternalSessionBackup = nil
                nativeSelectionEpoch &+= 1
            }
            sessionInitialized = true
            sessionSelectedTargetIDs = Set(reconciled.selectedTargetIDs)
        } else {
            if isExternalExpired(forGeneration: generation) {
                guard !proposed.isEmpty else { return }
                externalExpiredWindowGeneration = nil
                preExternalSessionBackup = nil
                nativeSelectionEpoch &+= 1
            }
            sessionInitialized = true
            sessionSelectedTargetIDs = proposed
        }
    }

    public mutating func validateBatchSubmission(
        ids: [String],
        fromExternalFlag: Bool,
        targets: [TargetSnapshot],
        preferences: TargetSelectionPreferences,
        generation: UInt64,
        at now: Date
    ) -> BatchExecutionGateDecision {
        let didExpire = expireExternalIfNeeded(forGeneration: generation, at: now)
        if didExpire {
            return .rejectedExpiredExternal
        }
        if isExternalExpired(forGeneration: generation) && sessionSelectedTargetIDs.isEmpty {
            return .rejectedExpiredExternal
        }
        let state = effectiveSelection(
            targets: targets,
            preferences: preferences,
            generation: generation,
            at: now
        )
        let authorized = Set(state.resolved.selectedTargetIDs)
        if ids.isEmpty || authorized.isEmpty {
            return ids.isEmpty ? .rejectedEmptySelection : .rejectedSelectionMismatch(invalidIDs: ids)
        }
        switch TargetSelectionResolver.validateBatchSubmission(
            ids: ids,
            authorizedSelectedIDs: authorized,
            targets: targets,
            preferences: preferences
        ) {
        case .accepted(let validIDs):
            let mustConfirm = fromExternalFlag || state.isExternalActive
            return .allowed(
                ids: validIDs,
                requiresConfirmation: mustConfirm,
                authoritativeOverrides: state.resolved.batchActionOverrides
            )
        case .rejected(let invalidIDs):
            return .rejectedSelectionMismatch(invalidIDs: invalidIDs)
        }
    }
}

public enum TargetSelectionResolver {
    public static func targetKey(for target: TargetSnapshot) -> String {
        if target.hasMultiCopyConflict {
            return target.id
        }
        if let bid = target.bundleIdentifier, !bid.isEmpty {
            return bid
        }
        return target.id
    }

    public static func isIgnored(_ target: TargetSnapshot, preferences: TargetSelectionPreferences) -> Bool {
        preferences.ignoredBundleIDs.contains(targetKey(for: target))
    }

    public static func isDisabled(_ target: TargetSnapshot, preferences: TargetSelectionPreferences) -> Bool {
        if preferences.disabledRuleIDs.isEmpty { return false }
        if preferences.disabledRuleIDs.contains(target.id) { return true }
        if let bid = target.bundleIdentifier, preferences.disabledRuleIDs.contains(bid) { return true }
        return false
    }

    public static func isInTier1(_ target: TargetSnapshot, preferences: TargetSelectionPreferences) -> Bool {
        guard target.tier != .repair else { return false }
        guard !target.hasMultiCopyConflict else { return false }
        guard !isDisabled(target, preferences: preferences) else { return false }
        guard !isIgnored(target, preferences: preferences) else { return false }
        if target.tier == .safe {
            return !preferences.tier1ExcludedBuiltinIDs.contains(target.id)
        }
        return preferences.tier1CustomKeys.contains(targetKey(for: target))
    }

    public static func isEligibleForBatch(_ target: TargetSnapshot, preferences: TargetSelectionPreferences) -> Bool {
        guard isInTier1(target, preferences: preferences), target.running else {
            return false
        }
        if target.id == "dock" && !preferences.includeDockInDefaultSafe {
            return false
        }
        return true
    }

    public static func isDefaultCheckedInTier1(
        _ target: TargetSnapshot,
        preferences: TargetSelectionPreferences
    ) -> Bool {
        guard isEligibleForBatch(target, preferences: preferences) else {
            return false
        }
        if target.tier == .safe {
            return target.defaultChecked
        }
        return true
    }

    public static func resolveTier1Selection(
        targets: [TargetSnapshot],
        preferences: TargetSelectionPreferences
    ) -> ResolvedTier1Selection {
        var eligibleIDs: [String] = []
        var selectedIDs: [String] = []
        var totalRSS = 0.0
        var overrides: [String: String] = [:]

        let useRemember = preferences.rememberSelection
        let useSaved = useRemember && preferences.hasSavedSelection
        let explicitEmptySaved = useSaved
            && preferences.savedSelectedTargetIDs.isEmpty
            && preferences.explicitIncludedTargetIDs.isEmpty

        for target in targets {
            guard isEligibleForBatch(target, preferences: preferences) else {
                continue
            }
            eligibleIDs.append(target.id)

            let shouldSelect: Bool
            if !useRemember {
                // When rememberSelection is off, never let persisted selection/explicit lists override defaults.
                shouldSelect = isDefaultCheckedInTier1(target, preferences: preferences)
            } else if explicitEmptySaved {
                shouldSelect = false
            } else if useSaved {
                let inSaved = preferences.savedSelectedTargetIDs.contains(target.id)
                let downgradedFromDefault = target.tier == .safe
                    && !target.defaultChecked
                    && !preferences.explicitIncludedTargetIDs.contains(target.id)
                shouldSelect = inSaved && !downgradedFromDefault
            } else if preferences.explicitExcludedTargetIDs.contains(target.id) {
                shouldSelect = false
            } else if preferences.explicitIncludedTargetIDs.contains(target.id) {
                shouldSelect = true
            } else {
                shouldSelect = isDefaultCheckedInTier1(target, preferences: preferences)
            }

            if shouldSelect {
                selectedIDs.append(target.id)
                totalRSS += target.rssMiB
                if target.tier != .safe {
                    let key = targetKey(for: target)
                    overrides[target.id] = (preferences.tier1BatchActions[key] == "restart") ? "restart" : "quit"
                }
            }
        }

        return ResolvedTier1Selection(
            eligibleTargetIDs: eligibleIDs,
            selectedTargetIDs: selectedIDs,
            selectedTotalRSSMiB: totalRSS,
            batchActionOverrides: overrides
        )
    }

    public static func reconcileSessionSelection(
        initialized: Bool,
        currentSelectedIDs: Set<String>,
        targets: [TargetSnapshot],
        preferences: TargetSelectionPreferences
    ) -> ResolvedTier1Selection {
        guard initialized else {
            return resolveTier1Selection(targets: targets, preferences: preferences)
        }
        var eligibleIDs: [String] = []
        var selectedIDs: [String] = []
        var totalRSS = 0.0
        var overrides: [String: String] = [:]

        for target in targets {
            guard isEligibleForBatch(target, preferences: preferences) else {
                continue
            }
            eligibleIDs.append(target.id)
            if currentSelectedIDs.contains(target.id) {
                selectedIDs.append(target.id)
                totalRSS += target.rssMiB
                if target.tier != .safe {
                    let key = targetKey(for: target)
                    overrides[target.id] = (preferences.tier1BatchActions[key] == "restart") ? "restart" : "quit"
                }
            }
        }
        return ResolvedTier1Selection(
            eligibleTargetIDs: eligibleIDs,
            selectedTargetIDs: selectedIDs,
            selectedTotalRSSMiB: totalRSS,
            batchActionOverrides: overrides
        )
    }

    public static func reconcileExternalSelection(
        currentSelectedIDs: Set<String>,
        targets: [TargetSnapshot],
        preferences: TargetSelectionPreferences
    ) -> ResolvedTier1Selection {
        // Unified eligibility rule across Main Window, Menu Bar, and submission validation:
        // Tier 2 targets are focus-only on external routes and never bypass isInTier1.
        reconcileSessionSelection(
            initialized: true,
            currentSelectedIDs: currentSelectedIDs,
            targets: targets,
            preferences: preferences
        )
    }

    public static func resolveExternalPreselection(
        targets: [TargetSnapshot],
        presetSafe: Bool,
        requestedTargetIDs: [String],
        hadExplicitTargets: Bool,
        preferences: TargetSelectionPreferences
    ) -> ResolvedExternalPreselection {
        var selected: [String] = []
        var seenSelected = Set<String>()
        var focusedTargetID: String?
        var skipped: [String] = []

        if hadExplicitTargets {
            let targetMap = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0) })
            for rawID in requestedTargetIDs {
                guard let target = targetMap[rawID] else {
                    skipped.append(rawID)
                    continue
                }
                guard target.tier != .repair,
                      target.running,
                      !target.hasMultiCopyConflict,
                      !isIgnored(target, preferences: preferences),
                      !isDisabled(target, preferences: preferences) else {
                    skipped.append(rawID)
                    continue
                }
                if target.id == "dock" && !preferences.includeDockInDefaultSafe {
                    if focusedTargetID == nil {
                        focusedTargetID = target.id
                    }
                    skipped.append(rawID)
                    continue
                }
                // Tier 2 targets (not promoted to Tier 1) are focus-only and never join batch selection.
                guard isEligibleForBatch(target, preferences: preferences) else {
                    if focusedTargetID == nil {
                        focusedTargetID = target.id
                    }
                    skipped.append(rawID)
                    continue
                }
                if seenSelected.insert(target.id).inserted {
                    selected.append(target.id)
                }
            }
            return ResolvedExternalPreselection(
                selectedTargetIDs: selected,
                focusedTargetID: focusedTargetID,
                skippedDisabledOrUnavailableIDs: skipped
            )
        }

        if presetSafe {
            for target in targets {
                guard target.tier == .safe,
                      target.defaultChecked,
                      isEligibleForBatch(target, preferences: preferences) else {
                    continue
                }
                if seenSelected.insert(target.id).inserted {
                    selected.append(target.id)
                }
            }
        }

        return ResolvedExternalPreselection(
            selectedTargetIDs: selected,
            focusedTargetID: focusedTargetID,
            skippedDisabledOrUnavailableIDs: skipped
        )
    }

    public static func sanitizeBatchSubmission(
        ids: [String],
        targets: [TargetSnapshot],
        preferences: TargetSelectionPreferences
    ) -> [String] {
        let targetMap = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0) })
        var result: [String] = []
        var seen = Set<String>()
        for id in ids {
            guard seen.insert(id).inserted else { continue }
            guard !preferences.disabledRuleIDs.contains(id) else { continue }
            guard let target = targetMap[id] else { continue }
            guard isEligibleForBatch(target, preferences: preferences) else {
                continue
            }
            result.append(id)
        }
        return result
    }

    public static func validateBatchSubmission(
        ids: [String],
        authorizedSelectedIDs: Set<String>,
        targets: [TargetSnapshot],
        preferences: TargetSelectionPreferences
    ) -> BatchSubmissionValidation {
        let targetMap = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0) })
        var accepted: [String] = []
        var invalid: [String] = []
        var seen = Set<String>()
        for id in ids {
            guard seen.insert(id).inserted else { continue }
            guard !preferences.disabledRuleIDs.contains(id),
                  let target = targetMap[id],
                  isEligibleForBatch(target, preferences: preferences),
                  authorizedSelectedIDs.contains(id) else {
                invalid.append(id)
                continue
            }
            accepted.append(id)
        }
        if !invalid.isEmpty {
            return .rejected(invalidIDs: invalid)
        }
        return .accepted(accepted)
    }

    public static func validateBatchActionOverrides(
        clientOverrides: [String: String],
        authoritativeOverrides: [String: String],
        validIDs: [String]
    ) -> Bool {
        let validSet = Set(validIDs)
        for (id, action) in clientOverrides {
            guard validSet.contains(id) else { return false }
            guard action == "quit" || action == "restart" else { return false }
            guard let expected = authoritativeOverrides[id], expected == action else { return false }
        }
        for (id, expected) in authoritativeOverrides {
            guard clientOverrides[id] == expected else { return false }
        }
        return true
    }
}
