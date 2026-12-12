import Testing
import Foundation
@testable import ClaudeNotch

/// Regressoes do "Gauge quebrou" de dez/2026: API nova da Anthropic (`limits[]`), Claude
/// sumindo da faixa, refresh queimando token dos CLIs e erro do Codex lido como "sem limites".
@Suite("Providers dez/2026")
struct ProvidersDezTests {
    // Formato real (dez/2026, valores trocados): five_hour null, limites em `limits[]`.
    private let newShape = Data(#"""
    {"five_hour":null,"seven_day":null,"seven_day_opus":null,"seven_day_sonnet":null,
     "extra_usage":null,
     "limits":[
       {"kind":"session","percent":12,"percent_precise":12.4,"resets_at":"2099-01-01T05:00:00Z","is_active":true},
       {"kind":"weekly_all","percent":40,"resets_at":"2099-01-07T00:00:00Z","is_active":true},
       {"kind":"weekly_scoped","percent":7,"resets_at":"2099-01-07T00:00:00Z","scope":{"model":{"display_name":"Fable"}}},
       {"kind":"kind_que_nao_existe","percent":99},
       {"kind":"weekly_scoped","percent":"lixo"}
     ]}
    """#.utf8)

    @Test("formato novo: session vira 5h, weekly_all vira semanal, scoped vira Semanal <modelo>")
    func decodesNewShape() throws {
        let response = try JSONDecoder().decode(UsageResponse.self, from: newShape)
        let gauges = resolveGauges(response)
        #expect(gauges.fiveHour?.utilizationPct == 12)
        #expect(gauges.sevenDay?.utilizationPct == 40)
        #expect(gauges.opus == nil)
        #expect(gauges.scoped.map(\.label) == ["Semanal Fable"])
        #expect(gauges.scoped.first?.gauge.utilizationPct == 7)
    }

    @Test("formato legado continua igual e ganha do limits[]")
    func legacyWins() throws {
        let data = Data(#"""
        {"five_hour":{"utilization":62.5,"resets_at":"2099-01-01T05:00:00Z"},
         "seven_day":{"utilization":10,"resets_at":null},
         "seven_day_opus":{"utilization":3,"resets_at":null},
         "limits":[{"kind":"session","percent":1},
                   {"kind":"weekly_scoped","percent":80,"scope":{"model":{"display_name":"Opus"}}},
                   {"kind":"weekly_scoped","percent":5,"scope":{"model":{"display_name":"Fable"}}}]}
        """#.utf8)
        let gauges = resolveGauges(try JSONDecoder().decode(UsageResponse.self, from: data))
        #expect(gauges.fiveHour?.utilizationPct == 62)
        #expect(gauges.sevenDay?.utilizationPct == 10)
        #expect(gauges.opus?.utilizationPct == 3)
        #expect(gauges.scoped.map(\.label) == ["Semanal Fable"])
    }

    @Test("resposta antiga sem limits nem campos novos ainda decodifica")
    func decodesOldShapeWithoutLimits() throws {
        let data = Data(#"{"five_hour":{"utilization":5,"resets_at":null}}"#.utf8)
        let response = try JSONDecoder().decode(UsageResponse.self, from: data)
        #expect(response.limits == nil)
        #expect(resolveGauges(response).fiveHour?.utilizationPct == 5)
    }

    @Test("reset da janela de 5h vem do limits[] quando five_hour e null")
    func resetPassedFromSessionLimit() throws {
        let data = Data(#"{"five_hour":null,"limits":[{"kind":"session","percent":3,"resets_at":"2020-01-01T00:00:00Z"}]}"#.utf8)
        let response = try JSONDecoder().decode(UsageResponse.self, from: data)
        #expect(fiveHourResetPassed(response))
        let future = try JSONDecoder().decode(UsageResponse.self, from: newShape)
        #expect(!fiveHourResetPassed(future))
    }

    @Test("snapshot Claude carrega o semanal por modelo como quota")
    func scopedBecomesQuota() throws {
        let gauges = resolveGauges(try JSONDecoder().decode(UsageResponse.self, from: newShape))
        let snapshot = UsageSnapshot(
            fiveHour: gauges.fiveHour, sevenDay: gauges.sevenDay, opus: nil, sonnet: nil,
            planLabel: "Max", stale: nil, state: .ok, fetchedAt: Date(), scoped: gauges.scoped
        )
        let provider = snapshot.providerSnapshot
        #expect(provider.quotas.contains { $0.label == "Semanal Fable" && $0.utilizationPct == 7 })
    }

    // MARK: - Faixa compacta

    private func provider(_ id: AIProviderID, pct: Int?, state: UsageState = .ok) -> ProviderUsageSnapshot {
        ProviderUsageSnapshot(
            id: id, planLabel: "", accountLabel: nil,
            quotas: pct.map { [ProviderQuota(id: "q", label: "Q", utilizationPct: $0, resetsAt: nil)] } ?? [],
            state: state, stale: nil, fetchedAt: nil
        )
    }

    @Test("Claude sem dado bom vira icone cinza em vez de sumir")
    func claudeGrayWhenNotOk() {
        for state in [UsageState.noToken, .expired, .offline] {
            let badges = compactBadges([provider(.claude, pct: 40, state: state)])
            #expect(badges == [CompactProviderBadge(id: .claude, pct: nil)])
        }
    }

    @Test("faixa: numero pra consumo, cinza pra login vencido, resto fora, ordem canonica")
    func badgeRules() {
        let badges = compactBadges([
            provider(.antigravity, pct: 0),
            provider(.kimi, pct: nil, state: .expired),
            provider(.codex, pct: 30, state: .offline),
            provider(.grok, pct: nil, state: .noToken),
            provider(.claude, pct: 20)
        ])
        #expect(badges == [
            CompactProviderBadge(id: .claude, pct: 20),
            CompactProviderBadge(id: .kimi, pct: nil)
        ])
    }

    @Test("Claude ok em 0% continua fora da faixa (decisao d2f82be)")
    func claudeZeroHidden() {
        #expect(compactBadges([provider(.claude, pct: 0)]).isEmpty)
    }

    // MARK: - Provedores externos

    @Test("falha de rede mantem o ultimo valor bom como cached, login vencido nao")
    func mergeKeepsLastGood() {
        var good = provider(.kimi, pct: 25)
        good.fetchedAt = Date()
        var offline = provider(.kimi, pct: nil, state: .offline)
        offline.stale = "Kimi indisponivel"
        let kept = mergeExternalSnapshot(new: offline, previous: good)
        #expect(kept.state == .offline)
        #expect(kept.quotas == good.quotas)
        #expect(kept.stale == "Kimi indisponivel")

        let expired = provider(.kimi, pct: nil, state: .expired)
        #expect(mergeExternalSnapshot(new: expired, previous: good) == expired)
        #expect(mergeExternalSnapshot(new: offline, previous: nil) == offline)
    }

    @Test("erro JSON-RPC 401 do Codex vira login expirado, nao 'sem limites'")
    func codexErrorClassified() {
        let expired: [String: Any] = ["id": 2, "error": ["code": -32603, "message": "failed to fetch codex rate limits: 401 Unauthorized token_expired: refresh token was already used"]]
        #expect(CodexUsageProvider.classifyError(expired)?.state == .expired)

        let other: [String: Any] = ["id": 2, "error": ["code": -32603, "message": "connection reset\nstack"]]
        let result = CodexUsageProvider.classifyError(other)
        #expect(result?.state == .offline)
        #expect(result?.reason == "Codex: connection reset")

        #expect(CodexUsageProvider.classifyError(["id": 2, "result": [:] as [String: Any]]) == nil)

        // "401" solto (porta, id) nao e login vencido.
        let port: [String: Any] = ["id": 2, "error": ["message": "connect to 127.0.0.1:4010 failed"]]
        #expect(CodexUsageProvider.classifyError(port)?.state == .offline)
    }

    @Test("credencial vencida e detectada sem tentar refresh")
    func expiredCredentials() {
        let past = Date().addingTimeInterval(-10)
        let future = Date().addingTimeInterval(600)
        #expect(KimiCredential(accessToken: "a", refreshToken: "r", expiresAt: past).isExpired)
        #expect(!KimiCredential(accessToken: "a", refreshToken: "r", expiresAt: future).isExpired)
        #expect(!KimiCredential(accessToken: "a", refreshToken: nil, expiresAt: nil).isExpired)
    }

    @Test("auth.json vazio do Grok nao vira credencial")
    func grokEmptyAuth() {
        #expect(GrokUsageProvider.parseAuthFile(Data("{}".utf8)) == nil)
    }

    // MARK: - Rotulos e icones

    @Test("versao com numeros separados vira x.y, data e id longo ficam")
    func humanizeVersions() {
        #expect(humanizeQuotaLabel("claude-opus-5-5-high") == "Claude Opus 5.5 High")
        #expect(humanizeQuotaLabel("claude-sonnet-4-5-20250929") == "Claude Sonnet 4.5 20250929")
        #expect(humanizeQuotaLabel("chat-23310") == "Chat 23310")
        #expect(humanizeQuotaLabel("gemini-2.5-flash") == "Gemini 2.5 Flash")
        #expect(humanizeQuotaLabel("gpt-5-1-2-3") == "Gpt 5.1.2.3")
    }

    @Test("icone acha o bundle em Resources e cai no Shape sem ele (sem crash)")
    func iconBundleLookup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gauge-icon-\(UUID().uuidString)")
        let resources = root.appendingPathComponent("Contents/Resources")
        let icons = resources.appendingPathComponent("\(ProviderIconLoader.bundleName)/ProviderIcons")
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        try Data([0]).write(to: icons.appendingPathComponent("claude.png"))
        defer { try? FileManager.default.removeItem(at: root) }

        let found = ProviderIconLoader.locateResourceDirectory(resourceURL: resources, bundleURL: root, executableURL: nil)
        #expect(found?.lastPathComponent == ProviderIconLoader.bundleName)
        #expect(ProviderIconLoader.iconURL(for: .claude, in: found) != nil)
        #expect(ProviderIconLoader.iconURL(for: .grok, in: found) == nil)

        let missing = ProviderIconLoader.locateResourceDirectory(resourceURL: root, bundleURL: root, executableURL: nil)
        #expect(missing == nil)
        #expect(ProviderIconLoader.iconURL(for: .claude, in: missing) == nil)
    }
}

@Suite("Antigravity so le o token do CLI")
struct AntigravityTokenTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15T08:00:00Z

    @Test func vencidoPeloExpiryComMicrossegundos() {
        // formato real do keychain do agy: 6 casas + offset
        #expect(AntigravityUsageProvider.isExpired("2027-01-15T04:59:00.439821-03:00", now: now))
        #expect(!AntigravityUsageProvider.isExpired("2027-01-15T05:30:00.439821-03:00", now: now))
    }

    @Test func margemDe30Segundos() {
        #expect(AntigravityUsageProvider.isExpired("2027-01-15T08:00:20Z", now: now))
        #expect(!AntigravityUsageProvider.isExpired("2027-01-15T08:01:00Z", now: now))
    }

    @Test func semExpiryContaComoValido() {
        #expect(!AntigravityUsageProvider.isExpired(nil, now: now))
        #expect(!AntigravityUsageProvider.isExpired("lixo", now: now))
    }
}
