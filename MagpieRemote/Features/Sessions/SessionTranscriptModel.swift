import Foundation
import Observation

/// 每个详情页独享请求状态，离开时由 SwiftUI 的 .task 取消。
@MainActor
@Observable
final class SessionTranscriptModel {
    private(set) var transcript: TranscriptDTO?
    private(set) var error: String?
    private(set) var loading = false
    private var revision = 0

    func load(client: MagpieAPIClient, session: SessionDTO, more: Bool) async {
        await load(more: more) { offset in
            var query = [URLQueryItem(name: "agent", value: session.agent), URLQueryItem(name: "id", value: session.id)]
            if offset > 0 { query.append(URLQueryItem(name: "after", value: String(offset))) }
            return try await client.send(.get("/api/sessions/transcript", query: query), as: TranscriptDTO.self)
        }
    }

    func load(more: Bool = false, request: (Int) async throws -> TranscriptDTO) async {
        guard !Task.isCancelled, !more || transcript?.cut == true else { return }
        revision += 1
        let current = revision
        loading = true
        error = nil
        if !more { transcript = nil }
        defer { if revision == current { loading = false } }
        do {
            let start = transcript?.from ?? 0
            let (offset, overflow) = start.addingReportingOverflow(transcript?.parts.count ?? 0)
            guard start >= 0, !overflow else {
                throw APIError.decoding(String(localized: "对话分页位置异常，请重试。"))
            }
            let page = try await request(offset)
            guard !Task.isCancelled, revision == current else { return }
            if (page.cut == true && page.parts.isEmpty) || (more && (page.from ?? offset) != offset) {
                throw APIError.decoding(String(localized: "对话分页位置异常，请重试。"))
            }
            if more {
                transcript?.parts.append(contentsOf: page.parts)
                transcript?.cut = page.cut
                if let turns = page.turns { transcript?.turns = turns }
                if let captured = page.captured { transcript?.captured = captured }
            } else {
                transcript = page
            }
        } catch {
            guard !Task.isCancelled, revision == current else { return }
            self.error = APIError.message(for: error)
        }
    }
}
