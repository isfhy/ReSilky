// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public struct SystemMetrics: Sendable, Equatable {
    public let osVersion: String
    public let hardwareModelCode: String
    public let hardwareModelName: String
    public let uptimeSeconds: Int
    public let cpuCores: Int
    public let physicalMemoryBytes: UInt64
    public let memoryFreePercent: Int
    public let swapUsedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let load1m: Double
    public let load5m: Double
    public let load15m: Double
    public let windowServerCPUPercent: Double
    public let windowServerRSSMiB: Double
    public let totalProcessCount: Int

    public init(
        osVersion: String,
        hardwareModelCode: String,
        hardwareModelName: String,
        uptimeSeconds: Int,
        cpuCores: Int,
        physicalMemoryBytes: UInt64,
        memoryFreePercent: Int,
        swapUsedBytes: UInt64,
        swapTotalBytes: UInt64,
        load1m: Double,
        load5m: Double,
        load15m: Double,
        windowServerCPUPercent: Double,
        windowServerRSSMiB: Double,
        totalProcessCount: Int
    ) {
        self.osVersion = osVersion
        self.hardwareModelCode = hardwareModelCode
        self.hardwareModelName = hardwareModelName
        self.uptimeSeconds = uptimeSeconds
        self.cpuCores = cpuCores
        self.physicalMemoryBytes = physicalMemoryBytes
        self.memoryFreePercent = memoryFreePercent
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.load1m = load1m
        self.load5m = load5m
        self.load15m = load15m
        self.windowServerCPUPercent = windowServerCPUPercent
        self.windowServerRSSMiB = windowServerRSSMiB
        self.totalProcessCount = totalProcessCount
    }
}

public enum SnapshotAvailability: Sendable, Equatable {
    case available(SystemMetrics)
    case unavailable(reason: String)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    public var metrics: SystemMetrics? {
        if case .available(let m) = self { return m }
        return nil
    }

    public var unavailableReason: String? {
        if case .unavailable(let r) = self { return r }
        return nil
    }
}

public enum TargetSourceKind: String, Sendable, Equatable {
    case verifiedRule
    case dynamicApp
}

public struct TargetSnapshot: Sendable, Equatable {
    public let id: String
    public let tier: RuleTier
    public let sourceKind: TargetSourceKind
    public let hasDedicatedGuardrail: Bool
    public let bundleIdentifier: String?
    public let defaultChecked: Bool
    public let alwaysShow: Bool
    public let installed: Bool
    public let running: Bool
    public let rssMiB: Double
    public let processCount: Int
    public let boundBundleURL: URL?
    public let hasMultiCopyConflict: Bool
    public let bundlePathHint: String?
    public let maxElapsedSeconds: Int?
    public let i18nZh: RuleI18nEntry
    public let i18nZhHant: RuleI18nEntry
    public let i18nEn: RuleI18nEntry

    public init(
        id: String,
        tier: RuleTier,
        sourceKind: TargetSourceKind = .verifiedRule,
        hasDedicatedGuardrail: Bool = false,
        bundleIdentifier: String? = nil,
        defaultChecked: Bool,
        alwaysShow: Bool,
        installed: Bool,
        running: Bool,
        rssMiB: Double,
        processCount: Int,
        boundBundleURL: URL?,
        hasMultiCopyConflict: Bool,
        bundlePathHint: String? = nil,
        maxElapsedSeconds: Int? = nil,
        i18nZh: RuleI18nEntry,
        i18nZhHant: RuleI18nEntry? = nil,
        i18nEn: RuleI18nEntry
    ) {
        self.id = id
        self.tier = tier
        self.sourceKind = sourceKind
        self.hasDedicatedGuardrail = hasDedicatedGuardrail
        self.bundleIdentifier = bundleIdentifier
        self.defaultChecked = defaultChecked
        self.alwaysShow = alwaysShow
        self.installed = installed
        self.running = running
        self.rssMiB = rssMiB
        self.processCount = processCount
        self.boundBundleURL = boundBundleURL
        self.hasMultiCopyConflict = hasMultiCopyConflict
        self.bundlePathHint = bundlePathHint
        self.maxElapsedSeconds = maxElapsedSeconds
        self.i18nZh = i18nZh
        self.i18nZhHant = i18nZhHant ?? i18nZh
        self.i18nEn = i18nEn
    }
}

public struct ExecutionProgressEvent: Sendable, Equatable {
    public let phase: String
    public let targetID: String
    public let message: String
    public let level: String
    public let step: StepExecutionResult?

    public init(
        phase: String,
        targetID: String,
        message: String,
        level: String,
        step: StepExecutionResult? = nil
    ) {
        self.phase = phase
        self.targetID = targetID
        self.message = message
        self.level = level
        self.step = step
    }
}

public struct ProtectedSnapshot: Sendable, Equatable {
    public let id: String
    public let name: String
    public let reason: String
    public let rssMiB: Double
    public let processCount: Int
    public let protectionLevel: ProtectionLevel

    public init(
        id: String = "",
        name: String,
        reason: String,
        rssMiB: Double,
        processCount: Int,
        protectionLevel: ProtectionLevel = .systemForbidden
    ) {
        self.id = id.isEmpty ? name : id
        self.name = name
        self.reason = reason
        self.rssMiB = rssMiB
        self.processCount = processCount
        self.protectionLevel = protectionLevel
    }
}

public enum ResourceClueCategory: String, Sendable, Equatable {
    case longRunningCLI
    case systemIndexingOrMediaAnalysis
    case swapOrProtectedMemoryPressure
    case windowServerLoad
}

public struct ResourceClue: Sendable, Equatable {
    public let category: ResourceClueCategory
    public let title: String
    public let detail: String
    public let processName: String?
    public let pid: Int32?
    public let primaryValue: Double?
    public let secondaryValue: Double?

    public init(
        category: ResourceClueCategory,
        title: String,
        detail: String,
        processName: String? = nil,
        pid: Int32? = nil,
        primaryValue: Double? = nil,
        secondaryValue: Double? = nil
    ) {
        self.category = category
        self.title = title
        self.detail = detail
        self.processName = processName
        self.pid = pid
        self.primaryValue = primaryValue
        self.secondaryValue = secondaryValue
    }
}

public struct SystemSnapshot: Sendable, Equatable {
    public let snapshotID: UInt64
    public let capturedAt: Date
    public let windowGeneration: UInt64
    public let sessionState: SystemSessionState
    public let availability: SnapshotAvailability
    public let healthScore: Int?
    public let healthLabel: String
    public let targets: [TargetSnapshot]
    public let protected: [ProtectedSnapshot]
    public let clues: [ResourceClue]
    public let canExecute: Bool

    public init(
        snapshotID: UInt64 = 0,
        capturedAt: Date,
        windowGeneration: UInt64,
        sessionState: SystemSessionState,
        availability: SnapshotAvailability,
        healthScore: Int?,
        healthLabel: String,
        targets: [TargetSnapshot],
        protected: [ProtectedSnapshot],
        clues: [ResourceClue],
        canExecute: Bool
    ) {
        self.snapshotID = snapshotID
        self.capturedAt = capturedAt
        self.windowGeneration = windowGeneration
        self.sessionState = sessionState
        self.availability = availability
        self.healthScore = healthScore
        self.healthLabel = healthLabel
        self.targets = targets
        self.protected = protected
        self.clues = clues
        self.canExecute = canExecute
    }
}
