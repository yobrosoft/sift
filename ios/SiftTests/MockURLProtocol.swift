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
    }

    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> Stub)?
    private(set) static var lastRequest: URLRequest?
    private(set) static var lastBody: Data?
    private(set) static var recordedRequests: [(request: URLRequest, body: Data?)] = []
    static var onRequestStarted: ((URLRequest) -> Void)?

    static func reset() {
        lock.lock()
        handler = nil
        lastRequest = nil
        lastBody = nil
        recordedRequests = []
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
                guard let self else { return }
                let url = request.url ?? URL(string: "https://sift.test")!
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: stub.status,
                    httpVersion: "HTTP/1.1",
                    headerFields: stub.headers
                )!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: stub.body)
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

    override func stopLoading() {}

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
