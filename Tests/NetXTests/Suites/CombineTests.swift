import Foundation
import Testing
#if canImport(Combine)
import Combine
#endif
@testable import NetX

#if canImport(Combine)
@Suite("Combine bridge", .tags(.concurrency))
struct CombineTests {
    let server = MockServer()
    let client = TestSupport.makeClient { $0.needsRetry = false }

    private func await<T: Sendable>(_ publisher: AnyPublisher<T, NetXError>) async throws -> T {
        let subscription = Locked<AnyCancellable?>(nil)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
            let delivered = Locked(false)
            subscription.value = publisher.sink(receiveCompletion: { completion in
                if case .failure(let error) = completion, !delivered.value {
                    delivered.value = true
                    continuation.resume(throwing: error)
                }
                subscription.value = nil
            }, receiveValue: { value in
                guard !delivered.value else { return }
                delivered.value = true
                continuation.resume(returning: value)
            })
        }
    }

    @Test func publisherDeliversTheDecodedValue() async throws {
        server.stub("GET", "/item", .json(Item(id: 5, name: "combine")))
        let item: Item = try await `await`(client.publisher(for: TestRouter(server: server, path: "item")))
        #expect(item == Item(id: 5, name: "combine"))
    }

    @Test func publisherFailsWithATypedError() async {
        server.stub("GET", "/item", .status(404))
        let publisher: AnyPublisher<Item, NetXError> = client.publisher(for: TestRouter(server: server, path: "item"))
        let error = await #expect(throws: NetXError.self) {
            _ = try await `await`(publisher)
        }
        #expect(error?.statusCode == 404)
    }

    @Test func cancellingTheSubscriptionCancelsTheRequest() async throws {
        let interrupted = Locked(false)
        server.respond("GET", "/slow") { _ in
            do {
                try await TestSupport.sleep(1)
            } catch {
                interrupted.value = true
                throw error
            }
            return .json(Item(id: 1, name: "late"))
        }
        let publisher: AnyPublisher<Item, NetXError> = client.publisher(for: TestRouter(server: server, path: "slow"))
        let subscription = Locked<AnyCancellable?>(nil)
        subscription.value = publisher.sink(receiveCompletion: { _ in }, receiveValue: { _ in })
        try await TestSupport.sleep(0.1)
        subscription.value?.cancel()
        await TestSupport.waitUntil { interrupted.value }
        #expect(interrupted.value, "cancelling the subscription must cancel the underlying transfer")
    }
}
#endif
