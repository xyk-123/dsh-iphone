import SwiftUI

/// 浏览会话工作区里的文件，图片可直接预览并复制 HTTPS 链接。
///
/// 每张服务器图片都对应一个独立链接：
/// `https://<域名>[:端口]/api/file?path=<绝对路径>`
/// —— 域名端口 + 目录层级 + 文件名，唯一确定一张图。
struct WorkspaceBrowserView: View {
    let server: ServerConfig
    let sessionId: String
    let startPath: String
    let connection: ServerConnection?

    @Environment(\.dismiss) private var dismiss
    @StateObject private var fileLoader: ServerFileLoader

    init(server: ServerConfig, sessionId: String, startPath: String, connection: ServerConnection?) {
        self.server = server
        self.sessionId = sessionId
        self.startPath = startPath
        self.connection = connection
        _fileLoader = StateObject(wrappedValue: ServerFileLoader(serverId: server.rawAddress))
    }

    var body: some View {
        NavigationStack {
            WorkspaceDirectoryView(
                server: server,
                sessionId: sessionId,
                path: startPath,
                fileLoader: fileLoader,
                api: connection?.api
            )
            .navigationTitle("工作区文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onAppear {
            if let api = connection?.api { fileLoader.attach(api: api) }
        }
    }
}

/// 单层目录
private struct WorkspaceDirectoryView: View {
    let server: ServerConfig
    let sessionId: String
    let path: String
    @ObservedObject var fileLoader: ServerFileLoader
    let api: DSHAPI?

    @State private var entries: [DSHAPI.WorkspaceEntry] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isLoading {
                ProgressView("读取目录…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                EmptyStateView(
                    title: "打不开这个目录",
                    systemImage: "folder.badge.questionmark",
                    message: errorMessage
                )
            } else if entries.isEmpty {
                EmptyStateView(
                    title: "空目录",
                    systemImage: "folder",
                    message: "这个目录里没有文件。"
                )
            } else {
                List {
                    Section {
                        ForEach(entries) { entry in
                            row(for: entry)
                        }
                    } footer: {
                        Text(path)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .task { await load() }
        .refreshable { await load() }
    }

    @ViewBuilder
    private func row(for entry: DSHAPI.WorkspaceEntry) -> some View {
        let childPath = path.hasSuffix("/") ? path + entry.name : path + "/" + entry.name

        if entry.isDirectory {
            NavigationLink {
                WorkspaceDirectoryView(
                    server: server,
                    sessionId: sessionId,
                    path: childPath,
                    fileLoader: fileLoader,
                    api: api
                )
            } label: {
                Label {
                    Text(entry.name)
                } icon: {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(Color.accentColor.opacity(0.8))
                }
            }
        } else if entry.isImage {
            NavigationLink {
                WorkspaceImageDetailView(
                    server: server,
                    path: childPath,
                    fileLoader: fileLoader,
                    api: api
                )
            } label: {
                HStack(spacing: 10) {
                    thumbnail(path: childPath)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name).lineLimit(1)
                        Text(Self.sizeText(entry.size))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } else {
            HStack(spacing: 10) {
                Image(systemName: "doc")
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name).lineLimit(1)
                    Text(Self.sizeText(entry.size))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func thumbnail(path: String) -> some View {
        if let data = fileLoader.cached(path), let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.10))
                Image(systemName: "photo")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 34, height: 34)
            .task { await fileLoader.load(path) }
        }
    }

    private func load() async {
        guard let api else {
            errorMessage = "未连接"
            isLoading = false
            return
        }
        isLoading = entries.isEmpty
        defer { isLoading = false }
        do {
            entries = try await api.listWorkspace(scope: sessionId, path: path)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    static func sizeText(_ bytes: Int?) -> String {
        guard let bytes else { return "" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// 单张服务器图片：大图 + 链接 + 复制
private struct WorkspaceImageDetailView: View {
    let server: ServerConfig
    let path: String
    @ObservedObject var fileLoader: ServerFileLoader
    let api: DSHAPI?

    @State private var showFullscreen = false

    private var link: String? {
        api?.serverFileLink(path: path)?.absoluteString
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let data = fileLoader.cached(path), let image = UIImage(data: data) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .onTapGesture { showFullscreen = true }
                        .fullScreenCover(isPresented: $showFullscreen) {
                            FullscreenImageView(
                                title: (path as NSString).lastPathComponent,
                                linkText: link,
                                image: image
                            )
                        }
                } else if let failure = fileLoader.failure(for: path) {
                    VStack(spacing: 8) {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(failure)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("重试") { Task { await fileLoader.load(path) } }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding()
                } else {
                    ProgressView().padding(60)
                        .task { await fileLoader.load(path) }
                }

                VStack(alignment: .leading, spacing: 8) {
                    InfoRow(title: "文件名", value: (path as NSString).lastPathComponent)
                    InfoRow(title: "路径", value: path)
                    if let link {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("HTTPS 链接")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Text(link)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                            Button {
                                UIPasteboard.general.string = link
                            } label: {
                                Label("复制链接", systemImage: "link")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(.horizontal, 4)
            }
            .padding(16)
        }
        .navigationTitle((path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct InfoRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .top) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            Text(value)
                .font(.caption2.monospaced())
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}