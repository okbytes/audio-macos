import Foundation
import Testing

@testable import Audio

struct FolderScannerTests {
    @Test func scanSortsNaturallySkipsHiddenPackagesSymlinksAndDetectsCloudPlaceholders() async throws {
        let root = try TestFixtures.makeTempFolder()
        let outside = try TestFixtures.makeTempFolder()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        try TestFixtures.writeWAV(at: root.appending(component: "10 Cooldown.wav"))
        try TestFixtures.writeWAV(at: root.appending(component: "2 Sprint.wav"))
        try TestFixtures.writeWAV(at: root.appending(component: "Gym/01 Warmup.wav"))
        try TestFixtures.writeWAV(at: root.appending(component: ".hidden/secret.wav"))
        try TestFixtures.writeWAV(at: root.appending(component: "Session.logicx/Media/internal.wav"))
        try Data().write(to: root.appending(component: ".Cloud Track.mp3.icloud"))

        // Symlinked audio files must be skipped so Trash validation never mismatches and cloud
        // targets aren't materialized accidentally.
        let outsideFile = outside.appending(component: "Linked.wav")
        try TestFixtures.writeWAV(at: outsideFile)
        try FileManager.default.createSymbolicLink(
            at: root.appending(component: "Linked.wav"),
            withDestinationURL: outsideFile
        )

        let listing = try await FolderScanner.scan(root)
        #expect(
            listing.tracks.map(\.id) == ["2 Sprint.wav", "10 Cooldown.wav", "Cloud Track.mp3", "Gym/01 Warmup.wav"])

        let cloud = try #require(listing.tracks.first { $0.id == "Cloud Track.mp3" })
        #expect(!cloud.isDownloaded)
        #expect(cloud.fileID == nil)
        #expect(cloud.duration == nil)
        #expect(!cloud.hasArtwork)

        // Undownloaded cloud tracks must never decode artwork.
        let art = await Artwork.thumbnail(for: cloud, maxPixels: 68)
        #expect(art == nil)
    }

    /// Regression test: a real file alongside a stale ".Name.icloud" stand-in previously produced
    /// duplicate track IDs and trapped in `Dictionary(uniqueKeysWithValues:)` on the second refresh.
    @Test func scanDeduplicatesRealFileAndCloudStandInPreferringRealFile() async throws {
        let root = try TestFixtures.makeTempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let (defaults, suite) = TestFixtures.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        try TestFixtures.writeWAV(at: root.appending(component: "Song.wav"), durationSeconds: 1.0)
        try Data().write(to: root.appending(component: ".Song.wav.icloud"))

        let listing = try await FolderScanner.scan(root)
        #expect(listing.tracks.count == 1)
        let track = try #require(listing.tracks.first)
        #expect(track.id == "Song.wav")
        #expect(track.isDownloaded)

        let library = Library(defaults: defaults, enableMonitoring: false)
        #expect(library.choose(root))
        await library.refresh()
        await library.refresh()
        #expect(library.status == .ready)
        #expect(library.tracks.count == 1)
        #expect(library.tracks.first?.isDownloaded == true)
    }

    @Test func scanReusesUnchangedTrackMetadataAcrossRescans() async throws {
        let root = try TestFixtures.makeTempFolder()
        defer { try? FileManager.default.removeItem(at: root) }

        let url = root.appending(component: "Song.wav")
        try TestFixtures.writeWAV(at: url, durationSeconds: 1.0)
        let first = try await FolderScanner.scan(root)
        let original = try #require(first.tracks.first)

        let sentinel = Track(
            id: original.id,
            url: original.url,
            title: "Cached Sentinel Title",
            artist: "Cached Artist",
            duration: original.duration,
            hasArtwork: original.hasArtwork,
            folder: original.folder,
            isDownloaded: original.isDownloaded,
            fileID: original.fileID,
            fileSize: original.fileSize,
            modificationDate: original.modificationDate
        )
        let second = try await FolderScanner.scan(root, reusing: [sentinel.id: sentinel])
        let reused = try #require(second.tracks.first)
        #expect(reused.title == "Cached Sentinel Title")
        #expect(reused.artist == "Cached Artist")

        try TestFixtures.writeWAV(at: url, durationSeconds: 2.0)
        let third = try await FolderScanner.scan(root, reusing: [sentinel.id: sentinel])
        let reread = try #require(third.tracks.first)
        #expect(reread.title == "Song")
    }

    @Test func trashRejectsReplacedFileAndSymlinkEscapes() async throws {
        let root = try TestFixtures.makeTempFolder()
        let outside = try TestFixtures.makeTempFolder()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        let songURL = root.appending(component: "Song.wav")
        try TestFixtures.writeWAV(at: songURL)
        let listing = try await FolderScanner.scan(root)
        let staleTrack = try #require(listing.tracks.first)

        try FileManager.default.removeItem(at: songURL)
        try TestFixtures.writeWAV(at: songURL, durationSeconds: 0.5)

        await #expect(throws: Error.self) {
            try await FolderScanner.trash(staleTrack, in: root)
        }
        #expect(FileManager.default.fileExists(atPath: songURL.path(percentEncoded: false)))

        let outsideFile = outside.appending(component: "Outside.wav")
        try TestFixtures.writeWAV(at: outsideFile)
        let linkDir = root.appending(component: "Escaped")
        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: outside)
        let symlinkTrack = TestFixtures.track(
            id: "Escaped/Outside.wav",
            url: linkDir.appending(component: "Outside.wav"),
            folder: "Escaped"
        )
        await #expect(throws: Error.self) {
            try await FolderScanner.trash(symlinkTrack, in: root)
        }
        #expect(FileManager.default.fileExists(atPath: outsideFile.path(percentEncoded: false)))
    }

    @Test func folderSourceRejectsTrashedRootsAndAcceptsSymlinkedRootFolders() throws {
        let realRoot = try TestFixtures.makeTempFolder()
        let symlinkParent = try TestFixtures.makeTempFolder()
        defer {
            try? FileManager.default.removeItem(at: realRoot)
            try? FileManager.default.removeItem(at: symlinkParent)
        }

        let trashURL = URL(fileURLWithPath: "/Users/example/.Trash/Music")
        #expect(FolderSource.isInTrash(trashURL))
        #expect(!FolderSource.isInTrash(realRoot))

        let linkRoot = symlinkParent.appending(component: "Google Drive")
        try FileManager.default.createSymbolicLink(at: linkRoot, withDestinationURL: realRoot)
        if case .ready(let resolved, _) = FolderSource.validateDirectorySync(linkRoot) {
            #expect(resolved.standardizedFileURL == realRoot.resolvingSymlinksInPath().standardizedFileURL)
        } else {
            Issue.record("Expected symlinked root folder to resolve cleanly.")
        }
    }
}
