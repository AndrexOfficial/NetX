import Foundation
import Testing
import Network
#if canImport(Combine)
import Combine
#endif
@testable import NetX

@Suite("Network monitoring", .tags(.observability))
struct NetworkMonitorTests {

    @Test(.offline) func requestsFailFastWhenOffline() async {
        let server = MockServer()
        let client = TestSupport.makeClient()
        server.stub("GET", "/items", .json([Item(id: 1, name: "x")]))
        let error = await #expect(throws: NetXError.self) {
            let _: [Item] = try await client.performURLRequest(TestRouter(server: server, path: "items"))
        }
        #expect(error?.isConnectionAbsent == true)
        #expect(error?.errorDescription == "No internet connection. Check your network and try again.")
        #expect(server.requestCount() == 0)
        #expect(!client.isNetworkReachable)
    }

    @Test(.offline) func failFastCanBeDisabled() async throws {
        let server = MockServer()
        let client = TestSupport.makeClient { $0.failsFastWhenOffline = false }
        server.stub("GET", "/items", .json(Item(id: 1, name: "x")))
        let item: Item = try await client.performURLRequest(TestRouter(server: server, path: "items"))
        #expect(item.id == 1)
    }

    @Test(.constrainedCellular) func statusIsExposedByTheClient() {
        let client = TestSupport.makeClient()
        #expect(client.isNetworkReachable)
        #expect(client.networkStatus.interface == .cellular)
        #expect(client.networkStatus.isConstrained)
        #expect(client.networkStatus.isExpensive)
        #expect(!client.networkStatus.isUltraConstrained)
    }

    @Test func statusUpdatesAreStreamed() async throws {
        let monitor = FakeNetworkMonitor(status: .offline)
        let updates = monitor.statusUpdates()
        var iterator = updates.makeAsyncIterator()
        #expect(await iterator.next() == .offline)

        let waiter = Task { try await monitor.waitUntilReachable(timeout: 2) }
        try await TestSupport.sleep(0.02)
        monitor.set(NetworkStatus(isReachable: true, interface: .wifi))
        try await waiter.value
        #expect(await iterator.next()?.isReachable == true)
    }

    @Test func waitUntilReachableTimesOut() async {
        let monitor = FakeNetworkMonitor(status: .offline)
        let error = await #expect(throws: NetXError.self) {
            try await monitor.waitUntilReachable(timeout: 0.05)
        }
        #expect(error?.isTimeout == true)
    }

    @Test func waitUntilReachableReturnsImmediatelyWhenOnline() async throws {
        let monitor = FakeNetworkMonitor(status: NetworkStatus(isReachable: true, interface: .wifi))
        try await monitor.waitUntilReachable(timeout: 0.01)
    }

    @Test func realMonitorPublishesSimulatedChanges() async throws {
        let center = NotificationCenter()
        let monitor = NetworkMonitor(monitor: NWPathMonitor(), notificationCenter: center, autostart: false)
        #expect(monitor.currentStatus == .assumedReachable)

        let updates = monitor.statusUpdates()
        var iterator = updates.makeAsyncIterator()
        _ = await iterator.next() // current value

        monitor.simulate(.offline)
        #expect(await iterator.next() == .offline)
        #expect(monitor.currentStatus == .offline)
        #expect(!monitor.isReachable)

        monitor.simulate(.offline) // duplicates are ignored
        monitor.simulate(NetworkStatus(isReachable: true, interface: .wifi))
        #expect(await iterator.next()?.interface == .wifi)
    }

    @Test func realMonitorPostsNotifications() async throws {
        guard #available(iOS 15, *) else { return }
        let center = NotificationCenter()
        let monitor = NetworkMonitor(monitor: NWPathMonitor(), notificationCenter: center, autostart: false)
        let notifications = center.notifications(named: .netxNetworkStatusDidChange)
        let iterator = notifications.makeAsyncIterator()
        monitor.simulate(.offline)
        let notification = await iterator.next()
        #expect(notification?.userInfo?[NetworkMonitor.statusUserInfoKey] as? NetworkStatus == .offline)
        #expect(notification?.object as? NetworkMonitor === monitor)
    }

    @Test func typedMainActorMessagesOnIOS26() async throws {
        guard #available(iOS 26, *) else { return }
        let center = NotificationCenter()
        let monitor = NetworkMonitor(monitor: NWPathMonitor(), notificationCenter: center, autostart: false)
        let received = Locked(false)
        await confirmation("typed message delivered") { delivered in
            let token = center.addObserver(of: monitor, for: NetworkStatusDidChangeMessage.self) { message in
                #expect(message.status == .offline)
                received.value = true
                delivered()
            }
            monitor.simulate(.offline)
            await TestSupport.waitUntil { received.value }
            center.removeObserver(token)
        }
    }

    #if canImport(Combine)
    @Test func combinePublisherEmitsCurrentAndFutureStatus() async throws {
        let center = NotificationCenter()
        let monitor = NetworkMonitor(monitor: NWPathMonitor(), notificationCenter: center, autostart: false)
        let received = Locked<[NetworkStatus]>([])
        let subscription = Locked<AnyCancellable?>(nil)
        subscription.value = monitor.statusPublisher.sink { status in
            received.withLock { $0.append(status) }
        }
        monitor.simulate(.offline)
        await TestSupport.waitUntil { received.value.contains(.offline) }
        subscription.value?.cancel()
        #expect(received.value.first == .assumedReachable)
        #expect(received.value.contains(.offline))
    }
    #endif

    @Test func pathStatusMapping() {
        let status = NetworkStatus(isReachable: true, interface: .wifi, isExpensive: false, isConstrained: false)
        #expect(status != .offline)
        #expect(NetworkStatus.offline.interface == .none)
        #expect(NetworkStatus.assumedReachable.isReachable)
    }

    @Test func waitUntilReachableHonorsCancellation() async throws {
        let monitor = FakeNetworkMonitor(status: .offline)
        let stopwatch = Stopwatch()
        let waiter = Task { try await monitor.waitUntilReachable(timeout: nil) }
        try await TestSupport.sleep(0.05)
        waiter.cancel()
        await #expect(throws: (any Error).self) { try await waiter.value }
        #expect(stopwatch.elapsed < 2, "a cancelled waiter must return promptly even without a timeout")
    }

    @Test func monitorCanBeStoppedAndRestarted() async throws {
        let center = NotificationCenter()
        let monitor = NetworkMonitor(monitor: NWPathMonitor(), notificationCenter: center, autostart: false)
        monitor.start()
        monitor.stop()
        monitor.start() // a cancelled NWPathMonitor never reports again: a fresh one must be created
        monitor.simulate(.offline)
        #expect(monitor.currentStatus == .offline)
        monitor.stop()
    }

    @Test func notificationsArriveInOrder() async throws {
        guard #available(iOS 15, *) else { return }
        let center = NotificationCenter()
        let monitor = NetworkMonitor(monitor: NWPathMonitor(), notificationCenter: center, autostart: false)
        let notifications = center.notifications(named: .netxNetworkStatusDidChange)
        let iterator = notifications.makeAsyncIterator()
        let wifi = NetworkStatus(isReachable: true, interface: .wifi)
        let cellular = NetworkStatus(isReachable: true, interface: .cellular)
        monitor.simulate(.offline)
        monitor.simulate(wifi)
        monitor.simulate(cellular)
        var received: [NetworkStatus] = []
        for _ in 0..<3 {
            guard let notification = await iterator.next() else { break }
            if let status = notification.userInfo?[NetworkMonitor.statusUserInfoKey] as? NetworkStatus { received.append(status) }
        }
        #expect(received == [.offline, wifi, cellular])
    }
}
