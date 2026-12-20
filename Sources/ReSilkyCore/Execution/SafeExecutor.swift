// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public actor SafeExecutor {
    public static let planValiditySeconds: TimeInterval = 120.0
    public static let maxSnapshotAgeSeconds: TimeInterval = 120.0
    public static let maxPreActionVerificationAgeSeconds: Double = 0.25

    private let catalog: RuleCatalog
    private let processInspector: any ProcessInspecting
    private let signatureVerifier: any CodeSignatureVerifying
    private let guardrailProbe: any GuardrailProbing
    private let actionController: any ProcessActionControlling
    private let appDiscovery: any AppDiscoveryProviding
    private let sessionChecker: any SystemSessionChecking
    private let metricsCollector: any SystemMetricsCollecting
    private let clock: any ClockProviding

    private var currentWindowGeneration: UInt64 = 0
    private var snapshotIDCounter: UInt64 = 0
    private var latestSnapshotValue: SystemSnapshot?
    private var latestT0Synology: SynologyBaselineSnapshot?
    private var dynamicTargetsByID: [String: DiscoveredAppEntry] = [:]
    private var snapshotRuleInstancesByID: [String: [ProcessIdentity]] = [:]
    private var disabledRuleIDs: Set<String>
    private var recoveryIdentitiesByTargetID: [String: RecoveryIdentityRecord] = [:]
    private var pendingPlans: [UUID: ExecutionPlan] = [:]
    private var consumedPlanIDs: Set<UUID> = []
    private var isExecuting: Bool = false

    private struct RecoveryIdentityRecord {
        let targetID: String
        let bundleURL: URL
        let expectedTeamID: String?
        let requireApplePlatform: Bool
        let allowedSigningIDs: Set<String>
        let allowDynamicSignatureBinding: Bool
    }

    private struct DiscoveredAppEntry {
        let rule: TargetRule
        let bundleURL: URL
        let bundleID: String
        let displayName: String
        let protectionVerdict: ProtectionVerdict
        let totalRSSMiB: Double
        let processCount: Int
        let maxElapsedSeconds: Int?
        let mainProcess: ProcessIdentity
        let hasMultiCopyConflict: Bool
        let bundlePathHint: String?
    }

    public init(
        catalog: RuleCatalog,
        processInspector: any ProcessInspecting,
        signatureVerifier: any CodeSignatureVerifying,
        guardrailProbe: any GuardrailProbing,
        actionController: any ProcessActionControlling,
        appDiscovery: any AppDiscoveryProviding,
        sessionChecker: any SystemSessionChecking,
        metricsCollector: any SystemMetricsCollecting,
        clock: any ClockProviding = SystemClock(),
        disabledRuleIDs: Set<String> = []
    ) {
        self.catalog = catalog
        self.processInspector = processInspector
        self.signatureVerifier = signatureVerifier
        self.guardrailProbe = guardrailProbe
        self.actionController = actionController
        self.appDiscovery = appDiscovery
        self.sessionChecker = sessionChecker
        self.metricsCollector = metricsCollector
        self.clock = clock
        self.disabledRuleIDs = disabledRuleIDs
    }

    public func setDisabledRuleIDs(_ ids: Set<String>) {
        disabledRuleIDs = ids
    }

    private func isDisabledByEmergencyPolicy(rule: TargetRule) -> Bool {
        if disabledRuleIDs.isEmpty { return false }
        if disabledRuleIDs.contains(rule.id) || disabledRuleIDs.contains(rule.identity.bundleId) {
            return true
        }
        return rule.identity.allBundleIDs.contains { disabledRuleIDs.contains($0) }
    }

    public func boundBundleURL(forTargetID id: String) -> URL? {
        if let dyn = dynamicTargetsByID[id] {
            return dyn.bundleURL
        }
        if let rec = recoveryIdentitiesByTargetID[id] {
            return rec.bundleURL
        }
        return latestSnapshotValue?.targets.first(where: { $0.id == id })?.boundBundleURL
    }

    public func latestSnapshot() -> SystemSnapshot? {
        latestSnapshotValue
    }

    public func currentGeneration() -> UInt64 {
        currentWindowGeneration
    }

    public func isCurrentlyExecuting() -> Bool {
        isExecuting
    }

    public func invalidateWindowGeneration(_ generation: UInt64) {
        currentWindowGeneration = max(currentWindowGeneration, generation &+ 1)
        pendingPlans = pendingPlans.filter { $0.value.token.windowGeneration > generation }
    }

    public func captureSnapshot(windowGeneration: UInt64) -> SystemSnapshot {
        currentWindowGeneration = max(currentWindowGeneration, windowGeneration)
        snapshotIDCounter &+= 1
        if snapshotIDCounter == 0 { snapshotIDCounter = 1 }
        let assignedSnapshotID = snapshotIDCounter
        let now = clock.now()
        let session = sessionChecker.currentSessionState()

        let userProcesses: [ProcessIdentity]
        let allProcesses: [ProcessIdentity]
        do {
            let lists = try processInspector.captureProcessListsForSnapshot(uid: session.callerUID)
            userProcesses = lists.user
            allProcesses = lists.overview
        } catch {
            let snap = unavailableSnapshot(
                now: now,
                windowGeneration: windowGeneration,
                session: session,
                reason: "进程列表采集失败: \(error.localizedDescription)"
            )
            latestSnapshotValue = snap
            latestT0Synology = nil
            snapshotRuleInstancesByID = [:]
            dynamicTargetsByID = [:]
            return snap
        }

        let runtimeSamples: [Int32: ProcessRuntimeSample]
        do {
            runtimeSamples = try processInspector.captureReadOnlyRuntimeMetrics()
        } catch {
            let snap = unavailableSnapshot(
                now: now,
                windowGeneration: windowGeneration,
                session: session,
                reason: "运行时进程采样失败: \(error.localizedDescription)"
            )
            latestSnapshotValue = snap
            latestT0Synology = nil
            snapshotRuleInstancesByID = [:]
            dynamicTargetsByID = [:]
            return snap
        }
        let availability = metricsCollector.collectMetrics(from: allProcesses, runtimeSamples: runtimeSamples)
        guard case .available(let metrics) = availability else {
            let reason = availability.unavailableReason ?? "关键系统指标采集失败"
            let snap = unavailableSnapshot(
                now: now,
                windowGeneration: windowGeneration,
                session: session,
                reason: reason
            )
            latestSnapshotValue = snap
            latestT0Synology = nil
            snapshotRuleInstancesByID = [:]
            dynamicTargetsByID = [:]
            return snap
        }

        // Capture t0 Synology baseline timestamps immediately after sampling counters
        let logStat = guardrailProbe.statSynologyDaemonLog()
        let daemonSamples = processInspector.inspectSynologyDaemons(uid: session.callerUID)
        latestT0Synology = SynologyBaselineSnapshot(
            capturedAt: clock.now(),
            capturedMonotonicSeconds: clock.monotonicNow(),
            logStat: logStat,
            daemonSamples: daemonSamples
        )

        var targetSnapshots: [TargetSnapshot] = []
        var capturedRuleInstances: [String: [ProcessIdentity]] = [:]
        var coveredBundleIDs = Set<String>()
        var coveredBundleURLs = Set<URL>()

        for rule in catalog.targets {
            for bid in rule.identity.allBundleIDs {
                coveredBundleIDs.insert(bid)
            }
            let resolved = resolveTargetProcesses(
                rule: rule,
                userProcesses: userProcesses,
                preferredBundleURL: nil
            )
            capturedRuleInstances[rule.id] = resolved.snapshotCandidates
            for url in resolved.installedURLs {
                coveredBundleURLs.insert(url.standardizedFileURL)
            }
            if let bound = resolved.boundBundleURL {
                coveredBundleURLs.insert(bound.standardizedFileURL)
            }
            let totalRSS = resolved.actionable.reduce(0.0) { $0 + ($1.beforeRSSMiB ?? 0.0) }
            let installed = !resolved.installedURLs.isEmpty || !resolved.actionable.isEmpty || rule.identity.isApplePlatform
            let elapsedValues = resolved.actionable.compactMap { proc -> Int? in
                guard let sec = runtimeSamples[proc.snapshotIdentity.pid]?.elapsedSeconds else { return nil }
                return Int(sec.rounded())
            }
            targetSnapshots.append(TargetSnapshot(
                id: rule.id,
                tier: rule.tier,
                sourceKind: .verifiedRule,
                hasDedicatedGuardrail: !rule.guards.isEmpty,
                bundleIdentifier: rule.identity.bundleId,
                defaultChecked: rule.defaultChecked,
                alwaysShow: rule.alwaysShow,
                installed: installed,
                running: !resolved.actionable.isEmpty,
                rssMiB: (totalRSS * 10).rounded() / 10,
                processCount: resolved.actionable.count,
                boundBundleURL: resolved.boundBundleURL,
                hasMultiCopyConflict: resolved.conflictReason != nil,
                maxElapsedSeconds: elapsedValues.max(),
                i18nZh: rule.zhI18n,
                i18nZhHant: rule.zhHantI18n,
                i18nEn: rule.enI18n
            ))
        }

        snapshotRuleInstancesByID = capturedRuleInstances
        let discovered = discoverRunningAppBundles(
            from: userProcesses,
            runtimeSamples: runtimeSamples,
            coveredBundleIDs: coveredBundleIDs,
            coveredBundleURLs: coveredBundleURLs,
            callerUID: session.callerUID
        )
        dynamicTargetsByID = discovered.dynamicByID

        for entry in discovered.dynamicOrdered {
            let nameOnly = RuleI18nEntry(name: entry.displayName, subtitle: "", impactNote: "")
            targetSnapshots.append(TargetSnapshot(
                id: entry.rule.id,
                tier: .optional,
                sourceKind: .dynamicApp,
                hasDedicatedGuardrail: false,
                bundleIdentifier: entry.bundleID,
                defaultChecked: false,
                alwaysShow: false,
                installed: true,
                running: true,
                rssMiB: entry.totalRSSMiB,
                processCount: entry.processCount,
                boundBundleURL: entry.bundleURL,
                hasMultiCopyConflict: entry.hasMultiCopyConflict,
                bundlePathHint: entry.bundlePathHint,
                maxElapsedSeconds: entry.maxElapsedSeconds,
                i18nZh: nameOnly,
                i18nZhHant: nameOnly,
                i18nEn: nameOnly
            ))
        }

        // Read-only overview enrichment for cross-UID system processes (e.g., WindowServer / mds_stores)
        // Strictly isolated from userProcesses / targetSnapshots / preparePlan.
        var overviewForDisplay = allProcesses
        let existingPIDs = Set(allProcesses.map(\.pid))
        for sample in runtimeSamples.values where !existingPIDs.contains(sample.pid) {
            let rssBytes = UInt64(max(0.0, sample.rssMiB) * 1024.0 * 1024.0)
            let syntheticRusage = ProcessRusagePoint(
                pid: sample.pid,
                startTimeSec: 0,
                startTimeUsec: 0,
                userTimeNs: 0,
                systemTimeNs: 0,
                diskReadBytes: 0,
                diskWriteBytes: 0,
                residentBytes: rssBytes,
                physFootprintBytes: rssBytes
            )
            overviewForDisplay.append(ProcessIdentity(
                pid: sample.pid,
                ppid: 1,
                uid: sample.uid,
                startTimeSec: 0,
                startTimeUsec: 0,
                execPath: sample.executablePath,
                bundleURL: nil,
                bundleIdentifier: nil,
                signature: nil,
                rusage: syntheticRusage
            ))
        }

        let processCPUPercents = runtimeSamples.mapValues(\.cpuPercent)
        let processElapsedSeconds = runtimeSamples.mapValues(\.elapsedSeconds)

        let protectedSnapshots = buildProtectedSnapshots(from: overviewForDisplay)
        let clues = ResourceClueRadar.analyze(
            metrics: metrics,
            userProcesses: userProcesses,
            allProcesses: overviewForDisplay,
            protectedSnapshots: protectedSnapshots,
            processCPUPercents: processCPUPercents,
            processElapsedSeconds: processElapsedSeconds
        )

        let score = computeHealthScore(metrics: metrics, targets: targetSnapshots)
        let label = score >= 82 ? "丝滑流畅" : (score >= 65 ? "轻微积压" : "建议轻刷新")

        let snap = SystemSnapshot(
            snapshotID: assignedSnapshotID,
            capturedAt: now,
            windowGeneration: windowGeneration,
            sessionState: session,
            availability: availability,
            healthScore: score,
            healthLabel: label,
            targets: targetSnapshots,
            protected: protectedSnapshots,
            clues: clues,
            canExecute: true
        )
        latestSnapshotValue = snap
        return snap
    }

    public func preparePlan(
        selectedTargetIDs: [String],
        confirmedRepairTargetIDs: Set<String> = [],
        confirmedSingleAppTargetIDs: Set<String> = [],
        preferredBundleURLs: [String: URL] = [:],
        actionOverrides: [String: TargetActionOverride] = [:],
        windowGeneration: UInt64,
        sourceIsMainFrame: Bool,
        expectedSnapshotID: UInt64? = nil,
        expectedSnapshotCapturedAt: Date? = nil
    ) -> Result<ExecutionPlan, SkipReason> {
        guard sourceIsMainFrame else {
            return .failure(.nonMainFrameRejected)
        }
        guard windowGeneration == currentWindowGeneration else {
            return .failure(.staleWindowGeneration)
        }
        guard let snap = latestSnapshotValue, snap.canExecute else {
            return .failure(.invalidOrExpiredPlan)
        }
        if let expectedSnapshotID, (expectedSnapshotID == 0 || snap.snapshotID != expectedSnapshotID) {
            return .failure(.invalidOrExpiredPlan)
        }
        if let expectedSnapshotCapturedAt, snap.capturedAt != expectedSnapshotCapturedAt {
            return .failure(.invalidOrExpiredPlan)
        }
        let now = clock.now()
        let snapshotAge = now.timeIntervalSince(snap.capturedAt)
        guard snapshotAge >= 0 && snapshotAge <= Self.maxSnapshotAgeSeconds else {
            return .failure(.invalidOrExpiredPlan)
        }

        let session = sessionChecker.currentSessionState()
        guard session.callerUID > 0,
              !session.isScreenLocked,
              session == snap.sessionState else {
            return .failure(.sessionInvalidated)
        }

        guard let userProcesses = try? processInspector.listUserProcessesWithoutSignature(uid: session.callerUID) else {
            return .failure(.invalidOrExpiredPlan)
        }

        let selectedSet = Set(selectedTargetIDs)
        var orderedIDs: [String] = []
        var selections: [String: PlannedTargetGroup] = [:]

        for rule in catalog.targets where selectedSet.contains(rule.id) {
            orderedIDs.append(rule.id)

            if isDisabledByEmergencyPolicy(rule: rule) {
                selections[rule.id] = PlannedTargetGroup(
                    rule: rule,
                    processes: [],
                    conflictReason: .protectedByHardcodedPolicy
                )
                continue
            }

            if let protectedReason = HardcodedProtectionPolicy.isRuleTargetProtected(rule) {
                selections[rule.id] = PlannedTargetGroup(
                    rule: rule,
                    processes: [],
                    conflictReason: .protectedByHardcodedPolicy
                )
                _ = protectedReason
                continue
            }

            let resolved = resolveTargetProcesses(
                rule: rule,
                userProcesses: userProcesses,
                preferredBundleURL: preferredBundleURLs[rule.id],
                actionOverride: actionOverrides[rule.id],
                expectedInstances: snapshotRuleInstancesByID[rule.id] ?? []
            )
            selections[rule.id] = PlannedTargetGroup(
                rule: rule,
                processes: resolved.actionable,
                conflictReason: resolved.conflictReason
            )
        }

        for id in selectedTargetIDs where selections[id] == nil {
            if let dynEntry = dynamicTargetsByID[id] {
                orderedIDs.append(id)
                if isDisabledByEmergencyPolicy(rule: dynEntry.rule) {
                    selections[id] = PlannedTargetGroup(
                        rule: dynEntry.rule,
                        processes: [],
                        conflictReason: .protectedByHardcodedPolicy
                    )
                } else {
                    selections[id] = resolveDiscoveredTargetForPlan(
                        entry: dynEntry,
                        userProcesses: userProcesses,
                        callerUID: session.callerUID,
                        actionOverride: actionOverrides[id]
                    )
                }
            }
        }

        // Preserve unknown target IDs so executePlan reports them cleanly as skipped
        let knownIDs = Set(selections.keys)
        for id in selectedTargetIDs where !knownIDs.contains(id) {
            orderedIDs.append(id)
        }

        pendingPlans = pendingPlans.filter {
            let age = now.timeIntervalSince($0.value.token.createdAt)
            return age >= 0 && age <= Self.planValiditySeconds
        }
        if consumedPlanIDs.count > 256 {
            consumedPlanIDs.removeAll(keepingCapacity: true)
        }

        let token = PlanToken(
            windowGeneration: windowGeneration,
            createdAt: now,
            sessionState: session
        )
        let plan = ExecutionPlan(
            token: token,
            orderedTargetIDs: orderedIDs,
            targetSelections: selections,
            confirmedRepairTargetIDs: confirmedRepairTargetIDs,
            confirmedSingleAppTargetIDs: confirmedSingleAppTargetIDs,
            t0SynologySample: latestT0Synology
        )
        pendingPlans[token.id] = plan
        return .success(plan)
    }

    public func executePlan(
        tokenID: UUID,
        windowGeneration: UInt64,
        sourceIsMainFrame: Bool,
        onProgress: (@Sendable (ExecutionProgressEvent) -> Void)? = nil
    ) async -> ExecutionReport {
        guard sourceIsMainFrame else {
            return rejectedReport(planTokenID: tokenID, reason: .nonMainFrameRejected, orderedIDs: [])
        }
        guard !isExecuting else {
            return rejectedReport(planTokenID: tokenID, reason: .concurrentExecutionRejected, orderedIDs: [])
        }
        guard windowGeneration == currentWindowGeneration else {
            return rejectedReport(planTokenID: tokenID, reason: .staleWindowGeneration, orderedIDs: [])
        }
        guard !consumedPlanIDs.contains(tokenID), let plan = pendingPlans.removeValue(forKey: tokenID) else {
            return rejectedReport(planTokenID: tokenID, reason: .invalidOrExpiredPlan, orderedIDs: [])
        }

        consumedPlanIDs.insert(tokenID)

        let now = clock.now()
        guard now.timeIntervalSince(plan.token.createdAt) <= Self.planValiditySeconds,
              now.timeIntervalSince(plan.token.createdAt) >= 0,
              plan.token.windowGeneration == currentWindowGeneration else {
            return rejectedReport(planTokenID: tokenID, reason: .invalidOrExpiredPlan, orderedIDs: plan.orderedTargetIDs)
        }

        let liveSession = sessionChecker.currentSessionState()
        guard liveSession.callerUID > 0,
              !liveSession.isScreenLocked,
              liveSession == plan.token.sessionState else {
            return rejectedReport(planTokenID: tokenID, reason: .sessionInvalidated, orderedIDs: plan.orderedTargetIDs)
        }

        isExecuting = true
        defer { isExecuting = false }

        var steps: [StepExecutionResult] = []
        for targetID in plan.orderedTargetIDs {
            if plan.token.windowGeneration != currentWindowGeneration {
                steps.append(StepExecutionResult(
                    targetID: targetID,
                    instanceKey: "",
                    outcome: .skipped(.staleWindowGeneration),
                    beforeRSSMiB: nil,
                    afterRSSMiB: nil,
                    message: "窗口已关闭或代次已失效，已安全中止剩余目标"
                ))
                continue
            }
            guard let group = plan.targetSelections[targetID] else {
                let unknownStep = StepExecutionResult(
                    targetID: targetID,
                    instanceKey: "",
                    outcome: .skipped(.unknownTarget),
                    beforeRSSMiB: nil,
                    afterRSSMiB: nil,
                    message: "未知目标，已跳过"
                )
                steps.append(unknownStep)
                onProgress?(ExecutionProgressEvent(
                    phase: "done",
                    targetID: targetID,
                    message: "\(targetID)：未知目标，已跳过",
                    level: "warn",
                    step: unknownStep
                ))
                continue
            }

            let targetName = group.rule.zhI18n.name
            onProgress?(ExecutionProgressEvent(
                phase: "start",
                targetID: targetID,
                message: "正在检查与执行：\(targetName)…",
                level: "info",
                step: nil
            ))

            let groupSteps = await executeTargetGroup(
                group,
                plan: plan,
                session: liveSession
            )
            steps.append(contentsOf: groupSteps)

            if let representative = summarizeGroupStep(targetID: targetID, groupSteps: groupSteps) {
                let level: String
                switch representative.outcome {
                case .quitConfirmedAndReopened, .quitConfirmedOnly, .exitedAwaitingDemand:
                    level = "ok"
                case .skipped, .notRequested:
                    level = "warn"
                case .failedOrUnconfirmed:
                    level = "err"
                }
                onProgress?(ExecutionProgressEvent(
                    phase: "done",
                    targetID: targetID,
                    message: "\(targetName)：\(representative.message)",
                    level: level,
                    step: representative
                ))
            }
        }

        // Capture final post-execution availability check to verify RSS metrics are trustworthy
        let postAllProcs = (try? processInspector.listSystemOverviewProcesses()) ?? []
        let postAvailability = metricsCollector.collectMetrics(from: postAllProcs)
        let postUserProcsOpt: [ProcessIdentity]? = try? processInspector.listUserProcessesWithoutSignature(uid: liveSession.callerUID)

        let finalizedSteps = finalizePostRSS(
            steps: steps,
            postAvailability: postAvailability,
            postUserProcesses: postUserProcsOpt,
            plan: plan
        )
        let summary = ResultReducer.reduce(steps: finalizedSteps)
        return ExecutionReport(
            planTokenID: tokenID,
            rejectedReason: nil,
            steps: finalizedSteps,
            summary: summary
        )
    }

    private func isSessionValid(against expected: SystemSessionState) -> Bool {
        let live = sessionChecker.currentSessionState()
        return live.callerUID > 0 && !live.isScreenLocked && live == expected
    }

    private func rememberRecoveryIdentity(for planned: PlannedProcessTarget) {
        guard let url = planned.boundBundleURL?.standardizedFileURL else { return }
        recoveryIdentitiesByTargetID[planned.targetID] = RecoveryIdentityRecord(
            targetID: planned.targetID,
            bundleURL: url,
            expectedTeamID: planned.expectedTeamID,
            requireApplePlatform: planned.requireApplePlatform,
            allowedSigningIDs: planned.allowedSigningIDs,
            allowDynamicSignatureBinding: planned.allowDynamicSignatureBinding
        )
    }

    private func sigVerificationTimedOut(since startMono: Double) -> Bool {
        let elapsed = clock.monotonicNow() - startMono
        return !elapsed.isFinite || elapsed < 0 || elapsed > Self.maxPreActionVerificationAgeSeconds
    }

    public func verifyManualLaunchTarget(targetID: String, candidateURL: URL?) -> Result<URL, SkipReason> {
        let initialSession = sessionChecker.currentSessionState()
        guard initialSession.callerUID > 0, !initialSession.isScreenLocked else {
            return .failure(.sessionInvalidated)
        }
        let recorded = recoveryIdentitiesByTargetID[targetID]
        guard let resolvedURL = (candidateURL ?? recorded?.bundleURL ?? boundBundleURL(forTargetID: targetID))?.standardizedFileURL else {
            return .failure(.notRunning)
        }
        if let rule = catalog.targets.first(where: { $0.id == targetID }) {
            if let recorded, recorded.bundleURL != resolvedURL {
                return .failure(.bundleConflictOrUpgrading)
            }
            let specs = rule.identity.processes.filter { $0.onRefresh != .neverTouch && $0.onRefresh != .observeOnly }
            let allowedSigningIDs = Set(specs.compactMap(\.signingId) + rule.identity.allBundleIDs)
            guard verifyBundleOnDiskMatches(
                url: resolvedURL,
                allowedSigningIDs: allowedSigningIDs,
                expectedTeamID: rule.identity.teamId,
                requireApple: rule.identity.isApplePlatform,
                allowAdHocIfNoTeamID: false
            ) else {
                return .failure(.bundleConflictOrUpgrading)
            }
            guard isSessionValid(against: initialSession) else {
                return .failure(.sessionInvalidated)
            }
            return .success(resolvedURL)
        }

        let identityToCheck: RecoveryIdentityRecord
        if let recorded {
            identityToCheck = recorded
        } else if let dynEntry = dynamicTargetsByID[targetID],
                  let origSig = dynEntry.mainProcess.signature,
                  origSig.isValid,
                  let sid = origSig.signingIdentifier,
                  !sid.isEmpty {
            identityToCheck = RecoveryIdentityRecord(
                targetID: targetID,
                bundleURL: dynEntry.bundleURL.standardizedFileURL,
                expectedTeamID: origSig.teamIdentifier,
                requireApplePlatform: origSig.isApplePlatform,
                allowedSigningIDs: [sid],
                allowDynamicSignatureBinding: true
            )
        } else {
            return .failure(.bundleConflictOrUpgrading)
        }

        guard resolvedURL == identityToCheck.bundleURL,
              verifyBundleOnDiskMatches(
                url: resolvedURL,
                allowedSigningIDs: identityToCheck.allowedSigningIDs,
                expectedTeamID: identityToCheck.expectedTeamID,
                requireApple: identityToCheck.requireApplePlatform,
                allowAdHocIfNoTeamID: identityToCheck.allowDynamicSignatureBinding
              ) else {
            return .failure(.bundleConflictOrUpgrading)
        }

        guard isSessionValid(against: initialSession) else {
            return .failure(.sessionInvalidated)
        }
        return .success(resolvedURL)
    }

    private func executeTargetGroup(
        _ group: PlannedTargetGroup,
        plan: ExecutionPlan,
        session: SystemSessionState
    ) async -> [StepExecutionResult] {
        let rule = group.rule

        // Re-check session before each target in case lock/switch happened mid-flight
        guard isSessionValid(against: plan.token.sessionState) else {
            return [StepExecutionResult(
                targetID: rule.id,
                instanceKey: "",
                outcome: .skipped(.sessionInvalidated),
                beforeRSSMiB: nil,
                afterRSSMiB: nil,
                message: "会话状态已变更，已中止剩余目标"
            )]
        }

        if let conflict = group.conflictReason {
            if !rule.guards.allSatisfy({ RuleRegistry.supportedGuards.contains($0) }) {
                return [StepExecutionResult(
                    targetID: rule.id,
                    instanceKey: "",
                    outcome: .skipped(.protectedByHardcodedPolicy),
                    beforeRSSMiB: nil,
                    afterRSSMiB: nil,
                    message: "规则包含未知保护守卫，已按 Fail-Closed 跳过"
                )]
            }
            return [StepExecutionResult(
                targetID: rule.id,
                instanceKey: "",
                outcome: .skipped(conflict),
                beforeRSSMiB: nil,
                afterRSSMiB: nil,
                message: "目标存在保护或副本冲突，已安全跳过"
            )]
        }

        if isDisabledByEmergencyPolicy(rule: rule) {
            return [StepExecutionResult(
                targetID: rule.id,
                instanceKey: "",
                outcome: .skipped(.protectedByHardcodedPolicy),
                beforeRSSMiB: nil,
                afterRSSMiB: nil,
                message: "已按本地紧急停用列表跳过"
            )]
        }

        let isSystemForbiddenRule = isRuleTargetSystemForbidden(rule)
        if isSystemForbiddenRule {
            return [StepExecutionResult(
                targetID: rule.id,
                instanceKey: "",
                outcome: .skipped(.protectedByHardcodedPolicy),
                beforeRSSMiB: nil,
                afterRSSMiB: nil,
                message: "命中系统绝对禁区硬保护策略，已拒绝执行"
            )]
        }

        let isDynamicRuntimeApp =
            rule.id.hasPrefix("dyn_") &&
            !group.processes.isEmpty &&
            group.processes.allSatisfy {
                $0.allowDynamicSignatureBinding &&
                ($0.actionMode == .gracefulQuitOnly || $0.actionMode == .gracefulQuitAndReopen)
            }

        if HardcodedProtectionPolicy.isRuleTargetProtected(rule) != nil && !isDynamicRuntimeApp {
            return [StepExecutionResult(
                targetID: rule.id,
                instanceKey: "",
                outcome: .skipped(.protectedByHardcodedPolicy),
                beforeRSSMiB: nil,
                afterRSSMiB: nil,
                message: "命中二进制内置硬保护策略，已拒绝执行"
            )]
        }

        guard rule.guards.allSatisfy({ RuleRegistry.supportedGuards.contains($0) }) else {
            return [StepExecutionResult(
                targetID: rule.id,
                instanceKey: "",
                outcome: .skipped(.protectedByHardcodedPolicy),
                beforeRSSMiB: nil,
                afterRSSMiB: nil,
                message: "规则包含未知保护守卫，已按 Fail-Closed 跳过"
            )]
        }

        if rule.tier == .repair || rule.guards.contains("requireExplicitConfirmation") {
            guard plan.confirmedRepairTargetIDs.contains(rule.id) else {
                return [StepExecutionResult(
                    targetID: rule.id,
                    instanceKey: "",
                    outcome: .skipped(.confirmationRequired),
                    beforeRSSMiB: nil,
                    afterRSSMiB: nil,
                    message: "急救项未经显式二次确认，已跳过"
                )]
            }
        }

        if group.processes.isEmpty {
            return [StepExecutionResult(
                targetID: rule.id,
                instanceKey: "",
                outcome: .skipped(.notRunning),
                beforeRSSMiB: nil,
                afterRSSMiB: nil,
                message: "未在运行，已跳过"
            )]
        }

        // Input method active window guard (Fail-Closed on unavailable window list)
        if rule.guards.contains("skipIfActiveInputSourceHasVisibleWindow") {
            switch guardrailProbe.probeVisibleInputMethodWindow(bundleId: rule.identity.bundleId) {
            case .clear:
                break
            case .visibleWindow:
                return [StepExecutionResult(
                    targetID: rule.id,
                    instanceKey: "",
                    outcome: .skipped(.activeInputWindowVisible),
                    beforeRSSMiB: nil,
                    afterRSSMiB: nil,
                    message: "检测到输入法候选或偏好窗口活跃，已跳过"
                )]
            case .unavailable:
                return [StepExecutionResult(
                    targetID: rule.id,
                    instanceKey: "",
                    outcome: .skipped(.activeInputWindowVisible),
                    beforeRSSMiB: nil,
                    afterRSSMiB: nil,
                    message: "无法读取窗口列表确认输入法状态，按 Fail-Closed 跳过"
                )]
            }
        }

        // Synology 4-factor Fail-Closed guard (bind timestamps strictly to counter reads via monotonic clock)
        if rule.adapterId == .synologyFailClosedQuit || rule.guards.contains("synologyFourFactorFailClosed") {
            var effectiveT0 = plan.t0SynologySample
            if let existingT0 = effectiveT0 {
                let age: TimeInterval
                if let t0Mono = existingT0.capturedMonotonicSeconds {
                    age = clock.monotonicNow() - t0Mono
                } else {
                    age = clock.now().timeIntervalSince(existingT0.capturedAt)
                }
                if !age.isFinite || age < 0 || age > GuardrailEvaluator.maxSampleWindowSeconds {
                    let logStat = guardrailProbe.statSynologyDaemonLog()
                    let daemonSamples = processInspector.inspectSynologyDaemons(uid: plan.token.sessionState.callerUID)
                    effectiveT0 = SynologyBaselineSnapshot(
                        capturedAt: clock.now(),
                        capturedMonotonicSeconds: clock.monotonicNow(),
                        logStat: logStat,
                        daemonSamples: daemonSamples
                    )
                }
            } else {
                let logStat = guardrailProbe.statSynologyDaemonLog()
                let daemonSamples = processInspector.inspectSynologyDaemons(uid: plan.token.sessionState.callerUID)
                effectiveT0 = SynologyBaselineSnapshot(
                    capturedAt: clock.now(),
                    capturedMonotonicSeconds: clock.monotonicNow(),
                    logStat: logStat,
                    daemonSamples: daemonSamples
                )
            }
            if let t0 = effectiveT0 {
                let elapsed: TimeInterval
                if let t0Mono = t0.capturedMonotonicSeconds {
                    elapsed = clock.monotonicNow() - t0Mono
                } else {
                    elapsed = clock.now().timeIntervalSince(t0.capturedAt)
                }
                if elapsed < GuardrailEvaluator.minimumSampleWindowSeconds {
                    let waitRemaining = GuardrailEvaluator.minimumSampleWindowSeconds - max(0, elapsed)
                    await clock.sleep(seconds: waitRemaining)
                }
            }
            let t1Log = guardrailProbe.statSynologyDaemonLog()
            let t1Daemons = processInspector.inspectSynologyDaemons(uid: plan.token.sessionState.callerUID)
            let t1Wall = clock.now()
            let t1Mono = clock.monotonicNow()
            let decision = GuardrailEvaluator.evaluateSynology(
                t0: effectiveT0,
                t1LogStat: t1Log,
                t1Daemons: t1Daemons,
                now: t1Wall,
                nowMonotonicSeconds: t1Mono
            )
            if !decision.allow {
                return [StepExecutionResult(
                    targetID: rule.id,
                    instanceKey: "",
                    outcome: .skipped(decision.skipReason ?? .synologyLogUnavailable),
                    beforeRSSMiB: nil,
                    afterRSSMiB: nil,
                    message: decision.detail
                )]
            }
        }

        var results: [StepExecutionResult] = []
        for planned in group.processes {
            guard isSessionValid(against: plan.token.sessionState) else {
                results.append(StepExecutionResult(
                    targetID: rule.id,
                    instanceKey: planned.snapshotIdentity.instanceKey,
                    outcome: .skipped(.sessionInvalidated),
                    beforeRSSMiB: planned.beforeRSSMiB,
                    afterRSSMiB: nil,
                    message: "执行期间会话已锁屏或切换，已中止后续动作"
                ))
                continue
            }
            let step = await executeSingleProcess(
                planned,
                rule: rule,
                expectedSession: plan.token.sessionState
            )
            results.append(step)
        }
        return results
    }

    private func executeSingleProcess(
        _ planned: PlannedProcessTarget,
        rule: TargetRule,
        expectedSession: SystemSessionState
    ) async -> StepExecutionResult {
        let key = planned.snapshotIdentity.instanceKey

        // Never touch observeOnly / neverTouch roles
        guard planned.actionMode == .sigterm || planned.actionMode == .gracefulQuitAndReopen || planned.actionMode == .gracefulQuitOnly else {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .skipped(.protectedByHardcodedPolicy),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "仅观察或不可触碰组件，已跳过"
            )
        }

        // Static hardcoded protection check on snapshot identity
        let staticVerdict = HardcodedProtectionPolicy.evaluate(planned.snapshotIdentity, currentUID: expectedSession.callerUID)
        if staticVerdict.isProtected {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .skipped(.protectedByHardcodedPolicy),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "命中内置硬保护策略，已跳过"
            )
        }

        // T03: Disk bundle verification before touching Tier B apps
        if planned.actionMode == .gracefulQuitAndReopen || planned.actionMode == .gracefulQuitOnly {
            guard let bundleURL = planned.boundBundleURL,
                  verifyBundleOnDiskMatches(
                    url: bundleURL,
                    allowedSigningIDs: planned.allowedSigningIDs,
                    expectedTeamID: planned.expectedTeamID,
                    requireApple: planned.requireApplePlatform,
                    allowAdHocIfNoTeamID: planned.allowDynamicSignatureBinding
                  ) else {
                return StepExecutionResult(
                    targetID: rule.id,
                    instanceKey: key,
                    outcome: .skipped(.bundleConflictOrUpgrading),
                    beforeRSSMiB: planned.beforeRSSMiB,
                    afterRSSMiB: nil,
                    message: "磁盘副本缺失、改名或签名校验未通过（可能正在升级），已跳过"
                )
            }
        }

        // Pre-action live re-fetch of (pid, uid, startTime, execPath) + signature with monotonic freshness guard
        let verifyStartMono = clock.monotonicNow()
        guard let liveIdentity = processInspector.inspectProcess(pid: planned.snapshotIdentity.pid),
              liveIdentity.matchesTriplet(planned.snapshotIdentity) else {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .skipped(.identityChanged),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "执行前实时复核发现 PID/startTime/路径已漂移，已跳过"
            )
        }

        let liveSig = signatureVerifier.verifyRunningProcess(pid: liveIdentity.pid) ?? liveIdentity.signature
        let mergedLive = ProcessIdentity(
            pid: liveIdentity.pid,
            ppid: liveIdentity.ppid,
            uid: liveIdentity.uid,
            startTimeSec: liveIdentity.startTimeSec,
            startTimeUsec: liveIdentity.startTimeUsec,
            execPath: liveIdentity.execPath,
            bundleURL: liveIdentity.bundleURL ?? planned.snapshotIdentity.bundleURL,
            bundleIdentifier: liveIdentity.bundleIdentifier ?? planned.snapshotIdentity.bundleIdentifier,
            signature: liveSig,
            rusage: liveIdentity.rusage
        )

        let liveVerdict = HardcodedProtectionPolicy.evaluate(mergedLive, currentUID: expectedSession.callerUID)
        if liveVerdict.isProtected {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .skipped(.protectedByHardcodedPolicy),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "实时复核命中内置硬保护策略，已跳过"
            )
        }

        guard matchesExpectedSignature(
            liveSig,
            expectedTeamID: planned.expectedTeamID,
            requireApplePlatform: planned.requireApplePlatform,
            allowedSigningIDs: planned.allowedSigningIDs,
            allowAdHocIfNoTeamID: planned.allowDynamicSignatureBinding
        ) else {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .skipped(.identityChanged),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "执行前代码签名复核不匹配，已跳过"
            )
        }

        guard !sigVerificationTimedOut(since: verifyStartMono) else {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .skipped(.identityChanged),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "执行前身份与签名复核耗时超时，已安全跳过"
            )
        }

        guard isSessionValid(against: expectedSession) else {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .skipped(.sessionInvalidated),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "动作发出前会话状态已变更，已安全跳过"
            )
        }

        switch planned.actionMode {
        case .sigterm:
            return await performTierASigterm(planned: planned, liveIdentity: mergedLive, rule: rule, expectedSession: expectedSession)
        case .gracefulQuitAndReopen:
            return await performTierBGracefulQuitReopen(planned: planned, liveIdentity: mergedLive, rule: rule, expectedSession: expectedSession)
        case .gracefulQuitOnly:
            return await performTierBGracefulQuitOnly(planned: planned, liveIdentity: mergedLive, rule: rule)
        case .observeOnly, .neverTouch:
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .skipped(.protectedByHardcodedPolicy),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "不可触碰组件，已跳过"
            )
        }
    }

    private func performTierASigterm(
        planned: PlannedProcessTarget,
        liveIdentity: ProcessIdentity,
        rule: TargetRule,
        expectedSession: SystemSessionState
    ) async -> StepExecutionResult {
        let key = liveIdentity.instanceKey
        let rc = actionController.sendSigterm(pid: liveIdentity.pid)
        guard rc == 0 else {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.signalFailed(rc)),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "发送 SIGTERM 失败 (errno=\(rc))"
            )
        }

        var exited = false
        var livenessUnknown = false
        for _ in 0..<10 {
            switch actionController.checkProcessLiveness(
                pid: liveIdentity.pid,
                startTimeSec: liveIdentity.startTimeSec,
                startTimeUsec: liveIdentity.startTimeUsec
            ) {
            case .exited:
                exited = true
            case .unknown:
                livenessUnknown = true
            case .alive:
                break
            }
            if exited || livenessUnknown { break }
            await clock.sleep(seconds: 0.12)
        }

        if livenessUnknown {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.exitTimedOut),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "无法确认进程是否已退出（状态读取失败），已停止后续动作"
            )
        }

        // Apple platform EnablePressuredExit LaunchAgents (e.g., AppleSpell / ThumbnailsAgent)
        // explicitly ignore SIGTERM via signal(SIGTERM, SIG_IGN) when XPC transactions are active,
        // while keeping SIGINT catchable without generating crash reports.
        if !exited,
           rule.adapterId == .statelessSigtermRespawn,
           rule.identity.isApplePlatform,
           planned.actionMode == .sigterm,
           actionController.isIgnoringSigterm(pid: liveIdentity.pid) {
            guard isSessionValid(against: expectedSession) else {
                return StepExecutionResult(
                    targetID: rule.id,
                    instanceKey: key,
                    outcome: .failedOrUnconfirmed(.exitTimedOut),
                    beforeRSSMiB: planned.beforeRSSMiB,
                    afterRSSMiB: nil,
                    message: "等待期间会话已锁屏或切换，已停止发送备用中断"
                )
            }
            let reverifyStartMono = clock.monotonicNow()
            guard let refreshed = processInspector.inspectProcess(pid: liveIdentity.pid),
                  refreshed.matchesTriplet(liveIdentity) else {
                return StepExecutionResult(
                    targetID: rule.id,
                    instanceKey: key,
                    outcome: .skipped(.identityChanged),
                    beforeRSSMiB: planned.beforeRSSMiB,
                    afterRSSMiB: nil,
                    message: "二次复核发现进程身份已漂移，已跳过"
                )
            }
            let refreshedSig = signatureVerifier.verifyRunningProcess(pid: liveIdentity.pid) ?? refreshed.signature
            guard matchesExpectedSignature(
                refreshedSig,
                expectedTeamID: planned.expectedTeamID,
                requireApplePlatform: planned.requireApplePlatform,
                allowedSigningIDs: planned.allowedSigningIDs,
                allowAdHocIfNoTeamID: planned.allowDynamicSignatureBinding
            ) else {
                return StepExecutionResult(
                    targetID: rule.id,
                    instanceKey: key,
                    outcome: .skipped(.identityChanged),
                    beforeRSSMiB: planned.beforeRSSMiB,
                    afterRSSMiB: nil,
                    message: "二次复核发现代码签名不匹配，已跳过"
                )
            }
            guard !sigVerificationTimedOut(since: reverifyStartMono) else {
                return StepExecutionResult(
                    targetID: rule.id,
                    instanceKey: key,
                    outcome: .skipped(.identityChanged),
                    beforeRSSMiB: planned.beforeRSSMiB,
                    afterRSSMiB: nil,
                    message: "二次身份与签名复核耗时超时，已停止发送备用中断"
                )
            }
            guard isSessionValid(against: expectedSession) else {
                return StepExecutionResult(
                    targetID: rule.id,
                    instanceKey: key,
                    outcome: .failedOrUnconfirmed(.exitTimedOut),
                    beforeRSSMiB: planned.beforeRSSMiB,
                    afterRSSMiB: nil,
                    message: "等待期间会话已锁屏或切换，已停止发送备用中断"
                )
            }
            if rule.guards.contains("skipIfActiveInputSourceHasVisibleWindow") {
                if guardrailProbe.probeVisibleInputMethodWindow(bundleId: rule.identity.bundleId) != .clear {
                    return StepExecutionResult(
                        targetID: rule.id,
                        instanceKey: key,
                        outcome: .skipped(.activeInputWindowVisible),
                        beforeRSSMiB: planned.beforeRSSMiB,
                        afterRSSMiB: nil,
                        message: "备用信号发出前检测到输入法窗口活跃或状态不可确认，已跳过"
                    )
                }
                // Final post-probe re-verification without resetting reverifyStartMono
                guard let finalIdentity = processInspector.inspectProcess(pid: liveIdentity.pid),
                      finalIdentity.matchesTriplet(liveIdentity) else {
                    return StepExecutionResult(
                        targetID: rule.id,
                        instanceKey: key,
                        outcome: .skipped(.identityChanged),
                        beforeRSSMiB: planned.beforeRSSMiB,
                        afterRSSMiB: nil,
                        message: "输入法窗口探测后进程已退出或身份已漂移，已停止发送备用中断"
                    )
                }
                let finalSig = signatureVerifier.verifyRunningProcess(pid: liveIdentity.pid) ?? finalIdentity.signature
                let mergedFinal = ProcessIdentity(
                    pid: finalIdentity.pid,
                    ppid: finalIdentity.ppid,
                    uid: finalIdentity.uid,
                    startTimeSec: finalIdentity.startTimeSec,
                    startTimeUsec: finalIdentity.startTimeUsec,
                    execPath: finalIdentity.execPath,
                    bundleURL: finalIdentity.bundleURL ?? liveIdentity.bundleURL,
                    bundleIdentifier: finalIdentity.bundleIdentifier ?? liveIdentity.bundleIdentifier,
                    signature: finalSig,
                    rusage: finalIdentity.rusage
                )
                if HardcodedProtectionPolicy.evaluate(mergedFinal, currentUID: expectedSession.callerUID).isProtected {
                    return StepExecutionResult(
                        targetID: rule.id,
                        instanceKey: key,
                        outcome: .skipped(.protectedByHardcodedPolicy),
                        beforeRSSMiB: planned.beforeRSSMiB,
                        afterRSSMiB: nil,
                        message: "输入法窗口探测后命中内置硬保护策略，已停止发送备用中断"
                    )
                }
                guard matchesExpectedSignature(
                    finalSig,
                    expectedTeamID: planned.expectedTeamID,
                    requireApplePlatform: planned.requireApplePlatform,
                    allowedSigningIDs: planned.allowedSigningIDs,
                    allowAdHocIfNoTeamID: planned.allowDynamicSignatureBinding
                ) else {
                    return StepExecutionResult(
                        targetID: rule.id,
                        instanceKey: key,
                        outcome: .skipped(.identityChanged),
                        beforeRSSMiB: planned.beforeRSSMiB,
                        afterRSSMiB: nil,
                        message: "输入法窗口探测后代码签名不匹配，已停止发送备用中断"
                    )
                }
                guard !sigVerificationTimedOut(since: reverifyStartMono) else {
                    return StepExecutionResult(
                        targetID: rule.id,
                        instanceKey: key,
                        outcome: .skipped(.identityChanged),
                        beforeRSSMiB: planned.beforeRSSMiB,
                        afterRSSMiB: nil,
                        message: "输入法窗口探测及复核总耗时超时，已停止发送备用中断"
                    )
                }
                guard isSessionValid(against: expectedSession) else {
                    return StepExecutionResult(
                        targetID: rule.id,
                        instanceKey: key,
                        outcome: .failedOrUnconfirmed(.exitTimedOut),
                        beforeRSSMiB: planned.beforeRSSMiB,
                        afterRSSMiB: nil,
                        message: "输入法窗口探测期间会话已锁屏或切换，已停止发送备用中断"
                    )
                }
            }
            let intRC = actionController.sendInterruptToAppleService(pid: liveIdentity.pid)
            guard intRC == 0 else {
                return StepExecutionResult(
                    targetID: rule.id,
                    instanceKey: key,
                    outcome: .failedOrUnconfirmed(.signalFailed(intRC)),
                    beforeRSSMiB: planned.beforeRSSMiB,
                    afterRSSMiB: nil,
                    message: "发送 SIGINT 失败 (errno=\(intRC))"
                )
            }
            for _ in 0..<10 {
                switch actionController.checkProcessLiveness(
                    pid: liveIdentity.pid,
                    startTimeSec: liveIdentity.startTimeSec,
                    startTimeUsec: liveIdentity.startTimeUsec
                ) {
                case .exited:
                    exited = true
                case .unknown:
                    livenessUnknown = true
                case .alive:
                    break
                }
                if exited || livenessUnknown { break }
                await clock.sleep(seconds: 0.12)
            }
        }

        if livenessUnknown {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.exitTimedOut),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "无法确认进程是否已退出（状态读取失败）"
            )
        }

        guard exited else {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.exitTimedOut),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "等待进程退出超时（系统服务存在活跃事务），不升级 SIGKILL"
            )
        }

        await clock.sleep(seconds: 0.25)
        guard let respawned = findMatchingLiveInstances(
            for: rule,
            uid: expectedSession.callerUID,
            boundBundleURL: planned.boundBundleURL,
            execPath: liveIdentity.execPath
        ) else {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .exitedAwaitingDemand,
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "已确认退出，但重启后进程状态读取异常（无法比较内存）"
            )
        }
        if !respawned.isEmpty {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .quitConfirmedAndReopened,
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: sumRSSMiBAllPresent(respawned),
                message: "已确认退出并由系统自动重建"
            )
        } else {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .exitedAwaitingDemand,
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: 0.0,
                message: "已确认退出，等待系统按需重拉"
            )
        }
    }

    private func performTierBGracefulQuitOnly(
        planned: PlannedProcessTarget,
        liveIdentity: ProcessIdentity,
        rule: TargetRule
    ) async -> StepExecutionResult {
        let key = liveIdentity.instanceKey
        let requested = actionController.requestGracefulTerminate(identity: liveIdentity)
        guard requested else {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.quitDeclinedOrTimedOut),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "应用拒绝优雅退出请求（可能存在草稿或弹窗），不降级强杀"
            )
        }

        var exited = false
        var livenessUnknown = false
        for _ in 0..<36 {
            switch actionController.checkProcessLiveness(
                pid: liveIdentity.pid,
                startTimeSec: liveIdentity.startTimeSec,
                startTimeUsec: liveIdentity.startTimeUsec
            ) {
            case .exited:
                exited = true
            case .unknown:
                livenessUnknown = true
            case .alive:
                break
            }
            if exited || livenessUnknown { break }
            await clock.sleep(seconds: 0.25)
        }

        if livenessUnknown {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.quitDeclinedOrTimedOut),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "无法确认应用是否已退出（状态读取失败），严禁强杀"
            )
        }

        guard exited else {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.quitDeclinedOrTimedOut),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "等待应用优雅退出超时（未保存草稿或用户取消），严禁强杀"
            )
        }

        rememberRecoveryIdentity(for: planned)
        return StepExecutionResult(
            targetID: rule.id,
            instanceKey: key,
            outcome: .quitConfirmedOnly,
            beforeRSSMiB: planned.beforeRSSMiB,
            afterRSSMiB: 0.0,
            message: "已确认优雅退出"
        )
    }

    private func performTierBGracefulQuitReopen(
        planned: PlannedProcessTarget,
        liveIdentity: ProcessIdentity,
        rule: TargetRule,
        expectedSession: SystemSessionState
    ) async -> StepExecutionResult {
        let key = liveIdentity.instanceKey
        let requested = actionController.requestGracefulTerminate(identity: liveIdentity)
        guard requested else {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.quitDeclinedOrTimedOut),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "应用拒绝优雅退出请求（可能存在草稿或弹窗），不降级强杀"
            )
        }

        var exited = false
        var livenessUnknown = false
        for _ in 0..<36 {
            switch actionController.checkProcessLiveness(
                pid: liveIdentity.pid,
                startTimeSec: liveIdentity.startTimeSec,
                startTimeUsec: liveIdentity.startTimeUsec
            ) {
            case .exited:
                exited = true
            case .unknown:
                livenessUnknown = true
            case .alive:
                break
            }
            if exited || livenessUnknown { break }
            await clock.sleep(seconds: 0.25)
        }

        if livenessUnknown {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.quitDeclinedOrTimedOut),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "无法确认应用是否已退出（状态读取失败），已停止自动重开"
            )
        }

        guard exited else {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.quitDeclinedOrTimedOut),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "等待应用优雅退出超时（未保存草稿或用户取消），严禁强杀"
            )
        }

        guard isSessionValid(against: expectedSession) else {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.reopenFailed(recoveryBundleURL: planned.boundBundleURL)),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "应用已退出，但等待期间会话已锁屏或切换，已停止自动重开（解锁后可手动恢复）"
            )
        }

        // Check if system/launcher already auto-rebuilt before calling openApplication
        guard let alreadyRunning = findMatchingLiveInstances(
            for: rule,
            uid: expectedSession.callerUID,
            boundBundleURL: planned.boundBundleURL
        ) else {
            rememberRecoveryIdentity(for: planned)
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.reopenFailed(recoveryBundleURL: planned.boundBundleURL)),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "退出后无法读取系统进程列表确认是否自启，已停止自动重开"
            )
        }
        if !alreadyRunning.isEmpty {
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .quitConfirmedAndReopened,
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: sumRSSMiBAllPresent(alreadyRunning),
                message: "确认退出且已自动重建，无需重复拉起"
            )
        }

        let reopenVerifyStartMono = clock.monotonicNow()
        guard let bundleURL = planned.boundBundleURL,
              verifyBundleOnDiskMatches(
                url: bundleURL,
                allowedSigningIDs: planned.allowedSigningIDs,
                expectedTeamID: planned.expectedTeamID,
                requireApple: planned.requireApplePlatform,
                allowAdHocIfNoTeamID: planned.allowDynamicSignatureBinding
              ),
              !sigVerificationTimedOut(since: reopenVerifyStartMono) else {
            rememberRecoveryIdentity(for: planned)
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.reopenFailed(recoveryBundleURL: planned.boundBundleURL)),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "退出后原应用副本不可用、签名失效或复核超时，无法重开"
            )
        }

        guard isSessionValid(against: expectedSession) else {
            rememberRecoveryIdentity(for: planned)
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.reopenFailed(recoveryBundleURL: planned.boundBundleURL)),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "应用已退出，但重开前会话已锁屏或切换，已停止自动重开（解锁后可手动恢复）"
            )
        }

        let reopened = actionController.reopenApplication(at: bundleURL)
        guard reopened else {
            rememberRecoveryIdentity(for: planned)
            return StepExecutionResult(
                targetID: rule.id,
                instanceKey: key,
                outcome: .failedOrUnconfirmed(.reopenFailed(recoveryBundleURL: bundleURL)),
                beforeRSSMiB: planned.beforeRSSMiB,
                afterRSSMiB: nil,
                message: "后台重开应用失败，请使用恢复入口手动打开"
            )
        }

        for _ in 0..<8 {
            await clock.sleep(seconds: 0.25)
            if let restarted = findMatchingLiveInstances(for: rule, uid: expectedSession.callerUID, boundBundleURL: bundleURL),
               !restarted.isEmpty {
                await clock.sleep(seconds: 0.5)
                let settled = findMatchingLiveInstances(for: rule, uid: expectedSession.callerUID, boundBundleURL: bundleURL) ?? restarted
                let sampleProcs = settled.isEmpty ? restarted : settled
                return StepExecutionResult(
                    targetID: rule.id,
                    instanceKey: key,
                    outcome: .quitConfirmedAndReopened,
                    beforeRSSMiB: planned.beforeRSSMiB,
                    afterRSSMiB: sumRSSMiBAllPresent(sampleProcs),
                    message: "已确认优雅退出并重开"
                )
            }
        }

        return StepExecutionResult(
            targetID: rule.id,
            instanceKey: key,
            outcome: .failedOrUnconfirmed(.reopenFailed(recoveryBundleURL: bundleURL)),
            beforeRSSMiB: planned.beforeRSSMiB,
            afterRSSMiB: nil,
            message: "已发起重开但在观察窗口内未确认恢复，请检查恢复入口"
        )
    }

    private func finalizePostRSS(
        steps: [StepExecutionResult],
        postAvailability: SnapshotAvailability,
        postUserProcesses: [ProcessIdentity]?,
        plan: ExecutionPlan
    ) -> [StepExecutionResult] {
        guard postAvailability.isAvailable, let postUserProcesses else {
            return steps.map { step in
                StepExecutionResult(
                    targetID: step.targetID,
                    instanceKey: step.instanceKey,
                    outcome: step.outcome,
                    beforeRSSMiB: step.beforeRSSMiB,
                    afterRSSMiB: nil,
                    message: step.message
                )
            }
        }

        var execPathByInstanceKey: [String: String] = [:]
        for group in plan.targetSelections.values {
            for planned in group.processes {
                execPathByInstanceKey[planned.snapshotIdentity.instanceKey] = planned.snapshotIdentity.execPath
            }
        }

        var seenPostExecPaths = Set<String>()
        return steps.map { step in
            guard step.outcome.isActionExecutedAndObserved else {
                return step
            }
            if let group = plan.targetSelections[step.targetID] {
                let firstPlanned = group.processes.first(where: { $0.snapshotIdentity.instanceKey == step.instanceKey })
                    ?? group.processes.first
                let targetExecPath = execPathByInstanceKey[step.instanceKey]
                let boundBundle = firstPlanned?.boundBundleURL

                if firstPlanned?.allowDynamicSignatureBinding == true,
                   let bound = boundBundle?.standardizedFileURL {
                    let matchingBundleProcs = postUserProcesses.filter { proc in
                        guard Self.topLevelAppBundleURL(forExecutablePath: proc.execPath)?.standardizedFileURL == bound else {
                            return false
                        }
                        return !HardcodedProtectionPolicy.evaluate(proc, currentUID: proc.uid).isSystemForbidden
                    }
                    if !matchingBundleProcs.isEmpty {
                        let afterMiB: Double?
                        if let measured = sumRSSMiBAllPresent(matchingBundleProcs) {
                            let firstForExecPath = seenPostExecPaths.insert(bound.path).inserted
                            afterMiB = firstForExecPath ? measured : 0.0
                        } else {
                            afterMiB = nil
                        }
                        return StepExecutionResult(
                            targetID: step.targetID,
                            instanceKey: step.instanceKey,
                            outcome: step.outcome,
                            beforeRSSMiB: step.beforeRSSMiB,
                            afterRSSMiB: afterMiB,
                            message: step.message
                        )
                    } else if step.outcome == .quitConfirmedAndReopened {
                        return StepExecutionResult(
                            targetID: step.targetID,
                            instanceKey: step.instanceKey,
                            outcome: step.outcome,
                            beforeRSSMiB: step.beforeRSSMiB,
                            afterRSSMiB: nil,
                            message: step.message
                        )
                    } else if step.outcome == .quitConfirmedOnly {
                        return StepExecutionResult(
                            targetID: step.targetID,
                            instanceKey: step.instanceKey,
                            outcome: step.outcome,
                            beforeRSSMiB: step.beforeRSSMiB,
                            afterRSSMiB: 0.0,
                            message: step.message
                        )
                    }
                }

                if let targetExecPath {
                    let matching = postUserProcesses.filter { proc in
                        guard proc.execPath == targetExecPath else { return false }
                        if let bound = boundBundle?.standardizedFileURL,
                           !group.rule.identity.isApplePlatform,
                           proc.bundleURL?.standardizedFileURL != bound {
                            return false
                        }
                        return !HardcodedProtectionPolicy.evaluate(proc, currentUID: proc.uid).isProtected
                    }
                    if !matching.isEmpty {
                        let afterMiB: Double?
                        if let measured = sumRSSMiBAllPresent(matching) {
                            let firstForExecPath = seenPostExecPaths.insert(targetExecPath).inserted
                            afterMiB = firstForExecPath ? measured : 0.0
                        } else {
                            afterMiB = nil
                        }
                        return StepExecutionResult(
                            targetID: step.targetID,
                            instanceKey: step.instanceKey,
                            outcome: step.outcome,
                            beforeRSSMiB: step.beforeRSSMiB,
                            afterRSSMiB: afterMiB,
                            message: step.message
                        )
                    } else if step.outcome == .exitedAwaitingDemand || step.outcome == .quitConfirmedOnly {
                        return StepExecutionResult(
                            targetID: step.targetID,
                            instanceKey: step.instanceKey,
                            outcome: step.outcome,
                            beforeRSSMiB: step.beforeRSSMiB,
                            afterRSSMiB: 0.0,
                            message: step.message
                        )
                    }
                    return StepExecutionResult(
                        targetID: step.targetID,
                        instanceKey: step.instanceKey,
                        outcome: step.outcome,
                        beforeRSSMiB: step.beforeRSSMiB,
                        afterRSSMiB: nil,
                        message: step.message
                    )
                }

                let resolved = resolveTargetProcesses(
                    rule: group.rule,
                    userProcesses: postUserProcesses,
                    preferredBundleURL: boundBundle
                )
                if !resolved.actionable.isEmpty {
                    let allHaveRSS = resolved.actionable.allSatisfy { $0.beforeRSSMiB != nil }
                    let afterMiB: Double? = allHaveRSS
                        ? (resolved.actionable.reduce(0.0) { $0 + ($1.beforeRSSMiB ?? 0.0) } * 10).rounded() / 10
                        : nil
                    return StepExecutionResult(
                        targetID: step.targetID,
                        instanceKey: step.instanceKey,
                        outcome: step.outcome,
                        beforeRSSMiB: step.beforeRSSMiB,
                        afterRSSMiB: afterMiB,
                        message: step.message
                    )
                } else if step.outcome == .exitedAwaitingDemand || step.outcome == .quitConfirmedOnly {
                    return StepExecutionResult(
                        targetID: step.targetID,
                        instanceKey: step.instanceKey,
                        outcome: step.outcome,
                        beforeRSSMiB: step.beforeRSSMiB,
                        afterRSSMiB: 0.0,
                        message: step.message
                    )
                }
            }
            return StepExecutionResult(
                targetID: step.targetID,
                instanceKey: step.instanceKey,
                outcome: step.outcome,
                beforeRSSMiB: step.beforeRSSMiB,
                afterRSSMiB: nil,
                message: step.message
            )
        }
    }

    private struct ResolvedTargetProcesses {
        let installedURLs: [URL]
        let actionable: [PlannedProcessTarget]
        let snapshotCandidates: [ProcessIdentity]
        let boundBundleURL: URL?
        let conflictReason: SkipReason?
    }

    private func resolveTargetProcesses(
        rule: TargetRule,
        userProcesses: [ProcessIdentity],
        preferredBundleURL: URL?,
        actionOverride: TargetActionOverride? = nil,
        expectedInstances: [ProcessIdentity]? = nil
    ) -> ResolvedTargetProcesses {
        var installedURLs: [URL] = []
        if !rule.identity.isApplePlatform {
            var seen = Set<String>()
            for bid in rule.identity.allBundleIDs {
                for url in appDiscovery.installedApplicationURLs(forBundleIdentifier: bid) {
                    let std = url.standardizedFileURL
                    if seen.insert(std.path).inserted {
                        installedURLs.append(std)
                    }
                }
            }
        }

        let actionableSpecs = rule.identity.processes.filter { $0.onRefresh == .sigterm || $0.onRefresh == .gracefulQuitAndReopen }
        let allowedSigningIDs = Set(actionableSpecs.compactMap { $0.signingId } + rule.identity.allBundleIDs)
        var candidates: [(proc: ProcessIdentity, spec: RuleProcessSpec)] = []

        for proc in userProcesses {
            for spec in actionableSpecs {
                if matchesProcessSpec(proc, spec: spec, rule: rule) {
                    if HardcodedProtectionPolicy.evaluate(proc, currentUID: proc.uid).isProtected {
                        break
                    }
                    let enrichedProc: ProcessIdentity
                    if proc.signature == nil,
                       let verifiedSig = signatureVerifier.verifyRunningProcess(pid: proc.pid) {
                        enrichedProc = ProcessIdentity(
                            pid: proc.pid,
                            ppid: proc.ppid,
                            uid: proc.uid,
                            startTimeSec: proc.startTimeSec,
                            startTimeUsec: proc.startTimeUsec,
                            execPath: proc.execPath,
                            bundleURL: proc.bundleURL,
                            bundleIdentifier: proc.bundleIdentifier,
                            signature: verifiedSig,
                            rusage: proc.rusage
                        )
                    } else {
                        enrichedProc = proc
                    }
                    guard !HardcodedProtectionPolicy.evaluate(enrichedProc, currentUID: enrichedProc.uid).isProtected,
                          matchesProcessSpec(enrichedProc, spec: spec, rule: rule) else {
                        break
                    }
                    candidates.append((enrichedProc, spec))
                    break
                }
            }
        }

        let allSnapshotCandidates = candidates.map(\.proc)

        if let preferred = preferredBundleURL?.standardizedFileURL {
            if !rule.identity.isApplePlatform {
                if !installedURLs.isEmpty && !installedURLs.contains(preferred) {
                    return ResolvedTargetProcesses(
                        installedURLs: installedURLs,
                        actionable: [],
                        snapshotCandidates: allSnapshotCandidates,
                        boundBundleURL: preferred,
                        conflictReason: .bundleConflictOrUpgrading
                    )
                }
                let matchingPreferred = candidates.filter {
                    $0.proc.bundleURL?.standardizedFileURL == preferred
                }
                if matchingPreferred.isEmpty && !candidates.isEmpty {
                    return ResolvedTargetProcesses(
                        installedURLs: installedURLs,
                        actionable: [],
                        snapshotCandidates: allSnapshotCandidates,
                        boundBundleURL: preferred,
                        conflictReason: .bundleConflictOrUpgrading
                    )
                }
                candidates = matchingPreferred
            }
        }

        let distinctRunningBundles = Array(Set(candidates.compactMap { $0.proc.bundleURL?.standardizedFileURL }))
        if !rule.identity.isApplePlatform && preferredBundleURL == nil && distinctRunningBundles.count > 1 {
            return ResolvedTargetProcesses(
                installedURLs: installedURLs,
                actionable: [],
                snapshotCandidates: allSnapshotCandidates,
                boundBundleURL: nil,
                conflictReason: .bundleConflictOrUpgrading
            )
        }

        if let expectedInstances {
            let scopedExpected: [ProcessIdentity]
            if !rule.identity.isApplePlatform, let preferred = preferredBundleURL?.standardizedFileURL {
                scopedExpected = expectedInstances.filter { $0.bundleURL?.standardizedFileURL == preferred }
            } else {
                scopedExpected = expectedInstances
            }
            if scopedExpected.isEmpty {
                return ResolvedTargetProcesses(
                    installedURLs: installedURLs,
                    actionable: [],
                    snapshotCandidates: allSnapshotCandidates,
                    boundBundleURL: preferredBundleURL?.standardizedFileURL ?? distinctRunningBundles.first ?? installedURLs.first,
                    conflictReason: candidates.isEmpty ? .notRunning : .identityChanged
                )
            }
            let matchedCandidates = candidates.filter { candidate in
                scopedExpected.contains { candidate.proc.matchesTriplet($0) }
            }
            let hasReplacement = matchedCandidates.count < candidates.count
            let missingSnapshotInstance = matchedCandidates.count < scopedExpected.count
            if matchedCandidates.isEmpty {
                return ResolvedTargetProcesses(
                    installedURLs: installedURLs,
                    actionable: [],
                    snapshotCandidates: allSnapshotCandidates,
                    boundBundleURL: preferredBundleURL?.standardizedFileURL ?? distinctRunningBundles.first ?? installedURLs.first,
                    conflictReason: candidates.isEmpty ? .notRunning : .identityChanged
                )
            }
            if hasReplacement || missingSnapshotInstance {
                return ResolvedTargetProcesses(
                    installedURLs: installedURLs,
                    actionable: [],
                    snapshotCandidates: allSnapshotCandidates,
                    boundBundleURL: preferredBundleURL?.standardizedFileURL ?? distinctRunningBundles.first ?? installedURLs.first,
                    conflictReason: .identityChanged
                )
            }
            candidates = matchedCandidates
        }

        let boundURL = preferredBundleURL?.standardizedFileURL ?? distinctRunningBundles.first ?? installedURLs.first

        let plannedTargets: [PlannedProcessTarget] = candidates.map { item in
            let rssMiB = item.proc.rusage.map { ($0.rssMiB * 10).rounded() / 10 }
            let effectiveAction: ProcessRefreshAction
            if item.spec.onRefresh == .gracefulQuitAndReopen && actionOverride == .quitOnly {
                effectiveAction = .gracefulQuitOnly
            } else {
                effectiveAction = item.spec.onRefresh
            }
            return PlannedProcessTarget(
                targetID: rule.id,
                snapshotIdentity: item.proc,
                expectedBundleID: rule.identity.bundleId,
                expectedTeamID: rule.identity.teamId,
                requireApplePlatform: rule.identity.isApplePlatform,
                allowedSigningIDs: allowedSigningIDs,
                boundBundleURL: item.proc.bundleURL?.standardizedFileURL ?? boundURL,
                actionMode: effectiveAction,
                beforeRSSMiB: rssMiB
            )
        }

        return ResolvedTargetProcesses(
            installedURLs: installedURLs,
            actionable: plannedTargets,
            snapshotCandidates: allSnapshotCandidates,
            boundBundleURL: boundURL,
            conflictReason: nil
        )
    }

    private func matchesProcessSpec(
        _ proc: ProcessIdentity,
        spec: RuleProcessSpec,
        rule: TargetRule
    ) -> Bool {
        if let exactPath = spec.exactSystemPath {
            return proc.execPath == exactPath
        }
        if let relExec = spec.relExec {
            guard let bundleURL = proc.bundleURL else { return false }
            if let bid = proc.bundleIdentifier, !rule.identity.allBundleIDs.contains(bid) {
                return false
            }
            let expectedExec = bundleURL.appendingPathComponent(relExec).standardizedFileURL.path
            guard proc.execPath == expectedExec else { return false }
            if proc.bundleIdentifier != nil {
                return true
            }
            if let sid = proc.signature?.signingIdentifier, let expectedSid = spec.signingId {
                return sid == expectedSid
            }
            return true
        }
        return false
    }

    private func findMatchingLiveInstances(
        for rule: TargetRule,
        uid: UInt32,
        boundBundleURL: URL?,
        execPath: String? = nil
    ) -> [ProcessIdentity]? {
        guard let procs = try? processInspector.listUserProcessesWithoutSignature(uid: uid) else { return nil }
        let specs = rule.identity.processes.filter { $0.onRefresh == .sigterm || $0.onRefresh == .gracefulQuitAndReopen }
        return procs.filter { proc in
            if let execPath, proc.execPath != execPath {
                return false
            }
            if let bound = boundBundleURL?.standardizedFileURL,
               !rule.identity.isApplePlatform,
               proc.bundleURL?.standardizedFileURL != bound {
                return false
            }
            return specs.contains { matchesProcessSpec(proc, spec: $0, rule: rule) }
        }
    }

    private func sumRSSMiBAllPresent(_ procs: [ProcessIdentity]) -> Double? {
        guard !procs.isEmpty else { return nil }
        var total = 0.0
        for proc in procs {
            guard let rss = proc.rusage?.rssMiB else { return nil }
            total += rss
        }
        return (total * 10).rounded() / 10
    }

    private func verifyBundleOnDiskMatches(
        url: URL,
        allowedSigningIDs: Set<String>,
        expectedTeamID: String?,
        requireApple: Bool,
        allowAdHocIfNoTeamID: Bool = false
    ) -> Bool {
        guard let sig = signatureVerifier.verifyBundleOnDisk(at: url), sig.isValid else {
            return false
        }
        if requireApple {
            guard sig.isApplePlatform else { return false }
            if !allowedSigningIDs.isEmpty {
                guard let sid = sig.signingIdentifier, allowedSigningIDs.contains(sid) else {
                    return false
                }
            }
            return true
        }
        if let expectedTeamID {
            guard sig.teamIdentifier == expectedTeamID else {
                return false
            }
        } else if !allowAdHocIfNoTeamID {
            return false
        }
        if !allowedSigningIDs.isEmpty {
            guard let sid = sig.signingIdentifier, allowedSigningIDs.contains(sid) else {
                return false
            }
        }
        return true
    }

    private func matchesExpectedSignature(
        _ sig: CodeSignatureInfo?,
        expectedTeamID: String?,
        requireApplePlatform: Bool,
        allowedSigningIDs: Set<String>,
        allowAdHocIfNoTeamID: Bool = false
    ) -> Bool {
        guard let sig, sig.isValid else { return false }
        if requireApplePlatform {
            guard sig.isApplePlatform else { return false }
            if !allowedSigningIDs.isEmpty {
                guard let sid = sig.signingIdentifier, allowedSigningIDs.contains(sid) else {
                    return false
                }
            }
            return true
        }
        if let expectedTeamID {
            guard sig.teamIdentifier == expectedTeamID else {
                return false
            }
        } else if !allowAdHocIfNoTeamID {
            return false
        }
        if !allowedSigningIDs.isEmpty {
            guard let sid = sig.signingIdentifier, allowedSigningIDs.contains(sid) else {
                return false
            }
        }
        return true
    }

    private func buildProtectedSnapshots(from processes: [ProcessIdentity]) -> [ProtectedSnapshot] {
        var result: [ProtectedSnapshot] = []
        for def in HardcodedProtectionPolicy.displayDefinitions where def.level == .systemForbidden {
            let matched = processes.filter { proc in
                if let bid = proc.bundleIdentifier, def.bundleIDs.contains(bid) { return true }
                if let sid = proc.signature?.signingIdentifier, def.bundleIDs.contains(sid) { return true }
                return def.execPathMarkers.contains { marker in
                    proc.execPath.range(of: marker, options: .literal) != nil ||
                    (proc.bundleURL?.path.range(of: marker, options: .literal) != nil)
                }
            }
            if matched.isEmpty { continue }
            let rssMiB = matched.reduce(0.0) { $0 + ($1.rusage?.rssMiB ?? 0.0) }
            result.append(ProtectedSnapshot(
                id: def.id,
                name: def.name,
                reason: def.reason,
                rssMiB: (rssMiB * 10).rounded() / 10,
                processCount: matched.count,
                protectionLevel: .systemForbidden
            ))
        }

        return result.sorted { $0.rssMiB > $1.rssMiB }
    }

    private func isRuleTargetSystemForbidden(_ rule: TargetRule) -> Bool {
        for bid in rule.identity.allBundleIDs {
            if HardcodedProtectionPolicy.evaluate(bundleOrSigningID: bid, execPath: "", bundlePath: nil).isSystemForbidden {
                return true
            }
        }
        for proc in rule.identity.processes where proc.onRefresh != .neverTouch && proc.onRefresh != .observeOnly {
            let path = proc.exactSystemPath ?? proc.relExec ?? ""
            if HardcodedProtectionPolicy.evaluate(bundleOrSigningID: proc.signingId, execPath: path, bundlePath: nil).isSystemForbidden {
                return true
            }
        }
        return false
    }

    private func discoverRunningAppBundles(
        from userProcesses: [ProcessIdentity],
        runtimeSamples: [Int32: ProcessRuntimeSample],
        coveredBundleIDs: Set<String>,
        coveredBundleURLs: Set<URL>,
        callerUID: UInt32
    ) -> (
        dynamicOrdered: [DiscoveredAppEntry],
        dynamicByID: [String: DiscoveredAppEntry]
    ) {
        var groupedProcs: [URL: [ProcessIdentity]] = [:]
        for proc in userProcesses {
            guard let topURL = Self.topLevelAppBundleURL(forExecutablePath: proc.execPath)?.standardizedFileURL else {
                continue
            }
            groupedProcs[topURL, default: []].append(proc)
        }

        var rawEntries: [(topURL: URL, groupProcs: [ProcessIdentity], mainProc: ProcessIdentity, bundleID: String, verdict: ProtectionVerdict, totalRSS: Double, elapsedMax: Int?, displayName: String, relExec: String)] = []
        var bundleCountByID: [String: Int] = [:]

        for topURL in groupedProcs.keys.sorted(by: { $0.path < $1.path }) {
            guard let groupProcs = groupedProcs[topURL] else { continue }
            if coveredBundleURLs.contains(topURL) {
                continue
            }

            let macOSPrefix = topURL.path + "/Contents/MacOS/"
            let mainCandidates = groupProcs.filter { proc in
                guard proc.bundleURL?.standardizedFileURL == topURL,
                      proc.execPath.hasPrefix(macOSPrefix) else {
                    return false
                }
                let remainder = proc.execPath.dropFirst(macOSPrefix.count)
                return !remainder.contains("/")
            }
            let expectedBundleExecName = topURL.deletingPathExtension().lastPathComponent
            guard let mainProc = mainCandidates.sorted(by: { lhs, rhs in
                let lhsMatchesName = URL(fileURLWithPath: lhs.execPath).lastPathComponent == expectedBundleExecName
                let rhsMatchesName = URL(fileURLWithPath: rhs.execPath).lastPathComponent == expectedBundleExecName
                if lhsMatchesName != rhsMatchesName {
                    return lhsMatchesName
                }
                if (lhs.ppid == 1) != (rhs.ppid == 1) {
                    return lhs.ppid == 1
                }
                return lhs.pid < rhs.pid
            }).first else {
                continue
            }

            guard let bundleID = mainProc.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !bundleID.isEmpty,
                  !coveredBundleIDs.contains(bundleID),
                  bundleID != "com.isfhy.resilky" else {
                continue
            }

            let verdict = HardcodedProtectionPolicy.evaluate(mainProc, currentUID: callerUID)
            if verdict.isSystemForbidden {
                continue
            }

            let nonForbiddenProcs = groupProcs.filter {
                !HardcodedProtectionPolicy.evaluate($0, currentUID: callerUID).isSystemForbidden
            }
            guard !nonForbiddenProcs.isEmpty else { continue }

            let totalRSS = nonForbiddenProcs.reduce(0.0) { $0 + ($1.rusage?.rssMiB ?? 0.0) }
            let roundedRSS = (totalRSS * 10).rounded() / 10
            let elapsedMax = nonForbiddenProcs.compactMap { proc -> Int? in
                guard let sec = runtimeSamples[proc.pid]?.elapsedSeconds else { return nil }
                return Int(sec.rounded())
            }.max()

            let displayName = topURL.deletingPathExtension().lastPathComponent
            let relExec = String(mainProc.execPath.dropFirst(topURL.path.count + 1))
            let isAppleApp = bundleID.hasPrefix("com.apple.") || topURL.path.hasPrefix("/System/")
            guard !isAppleApp,
                  !verdict.isProtected,
                  Self.isDiscoverableThirdPartyAppBundle(topURL),
                  roundedRSS >= 20.0 else {
                continue
            }

            bundleCountByID[bundleID, default: 0] += 1
            rawEntries.append((
                topURL: topURL,
                groupProcs: nonForbiddenProcs,
                mainProc: mainProc,
                bundleID: bundleID,
                verdict: verdict,
                totalRSS: roundedRSS,
                elapsedMax: elapsedMax,
                displayName: displayName,
                relExec: relExec
            ))
        }

        var dynamicOrdered: [DiscoveredAppEntry] = []
        var dynamicByID: [String: DiscoveredAppEntry] = [:]

        for item in rawEntries {
            let slug = Self.sanitizedTargetSlug(item.bundleID)
            let isMultiCopy = (bundleCountByID[item.bundleID] ?? 0) > 1
            var targetID = isMultiCopy
                ? "dyn_\(slug)_\(Self.shortPathHash8(item.topURL.path))"
                : "dyn_" + slug
            if dynamicByID[targetID] != nil {
                targetID = "dyn_\(slug)_\(Self.shortPathHash8(item.topURL.path))"
                var suffix = 2
                while dynamicByID[targetID] != nil {
                    targetID = "dyn_\(slug)_\(Self.shortPathHash8(item.topURL.path))_\(suffix)"
                    suffix += 1
                }
            }
            let pathHint = isMultiCopy ? Self.sanitizedBundlePathHint(item.topURL) : nil
            let rule = TargetRule(
                id: targetID,
                adapterId: .gracefulQuitReopen,
                tier: .optional,
                defaultChecked: false,
                alwaysShow: false,
                os: RuleOSRequirement(min: "14.0"),
                identity: RuleIdentity(
                    bundleId: item.bundleID,
                    applePlatform: false,
                    processes: [RuleProcessSpec(role: "main", relExec: item.relExec, signingId: nil, onRefresh: .gracefulQuitAndReopen)]
                ),
                guards: [],
                thresholdMB: 20,
                i18n: [:]
            )
            let entry = DiscoveredAppEntry(
                rule: rule,
                bundleURL: item.topURL,
                bundleID: item.bundleID,
                displayName: item.displayName,
                protectionVerdict: item.verdict,
                totalRSSMiB: item.totalRSS,
                processCount: item.groupProcs.count,
                maxElapsedSeconds: item.elapsedMax,
                mainProcess: item.mainProc,
                hasMultiCopyConflict: isMultiCopy,
                bundlePathHint: pathHint
            )
            dynamicByID[targetID] = entry
            dynamicOrdered.append(entry)
        }

        dynamicOrdered.sort {
            if $0.totalRSSMiB != $1.totalRSSMiB {
                return $0.totalRSSMiB > $1.totalRSSMiB
            }
            return $0.bundleURL.path < $1.bundleURL.path
        }
        return (dynamicOrdered, dynamicByID)
    }

    private func resolveDiscoveredTargetForPlan(
        entry: DiscoveredAppEntry,
        userProcesses: [ProcessIdentity],
        callerUID: UInt32,
        actionOverride: TargetActionOverride? = nil
    ) -> PlannedTargetGroup {
        let boundURL = entry.bundleURL.standardizedFileURL
        let groupProcs = userProcesses.filter {
            Self.topLevelAppBundleURL(forExecutablePath: $0.execPath)?.standardizedFileURL == boundURL &&
            !HardcodedProtectionPolicy.evaluate($0, currentUID: callerUID).isSystemForbidden
        }

        // Strict triplet match only: do not silently bind to a restarted/different instance at the same path
        guard let mainProc = groupProcs.first(where: { $0.matchesTriplet(entry.mainProcess) }) else {
            let hasReplacement = groupProcs.contains {
                $0.execPath == entry.mainProcess.execPath &&
                $0.bundleURL?.standardizedFileURL == boundURL
            }
            return PlannedTargetGroup(
                rule: entry.rule,
                processes: [],
                conflictReason: hasReplacement ? .identityChanged : .notRunning
            )
        }

        let liveSig = signatureVerifier.verifyRunningProcess(pid: mainProc.pid) ?? mainProc.signature
        let enrichedMain = ProcessIdentity(
            pid: mainProc.pid,
            ppid: mainProc.ppid,
            uid: mainProc.uid,
            startTimeSec: mainProc.startTimeSec,
            startTimeUsec: mainProc.startTimeUsec,
            execPath: mainProc.execPath,
            bundleURL: mainProc.bundleURL,
            bundleIdentifier: mainProc.bundleIdentifier,
            signature: liveSig,
            rusage: mainProc.rusage
        )

        let verdict = HardcodedProtectionPolicy.evaluate(enrichedMain, currentUID: callerUID)
        if verdict.isProtected {
            return PlannedTargetGroup(rule: entry.rule, processes: [], conflictReason: .protectedByHardcodedPolicy)
        }

        let diskSig = signatureVerifier.verifyBundleOnDisk(at: boundURL)
        if let diskSig, let liveSig {
            guard diskSig.isValid, liveSig.isValid,
                  diskSig.isApplePlatform == liveSig.isApplePlatform,
                  diskSig.teamIdentifier == liveSig.teamIdentifier,
                  let dSid = diskSig.signingIdentifier, !dSid.isEmpty,
                  let lSid = liveSig.signingIdentifier, !lSid.isEmpty,
                  dSid == lSid else {
                return PlannedTargetGroup(rule: entry.rule, processes: [], conflictReason: .bundleConflictOrUpgrading)
            }
        }
        guard let sig = diskSig ?? liveSig,
              sig.isValid,
              let canonicalSigningID = sig.signingIdentifier,
              !canonicalSigningID.isEmpty else {
            return PlannedTargetGroup(rule: entry.rule, processes: [], conflictReason: .bundleConflictOrUpgrading)
        }

        let allowedSigningIDs: Set<String> = [canonicalSigningID]
        let totalRSS = groupProcs.reduce(0.0) { $0 + ($1.rusage?.rssMiB ?? 0.0) }
        let roundedRSS = (totalRSS * 10).rounded() / 10

        let effectiveAction: ProcessRefreshAction = (actionOverride == .restart) ? .gracefulQuitAndReopen : .gracefulQuitOnly
        let planned = PlannedProcessTarget(
            targetID: entry.rule.id,
            snapshotIdentity: enrichedMain,
            expectedBundleID: entry.bundleID,
            expectedTeamID: sig.teamIdentifier,
            requireApplePlatform: sig.isApplePlatform,
            allowedSigningIDs: allowedSigningIDs,
            boundBundleURL: boundURL,
            actionMode: effectiveAction,
            beforeRSSMiB: roundedRSS,
            allowDynamicSignatureBinding: true
        )
        return PlannedTargetGroup(rule: entry.rule, processes: [planned], conflictReason: nil)
    }

    private static func shortPathHash8(_ path: String) -> String {
        var h: UInt32 = 2166136261
        for byte in path.utf8 {
            h ^= UInt32(byte)
            h = h &* 16777619
        }
        return String(format: "%08x", h)
    }

    private static func sanitizedBundlePathHint(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    public static func topLevelAppBundleURL(forExecutablePath execPath: String) -> URL? {
        if execPath.contains("/Library/Containers/") || execPath.contains("/Library/Group Containers/") {
            return nil
        }
        let std = URL(fileURLWithPath: execPath).standardizedFileURL
        let components = std.pathComponents
        guard components.count > 1 else { return nil }
        for (idx, comp) in components.enumerated() where idx > 0 && comp.hasSuffix(".app") {
            let prefix = components[0...idx]
            return NSURL.fileURL(withPathComponents: Array(prefix))?.standardizedFileURL
        }
        return nil
    }

    public static func isDiscoverableThirdPartyAppBundle(_ bundleURL: URL) -> Bool {
        let path = bundleURL.standardizedFileURL.path
        guard path.hasSuffix(".app"), !path.contains(".app/Contents/") else {
            return false
        }
        if path.hasPrefix("/System/") || path.hasPrefix("/Library/") {
            return false
        }
        if path.hasPrefix("/Applications/") || path.hasPrefix("/opt/homebrew/Caskroom/") || path.hasPrefix("/usr/local/Caskroom/") {
            return true
        }
        if path.hasPrefix("/Users/") && path.contains("/Applications/") {
            return true
        }
        return false
    }

    public static func sanitizedTargetSlug(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(min(raw.count, 48))
        for scalar in raw.unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else if ("A"..."Z").contains(scalar) {
                result.unicodeScalars.append(UnicodeScalar(scalar.value + 32)!)
            } else if result.last != "_" {
                result.append("_")
            }
            if result.count >= 48 { break }
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return trimmed.isEmpty ? "app" : trimmed
    }

    private func computeHealthScore(metrics: SystemMetrics, targets: [TargetSnapshot]) -> Int {
        var score = 100
        if metrics.memoryFreePercent < 50 {
            score -= (50 - metrics.memoryFreePercent) / 2
        }
        if metrics.load1m > Double(metrics.cpuCores) * 0.5 {
            score -= 12
        }
        if metrics.windowServerCPUPercent > 85.0 {
            score -= 12
        }
        if targets.first(where: { $0.id == "sogou_input" })?.rssMiB ?? 0 > 200 {
            score -= 8
        }
        if targets.first(where: { $0.id == "quicklook" })?.rssMiB ?? 0 > 400 {
            score -= 6
        }
        return max(35, min(99, score))
    }

    private func unavailableSnapshot(
        now: Date,
        windowGeneration: UInt64,
        session: SystemSessionState,
        reason: String
    ) -> SystemSnapshot {
        SystemSnapshot(
            snapshotID: 0,
            capturedAt: now,
            windowGeneration: windowGeneration,
            sessionState: session,
            availability: .unavailable(reason: reason),
            healthScore: nil,
            healthLabel: "指标不可用",
            targets: [],
            protected: [],
            clues: [],
            canExecute: false
        )
    }

    private func summarizeGroupStep(targetID: String, groupSteps: [StepExecutionResult]) -> StepExecutionResult? {
        ResultReducer.summarizeTargetSteps(targetID: targetID, steps: groupSteps)
    }

    private func rejectedReport(
        planTokenID: UUID?,
        reason: SkipReason,
        orderedIDs: [String]
    ) -> ExecutionReport {
        let steps = orderedIDs.map { id in
            StepExecutionResult(
                targetID: id,
                instanceKey: "",
                outcome: .skipped(reason),
                beforeRSSMiB: nil,
                afterRSSMiB: nil,
                message: "执行计划被拒绝（\(reason.rawValue)）"
            )
        }
        return ExecutionReport(
            planTokenID: planTokenID,
            rejectedReason: reason,
            steps: steps,
            summary: ResultReducer.reduce(steps: steps)
        )
    }
}
