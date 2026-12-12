import Foundation

/// Lista de quotas no painel: teto por CONTAGEM (a janela do DynamicNotch tem altura
/// fixa e ScrollView renderiza em branco no ImageRenderer). Sem isso, um provider com
/// dezenas de modelos (Antigravity Cloud Code devolve ~24) empurra o rodape pra fora
/// da tela e o usuario nao consegue mudar de pagina nem voltar.
enum QuotaPresentation {
    static let collapsedLimit = 5
    static let expandedLimit = 16
    /// Acima disto, fat gauges individuais estouram o painel; vira lista compacta.
    static let fatGaugeLimit = 4

    static func ranked(_ quotas: [ProviderQuota]) -> [ProviderQuota] {
        quotas.sorted {
            if $0.utilizationPct != $1.utilizationPct {
                return $0.utilizationPct > $1.utilizationPct
            }
            return $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending
        }
    }

    /// `Chat 20706` / `chat-23310` sao sessoes do IDE, nao cota de modelo. O Cloud Code
    /// devolve um por terminal aberto e era isso que estourava o painel.
    static func isChatSessionLabel(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.range(of: #"^chat[-_ ]?\d+$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func withoutChatSessions(_ quotas: [ProviderQuota]) -> [ProviderQuota] {
        quotas.filter { !isChatSessionLabel($0.label) && !isChatSessionLabel($0.id) }
    }

    /// Varios modelos do mesmo poço (mesmo % e mesmo reset) viram uma linha so.
    static func collapsePools(_ quotas: [ProviderQuota]) -> [ProviderQuota] {
        var order: [String] = []
        var groups: [String: [ProviderQuota]] = [:]
        for quota in quotas {
            let reset = quota.resetsAt.map { String(Int($0.timeIntervalSince1970)) } ?? "-"
            let key = "\(quota.utilizationPct)|\(reset)"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(quota)
        }
        return order.map { key in
            let pool = groups[key]!
            if pool.count == 1 { return pool[0] }
            let first = pool[0]
            return ProviderQuota(
                id: "pool-\(key)",
                label: sharedPoolLabel(pool),
                utilizationPct: first.utilizationPct,
                resetsAt: first.resetsAt
            )
        }
    }

    static func sharedPoolLabel(_ pool: [ProviderQuota]) -> String {
        let words = pool.compactMap { $0.label.split(whereSeparator: \.isWhitespace).first.map(String.init) }
        if let word = words.first, words.allSatisfy({ $0 == word }) {
            return "\(word) (\(pool.count))"
        }
        return "Modelos (\(pool.count))"
    }

    static func visible(_ quotas: [ProviderQuota], expanded: Bool) -> (shown: [ProviderQuota], hiddenCount: Int) {
        let usable = withoutChatSessions(quotas)
        if expanded {
            let ranked = ranked(usable)
            if ranked.count <= expandedLimit { return (ranked, 0) }
            return (Array(ranked.prefix(expandedLimit)), ranked.count - expandedLimit)
        }
        let pools = collapsePools(usable)
        let used = pools.filter { $0.utilizationPct > 0 }
        let collapsed = ranked(used.isEmpty ? pools : used)
        let shown = collapsed.count <= collapsedLimit ? collapsed : Array(collapsed.prefix(collapsedLimit))
        return (shown, max(0, usable.count - shown.count))
    }
}

/// `gemini-3-pro` -> `Gemini 3 Pro`. Rotulos que ja tem espaco (ex. "Gemini 3 Pro")
/// passam intactos. Numeros curtos seguidos sao versao: `claude-opus-5-5-high` ->
/// `Claude Opus 5.5 High` (antes saia "5 5"). Data/ID longo (`20250929`, `23310`) nao
/// gruda na versao.
func humanizeQuotaLabel(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return raw }
    if trimmed.contains(where: \.isWhitespace) { return trimmed }
    func isShortNumber(_ s: String) -> Bool { !s.isEmpty && s.count <= 2 && s.allSatisfy(\.isNumber) }
    func isVersion(_ s: String) -> Bool {
        let segments = s.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        return !segments.isEmpty && segments.allSatisfy(isShortNumber)
    }
    var out: [String] = []
    for part in trimmed.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init) {
        if isShortNumber(part), let last = out.last, isVersion(last) {
            out[out.count - 1] = last + "." + part
        } else if part.contains(where: \.isLetter) {
            out.append(part.prefix(1).uppercased() + part.dropFirst())
        } else {
            out.append(part)
        }
    }
    return out.joined(separator: " ")
}

/// Liga providers novos (ex. Grok) uma vez no upgrade, sem religar o que o usuario
/// desligou depois. `known` vazio = 1a execucao desta migracao: marca o conjunto
/// atual + os historicos e so adiciona o que ainda nao existia no produto.
func migrateKnownProviders(
    enabled: Set<AIProviderID>,
    known: Set<String>,
    all: [AIProviderID] = AIProviderID.allCases
) -> (enabled: Set<AIProviderID>, known: Set<String>, changed: Bool) {
    var known = known
    var enabled = enabled
    if known.isEmpty {
        known = Set(enabled.map(\.rawValue))
        known.formUnion(["claude", "codex", "antigravity", "gemini"])
    }
    var changed = false
    for id in all where !known.contains(id.rawValue) {
        enabled.insert(id)
        known.insert(id.rawValue)
        changed = true
    }
    known.formUnion(all.map(\.rawValue))
    return (enabled, known, changed)
}
