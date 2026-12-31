import Foundation

@testable import Audio

enum TestFixtures {
    /// Writes a minimal valid 16-bit mono PCM WAV file so AVFoundation can load its duration and play it.
    static func writeWAV(at url: URL, durationSeconds: Double = 0.25, sampleRate: UInt32 = 8000) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let sampleCount = UInt32(max(1, Int(Double(sampleRate) * durationSeconds)))
        let dataSize = sampleCount * 2
        let riffSize = 36 + dataSize

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        appendLE(&data, riffSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(&data, UInt32(16))
        appendLE(&data, UInt16(1))
        appendLE(&data, UInt16(1))
        appendLE(&data, sampleRate)
        appendLE(&data, sampleRate * 2)
        appendLE(&data, UInt16(2))
        appendLE(&data, UInt16(16))
        data.append(contentsOf: "data".utf8)
        appendLE(&data, dataSize)
        data.append(Data(count: Int(dataSize)))
        try data.write(to: url)
    }

    static func makeTempFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "AudioMacTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let name = "com.okbytes.AudioMacTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (defaults, name)
    }

    static func track(
        id: String,
        url: URL? = nil,
        title: String? = nil,
        artist: String? = nil,
        duration: TimeInterval? = 120,
        hasArtwork: Bool = false,
        folder: String? = nil,
        isDownloaded: Bool = true,
        fileID: UInt64? = nil,
        fileSize: Int64? = nil,
        modificationDate: Date? = nil
    ) -> Track {
        let resolvedURL = url ?? URL(fileURLWithPath: "/tmp/\(id)")
        let resolvedTitle = title ?? resolvedURL.deletingPathExtension().lastPathComponent
        return Track(
            id: id,
            url: resolvedURL,
            title: resolvedTitle,
            artist: artist,
            duration: duration,
            hasArtwork: hasArtwork,
            folder: folder,
            isDownloaded: isDownloaded,
            fileID: fileID,
            fileSize: fileSize,
            modificationDate: modificationDate
        )
    }

    private static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
