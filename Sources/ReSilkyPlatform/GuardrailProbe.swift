// SPDX-License-Identifier: GPL-3.0-only

import CoreGraphics
import Darwin
import Foundation
import ReSilkyCore

public struct GuardrailProbe: GuardrailProbing {
    private let synologyLogURL: URL

    public init(synologyLogURL: URL? = nil) {
        if let synologyLogURL {
            self.synologyLogURL = synologyLogURL
        } else {
            self.synologyLogURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/SynologyDrive/log/daemon.log")
        }
    }

    public func statSynologyDaemonLog() -> SynologyLogStat {
        let fd = Darwin.open(synologyLogURL.path, O_RDONLY)
        guard fd >= 0 else {
            if errno == ENOENT || errno == ENOTDIR {
                return .missing
            }
            return .unreadable
        }
        defer { Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            return .unreadable
        }

        let mtime = Date(
            timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec) +
            TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        )
        return SynologyLogStat(
            status: .available,
            modificationDate: mtime,
            inode: UInt64(st.st_ino),
            sizeBytes: UInt64(max(0, st.st_size))
        )
    }

    public enum WindowRelevance: Sendable, Equatable {
        case irrelevant
        case relevant
        case indeterminate
    }

    private static func strictInt(_ value: Any?) -> Int? {
        guard let value else { return nil }
        let cf = value as CFTypeRef
        if CFGetTypeID(cf) == CFBooleanGetTypeID() { return nil }
        if let n = value as? Int { return n }
        if let n = value as? Int32 { return Int(n) }
        if let num = value as? NSNumber {
            let d = num.doubleValue
            guard d.isFinite, d.rounded() == d, d >= Double(Int.min), d <= Double(Int.max) else { return nil }
            return Int(d)
        }
        return nil
    }

    private static func strictFiniteDouble(_ value: Any?) -> Double? {
        guard let value else { return nil }
        let cf = value as CFTypeRef
        if CFGetTypeID(cf) == CFBooleanGetTypeID() { return nil }
        if let num = value as? NSNumber {
            let d = num.doubleValue
            return d.isFinite ? d : nil
        }
        return nil
    }

    private static func strictBool(_ value: Any?) -> Bool? {
        guard let value else { return nil }
        let cf = value as CFTypeRef
        guard CFGetTypeID(cf) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue((cf as! CFBoolean))
    }

    private static func strictPID(_ value: Any?) -> Int32? {
        guard let raw = strictInt(value), raw > 0, raw <= Int(Int32.max) else { return nil }
        return Int32(raw)
    }

    public static func classifyInputMethodWindowRelevance(_ entry: [String: Any]) -> WindowRelevance {
        var indeterminate = false

        if let rawOnscreen = entry[kCGWindowIsOnscreen as String] {
            guard let onscreen = strictBool(rawOnscreen) else {
                indeterminate = true
                return evaluateNonOffscreenFields(entry, indeterminate: indeterminate)
            }
            if !onscreen {
                return .irrelevant
            }
        } else {
            indeterminate = true
        }

        return evaluateNonOffscreenFields(entry, indeterminate: indeterminate)
    }

    private static func evaluateNonOffscreenFields(_ entry: [String: Any], indeterminate initialIndeterminate: Bool) -> WindowRelevance {
        var indeterminate = initialIndeterminate

        let alpha: Double?
        if let rawAlpha = entry[kCGWindowAlpha as String] {
            guard let parsed = strictFiniteDouble(rawAlpha) else {
                alpha = nil
                indeterminate = true
                // Continue so explicit zero-size or negative layer can still rule out placeholders
                return evaluateLayerAndBounds(entry, alpha: alpha, indeterminate: indeterminate)
            }
            if parsed <= 0.05 {
                return .irrelevant
            }
            alpha = parsed
        } else {
            alpha = nil
            indeterminate = true
        }

        return evaluateLayerAndBounds(entry, alpha: alpha, indeterminate: indeterminate)
    }

    private static func evaluateLayerAndBounds(_ entry: [String: Any], alpha: Double?, indeterminate initialIndeterminate: Bool) -> WindowRelevance {
        var indeterminate = initialIndeterminate

        let layer: Int?
        if let rawLayer = entry[kCGWindowLayer as String] {
            guard let parsed = strictInt(rawLayer) else {
                layer = nil
                indeterminate = true
                return evaluateBounds(entry, layer: layer, alpha: alpha, indeterminate: indeterminate)
            }
            if parsed < 0 {
                return .irrelevant
            }
            layer = parsed
        } else {
            layer = nil
            indeterminate = true
        }

        return evaluateBounds(entry, layer: layer, alpha: alpha, indeterminate: indeterminate)
    }

    private static func evaluateBounds(_ entry: [String: Any], layer: Int?, alpha: Double?, indeterminate: Bool) -> WindowRelevance {
        guard let rawBounds = entry[kCGWindowBounds as String],
              let bounds = rawBounds as? [String: Any],
              let w = strictFiniteDouble(bounds["Width"]),
              let h = strictFiniteDouble(bounds["Height"]),
              w >= 0, h >= 0 else {
            return .indeterminate
        }
        if w <= 0 || h <= 0 {
            return .irrelevant
        }
        _ = alpha
        if indeterminate || layer == nil {
            return .indeterminate
        }
        if layer == 0 {
            return (w >= 80 && h >= 60) ? .relevant : .irrelevant
        }
        // High layers (including layer 25 compact candidate strips such as 90x35)
        // only exclude small menu-bar status icons (< 50x24) when alpha & bounds are known.
        return (w >= 50 && h >= 24) ? .relevant : .irrelevant
    }

    public static func isRelevantVisibleInputMethodWindow(_ entry: [String: Any]) -> Bool {
        classifyInputMethodWindowRelevance(entry) != .irrelevant
    }

    public enum WindowOwnerInspection: Sendable, Equatable {
        case sameUID(execPath: String)
        case otherUID
        case exited
        case unreadable
    }

    public enum BundleLookupResult: Sendable, Equatable {
        case matched([String])
        case partialMatched([String])
        case noBundle
        case unreadable
    }

    public static func bundleIdentifiers(forExecutablePath path: String) -> BundleLookupResult {
        var candidates: [URL] = []
        if let inner = ProcInspector.resolveEnclosingBundleURL(forExecutablePath: path)?.standardizedFileURL {
            candidates.append(inner)
        }
        if let outer = SafeExecutor.topLevelAppBundleURL(forExecutablePath: path)?.standardizedFileURL,
           !candidates.contains(outer) {
            candidates.append(outer)
        }
        if candidates.isEmpty {
            return .noBundle
        }
        var ids: [String] = []
        var sawUnreadable = false
        for bundleURL in candidates {
            let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
            guard let data = try? Data(contentsOf: plistURL),
                  let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let bid = dict["CFBundleIdentifier"] as? String,
                  !bid.isEmpty else {
                sawUnreadable = true
                continue
            }
            if !ids.contains(bid) {
                ids.append(bid)
            }
        }
        if !ids.isEmpty {
            return sawUnreadable ? .partialMatched(ids) : .matched(ids)
        }
        return sawUnreadable ? .unreadable : .noBundle
    }

    public static func evaluateWindowOwnership(
        entries: [[String: Any]],
        bundleId: String,
        currentUID: UInt32,
        inspectOwner: (Int32) -> WindowOwnerInspection,
        lookupBundles: (String) -> BundleLookupResult = bundleIdentifiers(forExecutablePath:)
    ) -> InputWindowProbeResult {
        var sawUnverifiedSameUID = false
        for entry in entries {
            guard Self.classifyInputMethodWindowRelevance(entry) != .irrelevant else {
                continue
            }
            guard let ownerPID = Self.strictPID(entry[kCGWindowOwnerPID as String]) else {
                sawUnverifiedSameUID = true
                continue
            }
            switch inspectOwner(ownerPID) {
            case .otherUID, .exited:
                continue
            case .unreadable:
                sawUnverifiedSameUID = true
            case .sameUID(let path):
                switch lookupBundles(path) {
                case .matched(let ids):
                    if ids.contains(bundleId) {
                        return .visibleWindow
                    }
                case .partialMatched(let ids):
                    if ids.contains(bundleId) {
                        return .visibleWindow
                    }
                    sawUnverifiedSameUID = true
                case .unreadable:
                    sawUnverifiedSameUID = true
                case .noBundle:
                    continue
                }
            }
        }
        return sawUnverifiedSameUID ? .unavailable : .clear
    }

    private enum CrossCheckUIDResult {
        case confirmedOtherUID
        case matchesCurrentUID
        case exited
        case unknown
    }

    private static func verifyOwnerUIDViaSysctl(pid: Int32, currentUID: UInt32) -> CrossCheckUIDResult {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        errno = 0
        let ret = sysctl(&mib, u_int(mib.count), &info, &size, nil, 0)
        if ret == 0 {
            guard size == MemoryLayout<kinfo_proc>.size else {
                return size == 0 ? .exited : .unknown
            }
            let euid = info.kp_eproc.e_ucred.cr_uid
            let ruid = info.kp_eproc.e_pcred.p_ruid
            if euid != currentUID && ruid != currentUID {
                return .confirmedOtherUID
            }
            return .matchesCurrentUID
        }
        return errno == ESRCH ? .exited : .unknown
    }

    private static func liveInspectWindowOwner(pid: Int32, currentUID: UInt32) -> WindowOwnerInspection {
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        errno = 0
        let ret = withUnsafeMutablePointer(to: &bsd) { ptr in
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, ptr, size)
        }
        if ret != size {
            let err = errno
            if err == ESRCH {
                return .exited
            }
            // EPERM alone does not prove cross-UID; corroborate via kernel kinfo_proc.
            switch verifyOwnerUIDViaSysctl(pid: pid, currentUID: currentUID) {
            case .confirmedOtherUID:
                return .otherUID
            case .exited:
                return .exited
            case .matchesCurrentUID:
                break
            case .unknown:
                return .unreadable
            }
        } else if bsd.pbi_uid != currentUID && bsd.pbi_ruid != currentUID {
            return .otherUID
        }

        let maxLen = Int(MAXPATHLEN) * 4
        var buf = [CChar](repeating: 0, count: maxLen)
        errno = 0
        let pathLen = buf.withUnsafeMutableBufferPointer { ptr in
            proc_pidpath(pid, ptr.baseAddress, UInt32(maxLen))
        }
        guard pathLen > 0 else {
            return errno == ESRCH ? .exited : .unreadable
        }
        guard let path = String(bytes: buf.prefix(Int(pathLen)).map { UInt8(bitPattern: $0) }, encoding: .utf8),
              !path.isEmpty else {
            return .unreadable
        }
        return .sameUID(execPath: path)
    }

    public func probeVisibleInputMethodWindow(bundleId: String) -> InputWindowProbeResult {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return .unavailable
        }
        let uid = Darwin.getuid()
        return Self.evaluateWindowOwnership(
            entries: list,
            bundleId: bundleId,
            currentUID: uid,
            inspectOwner: { pid in Self.liveInspectWindowOwner(pid: pid, currentUID: uid) }
        )
    }

    public func hasVisibleInputMethodWindow(bundleId: String) -> Bool {
        probeVisibleInputMethodWindow(bundleId: bundleId) != .clear
    }
}
