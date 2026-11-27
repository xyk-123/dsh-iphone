import SwiftUI

/// 会话里 @ 出来的目标：把这条消息投到另一个服务端的某个会话。
struct MentionTarget: Identifiable, Equatable {
    let serverId: String
    let serverName: String
    /// nil 表示需要在该服务端新建一个会话
    let sessionId: String?
    let sessionTitle: String

    var id: String { "\(serverId)|\(sessionId ?? "new")" }

    var display: String {
        if sessionId == nil {
            return "@\(serverName) · 新会话"
        }
        return "@\(serverName) · \(sessionTitle)"
    }
}

/// @ 选择器：先选服务端，再选会话（或新建）。
struct MentionPickerSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    /// 当前会话所在服务端，不显示在可选列表里
    let currentServerId: String
    let onPick: (MentionTarget) -> Void

    @State private var targetServer: ServerConfig?
    @State private var sessions: [SessionSummary] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var candidates: [ServerConfig] {
        appState.servers.filter { $0.id != currentServerId }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let targetServer {
                    sessionList(for: targetServer)
                } else {
                    serverList
                }
            }
            .navigationTitle(targetServer == nil ? "选择服务端" : "选择会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if targetServer != nil {
                        Button {
                            targetServer = nil
                            sessions = []
                        } label: {
                            Label("返回", systemImage: "chevron.left")
                        }
                    } else {
                        Button("取消") { dismiss() }
                    }
                }
            }
        }
    }

    // MARK: - 服务端

    private var serverList: some View {
        List {
            if candidates.isEmpty {
                Section {
                    Label("没有其它服务端", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                } footer: {
                    Text("先到「连接」页添加第二个服务端，才能跨服务端发消息。")
                }
            } else {
                Section {
                    ForEach(candidates) { server in
                        Button {
                            select(server)
                        } label: {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(appState.connection(for: server.id)?.phase.isReady == true
                                          ? Color.green : Color.secondary)
                                    .frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.name).foregroundStyle(.primary)
                                    Text(server.displayAddress)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    Text("绿点表示已连接；没连上的会先自动连接。")
                }
            }
        }
    }

    // MARK: - 会话

    private func sessionList(for server: ServerConfig) -> some View {
        List {
            Section {
                Button {
                    pick(MentionTarget(
                        serverId: server.id,
                        serverName: server.name,
                        sessionId: nil,
                        sessionTitle: "新会话"
                    ))
                } label: {
                    Label("新建会话", systemImage: "square.and.pencil")
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
            }

            Section {
                if isLoading {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("读取会话…").font(.caption).foregroundStyle(.secondary)
                    }
                } else if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    ForEach(sessions.prefix(40)) { session in
                        Button {
                            pick(MentionTarget(
                                serverId: server.id,
                                serverName: server.name,
                                sessionId: session.sessionId,
                                sessionTitle: session.projectionTitle
                                    ?? String(session.sessionId.prefix(10))
                            ))
                        } label: {
                            HStack {
                                Text(session.projectionTitle ?? String(session.sessionId.prefix(10)))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                if session.running {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.caption2)
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            } header: {
                Text("已有会话")
            }
        }
    }

    private func select(_ server: ServerConfig) {
        targetServer = server
        isLoading = true
        errorMessage = nil

        guard let connection = appState.connection(for: server.id) else {
            isLoading = false
            return
        }
        Task {
            await connection.ensureConnected()
            if let api = connection.api {
                sessions = (try? await api.listSessions())?.filter { !$0.isSubagent && !$0.blank } ?? []
            } else {
                errorMessage = "无法连接 \(server.name)"
            }
            isLoading = false
        }
    }

    private func pick(_ target: MentionTarget) {
        onPick(target)
        dismiss()
    }
}