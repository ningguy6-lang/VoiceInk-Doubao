import AppKit
import Darwin
import SwiftUI
import os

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
        #if LOCAL_BUILD && !DEBUG
        let selfTest = CommandLine.arguments.contains("--verify-local-integrity")
        do {
            try ReleaseIntegrity.verify()
            if selfTest { return }
        } catch {
            if selfTest { exit(EXIT_FAILURE) }
            _ = alert("无法验证 VoiceInk", error.localizedDescription)
            return
        }
        #endif
        let restore = FullBackupRestore(locations: .current, settings: .current)
        let lock: FileHandle?
        do {
            let exclusive: Bool
            (lock, exclusive) = try restore.lockForLaunch()
            #if LOCAL_BUILD
            let requested = CommandLine.arguments.contains("--enable-1password")
            if requested && exclusive {
                UserDefaults.standard.set(true, forKey: KeychainService.setupPreference)
            }
            guard unlockBeforeLaunch(recovery: restore.recoveryCredentialDirectory) else { return }
            #endif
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

    #if LOCAL_BUILD
    /// App.main is synchronous and all providers read settings during init.
    /// Pump the startup run loop while the system's authentication UI is active.
    @MainActor private static func unlockBeforeLaunch(recovery: URL?) -> Bool {
        while true {
            let result = OSAllocatedUnfairLock<Result<Void, Error>?>(initialState: nil)
            Task.detached(priority: .userInitiated) {
                do {
                    try await KeychainService.shared.prepareLocalCredentials(
                        using: .live, enable: false, recoveryDirectory: recovery
                    )
                    result.withLock { $0 = .success(()) }
                } catch {
                    result.withLock { $0 = .failure(error) }
                }
            }
            while result.withLock({ $0 == nil }) {
                if !RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) {
                    Thread.sleep(forTimeInterval: 0.015)
                }
            }
            let log = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "CredentialProtection")
            guard case .failure(let error) = result.withLock({ $0 }) else {
                if KeychainService.shared.isProtected { log.notice("Credential store unlocked") }
                return true
            }
            log.error("Credential store locked. Waiting for user action.")
            NSApplication.shared.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "VoiceInk 凭据尚未解锁"
            alert.informativeText = (error as? CredentialProtectionError)?.localizedDescription
                ?? "无法安全读取本机凭据。请检查文件及访问权限。"
            alert.addButton(withTitle: "重试")
            alert.addButton(withTitle: "退出")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }
    }
    #endif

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
