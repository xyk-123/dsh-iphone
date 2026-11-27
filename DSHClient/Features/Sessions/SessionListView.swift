import SwiftUI

/// 会话列表页：连上服务端后的主界面。
struct SessionListView: View {
    let server: ServerConfig
    /// 切到「连接」页（选择/管理服务端）
    var onChangeServer: (() -> Void)? = nil

    @EnvironmentObject private var appState: AppState
    @StateObject private var viewModel: SessionListViewModel
    @State private var openedSession: SessionTarget?
    @State private var isCreating = false
    @State private var renaming: SessionRowModel?
    @State private var renameText = ""
    @State private var actionError: String?
    /// 从某个工作区的 ⊕ 进来时要新建会话的目标工作区
    @State private var quickCreateTarget: WorkspaceSection?
    /// 每点一次 +1，触发背景里的小蓝鲸女仆跃出
    @State private var whaleToken = 0

    init(server: ServerConfig, onChangeServer: (() -> Void)? = nil) {
        self.server = server
        self.onChangeServer = onChangeServer
        _viewModel = StateObject(wrappedValue: SessionListViewModel(server: server))
    }

    private var connection: ServerConnection? {
        appState.connection(for: server.id)
    }

    /// 是否展示离线提示：只有一个判断源 —— 连接状态。
    /// 已经连上就永不显示，避免"先闪一下离线再消失"。
    private var showOfflineBanner: Bool {
        guard !viewModel.allSessions.isEmpty else { return false }
        guard let phase = connection?.phase else { return false }
        return !phase.isReady
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PixelWhaleBackground(playToken: whaleToken)
                    .ignoresSafeArea()

                content
            }
                .navigationTitle(server.name)
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $viewModel.query, prompt: "搜索标题、目录、预设")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            Section("切换服务端") {
                                ForEach(appState.servers) { item in
                                    Button {
                                        appState.activate(item)
                                    } label: {
                                        if item.id == server.id {
                                            Label(item.name, systemImage: "checkmark")
                                        } else {
                                            Text(item.name)
                                        }
                                    }
                                }
                            }
                            Divider()
                            Button {
                                onChangeServer?()
                            } label: {
                                Label("管理服务端", systemImage: "slider.horizontal.3")
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(server.name)
                                    .font(.headline)
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.caption2)
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            whaleToken += 1
                        } label: {
                            Image("WhaleMaid")
                                .resizable()
                                .scaledToFill()
                                .frame(width: 26, height: 26)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 0.5))
                        }
                        .accessibilityLabel("让小蓝鲸跃一次")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                isCreating = true
                            } label: {
                                Label("新建会话", systemImage: "square.and.pencil")
                            }

                            // 兜底入口：万一分组头的 ⊕ 在某些系统版本上点不动，
                            // 这里可以按目录快速新建
                            if !viewModel.workspaces.isEmpty {
                                Menu {
                                    ForEach(viewModel.workspaces) { workspace in
                                        Button {
                                            quickCreateTarget = viewModel.visibleSections.first {
                                                $0.id == workspace.workspaceId
                                            } ?? WorkspaceSection(
                                                id: workspace.workspaceId,
                                                title: workspace.title,
                                                path: workspace.path,
                                                isUngrouped: false,
                                                sessions: []
                                            )
                                        } label: {
                                            Label(workspace.title, systemImage: "folder")
                                        }
                                    }
                                } label: {
                                    Label("在指定目录新建", systemImage: "folder.badge.plus")
                                }
                            }
                            Toggle(isOn: $viewModel.showArchived) {
                                Label(
                                    viewModel.showArchived ? "显示进行中" : "显示已归档 (\(viewModel.archivedCount))",
                                    systemImage: "archivebox"
                                )
                            }
                            Divider()
                            Button {
                                Task { await viewModel.reload() }
                            } label: {
                                Label("刷新", systemImage: "arrow.clockwise")
                            }
                            NavigationLink {
                                ServerInfoView(server: server, connection: connection, viewModel: viewModel)
                            } label: {
                                Label("服务器信息", systemImage: "info.circle")
                            }
                            if let url = server.baseURL {
                                Link(destination: url) {
                                    Label("在浏览器打开", systemImage: "safari")
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
                .navigationDestination(isPresented: Binding(
                    get: { openedSession != nil },
                    set: { if !$0 { openedSession = nil } }
                )) {
                    if let target = openedSession {
                        ChatScreen(server: server, sessionId: target.id, title: target.title)
                    }
                }
                .sheet(item: $quickCreateTarget) { target in
                    NewSessionSheet(
                        workspaces: viewModel.workspaces,
                        presets: viewModel.presets,
                        defaultWorkspaceId: target.id,
                        lockedWorkspaceId: target.id,
                        lockedWorkspaceTitle: target.title
                    ) { workspaceId, preset in
                        let id = try await viewModel.createSession(workspaceId: workspaceId, preset: preset)
                        await viewModel.reload()
                        openedSession = SessionTarget(id: id, title: "新会话")
                        return id
                    }
                }
                .sheet(isPresented: $isCreating) {
                    NewSessionSheet(
                        workspaces: viewModel.workspaces,
                        presets: viewModel.presets,
                        defaultWorkspaceId: viewModel.defaultWorkspaceId
                    ) { workspaceId, preset in
                        let id = try await viewModel.createSession(workspaceId: workspaceId, preset: preset)
                        await viewModel.reload()
                        openedSession = SessionTarget(id: id, title: "新会话")
                        return id
                    }
                }
                .alert("重命名会话", isPresented: Binding(
                    get: { renaming != nil },
                    set: { if !$0 { renaming = nil } }
                )) {
                    TextField("标题", text: $renameText)
                    Button("取消", role: .cancel) { renaming = nil }
                    Button("保存") {
                        if let target = renaming {
                            Task { await viewModel.rename(target.id, title: renameText) }
                        }
                        renaming = nil
                    }
                }
                .alert("提示", isPresented: Binding(
                    get: { actionError != nil || viewModel.errorMessage != nil },
                    set: { if !$0 { actionError = nil; viewModel.clearError() } }
                )) {
                    Button("好") { actionError = nil; viewModel.clearError() }
                } message: {
                    Text(actionError ?? viewModel.errorMessage ?? "")
                }
        }
        .onChange(of: appState.pendingSessionId) { sessionId in
            guard let sessionId else { return }
            let title = viewModel.allSessions.first(where: { $0.id == sessionId })?.displayTitle ?? "会话"
            openedSession = SessionTarget(id: sessionId, title: title)
            appState.pendingSessionId = nil
        }
        .onChange(of: connection?.phase) { phase in
            // 重连成功后自动刷一次，把离线内容换回实时数据
            if phase == .ready {
                Task { await refreshAll() }
            }
        }
        .task {
            await bootstrap()
            // 进页面先自己跃一次，让人知道有这个彩蛋
            try? await Task.sleep(nanoseconds: 600_000_000)
            whaleToken += 1
        }
        .onDisappear { viewModel.stopLiveUpdates() }
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        // 有缓存内容时优先展示列表：离线也能翻历史
        if !viewModel.allSessions.isEmpty {
            VStack(spacing: 0) {
                if showOfflineBanner {
                    OfflineBanner(lastSyncedAt: viewModel.lastSyncedAt) {
                        Task { await refreshAll() }
                    }
                }
                if viewModel.visibleSessions.isEmpty {
                    emptyState
                } else {
                    sessionList
                }
            }
        } else if let connection, !connection.phase.isReady {
            ConnectionStatusView(connection: connection) { connection.retry() }
        } else if viewModel.isLoading {
            ProgressView("加载会话…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            emptyState
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        let searching = !viewModel.query.isEmpty
        if searching {
            EmptyStateView(
                title: "没有匹配的会话",
                systemImage: "magnifyingglass",
                message: "换个关键词试试，或清空搜索框。"
            )
        } else if viewModel.showArchived {
            EmptyStateView(
                title: "没有已归档的会话",
                systemImage: "archivebox",
                message: "归档的会话会出现在这里，可以随时恢复。"
            )
        } else {
            EmptyStateView(
                title: "还没有会话",
                systemImage: "bubble.left.and.bubble.right",
                message: "在服务端新建一个会话后就会出现在这里。"
            ) {
                Button("新建会话") { isCreating = true }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var sessionList: some View {
        List {
            ForEach(viewModel.visibleSections) { section in
                Section {
                    ForEach(section.sessions) { session in
                        sessionRow(session)
                    }
                } header: {
                    WorkspaceHeaderView(
                        section: section,
                        showArchived: viewModel.showArchived,
                        onCreate: section.isUngrouped ? nil : { quickCreateTarget = section }
                    )
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .refreshable { await refreshAll() }
    }

    @ViewBuilder
    private func sessionRow(_ session: SessionRowModel) -> some View {
        Button {
            openedSession = SessionTarget(id: session.id, title: session.displayTitle)
        } label: {
            SessionRowView(session: session)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if session.isArchived {
                Button {
                    Task { await viewModel.unarchive(session.id) }
                } label: {
                    Label("恢复", systemImage: "tray.and.arrow.up")
                }
                .tint(.blue)
            } else {
                Button(role: .destructive) {
                    Task { await viewModel.archive(session.id) }
                } label: {
                    Label("归档", systemImage: "archivebox")
                }
                Button {
                    Task { await viewModel.togglePin(session.id) }
                } label: {
                    Label(session.isPinned ? "取消置顶" : "置顶",
                          systemImage: session.isPinned ? "pin.slash" : "pin")
                }
                .tint(.orange)
            }
        }
        .contextMenu {
            Button {
                renameText = session.displayTitle
                renaming = session
            } label: {
                Label("重命名", systemImage: "pencil")
            }
            Button {
                Task { await viewModel.togglePin(session.id) }
            } label: {
                Label(session.isPinned ? "取消置顶" : "置顶",
                      systemImage: session.isPinned ? "pin.slash" : "pin")
            }
            if session.isArchived {
                Button {
                    Task { await viewModel.unarchive(session.id) }
                } label: {
                    Label("恢复会话", systemImage: "tray.and.arrow.up")
                }
            } else {
                Button(role: .destructive) {
                    Task { await viewModel.archive(session.id) }
                } label: {
                    Label("归档会话", systemImage: "archivebox")
                }
            }
            if let cwd = session.cwd {
                Divider()
                Button {
                    UIPasteboard.general.string = cwd
                } label: {
                    Label("复制目录路径", systemImage: "doc.on.doc")
                }
            }
        }
    }

    // MARK: - 生命周期

    /// 重连 + 刷新。下拉刷新、离线横幅、切回标签页都走这一条路径。
    ///
    /// 关键：每次都重新从 connection 取 api —— 之前只在首次 bootstrap 挂一次，
    /// 断线重连后 api 仍是旧值（甚至为 nil），导致刷新永远是空操作。
    private func refreshAll() async {
        guard let connection else { return }

        await connection.ensureConnected()

        // 仍然连不上：保留缓存内容，界面靠连接状态显示离线提示
        guard let api = connection.api else { return }
        viewModel.attach(api: api)
        viewModel.startLiveUpdates()
        await viewModel.reload()
    }

    private func bootstrap() async {
        guard let connection else { return }
        viewModel.prepareIfNeeded()          // 仅首次读缓存
        await connection.ensureConnected()
        guard let api = connection.api else { return }
        viewModel.attach(api: api)
        viewModel.startLiveUpdates()
        await viewModel.reload()
    }
}

struct SessionTarget: Identifiable, Hashable {
    let id: String
    let title: String
}

// MARK: - 行视图

private struct SessionRowView: View {
    let session: SessionRowModel

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            leadingIcon

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if session.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.orange)
                    }
                    Text(session.displayTitle)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if session.isSubagent {
                        tag("子任务")
                    }
                    if let preset = session.preset {
                        tag(PresetCatalog.displayName(for: preset))
                    }
                }

                HStack(spacing: 8) {
                    if session.pendingInput {
                        Label("等待输入", systemImage: "hand.raised.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    } else if session.running {
                        Text("执行中").font(.caption2).foregroundStyle(.green)
                    }

                    if let done = session.todoDone, let total = session.todoTotal, total > 0 {
                        Text("待办 \(done)/\(total)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else if let steps = session.steps, steps > 0 {
                        Text("\(session.turns ?? 0) 轮 · \(steps) 步")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    if session.running {
                        Text(session.updatedAt, format: .relative(presentation: .named))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    } else {
                        Text(session.updatedAt, format: .relative(presentation: .named))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }

    /// 运行中 → 绿色循环图标；等输入 → 橙色举手；空闲 → 普通气泡
    @ViewBuilder
    private var leadingIcon: some View {
        if session.pendingInput {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 13))
                .foregroundStyle(.orange)
                .frame(width: 20)
        } else if session.running {
            RunningGlyph(size: 14)
                .frame(width: 20)
        } else {
            Image(systemName: "bubble.left")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .frame(width: 20)
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.secondary.opacity(0.13), in: Capsule())
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

// MARK: - 离线横幅

struct OfflineBanner: View {
    let lastSyncedAt: Date?
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 1) {
                Text("离线模式")
                    .font(.caption.weight(.semibold))
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            Button("重连", action: onRetry)
                .font(.caption2.weight(.medium))
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10))
    }

    private var subtitle: String {
        guard let lastSyncedAt else { return "显示本地缓存内容" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return "显示 \(formatter.string(from: lastSyncedAt)) 同步的内容"
    }
}

// MARK: - 绿色循环执行图标

/// 绿色循环箭头，持续旋转，表示该会话/目录正在执行任务
struct RunningGlyph: View {
    var size: CGFloat = 14
    @State private var spinning = false

    var body: some View {
        Image(systemName: "arrow.triangle.2.circlepath")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.green)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(
                .linear(duration: 1.6).repeatForever(autoreverses: false),
                value: spinning
            )
            .onAppear { spinning = true }
    }
}

// MARK: - 工作区分组头

private struct WorkspaceHeaderView: View {
    let section: WorkspaceSection
    let showArchived: Bool
    /// 点 ⊕ 在这个目录下新建会话；nil 表示不显示（比如「未归入工作区」）
    let onCreate: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: section.isUngrouped ? "tray" : "folder.fill")
                .font(.system(size: 11))
                .foregroundStyle(section.isUngrouped ? Color.secondary : Color.accentColor.opacity(0.8))

            Text(section.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            // 目录上挂绿色循环图标：组内只要有会话在跑就显示
            if section.isRunning {
                RunningGlyph(size: 11)
            }
            if section.needsAttention {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.orange)
            }

            Spacer(minLength: 4)

            Text("\(section.sessions.count)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)

            // ⊕：在当前目录下新建会话
            if let onCreate, !showArchived {
                Button(action: onCreate) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 28, height: 24)      // 放大点击区
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("在\(section.title)下新建会话")
            } else if onCreate != nil {
                // 归档视图里不提供新建，但保持右边距一致
                Color.clear.frame(width: 28, height: 24)
            }
        }
        .padding(.vertical, 2)
        .textCase(nil)
    }
}

// MARK: - 连接状态占位

struct ConnectionStatusView: View {
    let connection: ServerConnection
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            switch connection.phase {
            case .idle, .authenticating:
                ProgressView()
                Text("正在登录…").foregroundStyle(.secondary)
            case .connecting:
                ProgressView()
                Text("正在建立实时连接…").foregroundStyle(.secondary)
            case .failed(let message):
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 40))
                    .foregroundStyle(.orange)
                Text("连接失败").font(.headline)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Button("重试", action: onRetry)
                    .buttonStyle(.borderedProminent)
            case .ready:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}