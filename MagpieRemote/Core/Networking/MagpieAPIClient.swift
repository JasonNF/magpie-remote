import Foundation
import Synchronization

/// 单个 magpie 连接的 API 客户端。
///
/// 鉴权：用 Web Key 走 `GET /?k=` 换取 Cookie `magpie_web_<port>`；
/// 只对读取请求在 401 后自动重新登录并重试。原生客户端配置标准 User-Agent 以通过 Cloudflare 反代防护。
final class MagpieAPIClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private struct Access {
        var invalid = false
        var offline = false
        var epoch = 0
        var snapshots: [URL: Data] = [:]
        var onLoss: (@Sendable () -> Void)?
    }
    private let access = Mutex(Access())
    private let quotas = QuotaRequests()
    private let sessionLists = QuotaRequests()
    static let sessionListTimeout: TimeInterval = 120
    private let transport: Transport?
    private let cookies: HTTPCookieStorage?
    var quotaWaiterCount: Int { get async { await quotas.count } }
    var isOffline: Bool { access.withLock { $0.offline } }

    func observeLoss(_ action: @escaping @Sendable () -> Void) {
        access.withLock { $0.onLoss = action }
    }

    func setOffline(_ value: Bool) {
        access.withLock {
            guard !$0.invalid, $0.offline != value else { return }
            $0.offline = value
            $0.epoch += 1
        }
    }

    func invalidate() {
        access.withLock {
            $0.invalid = true
            $0.snapshots.removeAll()
            $0.onLoss = nil
        }
        session.invalidateAndCancel()
    }

    deinit { session.invalidateAndCancel() }

    let baseURL: URL
    private let key: String
    private let session: URLSession
    private let decoder: JSONDecoder
    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1 MagpieRemote/1.0"

    /// `tlsMaterial` 非空时，会话用专用 delegate 出示客户端证书并以 CA 校验服务端。
    init(baseURL: URL, key: String, tlsMaterial: ClientTLSMaterial? = nil, transport: Transport? = nil) {
        self.baseURL = baseURL
        self.key = key
        self.transport = transport
        let config = URLSessionConfiguration.ephemeral
        self.cookies = config.httpCookieStorage
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        config.timeoutIntervalForRequest = 30
        config.waitsForConnectivity = false
        if let tlsMaterial {
            let delegate = MagpieTLSSessionDelegate(material: tlsMaterial)
            self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        } else {
            self.session = URLSession(configuration: config)
        }
        self.decoder = JSONDecoder()
    }

    // MARK: - 鉴权

    /// 用 Web Key 登录：`GET /?k=<key>` → 服务器种 Cookie 并重定向到主页。
    func signIn() async throws {
        try await signIn(probe: false)
    }

    private func signIn(probe: Bool) async throws {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/"
        components?.queryItems = [URLQueryItem(name: "k", value: key)]
        guard let url = components?.url else { throw APIError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")

        let (_, response) = try await perform(request, probe: probe)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidURL }

        // 提取并保存所有 Set-Cookie
        saveCookies(from: http, for: baseURL)

        if http.statusCode == 401 { throw APIError.unauthorized }
        guard (200...399).contains(http.statusCode) else {
            throw APIError.http(status: http.statusCode, message: "")
        }
    }

    /// 当前是否已持有登录 Cookie。
    var hasCookie: Bool {
        let cookies = self.cookies?.cookies(for: baseURL) ?? []
        return cookies.contains { $0.name.hasPrefix("magpie_web_") }
    }

    // MARK: - 请求

    /// 发送请求并解码为 `T`；遇 401 自动重登一次。
    func send<T: Decodable>(_ endpoint: Endpoint, as type: T.Type = T.self) async throws -> T {
        let data = try await sendData(endpoint)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.from(decodingError: error)
        }
    }

    /// 长耗时请求的解码版本。
    func send<T: Decodable>(_ endpoint: Endpoint, as type: T.Type = T.self, timeout: TimeInterval) async throws -> T {
        let data = try await sendData(endpoint, timeout: timeout)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.from(decodingError: error)
        }
    }

    func sendData(_ endpoint: Endpoint) async throws -> Data {
        try await load(endpoint, timeout: nil)
    }

    func sendData(_ endpoint: Endpoint, timeout: TimeInterval) async throws -> Data {
        try await load(endpoint, timeout: timeout)
    }

    /// Recovery must always reach the server, even when a snapshot exists.
    func fetchState(login: Bool) async throws -> StateDTO {
        if login { try await signIn(probe: true) }
        let endpoint = Endpoint.get("/api/state")
        let data = try await authorized(endpoint, timeout: 60, probe: true)
        let decoded: StateDTO
        do { decoded = try decoder.decode(StateDTO.self, from: data) }
        catch { throw APIError.from(decodingError: error) }
        if let url = try makeRequest(endpoint, timeout: nil).url {
            try access.withLock { state in
                guard !state.invalid, !Task.isCancelled else { throw APIError.cancelled }
                state.snapshots[url] = data
            }
        }
        return decoded
    }

    private static let snapshotPaths: Set<String> = [
        "/api/state", "/api/providers", "/api/groups", "/api/usage", "/api/usage/quotas",
        "/api/usage/requests", "/api/usage/heatmap", "/api/sessions", "/api/sessions/transcript",
        "/api/gateway/history", "/api/usage/spendcaps"
    ]

    private func load(_ endpoint: Endpoint, timeout: TimeInterval?) async throws -> Data {
        guard let url = try makeRequest(endpoint, timeout: timeout).url else { throw APIError.invalidURL }
        // 实时增量、流量采样和登录状态不能重放缓存。快照只覆盖明确的只读页面。
        let read = endpoint.method == .get && endpoint.body == nil && Self.snapshotPaths.contains(endpoint.path)
        let epoch = try access.withLock { state in
            guard !state.invalid, !Task.isCancelled else { throw APIError.cancelled }
            return state.epoch
        }
        if isOffline {
            guard read, let cached = access.withLock({ $0.snapshots[url] }) else { throw APIError.offline }
            return cached
        }
        let operation: @Sendable () async throws -> Data = { [self] in
            try await authorized(endpoint, timeout: timeout, probe: false, epoch: epoch)
        }
        do {
            let data: Data
            if read && endpoint.path == "/api/usage/quotas" && endpoint.query.isEmpty {
                data = try await quotas.value(operation)
            } else if read && endpoint.path == "/api/sessions" && endpoint.query.isEmpty {
                data = try await sessionLists.value(operation)
            } else {
                data = try await operation()
            }
            return try access.withLock { state in
                guard !state.invalid, state.epoch == epoch, !Task.isCancelled else { throw APIError.cancelled }
                if read && data.count <= 4_194_304 {
                    state.snapshots.removeValue(forKey: url)
                    while (state.snapshots.count >= 32 || state.snapshots.values.reduce(data.count, { $0 + $1.count }) > 16 * 1024 * 1024), let key = state.snapshots.keys.first {
                        state.snapshots.removeValue(forKey: key)
                    }
                    state.snapshots[url] = data
                }
                return data
            }
        } catch {
            if Task.isCancelled { throw APIError.cancelled }
            if read, isOffline, let cached = access.withLock({ $0.snapshots[url] }) { return cached }
            throw error
        }
    }

    private func authorized(_ endpoint: Endpoint, timeout: TimeInterval?, probe: Bool, epoch: Int? = nil) async throws -> Data {
        do {
            return try await performAuthorized(endpoint, timeout: timeout, probe: probe, epoch: epoch)
        } catch APIError.unauthorized where endpoint.method == .get {
            try await signIn(probe: probe)
            return try await performAuthorized(endpoint, timeout: timeout, probe: probe, epoch: epoch)
        }
    }

    private func performAuthorized(_ endpoint: Endpoint, timeout: TimeInterval?, probe: Bool, epoch: Int?) async throws -> Data {
        let request = try makeRequest(endpoint, timeout: timeout)
        let (data, response) = try await perform(request, probe: probe, epoch: epoch)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidURL }

        // 保存响应中返回的 Cookie
        saveCookies(from: http, for: baseURL)

        switch http.statusCode {
        case 200...299:
            return data
        case 401:
            throw APIError.unauthorized
        case 403:
            throw APIError.forbidden
        default:
            throw APIError.http(status: http.statusCode, message: Self.errorMessage(from: data))
        }
    }

    private func makeRequest(_ endpoint: Endpoint, timeout: TimeInterval?) throws -> URLRequest {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw APIError.invalidURL
        }
        components.path = endpoint.path
        if !endpoint.query.isEmpty { components.queryItems = endpoint.query }
        guard let url = components.url else { throw APIError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = endpoint.method.rawValue
        request.httpBody = endpoint.body
        if let timeout {
            request.timeoutInterval = timeout
        }
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if endpoint.body != nil {
            request.setValue(endpoint.contentType, forHTTPHeaderField: "Content-Type")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let cookies = self.cookies?.cookies(for: url), !cookies.isEmpty {
            let headerDict = HTTPCookie.requestHeaderFields(with: cookies)
            for (field, value) in headerDict {
                request.setValue(value, forHTTPHeaderField: field)
            }
        }
        return request
    }

    private func perform(_ request: URLRequest, probe: Bool, epoch: Int? = nil) async throws -> (Data, URLResponse) {
        let started = try access.withLock { state in
            guard !state.invalid, !Task.isCancelled else { throw APIError.cancelled }
            guard probe || (!state.offline && (epoch == nil || epoch == state.epoch)) else { throw APIError.offline }
            return state.epoch
        }
        do {
            let result: (Data, URLResponse)
            if let transport { result = try await transport(request) }
            else { result = try await session.data(for: request) }
            guard !Task.isCancelled, access.withLock({ !$0.invalid && $0.epoch == started }) else {
                throw APIError.cancelled
            }
            return result
        } catch {
            guard !Task.isCancelled, !APIError.isCancellation(error) else { throw APIError.cancelled }
            // 某个慢接口超时不代表主机离线，保留其它页面正在执行的请求。
            if !probe, let urlError = error as? URLError, urlError.code == .timedOut {
                throw APIError.transport(urlError.localizedDescription)
            }
            let notify = try access.withLock { state in
                guard !state.invalid, state.epoch == started else { throw APIError.cancelled }
                if state.offline { return nil as (@Sendable () -> Void)? }
                state.offline = true
                state.epoch += 1
                return state.onLoss
            }
            notify?()
            if let url = error as? URLError, [.notConnectedToInternet, .networkConnectionLost].contains(url.code) {
                throw APIError.offline
            }
            throw APIError.transport(error.localizedDescription)
        }
    }

    private func saveCookies(from response: HTTPURLResponse, for url: URL) {
        var headerFields: [String: String] = [:]
        for (k, v) in response.allHeaderFields {
            if let key = k as? String, let val = v as? String {
                headerFields[key] = val
            }
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: url)
        for cookie in cookies {
            self.cookies?.setCookie(cookie)
        }
    }

    private static func errorMessage(from data: Data) -> String {
        struct ErrorEnvelope: Decodable {
            let error: String?
            let detail: String?
            let why: String?
        }
        if let obj = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) {
            if let why = obj.why, why.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[") {
                return why
            }
            if let message = obj.error, !message.isEmpty {
                return message
            }
        }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // MARK: - Settings 安全合并写入

    /// 将单个设置项合并到服务端最新的 `/api/settings` 完整 JSON 对象中。
    ///
    /// upstream `POST /api/settings` 通过 `settingsapi.Apply` 解析整份 `settings.Settings`，
    /// 省略的 `settingsapi.Keys` 字段会被重置为零值；因此修改单个字段前必须基于完整配置合并，
    /// 并移除 `settingsJSON` 中仅用于展示且覆盖原字段类型的只读 `proxies` 字段。
    static func mergedSettingsBody<V: Encodable>(baseJSON: Data, key: String, value: V) throws -> Data {
        guard var dict = try JSONSerialization.jsonObject(with: baseJSON) as? [String: Any] else {
            throw APIError.decoding(String(localized: "无法解析当前服务端设置对象"))
        }
        dict.removeValue(forKey: "proxies")
        dict.removeValue(forKey: "gpu")
        let encodedValue = try JSONEncoder().encode(value)
        let jsonValue = try JSONSerialization.jsonObject(with: encodedValue, options: .fragmentsAllowed)
        dict[key] = jsonValue
        return try JSONSerialization.data(withJSONObject: dict)
    }

    /// 基于当前服务端完整设置安全更新单个字段，并返回最新的 `SettingsDTO` 与原始 JSON。
    func patchSettings<V: Encodable & Sendable>(
        key: String,
        value: V,
        baseJSON: Data? = nil
    ) async throws -> (settings: SettingsDTO, rawJSON: Data) {
        let base: Data
        if let baseJSON {
            base = baseJSON
        } else {
            base = try await sendData(.get("/api/settings"))
        }
        let body = try Self.mergedSettingsBody(baseJSON: base, key: key, value: value)
        let responseData = try await sendData(Endpoint(path: "/api/settings", method: .post, body: body))
        do {
            let decoded = try decoder.decode(SettingsDTO.self, from: responseData)
            return (decoded, responseData)
        } catch {
            throw APIError.from(decodingError: error)
        }
    }
}
