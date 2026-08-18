import Testing
@testable import ClaudeNotch

@Suite("Multi-provider usage")
struct MultiProviderUsageTests {
    private func provider(_ id: AIProviderID, pct: Int, state: UsageState = .ok) -> ProviderUsageSnapshot {
        ProviderUsageSnapshot(
            id: id,
            planLabel: "",
            accountLabel: nil,
            quotas: [ProviderQuota(id: "quota", label: "Quota", utilizationPct: pct, resetsAt: nil)],
            state: state,
            stale: nil,
            fetchedAt: nil
        )
    }

    @Test("faixa mostra todos os providers acima de zero na ordem canonica")
    func activeProviders() {
        let result = activeCompactProviders([
            provider(.antigravity, pct: 9),
            provider(.claude, pct: 20),
            provider(.codex, pct: 63)
        ])
        #expect(result.map(\.id) == [.claude, .codex, .antigravity])
    }

    @Test("faixa esconde zero, offline e stale")
    func inactiveProviders() {
        let result = activeCompactProviders([
            provider(.claude, pct: 0),
            provider(.codex, pct: 63, state: .offline),
            provider(.antigravity, pct: 0, state: .expired)
        ])
        #expect(result.isEmpty)
    }

    @Test("snapshot Claude vira quotas genericas sem perder modelos")
    func claudeAdapter() {
        let legacy = UsageSnapshot(
            fiveHour: Gauge(utilizationPct: 30, resetsAt: nil),
            sevenDay: Gauge(utilizationPct: 40, resetsAt: nil),
            opus: Gauge(utilizationPct: 10, resetsAt: nil),
            sonnet: nil,
            planLabel: "Max 20x",
            stale: nil,
            state: .ok,
            fetchedAt: nil
        )
        let generic = legacy.providerSnapshot
        #expect(generic.id == .claude)
        #expect(generic.planLabel == "Max 20x")
        #expect(generic.quotas.map(\.id) == ["session", "weekly", "opus"])
        #expect(generic.worstPct == 40)
    }

    @Test("Antigravity converte remaining em uso e preserva conta/plano")
    func antigravityParser() throws {
        let data = Data(#"{"userStatus":{"email":"user@example.com","planStatus":{"planInfo":{"planName":"Pro"}},"cascadeModelConfigData":{"clientModelConfigs":[{"label":"Gemini 3 Pro","modelOrAlias":{"model":"gemini-3-pro"},"quotaInfo":{"remainingFraction":0.72,"resetTime":"2099-01-01T00:00:00Z"}}]}}}"#.utf8)
        let snapshot = try AntigravityUsageProvider.parseResponse(data)
        #expect(snapshot.id == .antigravity)
        #expect(snapshot.planLabel == "Pro")
        #expect(snapshot.accountLabel == "user@example.com")
        #expect(snapshot.quotas.first?.utilizationPct == 28)
    }

    @Test("Antigravity nunca inventa 100% quando remainingFraction esta ausente")
    func antigravityMissingFraction() {
        let data = Data(#"{"userStatus":{"cascadeModelConfigData":{"clientModelConfigs":[{"label":"Gemini 3 Pro","modelOrAlias":{"model":"gemini-3-pro"},"quotaInfo":{}}]}}}"#.utf8)
        #expect(throws: (any Error).self) {
            try AntigravityUsageProvider.parseResponse(data)
        }
    }

    @Test("Antigravity CLI converte quotas do Cloud Code em uso")
    func antigravityCloudCodeParser() throws {
        let data = Data(#"{"models":{"gemini-3-pro":{"quotaInfo":{"remainingFraction":0.7768,"resetTime":"2099-01-01T00:00:00Z"}},"without-quota":{}}}"#.utf8)
        let snapshot = try AntigravityUsageProvider.parseCloudCodeResponse(data)
        #expect(snapshot.id == .antigravity)
        #expect(snapshot.planLabel == "Antigravity")
        #expect(snapshot.quotas.count == 1)
        #expect(snapshot.quotas.first?.id == "gemini-3-pro")
        #expect(snapshot.quotas.first?.utilizationPct == 22)
    }

    @Test("Antigravity CLI ignora modelos sem remainingFraction")
    func antigravityCloudCodeMissingFraction() {
        let data = Data(#"{"models":{"gemini-3-pro":{"quotaInfo":{}}}}"#.utf8)
        #expect(throws: (any Error).self) {
            try AntigravityUsageProvider.parseCloudCodeResponse(data)
        }
    }
}
