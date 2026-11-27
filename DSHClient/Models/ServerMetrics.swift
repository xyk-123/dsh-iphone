import Foundation

/// 服务器运行指标：CPU / 内存 / 负载。
///
/// 数据来源很直接：`/api/file?path=/proc/...` 能读服务器上的任意文件，
/// 所以直接读 `/proc/stat`、`/proc/meminfo`、`/proc/loadavg` 自己算，
/// **不需要服务端做任何改造**。
///
/// 解析函数都是纯函数，方便单测。
struct ServerMetrics: Equatable {
    /// CPU 使用率 0…1
    var cpu: Double
    /// 内存使用率 0…1
    var memory: Double
    var memoryUsedBytes: UInt64
    var memoryTotalBytes: UInt64
    var load1: Double
    var sampledAt: Date

    var cpuPercent: Int { Int((cpu * 100).rounded()) }
    var memoryPercent: Int { Int((memory * 100).rounded()) }
}

// MARK: - /proc/stat 解析

/// 一次 `cpu` 行的累计值
struct ProcStatSample: Equatable {
    let busy: UInt64
    let total: UInt64

    /// 两次采样的差值算出使用率
    static func usage(previous: ProcStatSample, current: ProcStatSample) -> Double? {
        guard current.total > previous.total else { return nil }
        let totalDelta = current.total &- previous.total
        let busyDelta = current.busy >= previous.busy ? current.busy - previous.busy : 0
        guard totalDelta > 0 else { return nil }
        return min(1, max(0, Double(busyDelta) / Double(totalDelta)))
    }
}

enum ProcParser {

    /// 解析 `/proc/stat` 的第一行 `cpu ...`。
    ///
    /// 字段依次是 user nice system idle iowait irq softirq steal …
    /// 其中 idle 和 iowait 不算忙。
    static func parseStat(_ text: String) -> ProcStatSample? {
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard let first = parts.first, first == "cpu", parts.count >= 5 else { continue }

            var values: [UInt64] = []
            for part in parts.dropFirst() {
                guard let value = UInt64(part) else { break }
                values.append(value)
            }
            guard values.count >= 4 else { return nil }

            let idle = values[3] + (values.count > 4 ? values[4] : 0)   // idle + iowait
            let total = values.reduce(0, &+)
            guard total > 0 else { return nil }
            return ProcStatSample(busy: total - idle, total: total)
        }
        return nil
    }

    struct MemoryInfo: Equatable {
        let totalBytes: UInt64
        let availableBytes: UInt64

        var usedBytes: UInt64 { totalBytes > availableBytes ? totalBytes - availableBytes : 0 }
        var usedPercent: Double {
            guard totalBytes > 0 else { return 0 }
            return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
        }
    }

    /// 解析 `/proc/meminfo`。
    ///
    /// 优先用 `MemAvailable`（内核 3.14+）；没有就退回
    /// `MemFree + Buffers + Cached`，这是老内核的等价估算。
    static func parseMeminfo(_ text: String) -> MemoryInfo? {
        var values: [String: UInt64] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2 else { continue }
            let key = String(parts[0]).replacingOccurrences(of: ":", with: "")
            if let number = UInt64(parts[1]) {
                values[key] = number   // 单位 kB
            }
        }
        guard let totalKb = values["MemTotal"], totalKb > 0 else { return nil }

        let availableKb: UInt64
        if let available = values["MemAvailable"] {
            availableKb = available
        } else {
            availableKb = (values["MemFree"] ?? 0)
                + (values["Buffers"] ?? 0)
                + (values["Cached"] ?? 0)
        }
        return MemoryInfo(totalBytes: totalKb * 1024, availableBytes: availableKb * 1024)
    }

    /// 解析 `/proc/loadavg` 的第一个数（1 分钟负载）
    static func parseLoad1(_ text: String) -> Double? {
        guard let first = text.split(separator: " ").first,
              let value = Double(first) else { return nil }
        return value
    }
}