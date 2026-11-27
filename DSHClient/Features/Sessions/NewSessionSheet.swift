import SwiftUI

/// 新建会话：选工作区 + Agent 预设。
struct NewSessionSheet: View {
    @Environment(\.dismiss) private var dismiss

    let workspaces: [WorkspaceView]
    let presets: [PresetEntry]
    let defaultWorkspaceId: String?
    /// 从某个工作区的 ⊕ 进来时：工作区已确定，直接只选模式
    let lockedWorkspaceId: String?
    let lockedWorkspaceTitle: String?
    let onCreate: (String?, String?) async throws -> String

    init(
        workspaces: [WorkspaceView],
        presets: [PresetEntry],
        defaultWorkspaceId: String?,
        lockedWorkspaceId: String? = nil,
        lockedWorkspaceTitle: String? = nil,
        onCreate: @escaping (String?, String?) async throws -> String
    ) {
        self.workspaces = workspaces
        self.presets = presets
        self.defaultWorkspaceId = defaultWorkspaceId
        self.lockedWorkspaceId = lockedWorkspaceId
        self.lockedWorkspaceTitle = lockedWorkspaceTitle
        self.onCreate = onCreate
    }

    @State private var workspaceId: String?
    @State private var presetId: String?
    @State private var isCreating = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if let lockedWorkspaceId {
                    Section {
                        Label(
                            lockedWorkspaceTitle ?? lockedWorkspaceId,
                            systemImage: "folder.fill"
                        )
                        .foregroundStyle(.primary)
                    } header: {
                        Text("在下列目录新建会话")
                    } footer: {
                        Text(lockedWorkspaceId)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                } else {
                Section {
                    if workspaces.isEmpty {
                        Text("服务器上还没有工作区")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(workspaces) { workspace in
                            Button {
                                workspaceId = workspace.workspaceId
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "folder")
                                        .foregroundStyle(.secondary)
                                        .frame(width: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(workspace.title)
                                            .foregroundStyle(.primary)
                                        Text(workspace.path)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if workspaceId == workspace.workspaceId {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text("工作区")
                } footer: {
                    Text("Agent 会在这个目录下工作。")
                }
                }

                Section {
                    ForEach(presets) { preset in
                        Button {
                            presetId = preset.id
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: PresetCatalog.icon(for: preset.id))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22)
                                    .padding(.top, 1)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(PresetCatalog.displayName(for: preset.id))
                                            .foregroundStyle(.primary)
                                        if preset.isDefault {
                                            Text("默认")
                                                .font(.caption2)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.secondary.opacity(0.15), in: Capsule())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(PresetCatalog.displayDetail(for: preset.id))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 4)
                                if presetId == preset.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.top, 1)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Agent 预设")
                } footer: {
                    Text("预设决定 Agent 可用的工具与工作方式，创建后可在会话设置里查看。")
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle(lockedWorkspaceId == nil ? "新建会话" : "新建会话 · 选模式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await create() }
                    } label: {
                        if isCreating {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("创建")
                        }
                    }
                    .disabled(isCreating)
                }
            }
            .onAppear {
                if let lockedWorkspaceId { workspaceId = lockedWorkspaceId }
                if workspaceId == nil { workspaceId = defaultWorkspaceId }
                if presetId == nil { presetId = presets.first(where: \.isDefault)?.id ?? presets.first?.id }
            }
        }
    }

    private func create() async {
        isCreating = true
        errorMessage = nil
        defer { isCreating = false }
        do {
            _ = try await onCreate(workspaceId, presetId)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}