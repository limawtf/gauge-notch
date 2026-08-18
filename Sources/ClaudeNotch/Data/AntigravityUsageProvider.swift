import Foundation

struct AntigravityUsageProvider: AIUsageProvider {
    let id: AIProviderID = .antigravity
    private let timeout: TimeInterval = 8

    func isAvailable() async -> Bool {
        processInfo() != nil
    }

    func fetchUsage() async -> ProviderUsageSnapshot {
        guard let process = processInfo() else {
            return unavailable(.noToken, "Abra o Antigravity para ver as quotas")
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
                label: config.label,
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

    private static func parseDate(_ value: String) -> Date? {
        parseISO8601(value) ?? Double(value).map(Date.init(timeIntervalSince1970:))
    }

    private func unavailable(_ state: UsageState, _ reason: String) -> ProviderUsageSnapshot {
        ProviderUsageSnapshot(id: id, planLabel: "", accountLabel: nil, quotas: [], state: state, stale: reason, fetchedAt: nil)
    }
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
