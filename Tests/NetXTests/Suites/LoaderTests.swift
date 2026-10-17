import Foundation
import Testing
@testable import NetX

@Suite("Loader coordination", .tags(.observability))
struct LoaderTests {
    let server = MockServer()

    private func loaderRouter(_ path: String) -> TestRouter {
        TestRouter(server: server, path: path).with { $0.loaderLottieConfig = ("spinner", true) }
    }

    @Test func loaderIsShownOnceForConcurrentRequestsAndHiddenAtTheEnd() async throws {
        let spy = SpyLoaderPresenter()
        let client = TestSupport.makeClient {
            $0.needsLoader = true
            $0.loaderPresenter = spy
            $0.loaderHideDelay = 0.02
        }
        server.respond("GET", nil) { _ in
            try await TestSupport.sleep(0.05)
            return .json(Item(id: 1, name: "a"))
        }

        async let first: Item = client.performURLRequest(loaderRouter("a"))
        async let second: Item = client.performURLRequest(loaderRouter("b"))
        _ = try await (first, second)
        await TestSupport.waitUntil { spy.hides == 1 }

        #expect(spy.shows == 1)
        #expect(spy.hides == 1)
    }

    @Test func noLoaderWithoutLottieConfiguration() async throws {
        let spy = SpyLoaderPresenter()
        let client = TestSupport.makeClient {
            $0.needsLoader = true
            $0.loaderPresenter = spy
        }
        server.stub("GET", "/a", .json(Item(id: 1, name: "a")))
        let _: Item = try await client.performURLRequest(TestRouter(server: server, path: "a"))
        try await TestSupport.sleep(0.05)
        #expect(spy.shows == 0)
        #expect(spy.hides == 0)
    }

    @Test func loaderIsHiddenWhenTheRequestFails() async throws {
        let spy = SpyLoaderPresenter()
        let client = TestSupport.makeClient {
            $0.needsLoader = true
            $0.loaderPresenter = spy
            $0.needsRetry = false
        }
        server.stub("GET", "/a", .status(500))
        await #expect(throws: NetXError.self) {
            let _: Item = try await client.performURLRequest(loaderRouter("a"))
        }
        await TestSupport.waitUntil { spy.hides == 1 }
        #expect(spy.shows == 1)
        #expect(spy.hides == 1)
    }

    @Test func debounceAvoidsFlickerBetweenChainedRequests() async throws {
        let spy = SpyLoaderPresenter()
        let client = TestSupport.makeClient {
            $0.needsLoader = true
            $0.loaderPresenter = spy
            $0.loaderHideDelay = 0.1
        }
        server.stub("GET", nil, .json(Item(id: 1, name: "a")))
        let _: Item = try await client.performURLRequest(loaderRouter("a"))
        let _: Item = try await client.performURLRequest(loaderRouter("b"))
        await TestSupport.waitUntil { spy.hides == 1 }
        #expect(spy.shows == 1)
        #expect(spy.hides == 1)
    }

    @Test func loaderDisabledGloballyNeverShows() async throws {
        let spy = SpyLoaderPresenter()
        let client = TestSupport.makeClient {
            $0.needsLoader = false
            $0.loaderPresenter = spy
        }
        server.stub("GET", "/a", .json(Item(id: 1, name: "a")))
        let _: Item = try await client.performURLRequest(loaderRouter("a"))
        #expect(spy.shows == 0)
    }

    @Test func coordinatorReferenceCountsAndDebounces() async throws {
        try await confirmation("hidden exactly once") { hidden in
            let spy = SpyLoaderPresenter(onHide: { hidden() })
            let coordinator = LoaderCoordinator(presenter: spy, hideDelay: 0.02)
            let configuration = LoaderConfiguration(animationName: "spinner")

            await coordinator.begin(configuration)
            await coordinator.begin(configuration)
            #expect(await coordinator.active == 2)
            await coordinator.end()
            try await TestSupport.sleep(0.05)
            #expect(spy.hides == 0, "still one active request")
            await coordinator.end()
            await TestSupport.waitUntil { spy.hides == 1 }
            #expect(spy.shows == 1)
        }
    }

    @Test func coordinatorForceHide() async {
        let spy = SpyLoaderPresenter()
        let coordinator = LoaderCoordinator(presenter: spy, hideDelay: 10)
        await coordinator.begin(LoaderConfiguration(animationName: "spinner"))
        await coordinator.end()
        await coordinator.forceHide()
        #expect(spy.hides == 1)
        #expect(await coordinator.active == 0)
    }

    @Test func legacyTupleIsConverted() {
        #expect(LoaderConfiguration(lottie: nil) == nil)
        #expect(LoaderConfiguration(lottie: ("anim", false)) == LoaderConfiguration(animationName: "anim", backgroundDimming: false))
    }
}
