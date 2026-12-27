import Foundation
import Observation

struct SessionIndex: Sendable {
    struct Row: Identifiable, Sendable {
        let id: String
        let offset: Int
    }

    struct Result: Sendable {
        var rows: [Row] = []
        var tokens = 0
        var cost = 0.0

        mutating func add(_ row: Row, session: SessionDTO) {
            rows.append(row)
            tokens += session.totalTokens
            cost += session.effectiveCost
        }
    }

    let sessions: [SessionDTO]
    private(set) var agents: [(id: String, title: String)] = []
    private var all = Result()
    private var groups: [String: Result] = [:]

    // 只保存原数组下标，按服务端顺序一次生成全部及各 Agent 的统计。
    init(_ sessions: [SessionDTO] = []) {
        self.sessions = sessions
        for (offset, session) in sessions.enumerated() {
            let row = Row(id: session.listID, offset: offset)
            if groups[session.agent] == nil {
                agents.append((session.agent, session.displayAgent))
            }
            all.add(row, session: session)
            groups[session.agent, default: Result()].add(row, session: session)
        }
        agents.sort { $0.id < $1.id }
    }

    func group(_ agent: String) -> Result {
        agent.isEmpty ? all : groups[agent] ?? Result()
    }

    @concurrent static func build(_ sessions: [SessionDTO]) async -> SessionIndex {
        SessionIndex(sessions)
    }

    @concurrent func matches(_ query: String, agent: String) async throws -> Result {
        var result = Result()
        for row in group(agent).rows {
            try Task.checkCancellation()
            let session = sessions[row.offset]
            if session.displayTitle.localizedCaseInsensitiveContains(query)
                || session.agent.localizedCaseInsensitiveContains(query)
                || session.id.localizedCaseInsensitiveContains(query) {
                result.add(row, session: session)
            }
        }
        return result
    }
}

@Observable
@MainActor
final class SessionsViewModel {
    private(set) var index = SessionIndex()
    private(set) var result = SessionIndex.Result()
    private static let batchSize = 60
    private var limit = batchSize
    var visibleRows: ArraySlice<SessionIndex.Row> { result.rows.prefix(limit) }
    func showMore() { limit += Self.batchSize }

    var searchText = "" {
        didSet {
            let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard query != trimmed else { return }
            query = trimmed
            resetSearch()
        }
    }
    var selectedAgent = "" {
        didSet { if oldValue != selectedAgent { resetSearch() } }
    }
    private(set) var query = ""
    private(set) var localRevision = 0
    private(set) var searchRevision = 0
    private(set) var filtering = false
    private(set) var saidHits: [SessionSaidHitDTO] = []
    private(set) var saidIndexed: Int?
    private(set) var saidTotal: Int?
    private(set) var saidCut = false
    private(set) var saidError: String?
    private(set) var isSearchingSaid = false
    private var loadTask: Task<Void, Never>?
    var isLoading: Bool { loadTask != nil }
    private(set) var loaded = false
    var errorMessage: String?

    func load(client: MagpieAPIClient) async {
        await load {
            try await client.send(.get("/api/sessions"), as: SessionsResponseDTO.self, timeout: MagpieAPIClient.sessionListTimeout).sessions
        }
    }

    func load(_ request: @escaping @MainActor () async throws -> [SessionDTO]) async {
        guard !Task.isCancelled else { return }
        if let loadTask { return await loadTask.value }
        let task = Task {
            defer { if !Task.isCancelled { loadTask = nil } }
            do {
                try Task.checkCancellation()
                let sessions = try await request()
                try Task.checkCancellation()
                let next = await SessionIndex.build(sessions)
                try Task.checkCancellation()
                index = next
                if !selectedAgent.isEmpty && next.group(selectedAgent).rows.isEmpty {
                    selectedAgent = ""
                } else {
                    resetLocal()
                }
                loaded = true
                errorMessage = nil
            } catch {
                if !Task.isCancelled && !APIError.isCancellation(error) {
                    errorMessage = APIError.message(for: error)
                }
            }
        }
        loadTask = task
        await task.value
    }

    func cancelLoad() {
        loadTask?.cancel()
        loadTask = nil
    }

    private func resetLocal() {
        localRevision += 1
        filtering = !query.isEmpty
        result = filtering ? .init() : index.group(selectedAgent)
    }

    func filterLocally() async {
        guard filtering else { return }
        let revision = localRevision
        guard let filtered = try? await index.matches(query, agent: selectedAgent),
              !Task.isCancelled, revision == localRevision else { return }
        result = filtered
        filtering = false
    }

    func retrySearchAfterReconnect() {
        if !query.isEmpty { resetSearch() }
    }

    private func resetSearch() {
        limit = Self.batchSize
        resetLocal()
        searchRevision += 1
        saidHits = []
        saidIndexed = nil
        saidTotal = nil
        saidCut = false
        saidError = nil
        isSearchingSaid = !query.isEmpty
    }

    func searchSaid(client: MagpieAPIClient) async {
        await searchSaid { query, agent in
            var items = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "50")]
            if !agent.isEmpty { items.append(URLQueryItem(name: "agent", value: agent)) }
            return try await client.send(.get("/api/sessions/said", query: items), as: SessionSaidResponseDTO.self, timeout: 30)
        }
    }

    func searchSaid(_ request: (String, String) async throws -> SessionSaidResponseDTO) async {
        guard isSearchingSaid, !Task.isCancelled else { return }
        let revision = searchRevision
        do {
            let response = try await request(query, selectedAgent)
            guard !Task.isCancelled, revision == searchRevision else { return }
            saidHits = response.hits
            saidIndexed = response.indexed
            saidTotal = response.total
            saidCut = response.cut == true
        } catch {
            guard !Task.isCancelled, revision == searchRevision else { return }
            saidError = APIError.message(for: error)
        }
        isSearchingSaid = false
    }

    /// 官方「导出到服务器 Downloads」：`POST /api/sessions/export`。
    func exportMarkdown(client: MagpieAPIClient, agent: String, id: String, onlySaid: Bool = false) async -> String? {
        do {
            var query = [
                URLQueryItem(name: "agent", value: agent),
                URLQueryItem(name: "id", value: id)
            ]
            if onlySaid {
                query.append(URLQueryItem(name: "only", value: "said"))
            }
            let res: SessionExportResultDTO = try await client.send(
                Endpoint(path: "/api/sessions/export", method: .post, query: query),
                as: SessionExportResultDTO.self
            )
            return res.path
        } catch {
            errorMessage = APIError.message(for: error)
            return nil
        }
    }

    /// 官方 Carry：把会话转换为另一个 Agent 的会话。
    func carry(client: MagpieAPIClient, agent: String, id: String, to: String) async -> SessionCarryResultDTO? {
        do {
            struct Body: Encodable {
                let Agent: String
                let ID: String
                let To: String
                let Open: Bool
            }
            return try await client.send(
                .post(
                    "/api/sessions/carry",
                    body: Body(Agent: agent, ID: id, To: to, Open: false)
                ),
                as: SessionCarryResultDTO.self
            )
        } catch {
            errorMessage = APIError.message(for: error)
            return nil
        }
    }

    /// 官方会话的 Markdown 导出（`/api/sessions/markdown`）。
    func fetchMarkdown(client: MagpieAPIClient, agent: String, id: String, onlySaid: Bool = false) async -> String? {
        do {
            var query = [
                URLQueryItem(name: "agent", value: agent),
                URLQueryItem(name: "id", value: id)
            ]
            if onlySaid {
                query.append(URLQueryItem(name: "only", value: "said"))
            }
            let data = try await client.sendData(.get("/api/sessions/markdown", query: query))
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    /// 读取上下文请求条目的完整纯文本（`GET /api/context/text`）。
    func fetchContextText(client: MagpieAPIClient, id: String) async -> String? {
        do {
            let data = try await client.sendData(
                .get("/api/context/text", query: [URLQueryItem(name: "id", value: id)])
            )
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
