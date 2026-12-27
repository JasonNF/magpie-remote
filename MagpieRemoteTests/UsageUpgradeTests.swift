import XCTest
@testable import MagpieRemote

final class UsageUpgradeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_704_123_000) // 2024-01-01 15:30 UTC
    private func account(_ user: String, provider: String = "workbuddy") -> QuotaItemDTO {
        QuotaItemDTO(provider: provider, name: provider, user: user, windows: [
            .init(name: "Total credits", amount: 10, limit: 100, unit: "credits"),
            .init(name: "Extra credits", amount: 0, limit: 40, unit: "credits")
        ])
    }

    private func pool(_ items: [QuotaItemDTO], zone: String = "Asia/Tokyo") throws -> BuddyPool {
        try XCTUnwrap(BuddyPool.make(items, now: now, timeZone: zone).first)
    }

    func testLocalWeekMissingDaysAndDuplicateSamples() throws {
        var item = account("one")
        let today = QuotaItemDTO.Daily.Sample(day: "2024-01-02", used: 4)
        item.daily = .init(window: "Credits", days: [today])
        item.moreDaily = [.init(window: "Total credits", days: [today, today, .init(day: "2023-12-26", used: 50)])]
        item.checkin = .init(day: today.day, outcome: "claimed")
        let result = try pool([item])
        XCTAssertEqual(result.days.compactMap(\.used), [4])
        XCTAssertEqual(result.claimed, 1)
        XCTAssertNil(result.average)
        XCTAssertNil(result.daysLeft)
        XCTAssertEqual(try pool([item], zone: "UTC").claimed, 0)
        XCTAssertNil(try pool([item], zone: "UTC").days.last?.used)
        item.moreDaily?[0].days?.append(.init(day: today.day, used: 8))
        XCTAssertNil(try pool([item]).days.last?.used)
    }

    func testPartialCoverageRetainsKnownUsageWithoutForecast() throws {
        var a = account("a")
        var b = account("b")
        let dates = ["2023-12-27", "2023-12-28", "2023-12-29", "2023-12-30", "2023-12-31", "2024-01-01", "2024-01-02"]
        a.daily = .init(window: "Total credits", days: dates.prefix(5).map { .init(day: $0, used: 2) })
        b.daily = .init(window: "Total credits", days: dates.suffix(6).map { .init(day: $0, used: 3) })
        let result = try pool([a, b])
        XCTAssertEqual(result.records, 11)
        XCTAssertEqual(result.subtotal, 28)
        XCTAssertEqual(result.days.last?.records, 1)
        XCTAssertEqual(result.days.last?.used, 3)
        XCTAssertNil(result.week)
        XCTAssertNil(result.average)
        XCTAssertNil(result.daysLeft)
    }

    func testCompleteWeekAndPoolSeparation() throws {
        var item = account("one")
        let dates = ["2023-12-27", "2023-12-28", "2023-12-29", "2023-12-30", "2023-12-31", "2024-01-01", "2024-01-02"]
        item.daily = .init(window: "Total credits", days: dates.map { .init(day: $0, used: 3) })
        let pools = BuddyPool.make([item, item, account("one", provider: "workbuddy-ai")], now: now, timeZone: "Asia/Tokyo")
        XCTAssertEqual(pools.count, 2)
        let result = try XCTUnwrap(pools.first)
        XCTAssertEqual(result.balance, 90)
        XCTAssertEqual(result.week, 21)
        XCTAssertEqual(result.daysLeft, 30)
    }

    func testEarliestOnlyAndCumulativeBoundaries() throws {
        var a = account("one")
        let first = QuotaItemDTO.QuotaWindowDTO(name: "Extra credits", limit: 40, unit: "credits", runsOutAt: "1704209400000", runsOut: 20)
        a.windows?.append(contentsOf: [first, first])
        var b = account("two")
        b.windows?[0].runsOutAt = "1704382200000"
        b.windows?[0].runsOut = 30
        let result = try pool([a, b])
        XCTAssertEqual(result.expiring(hours: 24), 20)
        XCTAssertEqual(result.expiring(hours: 72), 50)
        XCTAssertEqual(result.expiring(hours: 168), 50)
        a.windows?[0].runsOutAt = "1704122999000"
        a.windows?[0].runsOut = 10
        XCTAssertNil(try pool([a]).balance)
    }

    @MainActor
    func testTrafficBackoffAndLeavingDuringFetch() async {
        let model = UsageViewModel()
        var visible = true
        var delays: [Int] = []
        var calls = 0
        await model.pollTraffic(sleep: { delay in
            delays.append(delay)
            if delays.count > 7 { throw CancellationError() }
        }, visible: { visible }, fetch: {
            calls += 1
            if calls <= 6 { throw URLError(.timedOut) }
            if calls == 8 { visible = false }
            return UsageTrafficDTO(up: 1, down: 1, requests: 1)
        })
        XCTAssertEqual(delays, [2, 4, 8, 16, 30, 30, 1])
        XCTAssertEqual(calls, 8)
        XCTAssertTrue(model.trafficText.isEmpty)
    }

    @MainActor
    func testSupersededPollCannotResumeAfterFetch() async {
        let model = UsageViewModel()
        var oldDelays = 0
        await model.pollTraffic(sleep: { _ in
            oldDelays += 1
            throw CancellationError()
        }, visible: { true }, fetch: {
            await model.pollTraffic(sleep: { _ in throw CancellationError() }, visible: { true }, fetch: {
                UsageTrafficDTO(up: 9, down: 7, requests: 1)
            })
            return UsageTrafficDTO(up: 2, down: 1, requests: 1)
        })
        XCTAssertEqual(oldDelays, 0)
    }

    func testOnlyExplicitAccountRestrictions() throws {
        var a = account("a")
        a.signedIn = false
        var b = account("b")
        b.rest = true
        var c = account("c")
        c.queued = true
        let result = try pool([a, b, c])
        XCTAssertEqual(result.accounts.map(\.health), [.login, .resting, .queued])
        XCTAssertNil(result.balance)
    }

    func testErrorsDisabledMissingAndEstimationReason() throws {
        var off = account("off")
        off.off = true
        var bad = account("error")
        bad.readError = "failure"
        var partial = account("partial")
        partial.windows?.removeFirst()
        let good = try JSONDecoder().decode(QuotaItemDTO.self, from: Data(#"{"provider":"workbuddy","user":"good","windows":[{"name":"Total credits","unit":"credits","amount":2,"limit":10,"holdsWhy":"low"}]}"#.utf8))
        let result = try pool([off, good, bad, partial])
        XCTAssertEqual(result.balance, 8)
        XCTAssertEqual(result.validCount, 1)
        XCTAssertEqual(result.activeCount, 3)
        XCTAssertEqual(result.sorted(.issue).first?.quota.user, "error")
        XCTAssertNil(try pool([bad, partial]).balance)
        XCTAssertNil(try pool([bad, partial]).expiring(hours: 24))
    }
}
