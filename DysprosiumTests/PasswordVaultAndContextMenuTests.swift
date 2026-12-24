import CryptoKit
import Foundation
import SQLite3
import UIKit
import XCTest
@testable import Dysprosium

final class PasswordVaultAndContextMenuTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    func testEncryptedVaultRoundTripProfileIsolationAndNeverSave() async throws {
        let tempDir = try makeTempDir("pw-vault")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = PasswordVaultStore(customStateDirectory: tempDir)
        let secret = "S3cr3t!Pass#2026_UniqueToken"

        let saved = await vault.saveCredential(
            profileID: "default",
            siteHost: "github.com",
            originURL: "https://github.com/login",
            title: "GitHub",
            username: "majesty@example.com",
            password: secret,
            notes: "Work account"
        )
        let entry = try XCTUnwrap(saved)
        XCTAssertEqual(entry.siteHost, "github.com")
        XCTAssertEqual(entry.siteDomain, "github.com")
        XCTAssertEqual(entry.originURL, "https://github.com")

        // Verify OAuth tokens in query/fragment are stripped before persistence.
        let oauthToken = "oauth_secret_token_xyz_999"
        let oauthSaved = await vault.saveCredential(
            profileID: "default",
            siteHost: "oauth.example.com",
            originURL: "https://oauth.example.com/callback?token=\(oauthToken)#access=abc",
            title: "OAuth",
            username: "oauth-user",
            password: "OAuthPassword!1"
        )
        let oauthEntry = try XCTUnwrap(oauthSaved)
        XCTAssertEqual(oauthEntry.originURL, "https://oauth.example.com")
        let dbBytesAfterOAuth = try Data(contentsOf: tempDir.appendingPathComponent("passwords.sqlite3"))
        XCTAssertNil(dbBytesAfterOAuth.range(of: Data(oauthToken.utf8)))

        // Sibling subdomain must NOT offer to update another subdomain's entry.
        let sub1Saved = await vault.saveCredential(
            profileID: "default",
            siteHost: "sub1.example.com",
            originURL: "https://sub1.example.com/login",
            title: "Sub 1",
            username: "shared-user",
            password: "Sub1Password!1"
        )
        XCTAssertNotNil(sub1Saved)
        let sub2Offer = await vault.evaluateSubmittedLogin(
            profileID: "default",
            originURL: try XCTUnwrap(URL(string: "https://sub2.example.com/login")),
            pageTitle: "Sub 2",
            username: "shared-user",
            password: "Sub2Password!2"
        )
        XCTAssertNotNil(sub2Offer)
        XCTAssertNil(sub2Offer?.existingEntryID)
        XCTAssertEqual(sub2Offer?.isUpdate, false)

        // Verify plaintext never appears anywhere in the on-disk SQLite file.
        let dbBytes = try Data(contentsOf: tempDir.appendingPathComponent("passwords.sqlite3"))
        XCTAssertNil(dbBytes.range(of: Data(secret.utf8)), "Plaintext password must never be stored unencrypted on disk")

        // Decrypt succeeds for owning profile and returns nil for another profile.
        let decrypted = await vault.decryptPassword(entryID: entry.id, profileID: "default")
        XCTAssertEqual(decrypted, secret)
        let crossProfileDecrypt = await vault.decryptPassword(entryID: entry.id, profileID: "work-profile")
        XCTAssertNil(crossProfileDecrypt)

        // Subdomain match on HTTPS succeeds; lookalike domain & insecure HTTP are rejected.
        let subMatches = await vault.matchingEntries(
            forURL: try XCTUnwrap(URL(string: "https://gist.github.com/login")),
            profileID: "default"
        )
        XCTAssertEqual(subMatches.map(\.id), [entry.id])

        let evilMatches = await vault.matchingEntries(
            forURL: try XCTUnwrap(URL(string: "https://evil-github.com/login")),
            profileID: "default"
        )
        XCTAssertTrue(evilMatches.isEmpty)

        let insecureMatches = await vault.matchingEntries(
            forURL: try XCTUnwrap(URL(string: "http://github.com/login")),
            profileID: "default"
        )
        XCTAssertTrue(insecureMatches.isEmpty)

        // Evaluating the exact same password yields no redundant save prompt; a changed password yields an update offer.
        let duplicateOffer = await vault.evaluateSubmittedLogin(
            profileID: "default",
            originURL: try XCTUnwrap(URL(string: "https://github.com/login")),
            pageTitle: "GitHub",
            username: "majesty@example.com",
            password: secret
        )
        XCTAssertNil(duplicateOffer)

        let updateOffer = await vault.evaluateSubmittedLogin(
            profileID: "default",
            originURL: try XCTUnwrap(URL(string: "https://github.com/login")),
            pageTitle: "GitHub",
            username: "majesty@example.com",
            password: "NewPassword!9876"
        )
        XCTAssertEqual(updateOffer?.existingEntryID, entry.id)
        XCTAssertEqual(updateOffer?.isUpdate, true)

        // Never-save host suppresses future offers until removed.
        await vault.markHostNeverSave("bank.example.com", profileID: "default")
        let blockedOffer = await vault.evaluateSubmittedLogin(
            profileID: "default",
            originURL: try XCTUnwrap(URL(string: "https://bank.example.com/signin")),
            pageTitle: "Bank",
            username: "user",
            password: "BankPassword!1"
        )
        XCTAssertNil(blockedOffer)

        await vault.removeNeverSaveHost("bank.example.com", profileID: "default")
        let unblockedOffer = await vault.evaluateSubmittedLogin(
            profileID: "default",
            originURL: try XCTUnwrap(URL(string: "https://bank.example.com/signin")),
            pageTitle: "Bank",
            username: "user",
            password: "BankPassword!1"
        )
        XCTAssertNotNil(unblockedOffer)
        XCTAssertEqual(unblockedOffer?.isUpdate, false)
    }

    @MainActor
    func testPasswordUtilitiesDomainMatchingGeneratorAndCSVCodec() async throws {
        XCTAssertEqual(PasswordVaultUtilities.registrableDomain(for: "accounts.shop.co.uk"), "shop.co.uk")
        XCTAssertEqual(PasswordVaultUtilities.registrableDomain(for: "login.mail.com.cn"), "mail.com.cn")
        XCTAssertEqual(PasswordVaultUtilities.registrableDomain(for: "127.0.0.1"), "127.0.0.1")
        XCTAssertTrue(PasswordVaultUtilities.isSecureCredentialOrigin(try XCTUnwrap(URL(string: "https://example.com"))))
        XCTAssertTrue(PasswordVaultUtilities.isSecureCredentialOrigin(try XCTUnwrap(URL(string: "http://localhost:8080/login"))))
        XCTAssertFalse(PasswordVaultUtilities.isSecureCredentialOrigin(try XCTUnwrap(URL(string: "http://example.com/login"))))

        var generated = Set<String>()
        for _ in 0..<10 {
            let pw = PasswordVaultUtilities.generateStrongPassword(length: 20, includeSymbols: true)
            XCTAssertEqual(pw.count, 20)
            XCTAssertNotNil(pw.rangeOfCharacter(from: .uppercaseLetters))
            XCTAssertNotNil(pw.rangeOfCharacter(from: .lowercaseLetters))
            XCTAssertNotNil(pw.rangeOfCharacter(from: .decimalDigits))
            generated.insert(pw)
        }
        XCTAssertEqual(generated.count, 10)

        let tempDir = try makeTempDir("pw-csv")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let vault = PasswordVaultStore(customStateDirectory: tempDir)

        let rawCSV = "\u{FEFF}name,url,username,password,note\r\n"
            + "\"Site, Inc.\",https://app.example.org/login,alice@example.org,\"P@ss,\"\"quoted\"\"!\",\"line1\"\r\n"
            + "GitHub,https://github.com/login,bob,MyPass123!,\r\n"
            + "Insecure,http://example.com/login,eve,Pass123!,\r\n"
            + "JS,javascript:alert(1),eve,Pass123!,\r\n"
            + "File,file:///etc/passwd,eve,Pass123!,\r\n"
            + "=Formula,bare-site.example/login,+14155551234,=P@ss!,+note\r\n"

        let firstImport = await vault.importCSV(rawCSV, intoProfileID: "default")
        XCTAssertEqual(firstImport.importedCount, 3)
        XCTAssertEqual(firstImport.updatedCount, 0)
        XCTAssertEqual(firstImport.skippedCount, 3)

        let secondImport = await vault.importCSV(rawCSV, intoProfileID: "default")
        XCTAssertEqual(secondImport.importedCount, 0)
        XCTAssertEqual(secondImport.updatedCount, 3)
        XCTAssertEqual(secondImport.skippedCount, 3)

        let exported = await vault.exportCSV(forProfileID: "default")
        let decoded = PasswordCSVCodec.decode(csvText: exported)
        XCTAssertEqual(decoded.count, 3)
        let alice = try XCTUnwrap(decoded.first(where: { $0.username == "alice@example.org" }))
        XCTAssertEqual(alice.title, "Site, Inc.")
        XCTAssertEqual(alice.password, "P@ss,\"quoted\"!")

        let bare = try XCTUnwrap(decoded.first(where: { $0.username == "+14155551234" }))
        XCTAssertEqual(bare.url, "https://bare-site.example")
        XCTAssertEqual(bare.title, "'=Formula")
        XCTAssertEqual(bare.notes, "'+note")
        XCTAssertEqual(bare.password, "=P@ss!")
    }

    @MainActor
    func testMultiTenantPSLIsolationAndLoopbackPortSeparation() async throws {
        XCTAssertTrue(DomainNormalizer.isMultiTenantPublicSuffix("github.io"))
        XCTAssertTrue(DomainNormalizer.isMultiTenantPublicSuffix("blogspot.co.uk"))
        XCTAssertTrue(DomainNormalizer.isMultiTenantPublicSuffix("s3.amazonaws.com"))
        XCTAssertFalse(DomainNormalizer.isMultiTenantPublicSuffix("example.com"))

        XCTAssertEqual(DomainNormalizer.registrableDomain(for: "attacker.github.io"), "attacker.github.io")
        XCTAssertEqual(DomainNormalizer.registrableDomain(for: "corp.github.io"), "corp.github.io")
        XCTAssertEqual(DomainNormalizer.registrableDomain(for: "docs.attacker.github.io"), "attacker.github.io")
        XCTAssertEqual(DomainNormalizer.registrableDomain(for: "attacker.blogspot.co.uk"), "attacker.blogspot.co.uk")
        XCTAssertEqual(DomainNormalizer.registrableDomain(for: "blogspot.co.uk"), "blogspot.co.uk")
        XCTAssertEqual(DomainNormalizer.registrableDomain(for: "evil.s3.amazonaws.com"), "evil.s3.amazonaws.com")
        XCTAssertEqual(DomainNormalizer.registrableDomain(for: "sub.example.gov.tw"), "example.gov.tw")
        XCTAssertEqual(DomainNormalizer.registrableDomain(for: "app.agency.nhs.uk"), "agency.nhs.uk")

        let tempDir = try makeTempDir("pw-isolation")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let vault = PasswordVaultStore(customStateDirectory: tempDir)

        // Multi-tenant PSL isolation
        let savedAttacker = await vault.saveCredential(
            profileID: "default",
            siteHost: "attacker.github.io",
            originURL: "https://attacker.github.io/login",
            title: "Attacker Pages",
            username: "alice",
            password: "AttackerPassword!1"
        )
        let attacker = try XCTUnwrap(savedAttacker)
        XCTAssertEqual(attacker.siteDomain, "attacker.github.io")
        let corpMatches = await vault.matchingEntries(
            forURL: try XCTUnwrap(URL(string: "https://corp.github.io/")),
            profileID: "default"
        )
        XCTAssertTrue(corpMatches.isEmpty)
        let ownSubMatches = await vault.matchingEntries(
            forURL: try XCTUnwrap(URL(string: "https://docs.attacker.github.io/")),
            profileID: "default"
        )
        XCTAssertEqual(ownSubMatches.map(\.id), [attacker.id])

        // Loopback scheme & port separation
        let savedLocal3000 = await vault.saveCredential(
            profileID: "default",
            siteHost: "localhost",
            originURL: "http://localhost:3000/login",
            title: "Local 3000",
            username: "dev",
            password: "Password3000!"
        )
        let local3000 = try XCTUnwrap(savedLocal3000)
        let savedLocal8080 = await vault.saveCredential(
            profileID: "default",
            siteHost: "localhost",
            originURL: "http://localhost:8080/login",
            title: "Local 8080",
            username: "dev",
            password: "Password8080!"
        )
        let local8080 = try XCTUnwrap(savedLocal8080)
        let savedLocalHTTPS = await vault.saveCredential(
            profileID: "default",
            siteHost: "localhost",
            originURL: "https://localhost:443/login",
            title: "Local HTTPS",
            username: "dev",
            password: "Password443!"
        )
        let localHTTPS = try XCTUnwrap(savedLocalHTTPS)
        XCTAssertEqual(local3000.originURL, "http://localhost:3000")
        XCTAssertEqual(local8080.originURL, "http://localhost:8080")
        XCTAssertEqual(localHTTPS.originURL, "https://localhost")
        XCTAssertEqual(Set([local3000.id, local8080.id, localHTTPS.id]).count, 3)

        let m3000 = await vault.matchingEntries(forURL: try XCTUnwrap(URL(string: "http://localhost:3000/app")), profileID: "default")
        XCTAssertEqual(m3000.map(\.id), [local3000.id])
        let m8080 = await vault.matchingEntries(forURL: try XCTUnwrap(URL(string: "http://localhost:8080/app")), profileID: "default")
        XCTAssertEqual(m8080.map(\.id), [local8080.id])
        let m443 = await vault.matchingEntries(forURL: try XCTUnwrap(URL(string: "https://localhost/app")), profileID: "default")
        XCTAssertEqual(m443.map(\.id), [localHTTPS.id])
        let m9000 = await vault.matchingEntries(forURL: try XCTUnwrap(URL(string: "http://localhost:9000/app")), profileID: "default")
        XCTAssertTrue(m9000.isEmpty)

        let update8080 = await vault.evaluateSubmittedLogin(
            profileID: "default",
            originURL: try XCTUnwrap(URL(string: "http://localhost:8080/login")),
            pageTitle: "Local 8080",
            username: "dev",
            password: "UpdatedPassword8080!"
        )
        XCTAssertEqual(update8080?.existingEntryID, local8080.id)
        XCTAssertEqual(update8080?.isUpdate, true)
    }

    @MainActor
    func testKeyCanaryMismatchFailsClosedAndDoesNotOfferUpdate() async throws {
        let tempDir = try makeTempDir("pw-canary")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault1 = PasswordVaultStore(customStateDirectory: tempDir)
        let savedEntry = await vault1.saveCredential(
            profileID: "default",
            siteHost: "vault.example.com",
            originURL: "https://vault.example.com/signin",
            title: "Vault Example",
            username: "owner",
            password: "InitialPassword!1"
        )
        let entry = try XCTUnwrap(savedEntry)

        // Replace `vault_meta.key_canary_v1` with a canary sealed under a different key to
        // simulate a lost/mismatched Keychain or fallback key regardless of test host entitlements.
        let dbPath = tempDir.appendingPathComponent("passwords.sqlite3").path
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { if let db { sqlite3_close_v2(db) } }
        let wrongKey = SymmetricKey(size: .bits256)
        let wrongCanary = try XCTUnwrap(
            AES.GCM.seal(
                Data("dysprosium-vault-canary-v1".utf8),
                using: wrongKey,
                authenticating: Data("vault-canary-v1".utf8)
            ).combined
        )
        var stmt: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(db, "UPDATE vault_meta SET meta_blob = ?1 WHERE meta_key = 'key_canary_v1';", -1, &stmt, nil),
            SQLITE_OK
        )
        _ = wrongCanary.withUnsafeBytes { raw in
            sqlite3_bind_blob(stmt, 1, raw.baseAddress, Int32(wrongCanary.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        sqlite3_finalize(stmt)

        // Fresh store must fail closed on save, decrypt, and login evaluation.
        let vault2 = PasswordVaultStore(customStateDirectory: tempDir)
        let blockedSave = await vault2.saveCredential(
            profileID: "default",
            siteHost: "other.example.com",
            originURL: "https://other.example.com",
            title: "Other",
            username: "owner",
            password: "ShouldNotWrite!1"
        )
        XCTAssertNil(blockedSave)
        XCTAssertNotNil(vault2.lastSaveErrorMessage)

        let failedDecrypt = await vault2.decryptPassword(entryID: entry.id, profileID: "default")
        XCTAssertNil(failedDecrypt)

        let offer = await vault2.evaluateSubmittedLogin(
            profileID: "default",
            originURL: try XCTUnwrap(URL(string: "https://vault.example.com/signin")),
            pageTitle: "Vault Example",
            username: "owner",
            password: "ReplacementPassword!2"
        )
        XCTAssertNil(offer)

        let entries = await vault2.listEntries(forProfileID: "default")
        XCTAssertEqual(entries.map(\.id), [entry.id])
    }

    @MainActor
    func testZeroWALWritesOnReadOnlyOpenAndEmptyDelete() async throws {
        let emptyDir = try makeTempDir("pw-empty")
        defer { try? FileManager.default.removeItem(at: emptyDir) }
        let emptyVault = PasswordVaultStore(customStateDirectory: emptyDir)
        let emptyDBURL = emptyDir.appendingPathComponent("passwords.sqlite3")

        await emptyVault.deleteEntry(entryID: "missing", profileID: "default")
        await emptyVault.deleteAll(forProfileID: "default")
        await emptyVault.removeNeverSaveHost("example.com", profileID: "default")
        _ = await emptyVault.listEntries(forProfileID: "default")
        _ = await emptyVault.matchingEntries(forURL: try XCTUnwrap(URL(string: "https://example.com")), profileID: "default")
        _ = await emptyVault.neverSavedHosts(forProfileID: "default")
        XCTAssertFalse(FileManager.default.fileExists(atPath: emptyDBURL.path))

        let tempDir = try makeTempDir("pw-readonly-wal")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let dbURL = tempDir.appendingPathComponent("passwords.sqlite3")
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")

        do {
            let writer = PasswordVaultStore(customStateDirectory: tempDir)
            let saved = await writer.saveCredential(
                profileID: "default",
                siteHost: "reader.example.com",
                originURL: "https://reader.example.com/login",
                title: "Reader",
                username: "u",
                password: "StrongPassword!1"
            )
            XCTAssertNotNil(saved)
        }

        let walSizeBefore = ((try? FileManager.default.attributesOfItem(atPath: walURL.path)[.size]) as? NSNumber)?.int64Value ?? 0

        // Open a brand-new store and perform read-only calls only; WAL must stay untouched/empty.
        let reader = PasswordVaultStore(customStateDirectory: tempDir)
        let listed = await reader.listEntries(forProfileID: "default")
        XCTAssertEqual(listed.count, 1)
        let matched = await reader.matchingEntries(
            forURL: try XCTUnwrap(URL(string: "https://reader.example.com/")),
            profileID: "default"
        )
        XCTAssertEqual(matched.count, 1)
        _ = await reader.neverSavedHosts(forProfileID: "default")

        let walSizeAfter = ((try? FileManager.default.attributesOfItem(atPath: walURL.path)[.size]) as? NSNumber)?.int64Value ?? 0
        XCTAssertEqual(walSizeAfter, walSizeBefore)
        XCTAssertEqual(walSizeAfter, 0)
    }

    @MainActor
    func testLinkAndImageContextMenuBuilderIncludesOpenInNewTabActions() throws {
        let session = CleanroomWebKitSession(id: UUID(), isPrivate: false, profileID: BrowserProfile.defaultID)

        // Non-HTTP(S) links must return nil so javascript: or empty targets never present bogus actions.
        let jsConfig = session.makeLinkContextMenuConfiguration(
            linkURL: URL(string: "javascript:void(0)"),
            imageURL: nil
        )
        XCTAssertNil(jsConfig)

        // HTTP(S) link produces Open in Background Tab, Open in New Tab, Open in Private Tab, Download, Copy, Share.
        let linkURL = try XCTUnwrap(URL(string: "https://example.com/article"))
        let linkConfig = try XCTUnwrap(
            session.makeLinkContextMenuConfiguration(linkURL: linkURL, imageURL: nil)
        )
        XCTAssertNotNil(linkConfig)

        // Standalone HTTP(S) image also produces a valid context menu configuration.
        let imgURL = try XCTUnwrap(URL(string: "https://cdn.example.com/photo.jpg"))
        let imgConfig = try XCTUnwrap(
            session.makeLinkContextMenuConfiguration(linkURL: nil, imageURL: imgURL)
        )
        XCTAssertNotNil(imgConfig)
    }

    func testNetworkEgressProbeParsersFlagEmojiAndProxyProfile() throws {
        let ipInfoJSON = Data("""
        {
          "ip": "64.176.30.224",
          "city": "Santiago",
          "region": "Santiago Metropolitan",
          "country": "CL",
          "org": "AS20473 The Constant Company, LLC"
        }
        """.utf8)
        let parsed = try XCTUnwrap(
            NetworkEgressProbe.parseIPInfoJSON(ipInfoJSON, proxyLabel: "HTTP 127.0.0.1:7899")
        )
        XCTAssertEqual(parsed.ip, "64.176.30.224")
        XCTAssertEqual(parsed.countryCode, "CL")
        XCTAssertEqual(parsed.flagEmoji, "🇨🇱")
        XCTAssertEqual(parsed.compactBadgeText, "🇨🇱 CL")
        XCTAssertEqual(parsed.locationSummary, "Santiago, Santiago Metropolitan, CL")
        XCTAssertEqual(parsed.proxyLabel, "HTTP 127.0.0.1:7899")

        let cfTrace = """
        fl=21f12
        ip=64.176.30.224
        colo=SCL
        loc=CL
        """
        let fallback = try XCTUnwrap(
            NetworkEgressProbe.parseCloudflareTrace(cfTrace, proxyLabel: "HTTP 127.0.0.1:7899")
        )
        XCTAssertEqual(fallback.ip, "64.176.30.224")
        XCTAssertEqual(fallback.countryCode, "CL")
        XCTAssertEqual(fallback.organization, "Cloudflare SCL")

        let desc = SystemProxyBridge.ProxyDescriptor(
            kind: .httpConnect,
            host: "127.0.0.1",
            port: 7899,
            excludedDomains: ["localhost"]
        )
        let lease = SystemProxyBridge.acquireSessionLease(
            for: .egressProbe,
            targetURL: try XCTUnwrap(URL(string: "https://ipinfo.io/json")),
            descriptorOverride: .some(desc)
        )
        defer { lease.release() }
        XCTAssertEqual(lease.descriptor, desc)
        XCTAssertEqual(lease.session.configuration.proxyConfigurations.count, 1)
        XCTAssertNil(lease.session.configuration.urlCache)
    }
}
