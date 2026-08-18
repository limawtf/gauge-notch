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
            provider(.gemini, pct: 9),
            provider(.claude, pct: 20),
            provider(.codex, pct: 63)
        ])
        #expect(result.map(\.id) == [.claude, .codex, .gemini])
    }

    @Test("faixa esconde zero, offline e stale")
    func inactiveProviders() {
        let result = activeCompactProviders([
            provider(.claude, pct: 0),
            provider(.codex, pct: 63, state: .offline),
            provider(.gemini, pct: 0, state: .expired)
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
}
