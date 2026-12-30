import Foundation
import XCTest
@testable import Dysprosium

final class DownloadInventoryTests: XCTestCase {
    private let directory = URL(fileURLWithPath: "/tmp/dy-inventory-test", isDirectory: true)

    private func file(_ name: String, bytes: Int64 = 20, modified: TimeInterval = 0) -> LiveContainerEnvironment.DownloadedVaultItem {
        .init(fileURL: directory.appendingPathComponent(name, isDirectory: false),
              filename: name, byteSize: bytes, modifiedAt: Date(timeIntervalSince1970: modified))
    }

    private func job(_ path: String?, completed: TimeInterval = 0) -> TransferJob {
        TransferJob(sourceURL: URL(string: "https://example.test/file")!, title: "Original",
                    lifecycle: .completed, downloadedBytes: 42, destinationRelativePath: path,
                    completedAt: Date(timeIntervalSince1970: completed))
    }

    func testLargeScannedLibraryNeverProbesMatchedFiles() {
        let files = (0..<500).map { file("item-\($0).pdf") }
        let jobs = files.reversed().map { job($0.filename) }
        let inventory = DownloadInventory(files: files, completedJobs: jobs) { path in
            XCTFail("Re-probed scanned file \(path)")
            return nil
        }
        XCTAssertEqual(inventory.entries.count, files.count)
        XCTAssertEqual(inventory.totalBytes, 10_000)
        XCTAssertTrue(inventory.history.isEmpty)
        let ids = Dictionary(uniqueKeysWithValues: jobs.map { ($0.destinationRelativePath!, $0.id) })
        for entry in inventory.entries {
            XCTAssertEqual(entry.trackedJobID, ids[entry.filename])
        }
    }

    func testFileHistoryAndLegacyFallbackStayDistinct() throws {
        let local = file("today.mov", bytes: 0, modified: 10)
        let unmanaged = file("external.txt", modified: 20)
        let localJob = job(local.filename)
        let legacy = job("old.mp4")
        let moved = job("missing.txt", completed: 5)
        let noPath = job(nil, completed: 20)
        var probes: [String] = []
        var inventory = DownloadInventory(
            files: [local, unmanaged], completedJobs: [localJob, legacy, moved, noPath], availableBytes: 123
        ) { name in
            probes.append(name)
            return name == "old.mp4" ? directory.appendingPathComponent(name) : nil
        }
        XCTAssertEqual(probes, ["old.mp4", "missing.txt"])
        XCTAssertEqual(inventory.history.map(\.id), [noPath.id, moved.id])
        XCTAssertEqual(inventory.entries.count, 3)
        XCTAssertEqual(inventory.totalBytes, 104)
        XCTAssertEqual(inventory.availableBytes, 123)
        let oldFile = try XCTUnwrap(inventory.entries.first { $0.trackedJobID == legacy.id })
        XCTAssertEqual(oldFile.displayTitle, "Original")
        XCTAssertTrue(oldFile.supportsNativeAVPlayback)
        XCTAssertTrue(oldFile.supportsVideoThumbnail)
        XCTAssertNil(try XCTUnwrap(inventory.entries.first { $0.id == unmanaged.id }).trackedJobID)
        XCTAssertEqual(inventory.entries.first { $0.trackedJobID == localJob.id }?.byteSize, 42)
        inventory.removeFile(id: local.id)
        inventory.removeFile(id: local.id)
        XCTAssertEqual(inventory.totalBytes, 62)
        XCTAssertEqual(inventory.entries.count, 2)
    }

    func testRelativePathAliasAndReusedDestinationsProduceOneRowPerFile() {
        let item = file("clip.mp4")
        let alias = job("nested/../clip.mp4")
        let repeated = job("clip.mp4")
        let inventory = DownloadInventory(files: [item], completedJobs: [alias, repeated, job("clip.mp4")]) { name in
            self.directory.appendingPathComponent(name, isDirectory: false)
        }
        XCTAssertEqual(inventory.entries.map(\.trackedJobID), [alias.id])
        XCTAssertTrue(inventory.history.isEmpty)
        XCTAssertEqual(inventory.totalBytes, 20)
    }

    @MainActor
    func testBulkHistoryClearKeepsLocalFilesAndNonCompletedJobs() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = LiveContainerEnvironment.activeCustomDownloadsURL
        let originalLabel = LiveContainerEnvironment.displayDownloadsPath
        LiveContainerEnvironment.setActiveCustomDownloadsFolder(url: folder, displayBreadcrumb: "Test")
        defer {
            LiveContainerEnvironment.setActiveCustomDownloadsFolder(url: original, displayBreadcrumb: original == nil ? nil : originalLabel)
            try? fm.removeItem(at: folder)
        }
        let present = job("saved.txt")
        let removed = job("\(UUID().uuidString).txt")
        var paused = job(nil)
        paused.lifecycle = .paused
        let saved = folder.appendingPathComponent("saved.txt")
        try Data("keep".utf8).write(to: saved)
        let store = try TransferStore(databaseURL: folder.appendingPathComponent("history.sqlite"))
        for record in [present, removed, paused, job(nil)] { await store.upsert(record) }

        let scheduler = TransferScheduler(store: store)
        let deadline = ContinuousClock.now + .seconds(3)
        while scheduler.jobs.count != 4 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(scheduler.jobs.count, 4)
        await scheduler.clearDownloadHistory(onlyOffDevice: true)
        let remaining = await store.loadAllJobs()
        XCTAssertEqual(Set(remaining.map(\.id)), [present.id, paused.id])
        XCTAssertEqual(scheduler.completedJobCount, 1)
        await scheduler.clearDownloadHistory()
        let final = await store.loadAllJobs()
        XCTAssertEqual(final.map(\.id), [paused.id])
        XCTAssertEqual(scheduler.jobs.map(\.id), [paused.id])
        XCTAssertEqual(try Data(contentsOf: saved), Data("keep".utf8))
    }
}
