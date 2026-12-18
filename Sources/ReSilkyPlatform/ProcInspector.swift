// SPDX-License-Identifier: GPL-3.0-only

import Darwin
import Foundation
import ReSilkyCore

public struct ProcInspector: ProcessInspecting {
    private let signatureVerifier: any CodeSignatureVerifying

    public init(signatureVerifier: any CodeSignatureVerifying = SecCodeVerifier()) {
        self.signatureVerifier = signatureVerifier
    }

    public func listUserProcesses(uid: UInt32) throws -> [ProcessIdentity] {
        try collectUserProcesses(uid: uid, includeSignature: true)
    }

    public func listUserProcessesWithoutSignature(uid: UInt32) throws -> [ProcessIdentity] {
        try collectUserProcesses(uid: uid, includeSignature: false)
    }

    public func captureProcessListsForSnapshot(uid: UInt32) throws -> (user: [ProcessIdentity], overview: [ProcessIdentity]) {
        let pids = try fetchAllPIDs()
        var overview: [ProcessIdentity] = []
        var user: [ProcessIdentity] = []
        overview.reserveCapacity(pids.count)
        user.reserveCapacity(pids.count / 2)

        var bundleIDCache: [URL: String?] = [:]
        let timebase = Self.readTimebase()

        for pid in pids where pid > 0 {
            guard let bsd = readBSDInfo(pid: pid) else { continue }
            if let identity = buildIdentity(
                pid: pid,
                bsd: bsd,
                includeSignature: false,
                includeRusage: true,
                bundleIDCache: &bundleIDCache,
                timebase: timebase
            ) {
                overview.append(identity)
                if bsd.pbi_uid == uid {
                    user.append(identity)
                }
            }
        }
        return (user, overview)
    }

    public func listSystemOverviewProcesses() throws -> [ProcessIdentity] {
        let pids = try fetchAllPIDs()
        var results: [ProcessIdentity] = []
        results.reserveCapacity(pids.count)
        var bundleIDCache: [URL: String?] = [:]
        let timebase = Self.readTimebase()
        for pid in pids where pid > 0 {
            guard let bsd = readBSDInfo(pid: pid) else { continue }
            if let identity = buildIdentity(
                pid: pid,
                bsd: bsd,
                includeSignature: false,
                includeRusage: true,
                bundleIDCache: &bundleIDCache,
                timebase: timebase
            ) {
                results.append(identity)
            }
        }
        return results
    }

    private func collectUserProcesses(uid: UInt32, includeSignature: Bool) throws -> [ProcessIdentity] {
        let pids = try fetchAllPIDs()
        var results: [ProcessIdentity] = []
        results.reserveCapacity(pids.count / 2)
        var bundleIDCache: [URL: String?] = [:]
        let timebase = Self.readTimebase()
        for pid in pids where pid > 0 {
            guard let bsd = readBSDInfo(pid: pid) else { continue }
            guard bsd.pbi_uid == uid else { continue }
            if let identity = buildIdentity(
                pid: pid,
                bsd: bsd,
                includeSignature: includeSignature,
                includeRusage: true,
                bundleIDCache: &bundleIDCache,
                timebase: timebase
            ) {
                results.append(identity)
            }
        }
        return results
    }

    public func inspectProcess(pid: Int32) -> ProcessIdentity? {
        guard pid > 0, let bsd = readBSDInfo(pid: pid) else { return nil }
        var bundleIDCache: [URL: String?] = [:]
        let timebase = Self.readTimebase()
        return buildIdentity(
            pid: pid,
            bsd: bsd,
            includeSignature: true,
            includeRusage: true,
            bundleIDCache: &bundleIDCache,
            timebase: timebase
        )
    }

    public func inspectSynologyDaemons(uid: UInt32) -> [ProcessRusagePoint] {
        guard let pids = try? fetchAllPIDs() else { return [] }
        var points: [ProcessRusagePoint] = []
        for pid in pids where pid > 0 {
            guard let bsd = readBSDInfo(pid: pid), bsd.pbi_uid == uid else { continue }
            guard let path = readExecPath(pid: pid) else { continue }
            guard path.contains("/SynologyDrive") || path.contains("/CloudStation") else { continue }
            let name = URL(fileURLWithPath: path).lastPathComponent
            guard name == "cloud-drive-daemon" || name == "cloud-drive-connect" || name == "cloud-drive-ui" else {
                continue
            }
            if let rusage = readRusage(
                pid: pid,
                startTimeSec: Int64(bsd.pbi_start_tvsec),
                startTimeUsec: Int32(bsd.pbi_start_tvusec),
                executableName: name
            ) {
                points.append(rusage)
            }
        }
        return points
    }

    public func sampleReadOnlyRuntimeMetrics() -> [Int32: ProcessRuntimeSample] {
        (try? captureReadOnlyRuntimeMetrics()) ?? [:]
    }

    public func captureReadOnlyRuntimeMetrics() throws -> [Int32: ProcessRuntimeSample] {
        let outputData: Data
        switch BoundedProcessRunner.run(
            executablePath: "/bin/ps",
            // Strictly use `comm=` (never read command arguments/argv)
            arguments: ["-axo", "pid=,uid=,rss=,%cpu=,etime=,comm="],
            mergeStderr: false,
            timeoutSeconds: 1.5
        ) {
        case .success(let data):
            outputData = data
        case .failure(let err):
            throw NSError(
                domain: "ReSilkyPlatform.ProcInspector",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "ps \(err.errorDescription ?? "执行失败")"]
            )
        }

        guard let output = String(data: outputData, encoding: .utf8) else {
            throw NSError(
                domain: "ReSilkyPlatform.ProcInspector",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "ps 输出非有效 UTF-8"]
            )
        }

        var samples: [Int32: ProcessRuntimeSample] = [:]
        for rawLine in output.split(separator: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let cols = trimmed.split(maxSplits: 5, omittingEmptySubsequences: true) { $0 == " " || $0 == "\t" }
            guard cols.count >= 6,
                  let pid = Int32(cols[0]),
                  let uid = UInt32(cols[1]),
                  let rssKB = Double(cols[2]),
                  let cpuPct = Double(cols[3]),
                  let elapsedSec = Self.parseElapsedSeconds(String(cols[4])) else {
                continue
            }
            let comm = String(cols[5]).trimmingCharacters(in: .whitespaces)
            let rssMiB = ((rssKB / 1024.0) * 10).rounded() / 10
            samples[pid] = ProcessRuntimeSample(
                pid: pid,
                uid: uid,
                rssMiB: rssMiB,
                cpuPercent: (cpuPct * 10).rounded() / 10,
                elapsedSeconds: elapsedSec,
                executablePath: comm
            )
        }
        guard !samples.isEmpty else {
            throw NSError(
                domain: "ReSilkyPlatform.ProcInspector",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "ps 输出为空或格式异常"]
            )
        }
        return samples
    }

    public static func parseElapsedSeconds(_ token: String) -> TimeInterval? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var days = 0
        var timePart = trimmed
        if let dashIdx = trimmed.firstIndex(of: "-") {
            let dayStr = String(trimmed[..<dashIdx])
            guard let parsedDays = Int(dayStr), parsedDays >= 0 else { return nil }
            days = parsedDays
            timePart = String(trimmed[trimmed.index(after: dashIdx)...])
        }

        let parts = timePart.split(separator: ":").compactMap { Int($0) }
        switch parts.count {
        case 2:
            let (mins, secs) = (parts[0], parts[1])
            guard mins >= 0, (0...59).contains(secs) else { return nil }
            return TimeInterval(days * 86400 + mins * 60 + secs)
        case 3:
            let (hours, mins, secs) = (parts[0], parts[1], parts[2])
            guard hours >= 0, (0...59).contains(mins), (0...59).contains(secs) else { return nil }
            return TimeInterval(days * 86400 + hours * 3600 + mins * 60 + secs)
        default:
            return nil
        }
    }

    public static func currentProcessPhysicalFootprintBytes() -> UInt64? {
        var rusageV4 = rusage_info_v4()
        let pid = Darwin.getpid()
        let rc = withUnsafeMutablePointer(to: &rusageV4) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { reboundPtr in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, reboundPtr)
            }
        }
        guard rc == 0 else { return nil }
        return rusageV4.ri_phys_footprint
    }

    public static func countDirectChildWebKitProcessesOrThrow(parentPID: Int32 = Darwin.getpid()) throws -> Int {
        let helper = ProcInspector()
        let pids = try helper.fetchAllPIDs()
        var count = 0
        for pid in pids where pid > 0 {
            guard let bsd = helper.readBSDInfo(pid: pid),
                  Int32(bsd.pbi_ppid) == parentPID,
                  let path = helper.readExecPath(pid: pid),
                  path.contains("WebKit") else {
                continue
            }
            count += 1
        }
        return count
    }

    public static func countDirectChildWebKitProcesses(parentPID: Int32 = Darwin.getpid()) -> Int {
        (try? countDirectChildWebKitProcessesOrThrow(parentPID: parentPID)) ?? 0
    }

    private static let responsibilityPidFn: (@convention(c) (Int32) -> Int32)? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(sym, to: (@convention(c) (Int32) -> Int32).self)
    }()

    public static func responsiblePID(for pid: Int32) -> Int32? {
        guard pid > 0, let fn = responsibilityPidFn else { return nil }
        let resp = fn(pid)
        return resp > 0 ? resp : nil
    }

    public static func currentUserWebKitProcessSnapshotOrThrow(
        uid: UInt32 = Darwin.getuid(),
        scopedToCurrentResponsibleProcess: Bool = true
    ) throws -> (webContentPIDs: Set<Int32>, allWebKitPIDs: Set<Int32>) {
        let helper = ProcInspector()
        let pids = try helper.fetchAllPIDs()
        let selfPID = Darwin.getpid()
        let selfResp = scopedToCurrentResponsibleProcess ? Self.responsiblePID(for: selfPID) : nil
        var webContent: Set<Int32> = []
        var allWebKit: Set<Int32> = []
        for pid in pids where pid > 0 {
            guard let bsd = helper.readBSDInfo(pid: pid),
                  bsd.pbi_uid == uid,
                  let path = helper.readExecPath(pid: pid),
                  path.contains("com.apple.WebKit") else {
                continue
            }
            if let selfResp {
                let procResp = Self.responsiblePID(for: pid)
                let belongsToCurrentChain = (Int32(bsd.pbi_ppid) == selfPID)
                    || (procResp == selfResp)
                    || (procResp == selfPID)
                if !belongsToCurrentChain {
                    continue
                }
            }
            allWebKit.insert(pid)
            if path.contains("com.apple.WebKit.WebContent") {
                webContent.insert(pid)
            }
        }
        return (webContent, allWebKit)
    }

    public static func currentUserWebKitProcessSnapshot(uid: UInt32 = Darwin.getuid()) -> (webContentPIDs: Set<Int32>, allWebKitPIDs: Set<Int32>) {
        (try? currentUserWebKitProcessSnapshotOrThrow(uid: uid)) ?? ([], [])
    }

    public static func currentUserWebKitProcessIDs(uid: UInt32 = Darwin.getuid()) -> Set<Int32> {
        currentUserWebKitProcessSnapshot(uid: uid).allWebKitPIDs
    }

    private func fetchAllPIDs() throws -> [Int32] {
        let estimatedCount = proc_listallpids(nil, 0)
        if estimatedCount <= 0 {
            throw NSError(
                domain: "ReSilkyPlatform.ProcInspector",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "proc_listallpids estimation failed"]
            )
        }
        let capacity = Int(estimatedCount) + 128
        var buffer = [Int32](repeating: 0, count: capacity)
        let byteSize = Int32(capacity * MemoryLayout<Int32>.stride)
        let actualCount = buffer.withUnsafeMutableBytes { rawBuf -> Int32 in
            proc_listallpids(rawBuf.baseAddress, byteSize)
        }
        if actualCount <= 0 {
            throw NSError(
                domain: "ReSilkyPlatform.ProcInspector",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "proc_listallpids returned empty or failed"]
            )
        }
        let validCount = min(Int(actualCount), capacity)
        return Array(buffer.prefix(validCount))
    }

    private func readBSDInfo(pid: Int32) -> proc_bsdinfo? {
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let ret = withUnsafeMutablePointer(to: &bsd) { ptr in
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, ptr, size)
        }
        guard ret == size else { return nil }
        return bsd
    }

    private func readExecPath(pid: Int32) -> String? {
        // MAXPATHLEN * 4 (4096) matches PROC_PIDPATHINFO_MAXSIZE
        let maxLen = Int(MAXPATHLEN) * 4
        var buffer = [CChar](repeating: 0, count: maxLen)
        let ret = buffer.withUnsafeMutableBufferPointer { buf in
            proc_pidpath(pid, buf.baseAddress, UInt32(maxLen))
        }
        guard ret > 0 else { return nil }
        let bytes = buffer.prefix(Int(ret)).map { UInt8(bitPattern: $0) }
        return String(bytes: bytes, encoding: .utf8)
    }

    private static func readTimebase() -> (numer: UInt64, denom: UInt64) {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return (UInt64(timebase.numer), UInt64(max(1, timebase.denom)))
    }

    private func readRusage(
        pid: Int32,
        startTimeSec: Int64,
        startTimeUsec: Int32,
        executableName: String = "",
        timebase: (numer: UInt64, denom: UInt64)? = nil
    ) -> ProcessRusagePoint? {
        var rusageV4 = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &rusageV4) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { reboundPtr in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, reboundPtr)
            }
        }
        guard rc == 0 else { return nil }

        let tb = timebase ?? Self.readTimebase()
        let userNs = Self.machTicksToNanoseconds(rusageV4.ri_user_time, numer: tb.numer, denom: tb.denom)
        let sysNs = Self.machTicksToNanoseconds(rusageV4.ri_system_time, numer: tb.numer, denom: tb.denom)

        return ProcessRusagePoint(
            pid: pid,
            startTimeSec: startTimeSec,
            startTimeUsec: startTimeUsec,
            userTimeNs: userNs,
            systemTimeNs: sysNs,
            diskReadBytes: rusageV4.ri_diskio_bytesread,
            diskWriteBytes: rusageV4.ri_diskio_byteswritten,
            residentBytes: rusageV4.ri_resident_size,
            physFootprintBytes: rusageV4.ri_phys_footprint,
            executableName: executableName
        )
    }

    private static func machTicksToNanoseconds(_ ticks: UInt64, numer: UInt64, denom: UInt64) -> UInt64 {
        if numer == denom { return ticks }
        let quotient = ticks / denom
        let remainder = ticks % denom
        return quotient &* numer &+ (remainder &* numer) / denom
    }

    private func buildIdentity(
        pid: Int32,
        bsd: proc_bsdinfo,
        includeSignature: Bool,
        includeRusage: Bool,
        bundleIDCache: inout [URL: String?],
        timebase: (numer: UInt64, denom: UInt64)
    ) -> ProcessIdentity? {
        guard let execPath = readExecPath(pid: pid) else { return nil }
        let startSec = Int64(bsd.pbi_start_tvsec)
        let startUsec = Int32(bsd.pbi_start_tvusec)

        let bundleURL = Self.resolveEnclosingBundleURL(forExecutablePath: execPath)
        let bundleID: String?
        if let bundleURL {
            if let cached = bundleIDCache[bundleURL] {
                bundleID = cached
            } else {
                let loaded = Self.readBundleIdentifier(at: bundleURL)
                bundleIDCache[bundleURL] = loaded
                bundleID = loaded
            }
        } else {
            bundleID = nil
        }

        let sig = includeSignature ? signatureVerifier.verifyRunningProcess(pid: pid) : nil
        let rusage = includeRusage ? readRusage(pid: pid, startTimeSec: startSec, startTimeUsec: startUsec, timebase: timebase) : nil

        return ProcessIdentity(
            pid: pid,
            ppid: Int32(bsd.pbi_ppid),
            uid: bsd.pbi_uid,
            startTimeSec: startSec,
            startTimeUsec: startUsec,
            execPath: execPath,
            bundleURL: bundleURL,
            bundleIdentifier: bundleID,
            signature: sig,
            rusage: rusage
        )
    }

    public static func resolveEnclosingBundleURL(forExecutablePath execPath: String) -> URL? {
        // Avoid probing inside ~/Library/Containers
        if execPath.contains("/Library/Containers/") || execPath.contains("/Library/Group Containers/") {
            return nil
        }
        var url = URL(fileURLWithPath: execPath).standardizedFileURL
        while url.path != "/" {
            let ext = url.pathExtension
            if ext == "app" || ext == "appex" || ext == "service" || ext == "xpc" {
                return url
            }
            url = url.deletingLastPathComponent()
        }
        return nil
    }

    private static func readBundleIdentifier(at bundleURL: URL) -> String? {
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard FileManager.default.fileExists(atPath: plistURL.path),
              let data = try? Data(contentsOf: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        return dict["CFBundleIdentifier"] as? String
    }
}
