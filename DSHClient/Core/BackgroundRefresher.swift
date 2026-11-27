import Foundation
import BackgroundTasks
import UIKit

/// 后台刷新：App 退到后台后，由系统择机唤醒一次，补发这段时间攒下的通知。
///
/// 为什么需要它：iOS 会在几十秒内挂起 App，WebSocket 随之断开。
/// 真正实时的推送要靠 APNs + 服务端改造，那条路目前走不通，所以采用
/// 「定期醒来重连一次 → 和落盘状态对比 → 补发通知」的折中方案。
///
/// 注意：系统不保证唤醒频率（可能几十分钟甚至更久），这是尽力而为。
enum BackgroundRefresher {

    static let taskIdentifier = "com.dsh.mobile.client.background-refresh"

    /// 登记系统调度器（必须在 didFinishLaunching 里调用）
    static func register() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: taskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refreshTask)
        }
    }

    /// 退到后台时预约下一次
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        // 最早 15 分钟后；系统实际何时执行由它决定
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    // MARK: - 执行

    private static func handle(_ task: BGAppRefreshTask) {
        // 先把下一次预约上，否则只会执行一次
        schedule()

        let work = Task { @MainActor in
            await runRefresh()
        }

        task.expirationHandler = {
            work.cancel()
        }

        Task {
            _ = await work.value
            let cancelled = work.isCancelled
            task.setTaskCompleted(success: !cancelled)
        }
    }

    /// 短暂重连所有服务端，让值守逻辑对比落盘状态并补发通知
    @MainActor
    private static func runRefresh() async {
        let servers = AppDatabase.shared.loadServers()
        guard !servers.isEmpty else { return }

        let monitor = FleetMonitor()
        var connections: [ServerConnection] = []

        for server in servers {
            let connection = ServerConnection(server: server)
            connections.append(connection)
        }

        // 并发连上
        await withTaskGroup(of: Void.self) { group in
            for connection in connections {
                group.addTask { await connection.ensureConnected() }
            }
            await group.waitForAll()
        }

        // 给 control 基线留出时间：FleetMonitor 会在这里对比状态并补通知
        for (index, connection) in connections.enumerated() {
            if connection.phase.isReady {
                monitor.start(server: servers[index], connection: connection)
            }
        }

        try? await Task.sleep(nanoseconds: 12 * 1_000_000_000)

        monitor.stopAll()
        for connection in connections { connection.stop() }
    }
}