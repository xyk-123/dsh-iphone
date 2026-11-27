import SwiftUI
import PhotosUI

private struct BottomOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// 聊天页：消息流 + 实时任务进度 + 输入框。
struct ChatScreen: View {
    let server: ServerConfig
    let sessionId: String

    @EnvironmentObject private var appState: AppState
    @StateObject private var viewModel: ChatViewModel
    @State private var input: String = ""
    @State private var showReasoning = true
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showModelPicker = false
    @State private var showInfo = false
    @State private var isAtBottom = true
    @State private var showBrowser = false
    @State private var forwardItem: ChatItem?
    @State private var showMentionPicker = false
    /// @服务端名 -> 用户指定的目标会话 id
    @State private var mentionSessions: [String: String] = [:]

    private let bottomAnchor = "bottom"

    init(server: ServerConfig, sessionId: String, title: String) {
        self.server = server
        self.sessionId = sessionId
        _viewModel = StateObject(wrappedValue: ChatViewModel(server: server, sessionId: sessionId, title: title))
    }

    private var connection: ServerConnection? {
        appState.connection(for: server.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.progress.summary != nil {
                ProgressBanner(progress: viewModel.progress)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if let issue = viewModel.connectionIssue {
                OfflineBanner(lastSyncedAt: viewModel.lastCachedAt) {
                    viewModel.retryStream()
                }
                .accessibilityLabel("离线：\(issue)")
            }

            StatsLine(metrics: viewModel.metrics)

            if !viewModel.state.queue.isEmpty {
                QueueBanner(queue: viewModel.state.queue)
            }

            Divider()
            messagesScrollView

            if let connection {
                QuestionCardsSection(client: connection.remoteEvents, sessionId: sessionId)
            }

            Divider()
            inputBar
        }
        .navigationTitle(viewModel.title.isEmpty ? "会话" : viewModel.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showModelPicker = true
                    } label: {
                        Label(modelLabel, systemImage: "cpu")
                    }

                    Toggle(isOn: $showReasoning) {
                        Label("显示思考过程", systemImage: "brain")
                    }

                    if viewModel.canInterrupt {
                        Divider()
                        Button(role: .destructive) {
                            Task { await viewModel.cancelTurn() }
                        } label: {
                            Label("中断当前任务", systemImage: "stop.circle")
                        }
                    }

                    Divider()
                    Button {
                        showBrowser = true
                    } label: {
                        Label("浏览工作区文件", systemImage: "folder")
                    }
                    Button {
                        showInfo = true
                    } label: {
                        Label("会话信息", systemImage: "info.circle")
                    }
                    Button {
                        if let cwd = viewModel.metrics.workingDirectory {
                            UIPasteboard.general.string = cwd
                        }
                    } label: {
                        Label("复制工作目录", systemImage: "doc.on.doc")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showModelPicker) {
            if let catalog = viewModel.catalog {
                ModelPickerSheet(
                    catalog: catalog,
                    current: viewModel.currentSelection
                ) { provider, model, effort in
                    await viewModel.selectModel(provider: provider, model: model, effort: effort)
                }
            } else {
                ProgressView("加载模型目录…")
                    .task { await viewModel.loadCatalogIfNeeded() }
            }
        }
        .sheet(isPresented: $showMentionPicker) {
            MentionPickerSheet(currentServerId: server.id) { target in
                mentionSessions[target.serverName] = target.sessionId
                // 直接把 @名字 插进输入框，发送时客户端据此识别中转目标
                if !input.hasSuffix(" ") && !input.isEmpty { input += " " }
                input += "@\(target.serverName) "
            }
            .environmentObject(appState)
        }
        .sheet(item: $forwardItem) { item in
            BridgeForwardSheet(
                content: item.plainText,
                sourceServerName: server.name,
                sourceSessionTitle: viewModel.title
            )
            .environmentObject(appState)
        }
        .sheet(isPresented: $showBrowser) {
            WorkspaceBrowserView(
                server: server,
                sessionId: sessionId,
                startPath: viewModel.metrics.workingDirectory ?? "",
                connection: connection
            )
        }
        .sheet(isPresented: $showInfo) {
            ChatInfoSheet(viewModel: viewModel, sessionId: sessionId)
        }
        .alert("提示", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("好") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .onAppear {
            NotificationService.shared.clearNotifications(serverId: server.id, sessionId: sessionId)
        }
        .onChange(of: connection?.phase) { phase in
            // 重连成功后重新订阅事件流
            if phase == .ready {
                Task { await rebindAndRestart() }
            }
        }
        .task {
            await rebindAndStart()
        }
        .onDisappear { viewModel.stop() }
        .onChange(of: photoItems) { items in
            guard !items.isEmpty else { return }
            Task { await loadPhotos(items) }
        }
    }

    /// 绑定当前连接并启动
    private func rebindAndStart() async {
        viewModel.bind(connection: connection)
        configureBridge()
        guard let api = connection?.api else { return }
        viewModel.start(api: api)
        input = viewModel.loadDraft()
        await viewModel.loadCatalogIfNeeded()
    }

    /// 把跨服务端中转需要的解析器交给 ViewModel
    private func configureBridge() {
        viewModel.serversProvider = { [appState] in appState.servers }
        viewModel.crossServerResolver = { [appState] serverId in
            guard let target = appState.servers.first(where: { $0.id == serverId }),
                  let conn = appState.connection(for: target.id) else { return nil }
            await conn.ensureConnected()
            return conn.api
        }
        viewModel.mentionSessionProvider = { name in mentionSessions[name] }
    }

    /// 重连后：换掉 api 并重开事件流
    private func rebindAndRestart() async {
        viewModel.bind(connection: connection)
        guard connection?.api != nil else { return }
        viewModel.retryStream()
    }

    private var modelLabel: String {
        if let selection = viewModel.currentSelection {
            return selection.model
        }
        return "选择模型"
    }

    // MARK: - 消息区

    private var messagesScrollView: some View {
        GeometryReader { outer in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        historyHeader

                        ForEach(Array(viewModel.items.enumerated()), id: \.element.id) { index, item in
                            if shouldShowTime(at: index) {
                                ChatTimeDivider(date: item.time)
                            }
                            ChatRowView(
                                item: item,
                                showReasoning: showReasoning,
                                attachments: viewModel.attachments
                            )
                            .id(item.id)
                            .contextMenu {
                                if !item.plainText.isEmpty, item.role != .system {
                                    Button {
                                        forwardItem = item
                                    } label: {
                                        Label("转发到其他服务端", systemImage: "paperplane")
                                    }
                                }
                                Button {
                                    UIPasteboard.general.string = item.plainText
                                } label: {
                                    Label("复制文字", systemImage: "doc.on.doc")
                                }
                            }
                        }

                        if !viewModel.liveMessage.isEmpty {
                            StreamingRow(live: viewModel.liveMessage, showReasoning: showReasoning)
                                .id("live")
                        }

                        Color.clear
                            .frame(height: 1)
                            .id(bottomAnchor)
                            .background(
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: BottomOffsetKey.self,
                                        value: geo.frame(in: .named("chatScroll")).maxY
                                    )
                                }
                            )
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
                .coordinateSpace(name: "chatScroll")
                .scrollDismissesKeyboard(.interactively)
                .onPreferenceChange(BottomOffsetKey.self) { bottomY in
                    let nearBottom = bottomY < outer.size.height + 60
                    if nearBottom != isAtBottom { isAtBottom = nearBottom }
                }
                .onChange(of: viewModel.items.count) { _ in scrollToBottom(proxy) }
                .onChange(of: viewModel.liveMessage.plainText) { _ in scrollToBottom(proxy) }
                .onChange(of: viewModel.isWaitingFirstFrame) { waiting in
                    if !waiting {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            proxy.scrollTo(bottomAnchor, anchor: .bottom)
                        }
                    }
                }
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        proxy.scrollTo(bottomAnchor, anchor: .bottom)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !isAtBottom {
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(bottomAnchor, anchor: .bottom)
                            }
                            isAtBottom = true
                        } label: {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 34))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .shadow(radius: 3)
                        }
                        .padding(.trailing, 14)
                        .padding(.bottom, 12)
                        .transition(.opacity)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var historyHeader: some View {
        if viewModel.isLoadingOlder {
            HStack {
                Spacer()
                ProgressView().controlSize(.small)
                Text("正在加载更早消息…").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.vertical, 8)
        } else if viewModel.hasMoreHistory {
            Button {
                Task { await viewModel.loadOlder() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.circle")
                    Text("加载更早消息")
                }
                .font(.footnote)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        } else if !viewModel.items.isEmpty {
            Text("已经是最早的消息")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }

        if viewModel.isWaitingFirstFrame && viewModel.items.isEmpty {
            HStack {
                Spacer()
                ProgressView().controlSize(.small)
                Text("同步最新进度…").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.vertical, 12)
        }
    }

    /// 与上一条间隔超过 5 分钟时插一个时间分隔（QQ 风格）
    private func shouldShowTime(at index: Int) -> Bool {
        let items = viewModel.items
        guard items.indices.contains(index) else { return false }
        guard index > 0 else { return true }
        let gap = items[index].time.timeIntervalSince(items[index - 1].time)
        return gap > 300
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        guard isAtBottom else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            proxy.scrollTo(bottomAnchor, anchor: .bottom)
        }
    }

    // MARK: - 输入栏

    private var inputBar: some View {
        VStack(spacing: 6) {
            if !viewModel.pendingImages.isEmpty {
                pendingImageStrip
            }

            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    showMentionPicker = true
                } label: {
                    Image(systemName: "at")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                .disabled(appState.servers.count < 2)

                PhotosPicker(
                    selection: $photoItems,
                    maxSelectionCount: max(1, 4 - viewModel.pendingImages.count),
                    matching: .images
                ) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 22))
                        .foregroundStyle(viewModel.pendingImages.count >= 4 ? Color.secondary.opacity(0.4) : Color.accentColor)
                }
                .disabled(viewModel.pendingImages.count >= 4)

                TextField("给 agent 发条消息…", text: $input, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .onChange(of: input) { newValue in viewModel.saveDraft(newValue) }

                Button {
                    let text = input
                    input = ""
                    Task {
                        let ok = await viewModel.send(text: text)
                        if !ok { input = text }
                    }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.4))
                }
                .disabled(!canSend)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var pendingImageStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(viewModel.pendingImages) { image in
                    ZStack(alignment: .topTrailing) {
                        if let thumb = image.thumbnail {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 62, height: 62)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        Button {
                            viewModel.removeImage(id: image.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 18))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.black.opacity(0.6))
                        }
                        .offset(x: 5, y: -5)
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 6)
                }
            }
            .padding(.horizontal, 4)
        }
        .frame(height: 72)
    }

    private var canSend: Bool {
        let hasText = !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasImage = !viewModel.pendingImages.isEmpty
        return (hasText || hasImage) && !viewModel.isSending
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        defer { photoItems = [] }
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data),
                  let compressed = ImageCompressor.compress(image) else { continue }
            viewModel.addImage(compressed)
        }
    }
}

// MARK: - 队列提示

private struct QueueBanner: View {
    let queue: [QueuedItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("队列中 \(queue.count) 条，等当前任务结束会自动发送")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            ForEach(queue.prefix(2)) { item in
                Text(item.text)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.08))
    }
}

// MARK: - 会话信息

private struct ChatInfoSheet: View {
    @ObservedObject var viewModel: ChatViewModel
    let sessionId: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("会话") {
                    LabeledContent("会话 ID", value: sessionId)
                    LabeledContent("标题", value: viewModel.title)
                    if let cwd = viewModel.metrics.workingDirectory {
                        LabeledContent("工作目录", value: cwd)
                    }
                    if let preset = viewModel.metrics.agentPreset {
                        LabeledContent("Agent 预设", value: PresetCatalog.displayName(for: preset))
                    }
                }

                Section("运行状态") {
                    LabeledContent("正在运行", value: viewModel.state.running ? "是" : "否")
                    LabeledContent("活跃", value: viewModel.state.active ? "是" : "否")
                    LabeledContent("排队消息", value: "\(viewModel.state.queue.count)")
                    if !viewModel.state.pendingInput.isEmpty {
                        LabeledContent("等待输入", value: viewModel.state.pendingInput.joined(separator: ", "))
                    }
                }

                if let stats = viewModel.metrics.stats {
                    Section("统计") {
                        LabeledContent("轮次", value: "\(stats.turns)")
                        LabeledContent("步骤", value: "\(stats.steps)")
                        LabeledContent("LLM 耗时", value: StatsLine.duration(stats.llmMs))
                        LabeledContent("工具耗时", value: StatsLine.duration(stats.toolMs))
                        if let ttft = stats.averageTTFT {
                            LabeledContent("首 token 平均", value: StatsLine.duration(ttft))
                        }
                        if let speed = stats.tokensPerSecond {
                            LabeledContent("解码速度", value: String(format: "%.1f tok/s", speed))
                        }
                    }
                }

                if let usage = viewModel.metrics.usage {
                    Section("Token") {
                        LabeledContent("未缓存输入", value: StatsLine.tokens(usage.uncachedInput))
                        LabeledContent("缓存读取", value: StatsLine.tokens(usage.cacheRead))
                        LabeledContent("输出", value: StatsLine.tokens(usage.output))
                        if let rate = usage.cacheHitRate {
                            LabeledContent("缓存命中", value: "\(rate)%")
                        }
                    }
                }

                if let pressure = viewModel.metrics.pressure, let ratio = pressure.ratio {
                    Section("上下文") {
                        LabeledContent("已用", value: StatsLine.tokens(pressure.pressureTokens))
                        LabeledContent("窗口", value: StatsLine.tokens(pressure.contextWindow))
                        ProgressView(value: min(ratio, 1))
                    }
                }

                if let selection = viewModel.currentSelection {
                    Section("模型") {
                        LabeledContent("服务商", value: selection.provider)
                        LabeledContent("模型", value: selection.model)
                    }
                }
            }
            .navigationTitle("会话信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 顶部进度条

private struct ProgressBanner: View {
    let progress: SessionProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if progress.needsAttention {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(progress.summary ?? "")
                    .font(.caption.weight(.medium))
                Spacer()
                if let model = progress.modelLabel {
                    Text(model)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            if !progress.todos.isEmpty {
                todoProgress
            }

            if let job = progress.activeJobs.first {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape.2.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(job.kind).font(.caption2).foregroundStyle(.secondary)
                    Text(job.label)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08))
    }

    private var todoProgress: some View {
        let done = progress.todos.filter(\.isDone).count
        let total = progress.todos.count
        let active = progress.todos.first(where: \.isActive)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(active?.content ?? "待办进度")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text("\(done)/\(total)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: Double(done), total: Double(max(total, 1)))
                .controlSize(.mini)
        }
    }
}

