import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum SourceHTTPSession {
    public static func make() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = SourceFetchLimits.requestTimeout
        configuration.timeoutIntervalForResource = SourceFetchLimits.resourceTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }
}

/// Accumulates `Data` chunks while enforcing `maxBytes`. Shared so Linux and Apple
/// tests can exercise the same overflow and boundary rules as the streaming client.
struct SourceHTTPChunkAccumulator: Sendable {
    let maxBytes: Int
    private(set) var data = Data()

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
        data.reserveCapacity(min(max(maxBytes, 0), 16_384))
    }

    static func contentLengthExceedsLimit(_ expectedContentLength: Int64, maxBytes: Int) -> Bool {
        expectedContentLength > Int64(maxBytes)
    }

    mutating func reserveCapacity(_ capacity: Int) {
        data.reserveCapacity(min(max(capacity, 0), max(maxBytes, 0)))
    }

    mutating func append(_ chunk: Data) throws {
        if chunk.count > maxBytes || data.count > maxBytes - chunk.count {
            throw SourceFetchError.oversizedResponse
        }
        data.append(chunk)
    }
}

enum SourceHTTPClient {
    static func get(
        session: URLSession,
        url: URL,
        accept: String,
        maxBytes: Int,
        extraHeaders: [String: String] = [:]
    ) async throws -> Data {
        let fetch = try await perform(
            session: session,
            url: url,
            accept: accept,
            maxBytes: maxBytes,
            extraHeaders: extraHeaders,
            validators: .empty,
            allowNotModified: false
        )
        return fetch.data
    }

    /// Conditional GET for RSS, Atom, and YouTube feeds. HTTP 304 is a clean success.
    static func getConditional(
        session: URLSession,
        url: URL,
        accept: String,
        maxBytes: Int,
        validators: SourceHTTPValidators
    ) async throws -> SourceHTTPFetch {
        try await perform(
            session: session,
            url: url,
            accept: accept,
            maxBytes: maxBytes,
            extraHeaders: [:],
            validators: validators,
            allowNotModified: true
        )
    }

    private static func perform(
        session: URLSession,
        url: URL,
        accept: String,
        maxBytes: Int,
        extraHeaders: [String: String],
        validators: SourceHTTPValidators,
        allowNotModified: Bool
    ) async throws -> SourceHTTPFetch {
        try Task.checkCancellation()
        guard WebURL.httpURL(from: url) != nil else {
            throw SourceFetchError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = SourceFetchLimits.requestTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("Sift/1.0", forHTTPHeaderField: "User-Agent")
        for (field, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        validators.apply(to: &request)

        let fetch: SourceHTTPFetch
        #if canImport(FoundationNetworking)
        fetch = try await getBuffered(
            session: session,
            request: request,
            maxBytes: maxBytes,
            allowNotModified: allowNotModified
        )
        #else
        fetch = try await getStreaming(
            session: session,
            request: request,
            maxBytes: maxBytes,
            allowNotModified: allowNotModified
        )
        #endif
        try Task.checkCancellation()
        return fetch
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == URLError.cancelled.rawValue
    }

    fileprivate static func validate(
        response: URLResponse,
        maxBytes: Int,
        allowNotModified: Bool
    ) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else {
            throw SourceFetchError.nonHTTPResponse
        }
        if allowNotModified, http.statusCode == 304 {
            return http
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SourceFetchError.httpStatus(http.statusCode)
        }
        if let rawLength = http.value(forHTTPHeaderField: "Content-Length"),
           let length = Int(rawLength),
           length > maxBytes {
            throw SourceFetchError.oversizedResponse
        }
        return http
    }

    fileprivate static func mapTransport(_ error: Error) throws -> Never {
        if isCancellation(error) {
            throw CancellationError()
        }
        throw SourceFetchError.transport(error.localizedDescription)
    }

    #if canImport(FoundationNetworking)
    private static func getBuffered(
        session: URLSession,
        request: URLRequest,
        maxBytes: Int,
        allowNotModified: Bool
    ) async throws -> SourceHTTPFetch {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try mapTransport(error)
        }
        let http = try validate(
            response: response,
            maxBytes: maxBytes,
            allowNotModified: allowNotModified
        )
        if http.statusCode == 304 {
            return SourceHTTPFetch(
                data: Data(),
                statusCode: 304,
                validators: SourceHTTPValidators.from(response: http)
            )
        }
        if data.count > maxBytes {
            throw SourceFetchError.oversizedResponse
        }
        return SourceHTTPFetch(
            data: data,
            statusCode: http.statusCode,
            validators: SourceHTTPValidators.from(response: http)
        )
    }
    #else
    private static func getStreaming(
        session: URLSession,
        request: URLRequest,
        maxBytes: Int,
        allowNotModified: Bool
    ) async throws -> SourceHTTPFetch {
        try Task.checkCancellation()

        let delegate = SourceHTTPStreamDelegate(
            maxBytes: maxBytes,
            allowNotModified: allowNotModified
        )
        let task = session.dataTask(with: request)
        task.delegate = delegate
        delegate.bind(task: task)

        do {
            let (data, http) = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    delegate.attach(continuation)
                    if Task.isCancelled {
                        delegate.cancel()
                        return
                    }
                    task.resume()
                }
            } onCancel: {
                delegate.cancel()
            }
            if http.statusCode == 304 {
                return SourceHTTPFetch(
                    data: Data(),
                    statusCode: 304,
                    validators: SourceHTTPValidators.from(response: http)
                )
            }
            return SourceHTTPFetch(
                data: data,
                statusCode: http.statusCode,
                validators: SourceHTTPValidators.from(response: http)
            )
        } catch let error as SourceFetchError {
            throw error
        } catch {
            try mapTransport(error)
        }
    }
    #endif
}

#if !canImport(FoundationNetworking)
/// Task-level data delegate. Redirect handling is intentionally omitted so
/// `URLSession` falls back to `session.delegate` (for example `XRedirectDenyingDelegate`).
final class SourceHTTPStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: Int
    private var accumulator: SourceHTTPChunkAccumulator
    private var httpResponse: HTTPURLResponse?
    private var pendingError: Error?
    private var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    private var pendingResult: Result<(Data, HTTPURLResponse), Error>?
    private var completed = false
    private var cancelled = false
    private var task: URLSessionDataTask?

    private let allowNotModified: Bool

    init(maxBytes: Int, allowNotModified: Bool = false) {
        self.maxBytes = maxBytes
        self.allowNotModified = allowNotModified
        self.accumulator = SourceHTTPChunkAccumulator(maxBytes: maxBytes)
        super.init()
    }

    func bind(task: URLSessionDataTask) {
        lock.lock()
        self.task = task
        lock.unlock()
    }

    func attach(_ continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) {
        lock.lock()
        if let pendingResult {
            self.pendingResult = nil
            completed = true
            lock.unlock()
            continuation.resume(with: pendingResult)
            return
        }
        if cancelled {
            completed = true
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let pendingError = self.pendingError
        let task = self.task
        lock.unlock()
        task?.cancel()
        if let pendingError {
            finish(.failure(pendingError))
        } else {
            finish(.failure(CancellationError()))
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        do {
            let http = try SourceHTTPClient.validate(
                response: response,
                maxBytes: maxBytes,
                allowNotModified: allowNotModified
            )
            if http.statusCode != 304,
               SourceHTTPChunkAccumulator.contentLengthExceedsLimit(
                response.expectedContentLength,
                maxBytes: maxBytes
               ) {
                throw SourceFetchError.oversizedResponse
            }
            lock.lock()
            httpResponse = http
            if http.statusCode != 304, response.expectedContentLength > 0 {
                accumulator.reserveCapacity(Int(response.expectedContentLength))
            }
            lock.unlock()
            completionHandler(.allow)
        } catch {
            lock.lock()
            pendingError = error
            lock.unlock()
            completionHandler(.cancel)
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if completed || cancelled || pendingError != nil {
            lock.unlock()
            return
        }
        if httpResponse?.statusCode == 304 {
            lock.unlock()
            return
        }
        do {
            try accumulator.append(data)
            lock.unlock()
        } catch {
            pendingError = error
            let task = self.task ?? dataTask
            lock.unlock()
            task.cancel()
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let pendingError = self.pendingError
        let cancelled = self.cancelled
        let httpResponse = self.httpResponse
        let body = accumulator.data
        lock.unlock()

        if let pendingError {
            finish(.failure(pendingError))
            return
        }
        if cancelled {
            finish(.failure(CancellationError()))
            return
        }
        if let error {
            if SourceHTTPClient.isCancellation(error) {
                finish(.failure(CancellationError()))
            } else {
                finish(.failure(SourceFetchError.transport(error.localizedDescription)))
            }
            return
        }
        guard let httpResponse else {
            finish(.failure(SourceFetchError.nonHTTPResponse))
            return
        }
        if httpResponse.statusCode != 304, body.count > maxBytes {
            finish(.failure(SourceFetchError.oversizedResponse))
            return
        }
        finish(.success((httpResponse.statusCode == 304 ? Data() : body, httpResponse)))
    }

    private func finish(_ result: Result<(Data, HTTPURLResponse), Error>) {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return
        }
        if let continuation {
            completed = true
            self.continuation = nil
            lock.unlock()
            continuation.resume(with: result)
            return
        }
        if pendingResult == nil {
            pendingResult = result
        }
        lock.unlock()
    }
}
#endif
