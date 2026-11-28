import Foundation
import Darwin

struct TraceEvent: Identifiable, Codable, Sendable {
    let id: UUID
    let timestamp: Date
    let kind: String
    let account: String?
    let conversationID: String?
    let generationID: String?
    let model: String?
    let text: String?
    let tool: String?
    let inputTokens: Int?
    let outputTokens: Int?
    let cacheReadTokens: Int?
    let cacheWriteTokens: Int?
}

enum TraceStore {
    private static let maxInput = 1_048_576
    private static let maxLog = 8_388_608
    private static let eventLimit = 400

    static func captureFromStdin() {
        // A logging failure must not prevent a prompt from being submitted.
        var response = "{}"
        defer { print(response) }
        do {
            var input = Data()
            while let chunk = try FileHandle.standardInput.read(upToCount: 16_384), !chunk.isEmpty {
                guard chunk.count <= maxInput - input.count else { return }
                input.append(chunk)
            }
            guard let event = event(from: input) else { return }
            if event.kind == "beforeSubmitPrompt" { response = #"{"continue":true}"# }
            try withStore(create: true) { journal in
                var events = try read(journal)
                events.append(event)
                events = Array(events.suffix(eventLimit))
                let encoder = JSONEncoder()
                var encoded = try encoder.encode(events)
                while encoded.count > maxLog && events.count > 1 {
                    events.removeFirst(max(1, events.count / 4))
                    encoded = try encoder.encode(events)
                }
                try write(encoded, to: journal)
            }
        } catch {
            // Avoid putting hook contents or file locations in Cursor's logs.
        }
    }

    static func load() throws -> [TraceEvent] {
        try withStore(create: false) { try read($0) } ?? []
    }

    private static func event(from input: Data) -> TraceEvent? {
        guard let json = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any],
              let kind = json["hook_event_name"] as? String else { return nil }
        func limited(_ value: String?, _ bytes: Int = 512) -> String? {
            guard let value, !value.isEmpty else { return nil }
            return String(decoding: value.utf8.prefix(bytes), as: UTF8.self)
        }
        let body: String?
        let tool: String?
        switch kind {
        case "beforeSubmitPrompt":
            body = limited(json["prompt"] as? String, 8192)
            tool = nil
        case "afterAgentResponse":
            body = limited(json["text"] as? String, 8192)
            tool = nil
        case "postToolUse", "postToolUseFailure":
            body = nil
            tool = limited(json["tool_name"] as? String)
        case "stop":
            let status = json["status"] as? String
            body = ["completed", "aborted", "error"].contains(status ?? "") ? status : nil
            tool = nil
        default:
            return nil
        }
        // Desktop hook schemas do not currently offer documented token counts.
        return TraceEvent(
            id: UUID(), timestamp: Date(), kind: kind, account: limited(json["user_email"] as? String),
            conversationID: limited(json["conversation_id"] as? String),
            generationID: limited(json["generation_id"] as? String),
            model: limited(json["model_id"] as? String) ?? limited(json["model"] as? String),
            text: body, tool: tool, inputTokens: nil, outputTokens: nil,
            cacheReadTokens: nil, cacheWriteTokens: nil
        )
    }

    private static func withStore<T>(create: Bool, _ perform: (URL) throws -> T) throws -> T? {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: create)
        let folder = base.appendingPathComponent("CursorAccountSwitcher-Traces", isDirectory: true)
        if create, mkdir(folder.path, 0o700) != 0, errno != EEXIST { throw fileError() }
        var directory = stat()
        if lstat(folder.path, &directory) != 0 {
            if !create && errno == ENOENT { return nil }
            throw fileError()
        }
        guard directory.st_mode & S_IFMT == S_IFDIR,
              directory.st_uid == getuid(), directory.st_mode & 0o077 == 0 else {
            throw POSIXError(.EACCES)
        }
        let guardFile = try privateFile(folder.appendingPathComponent("journal.lock"),
                                        flags: O_RDWR | O_CREAT)
        defer { try? guardFile.close() }
        guard flock(guardFile.fileDescriptor, LOCK_EX | LOCK_NB) == 0 || acquireLock(guardFile) else {
            throw fileError()
        }
        return try perform(folder.appendingPathComponent("journal.json"))
    }

    private static func acquireLock(_ file: FileHandle) -> Bool {
        for _ in 0..<15 where errno == EWOULDBLOCK || errno == EINTR {
            usleep(20_000)
            if flock(file.fileDescriptor, LOCK_EX | LOCK_NB) == 0 { return true }
        }
        return false
    }

    private static func privateFile(_ url: URL, flags: Int32) throws -> FileHandle {
        let descriptor = open(url.path, flags | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { throw fileError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_nlink == 1 else {
            throw POSIXError(.EACCES)
        }
        return handle
    }

    private static func read(_ url: URL) throws -> [TraceEvent] {
        let handle: FileHandle
        do { handle = try privateFile(url, flags: O_RDONLY) }
        catch let error as POSIXError where error.code == .ENOENT { return [] }
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
            guard chunk.count <= maxLog - data.count else { throw POSIXError(.EFBIG) }
            data.append(chunk)
        }
        return try JSONDecoder().decode([TraceEvent].self, from: data)
    }

    private static func write(_ data: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let handle = try privateFile(temporary, flags: O_WRONLY | O_CREAT | O_EXCL)
        defer {
            try? handle.close()
            _ = unlink(temporary.path)
        }
        try handle.write(contentsOf: data)
        guard rename(temporary.path, url.path) == 0 else { throw fileError() }
    }

    private static func fileError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
