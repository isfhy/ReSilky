// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum ResourceClueRadar {
    public static func analyze(
        metrics: SystemMetrics,
        userProcesses: [ProcessIdentity],
        allProcesses: [ProcessIdentity],
        protectedSnapshots: [ProtectedSnapshot],
        processCPUPercents: [Int32: Double],
        processElapsedSeconds: [Int32: TimeInterval]
    ) -> [ResourceClue] {
        var clues: [ResourceClue] = []

        // 1. Long-running high-CPU background CLI / orphan tasks (> 30 min & > 70% CPU)
        for proc in userProcesses {
            guard proc.bundleURL == nil,
                  !proc.execPath.contains(".app/"),
                  !proc.execPath.contains(".appex/"),
                  !proc.execPath.contains(".xpc/") else {
                continue
            }
            let elapsed = processElapsedSeconds[proc.pid] ?? 0
            let cpu = processCPUPercents[proc.pid] ?? 0
            if elapsed > 1800, cpu > 70.0 {
                let minutes = Double(Int(elapsed / 60))
                let roundedCPU = (cpu * 10).rounded() / 10
                clues.append(ResourceClue(
                    category: .longRunningCLI,
                    title: "长时高占后台 CLI 线索：\(proc.executableName)",
                    detail: String(
                        format: "PID %d 已运行 %d 分钟，当前 CPU %.1f%%，建议核查是否为残留构建或脚本任务。",
                        proc.pid,
                        Int(minutes),
                        cpu
                    ),
                    processName: proc.executableName,
                    pid: proc.pid,
                    primaryValue: minutes,
                    secondaryValue: roundedCPU
                ))
            }
        }

        // 2. Spotlight indexing or media analysis
        for proc in allProcesses {
            let name = proc.executableName
            let cpu = processCPUPercents[proc.pid] ?? 0
            if name == "mds_stores", cpu > 35.0 {
                clues.append(ResourceClue(
                    category: .systemIndexingOrMediaAnalysis,
                    title: "Spotlight 正在后台建立索引",
                    detail: String(format: "mds_stores 当前 CPU %.1f%%，属于系统正常索引维护，建议等待其自动完成。", cpu),
                    processName: name,
                    pid: proc.pid,
                    primaryValue: (cpu * 10).rounded() / 10
                ))
            } else if name == "photoanalysisd", cpu > 40.0 {
                clues.append(ResourceClue(
                    category: .systemIndexingOrMediaAnalysis,
                    title: "系统相册分析任务运行中",
                    detail: String(format: "photoanalysisd 当前 CPU %.1f%%，属于系统正常多媒体分析，建议等待完成。", cpu),
                    processName: name,
                    pid: proc.pid,
                    primaryValue: (cpu * 10).rounded() / 10
                ))
            }
        }

        // 3. Swap / protected memory pressure
        if metrics.physicalMemoryBytes > 0 {
            let swapRatio = Double(metrics.swapUsedBytes) / Double(metrics.physicalMemoryBytes)
            let topProtectedMiB = protectedSnapshots.prefix(3).reduce(0.0) { $0 + $1.rssMiB }
            if metrics.memoryFreePercent < 25 && topProtectedMiB > 4096 {
                clues.append(ResourceClue(
                    category: .swapOrProtectedMemoryPressure,
                    title: "内存压力主要来自受保护核心组件",
                    detail: String(
                        format: "Swap 占用占比 %.0f%%，受保护核心前 3 项合计 %.0f MiB，建议手动保存工作后按需减少浏览器标签页或大型工程。",
                        swapRatio * 100,
                        topProtectedMiB
                    ),
                    primaryValue: (swapRatio * 100).rounded(),
                    secondaryValue: topProtectedMiB.rounded()
                ))
            } else if swapRatio > 0.35 {
                clues.append(ResourceClue(
                    category: .swapOrProtectedMemoryPressure,
                    title: "交换内存 Swap 占用偏高",
                    detail: String(
                        format: "当前 Swap 占用相当于物理内存的 %.0f%%（受保护核心前 3 项合计 %.0f MiB），可先关闭暂不使用的应用缓解压力。",
                        swapRatio * 100,
                        topProtectedMiB
                    ),
                    primaryValue: (swapRatio * 100).rounded(),
                    secondaryValue: topProtectedMiB.rounded()
                ))
            }
        }

        // 4. WindowServer high load (aligned with single-core 150% scale threshold > 85%)
        if metrics.windowServerCPUPercent > 85.0 {
            clues.append(ResourceClue(
                category: .windowServerLoad,
                title: "WindowServer 图形合成负载偏高",
                detail: String(
                    format: "WindowServer 当前 CPU %.1f%%，可能与外接高分屏缩放、多桌面切换或屏幕录制相关。",
                    metrics.windowServerCPUPercent
                ),
                processName: "WindowServer",
                primaryValue: (metrics.windowServerCPUPercent * 10).rounded() / 10
            ))
        }

        return clues
    }
}
