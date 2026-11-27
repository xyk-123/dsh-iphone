import SwiftUI

/// 设置页：全局偏好、缓存、测试模式状态、关于。
struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var notifications = NotificationService.shared
    @AppStorage("showReasoningByDefault") private var showReasoningByDefault = true
    @AppStorage("sendOnEnter") private var sendOnEnter = true
    @AppStorage("appearanceMode") private var appearanceRaw = AppearanceMode.system.rawValue
    @State private var cacheSize: String = "计算中…"
    @State private var imageCacheSize: String = "计算中…"
    @State private var cleared = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker(selection: $appearanceRaw) {
                        ForEach(AppearanceMode.allCases) { mode in
                            Label(mode.label, systemImage: mode.icon).tag(mode.rawValue)
                        }
                    } label: {
                        Label("外观", systemImage: "circle.lefthalf.filled")
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("外观")
                } footer: {
                    Text("「自动」跟随系统深浅色；也可以强制浅色或深色。")
                }

                Section {
                    Toggle(isOn: $showReasoningByDefault) {
                        Label("默认显示思考过程", systemImage: "brain")
                    }
                    Toggle(isOn: $sendOnEnter) {
                        Label("回车发送消息", systemImage: "return")
                    }
                } header: {
                    Text("聊天")
                } footer: {
                    Text("思考过程可以在单个会话里临时开关，这里设置的是默认值。")
                }

                Section {
                    LabeledContent("系统权限", value: permissionText)
                    Toggle(isOn: $notifications.taskFinishedEnabled) {
                        Label("任务完成提醒", systemImage: "checkmark.circle")
                    }
                    Toggle(isOn: $notifications.needsInputEnabled) {
                        Label("需要确认提醒", systemImage: "hand.raised")
                    }
                    Button {
                        notifications.sendTestNotification()
                    } label: {
                        Label("发送测试通知", systemImage: "bell.badge")
                    }
                    .disabled(!notifications.isAuthorized)

                    if notifications.authorizationStatus == .denied {
                        Button {
                            openSystemSettings()
                        } label: {
                            Label("去系统设置开启通知", systemImage: "gear")
                        }
                    }
                } header: {
                    Text("通知")
                } footer: {
                    Text("App 在前台或刚退到后台时实时提醒；退到后台较久时由系统择机唤醒补发，可能延迟。真正的即时推送需要服务端支持 APNs。")
                }

                Section {
                    ForEach(appState.servers) { server in
                        HStack(spacing: 10) {
                            Circle()
                                .fill(color(for: appState.connection(for: server.id)?.phase))
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(server.name)
                                }
                                Text(server.displayAddress)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(statusText(for: appState.connection(for: server.id)?.phase))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("已配置的服务端")
                } footer: {
                    Text("连接管理在「连接」页进行。")
                }

                Section {
                    HStack {
                        Label("本地数据库", systemImage: "internaldrive")
                        Spacer()
                        Text(cacheSize).foregroundStyle(.secondary)
                    }
                    HStack {
                        Label("图片缓存", systemImage: "photo.on.rectangle")
                        Spacer()
                        Text(imageCacheSize).foregroundStyle(.secondary)
                    }
                    LabeledContent("离线可用", value: AppDatabase.shared.isAvailable ? "是" : "否")
                    Button(role: .destructive) {
                        clearCaches()
                    } label: {
                        Label(cleared ? "已清理" : "清理本地缓存", systemImage: "trash")
                    }
                } header: {
                    Text("存储")
                } footer: {
                    if let error = AppDatabase.shared.openError {
                        Text("本地数据库打不开，离线缓存不可用：\(error)")
                            .foregroundStyle(.orange)
                    } else {
                        Text("会话与消息会缓存在本机，断网时能看到最后一次同步的内容。清理后需要重新同步；账号密码与服务器配置不受影响。")
                    }
                }

                Section {
                    LabeledContent("客户端版本", value: clientVersion)
                    LabeledContent("Bundle ID", value: Bundle.main.bundleIdentifier ?? "-")
                    LabeledContent("最低系统", value: minimumOS)
                    LabeledContent("协议", value: "DSH Typert Remote · /api/remote.mux")
                } header: {
                    Text("关于")
                } footer: {
                    Text("DeepSeek Harness 移动客户端 · 原生 SwiftUI 实现，无第三方依赖。")
                }
            }
            .navigationTitle("设置")
            .task {
                refreshCacheSize()
                await notifications.refreshAuthorizationStatus()
                await notifications.requestAuthorizationIfNeeded()
            }
        }
    }

    // MARK: - 辅助

    private var permissionText: String {
        switch notifications.authorizationStatus {
        case .authorized: return "已允许"
        case .provisional: return "临时允许"
        case .denied: return "已拒绝"
        case .notDetermined: return "未询问"
        case .ephemeral: return "临时"
        @unknown default: return "未知"
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private var clientVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    private var minimumOS: String {
        Bundle.main.infoDictionary?["MinimumOSVersion"] as? String ?? "16.0"
    }

    private func statusText(for phase: ServerConnection.Phase?) -> String {
        switch phase {
        case .ready: return "已连接"
        case .connecting: return "连接中"
        case .authenticating: return "登录中"
        case .failed: return "失败"
        default: return "未连接"
        }
    }

    private func color(for phase: ServerConnection.Phase?) -> Color {
        switch phase {
        case .ready: return .green
        case .failed: return .red
        case .idle, .none: return .gray
        default: return .orange
        }
    }

    private func refreshCacheSize() {
        let url = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DSHClient")
        let bytes = directorySize(url)
        cacheSize = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        let imageBytes = ImageStore.shared.diskSize()
        imageCacheSize = ByteCountFormatter.string(fromByteCount: Int64(imageBytes), countStyle: .file)
    }

    private func clearCaches() {
        let url = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DSHClient")
        // 只清事件缓存与草稿：重建数据库文件，账号配置随后由 AppState 重新落盘
        for name in ["dsh.sqlite3", "dsh.sqlite3-wal", "dsh.sqlite3-shm"] {
            try? FileManager.default.removeItem(at: url.appendingPathComponent(name))
        }
        ImageStore.shared.clearAll()
        cleared = true
        refreshCacheSize()
    }

    private func directorySize(_ url: URL) -> UInt64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: UInt64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                total += UInt64(size)
            }
        }
        return total
    }
}