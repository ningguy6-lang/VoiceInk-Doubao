// Adapted from Beingpax/VoiceInk v2.30, GPL-3.0. Modified 2026-12-12.
import SwiftUI

enum AudioAnchor: Hashable { case input, bluetooth, sounds, media }
enum ShortcutAnchor: Hashable { case recording, inSession, recent, reference }

enum AppSearchDestination: Hashable {
    case page, dictionarySettings, historySettings, modelSettings
    case settings(SettingsTab)
    case audio(AudioAnchor)
    case shortcuts(ShortcutAnchor)
    case mode(UUID)
    case provider(String)
    case billing
    case modelFilter(ModelFilter)
    case localModel(String)
}

struct AppSearchResult: Identifiable {
    let title: String
    let page: ViewType
    let destination: AppSearchDestination
    let keywords: String
    var id: String { "\(page.rawValue)|\(title)|\(destination)" }

    init(_ page: ViewType, _ title: String, _ destination: AppSearchDestination = .page, _ keywords: String = "") {
        self.page = page
        self.title = title
        self.destination = destination
        self.keywords = keywords
    }
}

/// Only public feature labels, model display names and mode names enter the in-memory index.
enum AppSearchIndex {
    static let features: [AppSearchResult] =
        ViewType.allCases.filter { $0 != .shortcuts }.map { .init($0, $0.title, .page, $0.rawValue) } + [
            .init(.audio, "开始与结束提示音 · 音量", .audio(.sounds), "录音声音 自定义 sound volume"),
            .init(.audio, "蓝牙麦克风预热", .audio(.bluetooth), "AirPods 蓝牙耳机 待机 Bluetooth"),
            .init(.audio, "麦克风选择与优先级", .audio(.input), "录音 输入设备 microphone"),
            .init(.audio, "录音期间静音与媒体暂停", .audio(.media), "音乐 恢复播放 延迟"),
            .init(.history, "识别原文与历史清理", .historySettings, "保存 删除 自动 录音 对比改动 隐私 raw"),
            .init(.settings, "输入失败时复制转写结果", .settings(.pasting), "剪贴板 文字 粘贴 输入 键入 自动发送 智能标点 paste clipboard"),
            .init(.settings, "外观、语言与录音条", .settings(.interface), "深色 浅色 界面 刘海 实时显示"),
            .init(.settings, "通用与备份", .settings(.general), "WebDAV 加密 恢复 导出 导入 登录 开机 菜单栏 backup"),
            .init(.settings, "诊断与系统信息", .settings(.diagnostics), "权限 日志"),
            .init(.models, "模型高级设置", .modelSettings, "预热 缓存 卸载"),
            .init(.models, "余额与费用", .billing, "账单 消费 开销 额度 花费 多少钱 billing balance costs 豆包 火山引擎 " +
                  BillingProvider.allCases.map(\.rawValue).joined(separator: " ")),
            .init(.models, "AI 后处理", .modelFilter(.aiEnhancement), "润色 翻译 Refine Ollama CLI"),
            .init(.models, "自定义接口", .modelFilter(.custom), "自定义模型 API 兼容 OpenAI"),
            .init(.modes, "模式与处理流程", .page, "提示词 翻译 语音指令 触发 应用 网址 智能动作 动作库 AI 自动选择 脚本 快捷指令 文字预览 JSON"),
            .init(.dictionary, "词典设置与自动学习", .dictionarySettings, "自动纠错 词汇 审核 自动学习"),
            .init(.modes, "模式快捷键", .page, "专属键 专属快捷键 专属录音键 模式键位 触发方式 绑定 模式录音键 独立手势 恢复跟随"),
            .init(.shortcuts, "通用快捷键", .shortcuts(.recording), "全局快捷键 Shortcuts 主录音键 主录音快捷键 副录音快捷键 备用键 备用录音键 默认手势 录音手势 第二下按住说话 双击启动 双击间隔 连按 免提 Fn 鼠标侧键"),
            .init(.shortcuts, "指令切分与取消录音", .shortcuts(.inSession), "录音中 Esc 语音指令 分段 回车发送"),
            .init(.shortcuts, "常用操作", .shortcuts(.recent), "上一次录音 重新识别 重试 粘贴上次 识别原文 AI 处理结果 快速历史 快速添加词典"),
            .init(.shortcuts, "录音中切换模式", .shortcuts(.reference), "模式按键速查 临时切换 数字键 组合键"),
            .init(.insights, "活跃时段与模型耗时", .page, "节省时间 效率 趋势 热力图 延迟"),
        ]

    static func results(for query: String, library: [AppSearchResult]) -> [AppSearchResult] {
        let tokens = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return Array(features.prefix(8)) }
        return (features + library).compactMap { entry -> (AppSearchResult, Int)? in
            let title = fold(entry.title)
            let haystack = [title, fold(entry.page.title), fold(entry.keywords)].joined(separator: " ")
            guard tokens.allSatisfy({ haystack.contains($0) }) else { return nil }
            let score = tokens.reduce(0) { sum, token in
                sum + (title == token ? 12 : title.hasPrefix(token) ? 6 : title.contains(token) ? 3 : 1)
            }
            return (entry, score)
        }.sorted {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.title.localizedStandardCompare($1.0.title) == .orderedAscending
        }.map(\.0)
    }

    static func matches(_ text: String, query: String) -> Bool {
        let value = fold(text)
        return fold(query).split(whereSeparator: \.isWhitespace).allSatisfy { value.contains($0) }
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }
}
