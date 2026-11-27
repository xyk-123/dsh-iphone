import SwiftUI

/// 跨服务端转发：把一条消息/结果转到另一个服务端的会话里。
///
/// 这就是「桥梁」最实用的一环 —— 客户端同时连着多个 DSH 服务端，
/// 可以把 A 上的产出直接投递给 B 上的 Agent，不需要人去复制粘贴。
struct BridgeForwardSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    /// 要转发的内容
    let content: String
    /// 内容来自哪个服务端/会话（会写进转发的开头，便于对方知道来源）
    let sourceServerName: String
    let sourceSessionTitle: String

    @State private var targetServerId: String?
    @State private var targetSessionId: String?
    @State private var sessions: [SessionSummary] = []
    @State private var isLoadingSessions = false
    @State private var isSending = false
    @State private var errorMessage: String?
    @State private var sentTo: String?

    /// 其它服务端（排除来源）
    private var candidates: [ServerConfig] {
        appState.servers.filter { $0.name != sourceServerName || appState.servers.count > 1 }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(previewText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                } header: {
                    Text("要转发的内容")
                }

                Section {
                    ForEach(appState.servers) { server in
                        Button {
                            selectServer(server)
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
                                if targetServerId == server.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("目标服务端")
                } footer: {
                    Text("没连上的服务端会先自动连接。")
                }

                if let targetServerId {
                    Section {
                        if isLoadingSessions {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("读取会话…").font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            Button {
                                targetSessionId = nil
                            } label: {
                                HStack {
                                    Label("新建会话", systemImage: "square.and.pencil")
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if targetSessionId == nil {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                            .buttonStyle(.plain)

                            ForEach(sessions.prefix(30)) { session in
                                Button {
                                    targetSessionId = session.sessionId
                                } label: {
                                    HStack {
                                        Text(session.projectionTitle ?? String(session.sessionId.prefix(10)))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer()
                                        if targetSessionId == session.sessionId {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } header: {
                        Text("目标会话")
                    } footer: {
                        Text("不选会话会新建一个，把内容作为第一条消息发过去。")
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }

                if let sentTo {
                    Section {
                        Label("已转发到 \(sentTo)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }

                Section {
                    Button {
                        Task { await send() }
                    } label: {
                        HStack {
                            Spacer()
                            if isSending {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("转发", systemImage: "paperplane.fill")
                            }
                            Spacer()
                        }
                    }
                    .disabled(targetServerId == nil || isSending || sentTo != nil)
                }
            }
            .navigationTitle("转发到其他服务端")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private var previewText: String {
        content.count > 200 ? String(content.prefix(200)) + "…" : content
    }

    /// 转发时带上来源，对方 Agent 才知道这段内容是转来的
    private var forwardedText: String {
        """
        以下是来自「\(sourceServerName)」的会话「\(sourceSessionTitle)」的内容，请基于它继续处理：

        \(content)
        """
    }

    private func selectServer(_ server: ServerConfig) {
        targetServerId = server.id
        targetSessionId = nil
        sessions = []
        guard let connection = appState.connection(for: server.id) else { return }

        isLoadingSessions = true
        Task {
            await connection.ensureConnected()
            if let api = connection.api, let list = try? await api.listSessions() {
                sessions = list.filter { !$0.isSubagent && !$0.blank }
            }
            isLoadingSessions = false
        }
    }

    private func send() async {
        guard let targetServerId,
              let connection = appState.connection(for: targetServerId),
              let server = appState.servers.first(where: { $0.id == targetServerId }) else { return }

        isSending = true
        errorMessage = nil
        defer { isSending = false }

        await connection.ensureConnected()
        guard let api = connection.api else {
            errorMessage = "无法连接 \(server.name)"
            return
        }

        do {
            var sessionId = targetSessionId
            if sessionId == nil {
                sessionId = try await api.createSession()
            }
            guard let sessionId else {
                errorMessage = "创建会话失败"
                return
            }
            try await api.prompt(sessionId: sessionId, text: forwardedText, mode: .queue)
            sentTo = server.name
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}