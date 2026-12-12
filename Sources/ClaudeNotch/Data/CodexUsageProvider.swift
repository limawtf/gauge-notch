import Foundation

struct CodexUsageProvider: AIUsageProvider {
    let id: AIProviderID = .codex

    func isAvailable() async -> Bool {
        executableURL() != nil
    }

    func fetchUsage() async -> ProviderUsageSnapshot {
        guard let executable = executableURL() else {
            return unavailable(.noToken, reason: "Codex CLI nao instalado")
        }

        do {
            let response = try await Task.detached(priority: .utility) {
                try fetchRateLimits(executable: executable)
            }.value
            return map(response)
        } catch {
            return unavailable(.offline, reason: "Codex indisponivel")
        }
    }

    private func unavailable(_ state: UsageState, reason: String) -> ProviderUsageSnapshot {
        ProviderUsageSnapshot(id: id, planLabel: "", accountLabel: nil, quotas: [], state: state, stale: reason, fetchedAt: nil)
    }

    private func executableURL() -> URL? {
        BinaryLocator.find("codex")
    }

    /// Erro JSON-RPC do app-server (ex. 401 token_expired, "refresh token was already
    /// used") vira estado de login, nao "sem limites ainda". Livre pra testar.
    static func classifyError(_ response: [String: Any]) -> (state: UsageState, reason: String)? {
        guard let error = response["error"] as? [String: Any] else { return nil }
        let message = (error["message"] as? String) ?? ""
        let lower = message.lowercased()
        let loginMarkers = ["401", "token_expired", "unauthorized", "sign in again", "log out and sign in", "refresh token"]
        if loginMarkers.contains(where: lower.contains) {
            return (.expired, "Login do Codex expirou, rode codex login")
        }
        let short = message.split(separator: "\n").first.map(String.init) ?? ""
        return (.offline, short.isEmpty ? "Codex indisponivel" : "Codex: " + String(short.prefix(60)))
    }

    private func map(_ response: [String: Any]) -> ProviderUsageSnapshot {
        if let failure = Self.classifyError(response) {
            return unavailable(failure.state, reason: failure.reason)
        }
        let result = response["result"] as? [String: Any]
        let limits = result?["rateLimits"] as? [String: Any]
        var quotas: [ProviderQuota] = []

        func append(_ key: String, fallbackID: String, fallbackLabel: String) {
            guard let node = limits?[key] as? [String: Any],
                  let used = number(node["usedPercent"]) else { return }
            let reset = number(node["resetsAt"]).map { Date(timeIntervalSince1970: $0) }
            let durationMinutes = number(node["windowDurationMins"])
            let identity: (String, String)
            if let durationMinutes, durationMinutes >= 7 * 24 * 60 - 60 {
                identity = ("weekly", "Semanal")
            } else if let durationMinutes, durationMinutes <= 6 * 60 {
                identity = ("session", "5h (sessao)")
            } else {
                identity = (fallbackID, fallbackLabel)
            }
            quotas.append(ProviderQuota(
                id: identity.0,
                label: identity.1,
                utilizationPct: Int(min(100, max(0, used)).rounded()),
                resetsAt: reset
            ))
        }

        append("primary", fallbackID: "session", fallbackLabel: "5h (sessao)")
        append("secondary", fallbackID: "weekly", fallbackLabel: "Semanal")
        let plan = (limits?["planType"] as? String)?.capitalized ?? ""
        return ProviderUsageSnapshot(
            id: id, planLabel: plan, accountLabel: nil, quotas: quotas,
            state: quotas.isEmpty ? .offline : .ok,
            stale: quotas.isEmpty ? "sem limites ainda" : nil,
            fetchedAt: quotas.isEmpty ? nil : Date()
        )
    }

    private func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? NSNumber { return value.doubleValue }
        return nil
    }

    private func fetchRateLimits(executable: URL) throws -> [String: Any] {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-s", "read-only", "-a", "never", "app-server"]
        process.environment = BinaryLocator.augmentedEnvironment()

        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()

        defer {
            input.fileHandleForWriting.closeFile()
            if process.isRunning { process.terminate() }
        }

        func send(_ payload: [String: Any]) throws {
            var data = try JSONSerialization.data(withJSONObject: payload)
            data.append(0x0A)
            try input.fileHandleForWriting.write(contentsOf: data)
        }

        try send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "gauge", "version": "1.0.0"]]])
        try send(["method": "initialized", "params": [:]])
        try send(["id": 2, "method": "account/rateLimits/read", "params": [:]])

        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var buffer = Data()
        var rateLimitsResponse: [String: Any]?
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                semaphore.signal()
                return
            }
            lock.lock()
            defer { lock.unlock() }
            buffer.append(chunk)
            while let newline = buffer.firstRange(of: Data([0x0A])) {
                let line = buffer[..<newline.lowerBound]
                buffer.removeSubrange(...newline.lowerBound)
                guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      (json["id"] as? Int) == 2 else { continue }
                rateLimitsResponse = json
                semaphore.signal()
                return
            }
        }
        let completed = semaphore.wait(timeout: .now() + 8) == .success
        output.fileHandleForReading.readabilityHandler = nil
        lock.lock()
        defer { lock.unlock() }
        if completed, let rateLimitsResponse { return rateLimitsResponse }
        throw ProviderError.invalidResponse
    }
}

enum ProviderError: Error {
    case invalidResponse
}

enum BinaryLocator {
    static func find(_ name: String) -> URL? {
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            NSHomeDirectory() + "/.local/bin/\(name)",
            NSHomeDirectory() + "/.grok/bin/\(name)",
            NSHomeDirectory() + "/.bun/bin/\(name)",
            NSHomeDirectory() + "/.npm-global/bin/\(name)"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    static func augmentedEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let extra = [
            "/opt/homebrew/bin", "/usr/local/bin",
            NSHomeDirectory() + "/.local/bin",
            NSHomeDirectory() + "/.grok/bin",
            NSHomeDirectory() + "/.bun/bin"
        ]
        environment["PATH"] = (extra + [environment["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
        return environment
    }
}
