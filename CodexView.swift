import AppKit
import SwiftUI

struct CodexView: View {
    @State private var profiles: [CodexProfile] = []
    @State private var limits: [UUID: CodexProfiles.Limits] = [:]
    @State private var failed: Set<UUID> = []
    @State private var refreshing = false
    @State private var login: Task<Void, Never>?
    @State private var error: String?
    @State private var activeProfiles: Set<UUID> = []
    @State private var switching: UUID?
    private let accent = Color(red: 0.32, green: 0.41, blue: 0.91)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 48, height: 48).accessibilityHidden(true)
                Text("Codex 账号").font(.system(size: 24, weight: .semibold))
                Spacer()
                Button {
                    Task { await refresh() }
                } label: {
                    Label("刷新额度", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .disabled(refreshing || profiles.isEmpty)
                Button(action: add) { Label("添加账号", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
                    .disabled(login != nil)
            }
            if login != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("请在浏览器完成 ChatGPT 授权")
                    Spacer()
                    Button("取消") { login?.cancel() }
                }
                .font(.callout)
            }
            if switching != nil {
                Label("正在切换 Codex…", systemImage: "arrow.trianglehead.clockwise")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if profiles.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "terminal").font(.title2).foregroundStyle(Color.accentColor)
                    Text("还没有 Codex 账号").font(.headline)
                    Text("添加后可按账号查看额度，并切换 Codex 桌面窗口。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(profiles, content: profileCard)
                    }
                    .padding(1)
                }
                .frame(height: min(CGFloat(profiles.count * 138), 414))
            }
        }
        .padding(24)
        .frame(width: 540)
        .tint(accent)
        .task {
            do {
                profiles = try CodexProfiles.load()
                updateActive()
                await refresh()
            } catch {
                self.error = error.localizedDescription
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(
            for: NSWorkspace.didTerminateApplicationNotification
        )) { _ in updateActive() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(
            for: NSWorkspace.didLaunchApplicationNotification
        )) { _ in updateActive() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
            _ in updateActive()
        }
        .alert("Codex", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func profileCard(_ profile: CodexProfile) -> some View {
        let isActive = activeProfiles.contains(profile.id)
        let snapshot = limits[profile.id]
        let bucket = snapshot?.rateLimitsByLimitId?["codex"] ?? snapshot?.rateLimits
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Image(systemName: "terminal.fill")
                    .foregroundStyle(isActive ? .white : accent)
                    .frame(width: 36, height: 36)
                    .background(isActive ? accent : accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(profile.email).fontWeight(.semibold)
                        .lineLimit(1).truncationMode(.middle).help(profile.email)
                    Text(profile.plan?.capitalized ?? "订阅未知")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if isActive {
                    Label("使用中", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                } else {
                    Button { switchAccount(profile) } label: {
                        Label("切换", systemImage: "arrow.right")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("切换到 " + profile.email)
                    .disabled(switching != nil)
                }
            }
            Divider()
            if let bucket, bucket.primary != nil || bucket.secondary != nil {
                if let primary = bucket.primary { quotaRow(primary, fallback: "主要额度") }
                if let secondary = bucket.secondary { quotaRow(secondary, fallback: "次要额度") }
                if failed.contains(profile.id) {
                    Text("刷新失败 · 上次结果").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(refreshing ? "正在查询额度…" : "额度暂不可用")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isActive ? accent.opacity(0.09) : Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13)
            .strokeBorder(isActive ? accent.opacity(0.38) : Color.primary.opacity(0.10)))
    }

    private func quotaRow(_ window: CodexProfiles.Limits.Window, fallback: String) -> some View {
        let remaining = min(100, max(0, 100 - window.usedPercent))
        let label = switch window.windowDurationMins {
        case 300: "5 小时额度"
        case 10080: "每周额度"
        default: fallback
        }
        return HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            if let reset = window.resetsAt {
                Text(Date(timeIntervalSince1970: reset).formatted(.dateTime.month().day().hour().minute()) + " 重置")
                    .foregroundStyle(.secondary)
            }
            Text("剩余 " + (remaining / 100).formatted(.percent.precision(.fractionLength(0))))
                .monospacedDigit().fontWeight(.semibold)
                .foregroundStyle(remaining < 20 ? .orange : Color.accentColor)
        }
        .font(.caption)
    }

    private func updateActive() {
        activeProfiles = CodexProfiles.activeProfiles(profiles)
    }

    private func switchAccount(_ profile: CodexProfile) {
        guard switching == nil else { return }
        switching = profile.id
        Task { @MainActor in
            defer {
                switching = nil
                updateActive()
            }
            do { try await CodexProfiles.switchDesktop(to: profile, profiles: profiles) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func add() {
        guard login == nil else { return }
        login = Task { @MainActor in
            defer { login = nil }
            do {
                _ = try await CodexProfiles.add()
                profiles = try CodexProfiles.load()
                updateActive()
                await refresh()
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    @MainActor
    private func refresh() async {
        guard !refreshing, !profiles.isEmpty else { return }
        refreshing = true
        defer { refreshing = false }
        for profile in profiles {
            if let result = try? await CodexProfiles.limits(profile) {
                limits[profile.id] = result
                failed.remove(profile.id)
            } else {
                failed.insert(profile.id)
            }
        }
    }
}
