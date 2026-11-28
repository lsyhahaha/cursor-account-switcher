import Foundation

struct QuotaSnapshot: Sendable {
    let plan: String?
    let pools: [QuotaPool]
    let fetchedAt: Date
    let issue: QuotaIssue?
}

struct QuotaPool: Identifiable, Sendable {
    let id: String
    let title: String
    let remaining: Double
    let resetAt: Date?
}

enum QuotaIssue: Sendable {
    case reauthorize
    case unavailable
    case unsupported
}

enum QuotaClient {
    private struct PlanResponse: Decodable, Sendable {
        struct Info: Decodable, Sendable {
            let planName: String?
        }

        let planInfo: Info?
    }

    private struct PeriodResponse: Decodable, Sendable {
        struct Usage: Decodable, Sendable {
            let totalPercentUsed: FlexibleNumber?
            let autoPercentUsed: FlexibleNumber?
            let apiPercentUsed: FlexibleNumber?
        }

        struct SpendLimit: Decodable, Sendable {
            let limitType: String?
        }

        let billingCycleEnd: FlexibleNumber?
        let planUsage: Usage?
        let spendLimitUsage: SpendLimit?
    }

    private struct WeeklyResponse: Decodable, Sendable {
        let isUnified: Bool?
        let cursorPlanName: String?
        let usagePercent: FlexibleNumber?
        let nextResetTimestampUtc: String?
    }

    private struct FlexibleNumber: Decodable, Sendable {
        let value: Double?

        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            value = (try? field.decode(Double.self))
                ?? (try? field.decode(String.self)).flatMap(Double.init)
        }
    }

    private enum RequestError: Error {
        case unauthorized, unavailable
    }

    static func fetch(_ account: BrowserLogin.Account) async -> QuotaSnapshot {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        async let planResponse = request(PlanResponse.self, "GetPlanInfo",
                                         token: account.accessToken, session: session)
        async let periodResponse = request(PeriodResponse.self, "GetCurrentPeriodUsage",
                                           token: account.accessToken, session: session)
        async let weeklyResponse = request(WeeklyResponse.self, "GetSandUsageStatus",
                                           token: account.accessToken, session: session)
        let (plan, period, weekly) = await (planResponse, periodResponse, weeklyResponse)
        let fetchedAt = Date()
        let isUnified = (try? weekly.get().isUnified) == true
        let name = isUnified ? planName((try? weekly.get().cursorPlanName) ?? (try? plan.get().planInfo?.planName))
            : planName(try? plan.get().planInfo?.planName)

        if isUnified, let weekly = try? weekly.get(),
           let resetAt = isoDate(weekly.nextResetTimestampUtc), resetAt > fetchedAt,
           let pool = pool("weekly", "每周包含用量", weekly.usagePercent?.value, resetAt) {
            return QuotaSnapshot(plan: name, pools: [pool], fetchedAt: fetchedAt, issue: nil)
        }

        if !isUnified, case .success(let period) = period,
           let resetAt = resetDate(period.billingCycleEnd?.value), resetAt > fetchedAt,
           let usage = period.planUsage {
            let planType = name?.lowercased()
            let isTeam = period.spendLimitUsage?.limitType?.lowercased() == "team"
                || planType == "team" || planType == "teams" || planType == "enterprise"
            let modelPools = [
                pool("cursor", "Cursor 模型", usage.autoPercentUsed?.value, resetAt),
                pool("other", "其他模型", usage.apiPercentUsed?.value, resetAt)
            ].compactMap { $0 }
            let included = pool("included", "本周期包含用量", usage.totalPercentUsed?.value, resetAt)
            let pools = isTeam || included == nil ? modelPools : [included].compactMap { $0 } + modelPools
            if !pools.isEmpty {
                return QuotaSnapshot(plan: name, pools: pools, fetchedAt: fetchedAt, issue: nil)
            }
        }

        let issue: QuotaIssue
        switch period {
        case .failure(.unauthorized): issue = .reauthorize
        case .failure(.unavailable): issue = .unavailable
        case .success: issue = .unsupported
        }

        return QuotaSnapshot(plan: name, pools: [], fetchedAt: fetchedAt, issue: issue)
    }

    private static func request<T: Decodable & Sendable>(
        _ type: T.Type, _ method: String, token: String, session: URLSession
    ) async -> Result<T, RequestError> {
        let url = URL(string: "https://api2.cursor.sh/aiserver.v1.DashboardService/" + method)!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (body, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { return .failure(.unavailable) }
            switch response.statusCode {
            case 401: return .failure(.unauthorized)
            case 200: return .success(try JSONDecoder().decode(type, from: body))
            default: return .failure(.unavailable)
            }
        } catch {
            return .failure(.unavailable)
        }
    }

    private static func planName(_ raw: String?) -> String? {
        guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return nil
        }
        return name
    }

    private static func pool(_ id: String, _ title: String, _ used: Double?, _ resetAt: Date?) -> QuotaPool? {
        guard let used, used.isFinite, used >= 0 else { return nil }
        return QuotaPool(id: id, title: title, remaining: max(0, 100 - used), resetAt: resetAt)
    }

    private static func resetDate(_ raw: Double?) -> Date? {
        guard let raw, raw.isFinite, raw > 0 else { return nil }
        return Date(timeIntervalSince1970: raw > 10_000_000_000 ? raw / 1000 : raw)
    }

    private static func isoDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
    }
}
