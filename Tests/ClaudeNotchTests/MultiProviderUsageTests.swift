import Testing
import Foundation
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
            provider(.grok, pct: 17),
            provider(.codex, pct: 63)
        ])
        #expect(result.map(\.id) == [.claude, .grok, .codex, .antigravity])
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

    @Test("Antigravity CLI humaniza o id cru do modelo")
    func antigravityCloudCodeHumanizesLabel() throws {
        let data = Data(#"{"models":{"gemini-3-pro":{"quotaInfo":{"remainingFraction":0.5}}}}"#.utf8)
        let snapshot = try AntigravityUsageProvider.parseCloudCodeResponse(data)
        #expect(snapshot.quotas.first?.label == "Gemini 3 Pro")
    }

    @Test("lista de quotas colapsa em 5 e revela ate 16 no ver mais")
    func quotaListCaps() {
        let quotas = (1...24).map { i in
            ProviderQuota(id: "m\(i)", label: "M\(i)", utilizationPct: i, resetsAt: nil)
        }
        let collapsed = QuotaPresentation.visible(quotas, expanded: false)
        #expect(collapsed.shown.count == 5)
        #expect(collapsed.hiddenCount == 19)
        #expect(collapsed.shown.map(\.utilizationPct) == [24, 23, 22, 21, 20])

        let expanded = QuotaPresentation.visible(quotas, expanded: true)
        #expect(expanded.shown.count == 16)
        #expect(expanded.hiddenCount == 8)
        #expect(expanded.shown.first?.utilizationPct == 24)
    }

    @Test("terminais Chat NNNN nao entram na lista de quotas")
    func quotaListDropsChatSessions() {
        let quotas = [
            ProviderQuota(id: "gemini-3-pro", label: "Gemini 3 Pro", utilizationPct: 31, resetsAt: nil),
            ProviderQuota(id: "chat-20706", label: "Chat 20706", utilizationPct: 0, resetsAt: nil),
            ProviderQuota(id: "chat-23310", label: "Chat 23310", utilizationPct: 0, resetsAt: nil)
        ]
        let collapsed = QuotaPresentation.visible(quotas, expanded: false)
        #expect(collapsed.shown.map(\.id) == ["gemini-3-pro"])
        #expect(collapsed.hiddenCount == 0)
    }

    @Test("mesmo poco de cota vira uma linha so no colapsado")
    func quotaListCollapsesSharedPool() {
        let reset = Date(timeIntervalSince1970: 1_893_456_000)
        let quotas = [
            ProviderQuota(id: "gemini-3-pro", label: "Gemini 3 Pro", utilizationPct: 31, resetsAt: reset),
            ProviderQuota(id: "gemini-3-flash", label: "Gemini 3 Flash", utilizationPct: 31, resetsAt: reset),
            ProviderQuota(id: "gemini-2.5-pro", label: "Gemini 2.5 Pro", utilizationPct: 31, resetsAt: reset),
            ProviderQuota(id: "opus", label: "Claude Opus 4 6", utilizationPct: 0, resetsAt: reset)
        ]
        let collapsed = QuotaPresentation.visible(quotas, expanded: false)
        #expect(collapsed.shown.count == 1)
        #expect(collapsed.shown.first?.label == "Gemini (3)")
        #expect(collapsed.shown.first?.utilizationPct == 31)
        #expect(collapsed.hiddenCount == 3)

        let expanded = QuotaPresentation.visible(quotas, expanded: true)
        #expect(expanded.shown.map(\.id) == ["gemini-2.5-pro", "gemini-3-flash", "gemini-3-pro", "opus"])
    }

    @Test("poucas quotas nao escondem nada")
    func quotaListShort() {
        let quotas = [
            ProviderQuota(id: "a", label: "A", utilizationPct: 10, resetsAt: nil),
            ProviderQuota(id: "b", label: "B", utilizationPct: 40, resetsAt: nil)
        ]
        let collapsed = QuotaPresentation.visible(quotas, expanded: false)
        #expect(collapsed.shown.map(\.id) == ["b", "a"])
        #expect(collapsed.hiddenCount == 0)
    }

    @Test("humanize so mexe em slug, nao em rotulo ja legivel")
    func humanizeQuotaLabelCases() {
        #expect(humanizeQuotaLabel("gemini-3-pro") == "Gemini 3 Pro")
        #expect(humanizeQuotaLabel("gemini-2.5-flash") == "Gemini 2.5 Flash")
        #expect(humanizeQuotaLabel("Gemini 3 Pro") == "Gemini 3 Pro")
    }

    @Test("upgrade liga Grok uma vez e nao religa o que o usuario desligou")
    func migrateEnablesNewProviderOnce() {
        let first = migrateKnownProviders(
            enabled: [.claude, .codex, .antigravity],
            known: []
        )
        #expect(first.enabled.contains(.grok))
        #expect(first.changed)

        let afterDisable = migrateKnownProviders(
            enabled: [.claude, .codex, .antigravity],
            known: first.known
        )
        #expect(!afterDisable.enabled.contains(.grok))
        #expect(!afterDisable.changed)
    }

    @Test("Grok billing com limite mensal vira percentual e reset")
    func grokBillingWithLimit() throws {
        let data = Data(#"{"config":{"monthlyLimit":{"val":15000},"used":{"val":3450},"onDemandCap":{"val":0},"billingPeriodEnd":"2099-09-01T00:00:00+00:00"}}"#.utf8)
        let snapshot = try GrokUsageProvider.parseBilling(data, email: "you@example.com", plan: "SuperGrok")
        #expect(snapshot.id == .grok)
        #expect(snapshot.planLabel == "SuperGrok")
        #expect(snapshot.accountLabel == "you@example.com")
        #expect(snapshot.quotas.count == 1)
        #expect(snapshot.quotas.first?.id == "monthly")
        #expect(snapshot.quotas.first?.utilizationPct == 23)
        #expect(snapshot.quotas.first?.resetsAt != nil)
    }

    @Test("Grok SuperGrok sem cota em dolar nao inventa 0%")
    func grokBillingUnlimited() throws {
        let data = Data(#"{"config":{"monthlyLimit":{"val":0},"used":{"val":0},"onDemandCap":{"val":0},"billingPeriodEnd":"2099-09-01T00:00:00+00:00"}}"#.utf8)
        let snapshot = try GrokUsageProvider.parseBilling(data, email: "you@example.com", plan: "SuperGrok")
        #expect(snapshot.state == .ok)
        #expect(snapshot.quotas.isEmpty)
        #expect(snapshot.planLabel == "SuperGrok")
        #expect(!snapshot.hasUsage)
    }

    @Test("Grok format=credits vira semanal + produtos (metodo ClaudeBar)")
    func grokCreditsFormat() throws {
        let data = Data(#"{"config":{"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","end":"2099-08-24T01:54:28.743288+00:00"},"creditUsagePercent":5,"productUsage":[{"product":"GrokBuild","usagePercent":5}],"onDemandCap":{"val":0}}}"#.utf8)
        let snapshot = try GrokUsageProvider.parseBilling(data, email: "you@example.com", plan: "SuperGrok")
        #expect(snapshot.quotas.map(\.id) == ["weekly", "product-GrokBuild"])
        #expect(snapshot.quotas.map(\.label) == ["Semanal", "Build"])
        #expect(snapshot.quotas.map(\.utilizationPct) == [5, 5])
        #expect(snapshot.quotas.first?.resetsAt != nil)
        #expect(snapshot.hasUsage)
    }

    @Test("Grok productDisplayName tira prefixo Grok")
    func grokProductNames() {
        #expect(GrokUsageProvider.productDisplayName("GrokBuild") == "Build")
        #expect(GrokUsageProvider.productDisplayName("GrokImagine") == "Imagine")
        #expect(GrokUsageProvider.productDisplayName("GrokVoice") == "Voice")
    }

    @Test("Grok auth.json escolhe a entrada com token e pega email/client")
    func grokAuthParser() {
        let data = Data(#"{"https://auth.x.ai::abc":{"key":"tok-1","email":"you@example.com","oidc_client_id":"abc","refresh_token":"ref-1","expires_at":"2099-01-01T00:00:00Z"}}"#.utf8)
        let cred = GrokUsageProvider.parseAuthFile(data)
        #expect(cred?.accessToken == "tok-1")
        #expect(cred?.email == "you@example.com")
        #expect(cred?.clientID == "abc")
        #expect(cred?.refreshToken == "ref-1")
        #expect(cred?.expiresAt != nil)
    }
}
