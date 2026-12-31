import Foundation

/// Owns folder bookmark storage, resolution, and Trash-path / permission checks. Keeping all
/// bookmark code here allows migrating to App Sandbox later with minimal changes.
final class FolderSource {
    nonisolated enum Resolution: Sendable {
        case none
        case ready(URL, refreshedBookmark: Bool)
        case unavailable
        case permissionDenied
    }

    private let defaults: UserDefaults
    private let bookmarkKey: String
    private let folderPathKey: String

    init(defaults: UserDefaults = .standard, keyPrefix: String = "") {
        self.defaults = defaults
        self.bookmarkKey = keyPrefix + "folderBookmark"
        self.folderPathKey = keyPrefix + "folderPath"
    }

    var savedPath: String? {
        defaults.string(forKey: folderPathKey)
    }

    var savedBookmarkData: Data? {
        defaults.data(forKey: bookmarkKey)
    }

    var hasSavedBookmark: Bool {
        defaults.data(forKey: bookmarkKey) != nil
    }

    /// Saves a bookmark and canonical path for `url`. Returns whether bookmark creation succeeded.
    @discardableResult
    func save(_ url: URL) -> Bool {
        let canonical = Self.canonicalURL(of: url)
        defaults.set(canonical.path(percentEncoded: false), forKey: folderPathKey)
        guard let bookmark = try? canonical.bookmarkData(options: []) else {
            defaults.removeObject(forKey: bookmarkKey)
            return false
        }
        defaults.set(bookmark, forKey: bookmarkKey)
        return true
    }

    /// Resolves the persisted bookmark off the main actor so slow cloud mounts never stall launch.
    func resolveAsync() async -> Resolution {
        guard let bookmark = savedBookmarkData else { return .none }
        let resolution = await Self.resolveBookmarkData(bookmark)
        if case .ready(let url, let refreshed) = resolution, refreshed {
            _ = save(url)
        }
        return resolution
    }

    /// Resolves and validates a candidate directory off the main actor (including symlink roots such
    /// as `~/Google Drive`).
    func validateDirectory(_ url: URL) -> Resolution {
        Self.validateDirectorySync(url)
    }

    func isSameFolder(_ url: URL) -> Bool {
        savedPath == Self.canonicalPath(of: url)
    }

    nonisolated static func canonicalURL(of url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    nonisolated static func canonicalPath(of url: URL) -> String {
        canonicalURL(of: url).path(percentEncoded: false)
    }

    @concurrent static func resolveBookmarkData(_ bookmark: Data) async -> Resolution {
        var isStale = false
        guard
            let url = try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withoutUI, .withoutMounting],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        else {
            return .unavailable
        }
        if isInTrash(url) {
            return .unavailable
        }
        switch validateDirectorySync(url) {
        case .ready(let validURL, _):
            return .ready(validURL, refreshedBookmark: isStale)
        case .permissionDenied:
            return .permissionDenied
        case .unavailable, .none:
            return .unavailable
        }
    }

    nonisolated static func validateDirectorySync(_ url: URL) -> Resolution {
        let resolved = canonicalURL(of: url)
        guard resolved.isFileURL, !isInTrash(resolved) else {
            return .unavailable
        }
        var isDirectory: ObjCBool = false
        guard
            FileManager.default.fileExists(atPath: resolved.path(percentEncoded: false), isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            return .unavailable
        }
        do {
            _ = try FileManager.default.contentsOfDirectory(at: resolved, includingPropertiesForKeys: nil)
            return .ready(resolved, refreshedBookmark: false)
        } catch {
            return isPermissionError(error) ? .permissionDenied : .unavailable
        }
    }

    /// Bookmarks on macOS follow a folder into `.Trash` or `.Trashes`, so reject trashed roots.
    nonisolated static func isInTrash(_ url: URL) -> Bool {
        let components = url.standardizedFileURL.pathComponents
        if components.contains(".Trash") || components.contains(".Trashes") {
            return true
        }
        if let trash = try? FileManager.default.url(
            for: .trashDirectory,
            in: .userDomainMask,
            appropriateFor: url,
            create: false
        ) {
            let trashParts = trash.standardizedFileURL.pathComponents
            if components.count >= trashParts.count && components.starts(with: trashParts) {
                return true
            }
        }
        return false
    }

    nonisolated static func isPermissionError(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileReadNoPermission.rawValue {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && (nsError.code == Int(EACCES) || nsError.code == Int(EPERM)) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionError(underlying)
        }
        return false
    }
}
