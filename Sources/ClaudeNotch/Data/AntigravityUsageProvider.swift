import Foundation
import Security

struct AntigravityUsageProvider: AIUsageProvider {
    let id: AIProviderID = .antigravity
    private let timeout: TimeInterval = 8

    func isAvailable() async -> Bool {
        cliCredential() != nil || processInfo() != nil
    }

    func fetchUsage() async -> ProviderUsageSnapshot {
        let credential = cliCredential()
        if let credential {
            do {
                return try await fetchCLISnapshot(credential: credential)
            } catch {
                if processInfo() == nil {
                    return unavailable(.offline, "Quotas do Antigravity indisponiveis")
                }
            }
        }
        guard let process = processInfo() else {
            return unavailable(.noToken, "Faça login no Antigravity CLI")
        }
        do {
            let ports = try listeningPorts(pid: process.pid)
            let data = try await fetchQuota(
                ports: ports,
                csrfToken: process.csrfToken,
                extensionPort: process.extensionPort
            )
            return try Self.parseResponse(data)
        } catch {
            return unavailable(.offline, "Antigravity local indisponivel")
        }
    }

    private struct CLICredential: Decodable {
        struct Token: Decodable {
            let accessToken: String
            let refreshToken: String?
            let expiry: String?

            enum CodingKeys: String, CodingKey {
                case accessToken = "access_token"
                case refreshToken = "refresh_token"
                case expiry
            }
        }

        let token: Token
    }

    private func cliCredential() -> CLICredential? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "gemini",
            kSecAttrAccount as String: "antigravity",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let stored: Data
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data {
            stored = data
        } else if let value = try? run("/usr/bin/security", [
            "find-generic-password", "-a", "antigravity", "-s", "gemini", "-w"
        ]) {
            stored = Data(value.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        } else {
            return nil
        }
        guard var encoded = String(data: stored, encoding: .utf8) else { return nil }
        let prefix = "go-keyring-base64:"
        if encoded.hasPrefix(prefix) {
            encoded.removeFirst(prefix.count)
            guard let decoded = Data(base64Encoded: encoded) else { return nil }
            return try? JSONDecoder().decode(CLICredential.self, from: decoded)
        }
        return try? JSONDecoder().decode(CLICredential.self, from: stored)
    }

    private func fetchCLISnapshot(credential: CLICredential) async throws -> ProviderUsageSnapshot {
        var accessToken = credential.token.accessToken
        if let expiry = credential.token.expiry.flatMap(Self.parseDate),
           expiry.timeIntervalSinceNow < 60,
           let refreshToken = credential.token.refreshToken {
            accessToken = try await refreshAccessToken(refreshToken)
        }
        do {
            return try Self.parseCloudCodeResponse(try await fetchCloudCodeData(accessToken: accessToken))
        } catch AntigravityError.httpStatus(401) {
            guard let refreshToken = credential.token.refreshToken else { throw AntigravityError.noResponse }
            accessToken = try await refreshAccessToken(refreshToken)
            return try Self.parseCloudCodeResponse(try await fetchCloudCodeData(accessToken: accessToken))
        }
    }

    private func fetchCloudCodeData(accessToken: String) async throws -> Data {
        guard let url = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels") else {
            throw AntigravityError.noResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("antigravity/1.11.3 Darwin/arm64", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data("{}".utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AntigravityError.noResponse }
        guard http.statusCode == 200 else { throw AntigravityError.httpStatus(http.statusCode) }
        return data
    }

    private func refreshAccessToken(_ refreshToken: String) async throws -> String {
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else {
            throw AntigravityError.noResponse
        }
        var components = URLComponents()
        // Installed-app OAuth identifiers are public protocol metadata (the same client used
        // by Antigravity); user credentials remain exclusively in Keychain/in memory.
        components.queryItems = [
            URLQueryItem(name: "client_id", value: "1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com"),
            URLQueryItem(name: "client_secret", value: "GOCSPX-REMOVIDO"),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = components.percentEncodedQuery?.data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let token = try JSONDecoder().decode(TokenRefreshResponse.self, from: data).accessToken.nilIfEmpty else {
            throw AntigravityError.noResponse
        }
        return token
    }

    private struct RunningProcess {
        let pid: Int
        let csrfToken: String
        let extensionPort: Int?
    }

    private func processInfo() -> RunningProcess? {
        guard let output = try? run("/usr/bin/pgrep", ["-lf", "language_server"]) else { return nil }
        for line in output.split(whereSeparator: \.isNewline).map(String.init) {
            let lower = line.lowercased()
            guard lower.contains("language_server"),
                  lower.contains("antigravity"),
                  let pid = Int(line.split(separator: " ", maxSplits: 1).first ?? ""),
                  let csrf = flag("--csrf_token", in: line) else { continue }
            return RunningProcess(
                pid: pid,
                csrfToken: csrf,
                extensionPort: flag("--extension_server_port", in: line).flatMap(Int.init)
            )
        }
        return nil
    }

    private func flag(_ name: String, in command: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        guard let regex = try? NSRegularExpression(pattern: "\(escaped)[=\\s]+([^\\s]+)", options: .caseInsensitive),
              let match = regex.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)),
              let range = Range(match.range(at: 1), in: command) else { return nil }
        return String(command[range])
    }

    private func listeningPorts(pid: Int) throws -> [Int] {
        let output = try run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-a", "-p", String(pid)])
        let regex = try NSRegularExpression(pattern: #":(\d+)\s+\(LISTEN\)"#)
        let range = NSRange(output.startIndex..., in: output)
        var ports = Set<Int>()
        regex.enumerateMatches(in: output, range: range) { match, _, _ in
            guard let match, let valueRange = Range(match.range(at: 1), in: output),
                  let value = Int(output[valueRange]) else { return }
            ports.insert(value)
        }
        guard !ports.isEmpty else { throw AntigravityError.noPorts }
        return ports.sorted()
    }

    private func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        let semaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in semaphore.signal() }
        try process.run()
        guard semaphore.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            throw AntigravityError.timeout
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self)
    }

    private func fetchQuota(ports: [Int], csrfToken: String, extensionPort: Int?) async throws -> Data {
        let paths = [
            "/exa.language_server_pb.LanguageServerService/GetUserStatus",
            "/exa.language_server_pb.LanguageServerService/GetCommandModelConfigs"
        ]
        for port in ports {
            for path in paths {
                if let data = try? await request(scheme: "https", port: port, path: path, csrfToken: csrfToken) {
                    return data
                }
            }
        }
        if let extensionPort {
            for path in paths {
                if let data = try? await request(scheme: "http", port: extensionPort, path: path, csrfToken: csrfToken) {
                    return data
                }
            }
        }
        throw AntigravityError.noResponse
    }

    private func request(scheme: String, port: Int, path: String, csrfToken: String) async throws -> Data {
        guard let url = URL(string: "\(scheme)://127.0.0.1:\(port)\(path)") else {
            throw AntigravityError.noResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "metadata": [
                "ideName": "antigravity",
                "extensionName": "antigravity",
                "ideVersion": "unknown",
                "locale": "en"
            ]
        ])
        let delegate = LocalhostTrustDelegate()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw AntigravityError.noResponse
        }
        return data
    }

    static func parseResponse(_ data: Data) throws -> ProviderUsageSnapshot {
        let decoder = JSONDecoder()
        let status = try? decoder.decode(UserStatusResponse.self, from: data)
        let command = try? decoder.decode(CommandModelResponse.self, from: data)
        let configs = status?.userStatus?.cascadeModelConfigData?.clientModelConfigs
            ?? command?.clientModelConfigs
            ?? []
        let quotas = configs.compactMap { config -> ProviderQuota? in
            guard let info = config.quotaInfo,
                  let remainingFraction = info.remainingFraction else { return nil }
            let remaining = min(1, max(0, remainingFraction))
            return ProviderQuota(
                id: config.modelOrAlias?.model ?? config.label,
                label: humanizeQuotaLabel(config.label),
                utilizationPct: Int(((1 - remaining) * 100).rounded()),
                resetsAt: info.resetTime.flatMap(Self.parseDate)
            )
        }
        guard !quotas.isEmpty else { throw AntigravityError.invalidResponse }
        return ProviderUsageSnapshot(
            id: .antigravity,
            planLabel: status?.userStatus?.planStatus?.planInfo?.planName ?? "",
            accountLabel: status?.userStatus?.email,
            quotas: quotas,
            state: .ok,
            stale: nil,
            fetchedAt: Date()
        )
    }

    static func parseCloudCodeResponse(_ data: Data) throws -> ProviderUsageSnapshot {
        let response = try JSONDecoder().decode(CloudCodeResponse.self, from: data)
        let quotas = response.models.compactMap { name, info -> ProviderQuota? in
            guard let remainingFraction = info.quotaInfo?.remainingFraction else { return nil }
            let remaining = min(1, max(0, remainingFraction))
            return ProviderQuota(
                id: name,
                label: humanizeQuotaLabel(name),
                utilizationPct: Int(((1 - remaining) * 100).rounded()),
                resetsAt: info.quotaInfo?.resetTime.flatMap(Self.parseDate)
            )
        }.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
        guard !quotas.isEmpty else { throw AntigravityError.invalidResponse }
        return ProviderUsageSnapshot(
            id: .antigravity,
            planLabel: "Antigravity",
            accountLabel: nil,
            quotas: quotas,
            state: .ok,
            stale: nil,
            fetchedAt: Date()
        )
    }

    private static func parseDate(_ value: String) -> Date? {
        parseISO8601(value) ?? Double(value).map(Date.init(timeIntervalSince1970:))
    }

    private func unavailable(_ state: UsageState, _ reason: String) -> ProviderUsageSnapshot {
        ProviderUsageSnapshot(id: id, planLabel: "", accountLabel: nil, quotas: [], state: state, stale: reason, fetchedAt: nil)
    }
}

private struct TokenRefreshResponse: Decodable {
    let accessToken: String

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
    }
}

private struct CloudCodeResponse: Decodable {
    let models: [String: CloudCodeModel]
}

private struct CloudCodeModel: Decodable {
    let quotaInfo: AntigravityQuotaInfo?
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

private final class LocalhostTrustDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.host == "127.0.0.1",
              challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

private enum AntigravityError: Error {
    case timeout
    case noPorts
    case noResponse
    case invalidResponse
    case httpStatus(Int)
}

private struct UserStatusResponse: Decodable {
    let userStatus: AntigravityUserStatus?
}

private struct AntigravityUserStatus: Decodable {
    let email: String?
    let cascadeModelConfigData: AntigravityModelConfigData?
    let planStatus: AntigravityPlanStatus?
}

private struct AntigravityPlanStatus: Decodable {
    let planInfo: AntigravityPlanInfo?
}

private struct AntigravityPlanInfo: Decodable {
    let planName: String?
}

private struct AntigravityModelConfigData: Decodable {
    let clientModelConfigs: [AntigravityModelConfig]?
}

private struct CommandModelResponse: Decodable {
    let clientModelConfigs: [AntigravityModelConfig]?
}

private struct AntigravityModelConfig: Decodable {
    let label: String
    let modelOrAlias: AntigravityModelAlias?
    let quotaInfo: AntigravityQuotaInfo?
}

private struct AntigravityModelAlias: Decodable {
    let model: String
}

private struct AntigravityQuotaInfo: Decodable {
    let remainingFraction: Double?
    let resetTime: String?
}
