import Foundation
import XCTest
@testable import LuminaVaultClient

@MainActor
final class NoteImageLimiterTests: XCTestCase {
    private var running = 0
    private var mostAtOnce = 0
    private var finished = 0
    /// The work that is holding a place, by the order it started in.
    private var gates: [CheckedContinuation<Void, Never>] = []

    /// Work that takes a place and holds it until `release()`.
    private func held(_ limiter: NoteImageLimiter) -> Task<Void, any Error> {
        Task { @MainActor in
            try await limiter.run {
                self.running += 1
                self.mostAtOnce = max(self.mostAtOnce, self.running)
                await withCheckedContinuation { self.gates.append($0) }
                self.running -= 1
                self.finished += 1
            }
        }
    }

    private func release() {
        gates.removeFirst().resume()
    }

    /// Lets every task that can run, run, until nothing changes.
    private func settle() async {
        for _ in 0 ..< 50 {
            await Task.yield()
        }
    }

    func testNoMoreThanTheLimitRunAtOnce() async throws {
        let limiter = NoteImageLimiter(limit: 3)
        let tasks = (0 ..< 10).map { _ in held(limiter) }
        await settle()
        XCTAssertEqual(running, 3)
        for _ in 0 ..< 10 {
            release()
            await settle()
        }
        for task in tasks {
            try await task.value
        }
        XCTAssertEqual(finished, 10)
        XCTAssertEqual(mostAtOnce, 3)
        XCTAssertEqual(running, 0)
    }

    func testACancelledWaitTakesNoPlace() async throws {
        let limiter = NoteImageLimiter(limit: 1)
        let first = held(limiter)
        await settle()
        let waiting = held(limiter)
        let last = held(limiter)
        await settle()
        XCTAssertEqual(running, 1)

        waiting.cancel()
        await settle()
        do {
            try await waiting.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }

        release()
        try await first.value
        await settle()
        // The place went to the one still waiting, not to the cancelled one.
        XCTAssertEqual(running, 1)
        release()
        try await last.value
        XCTAssertEqual(finished, 2)
        XCTAssertEqual(mostAtOnce, 1)
    }

    func testWorkThatThrowsGivesItsPlaceBack() async throws {
        let limiter = NoteImageLimiter(limit: 1)
        do {
            try await limiter.run { throw CancellationError() }
            XCTFail("expected the error")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let value = try await limiter.run { 7 }
        XCTAssertEqual(value, 7)
    }

    func testCancelledRunningWorkGivesItsPlaceBack() async throws {
        let limiter = NoteImageLimiter(limit: 1)
        let sleeper = Task { @MainActor in
            try await limiter.run { try await Task.sleep(for: .seconds(60)) }
        }
        await settle()
        let next = held(limiter)
        await settle()
        XCTAssertEqual(running, 0)
        sleeper.cancel()
        _ = try? await sleeper.value
        await settle()
        XCTAssertEqual(running, 1)
        release()
        try await next.value
    }

    func testAlreadyCancelledWorkDoesNotStart() async {
        let limiter = NoteImageLimiter(limit: 1)
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            try await limiter.run { self.finished += 1 }
        }
        _ = try? await task.value
        XCTAssertEqual(finished, 0)
    }
}
