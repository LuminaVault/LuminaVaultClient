// Lets a few image loads run at a time. A note can name hundreds of images,
// and each one loading is a file in memory and a decode: all at once is what
// runs a phone out of memory. The rest wait their turn holding nothing.

import Foundation

final class NoteImageLimiter {
    private let limit: Int
    private var running = 0
    private var waiting: [(id: Int, continuation: CheckedContinuation<Void, any Error>)] = []
    private var nextID = 0

    init(limit: Int) {
        self.limit = max(limit, 1)
    }

    /// Runs `work` when there is a place for it. A wait that is cancelled
    /// throws `CancellationError` and takes no place; work that ends, in any
    /// way, gives its place to the one that waited longest.
    func run<Value>(_ work: @MainActor () async throws -> Value) async throws -> Value {
        try await enter()
        defer { leave() }
        return try await work()
    }

    private func enter() async throws {
        try Task.checkCancellation()
        guard running >= limit else {
            running += 1
            return
        }
        let id = nextID
        nextID += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiting.append((id, continuation))
                }
            }
        } onCancel: {
            // The handler runs wherever the cancel was called and cannot
            // touch the queue from there, so it hops back to do it. There is
            // nothing to cancel the hop itself: it only removes one waiter.
            Task { @MainActor in self.giveUp(id) }
        }
    }

    private func giveUp(_ id: Int) {
        guard let position = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: position).continuation.resume(throwing: CancellationError())
    }

    private func leave() {
        if waiting.isEmpty {
            running -= 1
        } else {
            // The place goes straight to the next in line.
            waiting.removeFirst().continuation.resume()
        }
    }
}
