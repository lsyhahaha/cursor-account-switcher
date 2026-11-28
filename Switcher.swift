import AppKit
import SwiftUI

@main
enum SwitcherEntry {
    @MainActor
    static func main() {
        if CommandLine.arguments.dropFirst() == ["--capture-account-hook"] {
            TraceStore.captureFromStdin()
        } else if CommandLine.arguments.dropFirst() == ["--capture-hook"] {
            // Retired project-level commands must not capture anything.
            print("{}")
        } else {
            Switcher.main()
        }
    }
}

struct Switcher: App {
    @NSApplicationDelegateAdaptor(IconDelegate.self) private var iconDelegate

    @State private var showingCodex = false

    var body: some Scene {
        Window("Cursor 和 Codex 账号", id: "accounts") {
            VStack(spacing: 0) {
                Picker("产品", selection: $showingCodex) {
                    Text("Cursor").tag(false)
                    Text("Codex").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                .padding(.top, 16)
                if showingCodex { CodexView() } else { AccountList() }
            }
        }
        .windowResizability(.contentSize)

        Window("调用记录", id: "traces") {
            TabView {
                TraceView().tabItem { Label("本机会话", systemImage: "text.bubble") }
                TraceUsageView().tabItem { Label("模型用量", systemImage: "chart.bar.xaxis") }
            }
            .frame(minWidth: 780, minHeight: 490)
        }
        .defaultSize(width: 980, height: 650)
    }
}

final class IconDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = image
        }
    }
}

struct AccountList: View {
    @Environment(\.openWindow) private var openWindow
    @State private var accounts: [BrowserLogin.Account] = []
    @State private var status: String?
    @State private var errorMessage: String?
    @State private var operation: Task<Void, Never>?
    @State private var activeAccountID: String?
    @State private var quotas: [String: QuotaSnapshot] = [:]
    @State private var refreshing = false

    private let accent = Color(red: 0.32, green: 0.41, blue: 0.91)

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            if accounts.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(accounts, id: \.id, content: accountRow)
                    }
                    .padding(1)
                }
                .frame(height: min(accounts.reduce(CGFloat(0)) { height, account in
                    let snapshot = quotas[account.id]
                    return height + ((snapshot?.pools.count ?? 0) > 1 ? 179 : 146)
                }, 462))
            }
            if let status {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(status).foregroundStyle(.secondary)
                    Spacer()
                    if status == "请在浏览器完成登录" {
                        Button("取消登录") { operation?.cancel() }
                    }
                }
                .font(.callout)
                .padding(.horizontal, 3)
            }
        }
        .padding(24)
        .frame(width: 540)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(accent)
        .task {
            do {
                accounts = try AccountStore.load()
                updateActiveAccount()
                await refreshQuotas()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(
            for: NSWorkspace.didTerminateApplicationNotification
        )) { _ in updateActiveAccount() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(
            for: NSWorkspace.didLaunchApplicationNotification
        )) { _ in updateActiveAccount() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
            _ in updateActiveAccount()
        }
        .alert("操作失败", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
            Text("Cursor 账号")
                .font(.system(size: 24, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button {
                openWindow(id: "traces")
            } label: {
                Label("调用记录", systemImage: "list.bullet.rectangle")
            }
            .help("查看会话轮次、工具和可用的 token 数据")
            Button {
                Task { await refreshQuotas() }
            } label: {
                Label("刷新额度", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
            }
            .controlSize(.large)
            .help("刷新所有账号的订阅和额度")
            .disabled(refreshing || accounts.isEmpty)
            Button(action: addAccount) {
                Label("添加账号", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut("n", modifiers: .command)
            .disabled(operation != nil || refreshing)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 28))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text("还没有账号").font(.headline)
            Text("添加账号后，在浏览器完成 Cursor 登录。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
    }

    private func accountRow(_ account: BrowserLogin.Account) -> some View {
        let active = activeAccountID == account.id
        let quota = quotas[account.id]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text(String(account.email.prefix(1)).uppercased())
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(active ? .white : accent)
                    .frame(width: 36, height: 36)
                    .background(active ? accent : accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.email)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(account.email)
                    Text(quota?.plan ?? (refreshing ? "正在查询订阅" : "订阅未知"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if active {
                    Label("使用中", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                } else {
                    Button { select(account) } label: {
                        Label("切换", systemImage: "arrow.right")
                            .labelStyle(.titleAndIcon)
                    }
                    .accessibilityLabel("切换到 " + account.email)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(operation != nil)
                }
            }
            Divider()
            quotaDetails(quota)
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 13)
                .fill(active ? accent.opacity(0.09) : Color(nsColor: .controlBackgroundColor))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 13)
                .strokeBorder(active ? accent.opacity(0.38) : Color.primary.opacity(0.09))
        }
    }

    @ViewBuilder
    private func quotaDetails(_ snapshot: QuotaSnapshot?) -> some View {
        if let snapshot, !snapshot.pools.isEmpty {
            if let primary = snapshot.pools.first(where: { $0.id == "included" || $0.id == "weekly" })
                ?? (snapshot.pools.count == 1 ? snapshot.pools.first : nil) {
                HStack {
                    Text(primary.title).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Text(remainingText(primary.remaining))
                        .font(.system(size: 17, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(quotaColor(primary.remaining))
                }
                GeometryReader { geometry in
                    Capsule().fill(Color.primary.opacity(0.10))
                        .overlay(alignment: .leading) {
                            Capsule().fill(quotaColor(primary.remaining))
                                .frame(width: geometry.size.width * primary.remaining / 100)
                        }
                }
                .frame(height: 5)
                .accessibilityHidden(true)
            }
            let modelPools = snapshot.pools.filter { $0.id == "cursor" || $0.id == "other" }
            if snapshot.pools.count > 1, !modelPools.isEmpty {
                HStack(spacing: 16) {
                    ForEach(modelPools) { pool in
                        HStack(spacing: 5) {
                            Text(pool.title).foregroundStyle(.secondary)
                            Text(remainingText(pool.remaining))
                                .fontWeight(.semibold)
                                .monospacedDigit()
                                .foregroundStyle(quotaColor(pool.remaining))
                        }
                    }
                }
                .font(.caption)
            }
            HStack(spacing: 4) {
                if snapshot.issue == .unavailable {
                    Label("刷新失败 · 上次结果", systemImage: "exclamationmark.circle")
                } else if refreshing {
                    Text("正在刷新")
                } else {
                    Text("更新于")
                }
                Text(snapshot.fetchedAt.formatted(date: .abbreviated, time: .shortened)).monospacedDigit()
                Spacer()
                if let reset = snapshot.pools.first?.resetAt {
                    Label(reset.formatted(.dateTime.month().day().hour().minute()) + " 重置",
                          systemImage: "clock")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        } else if refreshing && snapshot == nil {
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text("正在查询剩余额度")
            }
            .font(.callout).foregroundStyle(.secondary)
        } else if snapshot?.issue == .reauthorize {
            Label("授权已失效，请重新添加此账号", systemImage: "person.crop.circle.badge.exclamationmark")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            Label(snapshot?.issue == .unsupported ? "该套餐未返回可用额度" : "额度暂不可用",
                  systemImage: "gauge.with.dots.needle.0percent")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func remainingText(_ value: Double) -> String {
        if value <= 0 { return "额度用尽" }
        if value < 1 { return "剩余 <1%" }
        return "剩余 " + (value / 100).formatted(.percent.precision(.fractionLength(0)))
    }

    private func quotaColor(_ value: Double) -> Color {
        if value <= 0 { return .red }
        if value < 20 { return .orange }
        return accent
    }

    @MainActor
    private func refreshQuotas() async {
        guard !refreshing, !accounts.isEmpty else { return }
        refreshing = true
        defer { refreshing = false }
        await withTaskGroup(of: (String, QuotaSnapshot).self) { group in
            var pending = accounts.makeIterator()
            for _ in 0..<3 {
                guard let account = pending.next() else { break }
                group.addTask { (account.id, await QuotaClient.fetch(account)) }
            }
            for await (id, result) in group {
                if result.issue == .unavailable, result.pools.isEmpty, let old = quotas[id],
                   !old.pools.isEmpty, !old.pools.contains(where: { ($0.resetAt ?? .distantFuture) <= Date() }) {
                    quotas[id] = QuotaSnapshot(plan: result.plan ?? old.plan, pools: old.pools,
                                               fetchedAt: old.fetchedAt, issue: .unavailable)
                } else {
                    quotas[id] = result
                }
                if let account = pending.next() {
                    group.addTask { (account.id, await QuotaClient.fetch(account)) }
                }
            }
        }
    }

    private func updateActiveAccount() {
        activeAccountID = CursorLauncher.activeAccount(in: accounts)
    }

    private func addAccount() {
        guard operation == nil else { return }
        status = "请在浏览器完成登录"
        operation = Task { @MainActor in
            defer {
                status = nil
                operation = nil
            }
            do {
                let account = try await BrowserLogin.signIn {
                    status = "授权已完成，正在查询邮箱"
                }
                try Task.checkCancellation()
                var updated = try AccountStore.load()
                if let index = updated.firstIndex(where: { $0.id == account.id }) {
                    updated[index] = account
                } else {
                    updated.append(account)
                }
                try AccountStore.save(updated)
                accounts = updated
                updateActiveAccount()
                await refreshQuotas()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func select(_ account: BrowserLogin.Account) {
        guard operation == nil else { return }
        status = "正在切换 Cursor"
        operation = Task { @MainActor in
            defer {
                status = nil
                operation = nil
            }
            do {
                try await CursorLauncher.switchTo(account)
                updateActiveAccount()
            }
            catch { errorMessage = error.localizedDescription }
        }
    }
}
