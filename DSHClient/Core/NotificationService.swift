import Foundation
import UserNotifications
import UIKit

/// 本地通知服务。
///
/// 说明一下能力边界：iOS 上没有常驻后台连接，真正的"微信式推送"必须由服务端
/// 通过 APNs 下发。DSH 服务端目前没有这个能力，所以客户端采用两条腿：
///
/// 1. **App 活着时**：`session/control` 投影流实时发现「任务跑完 / 等你确认」，
///    立刻发本地通知，体验和推送一致；
/// 2. **App 退到后台**：注册 `BGAppRefreshTask` 周期性唤醒，短暂重连把这段时间
///    攒下的事件补成通知（系统不保证时间，属尽力而为）。
///
/// 通知点开后能直接跳到对应会话。
@MainActor
final class NotificationService: NSObject, ObservableObject {

    static let shared = NotificationService()

    enum Kind: String {
        case taskFinished = "dsh.task.finished"
        case needsInput = "dsh.needs.input"

        var title: String {
            switch self {
            case .taskFinished: return "任务完成"
            case .needsInput: return "需要你确认"
            }
        }
    }

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published var taskFinishedEnabled: Bool {
        didSet { UserDefaults.standard.set(taskFinishedEnabled, forKey: "notify.taskFinished") }
    }
    @Published var needsInputEnabled: Bool {
        didSet { UserDefaults.standard.set(needsInputEnabled, forKey: "notify.needsInput") }
    }

    /// 点通知要跳转的目标
    @Published var pendingRoute: NotificationRoute?

    struct NotificationRoute: Equatable {
        let serverId: String
        let sessionId: String
        let title: String
    }

    private override init() {
        let defaults = UserDefaults.standard
        // 首次安装默认都开
        if defaults.object(forKey: "notify.taskFinished") == nil {
            defaults.set(true, forKey: "notify.taskFinished")
        }
        if defaults.object(forKey: "notify.needsInput") == nil {
            defaults.set(true, forKey: "notify.needsInput")
        }
        taskFinishedEnabled = defaults.bool(forKey: "notify.taskFinished")
        needsInputEnabled = defaults.bool(forKey: "notify.needsInput")
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    // MARK: - 权限

    func requestAuthorizationIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus

        guard settings.authorizationStatus == .notDetermined else { return }
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            authorizationStatus = await center.notificationSettings().authorizationStatus
        } catch {
            authorizationStatus = .denied
        }
    }

    func refreshAuthorizationStatus() async {
        authorizationStatus = await UNUserNotificationCenter.current()
            .notificationSettings().authorizationStatus
    }

    var isAuthorized: Bool {
        authorizationStatus == .authorized || authorizationStatus == .provisional
    }

    // MARK: - 发通知

    /// 任务结束
    func notifyTaskFinished(
        serverName: String,
        serverId: String,
        sessionId: String,
        sessionTitle: String,
        preview: String?
    ) {
        guard taskFinishedEnabled else { return }
        let body: String
        if let preview, !preview.isEmpty {
            body = preview.count > 60 ? String(preview.prefix(60)) + "…" : preview
        } else {
            body = "\(sessionTitle)"
        }
        deliver(
            kind: .taskFinished,
            identifier: "finished-\(serverId)-\(sessionId)-\(Int(Date().timeIntervalSince1970))",
            title: "\(serverName) · 任务完成",
            body: body,
            route: NotificationRoute(serverId: serverId, sessionId: sessionId, title: sessionTitle)
        )
    }

    /// 等你确认（审批 / 提问）
    func notifyNeedsInput(
        serverName: String,
        serverId: String,
        sessionId: String,
        sessionTitle: String,
        question: String?
    ) {
        guard needsInputEnabled else { return }
        deliver(
            kind: .needsInput,
            identifier: "input-\(serverId)-\(sessionId)-\(Int(Date().timeIntervalSince1970))",
            title: "\(serverName) · 需要你确认",
            body: question?.isEmpty == false ? (question ?? "") : "\(sessionTitle) 正在等你回应",
            route: NotificationRoute(serverId: serverId, sessionId: sessionId, title: sessionTitle),
            timeSensitive: true
        )
    }

    /// 设置页的测试通知
    func sendTestNotification() {
        deliver(
            kind: .taskFinished,
            identifier: "test-\(UUID().uuidString)",
            title: "测试通知",
            body: "如果你看到这条，说明通知已打开。",
            route: nil
        )
    }

    private func deliver(
        kind: Kind,
        identifier: String,
        title: String,
        body: String,
        route: NotificationRoute?,
        timeSensitive: Bool = false
    ) {
        guard isAuthorized else { return }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if timeSensitive {
            content.interruptionLevel = .timeSensitive
        }
        if let route {
            content.userInfo = [
                "serverId": route.serverId,
                "sessionId": route.sessionId,
                "title": route.title,
            ]
        }

        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil   // 立即投递
        )
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    /// 清掉某个会话的未读通知（进入会话时调用）
    func clearNotifications(serverId: String, sessionId: String) {
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            let ids = delivered.compactMap { item -> String? in
                let info = item.request.content.userInfo
                guard info["serverId"] as? String == serverId,
                      info["sessionId"] as? String == sessionId else { return nil }
                return item.request.identifier
            }
            UNUserNotificationCenter.current()
                .removeDeliveredNotifications(withIdentifiers: ids)
        }
    }
}

// MARK: - 点击处理

extension NotificationService: UNUserNotificationCenterDelegate {

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // 前台也弹，方便盯着别的会话时也不漏
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let serverId = info["serverId"] as? String
        let sessionId = info["sessionId"] as? String
        let title = info["title"] as? String ?? ""

        if let serverId, let sessionId {
            Task { @MainActor in
                NotificationService.shared.pendingRoute = .init(
                    serverId: serverId, sessionId: sessionId, title: title
                )
            }
        }
        completionHandler()
    }
}