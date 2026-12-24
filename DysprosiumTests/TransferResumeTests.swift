import AVFoundation
import Foundation
import XCTest
@testable import Dysprosium

/// Pause/resume coverage for HLS and multi-track transfers. Fixtures are a few KB, served in-process.
@MainActor
final class TransferResumeTests: XCTestCase {
    // MARK: - HLS engine

    func testHLSResumesFromCheckpointAndTruncatesTornSegment() async throws {
        let dest = temporaryFile("ts")
        defer { try? FileManager.default.removeItem(at: dest) }

        let cursor = try await interruptHLS(at: 2, of: 4, destination: dest)
        XCTAssertEqual(cursor.completedSegments, 2)
        XCTAssertEqual(try Data(contentsOf: dest), segment(0) + segment(1))
        XCTAssertEqual(cursor.contiguousByteOffset, Int64((segment(0) + segment(1)).count))

        // A kill mid-write leaves part of segment 2 behind the last checkpoint.
        try append(Data(repeating: 0xEE, count: 100), to: dest)

        serveHLS(segments: 4)
        let final = try await download(to: dest, resume: cursor)
        XCTAssertEqual(StubProtocol.paths(suffix: ".ts"), ["/v/seg2.ts", "/v/seg3.ts"])
        XCTAssertEqual(try Data(contentsOf: dest), (0..<4).map(segment).reduce(Data(), +))
        XCTAssertEqual(final.completedSegments, 4)
        XCTAssertEqual(final.resumeState?.completedSegments, 4)
    }

    func testHLSResumeSurvivesResignedSegmentURLs() async throws {
        let dest = temporaryFile("ts")
        defer { try? FileManager.default.removeItem(at: dest) }
        let cursor = try await interruptHLS(at: 2, of: 4, destination: dest)

        serveHLS(segments: 4, token: "refreshed")
        _ = try await download(to: dest, resume: cursor)
        XCTAssertEqual(StubProtocol.paths(suffix: ".ts"), ["/v/seg2.ts", "/v/seg3.ts"])
        XCTAssertEqual(try Data(contentsOf: dest), (0..<4).map(segment).reduce(Data(), +))
    }

    func testHLSRestartsCleanlyWhenPlaylistOrFileNoLongerMatches() async throws {
        let dest = temporaryFile("ts")
        defer { try? FileManager.default.removeItem(at: dest) }
        let cursor = try await interruptHLS(at: 2, of: 4, destination: dest)

        // Same segment count, different rendition directory.
        serveHLS(segments: 4, directory: "other")
        _ = try await download(to: dest, resume: cursor)
        XCTAssertEqual(StubProtocol.paths(suffix: ".ts").count, 4)
        XCTAssertEqual(try Data(contentsOf: dest), (0..<4).map(segment).reduce(Data(), +))

        // File shorter than the cursor claims.
        try Data(repeating: 0x47, count: 10).write(to: dest)
        serveHLS(segments: 4)
        _ = try await download(to: dest, resume: cursor)
        XCTAssertEqual(StubProtocol.paths(suffix: ".ts").count, 4)
        XCTAssertEqual(try Data(contentsOf: dest), (0..<4).map(segment).reduce(Data(), +))
    }

    func testHLSPrefixFingerprintKeepsIdentityQueriesAndIgnoresSigning() {
        func fingerprint(
            sequence: Int = 0,
            map: String = "init.mp4",
            key: String = "key.php?kid=1",
            names: [String] = ["a.m4s?token=1", "b.m4s?token=1"]
        ) -> String {
            let media = names.map { "#EXTINF:4.0,\n\($0)" }.joined(separator: "\n")
            let text = """
            #EXTM3U
            #EXT-X-MEDIA-SEQUENCE:\(sequence)
            #EXT-X-MAP:URI="\(map)"
            #EXT-X-KEY:METHOD=AES-128,URI="\(key)"
            \(media)
            """
            let playlist = HLSStreamEngine.parseMediaPlaylist(
                manifestText: text,
                baseURL: URL(string: "https://stub.example/v/index.m3u8")!
            )
            var result = HLSPrefixFingerprint(playlist: playlist)
            for item in playlist.segments.prefix(2) { result.append(item) }
            return result.value
        }

        let base = fingerprint()
        XCTAssertEqual(base, fingerprint(
            map: "init.mp4?Signature=9",
            key: "key.php?Expires=9&kid=1",
            names: ["a.m4s?token=9&X-Amz-Date=9", "b.m4s?hdnts=9"]
        ))
        XCTAssertEqual(base, fingerprint(names: ["a.m4s", "b.m4s", "c.m4s"]), "Appending segments keeps the prefix valid")
        XCTAssertNotEqual(base, fingerprint(sequence: 5))
        XCTAssertNotEqual(base, fingerprint(map: "init2.mp4"))
        XCTAssertNotEqual(base, fingerprint(key: "key.php?kid=2"))
        XCTAssertNotEqual(base, fingerprint(names: ["a.m4s", "z.m4s"]))

        let routed = fingerprint(names: ["s.php?id=1&q=hd&token=1", "s.php?id=2&q=hd&token=1"])
        XCTAssertEqual(routed, fingerprint(names: ["s.php?q=hd&id=1&token=2", "s.php?token=2&q=hd&id=2"]))
        XCTAssertNotEqual(routed, fingerprint(names: ["s.php?id=1&q=hd&token=1", "s.php?id=3&q=hd&token=1"]))

        XCTAssertNotEqual(
            fingerprint(names: ["https://cdn.example:8443/a.m4s", "https://cdn.example:8443/b.m4s"]),
            fingerprint(names: ["https://cdn.example:9443/a.m4s", "https://cdn.example:9443/b.m4s"])
        )
    }

    // MARK: - Scheduler

    func testHLSJobPausedMidStreamResumesWithoutRefetchingSegments() async throws {
        let scheduler = makeScheduler(store: nil)
        serveHLS(segments: 4, hangingAt: 2)
        let job = scheduler.enqueue(url: manifestURL, lanes: 1, suggestedTitle: "resume", preloadedManifestText: manifest(4))
        try await waitUntil { StubProtocol.paths(suffix: ".ts").contains("/v/seg2.ts") }

        scheduler.pause(id: job.id)
        serveHLS(segments: 4)
        scheduler.resume(id: job.id)
        try await waitUntil { scheduler.job(for: job.id)?.lifecycle == .failed }

        XCTAssertEqual(StubProtocol.paths(suffix: ".ts"), ["/v/seg2.ts", "/v/seg3.ts"])
        XCTAssertEqual(try staged(job.id, "track-0.ts"), (0..<4).map(segment).reduce(Data(), +))
        await scheduler.removeAsync(id: job.id)
    }

    /// The next segment hangs in both cases, so only the connection update itself can move the job.
    func testResumedHLSReportsItsConnectionBeforeTheNextSegmentArrives() async throws {
        let scheduler = makeScheduler(store: nil)
        serveHLS(segments: 4, hangingAt: 2)
        let job = scheduler.enqueue(url: manifestURL, lanes: 1, suggestedTitle: "connect", preloadedManifestText: manifest(4))
        try await waitUntil { StubProtocol.paths(suffix: ".ts").contains("/v/seg2.ts") }
        scheduler.pause(id: job.id)
        scheduler.resume(id: job.id)
        try await waitUntil {
            scheduler.job(for: job.id)?.lifecycle == .downloading && scheduler.job(for: job.id)?.activeLanes == 1
        }
        XCTAssertEqual(scheduler.job(for: job.id)?.completedSegments, 2)
        await scheduler.removeAsync(id: job.id)

        // Same after a link refresh, which puts the job back into `.resolving`.
        serveExpiringHLS(refreshedDirectory: "v", hangsAfterRefresh: true)
        let refreshed = enqueueExpiringHLS(on: scheduler)
        try await waitUntil {
            StubProtocol.paths(suffix: "seg2.ts").count == 2
                && scheduler.job(for: refreshed.id)?.lifecycle == .downloading
                && scheduler.job(for: refreshed.id)?.activeLanes == 1
        }
        XCTAssertEqual(scheduler.job(for: refreshed.id)?.completedSegments, 2)
        await scheduler.removeAsync(id: refreshed.id)
    }

    func testHLSLinkRefreshKeepsStagedPrefixOnlyWhenPlaylistMatches() async throws {
        let scheduler = makeScheduler(store: nil)
        let everySegment = (0..<4).map(segment).reduce(Data(), +)

        serveExpiringHLS(refreshedDirectory: "v")
        let resigned = enqueueExpiringHLS(on: scheduler)
        try await waitUntil { scheduler.job(for: resigned.id)?.lifecycle == .failed }
        XCTAssertEqual(
            StubProtocol.paths(suffix: ".ts"),
            ["/v/seg0.ts", "/v/seg1.ts", "/v/seg2.ts", "/v/seg2.ts", "/v/seg3.ts"]
        )
        XCTAssertEqual(try staged(resigned.id, "track-0.ts"), everySegment)
        await scheduler.removeAsync(id: resigned.id)

        serveExpiringHLS(refreshedDirectory: "other")
        let replaced = enqueueExpiringHLS(on: scheduler)
        try await waitUntil { scheduler.job(for: replaced.id)?.lifecycle == .failed }
        XCTAssertEqual(
            StubProtocol.paths(suffix: ".ts"),
            ["/v/seg0.ts", "/v/seg1.ts", "/v/seg2.ts", "/other/seg0.ts", "/other/seg1.ts", "/other/seg2.ts", "/other/seg3.ts"]
        )
        XCTAssertEqual(try staged(replaced.id, "track-0.ts"), everySegment)
        await scheduler.removeAsync(id: replaced.id)
    }

    func testFailedJobKeepsItsStagingForRetry() async throws {
        let scheduler = makeScheduler(store: nil)
        let job = try await failHLSAfterTwoSegments(on: scheduler)
        XCTAssertEqual(job.trackResumeState(at: 0)?.hls?.completedSegments, 2)
        XCTAssertEqual(job.completedSegments, 2)
        XCTAssertEqual(job.downloadedBytes, Int64((segment(0) + segment(1)).count))
        XCTAssertTrue(scheduler.resumableTransferIDs.contains(job.id))

        serveHLS(segments: 4)
        scheduler.resume(id: job.id)
        try await waitUntil { scheduler.job(for: job.id)?.lifecycle == .failed }
        XCTAssertEqual(StubProtocol.paths(suffix: ".ts"), ["/v/seg2.ts", "/v/seg3.ts"])
        // This time the remux rejected the fixture, so nothing is worth keeping.
        XCTAssertFalse(scheduler.resumableTransferIDs.contains(job.id))
        await scheduler.removeAsync(id: job.id)
    }

    func testMuxFailureKeepsCursorsOnlyForDiskFullAndPause() async throws {
        let scheduler = makeScheduler(store: nil)
        let job = try await failHLSAfterTwoSegments(on: scheduler)
        let output = temporaryFile("mp4")
        defer { try? FileManager.default.removeItem(at: output) }

        let diskFull = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.diskFull.rawValue)
        let nested = NSError(domain: "wrapper", code: 1, userInfo: [NSMultipleUnderlyingErrorsKey: [diskFull]])
        let spaceErrors: [NativeMP4Remuxer.RemuxError] = [
            .assetWriterFailed("full", underlying: diskFull),
            .assetWriterInitializationFailed("full", underlying: nested)
        ]
        for spaceError in spaceErrors {
            do {
                try await scheduler.postProcessStagedTracks(for: job.id, output: output) { throw spaceError }
                XCTFail("The step's error must propagate")
            } catch {}
            XCTAssertNotNil(scheduler.job(for: job.id)?.trackResumeStates)
        }

        // A pause that lands while the step is finishing must not let its output through.
        let paused = Task {
            try await scheduler.postProcessStagedTracks(for: job.id, output: output) {
                try Data([1]).write(to: output)
                while !Task.isCancelled { await Task.yield() }
            }
        }
        try await waitUntil { FileManager.default.fileExists(atPath: output.path) }
        paused.cancel()
        let result = await paused.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertNotNil(scheduler.job(for: job.id)?.trackResumeStates)

        do {
            try await scheduler.postProcessStagedTracks(for: job.id, output: output) {
                throw NativeMP4Remuxer.RemuxError.assetWriterFailed("bad sample")
            }
            XCTFail("The step's error must propagate")
        } catch {}
        XCTAssertNil(scheduler.job(for: job.id)?.trackResumeStates)
        await scheduler.removeAsync(id: job.id)
    }

    func testFragmentedMP4StreamPublishesItsStagedTrack() async throws {
        let scheduler = makeScheduler(store: nil)
        let initBox = Data([0, 0, 0, 16]) + Data("ftypisom".utf8) + Data(count: 4)
        let bodies = ["/v/init.mp4": initBox, "/v/a.m4s": segment(0), "/v/b.m4s": segment(1)]
        StubProtocol.serve { request in
            .init(status: 200, headers: [:], body: bodies[request.url!.path] ?? Data())
        }
        let playlist = "#EXTM3U\n#EXT-X-MAP:URI=\"/v/init.mp4\"\n#EXTINF:4.0,\n/v/a.m4s\n#EXTINF:4.0,\n/v/b.m4s\n#EXT-X-ENDLIST"
        let job = scheduler.enqueue(
            url: manifestURL,
            lanes: 1,
            suggestedTitle: "dys-resume-\(UUID().uuidString)",
            preloadedManifestText: playlist
        )
        try await waitUntil { scheduler.job(for: job.id)?.lifecycle == .completed }
        let finished = try XCTUnwrap(scheduler.job(for: job.id))
        let file = try XCTUnwrap(scheduler.vaultFileURL(for: finished))
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try Data(contentsOf: file), initBox + segment(0) + segment(1))
        await scheduler.removeAsync(id: job.id)
    }

    func testCancelledRemuxWritesNothing() async throws {
        let source = temporaryFile("ts"), output = temporaryFile("mp4")
        defer { try? FileManager.default.removeItem(at: source) }
        try segment(0).write(to: source)
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            try await NativeMP4Remuxer.remuxMPEGTS(from: source, to: output)
        }
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testMultiTrackPauseDuringTrackZeroResumesItsOwnSlices() async throws {
        let scheduler = makeScheduler(store: nil)
        let video = payload(4096, seed: 1), audio = payload(1024, seed: 2)
        serveRanges(video: video, audio: audio, stallVideoAt: 1500)
        let job = enqueuePair(on: scheduler, video: video, audio: audio)
        try await waitUntil { StubProtocol.ranges(path: "/video.mp4").contains("bytes=1500-4095") }

        // Resume straight away: the new run has to wait for the paused one to let go of the file.
        scheduler.pause(id: job.id)
        serveRanges(video: video, audio: audio)
        scheduler.resume(id: job.id)
        try await waitUntil { scheduler.job(for: job.id)?.lifecycle == .failed }

        XCTAssertEqual(StubProtocol.ranges(path: "/video.mp4"), ["bytes=1500-4095"])
        XCTAssertEqual(StubProtocol.header("If-Range", path: "/video.mp4"), "\"video-v1\"")
        XCTAssertEqual(StubProtocol.ranges(path: "/audio.m4a"), ["bytes=0-1023"])
        XCTAssertEqual(try staged(job.id, "track-0.mp4"), video)
        XCTAssertEqual(try staged(job.id, "track-1.m4a"), audio)
        // The fixtures are not real media, so the mux fails and Retry must start clean.
        XCTAssertNil(scheduler.job(for: job.id)?.trackResumeStates)
        await scheduler.removeAsync(id: job.id)
    }

    func testMultiTrackPauseDuringTrackOneSurvivesRelaunch() async throws {
        let dbURL = temporaryFile("sqlite3")
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: dbURL.path + suffix)
            }
        }
        let store = try TransferStore(databaseURL: dbURL)
        let first = makeScheduler(store: store)
        let video = payload(2048, seed: 3), audio = payload(4096, seed: 4)
        serveRanges(video: video, audio: audio, stallAudioAt: 700)
        let job = enqueuePair(on: first, video: video, audio: audio)
        try await waitUntil { StubProtocol.ranges(path: "/audio.m4a").contains("bytes=700-4095") }
        first.pause(id: job.id)
        try await waitUntil {
            first.job(for: job.id)?.trackResumeState(at: 1)?.slices.first?.currentOffset == 700
        }
        XCTAssertEqual(first.job(for: job.id)?.trackResumeState(at: 0)?.isComplete, true)
        XCTAssertEqual(first.job(for: job.id)?.trackResumeState(at: 0)?.byteCount, 2048)
        XCTAssertEqual(first.job(for: job.id)?.downloadedBytes, 2048 + 700)
        try await waitUntil {
            await store.loadAllJobs().first?.trackResumeState(at: 1)?.slices.first?.currentOffset == 700
        }

        serveRanges(video: video, audio: audio)
        let relaunched = makeScheduler(store: try TransferStore(databaseURL: dbURL))
        try await waitUntil { relaunched.job(for: job.id)?.lifecycle == .paused }
        relaunched.resume(id: job.id)
        try await waitUntil { relaunched.job(for: job.id)?.lifecycle == .failed }

        XCTAssertEqual(StubProtocol.ranges(path: "/video.mp4"), [], "A finished track must not be fetched again")
        XCTAssertEqual(StubProtocol.ranges(path: "/audio.m4a"), ["bytes=700-4095"])
        XCTAssertEqual(StubProtocol.header("If-Range", path: "/audio.m4a"), "\"audio-v1\"")
        XCTAssertEqual(try staged(job.id, "track-0.mp4"), video)
        XCTAssertEqual(try staged(job.id, "track-1.m4a"), audio)
        await relaunched.removeAsync(id: job.id)
    }

    // MARK: - Models and remuxer configuration

    func testRecordsFromEarlierBuildsDecodeWithoutResumeStates() throws {
        var job = TransferJob(sourceURL: URL(string: "https://stub.example/a.m3u8")!, kind: .hlsStream, lifecycle: .paused)
        job.recordTrackResumeState(TrackResumeState(
            trackIndex: 0,
            hls: HLSResumeState(completedSegments: 3, contiguousByteOffset: 564, prefixFingerprint: "abc")
        ))
        let encoded = try JSONEncoder().encode(job)
        XCTAssertEqual(try JSONDecoder().decode(TransferJob.self, from: encoded).trackResumeStates, job.trackResumeStates)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNotNil(object.removeValue(forKey: "trackResumeStates"))
        let legacy = try JSONDecoder().decode(TransferJob.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(legacy.trackResumeStates)
        XCTAssertEqual(legacy.id, job.id)
    }

    func testTrackResumeStateRejectsFilesItDoesNotDescribe() {
        let done = TrackResumeState(trackIndex: 0, isComplete: true, byteCount: 100)
        XCTAssertTrue(done.matchesStagedFile(ofSize: 100))
        XCTAssertFalse(done.matchesStagedFile(ofSize: 99))
        XCTAssertFalse(done.matchesStagedFile(ofSize: nil))

        let slice = ByteRangeSlice(id: 0, startOffset: 0, currentOffset: 40, endOffset: 99)
        XCTAssertTrue(TrackResumeState(trackIndex: 0, byteCount: 100, slices: [slice]).matchesStagedFile(ofSize: 100))
        XCTAssertFalse(TrackResumeState(trackIndex: 0, byteCount: 120, slices: [slice]).matchesStagedFile(ofSize: 120))

        var job = TransferJob(sourceURL: URL(string: "https://stub.example/a")!)
        job.recordTrackResumeState(done)
        job.recordTrackResumeState(TrackResumeState(trackIndex: 0, byteCount: 100, slices: [slice]))
        XCTAssertEqual(job.trackResumeState(at: 0), done, "A late partial update must not reopen a finished track")
    }

    /// Checks configuration only: nothing is written or encoded.
    func testRemuxersLeaveFaststartOff() throws {
        let writer = try NativeMP4Remuxer.makeWriter(outputURL: temporaryFile("mp4"))
        XCTAssertFalse(writer.shouldOptimizeForNetworkUse)
        let exporter = try XCTUnwrap(FFmpegMuxActor.makePassthroughExporter(for: AVMutableComposition()))
        XCTAssertFalse(exporter.shouldOptimizeForNetworkUse)
    }

    // MARK: - Fixtures

    private let manifestURL = URL(string: "https://stub.example/v/index.m3u8")!

    private func temporaryFile(_ ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("dys-resume-\(UUID().uuidString).\(ext)")
    }

    private func append(_ data: Data, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    private func payload(_ count: Int, seed: UInt8) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31) ^ seed })
    }

    /// Transport-stream-shaped bytes whose length and filler differ per segment.
    private func segment(_ index: Int) -> Data {
        var data = Data(repeating: UInt8(index + 1), count: 188 * (3 + index))
        for offset in stride(from: 0, to: data.count, by: 188) { data[offset] = 0x47 }
        return data
    }

    private func manifest(_ count: Int, directory: String = "v", token: String = "first") -> String {
        let media = (0..<count).map { "#EXTINF:4.0,\n/\(directory)/seg\($0).ts?token=\(token)" }
        return "#EXTM3U\n#EXT-X-TARGETDURATION:4\n" + media.joined(separator: "\n") + "\n#EXT-X-ENDLIST"
    }

    private func serveHLS(segments: Int, directory: String = "v", token: String = "first", hangingAt stall: Int? = nil) {
        let playlist = Data(manifest(segments, directory: directory, token: token).utf8)
        let bodies = Dictionary(uniqueKeysWithValues: (0..<segments).map { ("/\(directory)/seg\($0).ts", segment($0)) })
        let stalled = stall.map { "/\(directory)/seg\($0).ts" }
        StubProtocol.serve { request in
            let path = request.url!.path
            if path == stalled { return nil }
            if path.hasSuffix(".m3u8") { return .init(status: 200, headers: [:], body: playlist) }
            return bodies[path].map { .init(status: 200, headers: [:], body: $0) } ?? .init(status: 404, headers: [:], body: Data())
        }
    }

    /// Refuses segment 2 with 403 until the playlist has been refetched, like a signed link running out.
    private func serveExpiringHLS(refreshedDirectory: String, hangsAfterRefresh: Bool = false) {
        let playlist = Data(manifest(4, directory: refreshedDirectory, token: "refreshed").utf8)
        let bodies = Dictionary(uniqueKeysWithValues: (0..<4).map { ("seg\($0).ts", segment($0)) })
        StubProtocol.serve { request in
            let url = request.url!
            if url.path.hasSuffix(".m3u8") { return .init(status: 200, headers: [:], body: playlist) }
            if url.lastPathComponent == "seg2.ts" {
                if url.query == "token=first" { return .init(status: 403, headers: [:], body: Data()) }
                if hangsAfterRefresh { return nil }
            }
            return .init(status: 200, headers: [:], body: bodies[url.lastPathComponent] ?? Data())
        }
    }

    private func enqueueExpiringHLS(on scheduler: TransferScheduler) -> TransferJob {
        scheduler.enqueue(
            url: manifestURL,
            sourcePageURL: URL(string: "https://stub.example/page/refreshed.m3u8")!,
            lanes: 1,
            suggestedTitle: "expiring",
            preloadedManifestText: manifest(4)
        )
    }

    /// Segments 2 and 3 answer 404, so the job fails for good with a two-segment prefix staged.
    private func failHLSAfterTwoSegments(on scheduler: TransferScheduler) async throws -> TransferJob {
        serveHLS(segments: 2)
        let job = scheduler.enqueue(url: manifestURL, lanes: 1, suggestedTitle: "failed", preloadedManifestText: manifest(4))
        try await waitUntil { scheduler.job(for: job.id)?.lifecycle == .failed }
        return try XCTUnwrap(scheduler.job(for: job.id))
    }

    /// Serves byte ranges. A stalled track answers its first request only up to the stall offset, then hangs.
    private func serveRanges(video: Data, audio: Data, stallVideoAt: Int? = nil, stallAudioAt: Int? = nil) {
        StubProtocol.serve { request in
            let isVideo = request.url!.path == "/video.mp4"
            let body = isVideo ? video : audio
            let stall = isVideo ? stallVideoAt : stallAudioAt
            let bounds = (request.value(forHTTPHeaderField: "Range") ?? "")
                .replacingOccurrences(of: "bytes=", with: "").split(separator: "-").compactMap { Int($0) }
            guard bounds.count == 2 else { return .init(status: 416, headers: [:], body: Data()) }
            if let stall, bounds[0] >= stall { return nil }
            let end = min(bounds[1] + 1, stall ?? .max)
            return .init(
                status: 206,
                headers: [
                    "Content-Range": "bytes \(bounds[0])-\(bounds[1])/\(body.count)",
                    "ETag": isVideo ? "\"video-v1\"" : "\"audio-v1\""
                ],
                body: body.subdata(in: bounds[0]..<end)
            )
        }
    }

    private func download(
        to dest: URL,
        resume: HLSResumeState?,
        onProgress: @escaping @Sendable (HLSProgressUpdate) -> Void = { _ in }
    ) async throws -> HLSProgressUpdate {
        try await HLSStreamEngine(session: StubProtocol.session()).downloadPlaylist(
            manifestURL: manifestURL,
            destinationURL: dest,
            concurrency: 1,
            resumeState: resume,
            onProgress: onProgress
        )
    }

    /// Cancels a download while segment `stall` is in flight and returns the cursor the engine reported.
    private func interruptHLS(at stall: Int, of total: Int, destination: URL) async throws -> HLSResumeState {
        serveHLS(segments: total, hangingAt: stall)
        let latest = LatestCursor()
        let task = Task { try await download(to: destination, resume: nil) { latest.value = $0.resumeState } }
        try await waitUntil { StubProtocol.paths(suffix: ".ts").contains("/v/seg\(stall).ts") }
        task.cancel()
        _ = await task.result
        return try XCTUnwrap(latest.value)
    }

    private func makeScheduler(store: TransferStore?) -> TransferScheduler {
        TransferScheduler(
            store: store,
            rangeEngine: RangeTransferEngine(session: StubProtocol.session()),
            hlsEngine: HLSStreamEngine(session: StubProtocol.session())
        )
    }

    private func enqueuePair(on scheduler: TransferScheduler, video: Data, audio: Data) -> TransferJob {
        scheduler.enqueue(
            url: URL(string: "https://stub.example/video.mp4")!,
            pairedAudioURL: URL(string: "https://stub.example/audio.m4a")!,
            pairedAudioBytes: Int64(audio.count),
            expectedTotalBytes: Int64(video.count + audio.count),
            lanes: 1,
            suggestedTitle: "pair"
        )
    }

    private func staged(_ id: UUID, _ name: String) throws -> Data {
        try Data(contentsOf: LiveContainerEnvironment.stagingDirectory
            .appendingPathComponent(id.uuidString, isDirectory: true)
            .appendingPathComponent(name))
    }

    private func waitUntil(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @MainActor () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
        throw CancellationError()
    }
}

private final class LatestCursor: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: HLSResumeState?
    var value: HLSResumeState? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// In-process HTTP stub. A handler that returns `nil` leaves the request hanging until it is cancelled.
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Response {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) -> Response?)?
    nonisolated(unsafe) private static var requests: [URLRequest] = []

    /// Installs a handler and clears the request log.
    static func serve(_ newHandler: @escaping @Sendable (URLRequest) -> Response?) {
        lock.withLock { handler = newHandler; requests = [] }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func paths(suffix: String) -> [String] {
        lock.withLock { requests.compactMap { $0.url?.path }.filter { $0.hasSuffix(suffix) } }
    }

    static func ranges(path: String) -> [String] {
        lock.withLock { requests.filter { $0.url?.path == path }.compactMap { $0.value(forHTTPHeaderField: "Range") } }
    }

    static func header(_ name: String, path: String) -> String? {
        lock.withLock { requests.last { $0.url?.path == path }?.value(forHTTPHeaderField: name) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let request = self.request
        let handler = Self.lock.withLock {
            Self.requests.append(request)
            return Self.handler
        }
        guard let response = handler?(request) else { return }
        let http = HTTPURLResponse(
            url: request.url!,
            statusCode: response.status,
            httpVersion: "HTTP/1.1",
            headerFields: response.headers
        )!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
