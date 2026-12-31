import AppKit
import Foundation
import MediaPlayer

/// Bridges macOS media keys, Control Center, and Lock Screen Now Playing with Player.
/// All MediaPlayer handler closures and artwork callbacks are constructed in `nonisolated`
/// functions so they never inherit `@MainActor` isolation and crash when called off-main.
final class NowPlaying {
    struct Commands {
        let resume: @MainActor @Sendable () -> Void
        let pause: @MainActor @Sendable () -> Void
        let togglePlayPause: @MainActor @Sendable () -> Void
        let next: @MainActor @Sendable () -> Void
        let previous: @MainActor @Sendable () -> Void
        let seek: @MainActor @Sendable (TimeInterval) -> Void
        let setRepeatMode: @MainActor @Sendable (RepeatMode) -> Void
    }

    private let isEnabled: Bool
    private var artwork: (key: String, artwork: MPMediaItemArtwork?)?
    private var artworkTask: Task<Void, Never>?

    init(isEnabled: Bool) {
        self.isEnabled = isEnabled
    }

    func register(_ commands: Commands) {
        guard isEnabled else { return }
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)
        center.changePlaybackPositionCommand.removeTarget(nil)
        center.changeRepeatModeCommand.removeTarget(nil)

        center.playCommand.addTarget(handler: Self.handler(commands.resume))
        center.pauseCommand.addTarget(handler: Self.handler(commands.pause))
        center.togglePlayPauseCommand.addTarget(handler: Self.handler(commands.togglePlayPause))
        center.nextTrackCommand.addTarget(handler: Self.handler(commands.next))
        center.previousTrackCommand.addTarget(handler: Self.handler(commands.previous))
        center.changePlaybackPositionCommand.addTarget(handler: Self.positionHandler(commands.seek))
        center.changeRepeatModeCommand.addTarget(handler: Self.repeatHandler(commands.setRepeatMode))
    }

    func updateCommands(hasTrack: Bool, hasNext: Bool, repeatMode: RepeatMode) {
        guard isEnabled else { return }
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = hasTrack
        center.pauseCommand.isEnabled = hasTrack
        center.togglePlayPauseCommand.isEnabled = hasTrack
        center.previousTrackCommand.isEnabled = hasTrack
        center.nextTrackCommand.isEnabled = hasNext
        center.changePlaybackPositionCommand.isEnabled = hasTrack
        center.changeRepeatModeCommand.isEnabled = hasTrack
        center.changeRepeatModeCommand.currentRepeatType = repeatMode.repeatType
    }

    func publish(
        track: Track?,
        isPlaying: Bool,
        elapsed: TimeInterval,
        duration: TimeInterval,
        index: Int?,
        queueCount: Int,
        rate: Float = 1.0
    ) {
        guard isEnabled else { return }
        let center = MPNowPlayingInfoCenter.default()
        guard let track else {
            artworkTask?.cancel()
            artworkTask = nil
            artwork = nil
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queueCount,
        ]
        if let index {
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index
        }
        if let artist = track.artist {
            info[MPMediaItemPropertyArtist] = artist
        }
        if track.hasArtwork && track.isDownloaded {
            let key = track.artworkCacheKey
            if artwork?.key == key {
                if let mediaArt = artwork?.artwork {
                    info[MPMediaItemPropertyArtwork] = mediaArt
                }
            } else {
                loadArtwork(for: track)
            }
        } else {
            artworkTask?.cancel()
            artworkTask = nil
            artwork = nil
        }
        center.nowPlayingInfo = info
        // macOS cannot infer Now Playing state from an audio session; set it explicitly.
        center.playbackState = isPlaying ? .playing : .paused
    }

    /// Patches only the artwork key once decoding finishes so playback rate, state, and elapsed time
    /// can never be overwritten with stale values captured before decoding completed.
    private func loadArtwork(for track: Track) {
        let key = track.artworkCacheKey
        artwork = (key, nil)
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            let image = await Artwork.nowPlayingImage(for: track, maxPixels: Self.artworkPixels)
            guard !Task.isCancelled, let self, self.artwork?.key == key else { return }
            let mediaArt = image.map(Self.mediaArtwork)
            self.artwork = (key, mediaArt)
            if let mediaArt {
                let center = MPNowPlayingInfoCenter.default()
                if var info = center.nowPlayingInfo {
                    info[MPMediaItemPropertyArtwork] = mediaArt
                    center.nowPlayingInfo = info
                }
            }
        }
    }

    private static let artworkPixels = 512

    nonisolated static func handler(
        _ action: @escaping @MainActor @Sendable () -> Void
    ) -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { _ in
            Task { @MainActor in action() }
            return .success
        }
    }

    nonisolated static func positionHandler(
        _ action: @escaping @MainActor @Sendable (TimeInterval) -> Void
    ) -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in action(position) }
            return .success
        }
    }

    nonisolated static func repeatHandler(
        _ action: @escaping @MainActor @Sendable (RepeatMode) -> Void
    ) -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode = RepeatMode(event.repeatType)
            Task { @MainActor in action(mode) }
            return .success
        }
    }

    /// Constructed outside the main actor because MediaPlayer invokes the request handler off-main.
    nonisolated static func mediaArtwork(_ image: NSImage) -> MPMediaItemArtwork {
        let size = image.size
        return MPMediaItemArtwork(boundsSize: size) { _ in image }
    }
}
