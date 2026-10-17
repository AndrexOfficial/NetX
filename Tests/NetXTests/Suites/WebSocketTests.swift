import Foundation
import Testing
@testable import NetX

/// Needs a real network: run with `NETX_NETWORK_TESTS=1`.
@Suite("WebSocket (live echo server)", .tags(.streaming),
       .enabled(if: ProcessInfo.processInfo.environment["NETX_NETWORK_TESTS"] == "1", "Set NETX_NETWORK_TESTS=1 to run against the public echo server"))
struct WebSocketLiveTests {

    @Test(.timeLimit(.minutes(1))) func echoRoundTrip() async throws {
        var configuration = RequestClientConfigurator(needsLoader: false)
        configuration.logLevel = .off
        let client = URLRequestClient(requestClientConfigurator: configuration)
        let socket = try await client.webSocket(TestRouter(baseURL: "wss://echo.websocket.events", path: nil))
        let incoming = socket.messages()
        socket.connect()
        try await socket.send(.text("netx-ping"))

        var echoed = false
        for try await message in incoming {
            if case .text(let text) = message, text == "netx-ping" {
                echoed = true
                break
            }
        }
        socket.close()
        #expect(echoed)
        #expect(client.activeWebSockets.isEmpty)
    }
}

@Suite("WebSocket API surface", .tags(.streaming))
struct WebSocketAPITests {
    @Test func messagesAreHashable() {
        #expect(WebSocketMessage.text("a") == WebSocketMessage.text("a"))
        #expect(WebSocketMessage.binary(Data([1])) != WebSocketMessage.text("a"))
    }

    @Test func statesClassifyThemselves() {
        #expect(WebSocketConnection.State.open.isOpen)
        #expect(!WebSocketConnection.State.connecting.isOpen)
        #expect(WebSocketConnection.State.closed(code: nil, reason: nil).isTerminal)
        #expect(!WebSocketConnection.State.reconnecting(attempt: 2).isTerminal)
    }

    @Test func defaultOptions() {
        let options = WebSocketConnection.Options()
        #expect(options.reconnectsAutomatically)
        #expect(options.pingInterval == 30)
        #expect(options.outgoingQueueLimit == 100)
        #expect(options.reconnectPolicy == nil)
    }
}
