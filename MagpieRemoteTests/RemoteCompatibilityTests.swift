import XCTest
@testable import MagpieRemote

final class RemoteCompatibilityTests: XCTestCase {
    func testRestrictedMembersSurviveSaveAndReorder() throws {
        let source = Data(#"{"id":"test","name":"Test","members":["a/big","a/small"],"routing":"order","rules":[{"use":"a/small","effort":"low"}],"ruleOnly":["a/small"],"levels":["high","low"],"weightTenths":{"a/big":15},"off":["a/big"]}"#.utf8)
        let group = try JSONDecoder().decode(GroupDTO.self, from: source)
        XCTAssertEqual(group.draft.ruleOnly, ["a/small"])
        func encoded(_ request: GroupSaveRequest) throws -> [String: Any] {
            let data = try JSONEncoder().encode(request)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        for request in [GroupSaveRequest.saving(draft: group.draft, editing: group, from: group.id),
                        .reordering(group: group, members: ["a/small", "a/big"])] {
            let result = try encoded(request)
            XCTAssertEqual(result["ruleOnly"] as? [String], ["a/small"])
            XCTAssertEqual(result["levels"] as? [String], ["high", "low"])
            XCTAssertEqual(result["off"] as? [String], ["a/big"])
            XCTAssertEqual(result["weightTenths"] as? [String: Int], ["a/big": 15])
            XCTAssertNotNil(result["rules"])
        }
        var draft = group.draft
        draft.members = ["a/big"]
        XCTAssertEqual(try encoded(.saving(draft: draft, editing: group, from: group.id))["ruleOnly"] as? [String], [])
        draft = group.draft
        draft.ruleOnly = []
        XCTAssertEqual(try encoded(.saving(draft: draft, editing: group, from: group.id))["ruleOnly"] as? [String], [])
        let row = try JSONDecoder().decode(GroupPlanRowDTO.self, from: Data(#"{"member":"a/small","ruleOnly":true}"#.utf8))
        XCTAssertEqual(row.ruleOnly, true)
    }

    func testDailyCreditsDoNotDoubleCountTheSameSpend() throws {
        let data = Data(#"{"provider":"workbuddy","name":"WorkBuddy","off":true,"checkin":{"outcome":"claimed","day":"2026-12-27"},"windows":[{"name":"Total credits","unit":"credits","used":0.1,"amount":5,"limit":5000,"forModels":["first"]}],"daily":{"window":"Credits","days":[{"day":"2026-12-27","used":2}]},"moreDaily":[{"window":"Extra credits","days":[{"day":"2026-12-27","used":3}]},{"window":"Total credits","days":[{"day":"2026-12-26","used":7},{"day":"2026-12-27","used":5}]}]}"#.utf8)
        let item = try JSONDecoder().decode(QuotaItemDTO.self, from: data)
        XCTAssertEqual(item.off, true)
        XCTAssertEqual(item.checkin?.outcome, "claimed")
        XCTAssertEqual(item.creditSummaryWindow?.forModels, ["first"])
        XCTAssertEqual(item.creditHistory.map(\.used), [5, 7])
        XCTAssertEqual(item.creditSummaryWindow?.leftAmount, 4995)
    }

    func testCreditPricingUsesServerTransitionsOnly() throws {
        var hours = try JSONDecoder().decode(PeakHoursDTO.self, from: Data(#"{"now":false,"credits":true,"changes":[10000,20000],"hours":[[1,4],[6,10]]}"#.utf8))
        XCTAssertEqual(hours.creditPeak(at: Date(timeIntervalSince1970: 9)), false)
        XCTAssertEqual(hours.creditPeak(at: Date(timeIntervalSince1970: 10)), true)
        XCTAssertEqual(hours.creditPeak(at: Date(timeIntervalSince1970: 20)), false)
        XCTAssertEqual(hours.creditTransitions.map(\.timeIntervalSince1970), [10, 20])
        hours.credits = nil
        XCTAssertNil(hours.creditPeak(at: Date(timeIntervalSince1970: 11)))
    }
}
