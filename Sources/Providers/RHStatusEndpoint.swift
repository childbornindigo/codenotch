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
        let displayLabel: String?
        let label: String?
        let name: String?
        let status: String
        let usage: SubStationUsage?
        let retryAfterSeconds: Double?
        let reason: String?
        /// Set when the account sits in the pool's `_benched_until_paid` list —
        /// e.g. the main Claude OAuth with no active subscription. Still shown
        /// as a ring so the whole pool is visible, just in a calm "parked"
        /// state rather than a red error.
        let benched: Bool?
        let benchedReason: String?

        init(id: String,
             provider: String?,
             displayLabel: String? = nil,
             label: String? = nil,
             name: String? = nil,
             status: String,
             usage: SubStationUsage? = nil,
             retryAfterSeconds: Double? = nil,
             reason: String? = nil,
             benched: Bool? = nil,
             benchedReason: String? = nil) {
            self.id = id
            self.provider = provider
            self.displayLabel = displayLabel
            self.label = label
            self.name = name
            self.status = status
            self.usage = usage
            self.retryAfterSeconds = retryAfterSeconds
            self.reason = reason
            self.benched = benched
            self.benchedReason = benchedReason
        }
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

/// Sanitized usage relayed by SubStation.
///
/// Anthropic pool entries currently carry the same shape Claude Code's
/// `/api/oauth/usage` returns. OpenAI/Codex entries can carry Codex's own
/// `rateLimits` vocabulary, or an already-normalized `windows` array. The
/// endpoint is intentionally allowed to grow: an unknown but well-normalized
/// future provider can still draw its windows without a Codenotch release.
struct SubStationUsage: Decodable {
    let windows: [LimitWindow]
    let block: UsageBlock?

    init(windows: [LimitWindow], block: UsageBlock? = nil) {
        self.windows = windows
        self.block = block
    }

    init(from decoder: Decoder) throws {
        if let normalized = try? NormalizedUsage(from: decoder), !normalized.windows.isEmpty {
            self.windows = normalized.windows
            self.block = normalized.block
            return
        }

        if let codex = try? CodexRateLimitUsage(from: decoder), !codex.windows.isEmpty {
            self.windows = codex.windows
            self.block = codex.block
            return
        }

        if let anthropic = try? UsageResponse(from: decoder), anthropic.hasUsageKeys {
            self.windows = anthropic.limitWindows()
            self.block = nil
            return
        }

        self.windows = []
        self.block = nil
    }
}

private struct NormalizedUsage: Decodable {
    let windows: [LimitWindow]
    let block: UsageBlock?

    private enum CodingKeys: String, CodingKey {
        case windows
        case limitWindows
        case block
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try container.decodeIfPresent([Window].self, forKey: .windows)
            ?? container.decodeIfPresent([Window].self, forKey: .limitWindows)
            ?? []
        self.windows = decoded.map(\.limitWindow)
        self.block = try container.decodeIfPresent(Block.self, forKey: .block)?.usageBlock
    }

    private struct Window: Decodable {
        let id: String
        let label: String?
        let usedFraction: Double?
        let percent: Double?
        let usedPercent: Double?
        let utilization: Double?
        let remaining: Int?
        let used: Int?
        let resetsAt: Date?

        var limitWindow: LimitWindow {
            LimitWindow(
                id: id,
                label: label ?? UsageResponse.label(forKind: id),
                usedFraction: fraction,
                remaining: remaining,
                used: used,
                resetsAt: resetsAt
            )
        }

        private var fraction: Double? {
            if let usedFraction { return usedFraction }
            if let percent { return percent / 100 }
            if let usedPercent { return usedPercent / 100 }
            if let utilization { return utilization / 100 }
            return nil
        }
    }

    private struct Block: Decodable {
        let reason: String
        let resetsAt: Date?

        var usageBlock: UsageBlock { UsageBlock(reason: reason, resetsAt: resetsAt) }
    }
}

private struct CodexRateLimitUsage: Decodable {
    let windows: [LimitWindow]
    let block: UsageBlock?

    private struct Result: Decodable { let rateLimits: Limits? }
    private struct Limits: Decodable {
        let primary: Window?
        let secondary: Window?
        let rateLimitReachedType: String?

        init(primary: Window?, secondary: Window?, rateLimitReachedType: String?) {
            self.primary = primary
            self.secondary = secondary
            self.rateLimitReachedType = rateLimitReachedType
        }
    }
    private struct Window: Decodable {
        let usedPercent: Double?
        let windowDurationMins: Double?
        let resetsAt: Double?
    }

    private enum CodingKeys: String, CodingKey {
        case result
        case rateLimits
        case primary
        case secondary
        case rateLimitReachedType
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rootLimits = try container.decodeIfPresent(Limits.self, forKey: .rateLimits)
        let resultLimits = try container.decodeIfPresent(Result.self, forKey: .result)?.rateLimits
        let directLimits = Limits(
            primary: try container.decodeIfPresent(Window.self, forKey: .primary),
            secondary: try container.decodeIfPresent(Window.self, forKey: .secondary),
            rateLimitReachedType: try container.decodeIfPresent(String.self, forKey: .rateLimitReachedType)
        )
        let limits = resultLimits ?? rootLimits ?? directLimits

        self.windows = [
            Self.window(limits.primary, id: "primary"),
            Self.window(limits.secondary, id: "secondary")
        ].compactMap { $0 }

        if let reached = limits.rateLimitReachedType {
            let reset = limits.primary?.resetsAt ?? limits.secondary?.resetsAt
            self.block = UsageBlock(
                reason: Self.reason(forReachedType: reached),
                resetsAt: reset.map { Date(timeIntervalSince1970: $0) }
            )
        } else {
            self.block = nil
        }
    }

    private static func window(_ window: Window?, id: String) -> LimitWindow? {
        guard let window, let percent = window.usedPercent else { return nil }
        return LimitWindow(
            id: id,
            label: CodexUsage.label(windowSeconds: (window.windowDurationMins ?? 0) * 60, fallback: id),
            usedFraction: percent / 100,
            resetsAt: window.resetsAt.map { Date(timeIntervalSince1970: $0) }
        )
    }

    private static func reason(forReachedType type: String) -> String {
        switch type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "primary":
            return "Primary Codex limit reached"
        case "secondary":
            return "Secondary Codex limit reached"
        case "both", "all":
            return "Codex limits reached"
        default:
            return "Codex limit reached"
        }
    }
}
