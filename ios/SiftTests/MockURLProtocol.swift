import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class MockURLProtocol: URLProtocol {
    struct Stub {
        var status: Int
        var headers: [String: String]
        var body: Data
        var hold: DispatchSemaphore? = nil
        var chunkSize: Int? = nil
    }

    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> Stub)?
    private(set) static var lastRequest: URLRequest?
    private(set) static var lastBody: Data?
    private(set) static var recordedRequests: [(request: URLRequest, body: Data?)] = []
    private(set) static var deliveredBodyBytes = 0
    static var onRequestStarted: ((URLRequest) -> Void)?
    private let stateLock = NSLock()
    private var stopped = false

    private var isStopped: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }

    static func reset() {
        lock.lock()
        handler = nil
        lastRequest = nil
        lastBody = nil
        recordedRequests = []
        deliveredBodyBytes = 0
        onRequestStarted = nil
        lock.unlock()
    }

    static func requestCount(path: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests.filter { $0.request.url?.path == path }.count
    }

    static func requests(path: String) -> [(request: URLRequest, body: Data?)] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests.filter { $0.request.url?.path == path }
    }

    static func setHandler(_ handler: @escaping (URLRequest) throws -> Stub) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.lastRequest = request
        Self.lastBody = Self.readBody(from: request)
        Self.recordedRequests.append((request, Self.lastBody))
        let handler = Self.handler
        let started = Self.onRequestStarted
        Self.lock.unlock()

        started?(request)

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let stub = try handler(request)
            let finish = { [weak self] in
                guard let self, !self.isStopped else { return }
                let url = request.url ?? URL(string: "https://sift.test")!
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: stub.status,
                    httpVersion: "HTTP/1.1",
                    headerFields: stub.headers
                )!
                #if !canImport(FoundationNetworking)
                // Linux FoundationNetworking fatals on URLProtocol redirect callbacks.
                // On Apple, wasRedirectedTo lets URLSession consult session.delegate
                // (including XRedirectDenyingDelegate) while a task delegate is attached.
                // After a refused redirect, CFNetwork still waits for this protocol to
                // deliver the 3xx as the final response; returning here hangs until timeout.
                if (300..<400).contains(stub.status),
                   let location = stub.headers["Location"] ?? stub.headers["location"],
                   let redirectURL = URL(string: location, relativeTo: url)?.absoluteURL {
                    var redirected = request
                    redirected.url = redirectURL
                    self.client?.urlProtocol(
                        self,
                        wasRedirectedTo: redirected,
                        redirectResponse: response
                    )
                }
                #endif
                guard !self.isStopped else { return }
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                guard !self.isStopped else { return }
                self.deliver(stub.body, chunkSize: stub.chunkSize)
                guard !self.isStopped else { return }
                self.client?.urlProtocolDidFinishLoading(self)
            }
            if let hold = stub.hold {
                DispatchQueue.global().async {
                    hold.wait()
                    finish()
                }
            } else {
                finish()
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        stateLock.lock()
        stopped = true
        stateLock.unlock()
    }

    private func deliver(_ body: Data, chunkSize: Int?) {
        guard let chunkSize, chunkSize > 0, !body.isEmpty else {
            if !isStopped {
                client?.urlProtocol(self, didLoad: body)
                Self.recordDeliveredBytes(body.count)
            }
            return
        }

        #if canImport(FoundationNetworking)
        // Linux FoundationNetworking `session.data(for:)` keeps only the first
        // URLProtocol chunk, so deliver the full body in one callback.
        if !isStopped {
            client?.urlProtocol(self, didLoad: body)
            Self.recordDeliveredBytes(body.count)
        }
        return
        #else

        var offset = 0
        while offset < body.count {
            if isStopped { return }
            let end = min(offset + chunkSize, body.count)
            let chunk = body.subdata(in: offset..<end)
            client?.urlProtocol(self, didLoad: chunk)
            Self.recordDeliveredBytes(chunk.count)
            offset = end
        }
        #endif
    }

    private static func recordDeliveredBytes(_ count: Int) {
        lock.lock()
        deliveredBodyBytes += count
        lock.unlock()
    }

    private static func readBody(from request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}
