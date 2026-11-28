import Foundation
import CoreFoundation

enum TraceSetup {
    private static let events = [
        "beforeSubmitPrompt", "afterAgentResponse", "postToolUse", "postToolUseFailure", "stop"
    ]

    static func install() throws {
        try update(installing: true)
    }

    static func remove() throws {
        try update(installing: false)
    }

    static func isInstalled() -> Bool {
        guard let command = captureCommand,
              let data = try? Data(contentsOf: hooksDirectory.appendingPathComponent("hooks.json")),
              let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let hooks = document["hooks"] as? [String: Any] else { return false }
        return events.allSatisfy { event in
            (hooks[event] as? [[String: Any]])?.contains { ($0["command"] as? String) == command } == true
        }
    }

    private static var hooksDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cursor", isDirectory: true)
    }

    private static var captureCommand: String? {
        Bundle.main.executableURL.map {
            "'" + $0.path.replacingOccurrences(of: "'", with: "'\\''") + "' --capture-account-hook"
        }
    }

    private static func update(installing: Bool) throws {
        guard let command = captureCommand else { throw SetupError.invalidLocation }
        let files = FileManager.default
        let directory = hooksDirectory
        let file = directory.appendingPathComponent("hooks.json")

        if let attributes = try existingAttributes(directory), attributes[.type] as? FileAttributeType != .typeDirectory {
            throw SetupError.unsafePath
        }
        let existing = try existingAttributes(file)
        var document: [String: Any] = ["version": 1, "hooks": [String: Any]()]
        if let existing {
            guard existing[.type] as? FileAttributeType == .typeRegular else { throw SetupError.unsafePath }
            let original = try Data(contentsOf: file)
            guard let parsed = (try? JSONSerialization.jsonObject(with: original)) as? [String: Any],
                  let version = parsed["version"] as? NSNumber,
                  CFGetTypeID(version) != CFBooleanGetTypeID(), version.doubleValue == 1
            else { throw SetupError.invalidSchema }
            document = parsed
        } else if !installing {
            return
        }

        guard var hooks = document["hooks"] as? [String: Any] else { throw SetupError.invalidSchema }
        var changed = false
        for event in events {
            let entries: [[String: Any]]
            if let raw = hooks[event] {
                guard let configured = raw as? [[String: Any]] else { throw SetupError.invalidSchema }
                entries = configured
            } else {
                entries = []
            }
            if installing {
                guard !entries.contains(where: { ($0["command"] as? String) == command }) else { continue }
                hooks[event] = entries + [["command": command]]
            } else {
                let remaining = entries.filter { ($0["command"] as? String) != command || $0.count != 1 }
                guard remaining.count != entries.count else { continue }
                if remaining.isEmpty { hooks.removeValue(forKey: event) }
                else { hooks[event] = remaining }
            }
            changed = true
        }
        guard changed else { return }

        document["hooks"] = hooks
        var encoded = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        encoded.append(0x0A)

        if try existingAttributes(directory) == nil {
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        try encoded.write(to: file, options: .atomic)
    }

    private static func existingAttributes(_ url: URL) throws -> [FileAttributeKey: Any]? {
        do { return try FileManager.default.attributesOfItem(atPath: url.path) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    private enum SetupError: LocalizedError {
        case invalidLocation, unsafePath, invalidSchema

        var errorDescription: String? {
            switch self {
            case .invalidLocation: "无法确定 Cursor 用户配置目录或记录程序位置。"
            case .unsafePath: "Cursor 用户配置目录或 hooks.json 不是普通目录或文件。"
            case .invalidSchema: "现有 .cursor/hooks.json 格式或版本不受支持，记录设置未修改。"
            }
        }
    }
}
