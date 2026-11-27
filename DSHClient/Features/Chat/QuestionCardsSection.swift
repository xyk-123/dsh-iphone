import SwiftUI

/// 审批 / 交互式提问卡片区。
///
/// 请求来自 `$events` 的 waterfall 帧（见 `RemoteEventsClient`），
/// 用户作答后通过 `$events/result` 回给 Host，Agent 才会继续。
struct QuestionCardsSection: View {
    @ObservedObject var client: RemoteEventsClient
    /// 只显示属于当前会话的请求（`agentId` 就是会话 id）
    let sessionId: String

    private var visibleAsks: [PendingAsk] {
        client.pendingAsks.filter { ask in
            ask.agentId.isEmpty || ask.agentId == sessionId || ask.agentId.hasSuffix(sessionId)
        }
    }

    var body: some View {
        if !visibleAsks.isEmpty {
            VStack(spacing: 8) {
                ForEach(visibleAsks) { ask in
                    AskCard(client: client, ask: ask)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.06))
            .overlay(alignment: .top) { Divider() }
        }
    }
}

/// 单条请求卡片
struct AskCard: View {
    @ObservedObject var client: RemoteEventsClient
    let ask: PendingAsk

    /// 每个问题的选择状态：questionId -> 已选 label 集合
    @State private var selections: [String: Set<String>] = [:]
    /// 每个问题的自定义输入
    @State private var customs: [String: String] = [:]
    @State private var isSubmitting = false
    @State private var expandedCustom: Set<String> = []

    private var questions: [AskQuestion] { ask.request.questions }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            ForEach(questions) { question in
                questionBlock(question)
            }

            actionRow
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: ask.request.isApproval ? "checkmark.shield.fill" : "questionmark.circle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 14))
            Text(ask.request.isApproval ? "需要你确认" : "Agent 想问你")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
            Spacer()
            Button {
                Task { await client.decline(ask) }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 单个问题

    @ViewBuilder
    private func questionBlock(_ question: AskQuestion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let header = question.header, !header.isEmpty {
                Text(header)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Text(question.titleText)
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)

            if let body = question.bodyText {
                ScrollView {
                    Text(body)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 200)
                .padding(8)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }

            if let subject = question.subjectName, !subject.isEmpty {
                Label(subject, systemImage: "wrench.and.screwdriver")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            // 选项
            if !question.options.isEmpty {
                VStack(spacing: 6) {
                    ForEach(question.options) { option in
                        optionRow(question: question, option: option)
                    }
                }
                .padding(.top, 2)
            } else if !question.intent.isApproval {
                // 没有选项 = 自由输入
                customField(question: question, alwaysVisible: true)
            }

            // 审批类：允许补充自定义说明
            if question.intent.isApproval {
                if expandedCustom.contains(question.id) {
                    customField(question: question, alwaysVisible: true)
                } else {
                    Button {
                        expandedCustom.insert(question.id)
                    } label: {
                        Label("补充说明（可选）", systemImage: "text.bubble")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func optionRow(question: AskQuestion, option: AskOption) -> some View {
        let isSelected = selections[question.id]?.contains(option.label) ?? false
        return Button {
            toggle(question: question, option: option)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: isSelected
                      ? (question.multiSelect ? "checkmark.square.fill" : "largecircle.fill.circle")
                      : (question.multiSelect ? "square" : "circle"))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .font(.system(size: 15))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label)
                        .font(.callout)
                        .foregroundStyle(.primary)
                    if let detail = option.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(isSelected ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func customField(question: AskQuestion, alwaysVisible: Bool) -> some View {
        let binding = Binding<String>(
            get: { customs[question.id] ?? "" },
            set: { customs[question.id] = $0 }
        )
        return TextField("输入你的回答…", text: binding, axis: .vertical)
            .lineLimit(1...4)
            .textFieldStyle(.plain)
            .padding(9)
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
            .onChange(of: binding.wrappedValue) { _ in }
    }

    // MARK: - 操作按钮

    private var actionRow: some View {
        HStack(spacing: 8) {
            Spacer()

            if let approveIntent = singleApprovalIntent {
                // 审批：拒绝 + 批准（+ 总是允许）
                if case .approval(_, let reject, let always) = approveIntent, let always {
                    Button(alwaysTitle(always)) {
                        Task { await submit(approvalLabel: always) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if case .approval(_, let reject, _) = approveIntent {
                    Button(rejectTitle(reject), role: .destructive) {
                        Task { await submit(approvalLabel: reject) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button(approveTitle) {
                    Task { await submitApproval() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isSubmitting)

            } else {
                Button("提交") {
                    Task { await submit() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!canSubmit || isSubmitting)
            }
        }
        .overlay(alignment: .leading) {
            if isSubmitting {
                ProgressView().controlSize(.small)
            }
        }
    }

    // MARK: - 状态辅助

    /// 只有一个问题且带审批意图时走审批按钮布局
    private var singleApprovalIntent: AskIntent? {
        guard questions.count == 1, let q = questions.first, q.intent.isApproval else { return nil }
        return q.intent
    }

    private var approveTitle: String {
        guard let q = questions.first else { return "批准" }
        if let label = q.approveLabel, !label.isEmpty { return label }
        return q.intent.isApproval ? "批准" : "提交"
    }

    private func rejectTitle(_ raw: String) -> String {
        // 服务端给的是动作标识；界面上统一显示「拒绝」
        raw.isEmpty ? "拒绝" : "拒绝"
    }

    private func alwaysTitle(_ raw: String) -> String {
        raw.isEmpty ? "总是允许" : "总是允许"
    }

    private var canSubmit: Bool {
        for question in questions {
            let selected = selections[question.id] ?? []
            let custom = (customs[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if selected.isEmpty && custom.isEmpty { return false }
        }
        return !questions.isEmpty
    }

    private func toggle(question: AskQuestion, option: AskOption) {
        var set = selections[question.id] ?? []
        if question.multiSelect {
            if set.contains(option.label) { set.remove(option.label) } else { set.insert(option.label) }
        } else {
            set = [option.label]
        }
        selections[question.id] = set
    }

    // MARK: - 提交

    private func submitApproval() async {
        guard let q = questions.first else { return }
        let label: String
        switch q.intent {
        case .approval(let approve, _, _): label = approve
        case .planReview(let approve): label = approve
        case .none: label = "approve"
        }
        await submit(approvalLabel: label)
    }

    private func submit(approvalLabel: String) async {
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        var items: [AskAnswerItem] = []
        for question in questions {
            let custom = (customs[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let selected: [String]
            if question.intent.isApproval {
                selected = [approvalLabel]
            } else {
                selected = Array(selections[question.id] ?? [])
            }
            items.append(AskAnswerItem(
                id: question.id,
                selected: selected,
                custom: custom.isEmpty ? nil : custom
            ))
        }
        await client.answer(ask, answer: AskAnswer(items: items))
    }

    private func submit() async {
        guard !isSubmitting, canSubmit else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        var items: [AskAnswerItem] = []
        for question in questions {
            let custom = (customs[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            items.append(AskAnswerItem(
                id: question.id,
                selected: Array(selections[question.id] ?? []),
                custom: custom.isEmpty ? nil : custom
            ))
        }
        await client.answer(ask, answer: AskAnswer(items: items))
    }
}