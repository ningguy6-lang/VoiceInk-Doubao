import Foundation
import SwiftUI

enum ModeValidationError: Error, Identifiable {
    case emptyName
    case missingTranscriptionModel
    case missingEnhancementModel
    case missingAIProviderForWorkflow(String)
    case emptyCustomCommand
    case scriptParameters(String)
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
        case .scriptParameters: return "scriptParameters"
        case .missingScriptFile: return "missingScriptFile"
        case .duplicateName: return "duplicateName"
        case .duplicateAppTrigger: return "duplicateAppTrigger"
        case .duplicateWebsiteTrigger: return "duplicateWebsiteTrigger"
        }
    }

    var localizedDescription: String {
        switch self {
        case .emptyName:
            return "模式名称不能为空。"
        case .missingTranscriptionModel:
            return "请先选择一个语音识别模型。"
        case .missingEnhancementModel:
            return "请填写 AI 后处理模型 ID。"
        case .missingAIProviderForWorkflow(let workflowTitle):
            return "「\(workflowTitle)」需要先在「模型中心」连接通用大语言模型（如 DeepSeek、OpenAI、Gemini、Ollama 等）。"
        case .emptyCustomCommand:
            return "请先选择快捷指令、本地脚本文件，或填写要执行的脚本代码。"
        case .scriptParameters(let message):
            return message
        case .missingScriptFile(let path):
            return "所选脚本文件不存在：\(path)"
        case .duplicateName(let name):
            return "已存在名为「\(name)」的模式，请更换名称。"
        case .duplicateAppTrigger(let appName, let modeName):
            return "应用「\(appName)」已被模式「\(modeName)」占用。"
        case .duplicateWebsiteTrigger(let website, let modeName):
            return "网站「\(website)」已被模式「\(modeName)」占用。"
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
        validateSettings(config: config, mode: mode, connectedAIProviders: connectedAIProviders) + Self.fileErrors(config)
    }

    static func fileErrors(_ config: ModeConfig) -> [ModeValidationError] {
        guard config.outputMode == .customCommand, config.activeActionLibrary == nil,
              let command = config.customCommand, command.sourceKind == .scriptFile,
              let path = command.trimmedScriptFilePath else { return [] }
        let url = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).resolvingSymlinksInPath()
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true ? [] : [.missingScriptFile(path)]
    }

    func validateSettings(
        config: ModeConfig, mode: ConfigurationMode, connectedAIProviders: [AIProvider]?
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
            let hasGeneralLLM = connectedAIProviders.contains { $0 != .voiceInkRefine }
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
            let library = config.activeActionLibrary
            if library != nil || config.customCommand?.parameterSchema != nil {
                let provider = config.selectedAIProvider.flatMap(AIProvider.init(rawValue:))
                if !config.isAIEnhancementEnabled || provider == nil || provider == .voiceInkRefine ||
                    (connectedAIProviders.map { providers in !providers.contains(where: { $0 == provider }) } ?? false) {
                    let feature = library == nil ? "AI 提取参数" : "智能动作"
                    errors.append(.scriptParameters("请为「\(feature)」选择已连接的通用大模型。"))
                }
            }
            if let library {
                // Allow switching off or removing the last action in an existing mode.
                // An empty library is inert and must never fall back to an older script.
                if let problem = library.problem, mode.isAdding || !library.enabled.isEmpty {
                    errors.append(.scriptParameters(problem))
                }
            } else if let customCommand = config.customCommand, customCommand.isConfigured {
                if let problem = customCommand.parameterProblem {
                    errors.append(.scriptParameters(problem))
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
