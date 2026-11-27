import SwiftUI

/// 新增 / 编辑服务端。
struct ServerEditView: View {
    @Environment(\.dismiss) private var dismiss

    let original: ServerConfig?
    let onSave: (ServerConfig) -> Void

    @State private var name: String
    @State private var address: String
    @State private var username: String
    @State private var password: String
    @State private var showPassword = false
    @State private var validationError: String?

    init(server: ServerConfig?, onSave: @escaping (ServerConfig) -> Void) {
        self.original = server
        self.onSave = onSave

        _name = State(initialValue: server?.name ?? "")
        _address = State(initialValue: server?.rawAddress ?? "")
        _username = State(initialValue: server?.username ?? "")
        _password = State(initialValue: server?.password ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("显示名称", text: $name)
                        .textInputAutocapitalization(.never)
                    TextField("服务器地址", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text("服务端")
                } footer: {
                    Text("支持 https://example.com、局域网 192.168.1.10:8080 等写法。不写协议时，公网地址按 https、内网地址按 http 处理。")
                }

                Section {
                    TextField("账号", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        if showPassword {
                            TextField("密码", text: $password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            SecureField("密码", text: $password)
                        }
                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("登录凭据")
                } footer: {
                    Text("账号密码只保存在本机 App 的 SQLite 数据库中，不会上传到任何第三方。")
                }

                if let validationError {
                    Section {
                        Label(validationError, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.footnote)
                    }
                }

                Section {
                    Button("保存并连接") { save() }
                        .disabled(!canSave)
                }
            }
            .navigationTitle(original == nil ? "添加服务端" : "编辑服务端")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onChange(of: address) { _ in validationError = nil }
        }
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !address.trimmingCharacters(in: .whitespaces).isEmpty
            && !username.isEmpty
            && !password.isEmpty
    }

    private func save() {
        guard let _ = ServerConfig.normalizeAddress(address) else {
            validationError = "服务器地址格式不正确，请检查"
            return
        }
        var server = original ?? ServerConfig(name: "", rawAddress: "", username: "", password: "")
        server.name = name.trimmingCharacters(in: .whitespaces)
        server.rawAddress = address.trimmingCharacters(in: .whitespaces)
        server.username = username
        server.password = password

        if server.name.isEmpty, let host = ServerConfig.normalizeAddress(address)?.host {
            server.name = host
        }
        onSave(server)
        dismiss()
    }
}