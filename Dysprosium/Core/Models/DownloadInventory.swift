import Foundation

/// Merged representation of a saved file in `Downloads/` combining live filesystem attributes
/// with optional `TransferScheduler` provenance metadata.
struct MergedVaultEntry: Identifiable, Hashable, Sendable {
    let id: String
    let fileURL: URL
    let filename: String
    let displayTitle: String
    let subtitle: String
    let sourceDomain: String?
    let byteSize: Int64
    let modifiedAt: Date
    let mediaKind: LiveContainerEnvironment.DownloadedVaultItem.MediaKind
    let supportsVideoThumbnail: Bool
    let supportsNativeAVPlayback: Bool
    let trackedJobID: UUID?
}

/// A single scan supplies the file list, storage summary, inspector, and off-device history.
/// Work here runs away from the main actor and never depends on transfer progress.
struct DownloadInventory: Sendable {
    private(set) var entries: [MergedVaultEntry] = []
    private(set) var history: [TransferJob] = []
    private(set) var totalBytes: Int64 = 0
    let availableBytes: Int64?

    init(
        files: [LiveContainerEnvironment.DownloadedVaultItem] = [],
        completedJobs: [TransferJob] = [],
        availableBytes: Int64? = nil,
        resolveMissing: (String) -> URL? = TransferScheduler.resolveVaultFile
    ) {
        self.availableBytes = availableBytes
        let byName = Dictionary(files.lazy.map { ($0.filename, $0.id) }, uniquingKeysWith: { first, _ in first })
        lazy var byPath = Dictionary(
            files.lazy.map { ($0.fileURL.standardizedFileURL.path, $0.id) },
            uniquingKeysWith: { first, _ in first }
        )
        var tracked: [String: TransferJob] = [:]
        var fallbackIDs = Set<String>()

        // The scan already proves the files exist. Only probe records absent from that
        // scan, including older relative paths and the pre-Downloads Vault directory.
        for job in completedJobs {
            guard !Task.isCancelled else { return }
            guard let relative = job.destinationRelativePath, !relative.isEmpty else {
                history.append(job)
                continue
            }
            if let id = byName[relative] {
                if tracked[id] == nil { tracked[id] = job }
                continue
            }
            guard let url = resolveMissing(relative) else {
                history.append(job)
                continue
            }
            let path = url.standardizedFileURL.path
            if let id = byPath[path] {
                if tracked[id] == nil { tracked[id] = job }
            } else if fallbackIDs.insert(path).inserted {
                let item = LiveContainerEnvironment.DownloadedVaultItem(
                    fileURL: url, filename: url.lastPathComponent,
                    byteSize: job.downloadedBytes, modifiedAt: job.updatedAt
                )
                append(item, job: job, title: job.title)
            }
        }

        for item in files {
            guard !Task.isCancelled else { return }
            append(item, job: tracked[item.id], title: item.filename)
        }
        entries.sort { $0.modifiedAt > $1.modifiedAt }
        history.sort { ($0.effectiveCompletedAt ?? $0.updatedAt) > ($1.effectiveCompletedAt ?? $1.updatedAt) }
    }

    private mutating func append(
        _ item: LiveContainerEnvironment.DownloadedVaultItem,
        job: TransferJob?,
        title: String
    ) {
        let bytes = item.byteSize > 0 ? item.byteSize : job?.downloadedBytes ?? item.byteSize
        let ext = item.fileURL.pathExtension.uppercased()
        let detail = job?.siteDomain ?? (ext.isEmpty ? item.mediaKind.localizedTitle : ext)
        entries.append(MergedVaultEntry(
            id: item.id,
            fileURL: item.fileURL,
            filename: item.filename,
            displayTitle: title,
            subtitle: "\(DysprosiumFormatters.bytes(bytes)) · \(detail)",
            sourceDomain: job?.siteDomain,
            byteSize: bytes,
            modifiedAt: item.modifiedAt,
            mediaKind: item.mediaKind,
            supportsVideoThumbnail: item.supportsVideoThumbnail,
            supportsNativeAVPlayback: item.supportsNativeAVPlayback,
            trackedJobID: job?.id
        ))
        totalBytes += max(0, bytes)
    }

    mutating func removeFile(id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        totalBytes -= max(0, entries.remove(at: index).byteSize)
    }
}
