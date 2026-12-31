import Foundation
import MediaPlayer

/// What happens when a track ends.
nonisolated enum RepeatMode: String, Sendable, CaseIterable {
    /// Stop after the last track.
    case off
    /// Start the list over after the last track.
    case all
    /// Play the same track again.
    case one

    init(_ repeatType: MPRepeatType) {
        self =
            switch repeatType {
            case .one: .one
            case .all: .all
            default: .off
            }
    }

    var repeatType: MPRepeatType {
        switch self {
        case .off: .off
        case .all: .all
        case .one: .one
        }
    }

    var title: String {
        switch self {
        case .off: "Off"
        case .all: "All"
        case .one: "One"
        }
    }

    var accessibilityValue: String {
        switch self {
        case .off: "Off"
        case .all: "All tracks"
        case .one: "One track"
        }
    }
}

/// Outcome of fetching a cloud file before playback. Kept in Playback so Player does not depend on Library.
nonisolated enum DownloadResult: Sendable {
    case downloaded(Track)
    case failed
    /// The folder changed while the file was downloading, so the result no longer applies.
    case superseded
}
