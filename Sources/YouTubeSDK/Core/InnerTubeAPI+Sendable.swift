import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct JSONSendable: @unchecked Sendable {
    public let value: [String: Any]
    public init(_ value: [String: Any]) {
        self.value = value
    }
}

extension InnerTubeAPI {
    func postSendable(endpoint: String, body: [String: Any], useAuth: Bool = false) async throws -> JSONSendable {
        var finalBody = makeBody(client: webClientContext)
        for (key, value) in body {
            finalBody[key] = value
        }
        let result = try await post(endpoint: endpoint, body: finalBody, useAuth: useAuth)
        return JSONSendable(result)
    }

    /// `postVisionOS` with its body and answer wrapped, so `hedged` can run it from a child task.
    func postVisionOSSendable(_ body: JSONSendable) async throws -> JSONSendable {
        JSONSendable(try await postVisionOS(body: body.value))
    }
}

extension URLRequest {
    /// Goes straight to HTTP/3 (QUIC) instead of TCP first. On a lossy link TCP stalls everything
    /// behind a lost packet and backs off 1, 2, 4, 8 s per resend; QUIC recovers per packet.
    /// YouTube's servers all speak it. Darwin only: Foundation on Android has no HTTP/3.
    mutating func preferQUIC() {
        #if canImport(Darwin)
        assumesHTTP3Capable = true
        #endif
    }
}
