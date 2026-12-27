import XCTest
@testable import MagpieRemote

final class RoutingDiagnosticsTests: XCTestCase {
    private func trace(_ attempts: String, status: Int = 200, done: Bool = true) throws -> GatewayRouteDTO {
        let json = #"{"id":9,"provider":"same","order":[{"id":"a","provider":"same","model":"x"},{"id":"b","provider":"same","model":"x"}],"tries":\#(attempts),"status":\#(status),"done":\#(done)}"#
        return try JSONDecoder().decode(GatewayRouteDTO.self, from: Data(json.utf8))
    }

    func testFailoverWithinSameProviderMarksOnlySuccessfulSeat() throws {
        let value = try trace(#"[{"id":"a","model":"x","done":true,"status":429},{"id":"b","model":"x","done":true,"status":200}]"#)
        XCTAssertEqual(value.winningSeatIndex, 1)
        XCTAssertEqual(value.tries?.first?.diagnosis, .rateLimit)
        XCTAssertNil(value.tries?.last?.diagnosis)
        XCTAssertNil(try trace("[]").winningSeatIndex)
        XCTAssertNil(try trace(#"[{"id":"a","status":200,"done":true}]"#, done: false).winningSeatIndex)
        XCTAssertNil(try trace(#"[{"id":"a","status":401,"done":true}]"#, status: 401).winningSeatIndex)
    }

    func testAmbiguousSeatsAndFailureCategories() throws {
        var route = try trace(#"[{"id":"a","done":true,"status":200}]"#)
        route.order?[1].id = "a"
        XCTAssertNil(route.winningSeatIndex)
        XCTAssertEqual(RouteFailure.classify(status: 401, fail: nil, message: nil), .authentication)
        XCTAssertEqual(RouteFailure.classify(status: 503, fail: "plugin_runtime", message: nil), .plugin)
        XCTAssertEqual(RouteFailure.classify(status: 429, fail: nil, message: "queue.waiting.title"), .queue)
        XCTAssertEqual(RouteFailure.classify(status: 429, fail: "insufficient_quota", message: nil), .balance)
        XCTAssertEqual(RouteFailure.classify(status: 504, fail: nil, message: nil), .timeout)
        XCTAssertNil(RouteFailure.classify(status: 200, fail: nil, message: nil))
    }

    @MainActor
    func testHistoryCannotStartRealtimePolling() async throws {
        let model = RoutingViewModel()
        model.selectedDay = "2026-12-24"
        let client = MagpieAPIClient(baseURL: URL(string: "https://test.invalid")!, key: "stub") { _ in
            XCTFail("History started a live request")
            throw CancellationError()
        }
        model.startRealtimeTrace(client: client)
        defer { model.stopPolling() }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(model.selectedDay, "2026-12-24")
    }

    func testRulesAndPreviewStayConsistent() throws {
        XCTAssertNil(try GroupRuleInput.parse("  "))
        XCTAssertThrowsError(try GroupRuleInput.parse("{"))
        XCTAssertThrowsError(try GroupRuleInput.parse("{}"))
        XCTAssertEqual(try GroupRuleInput.parse("[{\"use\":\"x\"}]")?.arrayValue?.first?.string("use"), "x")
    }
}
