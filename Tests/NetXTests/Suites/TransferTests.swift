import Foundation
import Testing
@testable import NetX

@Suite("Downloads & uploads", .tags(.transfers))
struct TransferTests {
    let server = MockServer()
    let client = TestSupport.makeClient()

    private var payload: Data {
        Data((0..<64 * 1024).map { UInt8(truncatingIfNeeded: $0) })
    }

    private func stubFile(_ path: String = "file.bin") -> Data {
        let body = payload
        let chunks = stride(from: 0, to: body.count, by: 16 * 1024).map { body[$0..<min($0 + 16 * 1024, body.count)] }
        server.stub("GET", "/\(path)", MockResponse(status: 200,
                                                      headers: ["Content-Length": "\(body.count)", "Content-Type": "application/octet-stream"],
                                                      chunks: chunks,
                                                      chunkDelay: 0.005))
        return body
    }

    @Test func downloadReportsProgressThenTheFile() async throws {
        let expected = stubFile()
        var progress: [TransferProgress] = []
        var finished: (URL, NetXResponse)?
        for try await event in client.download(TestRouter(server: server, path: "file.bin")) {
            switch event {
            case .progress(let value): progress.append(value)
            case .finished(let url, let response): finished = (url, response)
            }
        }
        let (fileURL, response) = try #require(finished)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        #expect(!progress.isEmpty)
        #expect(progress.map(\.completedBytes) == progress.map(\.completedBytes).sorted())
        #expect(progress.last?.completedBytes == Int64(expected.count))
        #expect(progress.last?.fractionCompleted == 1)
        #expect(try Data(contentsOf: fileURL) == expected)
        #expect(response.statusCode == 200)
        #expect(response.mimeType == "application/octet-stream")
        #expect(client.metrics.snapshot().bytesReceived == expected.count)
    }

    @Test func downloadMovesTheFileToTheDestination() async throws {
        let expected = stubFile("report.pdf")
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("netx-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("report.pdf")
        defer { try? FileManager.default.removeItem(at: destination.deletingLastPathComponent()) }

        var finishedURL: URL?
        for try await event in client.download(TestRouter(server: server, path: "report.pdf"), to: destination) {
            if case .finished(let url, _) = event { finishedURL = url }
        }
        #expect(finishedURL == destination)
        #expect(try Data(contentsOf: destination) == expected)
    }

    @Test func downloadHTTPErrorIsThrown() async {
        server.stub("GET", "/missing.bin", .status(404, body: "not here"))
        let error = await #expect(throws: NetXError.self) {
            for try await _ in client.download(TestRouter(server: server, path: "missing.bin")) {}
        }
        #expect(error?.statusCode == 404)
    }

    @Test(.offline) func downloadFailsFastWhenOffline() async {
        let offlineClient = TestSupport.makeClient()
        let error = await #expect(throws: NetXError.self) {
            for try await _ in offlineClient.download(TestRouter(server: server, path: "file.bin")) {}
        }
        #expect(error?.isConnectionAbsent == true)
        #expect(server.requestCount() == 0)
    }

    @Test func cancellingTheConsumerStopsTheTransfer() async throws {
        server.stub("GET", "/big.bin", MockResponse(status: 200, chunks: Array(repeating: Data(repeating: 1, count: 1024), count: 500), chunkDelay: 0.01))
        let consumer = Task { () throws -> (events: Int, wasCancelled: Bool) in
            var events = 0
            for try await _ in client.download(TestRouter(server: server, path: "big.bin")) {
                events += 1
            }
            // Standard AsyncSequence semantics: a cancelled consumer sees the stream end, not an error.
            return (events, Task.isCancelled)
        }
        try await TestSupport.sleep(0.1)
        consumer.cancel()
        let outcome = try await consumer.value
        #expect(outcome.wasCancelled)
        #expect(outcome.events < 500)

        // The underlying download task is cancelled too; the failure is recorded asynchronously.
        var attempts = 0
        while client.metrics.snapshot().cancelled == 0, attempts < 100 {
            try await TestSupport.sleep(0.02)
            attempts += 1
        }
        #expect(client.metrics.snapshot().cancelled == 1)
        #expect(client.metrics.snapshot().succeeded == 0)
    }

    @Test func uploadReportsProgressAndDecodesTheResponse() async throws {
        var form = MultipartFormData()
        form.addField(key: "title", value: "big file")
        form.addFile(key: "file", data: payload, fileName: "payload.bin")
        let router = TestRouter(server: server, path: "upload", method: .post).with { $0.multipartFormDataBody = form }
        server.stub("POST", "/upload", .json(Item(id: 1, name: "uploaded")))

        var progress: [TransferProgress] = []
        var result: Item?
        for try await event in client.upload(router, as: Item.self) {
            switch event {
            case .progress(let value): progress.append(value)
            case .finished(let item, let response):
                result = item
                #expect(response.statusCode == 200)
            }
        }
        #expect(result == Item(id: 1, name: "uploaded"))
        #expect(progress.map(\.completedBytes) == progress.map(\.completedBytes).sorted())
        let request = try #require(server.lastRequest)
        #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data") == true)
    }

    @Test func uploadWithoutBodyIsRejected() async {
        let error = await #expect(throws: NetXError.self) {
            for try await _ in client.upload(TestRouter(server: server, path: "upload", method: .post), as: Item.self) {}
        }
        guard case .networkFailed(reason: .missingMultipartData)? = error else {
            Issue.record("Expected missingMultipartData, got \(String(describing: error))")
            return
        }
    }

    @Test func uploadHTTPErrorIsThrown() async {
        let router = TestRouter(server: server, path: "upload", method: .post).with { $0.bodyAsData = Data("x".utf8) }
        server.stub("POST", "/upload", .json(["error": true, "reason": "Too large"] as [String: AnyCodable], status: 413))
        let error = await #expect(throws: NetXError.self) {
            for try await _ in client.upload(router, as: Item.self) {}
        }
        #expect(error?.statusCode == 413)
        #expect(error?.errorDescription == "Too large")
    }

    @Test func progressFractionIsComputedOnlyWhenTotalIsKnown() {
        #expect(TransferProgress(completedBytes: 50, totalBytes: 200).fractionCompleted == 0.25)
        #expect(TransferProgress(completedBytes: 300, totalBytes: 200).fractionCompleted == 1)
        #expect(TransferProgress(completedBytes: 50, totalBytes: nil).fractionCompleted == nil)
    }

    @Test func progressManagerIsDrivenOnIOS27() async throws {
        guard #available(iOS 27, *) else { return }
        let expected = stubFile("tracked.bin")
        let (events, reporter) = client.downloadWithProgress(TestRouter(server: server, path: "tracked.bin"))
        var finishedURL: URL?
        for try await event in events {
            if case .finished(let url, _) = event { finishedURL = url }
        }
        if let finishedURL { try? FileManager.default.removeItem(at: finishedURL) }
        #expect(finishedURL != nil)
        #expect(reporter.fractionCompleted == 1)
        #expect(reporter.isFinished)
        #expect(reporter.totalCount == expected.count)
    }

    @Test func failedDownloadsNeverTouchTheDestination() async throws {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("netx-keep-\(UUID().uuidString).txt")
        try Data("precious".utf8).write(to: destination)
        defer { try? FileManager.default.removeItem(at: destination) }
        server.stub("GET", "/config", .status(503, body: "<html>maintenance</html>"))
        let error = await #expect(throws: NetXError.self) {
            for try await _ in client.download(TestRouter(server: server, path: "config"), to: destination) {}
        }
        #expect(error?.statusCode == 503)
        #expect(try String(contentsOf: destination, encoding: .utf8) == "precious", "the existing file must survive a failed download")
        #expect(error?.responseData == nil || String(decoding: error?.responseData ?? Data(), as: UTF8.self).contains("maintenance"))
    }

    @Test func downloadRefusesADirectoryAsDestination() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("netx-dir-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("inside".utf8).write(to: directory.appendingPathComponent("file.txt"))
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = stubFile("payload.bin")
        let error = await #expect(throws: NetXError.self) {
            for try await _ in client.download(TestRouter(server: server, path: "payload.bin"), to: directory) {}
        }
        #expect(error?.isGenericError == true)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("file.txt").path), "the directory must be left untouched")
    }
}
