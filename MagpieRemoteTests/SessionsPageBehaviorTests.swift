import XCTest
@testable import MagpieRemote

@MainActor
final class SessionsPageBehaviorTests: XCTestCase {
    func testLongSelectionStillFitsAlongsideAllAndMore() {
        let titles = [String(localized: "全部"), "A", String(repeating: "长名称", count: 100)]
        for width: CGFloat in [150, 240, 310, 550] {
            let layout = SessionsView.chipLayout(titles: titles, selected: 2, available: width)
            XCTAssertGreaterThanOrEqual(layout.count, 1)
            XCTAssertLessThan(layout.count, 3)
            XCTAssertEqual(layout.title, String(localized: "更多"))
            XCTAssertEqual(layout.width, SessionsView.moreChipWidth(layout.title))
            let used = titles.prefix(layout.count).reduce(CGFloat.zero) {
                $0 + SessionsView.chipWidth($1) + SessionsView.chipSpacing
            }
            XCTAssertLessThanOrEqual(used + layout.width, width)
        }
    }

    func testConcurrentRefreshSharesOneRequestAndCancellationCannotOverwriteNewData() async {
        let model = SessionsViewModel()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (release, gate) = AsyncStream<Void>.makeStream()
        let first = Task {
            await model.load {
                signal.finish()
                for await _ in release {}
                return [SessionDTO(id: "one", agent: "a")]
            }
        }
        for await _ in started {}
        Task { gate.finish() }
        await model.load {
            XCTFail("A simultaneous refresh must join the pending request")
            return []
        }
        XCTAssertEqual(model.visibleRows.map(\.id), ["a/one"])
        await first.value
        await model.load {
            model.cancelLoad()
            await Task { await model.load { [SessionDTO(id: "new", agent: "a")] } }.value
            return [SessionDTO(id: "stale", agent: "a")]
        }
        XCTAssertEqual(model.visibleRows.map(\.id), ["a/new"])
        XCTAssertFalse(model.isLoading)
    }

    func testLeavingDetailIgnoresLateSuccessWithoutShowingAnError() async {
        let detail = SessionTranscriptModel()
        let task = Task {
            await detail.load { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return TranscriptDTO(parts: [])
            }
        }
        await task.value
        XCTAssertNil(detail.transcript)
        XCTAssertNil(detail.error)
        XCTAssertFalse(detail.loading)
    }

    func testSupersededTranscriptAndMisalignedPageCannotAppend() async {
        let detail = SessionTranscriptModel()
        let part = TranscriptPartDTO(role: "user", kind: "text", text: "new")
        await detail.load { _ in
            await detail.load { _ in TranscriptDTO(parts: [part], cut: true) }
            return TranscriptDTO(parts: [])
        }
        XCTAssertEqual(detail.transcript?.parts.map(\.text), ["new"])
        await detail.load(more: true) { _ in TranscriptDTO(parts: [part], from: 0) }
        XCTAssertNotNil(detail.error)
        XCTAssertEqual(detail.transcript?.parts.count, 1)
    }

    func testLargeListPagesKeepFullTotalsAndCompositeIdentity() async {
        let model = SessionsViewModel()
        let sessions = (0..<2502).map { i in
            SessionDTO(id: String(i / 2), agent: i.isMultiple(of: 2) ? "b" : "a", title: "Hello", cost: 0.5, input: 2)
        }
        await model.load { sessions }
        XCTAssertEqual(model.index.agents.map(\.id), ["a", "b"])
        XCTAssertEqual(model.result.rows.count, 2502)
        XCTAssertEqual(model.result.tokens, 5004)
        XCTAssertEqual(model.result.cost, 1251)
        XCTAssertEqual(model.visibleRows.prefix(2).map(\.id), ["b/0", "a/0"])
        let first = model.visibleRows.count
        XCTAssertLessThan(first, 2502)
        model.showMore()
        XCTAssertGreaterThan(model.visibleRows.count, first)
        model.selectedAgent = "a"
        XCTAssertEqual(model.visibleRows.count, first)
        XCTAssertEqual(model.result.tokens, 2502)
        model.searchText = "  HELLO "
        await model.filterLocally()
        XCTAssertEqual(model.result.rows.count, 1251)
        model.searchText = "1250"
        await model.filterLocally()
        XCTAssertEqual(model.visibleRows.map(\.id), ["a/1250"])
        model.searchText = "  "
        XCTAssertEqual(model.result.rows.count, 1251)
    }

    func testChangingSearchImmediatelyInvalidatesHitsAndLateResponses() async throws {
        let model = SessionsViewModel()
        await model.load { [SessionDTO(id: "new", agent: "a")] }
        let response = try JSONDecoder().decode(SessionSaidResponseDTO.self, from: Data(#"{"hits":[{"agent":"a","id":"old","hit":{}}],"cut":true,"total":5,"indexed":4}"#.utf8))
        model.searchText = "old"
        await model.searchSaid { _, _ in response }
        XCTAssertEqual(model.saidHits.count, 1)
        model.selectedAgent = "a"
        XCTAssertTrue(model.saidHits.isEmpty)
        XCTAssertNil(model.saidTotal)
        XCTAssertFalse(model.saidCut)
        await model.searchSaid { _, _ in
            model.searchText = "new"
            await model.filterLocally()
            await model.searchSaid { _, _ in throw APIError.offline }
            return response
        }
        XCTAssertTrue(model.saidHits.isEmpty)
        XCTAssertNotNil(model.saidError)
        XCTAssertEqual(model.visibleRows.map(\.id), ["a/new"])
        model.searchText = ""
        XCTAssertNil(model.saidError)
        XCTAssertNil(model.saidIndexed)
        XCTAssertFalse(model.isSearchingSaid)
    }

    func testTranscriptFailureEmptyAndRetryAtSameOffset() async {
        let detail = SessionTranscriptModel()
        await detail.load { _ in throw APIError.offline }
        XCTAssertNotNil(detail.error)
        XCTAssertNil(detail.transcript)
        await detail.load { _ in TranscriptDTO(parts: []) }
        XCTAssertNil(detail.error)
        XCTAssertTrue(detail.transcript?.parts.isEmpty == true)
        let part = TranscriptPartDTO(role: "user", kind: "text", text: "first")
        await detail.load { _ in TranscriptDTO(parts: [part], cut: true, from: 10) }
        await detail.load(more: true) { offset in
            XCTAssertEqual(offset, 11)
            throw APIError.offline
        }
        XCTAssertNotNil(detail.error)
        XCTAssertEqual(detail.transcript?.parts.count, 1)
        await detail.load(more: true) { offset in
            XCTAssertEqual(offset, 11)
            return TranscriptDTO(parts: [TranscriptPartDTO(role: "assistant", kind: "text", text: "next")], cut: false, from: offset)
        }
        XCTAssertNil(detail.error)
        XCTAssertEqual(detail.transcript?.parts.map(\.text), ["first", "next"])
    }
}
