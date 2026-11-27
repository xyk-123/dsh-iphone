import SwiftUI

/// 服务端列表：多个 DSH 服务端的入口。
struct ServerListView: View {
    @EnvironmentObject private var appState: AppState
    @State private var editingServer: ServerConfig?
    @StateObject private var metricsStore = ServerMetricsStore()
    @State private var isAdding = false

    var body: some View {
        NavigationStack {
            Group {
                if appState.servers.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .navigationTitle("服务端")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isAdding = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加服务端")
                }
            }
            .sheet(isPresented: $isAdding) {
                ServerEditView(server: nil) { newServer in
                    appState.addServer(newServer)
                    appState.activate(newServer)
                }
            }
            .task { metricsStore.start(appState: appState) }
            .onDisappear { metricsStore.stop() }
            .sheet(item: $editingServer) { server in
                ServerEditView(server: server) { updated in
                    appState.updateServer(updated)
                }
            }
        }
    }

    // MARK: - 列表

    private var list: some View {
        List {
            Section {
                ForEach(appState.servers) { server in
                    Button {
                        appState.activate(server)
                    } label: {
                        ServerRow(
                            server: server,
                            connection: appState.connection(for: server.id),
                            metrics: metricsStore.metrics[server.id],
                            metricsError: metricsStore.errors[server.id]
                        )
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            appState.deleteServer(server)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        Button {
                            editingServer = server
                        } label: {
                            Label("编辑", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                    .contextMenu {
                        Button {
                            appState.setDefaultServer(server)
                        } label: {
                            Label(server.isDefault ? "已是默认服务端" : "设为默认服务端",
                                  systemImage: server.isDefault ? "star.fill" : "star")
                        }
                        .disabled(server.isDefault)

                        Button {
                            editingServer = server
                        } label: {
                            Label("编辑", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            appState.deleteServer(server)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("点一条进入会话列表。每个服务端独立登录、独立连接。")
                    Label(
                        "启动后会自动连接默认服务端。长按任一服务端可将其设为默认。",
                        systemImage: "star"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                }
            }
        }
    }

    private var emptyState: some View {
        EmptyStateView(
            title: "还没有服务端",
            systemImage: "server.rack",
            message: "添加一个 DeepSeek Harness 服务端地址，用你的账号登录后即可在手机上查看和下发任务。"
        ) {
            Button("添加服务端") { isAdding = true }
                .buttonStyle(.borderedProminent)
        }
    }
}

private struct ServerRow: View {
    let server: ServerConfig
    let connection: ServerConnection?
    var metrics: ServerMetrics?
    var metricsError: String?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(0.15))
                Image(systemName: "server.rack")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if server.isDefault {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(DSHColor.defaultServer)
                    }
                    Text(server.name)
                        .font(.body.weight(server.isDefault ? .semibold : .medium))
                        .foregroundStyle(server.isDefault ? DSHColor.defaultServer : Color.primary)
                        .lineLimit(1)
                    if server.isDefault {
                        Text("默认")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(DSHColor.defaultServer.opacity(0.16), in: Capsule())
                            .foregroundStyle(DSHColor.defaultServer)
                    }
                }
                HStack(spacing: 6) {
                    Text(server.displayAddress)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !server.username.isEmpty {
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(server.username)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let phase = connection?.phase, phase != .idle {
                    statusText(for: phase)
                }

                if let metrics {
                    metricsLine(metrics)
                } else if metricsError != nil {
                    Text("设备指标不可用")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    /// CPU / 内存占用，带迷你进度条
    private func metricsLine(_ metrics: ServerMetrics) -> some View {
        HStack(spacing: 8) {
            miniMetric(
                label: "CPU",
                percent: metrics.cpuPercent,
                tint: metrics.cpuPercent >= 85 ? .red : (metrics.cpuPercent >= 60 ? .orange : .green)
            )
            miniMetric(
                label: "内存",
                percent: metrics.memoryPercent,
                tint: metrics.memoryPercent >= 85 ? .red : (metrics.memoryPercent >= 70 ? .orange : .green)
            )
            if metrics.load1 > 0 {
                Text(String(format: "%.2f", metrics.load1))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                    .accessibilityLabel("系统负载")
            }
        }
        .padding(.top, 1)
    }

    private func miniMetric(label: String, percent: Int, tint: Color) -> some View {
        HStack(spacing: 4) {
            // fixedSize：不加的话窄屏会把「CPU」「内存」压成竖排
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize()
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.15))
                    .frame(width: 30, height: 4)
                Capsule()
                    .fill(tint)
                    .frame(width: max(2, 30 * CGFloat(percent) / 100), height: 4)
            }
            Text("\(percent)%")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
                .frame(minWidth: 24, alignment: .leading)
        }
    }

    @ViewBuilder
    private func statusText(for phase: ServerConnection.Phase) -> some View {
        switch phase {
        case .authenticating:
            Label("登录中…", systemImage: "ellipsis.circle")
                .font(.caption2).foregroundStyle(.secondary)
        case .connecting:
            Label("连接中…", systemImage: "bolt.horizontal")
                .font(.caption2).foregroundStyle(.secondary)
        case .ready:
            Label("已连接", systemImage: "checkmark.circle.fill")
                .font(.caption2).foregroundStyle(.green)
        case .failed(let msg):
            Label(msg, systemImage: "exclamationmark.triangle.fill")
                .font(.caption2).foregroundStyle(.orange).lineLimit(1)
        case .idle:
            EmptyView()
        }
    }
}