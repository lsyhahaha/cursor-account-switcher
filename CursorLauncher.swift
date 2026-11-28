import AppKit
import CryptoKit
import SQLite3

enum CursorLauncher {
    private static let bundleID = "com.todesktop.230313mzl4w4u92"
    @MainActor private static var switching = false

    private enum SwitchError: LocalizedError {
        case missingCursor, busy, quitTimeout, profilePath, database, launchFailed

        var errorDescription: String? {
            switch self {
            case .missingCursor: return "找不到 Cursor.app。"
            case .busy: return "正在切换账号，请稍候。"
            case .quitTimeout: return "Cursor 尚未退出。请处理保存提示后重试。"
            case .profilePath: return "Cursor 配置目录无法安全打开。"
            case .database: return "无法保存 Cursor 配置中的登录状态。"
            case .launchFailed: return "Cursor 启动后退出了，请重试。"
            }
        }
    }

    @MainActor
    static func switchTo(_ account: BrowserLogin.Account) async throws {
        guard !switching else { throw SwitchError.busy }
        switching = true
        defer { switching = false }

        let workspace = NSWorkspace.shared
        guard let cursor = workspace.urlForApplication(withBundleIdentifier: bundleID) else {
            throw SwitchError.missingCursor
        }
        let profile = try profileDirectory(account.id)
        let data = profile.appendingPathComponent("UserData", isDirectory: true)
        let extensions = profile.appendingPathComponent("Extensions", isDirectory: true)
        try ensureDirectory(data)
        try ensureDirectory(extensions)

        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            where !app.isTerminated {
            _ = app.terminate()
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(30))
        while !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .allSatisfy(\.isTerminated) {
            guard clock.now < deadline else { throw SwitchError.quitTimeout }
            try await Task.sleep(for: .milliseconds(200))
        }
        try Task.checkCancellation()
        try writeSession(account, into: data)

        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.arguments = ["--user-data-dir", data.path, "--extensions-dir", extensions.path]
        let app = try await workspace.openApplication(at: cursor, configuration: config)
        try await Task.sleep(for: .milliseconds(800))
        guard !app.isTerminated else { throw SwitchError.launchFailed }
    }

    static func activeAccount(in accounts: [BrowserLogin.Account]) -> String? {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { !$0.isTerminated }
        guard running.count == 1, let app = running.first else { return nil }

        let command = Process()
        let output = Pipe()
        command.executableURL = URL(fileURLWithPath: "/bin/ps")
        command.arguments = ["-ww", "-p", String(app.processIdentifier), "-o", "command="]
        command.standardOutput = output
        command.standardError = FileHandle.nullDevice
        guard (try? command.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        guard command.terminationStatus == 0, let arguments = String(data: data, encoding: .utf8)
        else { return nil }

        return accounts.first { account in
            let root = profileURL(account.id).appendingPathComponent("UserData").path
            return arguments.contains("--user-data-dir " + root + " --extensions-dir ")
        }?.id
    }

    private static func profileDirectory(_ id: String) throws -> URL {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".duorou-cs", isDirectory: true)
        let profile = profileURL(id)
        try ensureDirectory(root)
        try ensureDirectory(profile)
        return profile
    }

    private static func profileURL(_ id: String) -> URL {
        let digest = SHA256.hash(data: Data(id.utf8)).prefix(12)
            .map { String(format: "%02x", $0) }.joined()
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".duorou-cs", isDirectory: true)
            .appendingPathComponent(digest, isDirectory: true)
    }

    private static func ensureDirectory(_ directory: URL) throws {
        let manager = FileManager.default
        if let attributes = try? manager.attributesOfItem(atPath: directory.path) {
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
            else { throw SwitchError.profilePath }
            return
        }
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
    }

    private static func writeSession(_ account: BrowserLogin.Account, into data: URL) throws {
        let user = data.appendingPathComponent("User", isDirectory: true)
        let storage = user.appendingPathComponent("globalStorage", isDirectory: true)
        try ensureDirectory(user)
        try ensureDirectory(storage)
        let file = storage.appendingPathComponent("state.vscdb")
        let manager = FileManager.default
        if let attributes = try? manager.attributesOfItem(atPath: file.path) {
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
            else { throw SwitchError.profilePath }
        } else if !manager.createFile(atPath: file.path, contents: nil,
                                      attributes: [.posixPermissions: 0o600]) {
            throw SwitchError.database
        }

        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        guard sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW,
                              nil) == SQLITE_OK, let connection else {
            throw SwitchError.database
        }
        sqlite3_busy_timeout(connection, 1500)
        func execute(_ sql: String) throws {
            guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
                throw SwitchError.database
            }
        }
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("CREATE TABLE IF NOT EXISTS ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB)")
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(connection, "INSERT OR REPLACE INTO ItemTable (key, value) VALUES (?, ?)",
                                     -1, &statement, nil) == SQLITE_OK else {
                throw SwitchError.database
            }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (key, value) in [
                ("cursorAuth/accessToken", account.accessToken),
                ("cursorAuth/refreshToken", account.refreshToken),
                ("cursorAuth/cachedEmail", account.email)
            ] {
                guard sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(statement, 2, value, -1, transient) == SQLITE_OK,
                      sqlite3_step(statement) == SQLITE_DONE,
                      sqlite3_reset(statement) == SQLITE_OK else {
                    throw SwitchError.database
                }
            }
            try execute("COMMIT")
        } catch {
            _ = sqlite3_exec(connection, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }
}
