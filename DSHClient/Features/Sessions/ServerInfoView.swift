import SwiftUI

/// 服务器信息：连接状态、地址、预设、工作区、归档。
struct ServerInfoView: View {
    let server: ServerConfig
    let connection: ServerConnection?
    @ObservedObject var viewModel: SessionListViewModel

    @EnvironmentObject private var appState: AppState
    @State private var presets: [PresetEntry] = []
    @State private var presetDocuments: [String: String] = [:]
    @State private var loadingPreset: String?
    @State private var presetError: String?

    var body: some View {
        List {
            Section("连接") {
                LabeledContent("状态") {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(phaseColor)
                            .frame(width: 8, height: 8)
                        Text(phaseText)
                    }
                }
                LabeledContent("地址", value: server.displayAddress)
                LabeledContent("账号", value: server.username)
                if let err = connection?.lastError, !err.isEmpty {
                    LabeledContent("最近错误", value: err)
                }
            }

            Section("数据") {
                LabeledContent("会话总数", value: "\(viewModel.totalCount)")
                LabeledContent("已归档", value: "\(viewModel.archivedCount)")
                LabeledContent("工作区", value: "\(viewModel.workspaces.count)")
            }

            Section {
                ForEach(viewModel.workspaces) { workspace in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(workspace.title)
                        Text(workspace.path)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("工作区")
            } footer: {
                Text("服务器上的工作区由服务端管理，客户端只读。")
            }

            Section {
                ForEach(viewModel.presets) { preset in
                    DisclosureGroup {
                        if let document = presetDocuments[preset.id], !document.isEmpty {
                            ScrollView {
                                Text(document)
                                    .font(.system(size: 11, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 260)
                        } else if loadingPreset == preset.id {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("读取中…").font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("点开加载该预设的 YAML 配置")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: PresetCatalog.icon(for: preset.id))
                                .foregroundStyle(.secondary)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(PresetCatalog.displayName(for: preset.id))
                                    if preset.isDefault {
                                        Text("默认")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Text(PresetCatalog.displayDetail(for: preset.id))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .onChange(of: preset.id) { _ in }
                }
            } header: {
                Text("Agent 预设")
            } footer: {
                Text(presetError ?? "预设内容来自服务器，客户端只读展示。")
            }

            Section("关于") {
                LabeledContent("客户端", value: "DSH 客户端 \(Self.clientVersion)")
                LabeledContent("Bundle ID", value: "com.dsh.mobile.client")
                LabeledContent("服务端能力", value: "DSH 0.2.2-rc.5 Remote API")
            }

            Section {
                Button(role: .destructive) {
                    appState.deactivate()
                } label: {
                    Label("退出这个服务端", systemImage: "rectangle.portrait.and.arrow.right")
                }
            }
        }
        .navigationTitle("服务器信息")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { presets = viewModel.presets }
        .task {
            // 懒加载每个预设的 YAML（只读）
            guard let api = connection?.api else { return }
            for preset in viewModel.presets {
                guard presetDocuments[preset.id] == nil else { continue }
                loadingPreset = preset.id
                do {
                    let doc = try await api.readAgentPreset(preset.id)
                    presetDocuments[preset.id] = doc
                } catch {
                    presetError = "读取预设失败：\(error.localizedDescription)"
                }
                loadingPreset = nil
            }
        }
    }

    private var phaseText: String {
        switch connection?.phase {
        case .ready: return "已连接"
        case .connecting: return "连接中"
        case .authenticating: return "登录中"
        case .failed: return "连接失败"
        default: return "未连接"
        }
    }

    private var phaseColor: Color {
        switch connection?.phase {
        case .ready: return .green
        case .failed: return .red
        case .idle, .none: return .gray
        default: return .orange
        }
    }

    static var clientVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }
}