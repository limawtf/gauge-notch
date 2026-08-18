import SwiftUI

/// Uma linha de medidor: rotulo + barra colorida + percentual + hora do reset.
struct GaugeRow: View {
    let label: String
    let gauge: Gauge?
    var compact: Bool = false

    private var pct: Int { gauge?.utilizationPct ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label)
                    .font(.system(size: compact ? 11 : 12.5, weight: .medium))
                    .foregroundStyle(compact ? Theme.secondaryText : Theme.primaryText)
                Spacer()
                Text("\(pct)%")
                    .font(.system(size: compact ? 11 : 12.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Theme.color(forPct: pct))
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Theme.cardBackground)
                    Capsule()
                        .fill(Theme.color(forPct: pct))
                        .frame(width: geo.size.width * CGFloat(min(max(pct, 0), 100)) / 100)
                }
            }
            .frame(height: compact ? 4 : 5)

            if let resetsAt = gauge?.resetsAt {
                Text("resets \(formatReset(resetsAt))")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.tertiaryText)
            }
        }
    }
}

/// Linha compacta pra lista longa de quotas (Antigravity / muitos modelos). Sem hora
/// de reset pra caber mais itens sem empurrar o rodape pra fora da tela.
struct QuotaListRow: View {
    let quota: ProviderQuota
    var showBar: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(quota.label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text("\(quota.utilizationPct)%")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Theme.color(forPct: quota.utilizationPct))
            }
            if showBar {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.cardBackground)
                        Capsule()
                            .fill(Theme.color(forPct: quota.utilizationPct))
                            .frame(width: geo.size.width * CGFloat(min(max(quota.utilizationPct, 0), 100)) / 100)
                    }
                }
                .frame(height: 3)
            }
        }
    }
}
