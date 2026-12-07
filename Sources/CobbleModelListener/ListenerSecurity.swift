import Foundation
import Hummingbird

/// A failed request, rendered in the error shape OpenAI-compatible clients read.
struct ListenerFailure: Error, Equatable {
    let status: HTTPResponse.Status
    let code: String
    let message: String

    var response: Response {
        let kind = status.code >= 500 ? "server_error" : "invalid_request_error"
        let body = ["error": ["message": message, "type": kind, "code": code]]
        return ListenerReply.json(body, status: status)
    }
}

enum ListenerReply {
    static func json(_ value: some Encodable, status: HTTPResponse.Status = .ok) -> Response {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Every reply body is a plain value type that always encodes.
        let data = (try? encoder.encode(value)) ?? Data("{}".utf8)
        return Response(
            status: status,
            headers: [.contentType: "application/json; charset=utf-8", .contentLength: "\(data.count)"],
            body: ResponseBody(byteBuffer: ByteBuffer(bytes: data))
        )
    }
}

/// The compute-only loopback boundary. Any process of the same user can already reach loopback, so the
/// listener adds no token; it refuses what only a browser page or a remote name would send.
enum ListenerSecurity {
    /// `127.0.0.1` or `localhost`, alone or with a port.
    static func isLoopbackAuthority(_ authority: String?) -> Bool {
        guard let authority else { return false }
        let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
        guard let host = parts.first, parts.count <= 2 else { return false }
        if parts.count == 2 {
            let port = parts[1]
            guard !port.isEmpty, port.count <= 5, port.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        }
        return host == "127.0.0.1" || host.lowercased() == "localhost"
    }

    static func rejection(authority: String?, hasOrigin: Bool) -> ListenerFailure? {
        if hasOrigin {
            return ListenerFailure(
                status: .forbidden, code: "origin_not_allowed",
                message: "The Model Listener does not serve requests that carry an Origin header."
            )
        }
        guard isLoopbackAuthority(authority) else {
            return ListenerFailure(
                status: .forbidden, code: "host_not_allowed",
                message: "The Model Listener serves only requests addressed to 127.0.0.1 or localhost."
            )
        }
        return nil
    }
}

/// Applies `ListenerSecurity` to every request, including ones no route matches.
struct ListenerSecurityMiddleware<Context: RequestContext>: RouterMiddleware {
    func handle(
        _ request: Request, context: Context, next: (Request, Context) async throws -> Response
    ) async throws -> Response {
        let rejection = ListenerSecurity.rejection(
            authority: request.head.authority, hasOrigin: request.headers[.origin] != nil
        )
        if let rejection { return rejection.response }
        return try await next(request, context)
    }
}
