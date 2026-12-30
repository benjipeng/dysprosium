import Foundation
import SQLite3
import XCTest
@testable import Dysprosium

final class BookmarkImportTests: XCTestCase {
    @MainActor
    func testBookmarksNetscapeHTMLAndJSONExportImportRoundTripWithDeduplication() async throws {
        let dirA = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-bm-a-\(UUID().uuidString)", isDirectory: true)
        let dirB = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-bm-b-\(UUID().uuidString)", isDirectory: true)
        let dirC = FileManager.default.temporaryDirectory
            .appendingPathComponent("dysprosium-bm-c-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
            try? FileManager.default.removeItem(at: dirC)
        }

        let source = CleanroomBrowserStore(customStateDirectory: dirA)
        await source.waitForInitialHydration()
        let folder = try XCTUnwrap(source.createFolder(title: "Research"))
        source.addBookmark(title: "WebKit Docs & Notes", urlString: "https://webkit.org/docs", folderID: folder.id)
        source.addBookmark(title: "Swift Evolution", urlString: "https://swift.org/evolution", folderID: nil)

        let htmlData = source.exportBookmarksNetscapeHTML()
        let jsonData = source.exportBookmarksJSON()
        XCTAssertTrue(String(decoding: htmlData, as: UTF8.self).contains("NETSCAPE-Bookmark-file-1"))

        let htmlTarget = CleanroomBrowserStore(customStateDirectory: dirB)
        await htmlTarget.waitForInitialHydration()
        let importedHTML = try await htmlTarget.importBookmarks(from: htmlData)
        XCTAssertGreaterThanOrEqual(importedHTML, 2)
        XCTAssertTrue(htmlTarget.bookmarks.contains { $0.urlString == "https://webkit.org/docs" })
        XCTAssertTrue(htmlTarget.favoriteFolders.contains { $0.title == "Research" })
        // Re-importing same file must deduplicate to 0 new entries
        let duplicateHTML = try await htmlTarget.importBookmarks(from: htmlData)
        XCTAssertEqual(duplicateHTML, 0)

        let jsonTarget = CleanroomBrowserStore(customStateDirectory: dirC)
        await jsonTarget.waitForInitialHydration()
        let importedJSON = try await jsonTarget.importBookmarks(from: jsonData)
        XCTAssertGreaterThanOrEqual(importedJSON, 2)
        let duplicateJSON = try await jsonTarget.importBookmarks(from: jsonData)
        XCTAssertEqual(duplicateJSON, 0)
    }

    @MainActor
    private func withStore(_ body: (CleanroomBrowserStore, URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let previousTheme = DysprosiumThemeStore.shared.selectedPreset
        defer {
            DysprosiumThemeStore.shared.select(previousTheme)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = CleanroomBrowserStore(customStateDirectory: folder)
        await store.waitForInitialHydration()
        try await body(store, folder)
        await store.flushPendingOpenTabsWrites()
    }

    private static let sample = Data("""
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <DL><p><DT><H3>Reading</H3><DL><p>
        <DT><A HREF="https://one.example.test/">First &amp; only</A>
        <DT><A HREF="https://ONE.example.test">Duplicate</A>
        <DT><A HREF="https://two.example.test/doc">Second</A>
        <DT><A HREF="file:///tmp/test">Local</A>
        </DL><p></DL><p>
        """.utf8)

    @MainActor
    func testConcurrentImportsDeduplicateAtCommitAndPublishBothIndexes() async throws {
        try await withStore { store, _ in
            let originalCount = store.bookmarks.count
            async let a = store.importBookmarks(from: Self.sample)
            async let b = store.importBookmarks(from: Self.sample)
            let counts = try await [a, b].sorted()
            XCTAssertEqual(counts, [0, 2])
            XCTAssertEqual(store.bookmarks.count, originalCount + 2)
            let folder = try XCTUnwrap(store.favoriteFolders.first { $0.title == "Reading" })
            XCTAssertEqual(store.bookmarks(inFolder: folder.id).map(\.title), ["First & only", "Second"])
            XCTAssertEqual(store.existingBookmark(for: "https://ONE.example.test")?.folderID, folder.id)
            XCTAssertFalse(store.isBookmarked(urlString: "file:///tmp/test"))
        }
    }

    @MainActor
    func testFilePickerDestinationStaysBoundToTheOriginalProfile() async throws {
        try await withStore { store, _ in
            let start = store.activeProfileID
            let original = store.bookmarks
            let work = try XCTUnwrap(store.createProfile(name: "Work", activate: false))
            let count = try await store.importBookmarks(from: Self.sample, into: work.id)
            XCTAssertEqual(count, 2)
            XCTAssertEqual(store.activeProfileID, start)
            XCTAssertEqual(store.bookmarks, original)
            XCTAssertEqual(store.bookmarkCount(forProfileID: work.id), 2)
            store.switchToProfile(id: work.id)
            XCTAssertTrue(store.isBookmarked(urlString: "https://one.example.test"))
            store.switchToProfile(id: start)
            XCTAssertEqual(store.bookmarks, original)

            // The other host can delete a profile between opening a file and committing it.
            store.sqliteStore.deleteProfile(id: work.id)
            let deleted = try await store.importBookmarks(from: Self.sample, into: work.id)
            XCTAssertEqual(deleted, 0)
            XCTAssertTrue(store.sqliteStore.loadBookmarks(profileID: work.id).isEmpty)
            XCTAssertEqual(store.bookmarks, original)
        }
    }

    @MainActor
    func testCancelledImportDoesNotCreateFoldersOrBookmarks() async throws {
        try await withStore { store, _ in
            let original = store.bookmarks
            let originalFolders = store.favoriteFolders
            let task = Task { @MainActor in try await store.importBookmarks(from: Self.sample) }
            task.cancel()
            do {
                _ = try await task.value
                XCTFail("A cancelled import must stop before commit")
            } catch is CancellationError {}
            XCTAssertEqual(store.bookmarks, original)
            XCTAssertEqual(store.favoriteFolders, originalFolders)
            XCTAssertEqual(store.sqliteStore.loadBookmarks(), original)
        }
    }

    @MainActor
    func testWriteFailureRollsBackBatchAndLeavesBackupIntact() async throws {
        try await withStore { store, directory in
            let original = store.bookmarks
            let folders = store.favoriteFolders
            let backup = directory.appendingPathComponent("favorites_backup.json")
            let originalBackup = try? Data(contentsOf: backup)
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(directory.appendingPathComponent("browser.sqlite3").path, &db), SQLITE_OK)
            defer { sqlite3_close(db) }
            let sql = """
                CREATE TRIGGER audit_reject_second BEFORE INSERT ON favorites
                WHEN NEW.title='Second' BEGIN SELECT RAISE(ABORT, 'test write failure'); END;
                """
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
            do {
                _ = try await store.importBookmarks(from: Self.sample)
                XCTFail("The second insert must fail")
            } catch let error as CocoaError {
                XCTAssertEqual(error.code, .fileWriteUnknown)
            }
            XCTAssertEqual(store.sqliteStore.loadFolders(), folders)
            XCTAssertEqual(store.sqliteStore.loadBookmarks(), original)
            XCTAssertEqual(store.bookmarks, original)
            XCTAssertEqual(try? Data(contentsOf: backup), originalBackup)
        }
    }

    @MainActor
    func testDuplicateInputFolderIDsProduceOneStableFolder() async throws {
        try await withStore { store, _ in
            let f = BrowserFavoriteFolder(id: "repeated", parentID: nil, title: "First", sortOrder: 10)
            let bm = BrowserBookmark(title: "Notes", urlString: "https://docs.example.test", folderID: f.id)
            let data = BookmarkFile(favoriteFolders: [f, f], bookmarks: [bm]).exportBookmarksJSON()
            let count = try await store.importBookmarks(from: data)
            XCTAssertEqual(count, 1)
            let folders = store.favoriteFolders.filter { $0.title == "First" }
            XCTAssertEqual(folders.count, 1)
            XCTAssertNotEqual(folders.first?.id, f.id)
            XCTAssertEqual(store.existingBookmark(for: bm.urlString)?.folderID, folders.first?.id)
        }
    }
}
