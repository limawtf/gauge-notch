import Foundation

struct KimiCredential: Equatable {
    var accessToken: String
    let refreshToken: String?
    let expiresAt: Date?

    var isExpired: Bool {
        guard let expiresAt else { return false }
        return expiresAt <= Date()
    }
}

/// Kimi Code (api.kimi.ai/.com): o CLI grava OAuth em ~/.kimi-code/credentials/*.json e
/// mede quota em `GET {base_url}/usages` (mesma chamada do `/usage` do CLI). base_url e
/// vem do ~/.kimi-code/config.toml. So LE o access_token (dura 15 min): o refresh do Kimi
/// rotaciona e quem persiste o par novo (com lock) e o CLI, entao renovar aqui queimava o
/// refresh_token dele.
struct KimiUsageProvider: AIUsageProvider {
    let id: AIProviderID = .kimi
    private let timeout: TimeInterval = 8
    private let credentialsDir: URL
    private let configURL: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.credentialsDir = home.appendingPathComponent(".kimi-code/credentials")
        self.configURL = home.appendingPathComponent(".kimi-code/config.toml")
    }

    func isAvailable() async -> Bool {
        credential() != nil || BinaryLocator.find("kimi") != nil
    }

    func fetchUsage() async -> ProviderUsageSnapshot {
        guard let cred = credential() else {
            return unavailable(.noToken, "Faca login no Kimi CLI")
        }
        // Token de 15 min vencido so por tempo = CLI parado, nao login perdido: `.offline`
        // (fora da faixa, painel mantem o ultimo valor como cached). Cinza so no 401/403.
        if cred.isExpired {
            return unavailable(.offline, "Kimi parado, abra o kimi pra atualizar")
        }
        do {
            return try await loadSnapshot(token: cred.accessToken)
        } catch KimiError.httpStatus(let code) where code == 401 || code == 403 {
            return unavailable(.expired, "Token expirado, abra o kimi (ou /login)")
        } catch {
            return unavailable(.offline, "Kimi indisponivel")
        }
    }

    private func loadSnapshot(token: String) async throws -> ProviderUsageSnapshot {
        let data = try await get(usageURL(), token: token)
        return try Self.parseUsages(data, fetchedAt: Date())
    }

    // MARK: - Config (config.toml)

    private func usageURL() -> URL {
        URL(string: "\(configuredBaseURL())/usages") ?? URL(string: "https://api.kimi.com/coding/v1/usages")!
    }

    /// Primeira `base_url` do config.toml e a do provider principal (search/fetch vem depois
    /// e compartilham o mesmo host). Sem config, cai no default global do CLI.
    private func configuredBaseURL() -> String {
        configuredValue("base_url") ?? "https://api.kimi.com/coding/v1"
    }


    /// Extrai so o valor entre aspas de `chave = "valor"`: casa a chave exata (nao prefixo
    /// como `base_url_extra`) e ignora comentario inline (`"..." # nota`).
    private func configuredValue(_ key: String) -> String? {
        guard let text = try? String(contentsOf: configURL, encoding: .utf8),
              let pattern = try? NSRegularExpression(pattern: "^\\s*\(key)\\s*=\\s*\"([^\"]+)\"", options: .anchorsMatchLines) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = pattern.firstMatch(in: text, range: range),
              let valueRange = Range(match.range(at: 1), in: text) else { return nil }
        let value = String(text[valueRange])
        guard value.hasPrefix("https://") else { return nil }
        return value.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
    }

    // MARK: - Credential file

    private func credential() -> KimiCredential? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: credentialsDir, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return nil }
        let candidates = files.filter { $0.pathExtension == "json" }
            .sorted { lhs, rhs in
                let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return l > r
            }
        for file in candidates {
            guard let data = try? Data(contentsOf: file),
                  let cred = Self.parseCredential(data) else { continue }
            return cred
        }
        return nil
    }

    static func parseCredential(_ data: Data) -> KimiCredential? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = (root["access_token"] as? String)?.nilIfEmpty else { return nil }
        var expiresAt: Date?
        if let seconds = (root["expires_at"] as? NSNumber)?.doubleValue {
            expiresAt = Date(timeIntervalSince1970: seconds)
        }
        return KimiCredential(
            accessToken: token,
            refreshToken: (root["refresh_token"] as? String)?.nilIfEmpty,
            expiresAt: expiresAt
        )
    }

    // MARK: - Parsing (testavel)

    /// Payload do `/usages`: `usages.limit_5h / limit_7d / limit_month_code / limit_month_total`
    /// com `used_ratio` (0-1) e `reset_time`; plano novo nao tem `limit_7d`. `boosterWallet`
    /// e o saldo "Extra Usage" (amount/amountLeft em centavos de ponto fixo).
    static func parseUsages(_ data: Data, fetchedAt: Date?) throws -> ProviderUsageSnapshot {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw KimiError.invalidResponse
        }
        var quotas: [ProviderQuota] = []
        if let usages = root["usages"] as? [String: Any] {
            let entries: [(key: String, id: String, label: String)] = [
                ("limit_5h", "5h", "5h (sessao)"),
                ("limit_7d", "weekly", "Semanal"),
                ("limit_month_code", "month-code", "Mensal Code"),
                ("limit_month_total", "month-total", "Mensal Total")
            ]
            for entry in entries {
                guard let raw = usages[entry.key] as? [String: Any],
                      let ratio = ratioValue(raw["used_ratio"]) else { continue }
                quotas.append(ProviderQuota(
                    id: entry.id,
                    label: entry.label,
                    utilizationPct: Int(min(100, max(0, ratio * 100)).rounded()),
                    resetsAt: parseISO8601(raw["reset_time"] as? String)
                ))
            }
        }
        if let wallet = root["boosterWallet"] as? [String: Any],
           let balance = wallet["balance"] as? [String: Any],
           let total = intValue(balance["amount"]), total > 0 {
            let left = intValue(balance["amountLeft"]) ?? 0
            let usedPct = Int(min(100, max(0, (1 - Double(left) / Double(total)) * 100)).rounded())
            quotas.append(ProviderQuota(id: "extra", label: "Extra Usage", utilizationPct: usedPct, resetsAt: nil))
        }
        return ProviderUsageSnapshot(
            id: .kimi,
            planLabel: "Kimi Code",
            accountLabel: nil,
            quotas: quotas,
            state: .ok,
            stale: nil,
            fetchedAt: fetchedAt
        )
    }

    private static func ratioValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String, let parsed = Double(string) { return parsed }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String, let parsed = Int(string) { return parsed }
        return nil
    }

    // MARK: - HTTP

    private func get(_ url: URL, token: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw KimiError.noResponse }
        guard http.statusCode == 200 else { throw KimiError.httpStatus(http.statusCode) }
        return data
    }

    private func unavailable(_ state: UsageState, _ reason: String) -> ProviderUsageSnapshot {
        ProviderUsageSnapshot(id: id, planLabel: "", accountLabel: nil, quotas: [], state: state, stale: reason, fetchedAt: nil)
    }
}

private enum KimiError: Error {
    case noResponse
    case httpStatus(Int)
    case invalidResponse
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
