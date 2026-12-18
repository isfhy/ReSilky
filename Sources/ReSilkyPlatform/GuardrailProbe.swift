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

    public static func isRelevantVisibleInputMethodWindow(_ entry: [String: Any]) -> Bool {
        guard let layer = entry[kCGWindowLayer as String] as? Int, layer >= 0 else {
            return false
        }
        if let onscreen = entry[kCGWindowIsOnscreen as String] as? Bool, !onscreen {
            return false
        }
        guard let alphaNum = entry[kCGWindowAlpha as String] as? NSNumber,
              alphaNum.doubleValue > 0.05 else {
            return false
        }
        guard let bounds = entry[kCGWindowBounds as String] as? [String: Any],
              let w = (bounds["Width"] as? NSNumber)?.doubleValue,
              let h = (bounds["Height"] as? NSNumber)?.doubleValue else {
            return false
        }
        if layer == 0 {
            return w >= 80 && h >= 60
        }
        if layer == 25 {
            return w >= 120 && h >= 48
        }
        return w >= 50 && h >= 24
    }

    public func probeVisibleInputMethodWindow(bundleId: String) -> InputWindowProbeResult {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return .unavailable
        }

        for entry in list {
            guard Self.isRelevantVisibleInputMethodWindow(entry) else {
                continue
            }
            guard let ownerPID = entry[kCGWindowOwnerPID as String] as? Int32, ownerPID > 0 else {
                continue
            }
            let maxLen = Int(MAXPATHLEN) * 4
            var buf = [CChar](repeating: 0, count: maxLen)
            let ret = buf.withUnsafeMutableBufferPointer { ptr in
                proc_pidpath(ownerPID, ptr.baseAddress, UInt32(maxLen))
            }
            guard ret > 0 else { continue }
            let path = String(bytes: buf.prefix(Int(ret)).map { UInt8(bitPattern: $0) }, encoding: .utf8) ?? ""
            guard let bundleURL = ProcInspector.resolveEnclosingBundleURL(forExecutablePath: path) else { continue }
            let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
            guard let data = try? Data(contentsOf: plistURL),
                  let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let ownerBundleID = dict["CFBundleIdentifier"] as? String else {
                continue
            }
            if ownerBundleID == bundleId {
                return .visibleWindow
            }
        }
        return .clear
    }

    public func hasVisibleInputMethodWindow(bundleId: String) -> Bool {
        probeVisibleInputMethodWindow(bundleId: bundleId) != .clear
    }
}
