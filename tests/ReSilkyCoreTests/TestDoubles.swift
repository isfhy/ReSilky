// SPDX-License-Identifier: GPL-3.0-only

import Foundation
@testable import ReSilkyCore

final class MockProcessInspector: ProcessInspecting, @unchecked Sendable {
    private let lock = NSLock()
    private var _userProcesses: [ProcessIdentity] = []
    private var _overviewProcesses: [ProcessIdentity] = []
    private var _synologyDaemons: [ProcessRusagePoint] = []
    private var _runtimeSamples: [Int32: ProcessRuntimeSample] = [:]
    private var _runtimeSampleError: Error?
    private var _listError: Error?

    init(
        userProcesses: [ProcessIdentity] = [],
        overviewProcesses: [ProcessIdentity]? = nil,
        synologyDaemons: [ProcessRusagePoint] = []
    ) {
        self._userProcesses = userProcesses
        self._overviewProcesses = overviewProcesses ?? userProcesses
        self._synologyDaemons = synologyDaemons
    }

    func setUserProcesses(_ procs: [ProcessIdentity]) {
        lock.lock()
        _userProcesses = procs
        _overviewProcesses = procs
        lock.unlock()
    }

    func setSynologyDaemons(_ daemons: [ProcessRusagePoint]) {
        lock.lock()
        _synologyDaemons = daemons
        lock.unlock()
    }

    func setRuntimeSamples(_ samples: [Int32: ProcessRuntimeSample]) {
        lock.lock()
        _runtimeSamples = samples
        lock.unlock()
    }

    func setRuntimeSampleError(_ error: Error?) {
        lock.lock()
        _runtimeSampleError = error
        lock.unlock()
    }

    func setListError(_ error: Error?) {
        lock.lock()
        _listError = error
        lock.unlock()
    }

    func listUserProcesses(uid: UInt32) throws -> [ProcessIdentity] {
        lock.lock()
        defer { lock.unlock() }
        if let err = _listError { throw err }
        return _userProcesses.filter { $0.uid == uid }
    }

    func listSystemOverviewProcesses() throws -> [ProcessIdentity] {
        lock.lock()
        defer { lock.unlock() }
        if let err = _listError { throw err }
        return _overviewProcesses
    }

    func inspectProcess(pid: Int32) -> ProcessIdentity? {
        lock.lock()
        defer { lock.unlock() }
        return _userProcesses.first { $0.pid == pid } ?? _overviewProcesses.first { $0.pid == pid }
    }

    func inspectSynologyDaemons(uid: UInt32) -> [ProcessRusagePoint] {
        lock.lock()
        defer { lock.unlock() }
        return _synologyDaemons
    }

    func sampleReadOnlyRuntimeMetrics() -> [Int32: ProcessRuntimeSample] {
        lock.lock()
        defer { lock.unlock() }
        return _runtimeSamples
    }

    func captureReadOnlyRuntimeMetrics() throws -> [Int32: ProcessRuntimeSample] {
        lock.lock()
        defer { lock.unlock() }
        if let err = _runtimeSampleError { throw err }
        return _runtimeSamples
    }
}

final class MockCodeSignatureVerifier: CodeSignatureVerifying, @unchecked Sendable {
    private let lock = NSLock()
    private var _runningSignatures: [Int32: CodeSignatureInfo] = [:]
    private var _diskSignatures: [String: CodeSignatureInfo] = [:]

    func setRunningSignature(pid: Int32, info: CodeSignatureInfo?) {
        lock.lock()
        _runningSignatures[pid] = info
        lock.unlock()
    }

    func setDiskSignature(url: URL, info: CodeSignatureInfo?) {
        lock.lock()
        _diskSignatures[url.standardizedFileURL.path] = info
        lock.unlock()
    }

    func verifyRunningProcess(pid: Int32) -> CodeSignatureInfo? {
        lock.lock()
        defer { lock.unlock() }
        return _runningSignatures[pid]
    }

    func verifyBundleOnDisk(at url: URL) -> CodeSignatureInfo? {
        lock.lock()
        defer { lock.unlock() }
        return _diskSignatures[url.standardizedFileURL.path]
    }
}

final class MockGuardrailProbe: GuardrailProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var _logStat: SynologyLogStat = .missing
    private var _visibleInputMethodBundles: Set<String> = []
    private var _inputProbeOverrides: [String: InputWindowProbeResult] = [:]

    func setLogStat(_ stat: SynologyLogStat) {
        lock.lock()
        _logStat = stat
        lock.unlock()
    }

    func setVisibleInputMethod(bundleId: String, visible: Bool) {
        lock.lock()
        if visible {
            _visibleInputMethodBundles.insert(bundleId)
        } else {
            _visibleInputMethodBundles.remove(bundleId)
        }
        lock.unlock()
    }

    func setInputProbeResult(_ result: InputWindowProbeResult, for bundleId: String) {
        lock.lock()
        _inputProbeOverrides[bundleId] = result
        lock.unlock()
    }

    func statSynologyDaemonLog() -> SynologyLogStat {
        lock.lock()
        defer { lock.unlock() }
        return _logStat
    }

    func probeVisibleInputMethodWindow(bundleId: String) -> InputWindowProbeResult {
        lock.lock()
        defer { lock.unlock() }
        if let override = _inputProbeOverrides[bundleId] {
            return override
        }
        return _visibleInputMethodBundles.contains(bundleId) ? .visibleWindow : .clear
    }

    func hasVisibleInputMethodWindow(bundleId: String) -> Bool {
        probeVisibleInputMethodWindow(bundleId: bundleId) != .clear
    }
}

final class SpyActionController: ProcessActionControlling, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var sigtermPIDs: [Int32] = []
    private(set) var sigintPIDs: [Int32] = []
    private(set) var gracefulTerminatePIDs: [Int32] = []
    private(set) var reopenedURLs: [URL] = []

    private var _sigtermReturnCode: Int32 = 0
    private var _sigintReturnCode: Int32 = 0
    private var _ignoringSigtermPIDs: Set<Int32> = []
    private var _gracefulTerminateSucceeds: Bool = true
    private var _reopenSucceeds: Bool = true
    private var _livenessByKey: [String: ProcessLiveness] = [:]
    private var _onSigterm: (@Sendable (Int32) -> Void)?
    private var _onSigint: (@Sendable (Int32) -> Void)?
    private var _onGracefulTerminate: (@Sendable (ProcessIdentity) -> Void)?
    private var _onReopen: (@Sendable (URL) -> Void)?

    var totalActionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return sigtermPIDs.count + sigintPIDs.count + gracefulTerminatePIDs.count + reopenedURLs.count
    }

    func setLiveness(_ proc: ProcessIdentity, liveness: ProcessLiveness) {
        lock.lock()
        _livenessByKey[proc.instanceKey] = liveness
        lock.unlock()
    }

    func setAlive(_ proc: ProcessIdentity, alive: Bool) {
        setLiveness(proc, liveness: alive ? .alive : .exited)
    }

    func setIgnoringSigterm(pid: Int32, ignoring: Bool) {
        lock.lock()
        if ignoring {
            _ignoringSigtermPIDs.insert(pid)
        } else {
            _ignoringSigtermPIDs.remove(pid)
        }
        lock.unlock()
    }

    func configure(
        sigtermReturnCode: Int32 = 0,
        sigintReturnCode: Int32 = 0,
        gracefulTerminateSucceeds: Bool = true,
        reopenSucceeds: Bool = true,
        onSigterm: (@Sendable (Int32) -> Void)? = nil,
        onSigint: (@Sendable (Int32) -> Void)? = nil,
        onGracefulTerminate: (@Sendable (ProcessIdentity) -> Void)? = nil,
        onReopen: (@Sendable (URL) -> Void)? = nil
    ) {
        lock.lock()
        _sigtermReturnCode = sigtermReturnCode
        _sigintReturnCode = sigintReturnCode
        _gracefulTerminateSucceeds = gracefulTerminateSucceeds
        _reopenSucceeds = reopenSucceeds
        _onSigterm = onSigterm
        _onSigint = onSigint
        _onGracefulTerminate = onGracefulTerminate
        _onReopen = onReopen
        lock.unlock()
    }

    func sendSigterm(pid: Int32) -> Int32 {
        lock.lock()
        sigtermPIDs.append(pid)
        let rc = _sigtermReturnCode
        let cb = _onSigterm
        lock.unlock()
        cb?(pid)
        return rc
    }

    func isIgnoringSigterm(pid: Int32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return _ignoringSigtermPIDs.contains(pid)
    }

    func sendInterruptToAppleService(pid: Int32) -> Int32 {
        lock.lock()
        sigintPIDs.append(pid)
        let rc = _sigintReturnCode
        let cb = _onSigint
        lock.unlock()
        cb?(pid)
        return rc
    }

    func requestGracefulTerminate(identity: ProcessIdentity) -> Bool {
        lock.lock()
        gracefulTerminatePIDs.append(identity.pid)
        let ok = _gracefulTerminateSucceeds
        let cb = _onGracefulTerminate
        lock.unlock()
        cb?(identity)
        return ok
    }

    func checkProcessLiveness(pid: Int32, startTimeSec: Int64, startTimeUsec: Int32) -> ProcessLiveness {
        let key = "\(pid):\(startTimeSec).\(startTimeUsec)"
        lock.lock()
        defer { lock.unlock() }
        return _livenessByKey[key] ?? .exited
    }

    func isProcessAlive(pid: Int32, startTimeSec: Int64, startTimeUsec: Int32) -> Bool {
        checkProcessLiveness(pid: pid, startTimeSec: startTimeSec, startTimeUsec: startTimeUsec) == .alive
    }

    func reopenApplication(at url: URL) -> Bool {
        lock.lock()
        reopenedURLs.append(url)
        let ok = _reopenSucceeds
        let cb = _onReopen
        lock.unlock()
        cb?(url)
        return ok
    }
}

final class MockAppDiscovery: AppDiscoveryProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _apps: [String: [URL]] = [:]

    func setInstalledURLs(_ urls: [URL], forBundleIdentifier bundleId: String) {
        lock.lock()
        _apps[bundleId] = urls
        lock.unlock()
    }

    func installedApplicationURLs(forBundleIdentifier bundleId: String) -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return _apps[bundleId] ?? []
    }
}

final class MockSessionChecker: SystemSessionChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var _state: SystemSessionState

    init(state: SystemSessionState = SystemSessionState(callerUID: 501, consoleSessionID: 1, isScreenLocked: false, wakeEpoch: 1)) {
        self._state = state
    }

    func setState(_ state: SystemSessionState) {
        lock.lock()
        _state = state
        lock.unlock()
    }

    func currentSessionState() -> SystemSessionState {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }
}

final class MockMetricsCollector: SystemMetricsCollecting, @unchecked Sendable {
    private let lock = NSLock()
    private var _availability: SnapshotAvailability

    init(availability: SnapshotAvailability = .available(MockMetricsCollector.defaultMetrics)) {
        self._availability = availability
    }

    static let defaultMetrics = SystemMetrics(
        osVersion: "macOS 14.0",
        hardwareModelCode: "Mac15,6",
        hardwareModelName: "MacBook Pro (Apple Silicon)",
        uptimeSeconds: 86400,
        cpuCores: 12,
        physicalMemoryBytes: 32 * 1024 * 1024 * 1024,
        memoryFreePercent: 68,
        swapUsedBytes: 0,
        swapTotalBytes: 0,
        load1m: 2.1,
        load5m: 2.3,
        load15m: 2.5,
        windowServerCPUPercent: 4.5,
        windowServerRSSMiB: 210.0,
        totalProcessCount: 320
    )

    func setAvailability(_ availability: SnapshotAvailability) {
        lock.lock()
        _availability = availability
        lock.unlock()
    }

    func collectMetrics(from processes: [ProcessIdentity]) -> SnapshotAvailability {
        lock.lock()
        defer { lock.unlock() }
        return _availability
    }
}

final class MockClock: ClockProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date
    private var _mono: Double

    init(now: Date = Date(timeIntervalSince1970: 1_765_800_000), monotonicSeconds: Double = 10_000.0) {
        self._now = now
        self._mono = monotonicSeconds
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        _now = _now.addingTimeInterval(seconds)
        _mono += seconds
        lock.unlock()
    }

    func advanceWallClockOnly(by seconds: TimeInterval) {
        lock.lock()
        _now = _now.addingTimeInterval(seconds)
        lock.unlock()
    }

    func advanceMonotonicOnly(by seconds: Double) {
        lock.lock()
        _mono += seconds
        lock.unlock()
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return _now
    }

    func monotonicNow() -> Double {
        lock.lock()
        defer { lock.unlock() }
        return _mono
    }

    func sleep(seconds: Double) async {
        advance(by: seconds)
    }
}

enum TestFixtures {
    static func builtinRulesURL() -> URL {
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile
            .deletingLastPathComponent() // ReSilkyCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        return repoRoot.appendingPathComponent("rules/builtin_rules.json")
    }

    static func appResourceRulesURL() -> URL {
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return repoRoot.appendingPathComponent("Sources/ReSilkyApp/Resources/builtin_rules.json")
    }

    static func loadBuiltinCatalog() throws -> RuleCatalog {
        let data = try Data(contentsOf: builtinRulesURL())
        return try RuleRegistry.validateAndDecode(data: data)
    }

    static func rusage(
        pid: Int32,
        startSec: Int64 = 1000,
        startUsec: Int32 = 10,
        cpuNs: UInt64 = 100_000_000,
        diskRead: UInt64 = 0,
        diskWrite: UInt64 = 0,
        rssMiB: Double = 100.0,
        executableName: String = "cloud-drive-daemon"
    ) -> ProcessRusagePoint {
        ProcessRusagePoint(
            pid: pid,
            startTimeSec: startSec,
            startTimeUsec: startUsec,
            userTimeNs: cpuNs / 2,
            systemTimeNs: cpuNs - (cpuNs / 2),
            diskReadBytes: diskRead,
            diskWriteBytes: diskWrite,
            residentBytes: UInt64(rssMiB * 1024.0 * 1024.0),
            physFootprintBytes: UInt64(rssMiB * 1024.0 * 1024.0),
            executableName: executableName
        )
    }
}
