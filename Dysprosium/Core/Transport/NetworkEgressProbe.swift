import Foundation
import Observation

/// Resolved public egress IP & geolocation snapshot measured strictly through `SystemProxyBridge`
/// so the displayed endpoint always matches Dysprosium's actual WebKit and transport egress path.
public struct NetworkEgressSnapshot: Equatable, Sendable {
    public let ip: String
    public let countryCode: String?
    public let city: String?
    public let region: String?
    public let organization: String?
    public let proxyLabel: String
    public let checkedAt: Date

    public init(
        ip: String,
        countryCode: String? = nil,
        city: String? = nil,
        region: String? = nil,
        organization: String? = nil,
        proxyLabel: String,
        checkedAt: Date = Date()
    ) {
        self.ip = ip
        self.countryCode = countryCode
        self.city = city
        self.region = region
        self.organization = organization
        self.proxyLabel = proxyLabel
        self.checkedAt = checkedAt
    }

    /// Converts a 2-letter ISO-3166-1 alpha-2 country code (e.g. `"CL"`) into its flag emoji (`"🇨🇱"`).
    public var flagEmoji: String? {
        guard let raw = countryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              raw.count == 2 else {
            return nil
        }
        let base: UInt32 = 127_397
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            guard scalar.value >= 65 && scalar.value <= 90,
                  let indicator = UnicodeScalar(base + scalar.value) else {
                return nil
            }
            scalars.append(indicator)
        }
        return String(scalars)
    }

    public var compactBadgeText: String {
        if let flag = flagEmoji, let code = countryCode?.uppercased() {
            return "\(flag) \(code)"
        }
        if let code = countryCode?.uppercased(), !code.isEmpty {
            return code
        }
        return ip
    }

    public var locationSummary: String {
        var parts: [String] = []
        if let city, !city.isEmpty { parts.append(city) }
        if let region, !region.isEmpty, region != city { parts.append(region) }
        if let code = countryCode?.uppercased(), !code.isEmpty { parts.append(code) }
        return parts.joined(separator: ", ")
    }
}

/// Demand-driven public egress IP probe backed strictly by `SystemProxyBridge.acquireSessionLease(.egressProbe)`.
/// Caches per active `ProxyDescriptor` with zero background polling; re-probes only on manual refresh
/// or when the active proxy descriptor changes.
@MainActor
@Observable
public final class NetworkEgressProbe {
    public static let shared = NetworkEgressProbe()

    public private(set) var snapshot: NetworkEgressSnapshot?
    public private(set) var isRefreshing: Bool = false
    public private(set) var lastError: String?

    private static let failedProbeBackoffInterval: TimeInterval = 60

    @ObservationIgnored private var lastProbedDescriptor: SystemProxyBridge.ProxyDescriptor?
    @ObservationIgnored private var lastAttemptedAt: Date?
    @ObservationIgnored private var hasProbedOnce: Bool = false
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var checkTask: Task<Void, Never>?

    private init() {}

    public static func formatProxyLabel(_ descriptor: SystemProxyBridge.ProxyDescriptor?) -> String {
        guard let descriptor else { return L("Direct") }
        let scheme = (descriptor.kind == .socks5) ? "SOCKS5" : "HTTP"
        return "\(scheme) \(descriptor.host):\(descriptor.port)"
    }

    /// Triggers a single probe only if none has run yet, the cached snapshot is older than `maxAge`,
    /// or the resolved `SystemProxyBridge` descriptor has changed. Resolves the active proxy descriptor
    /// off `@MainActor` so loopback socket checks never hitch `.onAppear`.
    public func refreshIfNeeded(maxAge: TimeInterval = 300) {
        guard !isRefreshing, checkTask == nil else { return }
        checkTask = Task { @MainActor [weak self] in
            let current = await Task.detached(priority: .utility) {
                SystemProxyBridge.currentDescriptor()
            }.value
            guard let self else { return }
            self.checkTask = nil
            guard !Task.isCancelled, !self.isRefreshing else { return }
            let now = Date()
            if self.hasProbedOnce, current == self.lastProbedDescriptor {
                if let snapshot = self.snapshot {
                    if now.timeIntervalSince(snapshot.checkedAt) < maxAge {
                        return
                    }
                    if let lastAttemptedAt = self.lastAttemptedAt,
                       lastAttemptedAt > snapshot.checkedAt,
                       now.timeIntervalSince(lastAttemptedAt) < Self.failedProbeBackoffInterval {
                        return
                    }
                } else if let lastAttemptedAt = self.lastAttemptedAt,
                          now.timeIntervalSince(lastAttemptedAt) < Self.failedProbeBackoffInterval {
                    return
                }
            }
            self.refresh(resolvedDescriptor: current)
        }
    }

    public func refresh() {
        checkTask?.cancel()
        checkTask = nil
        activeTask?.cancel()
        isRefreshing = true
        lastError = nil

        activeTask = Task { @MainActor [weak self] in
            let descriptor = await Task.detached(priority: .utility) {
                SystemProxyBridge.currentDescriptor()
            }.value
            guard let self, !Task.isCancelled else { return }
            await self.performLiveProbe(descriptor: descriptor)
        }
    }

    private func refresh(resolvedDescriptor descriptor: SystemProxyBridge.ProxyDescriptor?) {
        checkTask?.cancel()
        checkTask = nil
        activeTask?.cancel()
        isRefreshing = true
        lastError = nil

        activeTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.performLiveProbe(descriptor: descriptor)
        }
    }

    private func performLiveProbe(descriptor: SystemProxyBridge.ProxyDescriptor?) async {
        let proxyLabel = Self.formatProxyLabel(descriptor)
        let result = await Self.probeLiveEgress(descriptor: descriptor, proxyLabel: proxyLabel)
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let snap):
            self.isRefreshing = false
            self.hasProbedOnce = true
            self.lastProbedDescriptor = descriptor
            self.lastAttemptedAt = snap.checkedAt
            self.snapshot = snap
            self.lastError = nil
        case .failure(let message):
            self.isRefreshing = false
            self.hasProbedOnce = true
            self.lastProbedDescriptor = descriptor
            self.lastAttemptedAt = Date()
            self.lastError = message
        case .cancelled:
            break
        }
    }

    private enum ProbeOutcome: Sendable {
        case success(NetworkEgressSnapshot)
        case failure(String)
        case cancelled
    }

    private nonisolated static func probeLiveEgress(
        descriptor: SystemProxyBridge.ProxyDescriptor?,
        proxyLabel: String
    ) async -> ProbeOutcome {
        guard !Task.isCancelled else { return .cancelled }

        // Primary: ipinfo.io free JSON endpoint (IP + city + region + country + ASN/org, no API key).
        if let ipInfoURL = URL(string: "https://ipinfo.io/json") {
            let lease = SystemProxyBridge.acquireSessionLease(
                for: .egressProbe,
                targetURL: ipInfoURL,
                descriptorOverride: .some(descriptor)
            )
            defer { lease.release() }
            var req = URLRequest(url: ipInfoURL)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if let (data, resp) = try? await lease.session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               let parsed = parseIPInfoJSON(data, proxyLabel: proxyLabel) {
                return .success(parsed)
            }
        }

        guard !Task.isCancelled else { return .cancelled }

        // Fallback: Cloudflare edge trace (free, unlimited, works reliably on datacenter egress IPs).
        if let cfURL = URL(string: "https://cloudflare.com/cdn-cgi/trace") {
            let lease = SystemProxyBridge.acquireSessionLease(
                for: .egressProbe,
                targetURL: cfURL,
                descriptorOverride: .some(descriptor)
            )
            defer { lease.release() }
            do {
                let (data, resp) = try await lease.session.data(from: cfURL)
                if let http = resp as? HTTPURLResponse,
                   (200..<300).contains(http.statusCode),
                   let text = String(data: data, encoding: .utf8),
                   let parsed = parseCloudflareTrace(text, proxyLabel: proxyLabel) {
                    return .success(parsed)
                }
            } catch {
                if Task.isCancelled { return .cancelled }
                return .failure(error.localizedDescription)
            }
        }

        return Task.isCancelled ? .cancelled : .failure(L("Could not determine public IP"))
    }

    public nonisolated static func parseIPInfoJSON(_ data: Data, proxyLabel: String) -> NetworkEgressSnapshot? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawIP = (obj["ip"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawIP.isEmpty else {
            return nil
        }
        let country = (obj["country"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let city = (obj["city"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let region = (obj["region"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let org = (obj["org"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return NetworkEgressSnapshot(
            ip: rawIP,
            countryCode: (country?.isEmpty == false) ? country : nil,
            city: (city?.isEmpty == false) ? city : nil,
            region: (region?.isEmpty == false) ? region : nil,
            organization: (org?.isEmpty == false) ? org : nil,
            proxyLabel: proxyLabel
        )
    }

    public nonisolated static func parseCloudflareTrace(_ text: String, proxyLabel: String) -> NetworkEgressSnapshot? {
        var kv: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            kv[String(parts[0]).trimmingCharacters(in: .whitespaces)] =
                String(parts[1]).trimmingCharacters(in: .whitespaces)
        }
        guard let ip = kv["ip"], !ip.isEmpty else { return nil }
        let loc = kv["loc"]
        let colo = kv["colo"].map { "Cloudflare \($0)" }
        return NetworkEgressSnapshot(
            ip: ip,
            countryCode: (loc?.isEmpty == false && loc != "XX") ? loc : nil,
            city: nil,
            region: nil,
            organization: colo,
            proxyLabel: proxyLabel
        )
    }
}
