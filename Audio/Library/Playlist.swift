import Foundation

/// Tracks that play as one list. Each top-level subfolder becomes a folder playlist, top-level files
/// outside any subfolder form `loose`, and the full folder is available as `all`.
nonisolated struct Playlist: Identifiable, Hashable, Sendable {
    nonisolated enum ID: Hashable, Sendable {
        /// Every supported track in the chosen folder.
        case all
        /// The files at the top of the chosen folder, outside any subfolder.
        case loose
        /// A top-level folder inside the chosen folder, by name.
        case folder(String)

        /// Prefixed string stored in settings across launches. New source types (such as podcasts)
        /// can add their own prefix without colliding.
        var storedValue: String {
            switch self {
            case .all: "all"
            case .loose: "loose"
            case .folder(let name): "folder/" + name
            }
        }

        init?(storedValue: String) {
            switch storedValue {
            case "all": self = .all
            case "loose": self = .loose
            default:
                guard storedValue.hasPrefix("folder/") else { return nil }
                self = .folder(String(storedValue.dropFirst("folder/".count)))
            }
        }
    }

    let id: ID
    let tracks: [Track]
    /// The file system's identity for a folder playlist's directory, so trashing a folder won't
    /// affect a replacement that took its name. Nil for virtual playlists or if unavailable.
    let fileID: UInt64?

    /// Whether any track has cover art, which enables the artwork column for the whole list.
    var hasArtwork: Bool { tracks.contains(where: \.hasArtwork) }
    /// Whether every file is downloaded locally rather than still in the cloud.
    var isDownloaded: Bool { tracks.allSatisfy(\.isDownloaded) }

    /// Total duration when every track has a known duration; nil when incomplete metadata would
    /// make a partial sum misleading.
    var totalDuration: TimeInterval? {
        guard !tracks.isEmpty else { return nil }
        var sum: TimeInterval = 0
        for track in tracks {
            guard let duration = track.duration else { return nil }
            sum += duration
        }
        return sum
    }

    /// The playlist a track belongs to by where its file sits.
    static func home(of track: Track) -> ID {
        track.folder.map { .folder(String($0.prefix { $0 != "/" })) } ?? .loose
    }

    /// Each folder playlist sorted naturally by name, followed by loose files if any exist.
    static func playlists(from tracks: [Track], folderIDs: [String: UInt64] = [:]) -> [Playlist] {
        var groups = Dictionary(grouping: tracks, by: home(of:))
        let loose = groups.removeValue(forKey: .loose).map { Playlist(id: .loose, tracks: $0, fileID: nil) }
        let folders = groups.map { id, tracks in
            let fileID: UInt64? =
                if case .folder(let name) = id {
                    folderIDs[name]
                } else {
                    nil
                }
            return Playlist(id: id, tracks: tracks, fileID: fileID)
        }
        .sorted { $0.id.storedValue.localizedStandardCompare($1.id.storedValue) == .orderedAscending }
        return folders + (loose.map { [$0] } ?? [])
    }
}
