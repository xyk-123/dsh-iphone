import Foundation
import SwiftUI

/// 采集各服务端的 CPU / 内存指标。
///
/// 每次采样只发两个请求（`/proc/stat` 和 `/proc/meminfo`），
/// CPU 使用率靠「与上一次采样的差值」算出来 —— 所以第一次采样只建立基线，
/// 第二次开始才有数字，这是 `/proc/stat` 的固有特性。
@MainActor
final class ServerMetricsStore: ObservableObject {

    @Published private(set) var metrics: [String: ServerMetrics] = [:]
    @Published private(set) var errors: [String: String] = [:]

    /// 采样间隔
    private let interval: TimeInterval = 15
    private var loopTask: Task<Void, Never>?
    /// 上一次的 cpu 累计值，用于算差值
    private var lastStat: [String: ProcStatSample] = [:]
    private weak var appState: AppState?
    private var isRunning = false

    func start(appState: AppState) {
        guard !isRunning else { return }
        isRunning = true
        self.appState = appState
        loopTask?.cancel()
        loopTask = Task { [weak self] in
            // 首次稍等一下，避免和启动时的连接洪峰撞在一起
            try? await Task.sleep(nanoseconds: 800_000_000)
            while !Task.isCancelled {
                await self?.sampleAll()
                try? await Task.sleep(nanoseconds: UInt64((self?.interval ?? 15) * 1_000_000_000))
            }
        }
    }

    func stop() {
        isRunning = false
        loopTask?.cancel()
        loopTask = nil
    }

    /// 立刻刷新一次（下拉刷新时用）
    func refreshNow() async {
        await sampleAll()
    }

    // MARK: - 采样

    private func sampleAll() async {
        guard let appState else { return }
        let targets: [(ServerConfig, DSHAPI)] = appState.servers.compactMap { server in
            guard let api = appState.connection(for: server.id)?.api else { return nil }
            return (server, api)
        }

        await withTaskGroup(of: Void.self) { group in
            for (server, api) in targets {
                group.addTask { @MainActor in
                    await self.sample(server: server, api: api)
                }
            }
        }
    }

    private func sample(server: ServerConfig, api: DSHAPI) async {
        do {
            // 两个请求并发，省一半时间
            async let statData = api.serverFile(path: "/proc/stat")
            async let memData = api.serverFile(path: "/proc/meminfo")
            async let loadData = api.serverFile(path: "/proc/loadavg")

            let (statBytes, memBytes) = try await (statData, memData)
            let loadBytes = (try? await loadData) ?? Data()

            let statText = String(decoding: statBytes, as: UTF8.self)
            let memText = String(decoding: memBytes, as: UTF8.self)
            let loadText = String(decoding: loadBytes, as: UTF8.self)

            guard let stat = ProcParser.parseStat(statText),
                  let memory = ProcParser.parseMeminfo(memText) else {
                errors[server.id] = "无法解析 /proc 数据"
                return
            }

            // CPU 用差值算；第一次只存基线
            let previous = lastStat[server.id]
            lastStat[server.id] = stat

            guard let previous,
                  let cpu = ProcStatSample.usage(previous: previous, current: stat) else {
                // 只有内存可以立刻显示
                metrics[server.id] = ServerMetrics(
                    cpu: metrics[server.id]?.cpu ?? 0,
                    memory: memory.usedPercent,
                    memoryUsedBytes: memory.usedBytes,
                    memoryTotalBytes: memory.totalBytes,
                    load1: ProcParser.parseLoad1(loadText) ?? 0,
                    sampledAt: Date()
                )
                errors.removeValue(forKey: server.id)
                return
            }

            metrics[server.id] = ServerMetrics(
                cpu: cpu,
                memory: memory.usedPercent,
                memoryUsedBytes: memory.usedBytes,
                memoryTotalBytes: memory.totalBytes,
                load1: ProcParser.parseLoad1(loadText) ?? 0,
                sampledAt: Date()
            )
            errors.removeValue(forKey: server.id)
        } catch {
            // 非 Linux 服务端没有 /proc，这里会失败，界面上显示「不可用」即可
            errors[server.id] = error.localizedDescription
        }
    }
}