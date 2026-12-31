import AppKit
import CoreAudio
import Foundation
import MediaPlayer
import Testing

@testable import Audio

struct PlayerAndLibraryTests {
    @Test func seekClampsAndPersistsAcrossAllTracksPlaylist() async throws {
        let root = try TestFixtures.makeTempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (defaults, suite) = TestFixtures.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let url1 = root.appending(component: "A/01.wav")
        let url2 = root.appending(component: "B/02.wav")
        try TestFixtures.writeWAV(at: url1, durationSeconds: 20)
        try TestFixtures.writeWAV(at: url2, durationSeconds: 20)

        let t1 = TestFixtures.track(id: "A/01.wav", url: url1, duration: 20, folder: "A", fileID: 101)
        let t2 = TestFixtures.track(id: "B/02.wav", url: url2, duration: 20, folder: "B", fileID: 102)
        let allPlaylist = Playlist(id: .all, tracks: [t1, t2], fileID: nil)

        let player = Player(defaults: defaults, registerSystemObservers: false)
        defer { player.stop() }

        player.play(t1, in: allPlaylist)
        player.pause()
        player.seek(to: 8)
        #expect(player.elapsed == 8)

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while abs(defaults.double(forKey: "lastPosition") - 8) > 0.25, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }

        let restored = Player(defaults: defaults, registerSystemObservers: false)
        let playlists = Playlist.playlists(from: [t1, t2])
        restored.libraryChanged(to: playlists, allTracks: [t1, t2])
        #expect(restored.playlistID == .all)
        #expect(restored.current?.id == t1.id)
        #expect(!restored.isPlaying)
        #expect(abs(restored.elapsed - 8) <= 0.25)
    }

    @Test func libraryChangedKeepsDeletedOrphanAndFollowsRename() async throws {
        let root = try TestFixtures.makeTempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (defaults, suite) = TestFixtures.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let url1 = root.appending(component: "Mix/1.wav")
        let url2 = root.appending(component: "Mix/2.wav")
        try TestFixtures.writeWAV(at: url1)
        try TestFixtures.writeWAV(at: url2)

        let t1 = TestFixtures.track(id: "Mix/1.wav", url: url1, title: "One", folder: "Mix", fileID: 201)
        let t2 = TestFixtures.track(id: "Mix/2.wav", url: url2, title: "Two", folder: "Mix", fileID: 202)
        let playlist = Playlist(id: .folder("Mix"), tracks: [t1, t2], fileID: 900)

        let player = Player(defaults: defaults, registerSystemObservers: false)
        defer { player.stop() }
        player.play(t1, in: playlist)
        player.pause()

        let renamed = TestFixtures.track(id: "Mix/1-new.wav", url: url1, title: "One New", folder: "Mix", fileID: 201)
        player.libraryChanged(
            to: [Playlist(id: .folder("Mix"), tracks: [renamed, t2], fileID: 900)],
            allTracks: [renamed, t2]
        )
        #expect(player.current?.id == "Mix/1-new.wav")

        player.libraryChanged(
            to: [Playlist(id: .folder("Mix"), tracks: [t2], fileID: 900)],
            allTracks: [t2]
        )
        #expect(player.current?.id == "Mix/1-new.wav")
        #expect(player.queue.map(\.id) == ["Mix/1-new.wav", "Mix/2.wav"])
        player.next()
        #expect(player.current?.id == "Mix/2.wav")
        #expect(player.queue.map(\.id) == ["Mix/2.wav"])

        // Once the whole playlist is deleted, moving on clears the player rather than leaving a dead track.
        player.locate = { _ in nil }
        player.setRepeatMode(.all)
        try FileManager.default.removeItem(at: url2)
        player.libraryChanged(to: [], allTracks: [])
        #expect(player.current?.id == "Mix/2.wav")
        player.next()
        for _ in 0..<40 where player.current != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(player.current == nil)
    }

    @Test func libraryScansInPlaceTrashesDetectsMidScanChangesAndClearsWhenUnavailable() async throws {
        let root = try TestFixtures.makeTempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (defaults, suite) = TestFixtures.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let file1 = root.appending(component: "Sub/01.wav")
        try TestFixtures.writeWAV(at: file1)

        let library = Library(defaults: defaults, enableMonitoring: false)
        #expect(library.choose(root))
        await library.refresh()
        #expect(library.status == .ready)
        #expect(library.tracks.count == 1)

        let file2 = root.appending(component: "Sub/02.wav")
        async let firstRefresh: Void = library.refresh()
        try TestFixtures.writeWAV(at: file2)
        async let secondRefresh: Void = library.refresh()
        _ = await (firstRefresh, secondRefresh)
        #expect(library.tracks.map(\.id) == ["Sub/01.wav", "Sub/02.wav"])

        let firstTrack = try #require(library.tracks.first)
        try await library.trash(firstTrack)
        #expect(library.tracks.map(\.id) == ["Sub/02.wav"])
        #expect(!FileManager.default.fileExists(atPath: file1.path(percentEncoded: false)))

        // Removing the root folder must clear stale tracks and playlists on refresh.
        try FileManager.default.removeItem(at: root)
        await library.refresh()
        #expect(library.status == .unavailable)
        #expect(library.tracks.isEmpty)
        #expect(library.playlists.isEmpty)
    }

    @Test nonisolated func systemCallbacksAreNonisolatedAndSafeOffMainThread() {
        // Calling synchronously from a nonisolated context proves at compile time that MediaPlayer
        // and CoreAudio callbacks do not inherit MainActor isolation under Swift 6 default isolation.
        _ = NowPlaying.handler {}
        _ = NowPlaying.positionHandler { _ in }
        _ = NowPlaying.repeatHandler { _ in }
        let proc: AudioObjectPropertyListenerProc = OutputDeviceMonitor.propertyListenerProc
        _ = proc

        let image = NSImage(size: NSSize(width: 16, height: 16))
        let artwork = NowPlaying.mediaArtwork(image)
        let size: NSSize = DispatchQueue.global(qos: .userInitiated).sync {
            artwork.image(at: CGSize(width: 64, height: 64))?.size ?? .zero
        }
        #expect(size == NSSize(width: 16, height: 16))
    }
}
