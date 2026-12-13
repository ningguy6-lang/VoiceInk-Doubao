// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// One editing lifetime per workbench tab. The editor checks static rules
/// once per revision and rechecks mutable inputs before committing a change.
@Observable @MainActor
final class ModeEditorSession {
    private let mode: ConfigurationMode
    private let manager: ModeManager
    private let validator: ModeValidator
    var draft: ModeConfigDraft {
        didSet { cached = nil }
    }
    private(set) var saved: ModeConfigDraft?
    private(set) var errors: [ModeValidationError] = []
    private(set) var prepared = false

    private struct Validation {
        let providers: [AIProvider]
        let revision: UInt64
        let candidate: ModeConfig
        let errors: [ModeValidationError]
    }

    @ObservationIgnored private var cached: Validation?
    @ObservationIgnored private var pending: Task<Void, Never>?

    init(mode: ConfigurationMode, manager: ModeManager) {
        self.mode = mode
        self.manager = manager
        self.validator = ModeValidator(modeManager: manager)
        self.draft = ModeConfigDraft(mode: mode, modeManager: manager)
    }

    func begin(providers: [AIProvider]) {
        saved = draft
        prepared = true
        validate(providers: providers)
    }

    func syncDefault(_ value: Bool) {
        draft.isDefault = value
        saved?.isDefault = value
    }

    @discardableResult
    func validate(providers: [AIProvider]) -> ModeConfig {
        let result: Validation
        if let cached, cached.providers == providers, cached.revision == manager.configurationRevision {
            result = cached
        } else {
            var config = draft.makeConfig(mode: mode)
            if !mode.isAdding, let latest = manager.getConfiguration(with: config.id) {
                config.isEnabled = config.isDefault || latest.isEnabled
            }
            result = Validation(
                providers: providers, revision: manager.configurationRevision, candidate: config,
                errors: validator.validateSettings(config: config, mode: mode, connectedAIProviders: providers)
            )
            cached = result
        }
        errors = result.errors + ModeValidator.fileErrors(result.candidate)
        return result.candidate
    }

    func schedule(providers: @escaping @MainActor () -> [AIProvider]) {
        cancelSave()
        guard prepared, !mode.isAdding, saved != draft, errors.isEmpty else { return }
        pending = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            self?.flush(providers: providers())
        }
    }

    func cancelSave() {
        pending?.cancel()
        pending = nil
    }

    func flush(providers: [AIProvider]) {
        cancelSave()
        guard prepared, !mode.isAdding, saved != draft,
              manager.getConfiguration(with: draft.id) != nil else { return }
        let candidate = validate(providers: providers)
        guard errors.isEmpty else { return }
        manager.updateConfiguration(candidate)
        saved = draft
    }

    func revert(providers: [AIProvider]) {
        cancelSave()
        guard let latest = manager.getConfiguration(with: draft.id) else { return }
        draft = ModeConfigDraft(mode: .edit(latest), modeManager: manager)
        begin(providers: providers)
    }

    /// An explicit rename can be saved while a different section is invalid.
    func updateIdentity(_ change: (inout ModeConfigDraft) -> Void) {
        change(&draft)
        guard !mode.isAdding, var baseline = saved, var config = manager.getConfiguration(with: draft.id) else { return }
        change(&baseline)
        guard baseline != saved else { return }
        baseline.applyIdentity(to: &config)
        manager.updateConfiguration(config)
        saved = baseline
    }
}
