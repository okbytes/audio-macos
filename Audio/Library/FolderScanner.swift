import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Finds playable audio files under a folder, reads their tags off the main actor, and performs
/// validated coordinated downloads and Trash moves.
nonisolated enum FolderScanner {
    struct File: Sendable {
        let url: URL
        let id: String
        let folder: String?
        let isDownloaded: Bool
        let fileID: UInt64?
        let fileSize: Int64?
        let modificationDate: Date?

        /// A track's file as it is now, for one that has just been downloaded.
        static func downloaded(_ track: Track) -> File {
            let values = try? FolderScanner.freshValues(
                at: track.url,
                keys: [.fileIdentifierKey, .fileSizeKey, .contentModificationDateKey]
            )
            return File(
                url: track.url,
                id: track.id,
                folder: track.folder,
                isDownloaded: true,
                fileID: values?.fileIdentifier,
                fileSize: values?.fileSize.map(Int64.init),
                modificationDate: values?.contentModificationDate
            )
        }
    }

    struct Listing: Sendable {
        let tracks: [Track]
        let folderIDs: [String: UInt64]
    }

    /// File types that are audio and that AVFoundation can open: MP3, AAC, ALAC, WAV, AIFF, CAF,
    /// FLAC and the rest of what Apple's tools export.
    static let playableTypes: [UTType] = AVURLAsset.audiovisualContentTypes.filter {
        $0.conforms(to: .audio) && !$0.conforms(to: .playlist) && $0 != .appleProtectedMPEG4Audio
    }

    /// Project bundles that may contain internal audio files even when their UTI isn't registered
    /// as a package.
    private static let skippedPackageExtensions: Set<String> = ["band", "logicx"]

    /// Tags are read a few files at a time so large folders don't open hundreds of files at once.
    private static let concurrentReads = 6

    /// Scans `folder` off the main actor. Unchanged entries present in `existing` reuse their
    /// previously parsed tags instead of reopening AVURLAsset.
    @concurrent static func scan(_ folder: URL, reusing existing: [Track.ID: Track] = [:]) async throws -> Listing {
        let scanned = try listFiles(in: folder)
        let files = scanned.files
        let tracks = await withTaskGroup(of: Track.self) { group in
            var remaining = files.makeIterator()
            for _ in 0..<concurrentReads {
                guard let file = remaining.next() else { break }
                let cached = reusableTrack(for: file, in: existing)
                group.addTask {
                    if let cached { return cached }
                    return await track(for: file)
                }
            }
            var tracks: [Track] = []
            tracks.reserveCapacity(files.count)
            for await finished in group {
                tracks.append(finished)
                if let file = remaining.next() {
                    let cached = reusableTrack(for: file, in: existing)
                    group.addTask {
                        if let cached { return cached }
                        return await track(for: file)
                    }
                }
            }
            return tracks
        }
        return Listing(tracks: tracks.sorted(by: inFileOrder), folderIDs: scanned.folderIDs)
    }

    /// Returns a previously parsed `Track` when path, file identity, size, modification date and
    /// download state all match, avoiding redundant AVFoundation tag reads on FSEvents rescans.
    static func reusableTrack(for file: File, in existing: [Track.ID: Track]) -> Track? {
        guard let prior = existing[file.id],
            prior.isDownloaded == file.isDownloaded,
            prior.url.standardizedFileURL == file.url.standardizedFileURL
        else { return nil }
        if !file.isDownloaded {
            return prior
        }
        guard let fileID = file.fileID, prior.fileID == fileID,
            prior.fileSize == file.fileSize,
            prior.modificationDate == file.modificationDate
        else { return nil }
        return prior
    }

    /// Natural file-path order, folder by folder, comparing numbers as numbers (2 before 10).
    private static func inFileOrder(_ lhs: Track, _ rhs: Track) -> Bool {
        let left = lhs.id.split(separator: "/")
        let right = rhs.id.split(separator: "/")
        for (leftName, rightName) in zip(left, right) {
            switch leftName.localizedStandardCompare(rightName) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: continue
            }
        }
        return left.count != right.count ? left.count < right.count : lhs.id < rhs.id
    }

    static func track(for file: File) async -> Track {
        var title: String?
        var artist: String?
        var duration: TimeInterval?
        var hasArtwork = false
        // Never open AVURLAsset on an undownloaded cloud or dataless file; reading tags would
        // trigger automatic materialization of the entire file.
        if file.isDownloaded {
            let asset = AVURLAsset(url: file.url)
            if case (let metadata, let time)? = try? await asset.load(.metadata, .duration) {
                title = await string(.commonKeyTitle, in: metadata)
                artist = await string(.commonKeyArtist, in: metadata)
                hasArtwork = metadata.contains { $0.commonKey == .commonKeyArtwork }
                if time.isNumeric && time.seconds > 0 {
                    duration = time.seconds
                }
            }
        }
        return Track(
            id: file.id,
            url: file.url,
            title: title ?? file.url.deletingPathExtension().lastPathComponent,
            artist: artist,
            duration: duration,
            hasArtwork: hasArtwork,
            folder: file.folder,
            isDownloaded: file.isDownloaded,
            fileID: file.fileID,
            fileSize: file.fileSize,
            modificationDate: file.modificationDate
        )
    }

    /// Finds the file with this identity under `folder`, wherever it is now and whatever it's called.
    @concurrent static func find(_ fileID: UInt64, in folder: URL) async -> File? {
        (try? listFiles(in: folder).files)?.first { $0.fileID == fileID }
    }

    /// Fetches a cloud file (iCloud Drive or File Provider dataless item) without blocking Swift
    /// concurrency threads.
    static func download(_ url: URL) async throws {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        let intent = NSFileAccessIntent.readingIntent(with: url, options: .withoutChanges)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            NSFileCoordinator().coordinate(with: [intent], queue: OperationQueue()) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    /// Moves the original file to Trash after verifying path containment, symlinks and identity
    /// inside a coordinated moving accessor. Never falls back to permanent removal.
    static func trash(_ track: Track, in folder: URL) async throws {
        let intent = NSFileAccessIntent.writingIntent(with: track.url, options: .forMoving)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            NSFileCoordinator().coordinate(with: [intent], queue: OperationQueue()) { error in
                do {
                    if let error { throw error }
                    guard intent.url.standardizedFileURL == track.url.standardizedFileURL else {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    try validateTrackRemoval(track, in: folder)
                    try FileManager.default.trashItem(at: intent.url, resultingItemURL: nil)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Moves a top-level playlist folder to Trash after verifying path containment, symlinks and
    /// directory identity. Never falls back to permanent removal.
    static func trash(_ playlist: Playlist, in folder: URL) async throws {
        guard case .folder(let name) = playlist.id else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let folderURL = try validatedFolderURL(named: name, in: folder)
        let intent = NSFileAccessIntent.writingIntent(with: folderURL, options: .forMoving)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            NSFileCoordinator().coordinate(with: [intent], queue: OperationQueue()) { error in
                do {
                    if let error { throw error }
                    let coordinated = intent.url.standardizedFileURL
                    guard coordinated.isFileURL, coordinated.pathComponents == folderURL.pathComponents else {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    try validateFolderRemoval(named: name, fileID: playlist.fileID, at: coordinated, in: folder)
                    try FileManager.default.trashItem(at: intent.url, resultingItemURL: nil)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func validateTrackRemoval(_ track: Track, in folder: URL) throws {
        let root = folder.standardizedFileURL
        let url = track.url.standardizedFileURL
        let rootParts = root.pathComponents
        let parts = url.pathComponents
        guard root.isFileURL, url.isFileURL, parts.count > rootParts.count,
            parts.starts(with: rootParts),
            parts.dropFirst(rootParts.count).joined(separator: "/") == track.id
        else { throw CocoaError(.fileWriteNoPermission) }

        var parent = root
        for component in [""] + Array(parts.dropFirst(rootParts.count).dropLast()) {
            if !component.isEmpty { parent.appendPathComponent(component) }
            let values = try freshValues(at: parent, keys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        let values: URLResourceValues
        do {
            values = try freshValues(
                at: url,
                keys: [
                    .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileIdentifierKey,
                    .ubiquitousItemDownloadingStatusKey,
                ]
            )
        } catch {
            let error = error as NSError
            guard !track.isDownloaded, track.fileID == nil, error.domain == NSCocoaErrorDomain,
                error.code == CocoaError.fileReadNoSuchFile.rawValue
                    || error.code == CocoaError.fileNoSuchFile.rawValue
            else { throw error }
            return
        }
        guard values.isSymbolicLink != true, values.isDirectory != true,
            values.isRegularFile == true || (!track.isDownloaded && track.fileID == nil)
        else { throw CocoaError(.fileWriteNoPermission) }
        if let originalID = track.fileID {
            guard values.fileIdentifier == originalID else {
                throw CocoaError(.fileWriteNoPermission)
            }
        } else if !track.isDownloaded {
            guard values.ubiquitousItemDownloadingStatus == .notDownloaded else {
                throw CocoaError(.fileWriteNoPermission)
            }
        } else if values.fileIdentifier != nil {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    private static func validatedFolderURL(named name: String, in folder: URL) throws -> URL {
        let root = folder.standardizedFileURL
        guard root.isFileURL, !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let url = root.appending(component: name, directoryHint: .isDirectory).standardizedFileURL
        let rootParts = root.pathComponents
        let parts = url.pathComponents
        guard url.isFileURL, parts.count == rootParts.count + 1,
            parts.starts(with: rootParts), parts.last == name
        else { throw CocoaError(.fileWriteNoPermission) }
        return url
    }

    private static func validateFolderRemoval(named name: String, fileID: UInt64?, at url: URL, in folder: URL) throws {
        let validated = try validatedFolderURL(named: name, in: folder)
        guard url.isFileURL, url.pathComponents == validated.pathComponents else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let rootValues = try freshValues(at: folder.standardizedFileURL, keys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let values = try freshValues(
            at: validated,
            keys: [.isDirectoryKey, .isSymbolicLinkKey, .fileIdentifierKey]
        )
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw CocoaError(.fileWriteNoPermission)
        }
        if let originalID = fileID {
            guard values.fileIdentifier == originalID else {
                throw CocoaError(.fileWriteNoPermission)
            }
        } else if values.fileIdentifier != nil {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    /// Destructive checks and post-download lookups must read fresh filesystem values rather than
    /// cached values captured during an earlier enumeration.
    private static func freshValues(at url: URL, keys: Set<URLResourceKey>) throws -> URLResourceValues {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        return try fresh.resourceValues(forKeys: keys)
    }

    private static func listFiles(in folder: URL) throws -> (files: [File], folderIDs: [String: UInt64]) {
        // The enumerator skips errors silently, so verify directory readability upfront.
        _ = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .ubiquitousItemDownloadingStatusKey,
            .fileIdentifierKey,
            .fileSizeKey,
            .contentModificationDateKey,
        ]
        // Keep hidden files in the walk so legacy ".Name.mp3.icloud" stand-ins are still recognized
        // alongside modern macOS File Provider dataless files (which keep their real filenames).
        guard
            let enumerator = FileManager.default.enumerator(
                at: folder,
                includingPropertiesForKeys: Array(keys),
                options: .skipsPackageDescendants
            )
        else {
            throw CocoaError(.fileReadUnknown)
        }
        let rootDepth = folder.standardizedFileURL.pathComponents.count
        var filesByID: [String: File] = [:]
        var folderIDs: [String: UInt64] = [:]
        while let url = enumerator.nextObject() as? URL {
            let values = try? url.resourceValues(forKeys: keys)
            // Skip symbolic links so we neither list files Trash would reject nor materialize
            // symlinked cloud targets inadvertently.
            if values?.isSymbolicLink == true {
                if values?.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            var name = url.lastPathComponent
            var isDownloaded = values?.ubiquitousItemDownloadingStatus.map { $0 != .notDownloaded } ?? true
            let folders = url.standardizedFileURL.pathComponents.dropFirst(rootDepth).dropLast()
            if values?.isDirectory == true {
                if name.hasPrefix(".") || skippedPackageExtensions.contains(url.pathExtension.lowercased()) {
                    enumerator.skipDescendants()
                } else if folders.isEmpty, let fileID = values?.fileIdentifier {
                    folderIDs[name] = fileID
                }
                continue
            }
            var isCloudStandIn = false
            if name.hasPrefix(".") {
                guard name.hasSuffix(".icloud") else { continue }
                name = String(name.dropFirst().dropLast(".icloud".count))
                isDownloaded = false
                isCloudStandIn = true
            }
            // Only accept regular files (or undownloaded cloud placeholders/dataless entries).
            if !isCloudStandIn && isDownloaded && values?.isRegularFile != true {
                continue
            }
            let fileURL = url.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory)
            guard
                let type = UTType(filenameExtension: fileURL.pathExtension),
                playableTypes.contains(where: type.conforms(to:))
            else { continue }
            let id = (folders + [name]).joined(separator: "/")
            let candidate = File(
                url: fileURL,
                id: id,
                folder: folders.isEmpty ? nil : folders.joined(separator: "/"),
                isDownloaded: isDownloaded,
                // Leave fileID nil until downloaded so cloud placeholders / dataless files
                // never fail download identity checks if a provider reassigns the inode.
                fileID: isDownloaded ? values?.fileIdentifier : nil,
                fileSize: isDownloaded ? values?.fileSize.map(Int64.init) : nil,
                modificationDate: isDownloaded ? values?.contentModificationDate : nil
            )
            // If both a real file and a stale ".Name.icloud" stand-in coexist, prefer the real file.
            if let existing = filesByID[id] {
                if !existing.isDownloaded && candidate.isDownloaded {
                    filesByID[id] = candidate
                }
            } else {
                filesByID[id] = candidate
            }
        }
        return (Array(filesByID.values), folderIDs)
    }

    private static func string(_ key: AVMetadataKey, in metadata: [AVMetadataItem]) async -> String? {
        guard
            let item = metadata.first(where: { $0.commonKey == key }),
            let value = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !value.isEmpty
        else { return nil }
        return value
    }
}
