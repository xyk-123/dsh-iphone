import SwiftUI

/// 模型选择：按 provider 分组，支持 reasoning effort。
struct ModelPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let catalog: ModelCatalog
    let current: ModelSelection?
    let onSelect: (String, String, String?) async -> Bool

    @State private var provider: String
    @State private var modelId: String
    @State private var effort: String?
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(
        catalog: ModelCatalog,
        current: ModelSelection?,
        onSelect: @escaping (String, String, String?) async -> Bool
    ) {
        self.catalog = catalog
        self.current = current
        self.onSelect = onSelect

        let initialProvider = current?.provider
            ?? catalog.defaultSelection?.provider
            ?? catalog.groups.first?.id
            ?? ""
        _provider = State(initialValue: initialProvider)

        let group = catalog.groups.first { $0.id == initialProvider }
        let initialModel = current?.model
            ?? catalog.defaultSelection?.model
            ?? group?.models.first?.id
            ?? ""
        _modelId = State(initialValue: initialModel)

        let matched = group?.models.first { $0.id == initialModel }
        _effort = State(initialValue: matched?.defaultEffort)
    }

    private var group: ModelProviderGroup? {
        catalog.groups.first { $0.id == provider }
    }

    private var selectedModel: CatalogModel? {
        group?.models.first { $0.id == modelId }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("服务商") {
                    ForEach(catalog.groups) { item in
                        Button {
                            provider = item.id
                            if let first = item.models.first {
                                modelId = first.id
                                effort = first.defaultEffort
                            }
                        } label: {
                            HStack {
                                Text(item.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if item.id == provider {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                Section("模型") {
                    ForEach(group?.models ?? []) { item in
                        Button {
                            modelId = item.id
                            effort = item.defaultEffort
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if item.id == modelId {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                if let detail = item.detail, !detail.isEmpty {
                                    Text(detail)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                if let model = selectedModel, !model.efforts.isEmpty {
                    Section {
                        Picker("思考强度", selection: Binding(
                            get: { effort ?? model.defaultEffort ?? model.efforts[0].id },
                            set: { effort = $0 }
                        )) {
                            ForEach(model.efforts) { item in
                                Text(item.name).tag(item.id)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } header: {
                        Text("思考强度")
                    } footer: {
                        if let current = model.efforts.first(where: {
                            $0.id == (effort ?? model.defaultEffort)
                        }), let detail = current.detail {
                            Text(detail)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("选择模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: {
                        if isSaving { ProgressView().controlSize(.small) } else { Text("保存") }
                    }
                    .disabled(isSaving || modelId.isEmpty)
                }
            }
        }
    }

    private func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        let ok = await onSelect(provider, modelId, effort)
        if ok { dismiss() } else { errorMessage = "切换失败，请稍后重试" }
    }
}