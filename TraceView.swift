import SwiftUI

struct TraceView: View {
    @State private var events: [TraceEvent] = []
    @State private var selection: String?
    @State private var query = ""
    @State private var period = 0
    @State private var enabled = false
    @State private var confirmingEnable = false
    @State private var accountFilter: String?
    @State private var feedback: String?

    private struct Turn: Identifiable {
        let id: String
        let events: [TraceEvent]

        var start: TraceEvent { events[0] }
        var prompt: String {
            events.first { $0.kind == "beforeSubmitPrompt" }?.text ?? "会话活动"
        }
        var model: String {
            var seen = Set<String>()
            let models = events.compactMap(\.model).filter { seen.insert($0).inserted }
            return models.isEmpty ? "模型未知" : models.joined(separator: " / ")
        }
        var account: String? { events.compactMap(\.account).first }
    }

    private var turns: [Turn] {
        Dictionary(grouping: events) { event in
            if let conversation = event.conversationID, !conversation.isEmpty,
               let generation = event.generationID, !generation.isEmpty {
                return [event.account ?? "", conversation, generation].joined(separator: "\u{1F}")
            }
            return event.id.uuidString
        }
        .map { Turn(id: $0.key, events: $0.value.sorted { $0.timestamp < $1.timestamp }) }
        .filter { turn in
            let matches = query.isEmpty || [turn.prompt, turn.model, turn.account]
                .compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(query) }
            return matches && (accountFilter == nil || turn.account == accountFilter) && (period == 0 || turn.start.timestamp >= Date().addingTimeInterval(-Double(period) * 86400))
        }
        .sorted { $0.start.timestamp > $1.start.timestamp }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("调用记录").font(.title2.bold())
                Spacer()
                TextField("搜索模型、账号或消息", text: $query)
                    .textFieldStyle(.roundedBorder).frame(width: 210)
                Picker("时间", selection: $period) {
                    Text("全部").tag(0)
                    Text("近一天").tag(1)
                    Text("近七天").tag(7)
                }
                .labelsHidden().fixedSize()
                Button(action: refresh) {
                    Label("刷新记录", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                Picker("账号", selection: $accountFilter) {
                    Text("全部账号").tag(nil as String?)
                    ForEach(Array(Set(events.compactMap(\.account))).sorted(), id: \.self) { email in
                        Text(email).tag(Optional(email))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 170)
                Button(enabled ? "停止记录" : "开启记录") {
                    if enabled { configure(installing: false) }
                    else { confirmingEnable = true }
                }
                .buttonStyle(.borderedProminent)
            }.padding(16)
            Divider()
            HSplitView {
                List(turns, selection: $selection) { turn in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(turn.prompt).font(.callout.weight(.medium)).lineLimit(1)
                        Text(turn.model + " · " + turn.start.timestamp.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.padding(.vertical, 5).tag(turn.id)
                }
                .frame(minWidth: 245, idealWidth: 280)
                if let turn = turns.first(where: { $0.id == selection }) ?? turns.first {
                    detail(turn)
                } else {
                    VStack(spacing: 9) {
                        Image(systemName: "waveform.path").font(.largeTitle).foregroundStyle(.secondary)
                        Text(events.isEmpty ? "还没有调用记录" : "没有符合条件的记录").font(.headline)
                        if events.isEmpty {
                            Text("开启记录后，新的本机 Cursor 会话会按账号显示。")
                                .foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 760, minHeight: 460)
        .onAppear(perform: refresh)
        .alert("开启本机会话记录？", isPresented: $confirmingEnable) {
            Button("开启记录") { configure(installing: true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此 Mac 上 Cursor 的新提示词、助手回复和工具名称会保存在本机。可随时停止记录。")
        }
        .alert("调用记录", isPresented: Binding(get: { feedback != nil }, set: { if !$0 { feedback = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(feedback ?? "")
        }
    }

    private func detail(_ turn: Turn) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(turn.model).font(.title2.bold())
                    Text([turn.start.timestamp.formatted(), turn.account]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    Text("模型由 Cursor 会话事件报告；Auto 模式下可能只显示所选模式。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                tokens(turn)
                Divider()
                ForEach(turn.events) { event in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(title(event)).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(event.timestamp.formatted(date: .omitted, time: .standard))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let text = event.text, !text.isEmpty {
                            Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
                }
            }.padding(20)
        }.frame(minWidth: 400)
    }

    private func tokens(_ turn: Turn) -> some View {
        let metrics = turn.events.reversed().first {
            $0.inputTokens != nil || $0.outputTokens != nil || $0.cacheReadTokens != nil || $0.cacheWriteTokens != nil
        }
        let counts = [("输入", metrics?.inputTokens), ("输出", metrics?.outputTokens),
                      ("缓存读", metrics?.cacheReadTokens), ("缓存写", metrics?.cacheWriteTokens)]
        return VStack(alignment: .leading, spacing: 6) {
            Text("Token 用量").font(.headline)
            if metrics == nil {
                Text("Cursor 未提供此记录的 Token 用量").foregroundStyle(.secondary)
            } else {
                HStack(spacing: 16) {
                    ForEach(counts, id: \.0) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.0).foregroundStyle(.secondary)
                            Text(item.1?.formatted() ?? "—").monospacedDigit()
                        }
                    }
                }
            }
        }.font(.callout)
    }

    private func title(_ event: TraceEvent) -> String {
        switch event.kind {
        case "beforeSubmitPrompt": return "用户消息"
        case "afterAgentResponse": return "助手回复"
        case "preToolUse": return "发起工具调用 · " + (event.tool ?? "未知工具")
        case "postToolUse": return "工具完成 · " + (event.tool ?? "未知工具")
        case "postToolUseFailure": return "工具失败 · " + (event.tool ?? "未知工具")
        case "stop": return "本轮结束"
        default: return event.kind
        }
    }

    private func refresh() {
        enabled = TraceSetup.isInstalled()
        do { events = try TraceStore.load() }
        catch { feedback = error.localizedDescription }
    }

    private func configure(installing: Bool) {
        do {
            if installing { try TraceSetup.install() }
            else { try TraceSetup.remove() }
            refresh()
        } catch {
            feedback = error.localizedDescription
        }
    }
}
