import Foundation

/// One playable file in the chosen folder.
nonisolated struct Track: Identifiable, Hashable, Sendable {
    /// The file's relative path inside the chosen folder, which stays stable across launches.
    let id: String
    let url: URL
    let title: String
    let artist: String?
    let duration: TimeInterval?
    /// Whether the file's tags hold cover art. False for a cloud file that isn't downloaded yet.
    let hasArtwork: Bool
    /// The subfolder holding the file, or nil at the top of the chosen folder.
    let folder: String?
    /// False for a cloud file that isn't downloaded locally yet.
    let isDownloaded: Bool
    /// The file system's identity for the file, which survives renaming and moving it, so a track
    /// can be found again under a new name. Nil for an undownloaded cloud file.
    let fileID: UInt64?
    /// File size and modification date used to reuse unchanged tags across rescans and invalidate
    /// cached artwork when a file is replaced or re-tagged in place.
    let fileSize: Int64?
    let modificationDate: Date?

    init(
        id: String,
        url: URL,
        title: String,
        artist: String?,
        duration: TimeInterval?,
        hasArtwork: Bool,
        folder: String?,
        isDownloaded: Bool,
        fileID: UInt64?,
        fileSize: Int64? = nil,
        modificationDate: Date? = nil
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.artist = artist
        self.duration = duration
        self.hasArtwork = hasArtwork
        self.folder = folder
        self.isDownloaded = isDownloaded
        self.fileID = fileID
        self.fileSize = fileSize
        self.modificationDate = modificationDate
    }

    /// Whether both are the same file, even if it has been renamed or moved since one was listed.
    func isSameFile(as other: Track) -> Bool {
        id == other.id || (fileID != nil && fileID == other.fileID)
    }

    /// The secondary line under the title: artist and relative subfolder, whichever exist. Inside a
    /// folder playlist, the top-level folder name is omitted since the destination already names it.
    func detail(in playlist: Playlist.ID? = nil) -> String? {
        var displayFolder = folder
        if case .folder(let name) = playlist, let path = displayFolder {
            displayFolder = path == name ? nil : String(path.dropFirst(name.count + 1))
        }
        let parts = [artist, displayFolder].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Case- and diacritic-insensitive filter matching against display and path fields.
    func matches(query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if title.localizedStandardContains(trimmed) { return true }
        if let artist, artist.localizedStandardContains(trimmed) { return true }
        if let folder, folder.localizedStandardContains(trimmed) { return true }
        if url.lastPathComponent.localizedStandardContains(trimmed) { return true }
        return false
    }

    /// Stable key for cached thumbnails that invalidates when the file's identity or mtime changes.
    var artworkCacheKey: String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        let idPart = fileID.map(String.init) ?? ""
        let modPart = modificationDate.map { String(Int64($0.timeIntervalSinceReferenceDate.rounded())) } ?? ""
        return "\(path)#\(idPart)#\(modPart)"
    }
}
