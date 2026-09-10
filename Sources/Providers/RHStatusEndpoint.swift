import Foundation

/// The mini-side HTTP status shim both `SubStationPoolProvider` and
/// `RightHandLaneMonitor` read, over the existing Cloudflare tunnel — see
/// `SUBSTATION-PROVIDER-PLAN.md`'s "one remaining integration piece". Both
/// providers used to read local files directly, which only worked when this
/// app ran on the mini itself; this app's only real deployment target is
/// Dee's MacBook, so there is no local-file fallback here on purpose.
enum RHStatusEndpoint {
    static let url = URL(string: "https://rh-status.childbornindigo.com/status.json")!
    static let tokenFileURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".rh-status-token")

    struct Response: Decodable {
        let pool: [PoolEntry]
        let rhFleet: [String: LaneRecord]

        // `decoder.keyDecodingStrategy = .convertFromSnakeCase` already rewrites
        // the JSON's `rh_fleet` to `rhFleet` before key matching, so an explicit
        // `rhFleet = "rh_fleet"` raw value here never matched and threw
        // `keyNotFound` — silently emptying every tunnel-fed provider. Let the
        // strategy do the conversion; no CodingKeys override needed.
    }

    struct PoolEntry: Decodable {
        let id: String
        let provider: String?
        let status: String
        let usage: UsageResponse?
        let retryAfterSeconds: Double?
        let reason: String?
        /// Set when the account sits in the pool's `_benched_until_paid` list —
        /// e.g. the main Claude OAuth with no active subscription. Still shown
        /// as a ring so the whole pool is visible, just in a calm "parked"
        /// state rather than a red error.
        let benched: Bool?
        let benchedReason: String?
    }

    /// Placed once by Dee on the MacBook — this app never mints or rotates it,
    /// the same convention `GLMCredentials`/token-pool reads follow for a
    /// cross-machine credential with no shared keychain to put it in.
    static func token() -> String? {
        guard let raw = try? String(contentsOf: tokenFileURL, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    enum FetchError: Error {
        case noToken
        case badResponse(status: Int)
    }

    static func fetch(session: URLSession = .shared) async throws -> Response {
        guard let token = token() else { throw FetchError.noToken }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15

        let (data, urlResponse) = try await session.data(for: request)
        let status = (urlResponse as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw FetchError.badResponse(status: status) }

        return try decoder.decode(Response.self, from: data)
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = withFraction.date(from: text) ?? plain.date(from: text) { return date }
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Unparseable date \(text)")
            )
        }
        return decoder
    }()
}
