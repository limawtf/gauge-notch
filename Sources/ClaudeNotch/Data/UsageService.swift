import Foundation
import Combine

/// Resultado interno de uma tentativa de obter o usage (dado, motivo de stale, se e token expirado).
struct UsageOutcome: Equatable {
    let response: UsageResponse?
    let staleReason: String?
    let expired: Bool
}

/// True se o reset da janela de 5h ja passou (cache ficou obsoleto: a janela virou).
/// Livre (nao-privada) pra ser testada isoladamente (porta de `_reset_passed`).
func fiveHourResetPassed(_ resp: UsageResponse, now: Date = Date()) -> Bool {
    guard let iso = resp.fiveHour?.resetsAt, let date = parseISO8601(iso) else { return false }
    return date <= now
}

/// Mapeia um erro de rede/HTTP pro (motivo de stale, se e expirado). Livre pra testar sem
/// precisar de rede de verdade. 401/403 -> expired; 429 -> "429 (busy)"; outro HTTP -> "HTTP n";
/// qualquer outra coisa -> "offline".
func mapUsageError(_ error: Error) -> (reason: String, expired: Bool) {
    if let apiError = error as? UsageAPIError, case .http(let code) = apiError {
        if code == 401 || code == 403 { return ("HTTP \(code)", true) }
        if code == 429 { return ("429 (busy)", false) }
        return ("HTTP \(code)", false)
    }
    return ("offline", false)
}

/// Servico de dados: entrega um UsageSnapshot observavel, com cache/TTL e fallback (porta do plugin Python).
@MainActor
final class UsageService: ObservableObject {
    private static let selectedProviderKey = "wtf.lima.gauge.selectedProvider"
    private static let enabledProvidersKey = "wtf.lima.gauge.enabledProviders"
    @Published private(set) var snapshot: UsageSnapshot = .initial
    @Published private(set) var providerSnapshots: [AIProviderID: ProviderUsageSnapshot] = [:]
    @Published var selectedProviderID: AIProviderID = .claude {
        didSet { UserDefaults.standard.set(selectedProviderID.rawValue, forKey: Self.selectedProviderKey) }
    }
    @Published private(set) var enabledProviderIDs: Set<AIProviderID> = Set(AIProviderID.allCases)

    private let api = UsageAPI()
    private let cache = UsageCache()
    private let decoder = JSONDecoder()
    private var timer: Timer?

    /// Refresh em andamento, se houver. Evita que o timer de 60s e um hover concorrente
    /// disparem 2 fetches ao mesmo tempo (e um mais lento sobrescrever o resultado do outro).
    private var inFlightRefresh: Task<Void, Never>?
    private let externalProviders: [any AIUsageProvider] = [
        GrokUsageProvider(), CodexUsageProvider(), AntigravityUsageProvider(), KimiUsageProvider()
    ]
    private var externalLastRefresh: [AIProviderID: Date] = [:]
    private var externalInFlight: Task<Void, Never>?
    private var externalForcePending = false
    private static let externalTTL: TimeInterval = 60

    var availableProviderSnapshots: [ProviderUsageSnapshot] {
        AIProviderID.allCases.compactMap { enabledProviderIDs.contains($0) ? providerSnapshots[$0] : nil }
    }

    var selectedProviderSnapshot: ProviderUsageSnapshot {
        providerSnapshots[selectedProviderID] ?? snapshot.providerSnapshot
    }

    /// Cache em memoria da conta logada (leitura sincrona de ~/.claude.json, que so cresce
    /// com o historico do Claude Code). Sem isto, CADA hover no notch (onHoverEnter chama
    /// refresh) pagaria disco+parse de novo na main thread; aqui so rele a cada 60s, mesmo
    /// ritmo do timer de fundo.
    private var cachedAccount: LoggedInAccount?
    private var cachedAccountAt: Date?
    private static let accountTTL: TimeInterval = 60

    private func currentAccountCached() -> LoggedInAccount {
        if let cachedAccount, let cachedAccountAt, Date().timeIntervalSince(cachedAccountAt) < Self.accountTTL {
            return cachedAccount
        }
        let account = AccountReader.currentAccount()
        cachedAccount = account
        cachedAccountAt = Date()
        return account
    }

    init() {
        restoreProviderPreferences()
    }

    /// Inicializa com um snapshot fixo, sem tocar rede. Usado pelo render headless de
    /// verificacao (SnapshotRenderer) pra montar o PanelView num estado deterministico.
    init(snapshot: UsageSnapshot, additionalProviderSnapshots: [ProviderUsageSnapshot] = []) {
        self.snapshot = snapshot
        self.providerSnapshots[.claude] = snapshot.providerSnapshot
        for provider in additionalProviderSnapshots {
            self.providerSnapshots[provider.id] = provider
        }
        restoreProviderPreferences()
    }

    func isProviderEnabled(_ id: AIProviderID) -> Bool {
        enabledProviderIDs.contains(id)
    }

    func setProvider(_ id: AIProviderID, enabled: Bool) {
        if enabled {
            enabledProviderIDs.insert(id)
        } else {
            enabledProviderIDs.remove(id)
            providerSnapshots.removeValue(forKey: id)
            if selectedProviderID == id { selectedProviderID = .claude }
        }
        UserDefaults.standard.set(enabledProviderIDs.map(\.rawValue).sorted(), forKey: Self.enabledProvidersKey)
        objectWillChange.send()
        if enabled { Task { await refreshExternalProviders(force: true) } }
    }

    private func restoreProviderPreferences() {
        if let raw = UserDefaults.standard.string(forKey: Self.selectedProviderKey),
           let selected = AIProviderID(rawValue: raw) {
            selectedProviderID = selected
        }
        if let saved = UserDefaults.standard.stringArray(forKey: Self.enabledProvidersKey) {
            enabledProviderIDs = Set(saved.compactMap(AIProviderID.init(rawValue:)))
            // Migração da integração removida Gemini CLI para o provider correto.
            if saved.contains("gemini") { enabledProviderIDs.insert(.antigravity) }
            enabledProviderIDs.insert(.claude)
        }
        migrateNewlyAddedProviders()
    }

    private static let knownProvidersKey = "wtf.lima.gauge.knownProviders"

    /// Liga providers novos do produto (Grok, etc.) uma vez no upgrade, sem religar
    /// o que o usuario desligou depois. Ver `migrateKnownProviders`.
    private func migrateNewlyAddedProviders() {
        let known = Set(UserDefaults.standard.stringArray(forKey: Self.knownProvidersKey) ?? [])
        let result = migrateKnownProviders(enabled: enabledProviderIDs, known: known)
        enabledProviderIDs = result.enabled
        UserDefaults.standard.set(result.known.sorted(), forKey: Self.knownProvidersKey)
        if result.changed || UserDefaults.standard.stringArray(forKey: Self.enabledProvidersKey) != enabledProviderIDs.map(\.rawValue).sorted() {
            UserDefaults.standard.set(enabledProviderIDs.map(\.rawValue).sorted(), forKey: Self.enabledProvidersKey)
        }
    }

    /// Dispara o primeiro refresh e o loop de ~60s (a rede em si e gated por TTL dentro do refresh).
    func start() {
        Task { await refresh() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { await self.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Refresh manual (botao do rodape): apaga o cache de usage (o proprio E o fast-path
    /// do plugin SwiftBar, senao o passo 1b de `loadUsage` devolve o snapshot velho do
    /// plugin como se fosse fresco) pra forcar um fetch ao vivo, depois roda o refresh
    /// normal (porta do "Refresh" do plugin, que faz `rm -f USAGE_CACHE` antes de re-render).
    func forceRefresh() async {
        cache.remove(cache.usageURL)
        cache.remove(cache.pluginUsageURL)
        externalLastRefresh.removeAll()
        await refresh()
    }

    /// Tambem chamavel diretamente no hover (gated por TTL, entao nao bate rede toda hora).
    /// Coalesce chamadas concorrentes: se ja tem um refresh rodando, so espera ele terminar
    /// em vez de comecar outro fetch em paralelo.
    func refresh() async {
        if let inFlightRefresh {
            await inFlightRefresh.value
            return
        }
        let task = Task { await performRefresh() }
        inFlightRefresh = task
        await task.value
        inFlightRefresh = nil
    }

    private func performRefresh() async {
        async let externalRefresh: Void = refreshExternalProviders(force: false)
        // Independente do Keychain (fonte separada, ~/.claude.json): mostra a conta logada
        // mesmo que o token de usage esteja ausente/expirado.
        let account = currentAccountCached()

        // off-main: readCredentials roda um subprocesso (`security`) e pode esperar um prompt
        // do Keychain na 1a vez; nao pode bloquear a MainActor.
        guard let creds = await Task.detached(priority: .utility, operation: {
            KeychainReader.readCredentials()
        }).value else {
            snapshot = .initial
            snapshot.account = account
            providerSnapshots[.claude] = snapshot.providerSnapshot
            await externalRefresh
            return
        }

        let outcome = await loadUsage(token: creds.accessToken)

        guard let resp = outcome.response else {
            // Sem nenhum cache utilizavel: so agora "expirado" faz sentido (nao ha nada pra mostrar).
            snapshot = UsageSnapshot(
                fiveHour: nil, sevenDay: nil, opus: nil, sonnet: nil,
                planLabel: "", stale: outcome.staleReason,
                state: outcome.expired ? .expired : .offline,
                fetchedAt: nil, account: account
            )
            providerSnapshots[.claude] = snapshot.providerSnapshot
            await externalRefresh
            return
        }

        // Ha uma resposta utilizavel (fresca ou cache antigo): nunca esconder os medidores so
        // porque o ultimo fetch deu 401/403 (porta do plugin: so bloqueia quando nao ha cache).
        let state: UsageState = outcome.staleReason != nil ? .offline : .ok

        // Nao bate na rede do profile se o usage ja veio stale (evita 2a chamada fadada).
        let profile = await loadProfile(token: creds.accessToken, allowFetch: outcome.staleReason == nil)
        let plan = planLabel(tier: profile?.tier, fallback: creds.subscriptionType)

        snapshot = UsageSnapshot(
            fiveHour: gauge(resp.fiveHour),
            sevenDay: gauge(resp.sevenDay),
            opus: gauge(resp.sevenDayOpus),
            sonnet: gauge(resp.sevenDaySonnet),
            planLabel: plan,
            stale: outcome.staleReason,
            state: state,
            fetchedAt: Date(),
            account: account,
            extraUsage: resp.extraUsage
        )
        providerSnapshots[.claude] = snapshot.providerSnapshot
        await externalRefresh
    }

    private func refreshExternalProviders(force: Bool) async {
        if let externalInFlight {
            if force { externalForcePending = true }
            await externalInFlight.value
            return
        }
        let task = Task { await performExternalRefresh(force: force) }
        externalInFlight = task
        await task.value
        externalInFlight = nil
        if externalForcePending {
            externalForcePending = false
            await refreshExternalProviders(force: true)
        }
    }

    private func performExternalRefresh(force: Bool) async {
        await withTaskGroup(of: ProviderUsageSnapshot?.self) { group in
            for provider in externalProviders where enabledProviderIDs.contains(provider.id) {
                if !force, let last = externalLastRefresh[provider.id], Date().timeIntervalSince(last) < Self.externalTTL {
                    continue
                }
                group.addTask {
                    return await provider.fetchUsage()
                }
            }
            for await result in group {
                if let result {
                    providerSnapshots[result.id] = result
                    externalLastRefresh[result.id] = Date()
                }
            }
        }
        if providerSnapshots[selectedProviderID] == nil {
            selectedProviderID = .claude
        }
    }

    // MARK: - Usage (cache + fetch + fallback)

    private func loadUsage(token: String) async -> UsageOutcome {
        // 1. cache proprio fresco e com janela ainda nao virada -> nao bate rede
        if let cached = cache.readFresh(cache.usageURL, ttl: UsageCache.usageTTL),
           let decoded = try? decoder.decode(UsageResponse.self, from: cached),
           !fiveHourResetPassed(decoded) {
            return UsageOutcome(response: decoded, staleReason: nil, expired: false)
        }

        // 1b. otimizacao opcional: fast-path no cache que o plugin SwiftBar ja mantem
        if let pluginData = cache.readFresh(cache.pluginUsageURL, ttl: UsageCache.usageTTL),
           let decoded = try? decoder.decode(UsageResponse.self, from: pluginData),
           !fiveHourResetPassed(decoded) {
            cache.write(cache.usageURL, data: pluginData)
            return UsageOutcome(response: decoded, staleReason: nil, expired: false)
        }

        // 2. fetch ao vivo
        do {
            let raw = try await api.fetchUsageRaw(token: token)
            guard let decoded = try? decoder.decode(UsageResponse.self, from: raw) else {
                return fallbackUsage(reason: "offline", expired: false)
            }
            cache.write(cache.usageURL, data: raw)
            return UsageOutcome(response: decoded, staleReason: nil, expired: false)
        } catch {
            let mapped = mapUsageError(error)
            return fallbackUsage(reason: mapped.reason, expired: mapped.expired)
        }
    }

    private func fallbackUsage(reason: String, expired: Bool) -> UsageOutcome {
        if let cached = cache.read(cache.usageURL),
           let decoded = try? decoder.decode(UsageResponse.self, from: cached) {
            return UsageOutcome(response: decoded, staleReason: reason, expired: expired)
        }
        return UsageOutcome(response: nil, staleReason: reason, expired: expired)
    }

    // MARK: - Profile (cache longo + fetch opcional)

    private func loadProfile(token: String, allowFetch: Bool) async -> ProfileResponse? {
        if let cached = cache.readFresh(cache.profileURL, ttl: UsageCache.profileTTL),
           let decoded = try? decoder.decode(ProfileResponse.self, from: cached) {
            return decoded
        }
        if allowFetch {
            do {
                let raw = try await api.fetchProfileRaw(token: token)
                if let decoded = try? decoder.decode(ProfileResponse.self, from: raw) {
                    cache.write(cache.profileURL, data: raw)
                    return decoded
                }
            } catch {
                // segue pro fallback do cache velho
            }
        }
        if let cached = cache.read(cache.profileURL),
           let decoded = try? decoder.decode(ProfileResponse.self, from: cached) {
            return decoded
        }
        return nil
    }

    // MARK: - Mapeamento

    private func gauge(_ node: UsageNode?) -> Gauge? {
        guard let node, let utilization = node.utilization else { return nil }
        // .toNearestOrEven casa com o round() do Python (round-half-to-even) do plugin de origem,
        // senao um valor .5 exato (ex. 62.5) arredonda pra lados diferentes nos dois.
        return Gauge(utilizationPct: Int(utilization.rounded(.toNearestOrEven)), resetsAt: parseISO8601(node.resetsAt))
    }
}
