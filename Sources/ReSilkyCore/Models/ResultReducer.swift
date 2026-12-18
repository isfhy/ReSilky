// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum SkipReason: String, Error, Sendable, Equatable {
    case notRunning
    case sessionInvalidated
    case identityChanged
    case protectedByHardcodedPolicy
    case bundleConflictOrUpgrading
    case confirmationRequired
    case synologyLogUnavailable
    case synologyLogRecentlyModified
    case synologyLogRotatedOrChanged
    case synologyBurstOrMissingSample
    case synologyDaemonBusyCPU
    case synologyDaemonDiskIOActive
    case activeInputWindowVisible
    case concurrentExecutionRejected
    case invalidOrExpiredPlan
    case nonMainFrameRejected
    case staleWindowGeneration
    case unknownTarget
}

public enum FailureReason: Sendable, Equatable {
    case quitDeclinedOrTimedOut
    case exitTimedOut
    case signalFailed(Int32)
    case reopenFailed(recoveryBundleURL: URL?)
    case snapshotUnavailable(String)
}

public enum StepOutcome: Sendable, Equatable {
    case notRequested
    case skipped(SkipReason)
    case quitConfirmedAndReopened
    case quitConfirmedOnly
    case exitedAwaitingDemand
    case failedOrUnconfirmed(FailureReason)

    public var isActionExecutedAndObserved: Bool {
        switch self {
        case .quitConfirmedAndReopened, .quitConfirmedOnly, .exitedAwaitingDemand:
            return true
        case .notRequested, .skipped, .failedOrUnconfirmed:
            return false
        }
    }
}

public struct StepExecutionResult: Sendable, Equatable {
    public let targetID: String
    public let instanceKey: String
    public let outcome: StepOutcome
    public let beforeRSSMiB: Double?
    public let afterRSSMiB: Double?
    public let message: String

    public init(
        targetID: String,
        instanceKey: String,
        outcome: StepOutcome,
        beforeRSSMiB: Double?,
        afterRSSMiB: Double?,
        message: String
    ) {
        self.targetID = targetID
        self.instanceKey = instanceKey
        self.outcome = outcome
        self.beforeRSSMiB = beforeRSSMiB
        self.afterRSSMiB = afterRSSMiB
        self.message = message
    }
}

public struct ExecutionSummary: Sendable, Equatable {
    public let completedCount: Int
    public let skippedCount: Int
    public let failedCount: Int
    public let notRequestedCount: Int
    public let comparableInstanceCount: Int
    public let hasComparableResult: Bool
    public let beforeRSSMiB: Double?
    public let afterRSSMiB: Double?
    public let deltaRSSMiB: Double?
    public let headline: String

    public init(
        completedCount: Int,
        skippedCount: Int,
        failedCount: Int,
        notRequestedCount: Int,
        comparableInstanceCount: Int,
        hasComparableResult: Bool,
        beforeRSSMiB: Double?,
        afterRSSMiB: Double?,
        deltaRSSMiB: Double?,
        headline: String
    ) {
        self.completedCount = completedCount
        self.skippedCount = skippedCount
        self.failedCount = failedCount
        self.notRequestedCount = notRequestedCount
        self.comparableInstanceCount = comparableInstanceCount
        self.hasComparableResult = hasComparableResult
        self.beforeRSSMiB = beforeRSSMiB
        self.afterRSSMiB = afterRSSMiB
        self.deltaRSSMiB = deltaRSSMiB
        self.headline = headline
    }
}

public struct ExecutionReport: Sendable, Equatable {
    public let planTokenID: UUID?
    public let rejectedReason: SkipReason?
    public let steps: [StepExecutionResult]
    public let summary: ExecutionSummary

    public init(
        planTokenID: UUID?,
        rejectedReason: SkipReason? = nil,
        steps: [StepExecutionResult],
        summary: ExecutionSummary
    ) {
        self.planTokenID = planTokenID
        self.rejectedReason = rejectedReason
        self.steps = steps
        self.summary = summary
    }
}

public enum ResultReducer {
    public static func reduce(steps: [StepExecutionResult]) -> ExecutionSummary {
        var seenInstanceKeys = Set<String>()
        var deduplicated: [StepExecutionResult] = []
        deduplicated.reserveCapacity(steps.count)

        for step in steps {
            if step.instanceKey.isEmpty {
                deduplicated.append(step)
                continue
            }
            if seenInstanceKeys.insert(step.instanceKey).inserted {
                deduplicated.append(step)
            }
        }

        var completedCount = 0
        var skippedCount = 0
        var failedCount = 0
        var notRequestedCount = 0

        var comparableCount = 0
        var beforeSum = 0.0
        var afterSum = 0.0

        for step in deduplicated {
            switch step.outcome {
            case .notRequested:
                notRequestedCount += 1
            case .skipped:
                skippedCount += 1
            case .quitConfirmedAndReopened, .quitConfirmedOnly, .exitedAwaitingDemand:
                completedCount += 1
                if let before = step.beforeRSSMiB, let after = step.afterRSSMiB {
                    comparableCount += 1
                    beforeSum += before
                    afterSum += after
                }
            case .failedOrUnconfirmed:
                failedCount += 1
            }
        }

        let failPart = failedCount > 0 ? "，未确认 \(failedCount) 项" : ""

        if comparableCount == 0 {
            let headline = "完成 \(completedCount) 项，跳过 \(skippedCount) 项\(failPart)（无可比较结果）"
            return ExecutionSummary(
                completedCount: completedCount,
                skippedCount: skippedCount,
                failedCount: failedCount,
                notRequestedCount: notRequestedCount,
                comparableInstanceCount: 0,
                hasComparableResult: false,
                beforeRSSMiB: nil,
                afterRSSMiB: nil,
                deltaRSSMiB: nil,
                headline: headline
            )
        }

        let roundedBefore = (beforeSum * 10).rounded() / 10
        let roundedAfter = (afterSum * 10).rounded() / 10
        let rawDelta = ((afterSum - beforeSum) * 10).rounded() / 10
        let delta = abs(rawDelta) < 0.05 ? 0.0 : rawDelta
        let sign = delta > 0 ? "+" : ""
        let headline = "完成 \(completedCount) 项，跳过 \(skippedCount) 项\(failPart)，实测内存变化 \(sign)\(String(format: "%.1f", delta)) MiB"

        return ExecutionSummary(
            completedCount: completedCount,
            skippedCount: skippedCount,
            failedCount: failedCount,
            notRequestedCount: notRequestedCount,
            comparableInstanceCount: comparableCount,
            hasComparableResult: true,
            beforeRSSMiB: roundedBefore,
            afterRSSMiB: roundedAfter,
            deltaRSSMiB: delta,
            headline: headline
        )
    }

    public static func summarizeTargetSteps(targetID: String, steps: [StepExecutionResult]) -> StepExecutionResult? {
        guard !steps.isEmpty else { return nil }
        if steps.count == 1 {
            return steps[0]
        }

        var seenInstanceKeys = Set<String>()
        var deduplicated: [StepExecutionResult] = []
        deduplicated.reserveCapacity(steps.count)
        for step in steps {
            if step.instanceKey.isEmpty {
                deduplicated.append(step)
                continue
            }
            if seenInstanceKeys.insert(step.instanceKey).inserted {
                deduplicated.append(step)
            }
        }

        let completed = deduplicated.filter { $0.outcome.isActionExecutedAndObserved }
        let failed = deduplicated.filter {
            if case .failedOrUnconfirmed = $0.outcome { return true }
            return false
        }
        let skipped = deduplicated.filter {
            if case .skipped = $0.outcome { return true }
            return false
        }

        var pairedBeforeSum = 0.0
        var pairedAfterSum = 0.0
        var pairedCount = 0
        for step in completed {
            if let before = step.beforeRSSMiB, let after = step.afterRSSMiB {
                pairedCount += 1
                pairedBeforeSum += before
                pairedAfterSum += after
            }
        }
        let beforeSum: Double? = pairedCount > 0 ? (pairedBeforeSum * 10).rounded() / 10 : nil
        let afterSum: Double? = pairedCount > 0 ? (pairedAfterSum * 10).rounded() / 10 : nil
        let joinedKey = deduplicated.map(\.instanceKey).filter { !$0.isEmpty }.joined(separator: ",")

        if !completed.isEmpty && failed.isEmpty && skipped.isEmpty {
            let outcome: StepOutcome
            let msg: String
            if completed.contains(where: { $0.outcome == .quitConfirmedAndReopened }) {
                outcome = .quitConfirmedAndReopened
                msg = "已确认退出并重建（\(completed.count) 个进程）"
            } else if completed.contains(where: { $0.outcome == .quitConfirmedOnly }) {
                outcome = .quitConfirmedOnly
                msg = "已确认优雅退出（\(completed.count) 个进程）"
            } else {
                outcome = .exitedAwaitingDemand
                msg = "已确认退出，等待系统按需重拉（\(completed.count) 个进程）"
            }
            return StepExecutionResult(
                targetID: targetID,
                instanceKey: joinedKey,
                outcome: outcome,
                beforeRSSMiB: beforeSum,
                afterRSSMiB: afterSum,
                message: msg
            )
        }

        if !completed.isEmpty && !failed.isEmpty {
            let firstFailed = failed[0]
            return StepExecutionResult(
                targetID: targetID,
                instanceKey: joinedKey,
                outcome: firstFailed.outcome,
                beforeRSSMiB: beforeSum,
                afterRSSMiB: afterSum,
                message: "部分完成：\(completed.count) 个子进程已刷新，\(failed.count) 个未确认（\(firstFailed.message)）"
            )
        }

        if !completed.isEmpty && !skipped.isEmpty {
            let outcome: StepOutcome
            if completed.contains(where: { $0.outcome == .quitConfirmedAndReopened }) {
                outcome = .quitConfirmedAndReopened
            } else if completed.contains(where: { $0.outcome == .quitConfirmedOnly }) {
                outcome = .quitConfirmedOnly
            } else {
                outcome = .exitedAwaitingDemand
            }
            return StepExecutionResult(
                targetID: targetID,
                instanceKey: joinedKey,
                outcome: outcome,
                beforeRSSMiB: beforeSum,
                afterRSSMiB: afterSum,
                message: "已刷新 \(completed.count) 个子进程（另有 \(skipped.count) 个跳过）"
            )
        }

        if let firstFailed = failed.first {
            let skipNote = skipped.isEmpty ? "" : "，另有 \(skipped.count) 个跳过"
            let msg = failed.count > 1
                ? "未确认 \(failed.count) 个进程（\(firstFailed.message)\(skipNote)）"
                : "\(firstFailed.message)\(skipNote)"
            return StepExecutionResult(
                targetID: targetID,
                instanceKey: joinedKey,
                outcome: firstFailed.outcome,
                beforeRSSMiB: nil,
                afterRSSMiB: nil,
                message: msg
            )
        }

        if let first = deduplicated.first {
            let msg = deduplicated.count > 1 ? "\(first.message)（共 \(deduplicated.count) 个进程）" : first.message
            return StepExecutionResult(
                targetID: targetID,
                instanceKey: joinedKey,
                outcome: first.outcome,
                beforeRSSMiB: nil,
                afterRSSMiB: nil,
                message: msg
            )
        }
        return nil
    }

    public static func summarizeByTarget(
        steps: [StepExecutionResult],
        orderedTargetIDs: [String]
    ) -> [StepExecutionResult] {
        var grouped: [String: [StepExecutionResult]] = [:]
        var discoveredOrder: [String] = []
        for step in steps {
            if grouped[step.targetID] == nil {
                discoveredOrder.append(step.targetID)
            }
            grouped[step.targetID, default: []].append(step)
        }

        var result: [StepExecutionResult] = []
        var emitted = Set<String>()

        for id in orderedTargetIDs {
            guard emitted.insert(id).inserted, let targetSteps = grouped[id] else { continue }
            if let summary = summarizeTargetSteps(targetID: id, steps: targetSteps) {
                result.append(summary)
            }
        }
        for id in discoveredOrder where !emitted.contains(id) {
            guard let targetSteps = grouped[id] else { continue }
            if let summary = summarizeTargetSteps(targetID: id, steps: targetSteps) {
                result.append(summary)
            }
        }
        return result
    }
}
