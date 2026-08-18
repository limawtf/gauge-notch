import Foundation

struct GeminiUsageProvider: AIUsageProvider {
    let id: AIProviderID = .gemini
    private static let credentialsURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".gemini/oauth_creds.json")
    private static let quotaURL = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota")!

    func isAvailable() async -> Bool {
        FileManager.default.fileExists(atPath: Self.credentialsURL.path)
    }

    func fetchUsage() async -> ProviderUsageSnapshot {
        guard let token = readAccessToken() else {
            return snapshot(state: .noToken, stale: "Faca login no Gemini CLI")
        }
        do {
            var request = URLRequest(url: Self.quotaURL)
            request.httpMethod = "POST"
            request.timeoutInterval = 10
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{}".utf8)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return snapshot(state: .offline, stale: "Gemini offline")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return snapshot(state: .expired, stale: "Abra o Gemini CLI para renovar o login")
            }
            guard http.statusCode == 200 else {
                return snapshot(state: .offline, stale: "Gemini HTTP \(http.statusCode)")
            }
            return try decode(data)
        } catch {
            return snapshot(state: .offline, stale: "Gemini offline")
        }
    }

    private func readAccessToken() -> String? {
        guard let data = try? Data(contentsOf: Self.credentialsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["access_token"] as? String, !token.isEmpty else { return nil }
        return token
    }

    private func decode(_ data: Data) throws -> ProviderUsageSnapshot {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let buckets = json["buckets"] as? [[String: Any]] else { throw ProviderError.invalidResponse }
        var byModel: [String: ProviderQuota] = [:]
        for bucket in buckets {
            guard let model = bucket["modelId"] as? String,
                  let remaining = number(bucket["remainingFraction"]) else { continue }
            let utilization = Int(min(100, max(0, (1 - remaining) * 100)).rounded())
            let reset = (bucket["resetTime"] as? String).flatMap(parseISO8601)
            let label = friendlyModelName(model)
            let quota = ProviderQuota(id: model, label: label, utilizationPct: utilization, resetsAt: reset)
            if byModel[label].map({ quota.utilizationPct > $0.utilizationPct }) ?? true {
                byModel[label] = quota
            }
        }
        return ProviderUsageSnapshot(
            id: id, planLabel: "", accountLabel: nil,
            quotas: byModel.values.sorted { $0.label < $1.label }, state: .ok,
            stale: nil, fetchedAt: Date()
        )
    }

    private func snapshot(state: UsageState, stale: String) -> ProviderUsageSnapshot {
        ProviderUsageSnapshot(id: id, planLabel: "", accountLabel: nil, quotas: [], state: state, stale: stale, fetchedAt: nil)
    }

    private func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? NSNumber { return value.doubleValue }
        return nil
    }

    private func friendlyModelName(_ id: String) -> String {
        id.replacingOccurrences(of: "models/", with: "")
            .replacingOccurrences(of: "gemini-", with: "Gemini ")
            .replacingOccurrences(of: "-", with: " ")
            .capitalized
    }
}
