import XCTest
@testable import MagpieRemote

/// Ignore cancellation until explicitly released, like an already delivered response.
private actor NetworkStub {
    var paths: [String] = []
    var blocked: String?
    var failure: URLError.Code?
    var json: String
    private var pending: [CheckedContinuation<Void, Never>] = []

    init(_ json: String = #"{"agents":[],"served":2}"#) { self.json = json }

    func configure(block: String? = nil, failure: URLError.Code? = nil) {
        blocked = block
        self.failure = failure
    }

    func release() {
        blocked = nil
        pending.forEach { $0.resume() }
        pending.removeAll()
    }

    var waiting: Bool { !pending.isEmpty }

    func respond(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        paths.append(url.path)
        if blocked == url.path { await withCheckedContinuation { pending.append($0) } }
        if let failure { throw URLError(failure) }
        let name = "magpie_web_443"
        let headers = url.path == "/" ? ["Set-Cookie": "\(name)=stub; Path=/"] : [:]
        let body = url.path == "/api/settings" ? #"{"currency":"cny","fx":{"rate":8}}"# : json
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!)
    }

    nonisolated func client() -> MagpieAPIClient {
        MagpieAPIClient(baseURL: URL(string: "https://test.invalid")!, key: "stub") { request in
            try await self.respond(request)
        }
    }
}

@MainActor
final class ConnectionNetworkTests: XCTestCase {
    private func eventually(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func testSwitchRejectsLateActivationErrorRefreshAndFX() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for scenario in ["activation", "failure", "refresh", "fx"] {
            let app = AppModel(defaults: defaults)
            let old = NetworkStub(scenario == "fx" ? #"{"agents":[],"settings":{"currency":"cny"},"fx":{}}"# : #"{"agents":[],"served":1,"fx":{"rate":7}}"#)
            let client = old.client()
            let id = UUID()
            if scenario == "refresh" { await app.activate(id: id, name: "A", client: client) }
            await old.configure(block: scenario == "fx" ? "/api/settings" : "/api/state")
            let late = Task {
                if scenario == "refresh" { await app.refresh() }
                else { await app.activate(id: id, name: "A", client: client) }
            }
            try await eventually { await old.waiting }
            let next = UUID()
            let replacement = NetworkStub().client()
            XCTAssertFalse(replacement.hasCookie)
            XCTAssertTrue(client.hasCookie)
            await app.activate(id: next, name: "B", client: replacement)
            if scenario == "failure" { await old.configure(failure: .timedOut) }
            await old.release()
            await late.value
            XCTAssertEqual(app.lastActiveID, next)
            XCTAssertEqual(app.state?.served, 2)
            XCTAssertNil(app.cachedFXRate)
            XCTAssertNil(app.errorMessage)
            XCTAssertFalse(app.isRefreshing)
            XCTAssertTrue(app.isConnected)
            let before = await old.paths
            do { _ = try await client.sendData(.post("/write")); XCTFail() }
            catch { XCTAssertTrue(APIError.isCancellation(error)) }
            let after = await old.paths
            XCTAssertEqual(after, before)
            app.disconnect()
        }
        XCTAssertNil(defaults.object(forKey: "magpie_last_valid_fx_rate"))
    }

    func testOfflineSnapshotAndNoWriteReplay() async throws {
        let stub = NetworkStub()
        let client = stub.client()
        let app = AppModel(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        await app.activate(id: UUID(), name: "A", client: client)
        let sync = try XCTUnwrap(app.lastSync)
        let data = try await client.sendData(.get("/api/sessions"))
        await stub.configure(failure: .networkConnectionLost)
        await app.refresh()
        XCTAssertFalse(app.isConnected)
        XCTAssertEqual(app.state?.served, 2)
        XCTAssertEqual(app.lastSync, sync)
        let cached = try await client.sendData(.get("/api/sessions"))
        XCTAssertEqual(cached, data)
        do { _ = try await client.sendData(.post("/write")); XCTFail() }
        catch { XCTAssertEqual(error as? APIError, .offline) }
        await stub.configure()
        await app.refresh()
        XCTAssertTrue(app.isConnected)
        let paths = await stub.paths
        XCTAssertFalse(paths.contains("/write"))
        XCTAssertEqual(paths.filter { $0 == "/api/sessions" }.count, 1)
        app.disconnect()
        XCTAssertNil(app.state)
        XCTAssertNil(app.lastSync)
    }

    func testSlowListDoesNotInvalidateIndependentRequests() async throws {
        let stub = NetworkStub()
        let client = stub.client()
        await stub.configure(failure: .timedOut)
        do { _ = try await client.sendData(.get("/api/sessions")); XCTFail() }
        catch { XCTAssertFalse(client.isOffline) }
        await stub.configure()
        let state = try await client.send(.get("/api/state"), as: StateDTO.self)
        XCTAssertEqual(state.served, 2)
    }

    func testLiveFeedsNeverReplayCachedSamples() async throws {
        let stub = NetworkStub()
        let client = stub.client()
        let endpoints = ["/api/usage/traffic", "/api/gateway/trace?after=0", "/api/signin/request"]
        for path in endpoints { _ = try await client.sendData(.get(path)) }
        client.setOffline(true)
        for path in endpoints {
            do { _ = try await client.sendData(.get(path)); XCTFail("stale live feed") }
            catch { XCTAssertEqual(error as? APIError, .offline) }
        }
        let calls = await stub.paths.count
        XCTAssertEqual(calls, endpoints.count)
    }

    func testSameHostQuotasDoNotShareFlightsOrSnapshots() async throws {
        let path = "/api/usage/quotas"
        let a = NetworkStub("[1]")
        let b = NetworkStub("[2]")
        let first = a.client()
        let second = b.client()
        await a.configure(block: path)
        await b.configure(block: path)
        let one = Task { try await first.sendData(.get(path)) }
        let two = Task { try await second.sendData(.get(path)) }
        try await eventually { await a.waiting }
        try await eventually { await b.waiting }
        await a.release()
        await b.release()
        let values = try await [one.value, two.value]
        XCTAssertEqual(values, [Data("[1]".utf8), Data("[2]".utf8)])
        first.setOffline(true)
        second.setOffline(true)
        let cached = try await [first.sendData(.get(path)), second.sendData(.get(path))]
        XCTAssertEqual(cached, values)
        first.invalidate()
        do { _ = try await first.sendData(.get(path)); XCTFail() }
        catch { XCTAssertTrue(APIError.isCancellation(error)) }
    }

    func testConcurrentQuotasCancelOneThenLastAndRefetch() async throws {
        let path = "/api/usage/quotas"
        let stub = NetworkStub("[]")
        await stub.configure(block: path)
        let client = stub.client()
        let first = Task { try await client.sendData(.get(path)) }
        let second = Task { try await client.sendData(.get(path), timeout: 60) }
        try await eventually { await client.quotaWaiterCount == 2 }
        try await eventually { await stub.waiting }
        first.cancel()
        try await eventually { await client.quotaWaiterCount == 1 }
        do { _ = try await first.value; XCTFail() }
        catch { XCTAssertTrue(APIError.isCancellation(error)) }
        await stub.release()
        let result = try await second.value
        XCTAssertEqual(result, Data("[]".utf8))
        let paths = await stub.paths
        XCTAssertEqual(paths, [path])
        await stub.configure(block: path)
        let last = Task { try await client.sendData(.get(path)) }
        try await eventually { await stub.waiting }
        last.cancel()
        try await eventually { await client.quotaWaiterCount == 0 }
        await stub.release()
        do { _ = try await last.value; XCTFail() }
        catch { XCTAssertTrue(APIError.isCancellation(error)) }
        _ = try await client.sendData(.get(path))
        let count = await stub.paths.count
        XCTAssertEqual(count, 3)
    }
}
