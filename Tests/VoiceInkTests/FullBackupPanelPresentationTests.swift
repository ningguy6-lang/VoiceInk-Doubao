import AppKit
import SwiftUI
import XCTest
@testable import VoiceInk

final class FullBackupPanelPresentationTests: XCTestCase {
    @MainActor func testSettingsAndFirstLaunchRenderDistinctBackupPanels() throws {
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let locations = FullBackupLocations(appData: root.appendingPathComponent("data"), otherFolders: [:],
                                           restoreDirectory: root.appendingPathComponent("restore"))
        let store = FullBackupRestore(locations: locations, settings: FullBackupSettings(
            capture: { throw FullBackupError.storageUnavailable }, replace: { _ in XCTFail("Unexpected restore") }))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id); try? FileManager.default.removeItem(at: root) }
        var snapshots: [Data] = []
        for onboarding in [false, true] {
            let action: (() throws -> Void)? = onboarding ? nil : {}
            let view = FullBackupView(restore: store, saveChanges: action)
                .defaultAppStorage(defaults)
                .background(Color(nsColor: .windowBackgroundColor))
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 580), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            XCTAssertGreaterThanOrEqual(image.pixelsWide, 560)
            XCTAssertGreaterThanOrEqual(image.pixelsHigh, 580)
            snapshots.append(png)
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = onboarding ? "First launch restore" : "Settings backup"
            attachment.lifetime = .keepAlways
            add(attachment)

            window.close()
        }
        XCTAssertTrue(snapshots[0] != snapshots[1], "First launch must start on restore, while settings opens the backup form")
    }
}
