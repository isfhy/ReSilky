// SPDX-License-Identifier: GPL-3.0-only

import Darwin
import Foundation
import ReSilkyCore

public struct SystemMetricsCollector: SystemMetricsCollecting {
    public init() {}

    public func collectMetrics(from processes: [ProcessIdentity]) -> SnapshotAvailability {
        collectMetrics(from: processes, runtimeSamples: [:])
    }

    public func collectMetrics(
        from processes: [ProcessIdentity],
        runtimeSamples: [Int32: ProcessRuntimeSample]
    ) -> SnapshotAvailability {
        guard let hwModel = sysctlString("hw.model"), !hwModel.isEmpty else {
            return .unavailable(reason: "无法读取 hw.model")
        }
        guard let uptime = readUptimeSeconds() else {
            return .unavailable(reason: "无法读取 kern.boottime")
        }
        guard let swap = readSwapUsage() else {
            return .unavailable(reason: "无法读取 vm.swapusage")
        }
        guard let load = readLoadAvg() else {
            return .unavailable(reason: "无法读取 vm.loadavg")
        }

        let freePctResult = readMemoryPressureFreePercent(timeoutSeconds: 1.5)
        guard case .success(let freePct) = freePctResult else {
            if case .failure(let err) = freePctResult {
                return .unavailable(reason: err.localizedDescription)
            }
            return .unavailable(reason: "memory_pressure 读取失败")
        }

        let osVer = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "macOS \(osVer.majorVersion).\(osVer.minorVersion).\(osVer.patchVersion)"
        let cores = ProcessInfo.processInfo.processorCount
        let physicalMem = ProcessInfo.processInfo.physicalMemory

        var wsCPU = 0.0
        var wsRSS = 0.0
        let wsSamples = runtimeSamples.values.filter { $0.executablePath.hasSuffix("/WindowServer") }
        if !wsSamples.isEmpty {
            for sample in wsSamples {
                wsCPU += sample.cpuPercent
                wsRSS += sample.rssMiB
            }
        } else {
            for p in processes where p.execPath.hasSuffix("/WindowServer") {
                wsRSS += p.rusage?.rssMiB ?? 0.0
            }
        }

        let metrics = SystemMetrics(
            osVersion: osVersion,
            hardwareModelCode: hwModel,
            hardwareModelName: HardwareModelMapper.genericDisplayName(forHwModel: hwModel),
            uptimeSeconds: uptime,
            cpuCores: cores,
            physicalMemoryBytes: physicalMem,
            memoryFreePercent: freePct,
            swapUsedBytes: swap.used,
            swapTotalBytes: swap.total,
            load1m: (load.0 * 100).rounded() / 100,
            load5m: (load.1 * 100).rounded() / 100,
            load15m: (load.2 * 100).rounded() / 100,
            windowServerCPUPercent: (wsCPU * 10).rounded() / 10,
            windowServerRSSMiB: (wsRSS * 10).rounded() / 10,
            totalProcessCount: max(processes.count, runtimeSamples.count)
        )
        return .available(metrics)
    }

    private func sysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(bytes: bytes, encoding: .utf8)
    }

    private func readUptimeSeconds() -> Int? {
        var boottime = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &boottime, &size, nil, 0) == 0 else { return nil }
        let bootEpoch = TimeInterval(boottime.tv_sec) + TimeInterval(boottime.tv_usec) / 1_000_000.0
        return max(0, Int(Date().timeIntervalSince1970 - bootEpoch))
    }

    private func readSwapUsage() -> (used: UInt64, total: UInt64)? {
        var xsw = xsw_usage()
        var size = MemoryLayout<xsw_usage>.stride
        guard sysctlbyname("vm.swapusage", &xsw, &size, nil, 0) == 0 else { return nil }
        return (xsw.xsu_used, xsw.xsu_total)
    }

    private func readLoadAvg() -> (Double, Double, Double)? {
        var la = loadavg()
        var size = MemoryLayout<loadavg>.stride
        guard sysctlbyname("vm.loadavg", &la, &size, nil, 0) == 0, la.fscale > 0 else { return nil }
        let scale = Double(la.fscale)
        return (Double(la.ldavg.0) / scale, Double(la.ldavg.1) / scale, Double(la.ldavg.2) / scale)
    }

    private enum MetricsProbeError: LocalizedError {
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .failed(let msg): return msg
            }
        }
    }

    private func readMemoryPressureFreePercent(timeoutSeconds: TimeInterval) -> Result<Int, MetricsProbeError> {
        let outputData: Data
        switch BoundedProcessRunner.run(
            executablePath: "/usr/bin/memory_pressure",
            arguments: ["-Q"],
            mergeStderr: true,
            timeoutSeconds: timeoutSeconds
        ) {
        case .success(let data):
            outputData = data
        case .failure(let err):
            return .failure(.failed("memory_pressure \(err.errorDescription ?? "执行失败")"))
        }

        let out = String(data: outputData, encoding: .utf8) ?? ""
        for line in out.split(separator: "\n") {
            if line.contains("free percentage:"),
               let colonIdx = line.firstIndex(of: ":") {
                let rhs = line[line.index(after: colonIdx)...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "%", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let val = Int(rhs), (0...100).contains(val) {
                    return .success(val)
                }
            }
        }
        return .failure(.failed("memory_pressure 输出缺失或格式异常"))
    }
}

enum BoundedProcessRunnerError: LocalizedError {
    case launchFailed(String)
    case timedOut(TimeInterval)
    case nonZeroExit(Int32)

    var errorDescription: String? {
        switch self {
        case .launchFailed(let msg):
            return "启动失败: \(msg)"
        case .timedOut(let sec):
            return "超时 (> \(sec)s)"
        case .nonZeroExit(let code):
            return "异常退出 (code=\(code))"
        }
    }
}

enum BoundedProcessRunner {
    static func run(
        executablePath: String,
        arguments: [String],
        mergeStderr: Bool = false,
        timeoutSeconds: TimeInterval = 1.5
    ) -> Result<Data, BoundedProcessRunnerError> {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = mergeStderr ? pipe : FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return .failure(.launchFailed(error.localizedDescription))
        }

        final class LockedDataBox: @unchecked Sendable {
            private let lock = NSLock()
            private var data = Data()
            private var finished = false

            func store(_ value: Data) {
                lock.lock()
                data = value
                finished = true
                lock.unlock()
            }

            func takeIfFinished() -> Data? {
                lock.lock()
                defer { lock.unlock() }
                return finished ? data : nil
            }
        }

        let box = LockedDataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let captured = pipe.fileHandleForReading.readDataToEndOfFile()
            box.store(captured)
            group.leave()
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.015)
        }

        if proc.isRunning {
            proc.terminate()
            Thread.sleep(forTimeInterval: 0.03)
            if proc.isRunning {
                Darwin.kill(proc.processIdentifier, SIGKILL)
            }
            proc.waitUntilExit()
            return .failure(.timedOut(timeoutSeconds))
        }

        proc.waitUntilExit()
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else {
            return .failure(.timedOut(timeoutSeconds))
        }
        let waitResult = group.wait(timeout: .now() + remaining)
        guard waitResult == .success, let capturedData = box.takeIfFinished() else {
            return .failure(.timedOut(timeoutSeconds))
        }
        guard proc.terminationStatus == 0 else {
            return .failure(.nonZeroExit(proc.terminationStatus))
        }
        return .success(capturedData)
    }
}
