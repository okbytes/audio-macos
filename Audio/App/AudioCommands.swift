import AppKit
import SwiftUI

/// Native macOS menu bar commands mirroring Apple Music's desktop keyboard shortcuts.
struct AudioCommands: Commands {
    let app: AppModel
    let openMainWindow: () -> Void

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Choose Folder…") {
                ensureWindowVisible()
                app.chooseFolderPanel()
            }
            .keyboardShortcut("o", modifiers: .command)

            Divider()

            Button("Show in Finder") {
                app.revealSelectedInFinder()
            }
            .keyboardShortcut("r", modifiers: [.shift, .command])
            .disabled(app.library.folderURL == nil)

            Button("Move to Trash…") {
                ensureWindowVisible()
                app.requestTrashSelectedTrack()
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(app.isCommandBlockedByInputOrAlert || app.selectedTrack == nil)
        }

        SidebarCommands()

        CommandGroup(after: .sidebar) {
            Divider()

            Button("Find") {
                ensureWindowVisible()
                app.focusSearchToken += 1
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(app.library.status != .ready)

            Button("Refresh Library") {
                Task { await app.library.refresh() }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(app.library.folderURL == nil)

            Button("Show Current Track") {
                ensureWindowVisible()
                app.showCurrentTrack()
            }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(!app.player.hasTrack)
        }

        CommandMenu("Controls") {
            Button(app.player.isPlaying ? "Pause" : "Play") {
                app.togglePlayPauseOrStart()
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(app.isCommandBlockedByInputOrAlert || !app.canTogglePlayPause)

            Button("Play Selected Track") {
                app.playSelectedTrack()
            }
            .keyboardShortcut(.return, modifiers: [])
            .disabled(app.isCommandBlockedByInputOrAlert || app.selectedTrack == nil)

            Divider()

            Button("Previous") {
                app.player.previous()
            }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled(app.isCommandBlockedByInputOrAlert || !app.player.hasTrack)

            Button("Next") {
                app.player.next()
            }
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled(app.isCommandBlockedByInputOrAlert || !app.player.hasNext)

            Button("Seek Backward 10 Seconds") {
                app.player.seek(by: -10)
            }
            .keyboardShortcut(.leftArrow, modifiers: [.option, .command])
            .disabled(app.isCommandBlockedByInputOrAlert || !app.player.hasTrack)

            Button("Seek Forward 10 Seconds") {
                app.player.seek(by: 10)
            }
            .keyboardShortcut(.rightArrow, modifiers: [.option, .command])
            .disabled(app.isCommandBlockedByInputOrAlert || !app.player.hasTrack)

            Divider()

            Button("Increase Volume") {
                app.player.adjustVolume(by: 0.05)
            }
            .keyboardShortcut(.upArrow, modifiers: .command)

            Button("Decrease Volume") {
                app.player.adjustVolume(by: -0.05)
            }
            .keyboardShortcut(.downArrow, modifiers: .command)

            Button(app.isEffectivelyMuted ? "Unmute" : "Mute") {
                app.player.toggleMute()
            }
            .keyboardShortcut("m", modifiers: [.shift, .command])

            Divider()

            Menu("Repeat") {
                ForEach(RepeatMode.allCases, id: \.self) { mode in
                    Button {
                        app.player.setRepeatMode(mode)
                    } label: {
                        if app.player.repeatMode == mode {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Text(mode.title)
                        }
                    }
                }
            }
        }

        CommandGroup(after: .windowList) {
            Button("Show Audio") {
                openMainWindow()
            }
            .keyboardShortcut("0", modifiers: .command)
        }
    }

    private func ensureWindowVisible() {
        if !(NSApp?.windows.contains(where: { $0.isVisible && !$0.isMiniaturized }) ?? false) {
            openMainWindow()
        }
    }
}
