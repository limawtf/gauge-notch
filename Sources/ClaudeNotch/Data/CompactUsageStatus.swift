import SwiftUI

/// Pior % + cor pro indicador compacto colado no notch (compactTrailing do
/// DynamicNotch). Pura (so depende de Theme/UsageSnapshot), testavel sem SwiftUI/hover.
struct CompactUsageStatus: Equatable {
    let pct: Int?
    let color: Color?
}

/// So mostra numero quando o snapshot tem dado BOM: `state == .ok` e pelo menos um
/// medidor presente. Qualquer outro estado (sem token, expirado, offline/stale) vira
/// dot cinza neutro, nunca um numero desatualizado/errado (spec secao D).
func compactUsageStatus(for snapshot: UsageSnapshot) -> CompactUsageStatus {
    guard snapshot.state == .ok, snapshot.fiveHour != nil || snapshot.sevenDay != nil else {
        return CompactUsageStatus(pct: nil, color: nil)
    }
    let pct = snapshot.worstPct
    return CompactUsageStatus(pct: pct, color: Theme.color(forPct: pct))
}

/// Providers confiaveis e com consumo real. Zero por cento e estados stale/erro somem
/// completamente da faixa; varios providers ativos permanecem na ordem do produto.
func activeCompactProviders(_ snapshots: [ProviderUsageSnapshot]) -> [ProviderUsageSnapshot] {
    AIProviderID.allCases.compactMap { id in
        snapshots.first { $0.id == id && $0.hasUsage }
    }
}
