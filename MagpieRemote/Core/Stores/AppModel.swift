import Foundation
import Observation
import Network

/// 全局应用状态：当前连接、API 客户端、主数据 state。经 `.environment()` 注入。
@Observable
@MainActor
final class AppModel {
    enum Phase: Sendable {
        case idle, loading, loaded, error
    }

    var activeID: UUID?
    var activeName: String = ""
    var activeURL: URL?
    private(set) var client: MagpieAPIClient?
    var state: StateDTO?
    var phase: Phase = .idle
    var errorMessage: String?
    var isRefreshing = false
    /// 最近一次从 `/api/state` 或 `/api/settings` 获取到的有效 USD→CNY 汇率缓存。
    private(set) var cachedFXRate: Double?

    private let defaults: UserDefaults
    private let lastActiveIDKey = "magpie_last_active_connection_id"
    enum Connectivity { case online, reconnecting, offline }
    private(set) var connectivity: Connectivity = .offline
    private(set) var lastSync: Date?
    private(set) var sessionID = UUID()
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var recovery: Task<Void, Never>?
    @ObservationIgnored private var retrySeconds = 2
    @ObservationIgnored private var pathAvailable: Bool?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.removeObject(forKey: "magpie_last_valid_fx_rate")
    }

    private func positiveRate(_ value: Double?) -> Double? {
        guard let value, value > 0, value.isFinite else { return nil }
        return value
    }

    private func recordFXRateIfValid(_ value: Double?) {
        guard let valid = positiveRate(value) else { return }
        cachedFXRate = valid
    }

    /// 当前全局生效的计价货币与汇率配置（驱动所有视图的金额与符号响应式刷新）。
    var currency: MagpieCurrency {
        let code = state?.settings?.currency
        let rate = positiveRate(state?.fx?.rate)
            ?? positiveRate(state?.settings?.fx?.rate)
            ?? positiveRate(cachedFXRate)
        return MagpieCurrency(currencyCode: code, fxRate: rate)
    }

    var lastActiveID: UUID? {
        get {
            guard let str = defaults.string(forKey: lastActiveIDKey) else { return nil }
            return UUID(uuidString: str)
        }
        set {
            if let newValue {
                defaults.set(newValue.uuidString, forKey: lastActiveIDKey)
            } else {
                defaults.removeObject(forKey: lastActiveIDKey)
            }
        }
    }

    var hasSnapshot: Bool { activeID != nil && state != nil }
    var isConnected: Bool { hasSnapshot && connectivity == .online }

    /// 激活一个连接：从 Keychain 取 Key → 登录 → 拉取 state。
    func activate(id: UUID, name: String, urlString: String) async {
        resetSession()
        activeID = id
        activeName = name
        guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil else {
            phase = .error
            errorMessage = APIError.invalidURL.errorDescription
            return
        }
        guard let key = KeychainStore.read(for: id.uuidString), !key.isEmpty else {
            phase = .error
            errorMessage = String(localized: "缺少 Web Key，请编辑该连接。")
            return
        }
        activeURL = url

        var tlsMaterial: ClientTLSMaterial?
        if let bundle = ClientCertificateStore.load(for: id.uuidString) {
            do {
                tlsMaterial = try ClientCertificateStore.makeTLSMaterial(from: bundle, account: id.uuidString)
            } catch {
                phase = .error
                errorMessage = (error as? ClientCertificateError)?.errorDescription ?? error.localizedDescription
                return
            }
        }

        let client = MagpieAPIClient(baseURL: url, key: key, tlsMaterial: tlsMaterial)
        await start(client)
    }

    func activate(id: UUID, name: String, client: MagpieAPIClient) async {
        resetSession()
        activeID = id
        activeName = name
        activeURL = client.baseURL
        await start(client)
    }

    private func start(_ client: MagpieAPIClient) async {
        self.client = client
        client.observeLoss { [weak self, weak client] in
            Task { @MainActor in
                guard let self, let client, self.client === client, client.isOffline,
                      self.connectivity == .online else { return }
                self.lostConnection()
            }
        }
        phase = .loading
        await refresh()
    }

    func refresh() async {
        guard let client else { return }
        let token = UUID()
        revision = token
        let initial = state == nil
        if connectivity != .online {
            connectivity = .reconnecting
            client.setOffline(true)
        }
        isRefreshing = true
        defer {
            if revision == token {
                isRefreshing = false
                scheduleRecovery()
            }
        }
        do {
            let loaded = try await client.fetchState(login: initial)
            guard revision == token, self.client === client else { return }
            try Task.checkCancellation()
            client.setOffline(false)
            connectivity = .online
            retrySeconds = 2
            errorMessage = nil
            apply(loaded)
            if initial {
                lastActiveID = activeID
                MagpieHaptics.success()
            }
            await hydrateFXFromSettingsIfNeeded(client: client, token: token)
        } catch {
            guard revision == token, self.client === client else { return }
            if APIError.isCancellation(error) {
                if connectivity == .reconnecting { connectivity = .offline }
                if initial { phase = .idle }
                return
            }
            errorMessage = APIError.message(for: error)
            if initial {
                phase = .error
                MagpieHaptics.error()
            }
            client.setOffline(true)
            connectivity = .offline
        }
    }

    private func lostConnection() {
        guard let client else { return }
        revision = UUID()
        isRefreshing = false
        client.setOffline(true)
        connectivity = .offline
        if state == nil { phase = .error }
        errorMessage = APIError.offline.errorDescription
        scheduleRecovery()
    }

    func setForeground(_ active: Bool) {
        guard active != (monitor != nil) else { return }
        recovery?.cancel()
        recovery = nil
        monitor?.cancel()
        monitor = nil
        pathAvailable = nil
        guard active else {
            if connectivity == .reconnecting { connectivity = .offline }
            return
        }
        let source = NWPathMonitor()
        monitor = source
        source.pathUpdateHandler = { [weak self, weak source] path in
            let available = path.status != .unsatisfied
            Task { @MainActor in
                guard let self, let source, self.monitor === source else { return }
                self.pathAvailable = available
                if available {
                    self.retrySeconds = 2
                    if !self.isRefreshing { self.scheduleRecovery(immediate: true) }
                } else {
                    self.lostConnection()
                }
            }
        }
        source.start(queue: DispatchQueue(label: "magpie.connection.path"))
    }

    private func scheduleRecovery(immediate: Bool = false) {
        recovery?.cancel()
        guard monitor != nil, pathAvailable != false, client != nil else { return }
        guard immediate || !isConnected else { return }
        let delay = immediate ? 0 : retrySeconds
        if !immediate && !isConnected { retrySeconds = min(60, retrySeconds * 2) }
        recovery = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, let self, !self.isRefreshing else { return }
            await self.refresh()
        }
    }

    /// 应用一次写操作返回的最新 state。
    func apply(_ newState: StateDTO) {
        recordFXRateIfValid(newState.fx?.rate ?? newState.settings?.fx?.rate)
        lastSync = Date()
        state = newState
        phase = .loaded
    }

    /// 同步设置页加载或修改后的最新 `SettingsDTO`（即时更新 `currency` 与 `fx`）。
    func syncSettings(_ settings: SettingsDTO) {
        recordFXRateIfValid(settings.fx?.rate)
        if state != nil {
            state?.settings = settings
            if let fx = settings.fx, positiveRate(fx.rate) != nil {
                state?.fx = fx
            }
        }
    }

    /// 本地按新顺序重排当前 `state.agents`，与 `/api/agents/arrange` 响应即时保持一致。
    func applyAgentOrder(_ order: [String]) {
        guard var current = state?.agents, !current.isEmpty else { return }
        let byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        var seen = Set<String>()
        var sorted: [AgentDTO] = []
        for id in order where seen.insert(id).inserted {
            if let agent = byID[id] {
                sorted.append(agent)
            }
        }
        for agent in current where seen.insert(agent.id).inserted {
            sorted.append(agent)
        }
        current = sorted
        state?.agents = current
    }

    /// 当计价货币为 `cny` 但 `/api/state` 暂未携带有效 `fx.rate` 时，主动从 `/api/settings` 补齐汇率。
    private func hydrateFXFromSettingsIfNeeded(client: MagpieAPIClient, token: UUID) async {
        let code = state?.settings?.currency?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard code == "cny",
              positiveRate(state?.fx?.rate) == nil,
              positiveRate(state?.settings?.fx?.rate) == nil
        else { return }
        if let settings = try? await client.send(.get("/api/settings"), as: SettingsDTO.self),
           self.client === client, revision == token, !Task.isCancelled, !client.isOffline {
            syncSettings(settings)
        }
    }

    private func resetSession() {
        recovery?.cancel()
        recovery = nil
        retrySeconds = 2
        sessionID = UUID()
        revision = UUID()
        client?.invalidate()
        cachedFXRate = nil
        lastSync = nil
        isRefreshing = false
        connectivity = .offline
        activeID = nil
        activeName = ""
        activeURL = nil
        client = nil
        state = nil
        phase = .idle
        errorMessage = nil
    }

    func disconnect() {
        resetSession()
        lastActiveID = nil
    }
}
