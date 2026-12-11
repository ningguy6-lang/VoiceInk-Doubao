import AppKit
import Darwin
import SwiftUI

@main
enum VoiceInkLauncher {
    @MainActor static var runningCopies: [NSRunningApplication] {
        ["com.prakashjoshipax.VoiceInk", "com.prakashjoshipax.VoiceInk.dev"].flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0)
        }
    }

    @MainActor static func main() {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if environment["VOICEINK_UNIT_TEST_HOST"] == "1" ||
            ["XCTestBundlePath", "XCTestConfigurationFilePath"].contains(where: { environment[$0]?.contains("VoiceInkTests") == true }) {
            NSApplication.shared.setActivationPolicy(.prohibited)
            UnitTestHost.main()
            return
        }
        // Only an explicit UI test can start the interactive application in this host.
        guard environment["VOICEINK_UI_TEST_HOST"] == "1" else { return }
        #endif
        let restore = FullBackupRestore(locations: .current, settings: .current)
        let lock: FileHandle?
        do {
            let exclusive: Bool
            (lock, exclusive) = try restore.lockForLaunch()
            if exclusive, try restore.hasPendingRestore() {
                // Older releases share the same databases and predate the session lock.
                let anotherCopy = runningCopies.contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
                if anotherCopy {
                    _ = alert(backupText("Restore full backup"), backupText("Quit the other copy of VoiceInk, then reopen this one to restore."))
                    return
                }
                do {
                    switch try restore.applyAtLaunch() {
                    case .none: break
                    case .restored: _ = alert(backupText("Full backup restored"), backupText("VoiceInk is ready to open with your restored data."))
                    case .rolledBack: _ = alert(backupText("Restore interrupted"), backupText("Your previous data has been restored. You can retry the backup from Settings."))
                    }
                } catch {
                    let discard = restore.canDiscard
                    if restore.isPending {
                        let choice = alert(backupText("Could not restore backup"), error.localizedDescription,
                                           alternative: discard ? backupText("Discard prepared restore") : nil)
                        guard discard, choice == .alertSecondButtonReturn else { return }
                        try restore.discardPrepared()
                    } else {
                        _ = alert(backupText("Could not restore backup"), error.localizedDescription)
                    }
                }
            }
            if let lock, flock(lock.fileDescriptor, LOCK_SH) != 0 { throw CocoaError(.fileLocking) }
        } catch {
            _ = alert(backupText("Could not open VoiceInk"), error.localizedDescription)
            return
        }
        withExtendedLifetime(lock) { VoiceInkApp.main() }
    }

    @MainActor private static func alert(_ title: String, _ message: String, alternative: String? = nil) -> NSApplication.ModalResponse {
        NSApplication.shared.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "OK"))
        if let alternative { alert.addButton(withTitle: alternative) }
        return alert.runModal()
    }
}

#if DEBUG
// Hosted unit tests supply their own stores and do not install global shortcuts
// or start the permission checks used by the interactive application.
private struct UnitTestHost: App {
    var body: some Scene { Settings { EmptyView() } }
}
#endif
