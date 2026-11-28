import AppKit
import CryptoKit
import Security

enum BrowserLogin {
    struct Account: Codable, Sendable {
        let id: String
        let email: String
        let accessToken: String
        let refreshToken: String
    }

    private struct Credentials: Decodable {
        let accessToken: String
        let refreshToken: String
        let authId: FlexibleID?
    }

    private struct Identity: Decodable {
        let email: String?
        let userEmail: String?
        let userId: FlexibleID?
        let id: FlexibleID?
    }

    private struct FlexibleID: Decodable {
        let value: String

        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            if let text = try? field.decode(String.self) {
                value = text
            } else {
                value = String(try field.decode(Int64.self))
            }
        }
    }

    private enum LoginError: LocalizedError {
        case randomFailed, browserFailed, expired, invalidResponse, missingIdentity
        case remote(String, Int), unexpectedFormat(String)

        var errorDescription: String? {
            switch self {
            case .randomFailed: "无法生成登录请求。"
            case .browserFailed: "无法打开默认浏览器。"
            case .expired: "网页登录已超时，请重新添加账号。"
            case .invalidResponse: "Cursor 未返回完整的登录信息。"
            case .missingIdentity: "授权已完成，但 Cursor 没有返回邮箱或账号 ID。"
            case .unexpectedFormat(let stage): "Cursor \(stage)返回了无法识别的数据格式。"
            case .remote(let stage, let status): "Cursor \(stage)返回 HTTP \(status)。"
            }
        }
    }

    @MainActor
    static func signIn(onAuthorized: () -> Void) async throws -> Account {
        var bytes = Data(count: 32)
        let status = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { throw LoginError.randomFailed }
        let verifier = base64URL(bytes)
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let uuid = UUID().uuidString.lowercased()
        let page = url(host: "cursor.com", path: "/loginDeepControl", parameters: [
            "challenge": challenge, "uuid": uuid, "mode": "login",
            "supportsSelectedTeamLogin": "true"
        ])
        guard NSWorkspace.shared.open(page) else { throw LoginError.browserFailed }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var poll = URLRequest(url: url(host: "api2.cursor.sh", path: "/auth/poll",
                                       parameters: ["uuid": uuid, "verifier": verifier]))
        poll.setValue("desktop", forHTTPHeaderField: "x-cursor-client-type")
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(300))
        while clock.now < deadline {
            try Task.checkCancellation()
            let (data, response) = try await send(poll, using: session)
            if response == 200 {
                let credentials = try decode(Credentials.self, from: data, stage: "授权结果查询")
                guard !credentials.accessToken.isEmpty, !credentials.refreshToken.isEmpty else {
                    throw LoginError.invalidResponse
                }
                onAuthorized()
                return try await account(for: credentials, using: session)
            }
            guard response == 404 else { throw LoginError.remote("授权结果查询", response) }
            try await Task.sleep(for: .milliseconds(1500))
        }
        throw LoginError.expired
    }

    private static func account(for credentials: Credentials, using session: URLSession) async throws -> Account {
        var request = URLRequest(url: url(host: "api2.cursor.sh", path: "/aiserver.v1.DashboardService/GetMe"))
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await send(request, using: session)
        guard response == 200 else { throw LoginError.remote("邮箱查询", response) }
        let identity = try decode(Identity.self, from: data, stage: "邮箱查询")
        let email = [identity.email, identity.userEmail].compactMap { $0 }
            .first { $0.contains("@") && !$0.contains(where: \.isWhitespace) }
        let id = [identity.userId?.value, identity.id?.value, credentials.authId?.value].compactMap { $0 }.first { !$0.isEmpty }
        guard let email, let id else { throw LoginError.missingIdentity }
        return Account(id: id, email: email, accessToken: credentials.accessToken,
                       refreshToken: credentials.refreshToken)
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data, stage: String) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw LoginError.unexpectedFormat(stage)
        }
    }

    private static func send(_ request: URLRequest, using session: URLSession) async throws -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw LoginError.invalidResponse }
            return (data, http.statusCode)
        } catch let error as URLError {
            if Task.isCancelled { throw CancellationError() }
            // URLError can carry a request URL containing the PKCE verifier.
            throw URLError(error.code)
        }
    }

    private static func url(host: String, path: String, parameters: [String: String] = [:]) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        if !parameters.isEmpty {
            components.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return components.url!
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
