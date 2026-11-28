import AppKit
import Darwin

struct CodexProfile: Codable, Identifiable, Sendable {
    let id: UUID
    let email: String
    let plan: String?
}

enum CodexProfiles {
    struct AccountResponse: Decodable {
        struct Account: Decodable { let email: String?; let planType: String? }
        let account: Account?
    }

    struct Limits: Decodable, Sendable {
        struct Window: Decodable, Sendable {
            let usedPercent: Double
            let windowDurationMins: Int?
            let resetsAt: Double?
        }
        struct Snapshot: Decodable, Sendable {
            let primary: Window?
            let secondary: Window?
        }
        let rateLimits: Snapshot
        let rateLimitsByLimitId: [String: Snapshot]?
    }

    enum Failure: LocalizedError {
        case cli, protocolError, timeout, login, browser, duplicate, desktopMissing, desktopLaunch, desktopQuit
        var errorDescription: String? {
            switch self {
            case .cli: "找不到 Codex CLI。请先安装 Codex。"
            case .protocolError: "Codex 未返回预期结果。请确认 CLI 版本支持 App Server。"
            case .timeout: "等待 Codex 响应超时，请重试。"
            case .login: "Codex 未完成登录，请重试。"
            case .browser: "无法打开 Codex 登录页。"
            case .duplicate: "这个 Codex 账号已经添加。"
            case .desktopMissing: "找不到 Codex 桌面应用，请先安装。"
            case .desktopLaunch: "无法打开所选账号的 Codex 桌面窗口。"
            case .desktopQuit: "已打开目标账号，但原 Codex 窗口尚未退出，请检查保存提示。"
            }
        }
    }

    private static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/CursorAccountSwitcher/Codex", isDirectory: true)

    private static func home(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    static func load() throws -> [CodexProfile] {
        let index = root.appendingPathComponent("profiles.json")
        do { return try JSONDecoder().decode([CodexProfile].self, from: Data(contentsOf: index)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    private static func executable() throws -> URL {
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
            .filter { $0.hasPrefix("/") }.map { String($0) + "/codex" }
        let applications = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
        let bundled = [applications, URL(fileURLWithPath: "/Applications/Codex.app"),
                       URL(fileURLWithPath: "/Applications/ChatGPT.app")].compactMap { $0 }.flatMap {
            [$0.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex").path,
             $0.appendingPathComponent("Contents/Resources/codex").path]
        }
        guard let path = (paths + ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"] + bundled)
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        else { throw Failure.cli }
        return URL(fileURLWithPath: path)
    }

    static func add() async throws -> CodexProfile {
        let command = try executable()
        let id = UUID()
        let directory = home(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var saved = false
        defer { if !saved { try? FileManager.default.removeItem(at: directory) } }

        let profile = try await run {
            let server = try CodexRPC(executable: command, home: directory)
            defer { server.close() }
            let result = try server.call("account/login/start", ["type": "chatgpt"])
            guard let loginID = result["loginId"] as? String,
                  let rawURL = result["authUrl"] as? String, let url = URL(string: rawURL),
                  url.scheme == "https", ["auth.openai.com", "chatgpt.com"].contains(url.host ?? "")
            else { throw Failure.login }
            guard await MainActor.run(body: { NSWorkspace.shared.open(url) }) else { throw Failure.browser }
            try server.waitForLogin(id: loginID)
            let identity = try server.decode(AccountResponse.self,
                                             method: "account/read", parameters: ["refreshToken": false])
            guard let email = identity.account?.email else { throw Failure.login }
            return CodexProfile(id: id, email: email, plan: identity.account?.planType)
        }
        var profiles = try load()
        guard !profiles.contains(where: { $0.email.caseInsensitiveCompare(profile.email) == .orderedSame })
        else { throw Failure.duplicate }
        profiles.append(profile)
        try JSONEncoder().encode(profiles).write(to: root.appendingPathComponent("profiles.json"), options: .atomic)
        saved = true
        return profile
    }

    static func limits(_ profile: CodexProfile) async throws -> Limits {
        let command = try executable()
        return try await run {
            let server = try CodexRPC(executable: command, home: home(profile.id))
            defer { server.close() }
            return try server.decode(Limits.self, method: "account/rateLimits/read", parameters: [:])
        }
    }

    private static let desktopBundleID = "com.openai.codex"

    private static func desktopData(_ profile: CodexProfile) -> URL {
        home(profile.id).appendingPathComponent("Desktop", isDirectory: true)
    }

    @MainActor
    static func activeProfiles(_ profiles: [CodexProfile]) -> Set<UUID> {
        Set(managedInstances(profiles).map(\.id))
    }

    @MainActor
    static func switchDesktop(to profile: CodexProfile, profiles: [CodexProfile]) async throws {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: desktopBundleID)
        else { throw Failure.desktopMissing }

        let prior = managedInstances(profiles).filter { $0.id != profile.id }
        if let running = managedInstances(profiles).first(where: { $0.id == profile.id }) {
            _ = running.app.activate(options: [])
        } else {
            let command = try executable()
            let directory = home(profile.id)
            let identity = try await run {
                let server = try CodexRPC(executable: command, home: directory)
                defer { server.close() }
                return try server.decode(AccountResponse.self, method: "account/read",
                                         parameters: ["refreshToken": false])
            }
            guard let email = identity.account?.email,
                  email.caseInsensitiveCompare(profile.email) == .orderedSame else { throw Failure.login }

            let data = desktopData(profile)
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try await run {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                process.arguments = ["-n", "--env", "CODEX_HOME=" + directory.path,
                                     "--env", "CODEX_ELECTRON_USER_DATA_PATH=" + data.path,
                                     app.path, "--args", "--user-data-dir=" + data.path]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw Failure.desktopLaunch }
            }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(12))
            while !activeProfiles([profile]).contains(profile.id) {
                guard clock.now < deadline else { throw Failure.desktopLaunch }
                try await Task.sleep(for: .milliseconds(250))
            }
            try await Task.sleep(for: .seconds(1))
            guard activeProfiles([profile]).contains(profile.id) else { throw Failure.desktopLaunch }
        }

        for instance in prior where !instance.app.isTerminated { _ = instance.app.terminate() }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(15))
        while prior.contains(where: { !$0.app.isTerminated }) {
            guard clock.now < deadline else { throw Failure.desktopQuit }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    @MainActor
    private static func managedInstances(_ profiles: [CodexProfile]) -> [(id: UUID, app: NSRunningApplication)] {
        guard !profiles.isEmpty else { return [] }
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: desktopBundleID)
        return applications.compactMap { app in
            guard !app.isTerminated else { return nil }
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/ps")
            process.arguments = ["-ww", "-p", String(app.processIdentifier), "-o", "args="]
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let arguments = String(data: data, encoding: .utf8),
                  let profile = profiles.first(where: {
                      arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                          .hasSuffix(" --user-data-dir=" + desktopData($0).path)
                  }) else { return nil }
            return (profile.id, app)
        }
    }

    private static func run<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let task = Task.detached(priority: .userInitiated, operation: work)
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

private final class CodexRPC {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private var nextID = 0

    init(executable: URL, home: URL) throws {
        process.executableURL = executable
        process.currentDirectoryURL = home
        process.arguments = ["app-server", "--listen", "stdio://", "-c", "cli_auth_credentials_store=\"file\""]
        var environment = ProcessInfo.processInfo.environment
        environment["CODEX_HOME"] = home.path
        for key in ["OPENAI_API_KEY", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN"] {
            environment.removeValue(forKey: key)
        }
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        do {
            _ = try call("initialize", ["clientInfo": ["name": "duorou_switcher", "version": "1.0"]])
            try send(["method": "initialized"])
        } catch {
            close()
            throw error
        }
    }

    func close() {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    private func send(_ frame: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: frame)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    func call(_ method: String, _ parameters: [String: Any]) throws -> [String: Any] {
        nextID += 1
        let id = nextID
        try send(["id": id, "method": method, "params": parameters])
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while true {
            let message = try receive(until: deadline)
            guard message["id"] as? Int == id else { continue }
            guard let result = message["result"] as? [String: Any] else { throw CodexProfiles.Failure.protocolError }
            return result
        }
    }

    func decode<T: Decodable>(_ type: T.Type, method: String, parameters: [String: Any]) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: call(method, parameters)))
    }

    func waitForLogin(id: String) throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(300))
        while true {
            let message = try receive(until: deadline)
            guard message["method"] as? String == "account/login/completed",
                  let parameters = message["params"] as? [String: Any],
                  parameters["loginId"] as? String == id else { continue }
            guard parameters["success"] as? Bool == true else { throw CodexProfiles.Failure.login }
            return
        }
    }

    private func receive(until deadline: ContinuousClock.Instant) throws -> [String: Any] {
        let fd = output.fileHandleForReading.fileDescriptor
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<end])
                buffer.removeSubrange(...end)
                if let frame = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { return frame }
                continue
            }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&descriptor, 1, 250) > 0 {
                var chunk = [UInt8](repeating: 0, count: 4096)
                let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if count < 0 && errno == EINTR { continue }
                guard count > 0, buffer.count + count <= 1_048_576
                else { throw CodexProfiles.Failure.protocolError }
                buffer.append(contentsOf: chunk.prefix(count))
            } else if !process.isRunning {
                throw CodexProfiles.Failure.protocolError
            }
        }
        throw CodexProfiles.Failure.timeout
    }
}
