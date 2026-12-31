import AppKit
import SwiftUI

/// Owns the application model so cold-launch folder opens (such as dropping a folder on the Dock
/// icon) work before any SwiftUI view appears, and keeps playback alive after closing the window.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let app: AppModel
    var onReopenWindow: (() -> Void)?

    private var workspaceTokens: [any NSObjectProtocol] = []

    override init() {
        let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        self.app = AppModel(isTestHost: isTestHost)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.app.handleSleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.app.handleWake() }
            },
        ]
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.steadySearchField(under: event)
            return event
        }
    }

    /// Clicking the toolbar search field makes its glass swell, which nudges the text and zooms in the focus
    /// ring. SwiftUI can't turn that off, so do it on the glass itself just before the field sees the click.
    private func steadySearchField(under event: NSEvent) {
        var view = event.window?.contentView?.superview?.hitTest(event.locationInWindow)
        var isInSearchField = false
        while let current = view {
            if current is NSSearchField {
                isInSearchField = true
            } else if isInSearchField, let glass = current as? NSGlassEffectView {
                glass.effectIsInteractive = false
                return
            }
            view = current.superview
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        app.handleBecomeActive()
    }

    func applicationWillTerminate(_ notification: Notification) {
        app.handleWillTerminate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            onReopenWindow?()
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.count == 1, let url = urls.first else { return }
        var isDirectory: ObjCBool = false
        let resolved = url.resolvingSymlinksInPath()
        if FileManager.default.fileExists(atPath: resolved.path(percentEncoded: false), isDirectory: &isDirectory),
            isDirectory.boolValue
        {
            app.handleIncomingFolder(resolved, requireConfirmationIfPlaying: true)
            onReopenWindow?()
        }
    }
}
