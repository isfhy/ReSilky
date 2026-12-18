// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public struct ProcessRuntimeSample: Sendable, Equatable {
    public let pid: Int32
    public let uid: UInt32
    public let rssMiB: Double
    public let cpuPercent: Double
    public let elapsedSeconds: TimeInterval
    public let executablePath: String

    public init(
        pid: Int32,
        uid: UInt32,
        rssMiB: Double,
        cpuPercent: Double,
        elapsedSeconds: TimeInterval,
        executablePath: String
    ) {
        self.pid = pid
        self.uid = uid
        self.rssMiB = rssMiB
        self.cpuPercent = cpuPercent
        self.elapsedSeconds = elapsedSeconds
        self.executablePath = executablePath
    }
}

public protocol ProcessInspecting: Sendable {
    func listUserProcesses(uid: UInt32) throws -> [ProcessIdentity]
    func listSystemOverviewProcesses() throws -> [ProcessIdentity]
    func captureProcessListsForSnapshot(uid: UInt32) throws -> (user: [ProcessIdentity], overview: [ProcessIdentity])
    func listUserProcessesWithoutSignature(uid: UInt32) throws -> [ProcessIdentity]
    func inspectProcess(pid: Int32) -> ProcessIdentity?
    func inspectSynologyDaemons(uid: UInt32) -> [ProcessRusagePoint]
    func sampleReadOnlyRuntimeMetrics() -> [Int32: ProcessRuntimeSample]
    func captureReadOnlyRuntimeMetrics() throws -> [Int32: ProcessRuntimeSample]
}

public extension ProcessInspecting {
    func captureProcessListsForSnapshot(uid: UInt32) throws -> (user: [ProcessIdentity], overview: [ProcessIdentity]) {
        let user = try listUserProcesses(uid: uid)
        let overview = (try? listSystemOverviewProcesses()) ?? user
        return (user, overview)
    }

    func listUserProcessesWithoutSignature(uid: UInt32) throws -> [ProcessIdentity] {
        try listUserProcesses(uid: uid)
    }

    func sampleReadOnlyRuntimeMetrics() -> [Int32: ProcessRuntimeSample] {
        [:]
    }

    func captureReadOnlyRuntimeMetrics() throws -> [Int32: ProcessRuntimeSample] {
        sampleReadOnlyRuntimeMetrics()
    }
}

public protocol CodeSignatureVerifying: Sendable {
    func verifyRunningProcess(pid: Int32) -> CodeSignatureInfo?
    func verifyBundleOnDisk(at url: URL) -> CodeSignatureInfo?
}

public protocol GuardrailProbing: Sendable {
    func statSynologyDaemonLog() -> SynologyLogStat
    func hasVisibleInputMethodWindow(bundleId: String) -> Bool
    func probeVisibleInputMethodWindow(bundleId: String) -> InputWindowProbeResult
}

public extension GuardrailProbing {
    func probeVisibleInputMethodWindow(bundleId: String) -> InputWindowProbeResult {
        hasVisibleInputMethodWindow(bundleId: bundleId) ? .visibleWindow : .clear
    }

    func hasVisibleInputMethodWindow(bundleId: String) -> Bool {
        probeVisibleInputMethodWindow(bundleId: bundleId) != .clear
    }
}

public protocol ProcessActionControlling: Sendable {
    func sendSigterm(pid: Int32) -> Int32
    func isIgnoringSigterm(pid: Int32) -> Bool
    func sendInterruptToAppleService(pid: Int32) -> Int32
    func requestGracefulTerminate(identity: ProcessIdentity) -> Bool
    func isProcessAlive(pid: Int32, startTimeSec: Int64, startTimeUsec: Int32) -> Bool
    func checkProcessLiveness(pid: Int32, startTimeSec: Int64, startTimeUsec: Int32) -> ProcessLiveness
    func reopenApplication(at url: URL) -> Bool
}

public extension ProcessActionControlling {
    func isIgnoringSigterm(pid: Int32) -> Bool {
        false
    }

    func sendInterruptToAppleService(pid: Int32) -> Int32 {
        1
    }

    func checkProcessLiveness(pid: Int32, startTimeSec: Int64, startTimeUsec: Int32) -> ProcessLiveness {
        isProcessAlive(pid: pid, startTimeSec: startTimeSec, startTimeUsec: startTimeUsec) ? .alive : .exited
    }
}

public protocol AppDiscoveryProviding: Sendable {
    func installedApplicationURLs(forBundleIdentifier bundleId: String) -> [URL]
}

public protocol SystemSessionChecking: Sendable {
    func currentSessionState() -> SystemSessionState
}

public protocol SystemMetricsCollecting: Sendable {
    func collectMetrics(from processes: [ProcessIdentity]) -> SnapshotAvailability
    func collectMetrics(
        from processes: [ProcessIdentity],
        runtimeSamples: [Int32: ProcessRuntimeSample]
    ) -> SnapshotAvailability
}

public extension SystemMetricsCollecting {
    func collectMetrics(
        from processes: [ProcessIdentity],
        runtimeSamples: [Int32: ProcessRuntimeSample]
    ) -> SnapshotAvailability {
        collectMetrics(from: processes)
    }
}

public protocol ClockProviding: Sendable {
    func now() -> Date
    func monotonicNow() -> Double
    func sleep(seconds: Double) async
}

public extension ClockProviding {
    func monotonicNow() -> Double {
        ProcessInfo.processInfo.systemUptime
    }
}

public struct SystemClock: ClockProviding {
    public init() {}

    public func now() -> Date {
        Date()
    }

    public func monotonicNow() -> Double {
        ProcessInfo.processInfo.systemUptime
    }

    public func sleep(seconds: Double) async {
        guard seconds > 0 else { return }
        let ns = UInt64((seconds * 1_000_000_000).rounded())
        try? await Task.sleep(nanoseconds: ns)
    }
}
