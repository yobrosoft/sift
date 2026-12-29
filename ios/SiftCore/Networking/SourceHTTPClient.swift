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

enum SourceHTTPClient {
    static func get(
        session: URLSession,
        url: URL,
        accept: String,
        maxBytes: Int,
        extraHeaders: [String: String] = [:]
    ) async throws -> Data {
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

        #if canImport(FoundationNetworking)
        return try await getBuffered(session: session, request: request, maxBytes: maxBytes)
        #else
        return try await getStreaming(session: session, request: request, maxBytes: maxBytes)
        #endif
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

    private static func validate(response: URLResponse, maxBytes: Int) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else {
            throw SourceFetchError.nonHTTPResponse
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

    private static func mapTransport(_ error: Error) throws -> Never {
        if isCancellation(error) {
            throw CancellationError()
        }
        throw SourceFetchError.transport(error.localizedDescription)
    }

    #if canImport(FoundationNetworking)
    private static func getBuffered(
        session: URLSession,
        request: URLRequest,
        maxBytes: Int
    ) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try mapTransport(error)
        }
        _ = try validate(response: response, maxBytes: maxBytes)
        if data.count > maxBytes {
            throw SourceFetchError.oversizedResponse
        }
        return data
    }
    #else
    private static func getStreaming(
        session: URLSession,
        request: URLRequest,
        maxBytes: Int
    ) async throws -> Data {
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            try mapTransport(error)
        }

        _ = try validate(response: response, maxBytes: maxBytes)

        var data = Data()
        data.reserveCapacity(min(maxBytes, 16_384))
        var buffer: [UInt8] = []
        buffer.reserveCapacity(16_384)

        do {
            for try await byte in bytes {
                try Task.checkCancellation()
                buffer.append(byte)
                if buffer.count == 16_384 {
                    data.append(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                    if data.count > maxBytes {
                        throw SourceFetchError.oversizedResponse
                    }
                }
            }
        } catch let error as SourceFetchError {
            throw error
        } catch {
            try mapTransport(error)
        }

        if !buffer.isEmpty {
            data.append(contentsOf: buffer)
        }
        if data.count > maxBytes {
            throw SourceFetchError.oversizedResponse
        }
        return data
    }
    #endif
}
