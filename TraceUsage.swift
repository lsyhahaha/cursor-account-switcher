import SwiftUI

struct TraceUsageRow: Identifiable, Sendable {
    let id = UUID()
    let account: String
    let model: String
    let date: Date
    let input: Int?
    let output: Int?
    let cacheRead: Int?
    let cacheWrite: Int?
    let chargedCents: Double?
    let reportedCostCents: Double?
}

enum TraceUsage {
    struct Summary: Sendable {
        var rows: [TraceUsageRow] = []
        var failed: [String] = []
        var truncated: [String] = []
    }

    private struct Page: Decodable {
        let totalUsageEventsCount: NumberValue?
        let usageEventsDisplay: [Event]?
    }

    private struct NumberValue: Decodable {
        let value: Double?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let decoded = (try? container.decode(Double.self))
                ?? (try? container.decode(String.self)).flatMap(Double.init)
            value = decoded.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        }

        var int: Int? { value.flatMap(Int.init(exactly:)) }
    }

    private struct Event: Decodable {
        struct Tokens: Decodable {
            let inputTokens: NumberValue?
            let outputTokens: NumberValue?
            let cacheReadTokens: NumberValue?
            let cacheWriteTokens: NumberValue?
            let totalCents: NumberValue?
        }
        let model: String?
        let timestamp: NumberValue?
        let tokenUsage: Tokens?
        let usage: [String: NumberValue]?
        let chargedCents: NumberValue?
    }

    private struct Query: Encodable {
        let page: Int
        let pageSize: Int
        let startDate: String
        let endDate: String
    }

    private struct AccountResult: Sendable {
        let email: String
        var rows: [TraceUsageRow] = []
        var failed = false
        var truncated = false
    }

    static func fetchSummary() async throws -> Summary {
        let accounts = try AccountStore.load()
        let end = Date().timeIntervalSince1970
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        return await withTaskGroup(of: AccountResult.self) { group in
            var pending = accounts.makeIterator()
            for _ in 0..<3 {
                guard let account = pending.next() else { break }
                group.addTask { await fetch(account, ended: end, session: session) }
            }
            var result = Summary()
            for await account in group {
                result.rows += account.rows
                if account.failed { result.failed.append(account.email) }
                if account.truncated { result.truncated.append(account.email) }
                if let account = pending.next() {
                    group.addTask { await fetch(account, ended: end, session: session) }
                }
            }
            result.rows.sort { $0.date > $1.date }
            result.failed.sort()
            result.truncated.sort()
            return result
        }
    }

    private static func fetch(_ account: BrowserLogin.Account, ended: Double,
                              session: URLSession) async -> AccountResult {
        var result = AccountResult(email: account.email)
        let start = ended - 7 * 24 * 60 * 60
        let pageSize = 100
        var rawCount = 0
        do {
            for page in 1...5 {
                try Task.checkCancellation()
                var request = URLRequest(url: URL(string:
                    "https://api2.cursor.sh/aiserver.v1.DashboardService/GetFilteredUsageEvents")!)
                request.httpMethod = "POST"
                request.httpBody = try JSONEncoder().encode(Query(
                    page: page, pageSize: pageSize, startDate: String(Int64(start * 1000)),
                    endDate: String(Int64(ended * 1000))
                ))
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
                request.setValue("Bearer " + account.accessToken, forHTTPHeaderField: "Authorization")
                let (data, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw URLError(.badServerResponse)
                }
                let decoded = try JSONDecoder().decode(Page.self, from: data)
                let events: [Event]
                if let listed = decoded.usageEventsDisplay {
                    events = listed
                } else if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          object.isEmpty || (object.count == 1 && decoded.totalUsageEventsCount?.int == 0) {
                    // Protobuf JSON omits repeated fields and default values on an empty page.
                    events = []
                } else {
                    throw URLError(.cannotParseResponse)
                }
                guard events.count <= pageSize else { throw URLError(.cannotParseResponse) }
                rawCount += events.count
                for event in events {
                    guard let timestamp = event.timestamp?.value,
                          timestamp.isFinite, timestamp >= start * 1000, timestamp <= ended * 1000
                    else { continue }
                    let tokens = event.tokenUsage
                    result.rows.append(TraceUsageRow(
                        account: account.email, model: event.model ?? "未知模型",
                        date: Date(timeIntervalSince1970: timestamp / 1000),
                        input: tokens?.inputTokens?.int ?? event.usage?["prompt-text-tokens"]?.int,
                        output: tokens?.outputTokens?.int ?? event.usage?["completion-text-tokens"]?.int,
                        cacheRead: tokens?.cacheReadTokens?.int ?? event.usage?["cached-prompt-text-tokens"]?.int,
                        cacheWrite: tokens?.cacheWriteTokens?.int ?? event.usage?["cache-write-text-tokens"]?.int,
                        chargedCents: event.chargedCents?.value, reportedCostCents: tokens?.totalCents?.value
                    ))
                }
                if let total = decoded.totalUsageEventsCount?.int, rawCount >= total { return result }
                if events.count < pageSize {
                    result.truncated = (decoded.totalUsageEventsCount?.int ?? rawCount) > rawCount
                    return result
                }
            }
            result.truncated = true
        } catch {
            result.failed = true
        }
        return result
    }
}

struct TraceUsageView: View {
    @State private var summary: TraceUsage.Summary?
    @State private var running = false
    @State private var failed = false
    @State private var search = ""

    private var rows: [TraceUsageRow] {
        let rows = summary?.rows ?? []
        return search.isEmpty ? rows : rows.filter {
            $0.account.localizedCaseInsensitiveContains(search) || $0.model.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("服务端用量").font(.title2.bold())
                    Text("最近 7 天 · 每账号最多 500 条个人用量事件")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if running { ProgressView().controlSize(.small) }
                Button("刷新用量", systemImage: "arrow.clockwise", action: refresh)
                    .disabled(running)
            }
            TextField("搜索账号或模型", text: $search)
                .textFieldStyle(.roundedBorder)
            if failed {
                Label("无法读取已授权账号，请重试。", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            }
            if let summary, !summary.failed.isEmpty || !summary.truncated.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if !summary.failed.isEmpty {
                        Text("读取未完成：" + summary.failed.joined(separator: "、"))
                    }
                    if !summary.truncated.isEmpty {
                        Text("仅显示部分记录：" + summary.truncated.joined(separator: "、"))
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            if rows.isEmpty {
                Text(summary == nil ? (running ? "正在读取已授权账号…" : "点击「刷新用量」读取已授权账号。") : "没有符合条件的用量记录。")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
            } else {
                Table(rows) {
                    TableColumn("时间") { Text($0.date.formatted(date: .abbreviated, time: .shortened)) }
                    TableColumn("账号", value: \.account)
                    TableColumn("模型", value: \.model)
                    TableColumn("输入") { Text(format($0.input)) }
                    TableColumn("输出") { Text(format($0.output)) }
                    TableColumn("缓存读") { Text(format($0.cacheRead)) }
                    TableColumn("缓存写") { Text(format($0.cacheWrite)) }
                    TableColumn("实收") { Text(money($0.chargedCents)) }
                    TableColumn("模型成本") { Text(money($0.reportedCostCents)) }
                }
            }
        }
        .padding(20)
    }

    private func format(_ count: Int?) -> String { count?.formatted() ?? "—" }

    private func money(_ cents: Double?) -> String {
        guard let cents else { return "—" }
        return (cents / 100).formatted(.currency(code: "USD").precision(.fractionLength(2...6)))
    }

    private func refresh() {
        guard !running else { return }
        running = true
        failed = false
        Task { @MainActor in
            defer { running = false }
            do { summary = try await TraceUsage.fetchSummary() }
            catch { failed = true }
        }
    }
}
