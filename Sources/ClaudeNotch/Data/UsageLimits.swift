import Foundation

/// Semanal de um modelo especifico (`limits[].kind == "weekly_scoped"`), ex. "Fable".
struct ScopedGauge: Equatable {
    let label: String
    let gauge: Gauge
}

/// Medidores prontos pra UI, vindos do formato legado OU do `limits[]`.
struct ResolvedGauges: Equatable {
    var fiveHour: Gauge?
    var sevenDay: Gauge?
    var opus: Gauge?
    var sonnet: Gauge?
    var scoped: [ScopedGauge] = []
}

/// Converte um UsageNode legado. `.toNearestOrEven` casa com o round() do Python
/// (round-half-to-even) do plugin de origem, senao 62.5 arredonda diferente nos dois.
func legacyGauge(_ node: UsageNode?) -> Gauge? {
    guard let node, let utilization = node.utilization else { return nil }
    return Gauge(utilizationPct: Int(utilization.rounded(.toNearestOrEven)), resetsAt: parseISO8601(node.resetsAt))
}

func limitGauge(_ limit: LimitNode?) -> Gauge? {
    guard let limit, let pct = limit.percentPrecise ?? limit.percent else { return nil }
    return Gauge(utilizationPct: Int(pct.rounded(.toNearestOrEven)), resetsAt: parseISO8601(limit.resetsAt))
}

/// Campo legado tem prioridade (e o que o painel sempre mostrou); `limits[]` so preenche o
/// que veio null. `weekly_scoped` vira medidor proprio com o nome do modelo, exceto quando
/// o legado ja traz o mesmo modelo (Opus/Sonnet), pra nao duplicar. Kind desconhecido e
/// ignorado.
func resolveGauges(_ response: UsageResponse) -> ResolvedGauges {
    let limits = response.limits ?? []
    func first(_ kind: String) -> LimitNode? { limits.first { $0.kind == kind } }

    var resolved = ResolvedGauges(
        fiveHour: legacyGauge(response.fiveHour) ?? limitGauge(first("session")),
        sevenDay: legacyGauge(response.sevenDay) ?? limitGauge(first("weekly_all")),
        opus: legacyGauge(response.sevenDayOpus),
        sonnet: legacyGauge(response.sevenDaySonnet)
    )

    var seen = Set<String>()
    if resolved.opus != nil { seen.insert("opus") }
    if resolved.sonnet != nil { seen.insert("sonnet") }
    for limit in limits where limit.kind == "weekly_scoped" {
        guard let name = limit.scope?.model?.displayName?.trimmingCharacters(in: .whitespaces),
              !name.isEmpty, let gauge = limitGauge(limit),
              seen.insert(name.lowercased()).inserted else { continue }
        resolved.scoped.append(ScopedGauge(label: "Semanal \(name)", gauge: gauge))
    }
    return resolved
}
