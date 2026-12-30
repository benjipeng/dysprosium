import Foundation

/// A profile's portable data. The codec never reads a live view or database.
struct BookmarkFile: Sendable {
    let favoriteFolders: [BrowserFavoriteFolder]
    let bookmarks: [BrowserBookmark]

    private struct BookmarksExportArchive: Codable {
        let format: String
        let version: Int
        let exportedAt: Date
        let folders: [BrowserFavoriteFolder]
        let bookmarks: [BrowserBookmark]
    }

    private struct BookmarksBackupEnvelope: Codable {
        let folders: [BrowserFavoriteFolder]
        let bookmarks: [BrowserBookmark]
    }

    func exportBookmarksNetscapeHTML() -> Data {
        var lines: [String] = [
            "<!DOCTYPE NETSCAPE-Bookmark-file-1>",
            "<!-- This is an automatically generated file. -->",
            "<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">",
            "<TITLE>Bookmarks</TITLE>",
            "<H1>Bookmarks</H1>",
            "<DL><p>"
        ]

        let validFolderIDs = Set(favoriteFolders.map(\.id))
        let foldersByParent: [String?: [BrowserFavoriteFolder]] = Dictionary(grouping: favoriteFolders) { folder in
            if let parentID = folder.parentID, validFolderIDs.contains(parentID) {
                return parentID
            }
            return nil
        }.mapValues { $0.sorted { $0.sortOrder < $1.sortOrder } }

        let bookmarksByFolder: [String?: [BrowserBookmark]] = Dictionary(grouping: bookmarks) { bm in
            if let folderID = bm.folderID, validFolderIDs.contains(folderID) {
                return folderID
            }
            return nil
        }.mapValues { $0.sorted { $0.sortOrder < $1.sortOrder } }

        var visitedFolders: Set<String> = []

        func appendSection(parentID: String?, indentLevel: Int) {
            let indent = String(repeating: "    ", count: indentLevel)
            for bm in bookmarksByFolder[parentID] ?? [] {
                let href = Self.escapeHTMLAttribute(bm.urlString)
                let title = Self.escapeHTMLText(bm.title.isEmpty ? bm.displayHost : bm.title)
                lines.append("\(indent)<DT><A HREF=\"\(href)\">\(title)</A>")
            }
            for folder in foldersByParent[parentID] ?? [] {
                guard !visitedFolders.contains(folder.id) else { continue }
                visitedFolders.insert(folder.id)
                let addDate = Int64(folder.createdAt.timeIntervalSince1970)
                let title = Self.escapeHTMLText(folder.title)
                lines.append("\(indent)<DT><H3 ADD_DATE=\"\(addDate)\">\(title)</H3>")
                lines.append("\(indent)<DL><p>")
                appendSection(parentID: folder.id, indentLevel: indentLevel + 1)
                lines.append("\(indent)</DL><p>")
            }
        }

        appendSection(parentID: nil, indentLevel: 1)
        lines.append("</DL><p>")
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    func exportBookmarksJSON() -> Data {
        let archive = BookmarksExportArchive(
            format: "dysprosium.bookmarks",
            version: 1,
            exportedAt: Date(),
            folders: favoriteFolders,
            bookmarks: bookmarks
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(archive)) ?? Data("{}".utf8)
    }

    fileprivate struct ImportedFolderSpec: Sendable {
        let tempID: String
        let parentTempID: String?
        let title: String
        let sortOrder: Double
        let createdAt: Date
    }

    fileprivate struct ImportedBookmarkSpec: Sendable {
        let title: String
        let urlString: String
        let symbolName: String
        let folderTempID: String?
        let sortOrder: Double
    }

    struct Parsed: Sendable {
        fileprivate let folders: [ImportedFolderSpec]
        fileprivate let bookmarks: [ImportedBookmarkSpec]
    }

    static func parse(_ data: Data) -> Parsed? {
        guard !data.isEmpty, !Task.isCancelled else { return nil }
        // Both the versioned export and the older backup envelope contain these two arrays.
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        for decoder in [isoDecoder, JSONDecoder()] {
            if let envelope = try? decoder.decode(BookmarksBackupEnvelope.self, from: data) {
                return Parsed(
                    folders: envelope.folders.map {
                        ImportedFolderSpec(tempID: $0.id, parentTempID: $0.parentID,
                                           title: $0.title, sortOrder: $0.sortOrder, createdAt: $0.createdAt)
                    },
                    bookmarks: envelope.bookmarks.map(importSpec)
                )
            }
        }
        if let flat = try? JSONDecoder().decode([BrowserBookmark].self, from: data) {
            return Parsed(folders: [], bookmarks: flat.map(importSpec))
        }
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }
        let parsed = parseNetscapeBookmarkHTML(html)
        return parsed.bookmarks.isEmpty ? nil : Parsed(folders: parsed.folders, bookmarks: parsed.bookmarks)
    }

    private static func importSpec(_ item: BrowserBookmark) -> ImportedBookmarkSpec {
        ImportedBookmarkSpec(title: item.title, urlString: item.urlString, symbolName: item.symbolName,
                             folderTempID: item.folderID, sortOrder: item.sortOrder)
    }

    /// Resolve folder references against the destination profile, minting fresh identifiers
    /// for imported folders so a file exported from another profile cannot overwrite it.
    func additions(from parsed: Parsed) throws -> BookmarkFile {
        let importedFolders = parsed.folders
        let importedBookmarks = parsed.bookmarks
        var existingFoldersByKey: [String: String] = [:]
        var existingFolderIDs: Set<String> = Set(favoriteFolders.map(\.id))
        for folder in favoriteFolders {
            let key = "\(folder.parentID ?? "")|\(folder.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
            existingFoldersByKey[key] = folder.id
        }

        // First validate & deduplicate candidate bookmarks so empty/already-imported files don't create unused folders.
        var seenURLKeys = Set(bookmarks.map { BrowserSQLiteStore.normalizeURLKey($0.urlString) })
        var newBookmarks: [ImportedBookmarkSpec] = []
        newBookmarks.reserveCapacity(importedBookmarks.count)

        for item in importedBookmarks {
            try Task.checkCancellation()
            let trimmedURL = item.urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedURL.isEmpty,
                  let parsedURL = URL(string: trimmedURL),
                  let scheme = parsedURL.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https") else {
                continue
            }
            let key = BrowserSQLiteStore.normalizeURLKey(trimmedURL)
            guard !key.isEmpty, !seenURLKeys.contains(key) else { continue }
            seenURLKeys.insert(key)
            newBookmarks.append(
                ImportedBookmarkSpec(
                    title: item.title,
                    urlString: trimmedURL,
                    symbolName: item.symbolName,
                    folderTempID: item.folderTempID,
                    sortOrder: item.sortOrder
                )
            )
        }

        guard !newBookmarks.isEmpty else { return BookmarkFile(favoriteFolders: [], bookmarks: []) }

        // Resolve only folders referenced (directly or as ancestors) by newly imported bookmarks, parents-first.
        let importedFolderByTempID = Dictionary(importedFolders.map { ($0.tempID, $0) }, uniquingKeysWith: { first, _ in first })
        var neededFolderTempIDs: Set<String> = []
        for bm in newBookmarks {
            var cursor = bm.folderTempID
            var depth = 0
            while let fID = cursor, depth < 32, !neededFolderTempIDs.contains(fID) {
                guard let spec = importedFolderByTempID[fID] else { break }
                neededFolderTempIDs.insert(fID)
                cursor = spec.parentTempID
                depth += 1
            }
        }

        var resolvedFolderIDByTempID: [String: String] = [:]
        var foldersToInsert: [BrowserFavoriteFolder] = []
        var nextFolderOrder = (favoriteFolders.map(\.sortOrder).max() ?? 0) + 100.0
        var remaining = importedFolders.filter { neededFolderTempIDs.remove($0.tempID) != nil }
        var progress = true

        while !remaining.isEmpty && progress {
            progress = false
            var deferred: [ImportedFolderSpec] = []
            for spec in remaining {
                let resolvedParentID: String?
                if let parentTemp = spec.parentTempID, importedFolderByTempID[parentTemp] != nil {
                    if let mapped = resolvedFolderIDByTempID[parentTemp] {
                        resolvedParentID = mapped
                    } else {
                        deferred.append(spec)
                        continue
                    }
                } else if let parentTemp = spec.parentTempID, existingFolderIDs.contains(parentTemp) {
                    resolvedParentID = parentTemp
                } else {
                    resolvedParentID = nil
                }

                let cleanTitle = spec.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let effectiveTitle = cleanTitle.isEmpty ? "Imported" : cleanTitle
                let lookupKey = "\(resolvedParentID ?? "")|\(effectiveTitle.lowercased())"
                if let existingID = existingFoldersByKey[lookupKey] {
                    resolvedFolderIDByTempID[spec.tempID] = existingID
                } else {
                    // Always mint a fresh UUID so importing a Dysprosium JSON backup exported from
                    // another profile never collides on `favorite_folders.id` primary key.
                    let created = BrowserFavoriteFolder(
                        id: UUID().uuidString,
                        parentID: resolvedParentID,
                        title: effectiveTitle,
                        sortOrder: nextFolderOrder,
                        createdAt: spec.createdAt
                    )
                    nextFolderOrder += 100.0
                    foldersToInsert.append(created)
                    existingFolderIDs.insert(created.id)
                    existingFoldersByKey[lookupKey] = created.id
                    resolvedFolderIDByTempID[spec.tempID] = created.id
                }
                progress = true
            }
            remaining = deferred
        }

        var nextBookmarkOrder = (bookmarks.map(\.sortOrder).max() ?? 0) + 100.0
        var bookmarksToInsert: [BrowserBookmark] = []
        bookmarksToInsert.reserveCapacity(newBookmarks.count)
        for item in newBookmarks {
            let cleanTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveTitle: String
            if cleanTitle.isEmpty {
                let host = URL(string: item.urlString)?.host() ?? ""
                let normalized = LiveContainerEnvironment.HostNormalizer.normalize(host)
                effectiveTitle = normalized.isEmpty ? item.urlString : normalized
            } else {
                effectiveTitle = cleanTitle
            }

            let targetFolderID: String? = item.folderTempID.flatMap { tempID in
                if let mapped = resolvedFolderIDByTempID[tempID] {
                    return mapped
                }
                return existingFolderIDs.contains(tempID) ? tempID : nil
            }

            let created = BrowserBookmark(
                title: effectiveTitle,
                urlString: item.urlString,
                symbolName: item.symbolName.isEmpty ? "globe" : item.symbolName,
                folderID: targetFolderID,
                sortOrder: nextBookmarkOrder
            )
            nextBookmarkOrder += 100.0
            bookmarksToInsert.append(created)
        }

        return BookmarkFile(favoriteFolders: foldersToInsert, bookmarks: bookmarksToInsert)
    }

    private static func parseNetscapeBookmarkHTML(
        _ html: String
    ) -> (folders: [ImportedFolderSpec], bookmarks: [ImportedBookmarkSpec]) {
        var folders: [ImportedFolderSpec] = []
        var bookmarks: [ImportedBookmarkSpec] = []
        var folderStack: [String?] = [nil]
        var pendingFolderTempID: String?

        var cursor = html.startIndex
        while cursor < html.endIndex {
            if Task.isCancelled { return ([], []) }
            guard let ltIndex = html[cursor...].firstIndex(of: "<") else { break }

            // Skip HTML comments (`<!-- ... -->`)
            if html[ltIndex...].hasPrefix("<!--") {
                if let commentEnd = html.range(of: "-->", range: ltIndex..<html.endIndex) {
                    cursor = commentEnd.upperBound
                    continue
                }
                break
            }

            guard let gtIndex = findTagCloseIndex(in: html, from: html.index(after: ltIndex)) else {
                break
            }

            let rawTag = String(html[html.index(after: ltIndex)..<gtIndex])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let afterTag = html.index(after: gtIndex)

            if rawTag.isEmpty || rawTag.hasPrefix("!") || rawTag.hasPrefix("?") {
                cursor = afterTag
                continue
            }

            let isClosing = rawTag.hasPrefix("/")
            let body = isClosing ? String(rawTag.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines) : rawTag
            let nameEnd = body.firstIndex(where: { $0.isWhitespace || $0 == "/" }) ?? body.endIndex
            let tagName = body[..<nameEnd].lowercased()

            switch (isClosing, tagName) {
            case (false, "dl"):
                if let nextFolder = pendingFolderTempID {
                    folderStack.append(nextFolder)
                    pendingFolderTempID = nil
                } else {
                    folderStack.append(folderStack.last ?? nil)
                }
                cursor = afterTag

            case (true, "dl"):
                if folderStack.count > 1 {
                    folderStack.removeLast()
                }
                pendingFolderTempID = nil
                cursor = afterTag

            case (false, "h3"):
                let (innerText, nextCursor) = extractElementInnerText(
                    in: html,
                    afterOpenTag: afterTag,
                    closingTagName: "h3"
                )
                let decodedTitle = decodeHTMLEntities(stripHTMLTags(innerText))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !decodedTitle.isEmpty {
                    let tempID = UUID().uuidString
                    let parentID = folderStack.last ?? nil
                    folders.append(
                        ImportedFolderSpec(
                            tempID: tempID,
                            parentTempID: parentID,
                            title: decodedTitle,
                            sortOrder: Double(folders.count + 1) * 100.0,
                            createdAt: Date()
                        )
                    )
                    pendingFolderTempID = tempID
                } else {
                    pendingFolderTempID = nil
                }
                cursor = nextCursor

            case (false, "a"):
                // An anchor directly after an `<H3>` without a `<DL>` means that heading had no list.
                pendingFolderTempID = nil
                let attrSlice = String(body[nameEnd...])
                let (innerText, nextCursor) = extractElementInnerText(
                    in: html,
                    afterOpenTag: afterTag,
                    closingTagName: "a"
                )
                if let rawHref = extractHTMLAttribute(named: "href", from: attrSlice) {
                    let decodedHref = decodeHTMLEntities(rawHref)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let decodedTitle = decodeHTMLEntities(stripHTMLTags(innerText))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !decodedHref.isEmpty {
                        bookmarks.append(
                            ImportedBookmarkSpec(
                                title: decodedTitle,
                                urlString: decodedHref,
                                symbolName: "globe",
                                folderTempID: folderStack.last ?? nil,
                                sortOrder: Double(bookmarks.count + 1) * 100.0
                            )
                        )
                    }
                }
                cursor = nextCursor

            default:
                cursor = afterTag
            }
        }

        return (folders, bookmarks)
    }

    private static func findTagCloseIndex(in html: String, from start: String.Index) -> String.Index? {
        var quote: Character?
        var idx = start
        while idx < html.endIndex {
            let ch = html[idx]
            if let q = quote {
                if ch == q { quote = nil }
            } else {
                if ch == "\"" || ch == "'" {
                    quote = ch
                } else if ch == ">" {
                    return idx
                }
            }
            idx = html.index(after: idx)
        }
        return nil
    }

    private static func extractElementInnerText(
        in html: String,
        afterOpenTag: String.Index,
        closingTagName: String
    ) -> (text: String, nextCursor: String.Index) {
        let closeToken = "</\(closingTagName)"
        if let closeRange = html.range(
            of: closeToken,
            options: [.caseInsensitive],
            range: afterOpenTag..<html.endIndex
        ) {
            let text = String(html[afterOpenTag..<closeRange.lowerBound])
            if let closeGT = html[closeRange.upperBound...].firstIndex(of: ">") {
                return (text, html.index(after: closeGT))
            }
            return (text, closeRange.upperBound)
        }
        if let nextTag = html[afterOpenTag...].firstIndex(of: "<") {
            return (String(html[afterOpenTag..<nextTag]), nextTag)
        }
        return (String(html[afterOpenTag...]), html.endIndex)
    }

    private static func extractHTMLAttribute(named targetName: String, from attributes: String) -> String? {
        let targetLower = targetName.lowercased()
        var idx = attributes.startIndex
        while idx < attributes.endIndex {
            while idx < attributes.endIndex && (attributes[idx].isWhitespace || attributes[idx] == "/") {
                idx = attributes.index(after: idx)
            }
            guard idx < attributes.endIndex else { break }

            let nameStart = idx
            while idx < attributes.endIndex,
                  !attributes[idx].isWhitespace,
                  attributes[idx] != "=",
                  attributes[idx] != "/" {
                idx = attributes.index(after: idx)
            }
            let attrName = attributes[nameStart..<idx].lowercased()

            while idx < attributes.endIndex && attributes[idx].isWhitespace {
                idx = attributes.index(after: idx)
            }
            guard idx < attributes.endIndex, attributes[idx] == "=" else {
                continue
            }
            idx = attributes.index(after: idx)
            while idx < attributes.endIndex && attributes[idx].isWhitespace {
                idx = attributes.index(after: idx)
            }
            guard idx < attributes.endIndex else { break }

            let value: String
            let first = attributes[idx]
            if first == "\"" || first == "'" {
                let quote = first
                idx = attributes.index(after: idx)
                let valStart = idx
                while idx < attributes.endIndex && attributes[idx] != quote {
                    idx = attributes.index(after: idx)
                }
                value = String(attributes[valStart..<idx])
                if idx < attributes.endIndex {
                    idx = attributes.index(after: idx)
                }
            } else {
                let valStart = idx
                while idx < attributes.endIndex && !attributes[idx].isWhitespace {
                    idx = attributes.index(after: idx)
                }
                value = String(attributes[valStart..<idx])
            }

            if attrName == targetLower {
                return value
            }
        }
        return nil
    }

    private static func stripHTMLTags(_ input: String) -> String {
        guard input.contains("<") else { return input }
        var out = ""
        out.reserveCapacity(input.count)
        var insideTag = false
        for ch in input {
            if ch == "<" {
                insideTag = true
            } else if ch == ">" {
                insideTag = false
            } else if !insideTag {
                out.append(ch)
            }
        }
        return out
    }

    private static func escapeHTMLText(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count)
        for ch in input {
            switch ch {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            default: out.append(ch)
            }
        }
        return out
    }

    private static func escapeHTMLAttribute(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count)
        for ch in input {
            switch ch {
            case "&": out.append("&amp;")
            case "\"": out.append("&quot;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            default: out.append(ch)
            }
        }
        return out
    }

    private static func decodeHTMLEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var out = ""
        out.reserveCapacity(input.count)
        var idx = input.startIndex
        while idx < input.endIndex {
            if input[idx] == "&",
               let semi = input[idx...].prefix(13).firstIndex(of: ";") {
                let entity = String(input[input.index(after: idx)..<semi])
                if let decoded = decodeSingleHTMLEntity(entity) {
                    out.append(decoded)
                    idx = input.index(after: semi)
                    continue
                }
            }
            out.append(input[idx])
            idx = input.index(after: idx)
        }
        return out
    }

    private static func decodeSingleHTMLEntity(_ entity: String) -> String? {
        switch entity.lowercased() {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return " "
        default:
            if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                if let code = UInt32(entity.dropFirst(2), radix: 16),
                   let scalar = UnicodeScalar(code) {
                    return String(scalar)
                }
            } else if entity.hasPrefix("#") {
                if let code = UInt32(entity.dropFirst(1), radix: 10),
                   let scalar = UnicodeScalar(code) {
                    return String(scalar)
                }
            }
            return nil
        }
    }
}

/// The two indexes are built alongside the rows so the UI can publish one consistent value.
struct BookmarkSnapshot: Sendable {
    let file: BookmarkFile
    let byFolder: [String?: [BrowserBookmark]]
    let byURL: [String: BrowserBookmark]

    init(folders: [BrowserFavoriteFolder] = [], bookmarks: [BrowserBookmark] = []) {
        file = BookmarkFile(favoriteFolders: folders, bookmarks: bookmarks)
        let validFolders = Set(folders.map(\.id))
        var grouped: [String?: [BrowserBookmark]] = [:]
        var urls: [String: BrowserBookmark] = [:]
        urls.reserveCapacity(bookmarks.count)
        for item in bookmarks {
            let parent = item.folderID.flatMap { validFolders.contains($0) ? $0 : nil }
            grouped[parent, default: []].append(item)
            let key = BrowserSQLiteStore.normalizeURLKey(item.urlString)
            if urls[key] == nil { urls[key] = item }
        }
        byFolder = grouped
        byURL = urls
    }
}
