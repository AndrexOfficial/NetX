//
//  Transfers.swift
//  NetX
//

import Foundation

/// Progress of an upload or download.
public struct TransferProgress: Sendable, Hashable {
    public let completedBytes: Int64
    /// `nil` when the server did not announce the size.
    public let totalBytes: Int64?

    public init(completedBytes: Int64, totalBytes: Int64?) {
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
    }

    public var fractionCompleted: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, Double(completedBytes) / Double(totalBytes))
    }
}

public enum DownloadEvent: Sendable {
    case progress(TransferProgress)
    case finished(fileURL: URL, response: NetXResponse)
}

public enum UploadEvent<Value: Sendable>: Sendable {
    case progress(TransferProgress)
    case finished(Value, response: NetXResponse)
}

/// Session delegate used for uploads and downloads with progress on every iOS version.
final class TransferDelegate: NSObject, URLSessionDownloadDelegate, URLSessionDataDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case response(RequestTransport.ResponseHead)
        case data(Data)
        case progress(completed: Int64, total: Int64?)
        case downloaded(URL)
    }

    let events: AsyncThrowingStream<Event, any Error>
    private let continuation: AsyncThrowingStream<Event, any Error>.Continuation

    override init() {
        var captured: AsyncThrowingStream<Event, any Error>.Continuation!
        events = AsyncThrowingStream { captured = $0 }
        continuation = captured
        super.init()
    }

    /// Directory where downloads land before the caller validates the response.
    static var stagingDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("com.netx.downloads", isDirectory: true)
    }

    // MARK: Download

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let total: Int64? = totalBytesExpectedToWrite == NSURLSessionTransferSizeUnknown ? nil : totalBytesExpectedToWrite
        continuation.yield(.progress(completed: totalBytesWritten, total: total))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse {
            continuation.yield(.response(RequestTransport.ResponseHead(http)))
        }
        // The temporary file is deleted when this method returns, so move it synchronously to a staging location
        // owned by NetX. The destination chosen by the caller is only written once the status code was accepted.
        let staging = Self.stagingDirectory.appendingPathComponent("netx-download-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: Self.stagingDirectory, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: staging)
            continuation.yield(.downloaded(staging))
        } catch {
            continuation.finish(throwing: error)
        }
    }

    // MARK: Data (upload responses)

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            continuation.yield(.response(RequestTransport.ResponseHead(http)))
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        continuation.yield(.data(data))
    }

    // MARK: Task

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        let total: Int64? = totalBytesExpectedToSend == NSURLSessionTransferSizeUnknown ? nil : totalBytesExpectedToSend
        continuation.yield(.progress(completed: totalBytesSent, total: total))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error {
            continuation.finish(throwing: error)
        } else {
            continuation.finish()
        }
    }
}
