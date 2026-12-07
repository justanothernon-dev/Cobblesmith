import Foundation
import SmithCore

/// Allowlisted HTTPS transport: an ephemeral session, no redirects, and a hard ceiling on response bytes.
public struct LiveMapsHTTPTransport: MapsHTTPTransport {
    private let session: URLSession

    public init() { self.init(configuration: .ephemeral) }

    /// Tests pass an ephemeral configuration whose `protocolClasses` stub the network.
    init(configuration: URLSessionConfiguration) {
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    public func get(url: URL, headers: [String: String], timeout: Duration, maxBytes: Int) async throws
        -> HTTPResponse {
        try await send(url: url, method: "GET", headers: headers, body: nil, timeout: timeout, maxBytes: maxBytes)
    }

    public func post(url: URL, headers: [String: String], body: Data, timeout: Duration, maxBytes: Int)
        async throws -> HTTPResponse {
        try await send(url: url, method: "POST", headers: headers, body: body, timeout: timeout, maxBytes: maxBytes)
    }

    // swiftlint:disable:next function_parameter_count
    private func send(
        url: URL, method: String, headers: [String: String], body: Data?, timeout: Duration, maxBytes: Int
    ) async throws -> HTTPResponse {
        try MapsEndpointAllowlist.validate(url)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = TimeInterval(timeout.components.seconds)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let session = session
        let prepared = request
        do {
            return try await AsyncTimeout.withTimeout(
                after: timeout, timeoutError: MapsTransitError.timeout, onCancel: {},
                operation: { try await Self.load(prepared, session: session, maxBytes: maxBytes) })
        } catch let error as SmithError {
            throw error
        } catch let error as URLError where error.code == .timedOut {
            throw MapsTransitError.timeout
        } catch {
            throw MapsTransitError.unavailable
        }
    }

    private static func load(_ request: URLRequest, session: URLSession, maxBytes: Int) async throws
        -> HTTPResponse {
        let (stream, response) = try await session.bytes(for: request, delegate: RedirectRefusal())
        guard let http = response as? HTTPURLResponse else { throw MapsTransitError.unavailable }
        guard !(300..<400).contains(http.statusCode) else {
            stream.task.cancel()
            throw MapsTransitError.unavailable
        }
        guard http.expectedContentLength <= Int64(maxBytes) else {
            stream.task.cancel()
            throw MapsTransitError.tooLarge
        }
        var body = Data()
        body.reserveCapacity(Int(max(0, min(http.expectedContentLength, Int64(maxBytes)))))
        for try await byte in stream {
            guard body.count < maxBytes else {
                stream.task.cancel()
                throw MapsTransitError.tooLarge
            }
            body.append(byte)
        }
        var headers: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            if let name = name as? String, let value = value as? String { headers[name] = value }
        }
        return HTTPResponse(statusCode: http.statusCode, headers: headers, body: body)
    }
}

/// Refuses every HTTP redirect, so a request and its headers never leave the allowlisted endpoint.
private final class RedirectRefusal: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
