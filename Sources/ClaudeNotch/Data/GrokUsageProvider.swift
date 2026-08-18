import Foundation

struct GrokCredential: Equatable {
    var accessToken: String
    let refreshToken: String?
    let email: String?
    let clientID: String?
    let expiresAt: Date?

    var isExpiringSoon: Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSinceNow < 60
    }
}

struct GrokUsageProvider: AIUsageProvider {
    let id: AIProviderID = .grok
    private let timeout: TimeInterval = 8
    private let authURL: URL
    /// Mesmo endpoint do Grok CLI / ClaudeBar: sem `format=credits` so vem cota em dolar
    /// (SuperGrok chega zerada). Com o query, vem a janela semanal + produtos.
    private let billingURL = URL(string: "https://cli-chat-proxy.grok.com/v1/billing?format=credits")!
    private let userURL = URL(string: "https://cli-chat-proxy.grok.com/v1/user")!
    private let settingsURL = URL(string: "https://cli-chat-proxy.grok.com/v1/settings")!
    private let tokenURL = URL(string: "https://auth.x.ai/oauth2/token")!

    init(authURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok/auth.json")) {
        self.authURL = authURL
    }

    func isAvailable() async -> Bool {
        credential() != nil || BinaryLocator.find("grok") != nil
    }

    func fetchUsage() async -> ProviderUsageSnapshot {
        guard var cred = credential() else {
            return unavailable(.noToken, "Faca login no Grok CLI")
        }
        if cred.isExpiringSoon, let refresh = cred.refreshToken, let clientID = cred.clientID {
            if let refreshed = try? await refreshAccessToken(refresh, clientID: clientID) {
                cred.accessToken = refreshed
            }
        }
        do {
            return try await loadSnapshot(token: cred.accessToken, fallbackEmail: cred.email)
        } catch GrokError.httpStatus(let code) where code == 401 || code == 403 {
            if let refresh = cred.refreshToken, let clientID = cred.clientID,
               let refreshed = try? await refreshAccessToken(refresh, clientID: clientID),
               let snapshot = try? await loadSnapshot(token: refreshed, fallbackEmail: cred.email) {
                return snapshot
            }
            return unavailable(.expired, "Token expirado, abra o Grok CLI")
        } catch {
            return unavailable(.offline, "Grok indisponivel")
        }
    }

    private func loadSnapshot(token: String, fallbackEmail: String?) async throws -> ProviderUsageSnapshot {
        async let billingData = get(billingURL, token: token)
        async let userData = optionalGet(userURL, token: token)
        async let settingsData = optionalGet(settingsURL, token: token)
        let billing = try await billingData
        let user = await userData.flatMap { try? JSONDecoder().decode(GrokUserResponse.self, from: $0) }
        let settings = await settingsData.flatMap { try? JSONDecoder().decode(GrokSettingsResponse.self, from: $0) }
        let plan = settings?.subscriptionTierDisplay?.nilIfEmpty
            ?? (user?.hasGrokCodeAccess == true ? "SuperGrok" : "Grok")
        return try Self.parseBilling(
            billing,
            email: user?.email ?? fallbackEmail,
            plan: plan
        )
    }

    static func parseAuthFile(_ data: Data) -> GrokCredential? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var best: GrokCredential?
        var bestExpiry = Date.distantPast
        for (key, value) in root {
            guard let entry = value as? [String: Any],
                  let token = (entry["key"] as? String)?.nilIfEmpty else { continue }
            let expires = parseISO8601(entry["expires_at"] as? String)
            let clientID = (entry["oidc_client_id"] as? String)?.nilIfEmpty
                ?? key.split(separator: ":").last.map(String.init)
            let cred = GrokCredential(
                accessToken: token,
                refreshToken: (entry["refresh_token"] as? String)?.nilIfEmpty,
                email: (entry["email"] as? String)?.nilIfEmpty,
                clientID: clientID,
                expiresAt: expires
            )
            let score = expires ?? Date.distantPast
            if best == nil || score > bestExpiry {
                best = cred
                bestExpiry = score
            }
        }
        return best
    }

    /// Aceita o payload `?format=credits` (ClaudeBar / Grok CLI) e o fallback em dolar.
    static func parseBilling(_ data: Data, email: String?, plan: String?) throws -> ProviderUsageSnapshot {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GrokError.invalidResponse
        }
        let config = (root["config"] as? [String: Any]) ?? root
        let period = config["currentPeriod"] as? [String: Any]
        let resetsAt = parseISO8601(period?["end"] as? String)
            ?? parseISO8601(config["billingPeriodEnd"] as? String)
        var quotas: [ProviderQuota] = []

        if let used = number(config["creditUsagePercent"]) {
            quotas.append(ProviderQuota(
                id: periodQuotaID(period?["type"] as? String),
                label: periodQuotaLabel(period?["type"] as? String),
                utilizationPct: clampPct(used),
                resetsAt: resetsAt
            ))
        }
        for product in (config["productUsage"] as? [[String: Any]]) ?? [] {
            guard let name = product["product"] as? String,
                  let used = number(product["usagePercent"]) else { continue }
            quotas.append(ProviderQuota(
                id: "product-\(name)",
                label: productDisplayName(name),
                utilizationPct: clampPct(used),
                resetsAt: resetsAt
            ))
        }
        if let cap = wrappedNumber(config["onDemandCap"]), cap > 0 {
            let used = wrappedNumber(config["onDemandUsed"]) ?? 0
            quotas.append(ProviderQuota(
                id: "ondemand",
                label: "On-demand",
                utilizationPct: clampPct(used / cap * 100),
                resetsAt: resetsAt
            ))
        }
        if quotas.isEmpty, let limit = wrappedNumber(config["monthlyLimit"]), limit > 0 {
            let used = wrappedNumber(config["used"]) ?? 0
            quotas.append(ProviderQuota(
                id: "monthly",
                label: "Mensal",
                utilizationPct: clampPct(used / limit * 100),
                resetsAt: resetsAt
            ))
        }

        let planLabel = plan?.nilIfEmpty ?? (quotas.isEmpty ? "SuperGrok" : "Grok")
        return ProviderUsageSnapshot(
            id: .grok,
            planLabel: planLabel,
            accountLabel: email,
            quotas: quotas,
            state: .ok,
            stale: nil,
            fetchedAt: Date()
        )
    }

    static func productDisplayName(_ raw: String) -> String {
        var name = raw
        if name.hasPrefix("Grok"), name.count > 4 {
            name = String(name.dropFirst(4))
        }
        var result = ""
        for character in name {
            if character.isUppercase, let last = result.last, last.isLowercase {
                result.append(" ")
            }
            result.append(character)
        }
        return result.isEmpty ? raw : result
    }

    static func periodQuotaID(_ type: String?) -> String {
        guard let type else { return "weekly" }
        if type.contains("MONTHLY") { return "monthly" }
        if type.contains("DAILY") { return "daily" }
        return "weekly"
    }

    static func periodQuotaLabel(_ type: String?) -> String {
        switch periodQuotaID(type) {
        case "monthly": return "Mensal"
        case "daily": return "Diario"
        default: return "Semanal"
        }
    }

    private static func clampPct(_ value: Double) -> Int {
        Int(min(100, max(0, value)).rounded())
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? NSNumber { return value.doubleValue }
        return nil
    }

    private static func wrappedNumber(_ value: Any?) -> Double? {
        number((value as? [String: Any])?["val"])
    }

    private func credential() -> GrokCredential? {
        guard let data = try? Data(contentsOf: authURL) else { return nil }
        return Self.parseAuthFile(data)
    }

    private func get(_ url: URL, token: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("xai-grok-cli", forHTTPHeaderField: "User-Agent")
        request.setValue("grok-shell", forHTTPHeaderField: "x-grok-client-identifier")
        request.setValue("1.0.5", forHTTPHeaderField: "x-grok-client-version")
        request.setValue("build", forHTTPHeaderField: "x-grok-client-mode")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GrokError.noResponse }
        guard http.statusCode == 200 else { throw GrokError.httpStatus(http.statusCode) }
        return data
    }

    private func optionalGet(_ url: URL, token: String) async -> Data? {
        try? await get(url, token: token)
    }

    private func refreshAccessToken(_ refreshToken: String, clientID: String) async throws -> String {
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": clientID
        ]
        request.httpBody = body
            .map { key, value in
                let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
                return "\(key)=\(encoded)"
            }
            .joined(separator: "&")
            .data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let token = (try? JSONDecoder().decode(GrokTokenRefreshResponse.self, from: data))?.accessToken.nilIfEmpty
        else {
            throw GrokError.noResponse
        }
        return token
    }

    private func unavailable(_ state: UsageState, _ reason: String) -> ProviderUsageSnapshot {
        ProviderUsageSnapshot(id: id, planLabel: "", accountLabel: nil, quotas: [], state: state, stale: reason, fetchedAt: nil)
    }
}

private enum GrokError: Error {
    case noResponse
    case httpStatus(Int)
    case invalidResponse
}

private struct GrokUserResponse: Decodable {
    let email: String?
    let hasGrokCodeAccess: Bool?
}

private struct GrokSettingsResponse: Decodable {
    let subscriptionTierDisplay: String?

    enum CodingKeys: String, CodingKey {
        case subscriptionTierDisplay = "subscription_tier_display"
    }
}

private struct GrokTokenRefreshResponse: Decodable {
    let accessToken: String

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
