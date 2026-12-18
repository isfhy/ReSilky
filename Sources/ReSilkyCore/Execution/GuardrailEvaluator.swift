// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public struct GuardrailDecision: Sendable, Equatable {
    public let allow: Bool
    public let skipReason: SkipReason?
    public let detail: String

    public init(allow: Bool, skipReason: SkipReason? = nil, detail: String) {
        self.allow = allow
        self.skipReason = skipReason
        self.detail = detail
    }

    public static func allowed(_ detail: String = "四重 Fail-Closed 护栏全部通过") -> GuardrailDecision {
        GuardrailDecision(allow: true, skipReason: nil, detail: detail)
    }

    public static func blocked(_ reason: SkipReason, detail: String) -> GuardrailDecision {
        GuardrailDecision(allow: false, skipReason: reason, detail: detail)
    }
}

public enum GuardrailEvaluator {
    public static let minimumLogCalmSeconds: TimeInterval = 60.0
    public static let minimumSampleWindowSeconds: TimeInterval = 0.8
    public static let maxSampleWindowSeconds: TimeInterval = 15.0
    public static let maxAllowedDaemonCPUPercent: Double = 1.0

    public static func evaluateSynology(
        t0: SynologyBaselineSnapshot?,
        t1LogStat: SynologyLogStat,
        t1Daemons: [ProcessRusagePoint],
        now: Date,
        nowMonotonicSeconds: Double? = nil
    ) -> GuardrailDecision {
        // Factor 1: Log existence & readability (Fail-Closed)
        guard t1LogStat.status == .available, let modDate = t1LogStat.modificationDate else {
            return .blocked(.synologyLogUnavailable, detail: "Synology Drive 日志缺失或不可读，按 Fail-Closed 跳过")
        }

        // Factor 2: 60s calm period & future timestamp check
        let ageSinceMod = now.timeIntervalSince(modDate)
        if ageSinceMod < 0 {
            return .blocked(.synologyLogRecentlyModified, detail: "Synology Drive 日志存在异常未来时间戳，已安全跳过")
        }
        if ageSinceMod < minimumLogCalmSeconds {
            return .blocked(
                .synologyLogRecentlyModified,
                detail: String(format: "Synology Drive 日志 %.1fs 前曾写入（需 ≥ 60s 冷静期），已安全跳过", ageSinceMod)
            )
        }

        // Must have baseline t0 and valid log stability between t0 and t1
        guard let t0 else {
            return .blocked(.synologyBurstOrMissingSample, detail: "缺少 t0 基准采样，按 Fail-Closed 跳过")
        }
        guard t0.logStat.status == .available else {
            return .blocked(.synologyLogUnavailable, detail: "t0 采样时 Synology Drive 日志不可用，已安全跳过")
        }
        if t0.logStat.inode != t1LogStat.inode ||
           t0.logStat.modificationDate != t1LogStat.modificationDate ||
           t0.logStat.sizeBytes != t1LogStat.sizeBytes {
            return .blocked(.synologyLogRotatedOrChanged, detail: "t0→t1 期间 Synology Drive 日志发生写入或轮转，已安全跳过")
        }

        let dt: TimeInterval
        if let t0Mono = t0.capturedMonotonicSeconds, let t1Mono = nowMonotonicSeconds {
            dt = t1Mono - t0Mono
        } else {
            dt = now.timeIntervalSince(t0.capturedAt)
        }
        guard dt.isFinite, dt >= minimumSampleWindowSeconds else {
            return .blocked(.synologyBurstOrMissingSample, detail: "t0→t1 采样窗口不足 0.8s，已安全跳过")
        }
        guard dt <= maxSampleWindowSeconds else {
            return .blocked(.synologyBurstOrMissingSample, detail: "t0→t1 采样间隔过长（已超 15s），需重新采集短窗口样本")
        }

        if t0.daemonSamples.isEmpty || t1Daemons.isEmpty {
            return .blocked(.synologyBurstOrMissingSample, detail: "未观测到完整的 Synology daemon 运行样本，按 Fail-Closed 跳过")
        }
        let hasT0Daemon = t0.daemonSamples.contains { $0.executableName == "cloud-drive-daemon" }
        let hasT1Daemon = t1Daemons.contains { $0.executableName == "cloud-drive-daemon" }
        guard hasT0Daemon && hasT1Daemon else {
            return .blocked(.synologyBurstOrMissingSample, detail: "缺少 cloud-drive-daemon 核心守护进程样本，按 Fail-Closed 跳过")
        }

        var t0ByInstance: [String: ProcessRusagePoint] = [:]
        for d0 in t0.daemonSamples {
            let key = "\(d0.pid):\(d0.startTimeSec).\(d0.startTimeUsec)"
            if t0ByInstance.updateValue(d0, forKey: key) != nil {
                return .blocked(.synologyBurstOrMissingSample, detail: "t0→t1 期间 Synology 守护进程实例集合发生变化，已安全跳过")
            }
        }
        if t0ByInstance.count != t1Daemons.count {
            return .blocked(.synologyBurstOrMissingSample, detail: "t0→t1 期间 Synology 守护进程实例集合发生变化，已安全跳过")
        }

        var seenT1Keys = Set<String>()
        var totalCPU = 0.0
        for d1 in t1Daemons {
            let key = "\(d1.pid):\(d1.startTimeSec).\(d1.startTimeUsec)"
            if !seenT1Keys.insert(key).inserted {
                return .blocked(.synologyBurstOrMissingSample, detail: "t0→t1 期间 Synology 守护进程实例集合发生变化，已安全跳过")
            }
            guard let d0 = t0ByInstance[key] else {
                // New daemon spawned during t0 -> t1 window indicates burst activity
                return .blocked(.synologyBurstOrMissingSample, detail: "t0→t1 期间检测到新启动 Synology 守护进程，已安全跳过")
            }

            // Factor 4: Zero disk IO tolerance
            if d1.diskReadBytes < d0.diskReadBytes || d1.diskWriteBytes < d0.diskWriteBytes {
                return .blocked(.synologyDaemonDiskIOActive, detail: "Synology 守护进程磁盘 IO 计数器异常变化，已安全跳过")
            }
            let ioDelta = (d1.diskReadBytes - d0.diskReadBytes) + (d1.diskWriteBytes - d0.diskWriteBytes)
            if ioDelta > 0 {
                return .blocked(.synologyDaemonDiskIOActive, detail: "Synology 守护进程磁盘 IO 增量 \(ioDelta) B > 0，已安全跳过")
            }

            // Factor 3: Instant CPU delta <= 1.0%
            if d1.totalCPUTimeNs < d0.totalCPUTimeNs {
                return .blocked(.synologyDaemonBusyCPU, detail: "Synology 守护进程 CPU 计数器异常，已安全跳过")
            }
            let cpuDeltaNs = Double(d1.totalCPUTimeNs - d0.totalCPUTimeNs)
            let cpuPercent = (cpuDeltaNs / (dt * 1_000_000_000.0)) * 100.0
            if cpuPercent > maxAllowedDaemonCPUPercent {
                return .blocked(
                    .synologyDaemonBusyCPU,
                    detail: String(format: "Synology 守护进程瞬时 CPU %.2f%% > 1.0%%，已安全跳过", cpuPercent)
                )
            }
            totalCPU += cpuPercent
        }

        if totalCPU > maxAllowedDaemonCPUPercent {
            return .blocked(
                .synologyDaemonBusyCPU,
                detail: String(format: "Synology 守护进程合计瞬时 CPU %.2f%% > 1.0%%，已安全跳过", totalCPU)
            )
        }

        return .allowed()
    }
}
