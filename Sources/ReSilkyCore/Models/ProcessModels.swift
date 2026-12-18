// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public struct CodeSignatureInfo: Sendable, Equatable {
    public let isValid: Bool
    public let isApplePlatform: Bool
    public let signingIdentifier: String?
    public let teamIdentifier: String?

    public init(
        isValid: Bool,
        isApplePlatform: Bool,
        signingIdentifier: String?,
        teamIdentifier: String?
    ) {
        self.isValid = isValid
        self.isApplePlatform = isApplePlatform
        self.signingIdentifier = signingIdentifier
        self.teamIdentifier = teamIdentifier
    }
}

public enum ProcessLiveness: Sendable, Equatable {
    case alive
    case exited
    case unknown
}

public enum InputWindowProbeResult: Sendable, Equatable {
    case clear
    case visibleWindow
    case unavailable
}

public struct ProcessRusagePoint: Sendable, Equatable {
    public let pid: Int32
    public let startTimeSec: Int64
    public let startTimeUsec: Int32
    public let userTimeNs: UInt64
    public let systemTimeNs: UInt64
    public let diskReadBytes: UInt64
    public let diskWriteBytes: UInt64
    public let residentBytes: UInt64
    public let physFootprintBytes: UInt64
    public let executableName: String

    public init(
        pid: Int32,
        startTimeSec: Int64,
        startTimeUsec: Int32,
        userTimeNs: UInt64,
        systemTimeNs: UInt64,
        diskReadBytes: UInt64,
        diskWriteBytes: UInt64,
        residentBytes: UInt64,
        physFootprintBytes: UInt64,
        executableName: String = ""
    ) {
        self.pid = pid
        self.startTimeSec = startTimeSec
        self.startTimeUsec = startTimeUsec
        self.userTimeNs = userTimeNs
        self.systemTimeNs = systemTimeNs
        self.diskReadBytes = diskReadBytes
        self.diskWriteBytes = diskWriteBytes
        self.residentBytes = residentBytes
        self.physFootprintBytes = physFootprintBytes
        self.executableName = executableName
    }

    public var totalCPUTimeNs: UInt64 {
        userTimeNs &+ systemTimeNs
    }

    public var totalDiskIOBytes: UInt64 {
        diskReadBytes &+ diskWriteBytes
    }

    public var rssMiB: Double {
        Double(residentBytes) / (1024.0 * 1024.0)
    }
}

public struct ProcessIdentity: Sendable, Equatable {
    public let pid: Int32
    public let ppid: Int32
    public let uid: UInt32
    public let startTimeSec: Int64
    public let startTimeUsec: Int32
    public let execPath: String
    public let bundleURL: URL?
    public let bundleIdentifier: String?
    public let signature: CodeSignatureInfo?
    public let rusage: ProcessRusagePoint?

    public init(
        pid: Int32,
        ppid: Int32,
        uid: UInt32,
        startTimeSec: Int64,
        startTimeUsec: Int32,
        execPath: String,
        bundleURL: URL? = nil,
        bundleIdentifier: String? = nil,
        signature: CodeSignatureInfo? = nil,
        rusage: ProcessRusagePoint? = nil
    ) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.startTimeSec = startTimeSec
        self.startTimeUsec = startTimeUsec
        self.execPath = execPath
        self.bundleURL = bundleURL
        self.bundleIdentifier = bundleIdentifier
        self.signature = signature
        self.rusage = rusage
    }

    public var instanceKey: String {
        "\(pid):\(startTimeSec).\(startTimeUsec)"
    }

    public var executableName: String {
        URL(fileURLWithPath: execPath).lastPathComponent
    }

    public func matchesTriplet(_ other: ProcessIdentity) -> Bool {
        pid == other.pid &&
        uid == other.uid &&
        startTimeSec == other.startTimeSec &&
        startTimeUsec == other.startTimeUsec &&
        execPath == other.execPath
    }
}

public struct SystemSessionState: Sendable, Equatable {
    public let callerUID: UInt32
    public let consoleSessionID: UInt32
    public let isScreenLocked: Bool
    public let wakeEpoch: UInt64

    public init(
        callerUID: UInt32,
        consoleSessionID: UInt32,
        isScreenLocked: Bool,
        wakeEpoch: UInt64
    ) {
        self.callerUID = callerUID
        self.consoleSessionID = consoleSessionID
        self.isScreenLocked = isScreenLocked
        self.wakeEpoch = wakeEpoch
    }
}

public struct PlanToken: Sendable, Equatable {
    public let id: UUID
    public let windowGeneration: UInt64
    public let createdAt: Date
    public let sessionState: SystemSessionState

    public init(
        id: UUID = UUID(),
        windowGeneration: UInt64,
        createdAt: Date,
        sessionState: SystemSessionState
    ) {
        self.id = id
        self.windowGeneration = windowGeneration
        self.createdAt = createdAt
        self.sessionState = sessionState
    }
}

public enum TargetActionOverride: String, Sendable, Equatable {
    case quitOnly
    case restart
}

public enum ProcessRefreshAction: String, Sendable, Equatable, Decodable {
    case sigterm
    case gracefulQuitAndReopen
    case gracefulQuitOnly
    case observeOnly
    case neverTouch
}

public struct PlannedProcessTarget: Sendable, Equatable {
    public let targetID: String
    public let snapshotIdentity: ProcessIdentity
    public let expectedBundleID: String
    public let expectedTeamID: String?
    public let requireApplePlatform: Bool
    public let allowedSigningIDs: Set<String>
    public let boundBundleURL: URL?
    public let actionMode: ProcessRefreshAction
    public let beforeRSSMiB: Double?
    public let allowDynamicSignatureBinding: Bool

    public init(
        targetID: String,
        snapshotIdentity: ProcessIdentity,
        expectedBundleID: String,
        expectedTeamID: String?,
        requireApplePlatform: Bool,
        allowedSigningIDs: Set<String>,
        boundBundleURL: URL?,
        actionMode: ProcessRefreshAction,
        beforeRSSMiB: Double?,
        allowDynamicSignatureBinding: Bool = false
    ) {
        self.targetID = targetID
        self.snapshotIdentity = snapshotIdentity
        self.expectedBundleID = expectedBundleID
        self.expectedTeamID = expectedTeamID
        self.requireApplePlatform = requireApplePlatform
        self.allowedSigningIDs = allowedSigningIDs
        self.boundBundleURL = boundBundleURL
        self.actionMode = actionMode
        self.beforeRSSMiB = beforeRSSMiB
        self.allowDynamicSignatureBinding = allowDynamicSignatureBinding
    }
}

public struct PlannedTargetGroup: Sendable, Equatable {
    public let rule: TargetRule
    public let processes: [PlannedProcessTarget]
    public let conflictReason: SkipReason?

    public init(
        rule: TargetRule,
        processes: [PlannedProcessTarget],
        conflictReason: SkipReason? = nil
    ) {
        self.rule = rule
        self.processes = processes
        self.conflictReason = conflictReason
    }
}

public struct SynologyLogStat: Sendable, Equatable {
    public enum Status: String, Sendable, Equatable {
        case available
        case missing
        case unreadable
    }

    public let status: Status
    public let modificationDate: Date?
    public let inode: UInt64?
    public let sizeBytes: UInt64?

    public init(
        status: Status,
        modificationDate: Date? = nil,
        inode: UInt64? = nil,
        sizeBytes: UInt64? = nil
    ) {
        self.status = status
        self.modificationDate = modificationDate
        self.inode = inode
        self.sizeBytes = sizeBytes
    }

    public static let missing = SynologyLogStat(status: .missing)
    public static let unreadable = SynologyLogStat(status: .unreadable)
}

public struct SynologyBaselineSnapshot: Sendable, Equatable {
    public let capturedAt: Date
    public let capturedMonotonicSeconds: Double?
    public let logStat: SynologyLogStat
    public let daemonSamples: [ProcessRusagePoint]

    public init(
        capturedAt: Date,
        capturedMonotonicSeconds: Double? = nil,
        logStat: SynologyLogStat,
        daemonSamples: [ProcessRusagePoint]
    ) {
        self.capturedAt = capturedAt
        self.capturedMonotonicSeconds = capturedMonotonicSeconds
        self.logStat = logStat
        self.daemonSamples = daemonSamples
    }
}

public struct ExecutionPlan: Sendable, Equatable {
    public let token: PlanToken
    public let orderedTargetIDs: [String]
    public let targetSelections: [String: PlannedTargetGroup]
    public let confirmedRepairTargetIDs: Set<String>
    public let confirmedSingleAppTargetIDs: Set<String>
    public let t0SynologySample: SynologyBaselineSnapshot?

    public init(
        token: PlanToken,
        orderedTargetIDs: [String],
        targetSelections: [String: PlannedTargetGroup],
        confirmedRepairTargetIDs: Set<String>,
        confirmedSingleAppTargetIDs: Set<String> = [],
        t0SynologySample: SynologyBaselineSnapshot?
    ) {
        self.token = token
        self.orderedTargetIDs = orderedTargetIDs
        self.targetSelections = targetSelections
        self.confirmedRepairTargetIDs = confirmedRepairTargetIDs
        self.confirmedSingleAppTargetIDs = confirmedSingleAppTargetIDs
        self.t0SynologySample = t0SynologySample
    }
}
