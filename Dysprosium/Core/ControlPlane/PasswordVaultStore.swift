import CryptoKit
import Darwin
import Foundation
import LocalAuthentication
import Observation
import Security
import SQLite3
import UIKit

/// Decrypted or metadata-only representation of a saved login credential in `PasswordVaultStore`.
public struct SavedPasswordEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let profileID: String
    public let siteHost: String
    public let siteDomain: String
    public let originURL: String
    public let title: String
    public let username: String
    public let notes: String
    public let createdAt: Date
    public let updatedAt: Date
    public let lastUsedAt: Date?

    public init(
        id: String = UUID().uuidString,
        profileID: String,
        siteHost: String,
        siteDomain: String,
        originURL: String,
        title: String,
        username: String,
        notes: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastUsedAt: Date? = nil
    ) {
        self.id = id
        self.profileID = profileID
        self.siteHost = siteHost
        self.siteDomain = siteDomain
        self.originURL = originURL
        self.title = title
        self.username = username
        self.notes = notes
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastUsedAt = lastUsedAt
    }
}

/// Pending save/update prompt surfaced when a user submits a login form on a secure page.
public struct PendingPasswordSaveOffer: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let profileID: String
    public let siteHost: String
    public let siteDomain: String
    public let originURL: String
    public let pageTitle: String
    public let username: String
    public let password: String
    public let existingEntryID: String?

    public var isUpdate: Bool { existingEntryID != nil }

    public init(
        id: UUID = UUID(),
        profileID: String,
        siteHost: String,
        siteDomain: String,
        originURL: String,
        pageTitle: String,
        username: String,
        password: String,
        existingEntryID: String?
    ) {
        self.id = id
        self.profileID = profileID
        self.siteHost = siteHost
        self.siteDomain = siteDomain
        self.originURL = originURL
        self.pageTitle = pageTitle
        self.username = username
        self.password = password
        self.existingEntryID = existingEntryID
    }
}

/// Result summary for Chrome / Safari / Bitwarden CSV credential imports.
public struct PasswordCSVImportResult: Equatable, Sendable {
    public let importedCount: Int
    public let updatedCount: Int
    public let skippedCount: Int
}

// MARK: - Domain Normalization, Strong Password Generation & Biometric Gate

public enum PasswordVaultUtilities {
    /// True only when a page URL is safe for password capture or autofill (`https://`, or loopback
    /// `http://localhost` / `http://127.0.0.1` / `http://[::1]` for local developer dashboards).
    public static func isSecureCredentialOrigin(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "https" {
            return !(url.host()?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        if scheme == "http", let rawHost = url.host()?.lowercased() {
            let clean = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            return clean == "localhost" || clean == "127.0.0.1" || clean == "::1"
        }
        return false
    }

    private static func hasExplicitScheme(_ value: String) -> Bool {
        if value.contains("://") { return true }
        guard let colonIdx = value.firstIndex(of: ":") else { return false }
        let prefix = value[..<colonIdx]
        guard let first = prefix.first, first.isASCII, first.isLetter else { return false }
        let isRFC3986Scheme = prefix.allSatisfy { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "+" || ch == "-" || ch == ".")
        }
        guard isRFC3986Scheme else { return false }
        // Distinguish `host:port` (e.g. `example.com:8443/login`) from non-hierarchical schemes
        // (`javascript:alert(1)`, `data:...`, `about:...`).
        let afterColon = value[value.index(after: colonIdx)...]
        let portEnd = afterColon.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterColon.endIndex
        let portCandidate = afterColon[..<portEnd]
        if !portCandidate.isEmpty && portCandidate.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return false
        }
        return true
    }

    /// Returns the canonical origin (`scheme://host[:non-default-port]`) for a secure URL,
    /// stripping path, query, fragment, and userinfo so OAuth tokens are never persisted.
    public static func canonicalOrigin(from url: URL) -> String? {
        guard isSecureCredentialOrigin(url),
              let scheme = url.scheme?.lowercased(),
              let rawHost = url.host()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHost.isEmpty else {
            return nil
        }
        let bareHost = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        guard !bareHost.isEmpty else { return nil }
        let formattedHost = bareHost.contains(":") ? "[\(bareHost)]" : bareHost
        let defaultPort = (scheme == "https") ? 443 : 80
        if let port = url.port, port != defaultPort {
            return "\(scheme)://\(formattedHost):\(port)"
        }
        return "\(scheme)://\(formattedHost)"
    }

    /// Parses a raw URL or bare hostname (defaulting bare hostnames to `https://`) into a canonical
    /// secure origin, rejecting non-HTTPS non-loopback schemes such as `http://example.com`,
    /// `javascript:...`, `data:...`, and `file:...`.
    public static func canonicalOrigin(fromRawString raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = hasExplicitScheme(trimmed) ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: candidate) else { return nil }
        return canonicalOrigin(from: url)
    }

    /// Extracts `(scheme, effectivePort)` for secure origins so `http://localhost:3000`,
    /// `http://localhost:8080`, and `https://localhost:443` never match or overwrite one another.
    public static func originSchemeAndPort(from url: URL) -> (scheme: String, port: Int)? {
        guard isSecureCredentialOrigin(url),
              let scheme = url.scheme?.lowercased() else {
            return nil
        }
        let defaultPort = (scheme == "https") ? 443 : 80
        return (scheme, url.port ?? defaultPort)
    }

    public static func originSchemeAndPort(fromOriginString originString: String) -> (scheme: String, port: Int)? {
        guard let url = URL(string: originString) else { return nil }
        return originSchemeAndPort(from: url)
    }

    public static func normalizedHost(from urlString: String) -> String? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = hasExplicitScheme(trimmed) ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let rawHost = url.host()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHost.isEmpty else {
            return nil
        }
        let cleaned = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        return LiveContainerEnvironment.HostNormalizer.normalize(cleaned)
    }

    /// Computes registrable eTLD+1 domain so `accounts.example.com` and `www.example.com` share
    /// credentials cleanly while `evil-example.com` never matches `example.com`.
    public static func registrableDomain(for host: String) -> String {
        DomainNormalizer.registrableDomain(for: host)
    }

    /// Generates a cryptographically strong password using `SecRandomCopyBytes` with guaranteed
    /// uppercase, lowercase, numeric, and symbol coverage (default 20 characters).
    public static func generateStrongPassword(length: Int = 20, includeSymbols: Bool = true) -> String {
        let clampedLength = max(12, min(64, length))
        let upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        let lower = Array("abcdefghijkmnopqrstuvwxyz")
        let digits = Array("23456789")
        let symbols = Array("!@#$%^&*-_=+?")

        var requiredPools: [[Character]] = [upper, lower, digits]
        if includeSymbols {
            requiredPools.append(symbols)
        }
        let allChars = requiredPools.flatMap { $0 }

        func randomIndex(upperBound: Int) -> Int {
            var value: UInt32 = 0
            let limit = UInt32.max - (UInt32.max % UInt32(upperBound))
            repeat {
                _ = SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, &value)
            } while value >= limit
            return Int(value % UInt32(upperBound))
        }

        var chars: [Character] = requiredPools.map { pool in
            pool[randomIndex(upperBound: pool.count)]
        }
        while chars.count < clampedLength {
            chars.append(allChars[randomIndex(upperBound: allChars.count)])
        }
        // Fisher-Yates shuffle with CSPRNG
        for i in stride(from: chars.count - 1, through: 1, by: -1) {
            let j = randomIndex(upperBound: i + 1)
            if i != j {
                chars.swapAt(i, j)
            }
        }
        return String(chars)
    }

    /// Gates sensitive actions (revealing plaintext passwords or exporting CSV) via Touch ID / Face ID
    /// with automatic system passcode/password fallback.
    @MainActor
    public static func authenticateOwner(reason: String) async -> Bool {
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            // Only bypass if the host device itself has no passcode configured.
            if (authError as? LAError)?.code == .passcodeNotSet {
                return true
            }
            return false
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            return false
        }
    }
}

// MARK: - AES-256-GCM Key Manager (Keychain Primary + 0600 Local Fallback for LiveContainer / Ad-Hoc Catalyst)

final class PasswordVaultKeyRing: @unchecked Sendable {
    enum KeyRingError: Error, Sendable {
        case keychainUnavailable(OSStatus)
        case canaryMismatch
        case keyPersistenceFailed
    }

    private enum KeychainReadResult {
        case found(Data)
        case notFound
        case transientError(OSStatus)
    }

    private enum KeySource: Equatable {
        case appGroupKeychain(group: String)
        case ungroupedKeychain
        case legacyKeychain
        case fallbackFile
    }

    private struct FallbackKeyCandidate {
        let data: Data
        let urls: [URL]
    }

    static let productionServiceName = "com.appautomaton.dysprosium.password-vault.v1"
    static let canaryMetaKey = "key_canary_v1"
    private static let canaryPlaintext = Data("dysprosium-vault-canary-v1".utf8)
    private static let canaryAAD = Data("vault-canary-v1".utf8)

    private let keyDirectory: URL
    private let serviceName: String
    private let legacyServiceName: String?
    private let preferredAccessGroup: String?
    private let accountName: String
    private let lock = NSLock()
    private var cachedMasterKey: SymmetricKey?

    init(
        stateDirectory: URL,
        useFixedServiceName: Bool = true,
        keychainServiceSuffix: String? = nil
    ) {
        self.keyDirectory = stateDirectory
        let pathHashedService = "com.appautomaton.dysprosium.password-vault.\(Self.stableDirectoryHash(stateDirectory.standardizedFileURL.path))"
        if let suffix = keychainServiceSuffix {
            self.serviceName = "com.appautomaton.dysprosium.password-vault.\(suffix)"
            self.legacyServiceName = nil
            self.preferredAccessGroup = nil
        } else if useFixedServiceName {
            self.serviceName = Self.productionServiceName
            self.legacyServiceName = pathHashedService
            if LiveContainerEnvironment.isRunningInLiveContainer,
               let groupID = LiveContainerEnvironment.hostSharedAppGroupID,
               LiveContainerEnvironment.hostSharedAppGroupURL != nil {
                self.preferredAccessGroup = groupID
            } else {
                self.preferredAccessGroup = nil
            }
        } else {
            self.serviceName = pathHashedService
            self.legacyServiceName = nil
            self.preferredAccessGroup = nil
        }
        self.accountName = "vault-master-key-v1"
    }

    private static func stableDirectoryHash(_ path: String) -> String {
        let digest = SHA256.hash(data: Data(path.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func isFallbackEligibleKeychainStatus(_ status: OSStatus) -> Bool {
        if status == errSecMissingEntitlement {
            return true
        }
        #if targetEnvironment(macCatalyst)
        // Unsigned/ad-hoc Catalyst builds use the legacy macOS file Keychain and may return
        // these errors when Keychain entitlements are absent.
        return status == errSecParam
            || status == errSecAuthFailed
            || status == errSecInteractionNotAllowed
            || status == errSecNotAvailable
        #else
        return false
        #endif
    }

    private var fallbackKeyURL: URL {
        keyDirectory.appendingPathComponent("passwords.key", isDirectory: false)
    }

    private var legacyFallbackKeyURL: URL {
        keyDirectory.appendingPathComponent(".passwords.key", isDirectory: false)
    }

    private var primarySource: KeySource {
        if let preferredAccessGroup {
            return .appGroupKeychain(group: preferredAccessGroup)
        }
        return .ungroupedKeychain
    }

    /// Resolves the vault master key in strict priority order:
    /// (a) AppGroup-scoped `serviceName` (LiveContainer multi-host) ->
    /// (b) ungrouped `serviceName` ->
    /// (c) ungrouped `legacyServiceName` ->
    /// (d) `passwords.key` / `.passwords.key`.
    /// When `validator` is provided (existing canary or v1 rows), `allowCreate` is ignored and
    /// failure to match any existing key fails closed without generating a competing key.
    func resolveMasterKey(
        allowCreate: Bool,
        validator: ((SymmetricKey) -> Bool)?
    ) throws -> SymmetricKey {
        lock.lock()
        defer { lock.unlock() }

        if let cached = cachedMasterKey {
            if validator == nil || validator?(cached) == true {
                return cached
            }
            cachedMasterKey = nil
        }

        var lastNonFallbackError: OSStatus?
        var sawAnyCandidate = false

        func accept(_ data: Data, from source: KeySource, fallbackURLs: [URL] = []) -> SymmetricKey? {
            sawAnyCandidate = true
            let candidate = SymmetricKey(data: data)
            if let validator, !validator(candidate) {
                return nil
            }
            cachedMasterKey = candidate
            migrateIfNeededLocked(data, from: source, fallbackURLs: fallbackURLs)
            return candidate
        }

        // (a) AppGroup-scoped Keychain item (LiveContainer 1 / 2 / 3+ shared host group).
        if let preferredAccessGroup {
            switch readFromKeychain(service: serviceName, accessGroup: preferredAccessGroup) {
            case .found(let data):
                if let accepted = accept(data, from: .appGroupKeychain(group: preferredAccessGroup)) {
                    return accepted
                }
            case .notFound:
                break
            case .transientError(let status):
                if !Self.isFallbackEligibleKeychainStatus(status) {
                    lastNonFallbackError = lastNonFallbackError ?? status
                }
            }
        }

        // (b) Ungrouped primary `serviceName`.
        switch readFromKeychain(service: serviceName, accessGroup: nil) {
        case .found(let data):
            if let accepted = accept(data, from: .ungroupedKeychain) {
                return accepted
            }
        case .notFound:
            break
        case .transientError(let status):
            if !Self.isFallbackEligibleKeychainStatus(status) {
                lastNonFallbackError = lastNonFallbackError ?? status
            }
        }

        // (c) Ungrouped legacy path-hashed `serviceName`.
        if let legacyServiceName {
            switch readFromKeychain(service: legacyServiceName, accessGroup: nil) {
            case .found(let data):
                if let accepted = accept(data, from: .legacyKeychain) {
                    return accepted
                }
            case .notFound:
                break
            case .transientError(let status):
                if !Self.isFallbackEligibleKeychainStatus(status) {
                    lastNonFallbackError = lastNonFallbackError ?? status
                }
            }
        }

        // (d) Local 0600 fallback file(s): `passwords.key`, then legacy `.passwords.key`.
        for candidate in readFallbackCandidates() {
            if let accepted = accept(candidate.data, from: .fallbackFile, fallbackURLs: candidate.urls) {
                return accepted
            }
        }

        if validator != nil || sawAnyCandidate {
            if let status = lastNonFallbackError {
                throw KeyRingError.keychainUnavailable(status)
            }
            throw KeyRingError.canaryMismatch
        }

        if let status = lastNonFallbackError {
            // Fail closed on transient non-fallback Keychain errors (e.g. locked iOS device)
            // so we never generate a competing master key.
            throw KeyRingError.keychainUnavailable(status)
        }

        guard allowCreate else {
            throw KeyRingError.keychainUnavailable(errSecItemNotFound)
        }

        let created = try createAndPersistKeyLocked()
        cachedMasterKey = created
        return created
    }

    private func migrateIfNeededLocked(_ keyData: Data, from source: KeySource, fallbackURLs: [URL]) {
        guard source != primarySource else { return }

        let targetGroups: [String?] = {
            if let preferredAccessGroup {
                return [preferredAccessGroup, nil]
            }
            return [nil]
        }()

        var verifiedInKeychain = false
        for targetGroup in targetGroups {
            if let preferredAccessGroup, targetGroup == preferredAccessGroup,
               source == .appGroupKeychain(group: preferredAccessGroup) {
                continue
            }
            if targetGroup == nil && source == .ungroupedKeychain {
                continue
            }
            let addStatus = addToKeychain(keyData, service: serviceName, accessGroup: targetGroup)
            if addStatus == errSecSuccess || addStatus == errSecDuplicateItem {
                if case .found(let readBack) = readFromKeychain(service: serviceName, accessGroup: targetGroup),
                   readBack == keyData {
                    verifiedInKeychain = true
                    break
                }
            } else if !Self.isFallbackEligibleKeychainStatus(addStatus) {
                break
            }
        }

        guard source == .fallbackFile else { return }
        if verifiedInKeychain {
            // Only remove fallback key file(s) after Keychain write AND read-back match identically.
            for url in fallbackURLs {
                try? FileManager.default.removeItem(at: url)
            }
        } else if !fallbackURLs.contains(fallbackKeyURL) && !FileManager.default.fileExists(atPath: fallbackKeyURL.path) {
            // Keychain cannot persist here; promote hidden `.passwords.key` to `passwords.key`
            // so `LiveContainerEnvironment.migrateLegacySubdirectoryIfNeeded` copies it cleanly.
            try? writeFallbackKey(keyData)
        }
    }

    private func readFromKeychain(service: String, accessGroup: String?) -> KeychainReadResult {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountName,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            if let data = result as? Data, data.count == 32 {
                return .found(data)
            }
            return .transientError(errSecDecode)
        case errSecItemNotFound:
            return .notFound
        default:
            return .transientError(status)
        }
    }

    private func addToKeychain(_ keyData: Data, service: String, accessGroup: String?) -> OSStatus {
        var addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountName,
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        if let accessGroup {
            addQuery[kSecAttrAccessGroup as String] = accessGroup
        }
        return SecItemAdd(addQuery as CFDictionary, nil)
    }

    private func readFallbackCandidates() -> [FallbackKeyCandidate] {
        var candidates: [FallbackKeyCandidate] = []
        for url in [fallbackKeyURL, legacyFallbackKeyURL] {
            guard let data = try? Data(contentsOf: url), data.count == 32 else { continue }
            if let idx = candidates.firstIndex(where: { $0.data == data }) {
                var urls = candidates[idx].urls
                urls.append(url)
                candidates[idx] = FallbackKeyCandidate(data: data, urls: urls)
            } else {
                candidates.append(FallbackKeyCandidate(data: data, urls: [url]))
            }
        }
        return candidates
    }

    private func writeFallbackKey(_ keyData: Data) throws {
        try FileManager.default.createDirectory(at: keyDirectory, withIntermediateDirectories: true)
        try keyData.write(to: fallbackKeyURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        _ = chmod(fallbackKeyURL.path, S_IRUSR | S_IWUSR)
        var mutableURL = fallbackKeyURL
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(rv)
    }

    private func createAndPersistKeyLocked() throws -> SymmetricKey {
        let key = SymmetricKey(size: .bits256)
        let keyData = key.withUnsafeBytes { Data($0) }

        let targetGroups: [String?] = {
            if let preferredAccessGroup {
                return [preferredAccessGroup, nil]
            }
            return [nil]
        }()

        for targetGroup in targetGroups {
            let addStatus = addToKeychain(keyData, service: serviceName, accessGroup: targetGroup)
            switch addStatus {
            case errSecSuccess:
                return key
            case errSecDuplicateItem:
                switch readFromKeychain(service: serviceName, accessGroup: targetGroup) {
                case .found(let existingData):
                    return SymmetricKey(data: existingData)
                case .notFound:
                    throw KeyRingError.keychainUnavailable(errSecItemNotFound)
                case .transientError(let status):
                    throw KeyRingError.keychainUnavailable(status)
                }
            default:
                if Self.isFallbackEligibleKeychainStatus(addStatus) {
                    continue
                }
                throw KeyRingError.keychainUnavailable(addStatus)
            }
        }

        do {
            try writeFallbackKey(keyData)
        } catch {
            throw KeyRingError.keyPersistenceFailed
        }
        return key
    }

    func sealCanary(using key: SymmetricKey) throws -> Data {
        let sealed = try AES.GCM.seal(Self.canaryPlaintext, using: key, authenticating: Self.canaryAAD)
        guard let combined = sealed.combined else {
            throw CocoaError(.coderInvalidValue)
        }
        return combined
    }

    func openCanary(_ combinedCiphertext: Data, using key: SymmetricKey) -> Bool {
        guard let box = try? AES.GCM.SealedBox(combined: combinedCiphertext),
              let plain = try? AES.GCM.open(box, using: key, authenticating: Self.canaryAAD) else {
            return false
        }
        return plain == Self.canaryPlaintext
    }

    func sealPassword(
        _ plaintext: String,
        profileID: String,
        siteHost: String,
        username: String,
        using key: SymmetricKey
    ) throws -> Data {
        let aad = Data("\(profileID)|\(siteHost)|\(username)".utf8)
        let sealed = try AES.GCM.seal(Data(plaintext.utf8), using: key, authenticating: aad)
        guard let combined = sealed.combined else {
            throw CocoaError(.coderInvalidValue)
        }
        return combined
    }

    func openPassword(
        _ combinedCiphertext: Data,
        profileID: String,
        siteHost: String,
        username: String,
        using key: SymmetricKey
    ) -> String? {
        let aad = Data("\(profileID)|\(siteHost)|\(username)".utf8)
        guard let box = try? AES.GCM.SealedBox(combined: combinedCiphertext),
              let plain = try? AES.GCM.open(box, using: key, authenticating: aad) else {
            return nil
        }
        return String(data: plain, encoding: .utf8)
    }
}

// MARK: - Thread-Safe Encrypted SQLite Vault (`passwords.sqlite3` with `0xdead10cc` Guard)

final class PasswordVaultDatabase: @unchecked Sendable {
    enum SaveFailure: Error, Sendable {
        case invalidOrigin
        case emptyPassword
        case keyMismatch
        case keyUnavailable
        case databaseError
    }

    private struct FileIdentity: Equatable {
        let dev: dev_t
        let ino: ino_t
    }

    private struct SamplePasswordRow {
        let profileID: String
        let siteHost: String
        let username: String
        let blob: Data
    }

    private let databaseURL: URL
    private let keyRing: PasswordVaultKeyRing
    private let lock = NSLock()
    private var dbHandle: OpaquePointer?
    private var stampedDBIdentity: FileIdentity?
    private var stampedWALIdentity: FileIdentity?
    private var stampedSHMIdentity: FileIdentity?
    /// True once any statement may have appended WAL frames since the last successful TRUNCATE
    /// checkpoint, so background checkpoints are skipped when nothing changed.
    private var hasUncheckpointedWrites: Bool = false
    /// Superset of `(profile, site_host)` and `(profile, site_domain)` keys present in `saved_passwords`,
    /// loaded lazily under `lock`. Lets `matchingEntries` skip SQLite (and never create
    /// `passwords.sqlite3`) on navigations to sites with no saved login. `nil` means "reload on next use".
    private var indexedCredentialKeys: Set<String>?
    /// `PRAGMA data_version` captured when `indexedCredentialKeys` was built; `nil` when it was built
    /// while `passwords.sqlite3` did not exist yet. Detects writes by the sibling LC1/LC2 process.
    private var indexedDataVersion: Int64?

    init(stateDirectory: URL, isCustomStateDirectory: Bool = false) {
        self.databaseURL = stateDirectory.appendingPathComponent("passwords.sqlite3", isDirectory: false)
        self.keyRing = PasswordVaultKeyRing(
            stateDirectory: stateDirectory,
            useFixedServiceName: !isCustomStateDirectory
        )
    }

    deinit {
        lock.lock()
        if let db = dbHandle {
            if hasUncheckpointedWrites {
                sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
                applySidecarGuardsIfNeeded()
            }
            sqlite3_close_v2(db)
            dbHandle = nil
        }
        lock.unlock()
    }

    @discardableResult
    private static func guardFileIfChanged(path: String, previous: FileIdentity?) -> FileIdentity? {
        var st = Darwin.stat()
        guard path.withCString({ Darwin.lstat($0, &st) == 0 }) else {
            return nil
        }
        let current = FileIdentity(dev: st.st_dev, ino: st.st_ino)
        if current == previous {
            return current
        }
        var one: UInt8 = 1
        let xattrOK = path.withCString { cPath in
            setxattr(cPath, "com.apple.runningboard.can-suspend-locked", &one, 1, 0, 0) == 0
        }
        _ = chmod(path, S_IRUSR | S_IWUSR)
        return xattrOK ? current : nil
    }

    private func applySidecarGuardsIfNeeded() {
        let base = databaseURL.path
        stampedDBIdentity = Self.guardFileIfChanged(path: base, previous: stampedDBIdentity)
        stampedWALIdentity = Self.guardFileIfChanged(path: base + "-wal", previous: stampedWALIdentity)
        stampedSHMIdentity = Self.guardFileIfChanged(path: base + "-shm", previous: stampedSHMIdentity)
    }

    private static func readUserVersion(_ db: OpaquePointer) -> Int64? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(stmt, 0)
    }

    private static func readJournalMode(_ db: OpaquePointer) -> String? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA journal_mode;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) else {
            return nil
        }
        return String(cString: cStr).lowercased()
    }

    private static func requiredTablesExist(_ db: OpaquePointer) -> Bool {
        var stmt: OpaquePointer?
        let sql = """
        SELECT COUNT(*) FROM sqlite_master
        WHERE type = 'table' AND name IN ('saved_passwords', 'password_never_save_hosts', 'vault_meta');
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return false }
        return sqlite3_column_int64(stmt, 0) == 3
    }

    private func openLocked(createIfMissing: Bool) -> OpaquePointer? {
        if let existing = dbHandle {
            return existing
        }
        let fileExisted = FileManager.default.fileExists(atPath: databaseURL.path)
        if !createIfMissing && !fileExisted {
            return nil
        }
        if createIfMissing {
            let dir = databaseURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        var handle: OpaquePointer?
        let flags: Int32 = (createIfMissing ? SQLITE_OPEN_CREATE : 0) | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &handle, flags, nil) == SQLITE_OK,
              let db = handle else {
            if let handle { sqlite3_close_v2(handle) }
            return nil
        }

        if !fileExisted || (try? databaseURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) != true {
            var mutableURL = databaseURL
            var rv = URLResourceValues()
            rv.isExcludedFromBackup = true
            try? mutableURL.setResourceValues(rv)
        }

        sqlite3_busy_timeout(db, 3000)

        // Query user_version and journal_mode BEFORE executing any write pragma or transaction so
        // read-only opens of an already-migrated v2 database append zero WAL frames.
        let currentVersion = Self.readUserVersion(db) ?? 0
        let journalIsWAL = Self.readJournalMode(db) == "wal"

        _ = sqlite3_exec(
            db,
            "PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON; PRAGMA journal_size_limit = 4194304;",
            nil,
            nil,
            nil
        )

        if fileExisted && currentVersion >= 2 && journalIsWAL && Self.requiredTablesExist(db) {
            hasUncheckpointedWrites = false
            applySidecarGuardsIfNeeded()
            self.dbHandle = db
            return db
        }

        if !journalIsWAL {
            _ = sqlite3_exec(db, "PRAGMA journal_mode = WAL;", nil, nil, nil)
        }

        let schemaOK: Bool
        if fileExisted && currentVersion == 1 {
            schemaOK = migrateV1ToV2Locked(db)
        } else {
            schemaOK = bootstrapSchemaV2Locked(db)
        }
        guard schemaOK else {
            sqlite3_close_v2(db)
            return nil
        }

        hasUncheckpointedWrites = true
        applySidecarGuardsIfNeeded()
        self.dbHandle = db
        return db
    }

    private func openIfNeededLocked() -> OpaquePointer? {
        openLocked(createIfMissing: true)
    }

    /// Opens `passwords.sqlite3` only if it already exists on disk; never creates a new file.
    private func openExistingIfNeededLocked() -> OpaquePointer? {
        openLocked(createIfMissing: false)
    }

    private func bootstrapSchemaV2Locked(_ db: OpaquePointer) -> Bool {
        let schemaSQL = """
        BEGIN IMMEDIATE TRANSACTION;
        CREATE TABLE IF NOT EXISTS saved_passwords (
            id TEXT PRIMARY KEY NOT NULL,
            profile_id TEXT NOT NULL,
            site_host TEXT NOT NULL,
            site_domain TEXT NOT NULL,
            origin_url TEXT NOT NULL,
            title TEXT NOT NULL,
            username TEXT NOT NULL,
            password_blob BLOB NOT NULL,
            notes TEXT NOT NULL DEFAULT '',
            created_at_ms INTEGER NOT NULL,
            updated_at_ms INTEGER NOT NULL,
            last_used_at_ms INTEGER,
            UNIQUE(profile_id, site_host, origin_url, username)
        );
        CREATE INDEX IF NOT EXISTS idx_saved_passwords_profile_domain
            ON saved_passwords(profile_id, site_domain, updated_at_ms DESC);
        CREATE TABLE IF NOT EXISTS password_never_save_hosts (
            profile_id TEXT NOT NULL,
            site_host TEXT NOT NULL,
            created_at_ms INTEGER NOT NULL,
            PRIMARY KEY (profile_id, site_host)
        );
        CREATE TABLE IF NOT EXISTS vault_meta (
            meta_key TEXT PRIMARY KEY NOT NULL,
            meta_blob BLOB NOT NULL
        );
        PRAGMA user_version = 2;
        COMMIT;
        """
        if sqlite3_exec(db, schemaSQL, nil, nil, nil) == SQLITE_OK {
            return true
        }
        _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
        return false
    }

    private func migrateV1ToV2Locked(_ db: OpaquePointer) -> Bool {
        guard sqlite3_exec(db, "BEGIN IMMEDIATE TRANSACTION;", nil, nil, nil) == SQLITE_OK else {
            return false
        }
        let ensureAuxSQL = """
        CREATE TABLE IF NOT EXISTS password_never_save_hosts (
            profile_id TEXT NOT NULL,
            site_host TEXT NOT NULL,
            created_at_ms INTEGER NOT NULL,
            PRIMARY KEY (profile_id, site_host)
        );
        CREATE TABLE IF NOT EXISTS vault_meta (
            meta_key TEXT PRIMARY KEY NOT NULL,
            meta_blob BLOB NOT NULL
        );
        """
        guard sqlite3_exec(db, ensureAuxSQL, nil, nil, nil) == SQLITE_OK else {
            _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            return false
        }

        // Inspect existing `saved_passwords` DDL so we rebuild only when upgrading the UNIQUE key.
        var tableSQL: String?
        do {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(
                db,
                "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'saved_passwords' LIMIT 1;",
                -1,
                &stmt,
                nil
            ) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                if sqlite3_step(stmt) == SQLITE_ROW {
                    tableSQL = readText(stmt, col: 0)
                }
            }
        }

        if let tableSQL {
            let normalizedSQL = tableSQL.lowercased().replacingOccurrences(of: " ", with: "")
            let needsUniqueRebuild = !normalizedSQL.contains("unique(profile_id,site_host,origin_url,username)")
            if needsUniqueRebuild {
                struct LegacyRow {
                    let id: String
                    let profileID: String
                    let siteHost: String
                    let siteDomain: String
                    let originURL: String
                    let title: String
                    let username: String
                    let blob: Data
                    let notes: String
                    let createdAtMs: Int64
                    let updatedAtMs: Int64
                    let lastUsedAtMs: Int64?
                }

                var legacyRows: [LegacyRow] = []
                do {
                    var selStmt: OpaquePointer?
                    let selectSQL = """
                    SELECT id, profile_id, site_host, site_domain, origin_url, title, username,
                           password_blob, notes, created_at_ms, updated_at_ms, last_used_at_ms
                    FROM saved_passwords;
                    """
                    guard sqlite3_prepare_v2(db, selectSQL, -1, &selStmt, nil) == SQLITE_OK, let selStmt else {
                        _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                        return false
                    }
                    defer { sqlite3_finalize(selStmt) }
                    while sqlite3_step(selStmt) == SQLITE_ROW {
                        let rawBytes = sqlite3_column_blob(selStmt, 7)
                        let byteCount = Int(sqlite3_column_bytes(selStmt, 7))
                        let blob = (rawBytes != nil && byteCount > 0) ? Data(bytes: rawBytes!, count: byteCount) : Data()
                        let lastUsed: Int64? = sqlite3_column_type(selStmt, 11) == SQLITE_NULL
                            ? nil
                            : sqlite3_column_int64(selStmt, 11)
                        let rawOrigin = readText(selStmt, col: 4)
                        let canonicalOrigin = PasswordVaultUtilities.canonicalOrigin(fromRawString: rawOrigin) ?? rawOrigin
                        legacyRows.append(LegacyRow(
                            id: readText(selStmt, col: 0),
                            profileID: readText(selStmt, col: 1),
                            siteHost: readText(selStmt, col: 2),
                            siteDomain: readText(selStmt, col: 3),
                            originURL: canonicalOrigin,
                            title: readText(selStmt, col: 5),
                            username: readText(selStmt, col: 6),
                            blob: blob,
                            notes: readText(selStmt, col: 8),
                            createdAtMs: sqlite3_column_int64(selStmt, 9),
                            updatedAtMs: sqlite3_column_int64(selStmt, 10),
                            lastUsedAtMs: lastUsed
                        ))
                    }
                }

                let createV2SQL = """
                CREATE TABLE saved_passwords_v2 (
                    id TEXT PRIMARY KEY NOT NULL,
                    profile_id TEXT NOT NULL,
                    site_host TEXT NOT NULL,
                    site_domain TEXT NOT NULL,
                    origin_url TEXT NOT NULL,
                    title TEXT NOT NULL,
                    username TEXT NOT NULL,
                    password_blob BLOB NOT NULL,
                    notes TEXT NOT NULL DEFAULT '',
                    created_at_ms INTEGER NOT NULL,
                    updated_at_ms INTEGER NOT NULL,
                    last_used_at_ms INTEGER,
                    UNIQUE(profile_id, site_host, origin_url, username)
                );
                """
                guard sqlite3_exec(db, createV2SQL, nil, nil, nil) == SQLITE_OK else {
                    _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                    return false
                }

                do {
                    var insStmt: OpaquePointer?
                    let insertSQL = """
                    INSERT OR REPLACE INTO saved_passwords_v2 (
                        id, profile_id, site_host, site_domain, origin_url, title, username,
                        password_blob, notes, created_at_ms, updated_at_ms, last_used_at_ms
                    ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12);
                    """
                    guard sqlite3_prepare_v2(db, insertSQL, -1, &insStmt, nil) == SQLITE_OK, let insStmt else {
                        _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                        return false
                    }
                    defer { sqlite3_finalize(insStmt) }
                    for row in legacyRows {
                        sqlite3_reset(insStmt)
                        sqlite3_clear_bindings(insStmt)
                        bindText(insStmt, index: 1, value: row.id)
                        bindText(insStmt, index: 2, value: row.profileID)
                        bindText(insStmt, index: 3, value: row.siteHost)
                        bindText(insStmt, index: 4, value: row.siteDomain)
                        bindText(insStmt, index: 5, value: row.originURL)
                        bindText(insStmt, index: 6, value: row.title)
                        bindText(insStmt, index: 7, value: row.username)
                        bindBlob(insStmt, index: 8, data: row.blob)
                        bindText(insStmt, index: 9, value: row.notes)
                        sqlite3_bind_int64(insStmt, 10, row.createdAtMs)
                        sqlite3_bind_int64(insStmt, 11, row.updatedAtMs)
                        if let lastUsed = row.lastUsedAtMs {
                            sqlite3_bind_int64(insStmt, 12, lastUsed)
                        } else {
                            sqlite3_bind_null(insStmt, 12)
                        }
                        guard sqlite3_step(insStmt) == SQLITE_DONE else {
                            _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                            return false
                        }
                    }
                }

                let swapSQL = """
                DROP TABLE saved_passwords;
                ALTER TABLE saved_passwords_v2 RENAME TO saved_passwords;
                CREATE INDEX IF NOT EXISTS idx_saved_passwords_profile_domain
                    ON saved_passwords(profile_id, site_domain, updated_at_ms DESC);
                """
                guard sqlite3_exec(db, swapSQL, nil, nil, nil) == SQLITE_OK else {
                    _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                    return false
                }
            }
        } else {
            let createSQL = """
            CREATE TABLE saved_passwords (
                id TEXT PRIMARY KEY NOT NULL,
                profile_id TEXT NOT NULL,
                site_host TEXT NOT NULL,
                site_domain TEXT NOT NULL,
                origin_url TEXT NOT NULL,
                title TEXT NOT NULL,
                username TEXT NOT NULL,
                password_blob BLOB NOT NULL,
                notes TEXT NOT NULL DEFAULT '',
                created_at_ms INTEGER NOT NULL,
                updated_at_ms INTEGER NOT NULL,
                last_used_at_ms INTEGER,
                UNIQUE(profile_id, site_host, origin_url, username)
            );
            CREATE INDEX IF NOT EXISTS idx_saved_passwords_profile_domain
                ON saved_passwords(profile_id, site_domain, updated_at_ms DESC);
            """
            guard sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK else {
                _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                return false
            }
        }

        guard sqlite3_exec(db, "PRAGMA user_version = 2; COMMIT;", nil, nil, nil) == SQLITE_OK else {
            _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            return false
        }
        return true
    }

    private func readCanaryBlobLocked(_ db: OpaquePointer) -> Data? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT meta_blob FROM vault_meta WHERE meta_key = ?1 LIMIT 1;",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: PasswordVaultKeyRing.canaryMetaKey)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let rawBytes = sqlite3_column_blob(stmt, 0) else {
            return nil
        }
        let count = Int(sqlite3_column_bytes(stmt, 0))
        guard count > 0 else { return nil }
        return Data(bytes: rawBytes, count: count)
    }

    private func readSamplePasswordRowsLocked(_ db: OpaquePointer) -> [SamplePasswordRow] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT profile_id, site_host, username, password_blob FROM saved_passwords LIMIT 3;",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }
        var samples: [SamplePasswordRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let rawBytes = sqlite3_column_blob(stmt, 3) else { continue }
            let count = Int(sqlite3_column_bytes(stmt, 3))
            guard count > 0 else { continue }
            samples.append(SamplePasswordRow(
                profileID: readText(stmt, col: 0),
                siteHost: readText(stmt, col: 1),
                username: readText(stmt, col: 2),
                blob: Data(bytes: rawBytes, count: count)
            ))
        }
        return samples
    }

    private func ensureCanaryLocked(_ db: OpaquePointer, using key: SymmetricKey) -> Result<Void, SaveFailure> {
        if let existingBlob = readCanaryBlobLocked(db) {
            return keyRing.openCanary(existingBlob, using: key) ? .success(()) : .failure(.keyMismatch)
        }
        guard let canaryBlob = try? keyRing.sealCanary(using: key) else {
            return .failure(.keyUnavailable)
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "INSERT OR IGNORE INTO vault_meta (meta_key, meta_blob) VALUES (?1, ?2);",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK, let stmt else {
            return .failure(.databaseError)
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: PasswordVaultKeyRing.canaryMetaKey)
        bindBlob(stmt, index: 2, data: canaryBlob)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            return .failure(.databaseError)
        }
        if sqlite3_changes(db) > 0 {
            hasUncheckpointedWrites = true
            return .success(())
        }
        // Another process won the INSERT OR IGNORE race; verify our key opens the winning canary.
        guard let winningBlob = readCanaryBlobLocked(db),
              keyRing.openCanary(winningBlob, using: key) else {
            return .failure(.keyMismatch)
        }
        return .success(())
    }

    /// Resolves and verifies the vault master key against `vault_meta` `'key_canary_v1'` or
    /// existing `saved_passwords` rows. Never generates a competing key when vault data exists.
    private func resolveVerifiedKeyLocked(
        _ db: OpaquePointer,
        allowCreate: Bool
    ) -> Result<SymmetricKey, SaveFailure> {
        let canaryBlob = readCanaryBlobLocked(db)
        let samples: [SamplePasswordRow] = (canaryBlob == nil) ? readSamplePasswordRowsLocked(db) : []
        let ring = keyRing

        let validator: ((SymmetricKey) -> Bool)?
        if let canaryBlob {
            validator = { candidate in
                ring.openCanary(canaryBlob, using: candidate)
            }
        } else if !samples.isEmpty {
            validator = { candidate in
                samples.contains { sample in
                    ring.openPassword(
                        sample.blob,
                        profileID: sample.profileID,
                        siteHost: sample.siteHost,
                        username: sample.username,
                        using: candidate
                    ) != nil
                }
            }
        } else {
            validator = nil
        }

        do {
            let key = try keyRing.resolveMasterKey(
                allowCreate: allowCreate && validator == nil,
                validator: validator
            )
            if canaryBlob == nil && (allowCreate || !samples.isEmpty) {
                switch ensureCanaryLocked(db, using: key) {
                case .success:
                    break
                case .failure(let failure):
                    return .failure(failure)
                }
            }
            return .success(key)
        } catch PasswordVaultKeyRing.KeyRingError.canaryMismatch {
            return .failure(.keyMismatch)
        } catch {
            return .failure(.keyUnavailable)
        }
    }

    private func checkpointLocked(_ db: OpaquePointer) {
        if sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil) == SQLITE_OK {
            hasUncheckpointedWrites = false
        }
        applySidecarGuardsIfNeeded()
    }

    func checkpointForBackground() {
        lock.lock()
        defer { lock.unlock() }
        guard let db = dbHandle else { return }
        guard hasUncheckpointedWrites else {
            applySidecarGuardsIfNeeded()
            return
        }
        if sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil) == SQLITE_OK {
            hasUncheckpointedWrites = false
        }
        applySidecarGuardsIfNeeded()
    }

    // MARK: Credential Key Index

    private static func hostIndexKey(profileID: String, host: String) -> String {
        "\(profileID)\u{0}h\u{0}\(host)"
    }

    private static func domainIndexKey(profileID: String, domain: String) -> String {
        "\(profileID)\u{0}d\u{0}\(domain)"
    }

    /// `PRAGMA data_version` for this connection: a shared-memory read that changes only when
    /// another connection (e.g. the sibling LiveContainer process) commits, never for our own writes.
    private static func dataVersion(_ db: OpaquePointer) -> Int64? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA data_version;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(stmt, 0)
    }

    /// The index is trusted only while nothing outside this connection can have changed the vault:
    /// a no-file index stays valid while `passwords.sqlite3` is still absent and unopened (any file,
    /// ours or the sibling process's, forces a rebuild); a built index stays valid while
    /// `data_version` matches the value captured just before its `SELECT`.
    private func isCredentialIndexCurrentLocked() -> Bool {
        guard indexedCredentialKeys != nil else { return false }
        guard let builtVersion = indexedDataVersion else {
            return dbHandle == nil && !FileManager.default.fileExists(atPath: databaseURL.path)
        }
        guard let db = dbHandle, let current = Self.dataVersion(db) else { return false }
        return current == builtVersion
    }

    /// Builds the key index from disk and records the `data_version` it reflects. Returns `[]` for a
    /// vault file that does not exist yet, and `nil` when SQLite is unavailable so callers fall back
    /// to querying directly.
    private func loadCredentialIndexLocked() -> Set<String>? {
        indexedDataVersion = nil
        guard dbHandle != nil || FileManager.default.fileExists(atPath: databaseURL.path) else {
            return []
        }
        guard let db = openIfNeededLocked() else { return nil }
        // Captured before the scan: a commit landing in between only causes one extra rebuild.
        guard let version = Self.dataVersion(db) else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT DISTINCT profile_id, site_host, site_domain FROM saved_passwords;",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        var keys = Set<String>()
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            let profile = readText(stmt, col: 0)
            keys.insert(Self.hostIndexKey(profileID: profile, host: readText(stmt, col: 1)))
            keys.insert(Self.domainIndexKey(profileID: profile, domain: readText(stmt, col: 2)))
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else { return nil }
        indexedDataVersion = version
        return keys
    }

    /// `false` only when the index proves no row can match; any uncertainty answers `true`.
    private func mayContainCredentialLocked(profileID: String, host: String, domain: String) -> Bool {
        if !isCredentialIndexCurrentLocked() {
            indexedCredentialKeys = loadCredentialIndexLocked()
        }
        guard let keys = indexedCredentialKeys else { return true }
        return keys.contains(Self.hostIndexKey(profileID: profileID, host: host))
            || keys.contains(Self.domainIndexKey(profileID: profileID, domain: domain))
    }

    /// Adds keys for a row just written; a no-op while the index is unloaded (next load reads them).
    private func noteCredentialKeysLocked(profileID: String, host: String, domain: String) {
        guard indexedCredentialKeys != nil else { return }
        indexedCredentialKeys?.insert(Self.hostIndexKey(profileID: profileID, host: host))
        indexedCredentialKeys?.insert(Self.domainIndexKey(profileID: profileID, domain: domain))
    }

    func listEntries(forProfileID profileID: String, query: String = "") -> [SavedPasswordEntry] {
        lock.lock()
        defer { lock.unlock() }
        guard let db = openExistingIfNeededLocked() else { return [] }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sql: String
        if trimmed.isEmpty {
            sql = """
            SELECT id, profile_id, site_host, site_domain, origin_url, title, username, notes,
                   created_at_ms, updated_at_ms, last_used_at_ms
            FROM saved_passwords
            WHERE profile_id = ?1
            ORDER BY COALESCE(last_used_at_ms, updated_at_ms) DESC, site_host ASC, username ASC;
            """
        } else {
            sql = """
            SELECT id, profile_id, site_host, site_domain, origin_url, title, username, notes,
                   created_at_ms, updated_at_ms, last_used_at_ms
            FROM saved_passwords
            WHERE profile_id = ?1
              AND (LOWER(site_host) LIKE ?2 OR LOWER(site_domain) LIKE ?2 OR LOWER(title) LIKE ?2 OR LOWER(username) LIKE ?2)
            ORDER BY COALESCE(last_used_at_ms, updated_at_ms) DESC, site_host ASC;
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: profileID)
        if !trimmed.isEmpty {
            bindText(stmt, index: 2, value: "%\(trimmed)%")
        }

        var rows: [SavedPasswordEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(readMetadataRow(stmt))
        }
        return rows
    }

    func matchingEntries(forURL url: URL, profileID: String) -> [SavedPasswordEntry] {
        guard let targetSchemePort = PasswordVaultUtilities.originSchemeAndPort(from: url),
              let host = PasswordVaultUtilities.normalizedHost(from: url.absoluteString) else {
            return []
        }
        let domain = PasswordVaultUtilities.registrableDomain(for: host)
        lock.lock()
        defer { lock.unlock() }
        guard mayContainCredentialLocked(profileID: profileID, host: host, domain: domain),
              let db = openExistingIfNeededLocked() else { return [] }

        let sql = """
        SELECT id, profile_id, site_host, site_domain, origin_url, title, username, notes,
               created_at_ms, updated_at_ms, last_used_at_ms
        FROM saved_passwords
        WHERE profile_id = ?1 AND (site_host = ?2 OR site_domain = ?3)
        ORDER BY CASE WHEN site_host = ?2 THEN 0 ELSE 1 END,
                 COALESCE(last_used_at_ms, updated_at_ms) DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: profileID)
        bindText(stmt, index: 2, value: host)
        bindText(stmt, index: 3, value: domain)

        var rows: [SavedPasswordEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let entry = readMetadataRow(stmt)
            if let entrySchemePort = PasswordVaultUtilities.originSchemeAndPort(fromOriginString: entry.originURL),
               entrySchemePort.scheme == targetSchemePort.scheme,
               entrySchemePort.port == targetSchemePort.port {
                rows.append(entry)
            }
        }
        return rows
    }

    func decryptPassword(entryID: String, profileID: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let db = openExistingIfNeededLocked() else { return nil }

        let sql = """
        SELECT site_host, username, password_blob
        FROM saved_passwords
        WHERE id = ?1 AND profile_id = ?2
        LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: entryID)
        bindText(stmt, index: 2, value: profileID)

        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let siteHost = readText(stmt, col: 0)
        let username = readText(stmt, col: 1)
        guard let rawBytes = sqlite3_column_blob(stmt, 2) else { return nil }
        let byteCount = Int(sqlite3_column_bytes(stmt, 2))
        guard byteCount > 0 else { return nil }
        let blob = Data(bytes: rawBytes, count: byteCount)

        guard case .success(let key) = resolveVerifiedKeyLocked(db, allowCreate: false) else {
            return nil
        }
        return keyRing.openPassword(blob, profileID: profileID, siteHost: siteHost, username: username, using: key)
    }

    func upsertCredential(
        id: String? = nil,
        profileID: String,
        siteHost rawHost: String,
        originURL: String,
        title: String,
        username rawUsername: String,
        password: String,
        notes: String = ""
    ) -> Result<SavedPasswordEntry, SaveFailure> {
        let trimmedOrigin = originURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let originCandidate = trimmedOrigin.isEmpty ? rawHost : trimmedOrigin
        guard let canonicalOrigin = PasswordVaultUtilities.canonicalOrigin(fromRawString: originCandidate),
              let host = PasswordVaultUtilities.normalizedHost(from: canonicalOrigin) else {
            return .failure(.invalidOrigin)
        }
        let username = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !password.isEmpty else { return .failure(.emptyPassword) }
        let domain = PasswordVaultUtilities.registrableDomain(for: host)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? host : title.trimmingCharacters(in: .whitespacesAndNewlines)

        lock.lock()
        defer { lock.unlock() }
        guard let db = openIfNeededLocked() else { return .failure(.databaseError) }

        let key: SymmetricKey
        switch resolveVerifiedKeyLocked(db, allowCreate: true) {
        case .success(let verified):
            key = verified
        case .failure(let failure):
            return .failure(failure)
        }

        guard let encryptedBlob = try? keyRing.sealPassword(
            password,
            profileID: profileID,
            siteHost: host,
            username: username,
            using: key
        ) else {
            return .failure(.keyUnavailable)
        }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        // If updating an explicit ID whose host, origin, or username changed, update in place
        // (replacing any conflicting unique row).
        if let explicitID = id {
            let deleteConflictSQL = """
            DELETE FROM saved_passwords
            WHERE profile_id = ?1 AND site_host = ?2 AND origin_url = ?3 AND username = ?4 AND id != ?5;
            """
            var delStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, deleteConflictSQL, -1, &delStmt, nil) == SQLITE_OK, let delStmt {
                bindText(delStmt, index: 1, value: profileID)
                bindText(delStmt, index: 2, value: host)
                bindText(delStmt, index: 3, value: canonicalOrigin)
                bindText(delStmt, index: 4, value: username)
                bindText(delStmt, index: 5, value: explicitID)
                _ = sqlite3_step(delStmt)
                sqlite3_finalize(delStmt)
            }

            let updateSQL = """
            UPDATE saved_passwords
            SET site_host = ?1, site_domain = ?2, origin_url = ?3, title = ?4,
                username = ?5, password_blob = ?6, notes = ?7, updated_at_ms = ?8
            WHERE id = ?9 AND profile_id = ?10;
            """
            var updStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, updateSQL, -1, &updStmt, nil) == SQLITE_OK, let updStmt {
                bindText(updStmt, index: 1, value: host)
                bindText(updStmt, index: 2, value: domain)
                bindText(updStmt, index: 3, value: canonicalOrigin)
                bindText(updStmt, index: 4, value: cleanTitle)
                bindText(updStmt, index: 5, value: username)
                bindBlob(updStmt, index: 6, data: encryptedBlob)
                bindText(updStmt, index: 7, value: notes)
                sqlite3_bind_int64(updStmt, 8, nowMs)
                bindText(updStmt, index: 9, value: explicitID)
                bindText(updStmt, index: 10, value: profileID)
                let stepRC = sqlite3_step(updStmt)
                let changed = sqlite3_changes(db)
                sqlite3_finalize(updStmt)
                if stepRC == SQLITE_DONE && changed > 0 {
                    hasUncheckpointedWrites = true
                    noteCredentialKeysLocked(profileID: profileID, host: host, domain: domain)
                    clearNeverSaveHostLocked(db, profileID: profileID, host: host)
                    checkpointLocked(db)
                    if let updated = fetchEntryLocked(db, id: explicitID, profileID: profileID) {
                        return .success(updated)
                    }
                    return .failure(.databaseError)
                }
            }
        }

        let targetID = id ?? UUID().uuidString
        let upsertSQL = """
        INSERT INTO saved_passwords (
            id, profile_id, site_host, site_domain, origin_url, title, username,
            password_blob, notes, created_at_ms, updated_at_ms, last_used_at_ms
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?10, NULL)
        ON CONFLICT(profile_id, site_host, origin_url, username) DO UPDATE SET
            site_domain = excluded.site_domain,
            origin_url = excluded.origin_url,
            title = CASE WHEN excluded.title != '' THEN excluded.title ELSE saved_passwords.title END,
            password_blob = excluded.password_blob,
            notes = CASE WHEN excluded.notes != '' THEN excluded.notes ELSE saved_passwords.notes END,
            updated_at_ms = excluded.updated_at_ms;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, upsertSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return .failure(.databaseError)
        }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, index: 1, value: targetID)
        bindText(stmt, index: 2, value: profileID)
        bindText(stmt, index: 3, value: host)
        bindText(stmt, index: 4, value: domain)
        bindText(stmt, index: 5, value: canonicalOrigin)
        bindText(stmt, index: 6, value: cleanTitle)
        bindText(stmt, index: 7, value: username)
        bindBlob(stmt, index: 8, data: encryptedBlob)
        bindText(stmt, index: 9, value: notes)
        sqlite3_bind_int64(stmt, 10, nowMs)

        let upsertRC = sqlite3_step(stmt)
        guard upsertRC == SQLITE_DONE else { return .failure(.databaseError) }
        hasUncheckpointedWrites = true
        noteCredentialKeysLocked(profileID: profileID, host: host, domain: domain)
        clearNeverSaveHostLocked(db, profileID: profileID, host: host)
        checkpointLocked(db)

        guard let saved = fetchEntryByUniqueLocked(
            db,
            profileID: profileID,
            siteHost: host,
            originURL: canonicalOrigin,
            username: username
        ) else {
            return .failure(.databaseError)
        }
        return .success(saved)
    }

    func touchLastUsed(entryID: String, profileID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = openExistingIfNeededLocked() else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "UPDATE saved_passwords SET last_used_at_ms = ?1 WHERE id = ?2 AND profile_id = ?3;",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, nowMs)
        bindText(stmt, index: 2, value: entryID)
        bindText(stmt, index: 3, value: profileID)
        if sqlite3_step(stmt) == SQLITE_DONE && sqlite3_changes(db) > 0 {
            hasUncheckpointedWrites = true
        }
        applySidecarGuardsIfNeeded()
    }

    func importParsedRows(_ rows: [PasswordCSVCodec.ImportedRow], intoProfileID profileID: String) -> PasswordCSVImportResult {
        guard !rows.isEmpty else {
            return PasswordCSVImportResult(importedCount: 0, updatedCount: 0, skippedCount: 0)
        }

        struct ValidatedRow {
            let host: String
            let domain: String
            let origin: String
            let title: String
            let username: String
            let password: String
            let notes: String
        }

        var validated: [ValidatedRow] = []
        validated.reserveCapacity(rows.count)
        var skipped = 0

        for row in rows {
            guard let canonicalOrigin = PasswordVaultUtilities.canonicalOrigin(fromRawString: row.url),
                  let host = PasswordVaultUtilities.normalizedHost(from: canonicalOrigin),
                  !row.password.isEmpty else {
                skipped += 1
                continue
            }
            let username = row.username.trimmingCharacters(in: .whitespacesAndNewlines)
            let domain = PasswordVaultUtilities.registrableDomain(for: host)
            let trimmedTitle = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanTitle = trimmedTitle.isEmpty ? host : trimmedTitle
            validated.append(ValidatedRow(
                host: host,
                domain: domain,
                origin: canonicalOrigin,
                title: cleanTitle,
                username: username,
                password: row.password,
                notes: row.notes
            ))
        }

        // Return before opening SQLite or creating a master key when every row is invalid/insecure.
        guard !validated.isEmpty else {
            return PasswordCSVImportResult(importedCount: 0, updatedCount: 0, skippedCount: skipped)
        }

        // Resolve and verify the master key once before encrypting the batch outside the DB lock.
        let key: SymmetricKey
        lock.lock()
        guard let openedDB = openIfNeededLocked(),
              case .success(let verifiedKey) = resolveVerifiedKeyLocked(openedDB, allowCreate: true) else {
            lock.unlock()
            return PasswordCSVImportResult(importedCount: 0, updatedCount: 0, skippedCount: rows.count)
        }
        key = verifiedKey
        lock.unlock()

        struct PreparedRow {
            let host: String
            let domain: String
            let origin: String
            let title: String
            let username: String
            let encryptedBlob: Data
            let notes: String
        }

        var prepared: [PreparedRow] = []
        prepared.reserveCapacity(validated.count)

        for row in validated {
            guard let encryptedBlob = try? keyRing.sealPassword(
                row.password,
                profileID: profileID,
                siteHost: row.host,
                username: row.username,
                using: key
            ) else {
                skipped += 1
                continue
            }

            prepared.append(PreparedRow(
                host: row.host,
                domain: row.domain,
                origin: row.origin,
                title: row.title,
                username: row.username,
                encryptedBlob: encryptedBlob,
                notes: row.notes
            ))
        }

        guard !prepared.isEmpty else {
            return PasswordCSVImportResult(importedCount: 0, updatedCount: 0, skippedCount: skipped)
        }

        lock.lock()
        defer { lock.unlock() }
        guard let db = openIfNeededLocked() else {
            return PasswordCSVImportResult(importedCount: 0, updatedCount: 0, skippedCount: rows.count)
        }

        guard sqlite3_exec(db, "BEGIN IMMEDIATE TRANSACTION;", nil, nil, nil) == SQLITE_OK else {
            return PasswordCSVImportResult(importedCount: 0, updatedCount: 0, skippedCount: rows.count)
        }

        guard case .success = ensureCanaryLocked(db, using: key) else {
            _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            return PasswordCSVImportResult(importedCount: 0, updatedCount: 0, skippedCount: rows.count)
        }

        var existingKeys = Set<String>()
        do {
            var selectStmt: OpaquePointer?
            let selectSQL = "SELECT site_host, origin_url, username FROM saved_passwords WHERE profile_id = ?1;"
            guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK, let selectStmt else {
                _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                return PasswordCSVImportResult(importedCount: 0, updatedCount: 0, skippedCount: rows.count)
            }
            defer { sqlite3_finalize(selectStmt) }
            bindText(selectStmt, index: 1, value: profileID)
            while sqlite3_step(selectStmt) == SQLITE_ROW {
                let existingHost = readText(selectStmt, col: 0)
                let existingOrigin = readText(selectStmt, col: 1)
                let existingUser = readText(selectStmt, col: 2)
                existingKeys.insert("\(existingHost)\u{0}\(existingOrigin)\u{0}\(existingUser.lowercased())")
            }
        }

        let upsertSQL = """
        INSERT INTO saved_passwords (
            id, profile_id, site_host, site_domain, origin_url, title, username,
            password_blob, notes, created_at_ms, updated_at_ms, last_used_at_ms
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?10, NULL)
        ON CONFLICT(profile_id, site_host, origin_url, username) DO UPDATE SET
            site_domain = excluded.site_domain,
            origin_url = excluded.origin_url,
            title = CASE WHEN excluded.title != '' THEN excluded.title ELSE saved_passwords.title END,
            password_blob = excluded.password_blob,
            notes = CASE WHEN excluded.notes != '' THEN excluded.notes ELSE saved_passwords.notes END,
            updated_at_ms = excluded.updated_at_ms;
        """
        let clearNeverSaveSQL = "DELETE FROM password_never_save_hosts WHERE profile_id = ?1 AND site_host = ?2;"

        var imported = 0
        var updated = 0
        var batchSucceeded = true
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        do {
            var upsertStmt: OpaquePointer?
            var clearStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, upsertSQL, -1, &upsertStmt, nil) == SQLITE_OK,
                  let upsertStmt,
                  sqlite3_prepare_v2(db, clearNeverSaveSQL, -1, &clearStmt, nil) == SQLITE_OK,
                  let clearStmt else {
                if let upsertStmt { sqlite3_finalize(upsertStmt) }
                if let clearStmt { sqlite3_finalize(clearStmt) }
                _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                return PasswordCSVImportResult(importedCount: 0, updatedCount: 0, skippedCount: rows.count)
            }
            defer {
                sqlite3_finalize(upsertStmt)
                sqlite3_finalize(clearStmt)
            }

            for item in prepared {
                sqlite3_reset(upsertStmt)
                sqlite3_clear_bindings(upsertStmt)
                bindText(upsertStmt, index: 1, value: UUID().uuidString)
                bindText(upsertStmt, index: 2, value: profileID)
                bindText(upsertStmt, index: 3, value: item.host)
                bindText(upsertStmt, index: 4, value: item.domain)
                bindText(upsertStmt, index: 5, value: item.origin)
                bindText(upsertStmt, index: 6, value: item.title)
                bindText(upsertStmt, index: 7, value: item.username)
                bindBlob(upsertStmt, index: 8, data: item.encryptedBlob)
                bindText(upsertStmt, index: 9, value: item.notes)
                sqlite3_bind_int64(upsertStmt, 10, nowMs)

                guard sqlite3_step(upsertStmt) == SQLITE_DONE else {
                    batchSucceeded = false
                    break
                }

                sqlite3_reset(clearStmt)
                sqlite3_clear_bindings(clearStmt)
                bindText(clearStmt, index: 1, value: profileID)
                bindText(clearStmt, index: 2, value: item.host)
                guard sqlite3_step(clearStmt) == SQLITE_DONE else {
                    batchSucceeded = false
                    break
                }

                let key = "\(item.host)\u{0}\(item.origin)\u{0}\(item.username.lowercased())"
                if existingKeys.contains(key) {
                    updated += 1
                } else {
                    imported += 1
                    existingKeys.insert(key)
                }
            }
        }

        guard batchSucceeded, sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK else {
            _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            return PasswordCSVImportResult(importedCount: 0, updatedCount: 0, skippedCount: rows.count)
        }

        hasUncheckpointedWrites = true
        for item in prepared {
            noteCredentialKeysLocked(profileID: profileID, host: item.host, domain: item.domain)
        }
        checkpointLocked(db)
        return PasswordCSVImportResult(importedCount: imported, updatedCount: updated, skippedCount: skipped)
    }

    func deleteEntry(entryID: String, profileID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = openExistingIfNeededLocked() else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "DELETE FROM saved_passwords WHERE id = ?1 AND profile_id = ?2;",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: entryID)
        bindText(stmt, index: 2, value: profileID)
        if sqlite3_step(stmt) == SQLITE_DONE && sqlite3_changes(db) > 0 {
            hasUncheckpointedWrites = true
            indexedCredentialKeys = nil
            checkpointLocked(db)
        }
    }

    func deleteAll(forProfileID profileID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = openExistingIfNeededLocked() else { return }
        var totalChanged: Int32 = 0
        var stmt1: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM saved_passwords WHERE profile_id = ?1;", -1, &stmt1, nil) == SQLITE_OK, let stmt1 {
            bindText(stmt1, index: 1, value: profileID)
            if sqlite3_step(stmt1) == SQLITE_DONE {
                totalChanged += sqlite3_changes(db)
            }
            sqlite3_finalize(stmt1)
        }
        var stmt2: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM password_never_save_hosts WHERE profile_id = ?1;", -1, &stmt2, nil) == SQLITE_OK, let stmt2 {
            bindText(stmt2, index: 1, value: profileID)
            if sqlite3_step(stmt2) == SQLITE_DONE {
                totalChanged += sqlite3_changes(db)
            }
            sqlite3_finalize(stmt2)
        }
        if totalChanged > 0 {
            hasUncheckpointedWrites = true
            indexedCredentialKeys = nil
            checkpointLocked(db)
        }
    }

    func isHostNeverSaved(_ host: String, profileID: String) -> Bool {
        guard let normalized = PasswordVaultUtilities.normalizedHost(from: host) else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard let db = openExistingIfNeededLocked() else { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT 1 FROM password_never_save_hosts WHERE profile_id = ?1 AND site_host = ?2 LIMIT 1;",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: profileID)
        bindText(stmt, index: 2, value: normalized)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    func markHostNeverSave(_ host: String, profileID: String) {
        guard let normalized = PasswordVaultUtilities.normalizedHost(from: host) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let db = openIfNeededLocked() else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "INSERT OR REPLACE INTO password_never_save_hosts (profile_id, site_host, created_at_ms) VALUES (?1, ?2, ?3);",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: profileID)
        bindText(stmt, index: 2, value: normalized)
        sqlite3_bind_int64(stmt, 3, nowMs)
        _ = sqlite3_step(stmt)
        hasUncheckpointedWrites = true
        checkpointLocked(db)
    }

    func neverSavedHosts(forProfileID profileID: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard let db = openExistingIfNeededLocked() else { return [] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT site_host FROM password_never_save_hosts WHERE profile_id = ?1 ORDER BY site_host ASC;",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: profileID)
        var result: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(readText(stmt, col: 0))
        }
        return result
    }

    func removeNeverSaveHost(_ host: String, profileID: String) {
        guard let normalized = PasswordVaultUtilities.normalizedHost(from: host) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let db = openExistingIfNeededLocked() else { return }
        if clearNeverSaveHostLocked(db, profileID: profileID, host: normalized) {
            checkpointLocked(db)
        }
    }

    @discardableResult
    private func clearNeverSaveHostLocked(_ db: OpaquePointer, profileID: String, host: String) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "DELETE FROM password_never_save_hosts WHERE profile_id = ?1 AND site_host = ?2;",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: profileID)
        bindText(stmt, index: 2, value: host)
        if sqlite3_step(stmt) == SQLITE_DONE && sqlite3_changes(db) > 0 {
            hasUncheckpointedWrites = true
            return true
        }
        return false
    }

    private func fetchEntryLocked(_ db: OpaquePointer, id: String, profileID: String) -> SavedPasswordEntry? {
        var stmt: OpaquePointer?
        let sql = """
        SELECT id, profile_id, site_host, site_domain, origin_url, title, username, notes,
               created_at_ms, updated_at_ms, last_used_at_ms
        FROM saved_passwords WHERE id = ?1 AND profile_id = ?2 LIMIT 1;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        bindText(stmt, index: 2, value: profileID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readMetadataRow(stmt)
    }

    private func fetchEntryByUniqueLocked(
        _ db: OpaquePointer,
        profileID: String,
        siteHost: String,
        originURL: String,
        username: String
    ) -> SavedPasswordEntry? {
        var stmt: OpaquePointer?
        let sql = """
        SELECT id, profile_id, site_host, site_domain, origin_url, title, username, notes,
               created_at_ms, updated_at_ms, last_used_at_ms
        FROM saved_passwords WHERE profile_id = ?1 AND site_host = ?2 AND origin_url = ?3 AND username = ?4 LIMIT 1;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: profileID)
        bindText(stmt, index: 2, value: siteHost)
        bindText(stmt, index: 3, value: originURL)
        bindText(stmt, index: 4, value: username)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readMetadataRow(stmt)
    }

    private func readMetadataRow(_ stmt: OpaquePointer) -> SavedPasswordEntry {
        let lastUsedMs: Date? = sqlite3_column_type(stmt, 10) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 10)) / 1000.0)
        return SavedPasswordEntry(
            id: readText(stmt, col: 0),
            profileID: readText(stmt, col: 1),
            siteHost: readText(stmt, col: 2),
            siteDomain: readText(stmt, col: 3),
            originURL: readText(stmt, col: 4),
            title: readText(stmt, col: 5),
            username: readText(stmt, col: 6),
            notes: readText(stmt, col: 7),
            createdAt: Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 8)) / 1000.0),
            updatedAt: Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 9)) / 1000.0),
            lastUsedAt: lastUsedMs
        )
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    private func bindBlob(_ stmt: OpaquePointer, index: Int32, data: Data) {
        _ = data.withUnsafeBytes { raw in
            sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(data.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
    }

    private func readText(_ stmt: OpaquePointer, col: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: cStr)
    }
}

// MARK: - RFC 4180 CSV Codec (Chrome / Safari / Bitwarden / 1Password Compatible)

public enum PasswordCSVCodec {
    public struct ImportedRow: Equatable, Sendable {
        public let title: String
        public let url: String
        public let username: String
        public let password: String
        public let notes: String
    }

    private static let csvFormulaLeadCharacters: Set<Character> = ["=", "+", "-", "@", "\t", "\r"]

    public static func encode(rows: [(entry: SavedPasswordEntry, password: String)]) -> String {
        var lines: [String] = ["name,url,username,password,note"]
        for item in rows {
            // Neutralize spreadsheet formula prefixes on free-form metadata fields without
            // mutating passwords or usernames (which may legitimately begin with `+`, `-`, `@`, `=`).
            let fields = [
                neutralizeFormulaPrefix(item.entry.title),
                item.entry.originURL,
                item.entry.username,
                item.password,
                neutralizeFormulaPrefix(item.entry.notes)
            ]
            lines.append(fields.map(escapeField).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func neutralizeFormulaPrefix(_ value: String) -> String {
        guard let first = value.first, csvFormulaLeadCharacters.contains(first) else {
            return value
        }
        return "'" + value
    }

    public static func decode(csvText: String) -> [ImportedRow] {
        let cleanedText = csvText.hasPrefix("\u{FEFF}") ? String(csvText.dropFirst()) : csvText
        let table = parseRFC4180(cleanedText)
        guard let headerRow = table.first, !headerRow.isEmpty else { return [] }

        let headers = headerRow.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        func columnIndex(_ candidates: [String]) -> Int? {
            for candidate in candidates {
                if let idx = headers.firstIndex(of: candidate) {
                    return idx
                }
            }
            return nil
        }

        let urlIdx = columnIndex(["url", "login_uri", "uri", "website", "origin"])
        let userIdx = columnIndex(["username", "login_username", "user", "email"])
        let passIdx = columnIndex(["password", "login_password", "pass"])
        let titleIdx = columnIndex(["name", "title", "site"])
        let noteIdx = columnIndex(["note", "notes", "comment", "comments"])

        guard let urlIdx, let passIdx else { return [] }

        var output: [ImportedRow] = []
        for row in table.dropFirst() {
            guard passIdx < row.count, urlIdx < row.count else { continue }
            let rawURL = row[urlIdx].trimmingCharacters(in: .whitespacesAndNewlines)
            let password = row[passIdx]
            guard !rawURL.isEmpty, !password.isEmpty else { continue }
            let username = (userIdx.flatMap { $0 < row.count ? row[$0] : nil } ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (titleIdx.flatMap { $0 < row.count ? row[$0] : nil } ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let notes = (noteIdx.flatMap { $0 < row.count ? row[$0] : nil } ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            output.append(ImportedRow(title: title, url: rawURL, username: username, password: password, notes: notes))
        }
        return output
    }

    private static func escapeField(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    private static func parseRFC4180(_ text: String) -> [[String]] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        let chars = Array(normalized)
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(ch)
                }
            } else {
                if ch == "\"" && currentField.isEmpty {
                    inQuotes = true
                } else if ch == "," {
                    currentRow.append(currentField)
                    currentField = ""
                } else if ch == "\n" {
                    currentRow.append(currentField)
                    currentField = ""
                    if !currentRow.allSatisfy({ $0.isEmpty }) {
                        rows.append(currentRow)
                    }
                    currentRow = []
                } else {
                    currentField.append(ch)
                }
            }
            i += 1
        }
        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            if !currentRow.allSatisfy({ $0.isEmpty }) {
                rows.append(currentRow)
            }
        }
        return rows
    }
}

// MARK: - MainActor Observable Password Vault Store

@MainActor
@Observable
public final class PasswordVaultStore {
    public static let shared = PasswordVaultStore()

    public private(set) var revision: UInt64 = 0
    public private(set) var lastSaveErrorMessage: String?

    private let database: PasswordVaultDatabase
    @ObservationIgnored private nonisolated(unsafe) var lifecycleObservers: [NSObjectProtocol] = []

    public init(customStateDirectory: URL? = nil) {
        let dir = customStateDirectory
            ?? LiveContainerEnvironment.persistentSubdirectory(named: "BrowserState", excludeFromiCloudBackup: true)
        self.database = PasswordVaultDatabase(
            stateDirectory: dir,
            isCustomStateDirectory: customStateDirectory != nil
        )
        installBackgroundCheckpointObservers()
    }

    deinit {
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func installBackgroundCheckpointObservers() {
        let db = database
        let resign = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task.detached(priority: .utility) {
                db.checkpointForBackground()
            }
        }
        let background = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                let bgGuard = PasswordVaultBackgroundTaskGuard(name: "PasswordVaultWALCheckpoint")
                Task.detached(priority: .utility) {
                    db.checkpointForBackground()
                    await bgGuard.end()
                }
            }
        }
        lifecycleObservers = [resign, background]
    }

    public func listEntries(forProfileID profileID: String, query: String = "") async -> [SavedPasswordEntry] {
        let db = database
        return await Task.detached(priority: .userInitiated) {
            db.listEntries(forProfileID: profileID, query: query)
        }.value
    }

    public func matchingEntries(forURL url: URL, profileID: String) async -> [SavedPasswordEntry] {
        let db = database
        return await Task.detached(priority: .userInitiated) {
            db.matchingEntries(forURL: url, profileID: profileID)
        }.value
    }

    public func decryptPassword(entryID: String, profileID: String) async -> String? {
        let db = database
        return await Task.detached(priority: .userInitiated) {
            db.decryptPassword(entryID: entryID, profileID: profileID)
        }.value
    }

    /// Evaluates a captured login form submission and produces a save/update offer only when:
    /// - The origin is secure (`https://` or localhost)
    /// - The host is not on the profile's Never-Save list
    /// - The credential does not already exist with the exact same password (or an unreadable blob)
    public func evaluateSubmittedLogin(
        profileID: String,
        originURL: URL,
        pageTitle: String,
        username rawUsername: String,
        password: String
    ) async -> PendingPasswordSaveOffer? {
        guard let canonicalOrigin = PasswordVaultUtilities.canonicalOrigin(from: originURL),
              let targetSchemePort = PasswordVaultUtilities.originSchemeAndPort(from: originURL),
              let host = PasswordVaultUtilities.normalizedHost(from: canonicalOrigin),
              !password.isEmpty else {
            return nil
        }
        let username = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        let domain = PasswordVaultUtilities.registrableDomain(for: host)
        let db = database

        let evaluation: (neverSaved: Bool, existingID: String?, suppressOffer: Bool) = await Task.detached(priority: .userInitiated) {
            if db.isHostNeverSaved(host, profileID: profileID) {
                return (true, nil, false)
            }
            let candidates = db.matchingEntries(forURL: originURL, profileID: profileID)
            if let exact = candidates.first(where: { candidate in
                guard candidate.siteHost == host,
                      candidate.username.caseInsensitiveCompare(username) == .orderedSame,
                      let candidateSchemePort = PasswordVaultUtilities.originSchemeAndPort(fromOriginString: candidate.originURL) else {
                    return false
                }
                return candidateSchemePort.scheme == targetSchemePort.scheme
                    && candidateSchemePort.port == targetSchemePort.port
            }) {
                guard let existingPlain = db.decryptPassword(entryID: exact.id, profileID: profileID) else {
                    // Decryption failed: never offer an "Update" that would overwrite unreadable ciphertext.
                    return (false, nil, true)
                }
                return (false, exact.id, existingPlain == password)
            }
            return (false, nil, false)
        }.value

        guard !evaluation.neverSaved, !evaluation.suppressOffer else {
            return nil
        }
        return PendingPasswordSaveOffer(
            profileID: profileID,
            siteHost: host,
            siteDomain: domain,
            originURL: canonicalOrigin,
            pageTitle: pageTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? host : pageTitle,
            username: username,
            password: password,
            existingEntryID: evaluation.existingID
        )
    }

    @discardableResult
    public func saveCredential(
        id: String? = nil,
        profileID: String,
        siteHost: String,
        originURL: String,
        title: String,
        username: String,
        password: String,
        notes: String = ""
    ) async -> SavedPasswordEntry? {
        let db = database
        let result = await Task.detached(priority: .userInitiated) {
            db.upsertCredential(
                id: id,
                profileID: profileID,
                siteHost: siteHost,
                originURL: originURL,
                title: title,
                username: username,
                password: password,
                notes: notes
            )
        }.value
        switch result {
        case .success(let saved):
            lastSaveErrorMessage = nil
            revision &+= 1
            return saved
        case .failure(let failure):
            lastSaveErrorMessage = Self.localizedMessage(for: failure)
            return nil
        }
    }

    private static func localizedMessage(for failure: PasswordVaultDatabase.SaveFailure) -> String {
        switch failure {
        case .invalidOrigin:
            return L("Passwords can only be saved for HTTPS websites or localhost.")
        case .emptyPassword:
            return L("Password cannot be empty.")
        case .keyMismatch:
            return L("Vault encryption key does not match existing data. Save aborted to protect saved passwords.")
        case .keyUnavailable:
            return L("Could not access the vault encryption key. Unlock your device and try again.")
        case .databaseError:
            return L("Could not save password to the vault.")
        }
    }

    public func touchLastUsed(entryID: String, profileID: String) {
        let db = database
        Task.detached(priority: .utility) {
            db.touchLastUsed(entryID: entryID, profileID: profileID)
        }
    }

    public func deleteEntry(entryID: String, profileID: String) async {
        let db = database
        await Task.detached(priority: .userInitiated) {
            db.deleteEntry(entryID: entryID, profileID: profileID)
        }.value
        revision &+= 1
    }

    public func deleteAll(forProfileID profileID: String) async {
        let db = database
        await Task.detached(priority: .userInitiated) {
            db.deleteAll(forProfileID: profileID)
        }.value
        revision &+= 1
    }

    public func markHostNeverSave(_ host: String, profileID: String) async {
        let db = database
        await Task.detached(priority: .userInitiated) {
            db.markHostNeverSave(host, profileID: profileID)
        }.value
        revision &+= 1
    }

    public func neverSavedHosts(forProfileID profileID: String) async -> [String] {
        let db = database
        return await Task.detached(priority: .userInitiated) {
            db.neverSavedHosts(forProfileID: profileID)
        }.value
    }

    public func removeNeverSaveHost(_ host: String, profileID: String) async {
        let db = database
        await Task.detached(priority: .userInitiated) {
            db.removeNeverSaveHost(host, profileID: profileID)
        }.value
        revision &+= 1
    }

    public func exportCSV(forProfileID profileID: String) async -> String {
        let db = database
        return await Task.detached(priority: .userInitiated) {
            let entries = db.listEntries(forProfileID: profileID)
            let rows: [(entry: SavedPasswordEntry, password: String)] = entries.compactMap { entry in
                guard let plain = db.decryptPassword(entryID: entry.id, profileID: profileID) else { return nil }
                return (entry, plain)
            }
            return PasswordCSVCodec.encode(rows: rows)
        }.value
    }

    public func importCSV(_ csvText: String, intoProfileID profileID: String) async -> PasswordCSVImportResult {
        let db = database
        let result = await Task.detached(priority: .userInitiated) {
            let parsed = PasswordCSVCodec.decode(csvText: csvText)
            return db.importParsedRows(parsed, intoProfileID: profileID)
        }.value

        if result.importedCount > 0 || result.updatedCount > 0 {
            revision &+= 1
        }
        return result
    }
}

@MainActor
private final class PasswordVaultBackgroundTaskGuard {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.end()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.end()
                }
            }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        let current = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(current)
    }
}
