import Foundation
import SwiftUI

enum ModeValidationError: Error, Identifiable {
    case emptyName
    case missingTranscriptionModel
    case missingEnhancementModel
    case missingAIProviderForWorkflow(String)
    case emptyCustomCommand
    case missingScriptFile(String)
    case duplicateName(String)
    case duplicateAppTrigger(String, String)  // (app name, existing mode name)
    case duplicateWebsiteTrigger(String, String)  // (website, existing mode name)

    var id: String {
        switch self {
        case .emptyName: return "emptyName"
        case .missingTranscriptionModel: return "missingTranscriptionModel"
        case .missingEnhancementModel: return "missingEnhancementModel"
        case .missingAIProviderForWorkflow: return "missingAIProviderForWorkflow"
        case .emptyCustomCommand: return "emptyCustomCommand"
        case .missingScriptFile: return "missingScriptFile"
        case .duplicateName: return "duplicateName"
        case .duplicateAppTrigger: return "duplicateAppTrigger"
        case .duplicateWebsiteTrigger: return "duplicateWebsiteTrigger"
        }
    }

    var localizedDescription: String {
        switch self {
        case .emptyName:
            return String(localized: "Mode name cannot be empty.")
        case .missingTranscriptionModel:
            return String(localized: "A transcription model must be selected.")
        case .missingEnhancementModel:
            return String(localized: "Enter a model ID for AI enhancement.")
        case .missingAIProviderForWorkflow(let workflowTitle):
            return "「\(workflowTitle)」需要先在「AI 模型」页面连接通用大语言模型（如 DeepSeek、OpenAI、Gemini、Ollama 等）。"
        case .emptyCustomCommand:
            return "请先选择快捷指令、本地脚本文件，或填写要执行的脚本代码。"
        case .missingScriptFile(let path):
            return "所选脚本文件不存在：\(path)"
        case .duplicateName(let name):
            return String(
                format: String(localized: "A mode with the name '%@' already exists."),
                name
            )
        case .duplicateAppTrigger(let appName, let modeName):
            return String(
                format: String(localized: "The app '%@' is already configured in the '%@' mode."),
                appName,
                modeName
            )
        case .duplicateWebsiteTrigger(let website, let modeName):
            return String(
                format: String(localized: "The website '%@' is already configured in the '%@' mode."),
                website,
                modeName
            )
        }
    }
}

struct ModeValidator {
    private let modeManager: ModeManager

    init(modeManager: ModeManager) {
        self.modeManager = modeManager
    }

    func validateForSave(
        config: ModeConfig,
        mode: ConfigurationMode,
        connectedAIProviders: [AIProvider]? = nil
    ) -> [ModeValidationError] {
        var errors: [ModeValidationError] = []

        if config.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append(.emptyName)
        }

        if config.selectedTranscriptionModelName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            errors.append(.missingTranscriptionModel)
        }

        let workflow = config.workflowKind
        if let connectedAIProviders, workflow.requiresAI {
            let resolvedProvider = config.selectedAIProvider.flatMap(AIProvider.init(rawValue:))
                ?? connectedAIProviders.first
            let isProviderConnected = resolvedProvider.map { connectedAIProviders.contains($0) } ?? false
            let hasGeneralLLM = !connectedAIProviders.filter { $0 != .voiceInkRefine }.isEmpty
            if !isProviderConnected
                || (workflow.requiresGeneralLLM && (!hasGeneralLLM || resolvedProvider == .voiceInkRefine))
            {
                errors.append(.missingAIProviderForWorkflow(workflow.title))
            }
        }

        if config.isAIEnhancementEnabled,
            let providerName = config.selectedAIProvider,
            let provider = AIProvider(rawValue: providerName),
            provider.supportsCustomModelID,
            config.selectedAIModel?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
        {
            errors.append(.missingEnhancementModel)
        }

        if config.outputMode == .customCommand {
            if let customCommand = config.customCommand, customCommand.isConfigured {
                if customCommand.sourceKind == .scriptFile,
                    let path = customCommand.trimmedScriptFilePath
                {
                    let expandedPath = NSString(string: path).expandingTildeInPath
                    var isDir: ObjCBool = false
                    if !FileManager.default.fileExists(atPath: expandedPath, isDirectory: &isDir) || isDir.boolValue {
                        errors.append(.missingScriptFile(path))
                    }
                }
            } else {
                errors.append(.emptyCustomCommand)
            }
        }

        let isDuplicateName = modeManager.configurations.contains { existingConfig in
            if case .edit(let editConfig) = mode, existingConfig.id == editConfig.id {
                return false
            }
            return existingConfig.name == config.name
        }

        if isDuplicateName {
            errors.append(.duplicateName(config.name))
        }

        for appConfig in config.allAppConfigs {
            for existingConfig in modeManager.configurations {
                if case .edit(let editConfig) = mode, existingConfig.id == editConfig.id {
                    continue
                }

                if existingConfig.allAppConfigs.contains(where: { $0.bundleIdentifier == appConfig.bundleIdentifier }) {
                    errors.append(.duplicateAppTrigger(appConfig.appName, existingConfig.name))
                }
            }
        }

        for urlConfig in config.allURLConfigs {
            let cleanedURL = modeManager.cleanURL(urlConfig.url)

            for existingConfig in modeManager.configurations {
                if case .edit(let editConfig) = mode, existingConfig.id == editConfig.id {
                    continue
                }

                if existingConfig.allURLConfigs.contains(where: { modeManager.cleanURL($0.url) == cleanedURL }) {
                    errors.append(.duplicateWebsiteTrigger(cleanedURL, existingConfig.name))
                }
            }
        }

        return errors
    }
}

extension View {
    func modeValidationAlert(
        errors: [ModeValidationError],
        isPresented: Binding<Bool>
    ) -> some View {
        self.alert(
            "Cannot Save Mode",
            isPresented: isPresented,
            actions: {
                Button("OK", role: .cancel) {}
            },
            message: {
                if let firstError = errors.first {
                    Text(firstError.localizedDescription)
                } else {
                    Text("Please fix the validation errors before saving.")
                }
            }
        )
    }
}
