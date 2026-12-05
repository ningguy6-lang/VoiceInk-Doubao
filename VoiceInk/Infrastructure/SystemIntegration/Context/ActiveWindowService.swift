import AppKit
import ApplicationServices
import Foundation
import os

class ActiveWindowService: ObservableObject {
    static let shared = ActiveWindowService()
    @Published var currentApplication: NSRunningApplication?
    private let browserURLService = BrowserURLService.shared

    private let logger = Logger(
        subsystem: "com.prakashjoshipax.voiceink",
        category: "browser.detection"
    )

    private init() {}

    @MainActor
    @discardableResult
    func beginApplyingConfiguration(
        modeId: UUID? = nil,
        shouldApply: @escaping @MainActor () -> Bool = { true }
    ) -> Task<Void, Never> {
        let diagnosticID = UUID().uuidString
        guard shouldApply() else {
            logger.notice("Mode detection id=\(diagnosticID, privacy: .public) result=skipped-inactive-request")
            return Task {}
        }

        if let modeId = modeId,
            let config = ModeManager.shared.getConfiguration(with: modeId)
        {
            ModeManager.shared.setActiveConfiguration(config)
            logger.notice("Mode detection id=\(diagnosticID, privacy: .public) result=explicit-mode mode=\(config.id.uuidString, privacy: .public) name=\(config.name, privacy: .private)")
            return Task {}
        }
        if let modeId {
            logger.notice("Mode detection id=\(diagnosticID, privacy: .public) requestedMode=\(modeId.uuidString, privacy: .public) result=missing-explicit-mode continuing=automatic-detection")
        }

        guard let frontmostApp = NSWorkspace.shared.frontmostApplication,
            let bundleIdentifier = frontmostApp.bundleIdentifier
        else {
            logger.notice("Mode detection id=\(diagnosticID, privacy: .public) result=no-frontmost-app-or-bundle-id")
            return Task {}
        }

        currentApplication = frontmostApp
        let processID = frontmostApp.processIdentifier
        logger.notice(
            "Mode detection id=\(diagnosticID, privacy: .public) app=\(bundleIdentifier, privacy: .public) name=\(frontmostApp.localizedName ?? "unknown", privacy: .private) pid=\(processID, privacy: .public)"
        )
        let appConfig = ModeManager.shared.getConfigurationForApp(bundleIdentifier, diagnosticID: diagnosticID)
        let quickConfig = appConfig ?? ModeManager.shared.getDefaultConfiguration()
        if let quickConfig {
            ModeManager.shared.setActiveConfiguration(quickConfig)
        }
        let source = appConfig != nil ? "app-rule" : (quickConfig != nil ? "default-mode" : "existing-effective-mode")
        let effectiveMode = ModeManager.shared.currentEffectiveConfiguration?.id.uuidString ?? "none"
        logger.notice("Mode detection id=\(diagnosticID, privacy: .public) stage=fallback source=\(source, privacy: .public) mode=\(effectiveMode, privacy: .public)")

        // Skip spawning AppleScript when no enabled mode has URL triggers.
        guard ModeManager.shared.hasEnabledURLTriggers else {
            logger.debug("Mode detection id=\(diagnosticID, privacy: .public) result=website-check-skipped reason=no-enabled-url-triggers")
            return Task {}
        }

        guard let browserType = BrowserType.allCases.first(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            logger.notice("Mode detection id=\(diagnosticID, privacy: .public) result=website-check-skipped reason=app-not-a-supported-browser")
            return Task {}
        }
        logger.notice("Mode detection id=\(diagnosticID, privacy: .public) stage=reading-browser-url browser=\(browserType.displayName, privacy: .public)")

        return Task { [weak self] in
            guard let self else { return }

            do {
                let currentURL = try await self.browserURLService.getCurrentURL(from: browserType, assumeRunning: true)
                await MainActor.run {
                    guard shouldApply() else {
                        self.logger.notice("Mode detection id=\(diagnosticID, privacy: .public) result=discarded-browser-result reason=inactive-request")
                        return
                    }
                    self.logger.notice("Mode detection id=\(diagnosticID, privacy: .public) stage=browser-url-read url=\(currentURL, privacy: .private)")
                    guard let config = ModeManager.shared.getConfigurationForURL(currentURL, diagnosticID: diagnosticID) else {
                        let retainedMode = ModeManager.shared.currentEffectiveConfiguration?.id.uuidString ?? "none"
                        self.logger.notice("Mode detection id=\(diagnosticID, privacy: .public) result=no-website-match retainedMode=\(retainedMode, privacy: .public)")
                        return
                    }
                    ModeManager.shared.setActiveConfiguration(config)
                    self.logger.notice("Mode detection id=\(diagnosticID, privacy: .public) result=website-match mode=\(config.id.uuidString, privacy: .public) name=\(config.name, privacy: .private)")
                }
            } catch is CancellationError {
                self.logger.notice("Mode detection id=\(diagnosticID, privacy: .public) result=cancelled-browser-read")
            } catch {
                let reason = (error as? BrowserURLError).map { String(describing: $0) } ?? "unexpected-error"
                self.logger.error(
                    "Mode detection id=\(diagnosticID, privacy: .public) result=browser-url-failed browser=\(browserType.displayName, privacy: .public) reason=\(reason, privacy: .public) detail=\(String(describing: error), privacy: .private) fallback-retained=true")
            }
        }
    }

    func applyConfiguration(modeId: UUID? = nil) async {
        let task = await MainActor.run {
            beginApplyingConfiguration(modeId: modeId)
        }
        await task.value
    }
}
