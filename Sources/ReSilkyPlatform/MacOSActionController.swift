// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import CoreGraphics
import Darwin
import Foundation
import ReSilkyCore

public struct MacOSActionController: ProcessActionControlling {
    public init() {}

    public func sendSigterm(pid: Int32) -> Int32 {
        guard pid > 1 else { return EPERM }
        if Darwin.kill(pid, SIGTERM) == 0 {
            return 0
        }
        return errno
    }

    public func isIgnoringSigterm(pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var kp = kinfo_proc()
        var len = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &kp, &len, nil, 0) == 0, len > 0 else {
            return false
        }
        let termBit: UInt32 = 1 << (UInt32(SIGTERM) - 1)
        return (kp.kp_proc.p_sigignore & termBit) != 0
    }

    public func sendInterruptToAppleService(pid: Int32) -> Int32 {
        guard pid > 1 else { return EPERM }
        if Darwin.kill(pid, SIGINT) == 0 {
            return 0
        }
        return errno
    }

    public func requestGracefulTerminate(identity: ProcessIdentity) -> Bool {
        guard identity.pid > 1 else { return false }
        guard let app = NSRunningApplication(processIdentifier: identity.pid) else {
            return false
        }
        guard let appExec = app.executableURL?.standardizedFileURL.path,
              appExec == URL(fileURLWithPath: identity.execPath).standardizedFileURL.path else {
            return false
        }
        if let expectedBundle = identity.bundleURL?.standardizedFileURL.path {
            guard let actualBundle = app.bundleURL?.standardizedFileURL.path,
                  actualBundle == expectedBundle else {
                return false
            }
        }
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let ret = withUnsafeMutablePointer(to: &bsd) { ptr in
            proc_pidinfo(identity.pid, PROC_PIDTBSDINFO, 0, ptr, size)
        }
        guard ret == size,
              bsd.pbi_uid == identity.uid,
              Int64(bsd.pbi_start_tvsec) == identity.startTimeSec,
              Int32(bsd.pbi_start_tvusec) == identity.startTimeUsec else {
            return false
        }
        return app.terminate()
    }

    public func checkProcessLiveness(pid: Int32, startTimeSec: Int64, startTimeUsec: Int32) -> ProcessLiveness {
        guard pid > 0 else { return .unknown }
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        errno = 0
        let ret = withUnsafeMutablePointer(to: &bsd) { ptr in
            proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, ptr, size)
        }
        let err = errno
        if ret == size {
            let matches = (Int64(bsd.pbi_start_tvsec) == startTimeSec && Int32(bsd.pbi_start_tvusec) == startTimeUsec)
            return matches ? .alive : .exited
        }
        return err == ESRCH ? .exited : .unknown
    }

    public func isProcessAlive(pid: Int32, startTimeSec: Int64, startTimeUsec: Int32) -> Bool {
        checkProcessLiveness(pid: pid, startTimeSec: startTimeSec, startTimeUsec: startTimeUsec) == .alive
    }

    public func reopenApplication(at url: URL) -> Bool {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.allowsRunningApplicationSubstitution = false

        final class ResultBox: @unchecked Sendable {
            private let lock = NSLock()
            private var succeeded = false

            func set(_ val: Bool) {
                lock.lock()
                succeeded = val
                lock.unlock()
            }

            func get() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                return succeeded
            }
        }
        let box = ResultBox()
        let sem = DispatchSemaphore(value: 0)

        NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
            if let app, error == nil {
                DispatchQueue.main.async {
                    _ = app.hide()
                }
            }
            box.set(app != nil && error == nil)
            sem.signal()
        }

        guard sem.wait(timeout: .now() + 5.0) == .success else {
            return false
        }
        return box.get()
    }
}

public struct MacOSAppDiscovery: AppDiscoveryProviding {
    public init() {}

    public func installedApplicationURLs(forBundleIdentifier bundleId: String) -> [URL] {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleId)
    }
}

public final class MacOSSessionChecker: SystemSessionChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var wakeEpochValue: UInt64 = 1

    public init() {}

    public func incrementWakeEpoch() {
        lock.lock()
        wakeEpochValue &+= 1
        lock.unlock()
    }

    private static func strictBool(_ raw: Any?) -> Bool? {
        guard let raw else { return nil }
        let cfObj = raw as CFTypeRef
        guard CFGetTypeID(cfObj) == CFBooleanGetTypeID(),
              let flag = raw as? Bool else {
            return nil
        }
        return flag
    }

    private static func strictUInt32(_ raw: Any?) -> UInt32? {
        guard let raw else { return nil }
        let cfObj = raw as CFTypeRef
        guard CFGetTypeID(cfObj) != CFBooleanGetTypeID(),
              let num = raw as? NSNumber else {
            return nil
        }
        let val = num.int64Value
        guard val >= 0, val <= Int64(UInt32.max) else {
            return nil
        }
        return UInt32(val)
    }

    public static func evaluateSessionDictionary(
        _ dict: [String: Any]?,
        callerUID: UInt32
    ) -> (consoleSessionID: UInt32, isScreenLocked: Bool) {
        guard let dict, !dict.isEmpty, callerUID > 0 else {
            return (0, true)
        }

        var consoleID: UInt32 = 0
        for key in ["kCGSSessionAuditIDKey", "kSCSecuritySessionID", kCGSessionConsoleSetKey as String] {
            if let raw = dict[key] {
                guard let parsed = strictUInt32(raw), parsed > 0 else {
                    return (0, true)
                }
                consoleID = parsed
                break
            }
        }
        guard consoleID > 0 else {
            return (0, true)
        }

        let onConsoleRaw = dict[kCGSessionOnConsoleKey as String] ?? dict["kCGSSessionOnConsoleKey"]
        guard let onConsole = strictBool(onConsoleRaw), onConsole else {
            return (consoleID, true)
        }

        if let loginRaw = dict[kCGSessionLoginDoneKey as String] {
            guard let loginDone = strictBool(loginRaw), loginDone else {
                return (consoleID, true)
            }
        }

        if let lockedRaw = dict["CGSSessionScreenIsLocked"] {
            guard let screenLocked = strictBool(lockedRaw), !screenLocked else {
                return (consoleID, true)
            }
        }

        if let uidRaw = dict[kCGSessionUserIDKey as String] ?? dict["kCGSSessionUserIDKey"] {
            guard let sessionUID = strictUInt32(uidRaw), sessionUID == callerUID else {
                return (consoleID, true)
            }
        }

        return (consoleID, false)
    }

    public func currentSessionState() -> SystemSessionState {
        let uid = Darwin.getuid()
        let dict = CGSessionCopyCurrentDictionary() as? [String: Any]
        let eval = Self.evaluateSessionDictionary(dict, callerUID: uid)

        lock.lock()
        let epoch = wakeEpochValue
        lock.unlock()

        return SystemSessionState(
            callerUID: uid,
            consoleSessionID: eval.consoleSessionID,
            isScreenLocked: eval.isScreenLocked,
            wakeEpoch: epoch
        )
    }
}
