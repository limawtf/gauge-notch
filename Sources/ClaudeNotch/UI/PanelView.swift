import SwiftUI

/// Painel principal que desce do notch: header, medidores, rodape.
struct PanelView: View {
    @ObservedObject var service: UsageService
    @ObservedObject var settings: AppSettings
    @ObservedObject var pinState: PinState
    @ObservedObject var navigation: PanelNavigation
    @ObservedObject var sessionsService: SessionsService
    @ObservedObject var updateService: UpdateService
    @ObservedObject var updater: Updater
    let onTogglePin: () -> Void
    let onQuit: () -> Void
    /// Refresh manual (botao do rodape): limpa cache de usage + refaz o fetch, e as
    /// sessoes tambem se a pagina Consumo estiver aberta (ver AppDelegate).
    var onRefresh: () -> Void = {}
    /// So usado pela verificacao headless (`--snapshot --expand <id>`) pra forcar o
    /// accordion de uma sessao aberto sem precisar de mouse/click.
    var expandAgentId: String? = nil

    /// Lista longa de quotas (Antigravity tem ~24 modelos): colapsada mostra so as
    /// piores; "Ver mais" revela o resto sem empurrar o rodape pra fora da tela.
    @State private var quotasExpanded = false

    private var snapshot: UsageSnapshot { service.snapshot }
    private var providerSnapshot: ProviderUsageSnapshot { service.selectedProviderSnapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch navigation.page {
            case .usage:
                header
                Divider().overlay(Theme.divider)
                content
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
            case .agents:
                AgentsPageView(
                    service: sessionsService, onBack: { navigation.page = .usage },
                    extraUsage: snapshot.extraUsage, initialExpandedId: expandAgentId
                )
            }
            Divider().overlay(Theme.divider).padding(.top, 12)
            footer
        }
        .frame(width: Theme.panelWidth)
        .background(
            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                .fill(Theme.panelBackground)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .onChange(of: service.selectedProviderID) { _ in
            quotasExpanded = false
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Menu {
                    ForEach(service.availableProviderSnapshots) { provider in
                        Button {
                            service.selectedProviderID = provider.id
                        } label: {
                            Text(provider.id == service.selectedProviderID ? "✓ \(provider.id.displayName)" : provider.id.displayName)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        ProviderIcon(provider: providerSnapshot.id, color: Theme.primaryText, size: 13)
                        Text(providerSnapshot.id.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.primaryText)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(Theme.tertiaryText)
                    }
                }
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                if !providerSnapshot.planLabel.isEmpty {
                    Text("·")
                        .foregroundStyle(Theme.tertiaryText)
                    Text(providerSnapshot.planLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.secondaryText)
                }
                Spacer()
                if let stale = providerSnapshot.stale, providerSnapshot.state == .offline || !providerSnapshot.quotas.isEmpty {
                    // "cached" so' quando ha mesmo um valor cacheado pra mostrar; sem
                    // nenhum dado, o selo diz o MOTIVO (ex. "429 (busy)") em vez de fingir
                    // que o painel esta servindo cache. noToken/expired ja explicam no corpo.
                    Text(providerSnapshot.fetchedAt != nil && !providerSnapshot.quotas.isEmpty ? "cached" : stale)
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Theme.cardBackground))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            // 3a informacao, discreta: a conta logada nao compete com os medidores.
            if let email = providerSnapshot.accountLabel, !email.isEmpty {
                Text(email)
                    .font(.system(size: 9.5))
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Corpo (por estado)

    @ViewBuilder
    private var content: some View {
        switch providerSnapshot.state {
        case .noToken:
            statusMessage(providerStatusText(fallback: "Faca login no \(providerSnapshot.id.displayName) CLI"))
        case .expired:
            statusMessage(providerStatusText(fallback: "Token expirado, abra o \(providerSnapshot.id.displayName) CLI"))
        case .offline, .ok:
            providerGauges
        }
    }

    private func statusMessage(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(Theme.secondaryText)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var gauges: some View {
        VStack(alignment: .leading, spacing: 14) {
            GaugeRow(label: "5h (sessao)", gauge: snapshot.fiveHour)
            GaugeRow(label: "Semanal (all)", gauge: snapshot.sevenDay)

            if snapshot.opus != nil || snapshot.sonnet != nil {
                Divider().overlay(Theme.divider)
                VStack(alignment: .leading, spacing: 8) {
                    if let opus = snapshot.opus {
                        GaugeRow(label: "Semanal Opus", gauge: opus, compact: true)
                    }
                    if let sonnet = snapshot.sonnet {
                        GaugeRow(label: "Semanal Sonnet", gauge: sonnet, compact: true)
                    }
                }
            }
        }
        .padding(.bottom, 14)
    }

    private var providerGauges: some View {
        let quotas = providerSnapshot.quotas
        let presentation = QuotaPresentation.visible(quotas, expanded: quotasExpanded)
        let useFat = !quotasExpanded && presentation.shown.count <= QuotaPresentation.fatGaugeLimit
        return VStack(alignment: .leading, spacing: useFat ? 14 : 8) {
            if quotas.isEmpty {
                statusMessage(emptyQuotaMessage)
            } else if presentation.shown.isEmpty {
                statusMessage("Sem cotas de modelo")
            } else if useFat {
                ForEach(Array(presentation.shown.enumerated()), id: \.element.id) { index, quota in
                    GaugeRow(
                        label: quota.label,
                        gauge: Gauge(utilizationPct: quota.utilizationPct, resetsAt: quota.resetsAt),
                        compact: index >= 2
                    )
                    if index == 1 && presentation.shown.count > 2 {
                        Divider().overlay(Theme.divider)
                    }
                }
                if presentation.hiddenCount > 0 {
                    moreQuotasButton(count: presentation.hiddenCount)
                }
            } else {
                quotaList(presentation)
            }
        }
        .padding(.bottom, 14)
    }

    /// Provedor externo traz o motivo acionavel no `stale` (ex. "Grok deslogado, rode grok
    /// login"). No Claude o stale e o codigo HTTP, entao fica a frase generica.
    private func providerStatusText(fallback: String) -> String {
        guard providerSnapshot.id != .claude, let stale = providerSnapshot.stale, !stale.isEmpty else { return fallback }
        return stale
    }

    private var emptyQuotaMessage: String {
        if let stale = providerSnapshot.stale, !stale.isEmpty { return stale }
        if !providerSnapshot.planLabel.isEmpty { return "\(providerSnapshot.planLabel) ativo" }
        return "Sem dados de uso ainda"
    }

    private func quotaList(_ presentation: (shown: [ProviderQuota], hiddenCount: Int)) -> some View {
        VStack(alignment: .leading, spacing: quotasExpanded ? 6 : 8) {
            ForEach(presentation.shown) { quota in
                QuotaListRow(quota: quota, showBar: !quotasExpanded)
            }
            if !quotasExpanded && presentation.hiddenCount > 0 {
                moreQuotasButton(count: presentation.hiddenCount)
            }
            if quotasExpanded {
                if presentation.hiddenCount > 0 {
                    Text("+\(presentation.hiddenCount) modelos")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.tertiaryText)
                }
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { quotasExpanded = false }
                } label: {
                    Text("Ver menos")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.secondaryText)
                }
                .buttonStyle(.plain)
                .arrowCursor()
            }
        }
    }

    private func moreQuotasButton(count: Int) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { quotasExpanded = true }
        } label: {
            Text("Ver mais (\(count))")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.secondaryText)
        }
        .buttonStyle(.plain)
        .arrowCursor()
    }

    // MARK: - Rodape

    private var footer: some View {
        HStack(spacing: 10) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(updatedAgoText(now: context.date, fetchedAt: providerSnapshot.fetchedAt))
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.tertiaryText)
            }
            Spacer()
            Button(action: onTogglePin) {
                Image(systemName: pinState.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
            }
            .buttonStyle(.plain)
            .arrowCursor()
            .help(pinState.pinned ? "Soltar (deixar de fixar aberto)" : "Fixar aberto")

            Menu {
                Toggle("Avisar em uso alto (>90%)", isOn: $settings.peekEnabled)
                Toggle("Mostrar uso no notch", isOn: $settings.showNotchUsage)
                Divider()
                Text("IAs monitoradas")
                ForEach(AIProviderID.allCases.filter { $0 != .claude }) { provider in
                    Toggle(provider.displayName, isOn: providerEnabledBinding(provider))
                }
                Divider()
                Toggle("Sincronizar uso entre Macs", isOn: $settings.syncAcrossMacs)
                if settings.syncAcrossMacs && !SyncFolder().isAvailable {
                    Text("iCloud Drive indisponivel")
                }
                if settings.syncAcrossMacs {
                    Button("Remover esta maquina do sync") {
                        Task { await sessionsService.removeThisMachineFromSync() }
                        settings.syncAcrossMacs = false
                    }
                }
                Divider()
                Toggle("Abrir no login", isOn: launchAtLoginBinding)
                if let update = updateService.available {
                    Divider()
                    Button(updater.isInstalling ? "Atualizando..." : "Atualizar para v\(update.version)") {
                        Task { await updater.install(update) }
                    }
                    .disabled(updater.isInstalling)
                }
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .arrowCursor()
            .help("Config")

            if navigation.page == .usage {
                Button {
                    navigation.page = .agents
                } label: {
                    Image(systemName: "person.2")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryText)
                }
                .buttonStyle(.plain)
                .arrowCursor()
                .help("Ver consumo")
            }

            Button(action: onRefresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
            }
            .buttonStyle(.plain)
            .arrowCursor()
            .help("Atualizar agora")

            Button(action: onQuit) {
                Image(systemName: "power")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
            }
            .buttonStyle(.plain)
            .arrowCursor()
            .help("Sair do Claude Notch")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// SMAppService nao e @Published/observavel: le/escreve direto a cada abertura do
    /// menu (o Menu reconstroi o conteudo toda vez que abre, entao fica sempre fresco).
    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { LaunchAtLogin.isEnabled },
            set: { LaunchAtLogin.setEnabled($0) }
        )
    }

    private func providerEnabledBinding(_ provider: AIProviderID) -> Binding<Bool> {
        Binding(
            get: { service.isProviderEnabled(provider) },
            set: { service.setProvider(provider, enabled: $0) }
        )
    }

    private func updatedAgoText(now: Date, fetchedAt: Date?) -> String {
        guard let fetchedAt else { return "sem dados ainda" }
        let seconds = max(0, Int(now.timeIntervalSince(fetchedAt)))
        if seconds < 60 { return "atualizado ha \(seconds)s" }
        return "atualizado ha \(seconds / 60)min"
    }
}
