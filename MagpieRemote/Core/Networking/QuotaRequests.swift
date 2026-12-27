import Foundation

/// Each caller owns a continuation. Only the last cancellation stops the transport.
actor QuotaRequests {
    private var waiters: [UUID: CheckedContinuation<Data, Error>] = [:]
    private var flight: (id: UUID, task: Task<Void, Never>)?
    var count: Int { waiters.count }

    func value(_ load: @escaping @Sendable () async throws -> Data) async throws -> Data {
        let token = UUID()
        let data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters[token] = continuation
                guard flight == nil else { return }
                let task = Task {
                    do { finish(token, .success(try await load())) }
                    catch { finish(token, .failure(error)) }
                }
                flight = (token, task)
            }
        } onCancel: {
            Task { await self.cancel(token) }
        }
        guard !Task.isCancelled else { throw APIError.cancelled }
        return data
    }

    private func cancel(_ token: UUID) {
        guard let waiter = waiters.removeValue(forKey: token) else { return }
        waiter.resume(throwing: APIError.cancelled)
        if waiters.isEmpty {
            flight?.task.cancel()
            flight = nil
        }
    }

    private func finish(_ token: UUID, _ result: Result<Data, Error>) {
        guard flight?.id == token else { return }
        flight = nil
        for waiter in waiters.values { waiter.resume(with: result) }
        waiters.removeAll()
    }
}
