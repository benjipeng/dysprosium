import Foundation
import Network
import OSLog
import WebKit

@MainActor
private enum SystemProxyWebKitRegistry {
    final class TrackedDataStore {
        weak var store: WKWebsiteDataStore?
        var applied: SystemProxyBridge.ProxyDescriptor?

        init(store: WKWebsiteDataStore, applied: SystemProxyBridge.ProxyDescriptor?) {
            self.store = store
            self.applied = applied
        }
    }

    static var trackedDataStores: [ObjectIdentifier: TrackedDataStore] = [:]
    static var pathMonitor: NWPathMonitor?
}

/// WebKit `WKWebsiteDataStore` synchronization adapter for `SystemProxyBridge` (core lives in `Core/Transport/SystemProxyBridge.swift`).
public extension SystemProxyBridge {
    @MainActor
    private static func ensurePathMonitorStarted() {
        guard SystemProxyWebKitRegistry.pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { _ in
            let current = Self.currentDescriptor()
            Task { @MainActor in
                Self.applyToAllTrackedDataStores(descriptor: current)
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.dysprosium.system-proxy-monitor", qos: .utility))
        SystemProxyWebKitRegistry.pathMonitor = monitor
    }

    /// Re-evaluates all live `WKWebsiteDataStore` instances off `@MainActor` (avoiding main-thread
    /// socket probes on Mac Catalyst) and applies any updated proxy configuration on `@MainActor`.
    static func syncAllTrackedDataStoresAsync() {
        Task.detached(priority: .utility) {
            let current = Self.currentDescriptor()
            await MainActor.run {
                Self.applyToAllTrackedDataStores(descriptor: current)
            }
        }
    }

    /// Re-evaluates all live `WKWebsiteDataStore` instances whenever network interfaces, VPN/TUN
    /// state, or Wi-Fi proxy settings change in foreground (e.g., Wi-Fi -> 5G handoff or Control Center VPN toggle).
    @MainActor
    static func syncAllTrackedDataStores() {
        applyToAllTrackedDataStores(descriptor: currentDescriptor())
    }

    @MainActor
    private static func applyToAllTrackedDataStores(descriptor current: ProxyDescriptor?) {
        var staleKeys: [ObjectIdentifier] = []
        for (key, tracked) in SystemProxyWebKitRegistry.trackedDataStores {
            guard let store = tracked.store else {
                staleKeys.append(key)
                continue
            }
            apply(descriptor: current, to: store, tracked: tracked)
        }
        for key in staleKeys {
            SystemProxyWebKitRegistry.trackedDataStores.removeValue(forKey: key)
        }
    }

    @MainActor
    private static func apply(
        descriptor current: ProxyDescriptor?,
        to dataStore: WKWebsiteDataStore,
        tracked: SystemProxyWebKitRegistry.TrackedDataStore
    ) {
        guard tracked.applied != current else { return }
        if let current {
            dataStore.proxyConfigurations = makeProxyConfigurations(for: current)
            logger.notice("Synced WKWebsiteDataStore proxy=\(current.kind.rawValue, privacy: .public) \(current.host, privacy: .public):\(current.port) (allowFailover=false, excluded=\(current.excludedDomains.count))")
        } else {
            dataStore.proxyConfigurations = []
            logger.notice("Cleared WKWebsiteDataStore explicit proxy (no active manual OS proxy)")
        }
        tracked.applied = current
    }

    /// Idempotently synchronizes `WKWebsiteDataStore.proxyConfigurations` with the OS manual proxy
    /// and registers the data store for live `NWPathMonitor` updates.
    /// Uses the cached descriptor so WebView creation never blocks `@MainActor` on a loopback probe; a stale
    /// cache refreshes off-main and re-applies to every tracked store via `syncAllTrackedDataStoresAsync()`.
    @MainActor
    static func sync(dataStore: WKWebsiteDataStore) {
        ensurePathMonitorStarted()
        let current = currentDescriptorNonBlocking()
        let key = ObjectIdentifier(dataStore)
        if let existing = SystemProxyWebKitRegistry.trackedDataStores[key], existing.store != nil {
            apply(descriptor: current, to: dataStore, tracked: existing)
            return
        }
        let tracked = SystemProxyWebKitRegistry.TrackedDataStore(store: dataStore, applied: nil)
        SystemProxyWebKitRegistry.trackedDataStores[key] = tracked
        apply(descriptor: current, to: dataStore, tracked: tracked)
    }
}
