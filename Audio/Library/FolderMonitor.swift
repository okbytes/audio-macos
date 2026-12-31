import CoreServices
import Foundation

/// Watches the active folder hierarchy with a single recursive FSEvents stream. FSEvents latency
/// coalesces filesystem bursts natively, and `Library.refresh()` coalesces overlapping scans.
final class FolderMonitor {
    private final class CallbackBox: @unchecked Sendable {
        let onEvent: @Sendable () -> Void
        init(_ onEvent: @escaping @Sendable () -> Void) {
            self.onEvent = onEvent
        }
    }

    private var stream: FSEventStreamRef?
    private var callbackBox: CallbackBox?
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    isolated deinit {
        stop()
    }

    func start(watching url: URL) {
        stop()
        let path = url.standardizedFileURL.path(percentEncoded: false)
        let box = CallbackBox { [weak self] in
            MainActor.assumeIsolated {
                self?.onChange()
            }
        }
        guard let stream = Self.createStream(path: path, box: box) else { return }
        self.callbackBox = box
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    func stop() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        callbackBox = nil
    }

    /// Constructed outside the main actor so the C function pointer and context setup never inherit
    /// MainActor isolation under Swift 6 default isolation.
    private nonisolated static func createStream(path: String, box: CallbackBox) -> FSEventStreamRef? {
        let paths = [path as CFString] as CFArray
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagWatchRoot
        )
        return FSEventStreamCreate(
            nil,
            { _, info, _, _, _, _ in
                guard let info else { return }
                let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
                box.onEvent()
            },
            &context,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.5,
            flags
        )
    }
}
