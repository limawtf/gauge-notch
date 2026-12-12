import Foundation

enum AIProviderID: String, CaseIterable, Codable, Identifiable {
    case claude
    case grok
    case codex
    case antigravity
    case kimi

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: "Claude"
        case .grok: "Grok"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .kimi: "Kimi"
        }
    }
}

struct ProviderQuota: Equatable, Identifiable {
    let id: String
    let label: String
    let utilizationPct: Int
    let resetsAt: Date?
}

struct ProviderUsageSnapshot: Equatable, Identifiable {
    let id: AIProviderID
    var planLabel: String
    var accountLabel: String?
    var quotas: [ProviderQuota]
    var state: UsageState
    var stale: String?
    var fetchedAt: Date?

    var worstPct: Int { quotas.map(\.utilizationPct).max() ?? 0 }
    var hasUsage: Bool { state == .ok && worstPct > 0 }
}

protocol AIUsageProvider: Sendable {
    var id: AIProviderID { get }
    func isAvailable() async -> Bool
    func fetchUsage() async -> ProviderUsageSnapshot
}

extension UsageSnapshot {
    var providerSnapshot: ProviderUsageSnapshot {
        var quotas: [ProviderQuota] = []
        if let fiveHour {
            quotas.append(ProviderQuota(id: "session", label: "5h (sessao)", utilizationPct: fiveHour.utilizationPct, resetsAt: fiveHour.resetsAt))
        }
        if let sevenDay {
            quotas.append(ProviderQuota(id: "weekly", label: "Semanal (all)", utilizationPct: sevenDay.utilizationPct, resetsAt: sevenDay.resetsAt))
        }
        if let opus {
            quotas.append(ProviderQuota(id: "opus", label: "Semanal Opus", utilizationPct: opus.utilizationPct, resetsAt: opus.resetsAt))
        }
        if let sonnet {
            quotas.append(ProviderQuota(id: "sonnet", label: "Semanal Sonnet", utilizationPct: sonnet.utilizationPct, resetsAt: sonnet.resetsAt))
        }
        for item in scoped {
            quotas.append(ProviderQuota(id: "scoped-\(item.label.lowercased())", label: item.label, utilizationPct: item.gauge.utilizationPct, resetsAt: item.gauge.resetsAt))
        }
        return ProviderUsageSnapshot(
            id: .claude,
            planLabel: planLabel,
            accountLabel: account.email,
            quotas: quotas,
            state: state,
            stale: stale,
            fetchedAt: fetchedAt
        )
    }
}

/// Falha transitoria (`.offline`: rede caiu, 5xx) de provedor externo nao apaga o ultimo
/// valor bom: segue mostrando as cotas antigas como `.offline` (badge "cached") com o motivo
/// novo. Login vencido (`.expired`) e deslogado (`.noToken`) passam direto: o usuario
/// precisa ver o aviso e o icone cinza, nao um numero velho.
func mergeExternalSnapshot(new: ProviderUsageSnapshot, previous: ProviderUsageSnapshot?) -> ProviderUsageSnapshot {
    guard new.state == .offline, new.quotas.isEmpty,
          let previous, previous.id == new.id, !previous.quotas.isEmpty else { return new }
    var kept = previous
    kept.state = .offline
    kept.stale = new.stale ?? previous.stale
    return kept
}
