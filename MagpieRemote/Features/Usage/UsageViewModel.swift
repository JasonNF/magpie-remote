import Foundation
import Observation

@Observable
@MainActor
final class UsageViewModel {
    enum UsageTab: String, CaseIterable, Identifiable {
        case overview
        case requests
        case sessions
        case context

        var id: String { rawValue }

        var title: String {
            switch self {
            case .overview: return String(localized: "总览")
            case .requests: return String(localized: "请求")
            case .sessions: return String(localized: "会话")
            case .context: return String(localized: "上下文")
            }
        }

        var icon: String {
            switch self {
            case .overview: return "square.grid.2x2.fill"
            case .requests: return "list.bullet.rectangle"
            case .sessions: return "bubble.left.and.bubble.right.fill"
            case .context: return "rectangle.split.3x1.fill"
            }
        }
    }

    var usage: UsageDTO?
    var quotas: [QuotaItemDTO] = []
    var spendCaps: [SpendCapCardDTO] = []
    var heatmap: UsageHeatmapDTO?
    var ledger: UsageLedgerDTO?
    var sessions: [SessionDTO] = []
    var context: UsageContextDTO?
    var tune: TuneStateDTO?
    var archiveState: ArchiveStateDTO?

    var period = "today" {
        didSet { if oldValue != period { invalidateReads() } }
    }
    var tab: UsageTab = .overview {
        didSet { if oldValue != tab { invalidateReads() } }
    }

    func invalidateReads() {
        loadID = UUID()
        ledgerID = UUID()
        heatID = UUID()
        contextID = UUID()
        sessionID = UUID()
        tuneID = UUID()
        quotaID = UUID()
        isLoading = false
        isLedgerLoading = false
        isHeatmapLoading = false
        isSessionsLoading = false
        isContextLoading = false
        isRefreshingQuota = false
    }
    /// 概览统计是否包含本地 Agent 会话调用（`via=all`），关闭表示仅统计经由 magpie 网关。
    var viaAll = true
    var isLoading = false
    var isLedgerLoading = false
    var isHeatmapLoading = false
    var isContextLoading = false
    var isSessionsLoading = false
    var errorMessage: String?

    // 请求筛选
    var ledgerQuery = ""
    var ledgerFailedOnly = false
    var ledgerRetriedOnly = false
    var ledgerProvider = ""
    var ledgerAgent = ""
    var ledgerPurpose = ""
    var serverTimeZone = ""
    var ledgerOffset = 0
    var ledgerTotal = 0
    var ledgerHasMore = false

    let pageSize = 50

    private var effectiveTimeZone: String {
        serverTimeZone.isEmpty ? TimeZone.current.identifier : serverTimeZone
    }

    @ObservationIgnored private var loadID = UUID()
    @ObservationIgnored private var quotaID = UUID()
    @ObservationIgnored private var ledgerID = UUID()
    @ObservationIgnored private var heatID = UUID()
    @ObservationIgnored private var sessionID = UUID()
    @ObservationIgnored private var contextID = UUID()
    @ObservationIgnored private var tuneID = UUID()
    private(set) var quotaUpdatedAt: Date?
    private(set) var quotaFailed = false
    private(set) var creditModels: [String: [ProviderModelDTO]] = [:]

    private var filters: [String] {
        [period, effectiveTimeZone, ledgerQuery, String(ledgerFailedOnly), String(ledgerRetriedOnly),
         ledgerProvider, ledgerAgent, ledgerPurpose, ledgerComputer, ledgerLabel]
    }

    func load(client: MagpieAPIClient, resetLedger: Bool = false) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        loadID = id
        if !isRefreshingQuota { quotaID = UUID() }
        let previousQuota = quotaID
        let previousLedger = ledgerID
        let scope = (tab, period, viaAll, effectiveTimeZone)
        func current() -> Bool {
            !Task.isCancelled && id == loadID && scope == (tab, period, viaAll, effectiveTimeZone)
        }
        isLoading = true
        errorMessage = nil
        defer { if id == loadID { isLoading = false } }
        do {
            var usageQuery = [
                URLQueryItem(name: "period", value: period),
                URLQueryItem(name: "tz", value: effectiveTimeZone)
            ]
            if viaAll {
                usageQuery.append(URLQueryItem(name: "via", value: "all"))
            }
            let usage: UsageDTO = try await client.send(
                .get("/api/usage", query: usageQuery),
                as: UsageDTO.self,
                timeout: 60
            )
            guard current() else { return }
            self.usage = usage
        } catch {
            guard current() else { return }
            errorMessage = APIError.message(for: error)
        }
        if quotaID == previousQuota && !isRefreshingQuota {
            await fetchQuotas(client: client)
        }
        guard current() else { return }
        if let cards = try? await client.send(.get("/api/usage/spendcaps"), as: [SpendCapCardDTO].self, timeout: 30), current() {
            spendCaps = cards
        }
        if resetLedger && current() && previousLedger == ledgerID {
            await loadLedger(client: client, reset: true)
        }
    }

    private func fetchQuotas(client: MagpieAPIClient, provider: String? = nil) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        quotaID = id
        isRefreshingQuota = provider != nil
        defer { if quotaID == id { isRefreshingQuota = false } }
        let endpoint = provider.map {
            Endpoint(path: "/api/usage/quotas/refresh", method: .post, query: [URLQueryItem(name: "provider", value: $0)])
        } ?? .get("/api/usage/quotas")
        do {
            let result = try await client.send(endpoint, as: [QuotaItemDTO].self, timeout: 60)
            guard !Task.isCancelled, id == quotaID else { return }
            quotas = result
            quotaFailed = client.isOffline
            guard !client.isOffline else { return }
            quotaUpdatedAt = Date()
            creditModels = [:]
            isRefreshingQuota = false
            let ids = Set(result.filter { $0.buddyKind != nil }.map(\.provider))
            guard tab == .overview, !ids.isEmpty,
                  let response = try? await client.send(.get("/api/providers"), as: ProvidersResponseDTO.self, timeout: 30),
                  !Task.isCancelled, id == quotaID else { return }
            for provider in response.providers where ids.contains(provider.id) {
                creditModels[provider.id] = provider.models?.filter { $0.peakHours?.credits == true }
            }
        } catch {
            guard !Task.isCancelled, id == quotaID else { return }
            quotaFailed = true
        }
    }

    func loadRecap(client: MagpieAPIClient, year: Int) async -> UsageRecapDTO? {
        do {
            return try await client.send(
                .get("/api/usage/recap", query: [
                    URLQueryItem(name: "year", value: "\(year)"),
                    URLQueryItem(name: "tz", value: effectiveTimeZone)
                ]),
                as: UsageRecapDTO.self,
                timeout: 60
            )
        } catch {
            errorMessage = APIError.message(for: error)
            return nil
        }
    }

    func loadLedger(client: MagpieAPIClient, reset: Bool, page: Int = 1) async {
        guard !Task.isCancelled, reset || (ledgerHasMore && !isLedgerLoading) else { return }
        let offset = reset ? (max(1, min(page, Int.max / pageSize)) - 1) * pageSize : ledgerOffset
        let id = UUID()
        ledgerID = id
        let queryFilters = filters
        if reset {
            ledgerHasMore = false
            ledger = nil
            ledgerTotal = 0
            ledgerOffset = 0
        }
        isLedgerLoading = true
        defer { if id == ledgerID { isLedgerLoading = false } }
        do {
            var query = [
                URLQueryItem(name: "period", value: period),
                URLQueryItem(name: "offset", value: "\(offset)"),
                URLQueryItem(name: "limit", value: "\(pageSize)"),
                URLQueryItem(name: "tz", value: effectiveTimeZone)
            ]
            let q = ledgerQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty { query.append(URLQueryItem(name: "q", value: q)) }
            if ledgerFailedOnly { query.append(URLQueryItem(name: "failed", value: "1")) }
            if ledgerRetriedOnly { query.append(URLQueryItem(name: "retried", value: "1")) }
            if !ledgerProvider.isEmpty { query.append(URLQueryItem(name: "provider", value: ledgerProvider)) }
            if !ledgerAgent.isEmpty { query.append(URLQueryItem(name: "agent", value: ledgerAgent)) }
            if !ledgerPurpose.isEmpty { query.append(URLQueryItem(name: "purpose", value: ledgerPurpose)) }
            if !ledgerComputer.isEmpty { query.append(URLQueryItem(name: "computer", value: ledgerComputer)) }
            if !ledgerLabel.isEmpty { query.append(URLQueryItem(name: "label", value: ledgerLabel)) }

            let response: UsageLedgerDTO = try await client.send(
                .get("/api/usage/requests", query: query),
                as: UsageLedgerDTO.self,
                timeout: 60
            )
            guard !Task.isCancelled, ledgerID == id, filters == queryFilters else { return }
            let rows = response.rows ?? []
            if reset || ledger == nil {
                self.ledger = response
            } else if var existing = self.ledger {
                existing.rows = (existing.rows ?? []) + rows
                existing.tools = response.tools
                self.ledger = existing
            }
            ledgerOffset = offset + rows.count
            ledgerTotal = response.total ?? ledgerTotal
            ledgerHasMore = rows.count >= pageSize && ledgerOffset < (response.total ?? 0)
        } catch {
            guard !Task.isCancelled, ledgerID == id, filters == queryFilters else { return }
            errorMessage = APIError.message(for: error)
        }
    }

    func loadHeatmap(client: MagpieAPIClient) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        heatID = id
        let queryFilters = filters
        heatmap = nil
        isHeatmapLoading = true
        defer { if heatID == id { isHeatmapLoading = false } }
        do {
            var query: [URLQueryItem] = [
                URLQueryItem(name: "tz", value: effectiveTimeZone)
            ]
            let q = ledgerQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty { query.append(URLQueryItem(name: "q", value: q)) }
            if ledgerFailedOnly { query.append(URLQueryItem(name: "failed", value: "1")) }
            if ledgerRetriedOnly { query.append(URLQueryItem(name: "retried", value: "1")) }
            if !ledgerProvider.isEmpty { query.append(URLQueryItem(name: "provider", value: ledgerProvider)) }
            if !ledgerAgent.isEmpty { query.append(URLQueryItem(name: "agent", value: ledgerAgent)) }
            if !ledgerPurpose.isEmpty { query.append(URLQueryItem(name: "purpose", value: ledgerPurpose)) }
            if !ledgerComputer.isEmpty { query.append(URLQueryItem(name: "computer", value: ledgerComputer)) }
            if !ledgerLabel.isEmpty { query.append(URLQueryItem(name: "label", value: ledgerLabel)) }
            let response = try await client.send(
                .get("/api/usage/heatmap", query: query),
                as: UsageHeatmapDTO.self,
                timeout: 60
            )
            guard !Task.isCancelled, heatID == id, queryFilters == filters else { return }
            heatmap = response
        } catch {
            guard !Task.isCancelled, heatID == id, queryFilters == filters else { return }
            // 热力图失败不覆盖其他数据
        }
    }

    var ledgerComputer = ""
    var ledgerLabel = ""

    /// 请求账本直接跳转到指定页（1-indexed，`3467bc9`）。
    func loadLedgerPage(client: MagpieAPIClient, page: Int) async {
        await loadLedger(client: client, reset: true, page: page)
    }

    func loadSessions(client: MagpieAPIClient) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        sessionID = id
        isSessionsLoading = true
        defer { if sessionID == id { isSessionsLoading = false } }
        do {
            let response: SessionsResponseDTO = try await client.send(
                .get("/api/sessions"),
                as: SessionsResponseDTO.self,
                timeout: MagpieAPIClient.sessionListTimeout
            )
            guard !Task.isCancelled, sessionID == id else { return }
            sessions = response.sessions
        } catch {
            guard !Task.isCancelled, sessionID == id else { return }
            errorMessage = APIError.message(for: error)
        }
    }

    func loadContext(client: MagpieAPIClient) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        contextID = id
        isContextLoading = true
        defer { if contextID == id { isContextLoading = false } }
        do {
            let response = try await client.send(
                .get("/api/context", query: [URLQueryItem(name: "days", value: "30")]),
                as: UsageContextDTO.self,
                timeout: 60
            )
            guard !Task.isCancelled, contextID == id else { return }
            context = response
        } catch {
            guard !Task.isCancelled, contextID == id else { return }
            errorMessage = APIError.message(for: error)
        }
    }

    /// 官方的上下文优化建议（`GET /api/tune?days=`）。
    func loadTune(client: MagpieAPIClient, days: Int = 30) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        tuneID = id
        do {
            let response = try await client.send(
                .get("/api/tune", query: [URLQueryItem(name: "days", value: "\(days)")]),
                as: TuneStateDTO.self,
                timeout: 60
            )
            guard !Task.isCancelled, tuneID == id else { return }
            tune = response
        } catch {
            guard !Task.isCancelled, tuneID == id else { return }
            // 建议失败不覆盖上下文卡片
        }
    }

    /// 采用一条建议（`POST /api/tune/apply`）。
    func applyTune(client: MagpieAPIClient, agent: String, advice: TuneAdviceDTO) async -> Bool {
        guard let value = advice.proposedValue else { return false }
        return await tuneChange(
            client: client,
            path: "/api/tune/apply",
            agent: agent,
            advice: advice,
            value: value
        )
    }

    /// 撤销一条建议（`POST /api/tune/undo`）。
    func undoTune(client: MagpieAPIClient, agent: String, advice: TuneAdviceDTO) async -> Bool {
        await tuneChange(client: client, path: "/api/tune/undo", agent: agent, advice: advice, value: "")
    }

    /// 接管 Codex `config.toml` 中原有的压缩阈值（`POST /api/tune/takeover`）。
    func takeOverTune(client: MagpieAPIClient, agent: String) async -> Bool {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        do {
            struct Body: Encodable { let Agent: String }
            _ = try await client.sendData(
                try Endpoint.post("/api/tune/takeover", body: Body(Agent: agent))
            )
            await loadTune(client: client)
            MagpieHaptics.success()
            return true
        } catch {
            errorMessage = APIError.message(for: error)
            return false
        }
    }

    var isWarmingAll = false
    var warmAllMessage: String?

    /// 一键预热指定订阅类型（`"codex"` / `"claude"`）的所有待预热账号（`POST /api/warm-all`）。
    func warmAll(client: MagpieAPIClient, agents: [String]) async {
        let targets = agents.filter { $0 == "codex" || $0 == "claude" }
        guard !targets.isEmpty else {
            warmAllMessage = String(localized: "当前没有支持预热的订阅账号")
            return
        }
        isWarmingAll = true
        warmAllMessage = nil
        errorMessage = nil
        defer { isWarmingAll = false }

        struct Body: Encodable { let Agent: String }
        var allResults: [WarmAllResultDTO] = []
        var requestErrors: [String] = []

        for agent in targets {
            do {
                let res: WarmAllResponseDTO = try await client.send(
                    .post("/api/warm-all", body: Body(Agent: agent)),
                    as: WarmAllResponseDTO.self,
                    timeout: 120
                )
                allResults.append(contentsOf: res.results)
            } catch {
                guard let msg = APIError.message(for: error) else { return }
                requestErrors.append("\(agent): \(msg)")
            }
        }

        if allResults.isEmpty, !requestErrors.isEmpty {
            errorMessage = requestErrors.joined(separator: "；")
            return
        }

        let okCount = allResults.filter(\.isWarmed).count
        let errCount = allResults.filter { !($0.error ?? "").isEmpty }.count + requestErrors.count
        let skipCount = allResults.filter { !($0.skip ?? "").isEmpty && ($0.error ?? "").isEmpty }.count
        if okCount == 0 && errCount == 0 {
            warmAllMessage = skipCount > 0
                ? String(localized: "全部 \(skipCount) 个账号窗口均已运行中")
                : String(localized: "当前没有需要预热的账号")
        } else if errCount == 0 {
            warmAllMessage = String(localized: "已预热 \(okCount) 个账号")
            MagpieHaptics.success()
        } else {
            warmAllMessage = String(localized: "预热完成：\(okCount) 成功，\(errCount) 失败")
        }
        await fetchQuotas(client: client)
    }

    private func tuneChange(
        client: MagpieAPIClient,
        path: String,
        agent: String,
        advice: TuneAdviceDTO,
        value: String
    ) async -> Bool {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        do {
            struct Body: Encodable {
                let Agent: String
                let Knob: String
                let Model: String
                let Value: String
            }
            _ = try await client.sendData(
                try Endpoint.post(
                    path,
                    body: Body(Agent: agent, Knob: advice.knob, Model: advice.model ?? "", Value: value)
                )
            )
            await loadTune(client: client)
            MagpieHaptics.success()
            return true
        } catch {
            errorMessage = APIError.message(for: error)
            return false
        }
    }

    /// 刷新单张配额卡（官方 `POST /api/usage/quotas/refresh?provider=`）。
    func refreshQuota(client: MagpieAPIClient, provider: String) async {
        await fetchQuotas(client: client, provider: provider)
    }

    var isRefreshingQuota = false

    /// 运行插件配额卡上的自定义操作（官方 `POST /api/usage/plugin-action`）。
    func runPluginAction(client: MagpieAPIClient, provider: String, user: String, id: String) async -> UsagePluginActionResponseDTO? {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        do {
            struct Body: Encodable {
                let provider: String
                let user: String
                let id: String
            }
            let res = try await client.send(
                try Endpoint.post("/api/usage/plugin-action", body: Body(provider: provider, user: user, id: id)),
                as: UsagePluginActionResponseDTO.self,
                timeout: 120
            )
            await refreshQuota(client: client, provider: provider)
            MagpieHaptics.success()
            return res
        } catch {
            errorMessage = APIError.message(for: error)
            return nil
        }
    }

    /// 官方「清除用量」：此前计入的调用不再出现在用量页（记录仍在磁盘上）。
    func clearUsage(client: MagpieAPIClient, provider: String = "", model: String = "") async -> Bool {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        do {
            struct Body: Encodable {
                let Provider: String
                let Model: String
            }
            _ = try await client.sendData(
                try Endpoint.post("/api/usage/clear", body: Body(Provider: provider, Model: model))
            )
            await load(client: client, resetLedger: true)
            return true
        } catch {
            errorMessage = APIError.message(for: error)
            return false
        }
    }

    /// 官方「导出账本 CSV 到服务器 Downloads」。
    func exportLedger(client: MagpieAPIClient) async -> UsageExportResultDTO? {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        var query = [
            URLQueryItem(name: "period", value: period),
            URLQueryItem(name: "tz", value: effectiveTimeZone)
        ]
        let q = ledgerQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { query.append(URLQueryItem(name: "q", value: q)) }
        if ledgerFailedOnly { query.append(URLQueryItem(name: "failed", value: "1")) }
        if ledgerRetriedOnly { query.append(URLQueryItem(name: "retried", value: "1")) }
        if !ledgerProvider.isEmpty { query.append(URLQueryItem(name: "provider", value: ledgerProvider)) }
        if !ledgerAgent.isEmpty { query.append(URLQueryItem(name: "agent", value: ledgerAgent)) }
        if !ledgerPurpose.isEmpty { query.append(URLQueryItem(name: "purpose", value: ledgerPurpose)) }
        do {
            return try await client.send(
                Endpoint(path: "/api/usage/requests/export", method: .post, query: query),
                as: UsageExportResultDTO.self,
                timeout: 120
            )
        } catch {
            errorMessage = APIError.message(for: error)
            return nil
        }
    }

    /// 官方账本 CSV（`/api/usage/requests.csv`），按当前筛选。
    func fetchLedgerCSV(client: MagpieAPIClient) async -> String? {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        var query = [
            URLQueryItem(name: "period", value: period),
            URLQueryItem(name: "tz", value: effectiveTimeZone)
        ]
        let q = ledgerQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { query.append(URLQueryItem(name: "q", value: q)) }
        if ledgerFailedOnly { query.append(URLQueryItem(name: "failed", value: "1")) }
        if ledgerRetriedOnly { query.append(URLQueryItem(name: "retried", value: "1")) }
        if !ledgerProvider.isEmpty { query.append(URLQueryItem(name: "provider", value: ledgerProvider)) }
        if !ledgerAgent.isEmpty { query.append(URLQueryItem(name: "agent", value: ledgerAgent)) }
        if !ledgerPurpose.isEmpty { query.append(URLQueryItem(name: "purpose", value: ledgerPurpose)) }
        do {
            let data = try await client.sendData(
                Endpoint(path: "/api/usage/requests.csv", method: .get, query: query),
                timeout: 120
            )
            return String(data: data, encoding: .utf8)
        } catch {
            errorMessage = APIError.message(for: error)
            return nil
        }
    }

    var isOperating = false

    // MARK: - 实时流量（官方 `/api/usage/traffic`）
    var trafficText = ""
    @ObservationIgnored private var trafficID = UUID()
    private var trafficSamples: [(at: Date, up: Int64, down: Int64)] = []

    // SwiftUI 的 .task 持有整个循环。旧任务即使迟到也不能清理新任务的采样。
    func pollTraffic(
        sleep: @MainActor (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        visible: @MainActor () -> Bool,
        fetch: @MainActor () async throws -> UsageTrafficDTO
    ) async {
        guard !Task.isCancelled, visible() else { return }
        let id = UUID()
        trafficID = id
        clearTraffic()
        defer { if id == trafficID { clearTraffic() } }
        var delay = 1
        while !Task.isCancelled && id == trafficID && visible() {
            do {
                let traffic = try await fetch()
                guard !Task.isCancelled, id == trafficID, visible() else { return }
                guard let up = traffic.up, let down = traffic.down, up >= 0, down >= 0 else {
                    throw URLError(.cannotParseResponse)
                }
                recordTraffic(up: up, down: down, requests: traffic.requests ?? 0)
                delay = 1
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, id == trafficID, visible() else { return }
                clearTraffic()
                delay = min(delay * 2, 30)
            }
            do { try await sleep(delay) } catch { return }
        }
    }

    private func clearTraffic() {
        trafficSamples = []
        trafficText = ""
    }

    private func recordTraffic(up: Int64, down: Int64, requests: Int) {
        let now = Date()
        if let last = trafficSamples.last, up < last.up || down < last.down {
            // 网关重启后计数从头开始
            trafficSamples = []
        }
        trafficSamples.append((now, up, down))
        while trafficSamples.count > 2,
              now.timeIntervalSince(trafficSamples[1].at) >= 3 {
            trafficSamples.removeFirst()
        }
        guard let first = trafficSamples.first else { return }
        let dt = now.timeIntervalSince(first.at)
        let upRate = dt > 0 ? Double(up - first.up) / dt : 0
        let downRate = dt > 0 ? Double(down - first.down) / dt : 0
        if requests == 0 && upRate <= 0 && downRate <= 0 {
            trafficText = ""
        } else if dt > 0 {
            trafficText = "↑ \(Self.byteRate(upRate))/s · ↓ \(Self.byteRate(downRate))/s"
        } else {
            trafficText = ""
        }
    }

    private static func byteRate(_ value: Double) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1f MB", value / 1_000_000)
        }
        if value >= 1_000 {
            return String(format: "%.0f KB", value / 1_000)
        }
        return String(format: "%.0f B", value)
    }

    func reloadForTab(client: MagpieAPIClient) async {
        guard !Task.isCancelled else { return }
        switch tab {
        case .overview:
            await load(client: client)
        case .requests:
            async let stats: Void = load(client: client)
            await reloadFilters(client: client)
            await stats
        case .sessions:
            await loadSessions(client: client)
        case .context:
            async let advice: Void = loadTune(client: client)
            await loadContext(client: client)
            await advice
        }
    }

    func reloadFilters(client: MagpieAPIClient) async {
        guard !Task.isCancelled, tab == .requests else { return }
        errorMessage = nil
        async let heat: Void = loadHeatmap(client: client)
        await loadLedger(client: client, reset: true)
        await heat
    }

    var ledgerRows: [UsageLedgerRowDTO] { ledger?.rows ?? [] }
    var ledgerProviders: [UsageNamedDTO] { ledger?.providers ?? [] }
    var ledgerAgents: [UsageNamedDTO] { ledger?.agents ?? [] }

    // MARK: - Web 1:1 对齐的核心 KPI 辅助指标
    var ledgerTotalTokens: Int {
        (ledger?.input ?? usage?.input ?? 0) + (ledger?.output ?? usage?.output ?? 0) + (ledger?.cacheRead ?? usage?.cache_read ?? 0)
    }

    var ledgerInputTokens: Int {
        ledger?.input ?? usage?.input ?? 0
    }

    var ledgerOutputTokens: Int {
        ledger?.output ?? usage?.output ?? 0
    }

    var ledgerCacheTokens: Int {
        (ledger?.cacheRead ?? usage?.cache_read ?? 0) + (ledger?.cacheWrite ?? usage?.cache_write ?? 0)
    }

    var ledgerTotalCalls: Int {
        ledger?.calls ?? usage?.calls ?? 0
    }

    var ledgerErrorCalls: Int {
        usage?.errors ?? 0
    }

    var ledgerRetriedCalls: Int {
        usage?.retried ?? 0
    }

    var ledgerSuccessRate: Double? {
        let total = ledgerTotalCalls
        guard total > 0 else { return nil }
        let errors = ledgerErrorCalls
        let rate = 1.0 - (Double(errors) / Double(total))
        return max(0.0, min(1.0, rate))
    }

    var ledgerCacheHitRate: Double? {
        let read = ledger?.cacheRead ?? usage?.cache_read ?? 0
        let inp = ledger?.input ?? usage?.input ?? 0
        let sum = read + inp
        guard sum > 0 else { return nil }
        return Double(read) / Double(sum)
    }

    var sessionTokenTotal: Int {
        sessions.reduce(0) { $0 + $1.totalTokens }
    }

    var sessionCostTotal: Double {
        sessions.reduce(0) { $0 + $1.effectiveCost }
    }

    /// 保存订阅额度卡片的展示顺序（官方 `POST /api/usage/arrange`，按 `provider` 标识排序）。
    func arrangeQuotas(client: MagpieAPIClient, order: [String]) async -> SettingsDTO? {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        do {
            struct Body: Encodable { let order: [String] }
            let data = try await client.sendData(
                try Endpoint.post("/api/usage/arrange", body: Body(order: order))
            )
            let updated = try JSONDecoder().decode(SettingsDTO.self, from: data)
            MagpieHaptics.success()
            return updated
        } catch {
            errorMessage = APIError.message(for: error)
            return nil
        }
    }

    /// 按服务端 `usageOrder`（以 `provider` 为键）重排配额卡片，同提供方多账号保持相对顺序，未列出的追加在末尾。
    nonisolated static func orderedQuotas(_ quotas: [QuotaItemDTO], by usageOrder: [String]?) -> [QuotaItemDTO] {
        guard let usageOrder, !usageOrder.isEmpty, quotas.count > 1 else { return quotas }
        var buckets: [String: [QuotaItemDTO]] = [:]
        var originalProviders: [String] = []
        for item in quotas {
            if buckets[item.provider] == nil {
                originalProviders.append(item.provider)
            }
            buckets[item.provider, default: []].append(item)
        }
        var seen = Set<String>()
        var out: [QuotaItemDTO] = []
        for provider in usageOrder where seen.insert(provider).inserted {
            if let list = buckets[provider] {
                out.append(contentsOf: list)
            }
        }
        for provider in originalProviders where seen.insert(provider).inserted {
            if let list = buckets[provider] {
                out.append(contentsOf: list)
            }
        }
        return out
    }

    /// 汇总去重后的提供方条目（保持当前展示顺序），供额度卡片排序面板使用。
    nonisolated static func uniqueQuotaProviders(_ quotas: [QuotaItemDTO]) -> [(provider: String, sample: QuotaItemDTO, count: Int)] {
        var counts: [String: Int] = [:]
        var samples: [String: QuotaItemDTO] = [:]
        var order: [String] = []
        for item in quotas {
            if samples[item.provider] == nil {
                samples[item.provider] = item
                order.append(item.provider)
            }
            counts[item.provider, default: 0] += 1
        }
        return order.compactMap { provider in
            guard let sample = samples[provider] else { return nil }
            return (provider: provider, sample: sample, count: counts[provider] ?? 1)
        }
    }

    var periodTitle: String {
        switch period {
        case "today": return String(localized: "今天")
        case "last:24h": return String(localized: "24 小时")
        case "7d": return String(localized: "7 天")
        case "30d": return String(localized: "30 天")
        case "all": return String(localized: "全部")
        default: return period
        }
    }

    /// 切换请求报文归档开关（`POST /api/settings/archive`）。
    func toggleArchive(client: MagpieAPIClient, on: Bool) async -> ArchiveStateDTO? {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        do {
            struct Body: Encodable { let On: Bool }
            let state = try await client.send(
                try Endpoint.post("/api/settings/archive", body: Body(On: on)),
                as: ArchiveStateDTO.self
            )
            self.archiveState = state
            MagpieHaptics.success()
            return state
        } catch {
            errorMessage = APIError.message(for: error)
            return nil
        }
    }

    /// 获取单个会话的上下文明细（`GET /api/context/session`）。
    func fetchSessionContext(client: MagpieAPIClient, agent: String, id: String) async -> JSONValue? {
        struct Res: Decodable { var session: JSONValue? }
        let res = try? await client.send(
            .get("/api/context/session", query: [
                URLQueryItem(name: "agent", value: agent),
                URLQueryItem(name: "id", value: id)
            ]),
            as: Res.self,
            timeout: 30
        )
        return res?.session
    }

    // MARK: - 上游同步：MCP 用量 / 配额历史 / 每日签到 / Codex 重置 / 请求正文 / 已删提供方归并 / 快速定价

    func loadMCPUsage(client: MagpieAPIClient, period: String = "7d") async -> JSONValue? {
        try? await client.send(
            .get("/api/usage/mcp", query: [URLQueryItem(name: "period", value: period)]),
            as: JSONValue.self,
            timeout: 30
        )
    }

    func loadQuotaHistory(client: MagpieAPIClient, days: Int = 7) async -> [QuotaHistoryDTO] {
        (try? await client.send(
            .get("/api/usage/quotas/history", query: [URLQueryItem(name: "days", value: "\(days)")]),
            as: [QuotaHistoryDTO].self,
            timeout: 30
        )) ?? []
    }

    func loadOffCheckins(client: MagpieAPIClient) async -> [QuotaItemDTO] {
        (try? await client.send(.get("/api/usage/checkins/off"), as: [QuotaItemDTO].self, timeout: 30)) ?? []
    }

    func triggerVendorCheckin(client: MagpieAPIClient, vendor: String, provider: String? = nil) async -> [CheckinResultItemDTO]? {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        do {
            let endpoint: Endpoint
            if let provider, !provider.isEmpty {
                struct Body: Encodable { let Provider: String }
                endpoint = try Endpoint.post("/api/usage/\(vendor)-checkin", body: Body(Provider: provider))
            } else {
                endpoint = Endpoint.post("/api/usage/\(vendor)-checkin")
            }
            let res: [CheckinResultItemDTO] = try await client.send(endpoint, as: [CheckinResultItemDTO].self, timeout: 60)
            MagpieHaptics.success()
            return res
        } catch {
            errorMessage = APIError.message(for: error)
            return nil
        }
    }

    func spendCodexReset(client: MagpieAPIClient, provider: String, user: String, credit: String = "") async -> String? {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        struct Body: Encodable { let Provider: String; let User: String; let Credit: String }
        do {
            let data = try await client.sendData(
                try Endpoint.post("/api/usage/codex-reset", body: Body(Provider: provider, User: user, Credit: credit)),
                timeout: 60
            )
            await refreshQuota(client: client, provider: provider)
            MagpieHaptics.success()
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let msg = obj["message"] as? String, !msg.isEmpty {
                return msg
            }
            return String(localized: "已成功消耗一次 Codex 重置额度")
        } catch {
            errorMessage = APIError.message(for: error)
            return nil
        }
    }

    func fetchRequestContent(
        client: MagpieAPIClient,
        agent: String,
        session: String,
        from: String,
        to: String
    ) async -> JSONValue? {
        var query = [
            URLQueryItem(name: "agent", value: agent),
            URLQueryItem(name: "session", value: session),
            URLQueryItem(name: "from", value: from)
        ]
        if !to.isEmpty {
            query.append(URLQueryItem(name: "to", value: to))
        }
        return try? await client.send(.get("/api/usage/requests/content", query: query), as: JSONValue.self, timeout: 30)
    }

    struct DeletedMergeTargetDTO: Codable, Sendable, Identifiable, Hashable {
        var id: String
        var name: String
        var icon: String?
    }

    func loadDeletedMergeTargets(client: MagpieAPIClient) async -> [DeletedMergeTargetDTO] {
        (try? await client.send(.get("/api/usage/deleted/into"), as: [DeletedMergeTargetDTO].self)) ?? []
    }

    func updateDeletedProviderUsage(client: MagpieAPIClient, id: String, into: String?, name: String?) async -> Bool {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        var body: [String: Any] = ["id": id]
        if let into { body["into"] = into }
        if let name { body["name"] = name }
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return false }
        do {
            _ = try await client.sendData(Endpoint(path: "/api/usage/deleted", method: .post, body: data))
            await load(client: client)
            MagpieHaptics.success()
            return true
        } catch {
            errorMessage = APIError.message(for: error)
            return false
        }
    }

    func saveQuickModelPrice(
        client: MagpieAPIClient,
        model: String,
        input: Double,
        output: Double,
        cacheRead: Double,
        cacheWrite: Double
    ) async -> Bool {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        struct Body: Encodable {
            let model: String
            let price: ModelPriceSpecDTO
        }
        let spec = ModelPriceSpecDTO(
            input: input,
            output: output,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite,
            cacheWrite1h: nil
        )
        do {
            _ = try await client.sendData(try Endpoint.post("/api/model-price", body: Body(model: model, price: spec)))
            await load(client: client)
            MagpieHaptics.success()
            return true
        } catch {
            errorMessage = APIError.message(for: error)
            return false
        }
    }

    /// 为未知调用方设置或清除自定义展示名称与图标（`POST /api/usage/arrange` 带 `look`，a6dc8abd）。
    func setClientLook(
        client: MagpieAPIClient,
        app: AppModel,
        clientKey: String,
        name: String,
        icon: String = ""
    ) async -> Bool {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        struct LookPayload: Encodable {
            let client: String
            let name: String
            let icon: String
        }
        struct Body: Encodable {
            let look: LookPayload
        }
        do {
            let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
            let updated: SettingsDTO = try await client.send(
                .post("/api/usage/arrange", body: Body(look: LookPayload(client: clientKey, name: trimmed, icon: icon))),
                as: SettingsDTO.self
            )
            app.syncSettings(updated)
            await load(client: client, resetLedger: true)
            MagpieHaptics.success()
            return true
        } catch {
            errorMessage = APIError.message(for: error)
            return false
        }
    }

    func fetchModelPrice(client: MagpieAPIClient, model: String) async -> ModelPriceResponseDTO? {
        try? await client.send(
            .get("/api/model-price", query: [URLQueryItem(name: "model", value: model)]),
            as: ModelPriceResponseDTO.self
        )
    }

    func fetchModelPriceKnownModels(client: MagpieAPIClient) async -> [ModelPriceLikeDTO] {
        (try? await client.send(.get("/api/model-price/models"), as: [ModelPriceLikeDTO].self)) ?? []
    }

    func saveModelPriceLike(client: MagpieAPIClient, model: String, like: String) async -> Bool {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        struct Body: Encodable {
            let model: String
            let like: String
        }
        do {
            _ = try await client.sendData(try Endpoint.post("/api/model-price", body: Body(model: model, like: like)))
            await load(client: client)
            MagpieHaptics.success()
            return true
        } catch {
            errorMessage = APIError.message(for: error)
            return false
        }
    }

    func resetModelPrice(client: MagpieAPIClient, model: String) async -> Bool {
        isOperating = true
        errorMessage = nil
        defer { isOperating = false }
        struct Body: Encodable {
            let model: String
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(model, forKey: .model)
                try c.encodeNil(forKey: .price)
            }
            enum CodingKeys: String, CodingKey { case model, price }
        }
        do {
            _ = try await client.sendData(try Endpoint.post("/api/model-price", body: Body(model: model)))
            await load(client: client)
            MagpieHaptics.success()
            return true
        } catch {
            errorMessage = APIError.message(for: error)
            return false
        }
    }
}
