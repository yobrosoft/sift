import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum SourceHTTPClient {
    static func get(
        session: URLSession,
        url: URL,
        accept: String,
        maxBytes: Int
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

        #if canImport(FoundationNetworking)
        return try await getBuffered(session: session, request: request, maxBytes: maxBytes)
        #else
        return try await getStreaming(session: session, request: request, maxBytes: maxBytes)
        #endif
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
            throw SourceFetchError.transport(error.localizedDescription)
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
            throw SourceFetchError.transport(error.localizedDescription)
        }

        _ = try validate(response: response, maxBytes: maxBytes)

        var data = Data()
        data.reserveCapacity(min(maxBytes, 16_384))
        var buffer: [UInt8] = []
        buffer.reserveCapacity(16_384)

        do {
            for try await byte in bytes {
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
            throw SourceFetchError.transport(error.localizedDescription)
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
