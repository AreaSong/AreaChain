import ApplicationCore
import Foundation

/// 设置选择器与原命令使用同一动作及写入确认；只有命令经历史注册表记录。
@MainActor
final class AppearanceLanguageAction: BaseAction, CoreCommandAction {
    enum Kind: String, CaseIterable {
        case theme, language

        var id: ActionID { .init("pref." + rawValue) }
        var title: (english: String, chinese: String) {
            switch self {
            case .theme: ("Set Appearance Theme", "切换外观主题")
            case .language: ("Set App Language", "切换界面语言")
            }
        }
        var aliases: [String] {
            switch self {
            case .theme: ["theme", "appearance", "外观", "主题"]
            case .language: ["lang", "language", "语言"]
            }
        }
        var options: [String] {
            switch self {
            case .theme: ["value", "mode", "theme"]
            case .language: ["value", "lang", "language"]
            }
        }
        var field: LocalPreferenceField { self == .theme ? .appearance : .language }

        private var target: String { self == .theme ? "外观主题" : "界面语言" }
        private var historyField: String { self == .theme ? "主题" : "语言" }

        func parse(_ token: String, before: LocalPreferenceValue) throws -> LocalPreferenceValue {
            switch before {
            case .appearance(let before):
                switch token {
                case "light", "浅色", "亮色", "日间": return .appearance(.light)
                case "dark", "深色", "暗色", "夜间": return .appearance(.dark)
                case "system", "auto", "跟随系统", "系统": return .appearance(.system)
                case "": return .appearance(before == .system ? .light : before == .light ? .dark : .system)
                default: throw ActionExecutionError.invalidParameterValue(parameter: "theme", value: token)
                }
            case .language(let before):
                switch token {
                case "zh", "zh-hans", "cn", "chinese", "中文", "简体中文": return .language(.chinese)
                case "en", "english", "英文", "英语": return .language(.english)
                case "system", "auto", "跟随系统", "系统": return .language(.system)
                case "": return .language(before == .system ? .chinese : before == .chinese ? .english : .system)
                default: throw ActionExecutionError.invalidParameterValue(parameter: "language", value: token)
                }
            default: throw CoreContentFailure.invalidTarget
            }
        }

        func diff(before: LocalPreferenceValue, after: LocalPreferenceValue) -> ActionDiff {
            .init(actionID: id, actionTitle: title.chinese, targetTitle: target,
                changes: [.init(field: historyField, before: storedText(before), after: storedText(after))])
        }

        private func storedText(_ value: LocalPreferenceValue) -> String {
            if case .string(let text) = value.raw { return text }
            return ""
        }
    }

    private let kind: Kind
    private let preferences: @MainActor () -> AppPreferences
    private let core: CorePreferenceCommandHost?
    private var validateBeforeWrite: (() throws -> Void)?

    init(kind: Kind, preferences: @escaping @MainActor () -> AppPreferences, core: CorePreferenceCommandHost? = nil) {
        self.kind = kind; self.preferences = preferences; self.core = core
        let values = kind == .theme ? "light/dark/system" : "zh/en/system"
        super.init(id: kind.id, englishTitle: kind.title.english, chineseTitle: kind.title.chinese,
            commandNames: kind.aliases, iconName: kind == .theme ? "circle.lefthalf.filled" : "globe", category: .settings,
            parameters: [.init(id: "value", englishName: values, chineseName: values)])
    }

    var registration: CommandRegistration {
        let paths = kind == .theme ? [["theme"], ["主题"], ["appearance"], ["外观"]]
                                  : [["lang"], ["语言"], ["language"]]
        return .init(contract: .init(id: id.rawValue, version: 1), syntax: .init(paths: paths,
            parameters: [.init(key: "argument", type: .text, positional: true)] + kind.options.map { .init(key: $0, type: .text) },
            input: .none, output: .none))
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let core, step.registration == registration else { throw CoreContentFailure.invalidTarget }
        var options: [String: String] = [:]
        for (key, values) in step.parameters {
            guard values.count == 1, case .text(let text) = values[0] else { throw CoreContentFailure.invalidTarget }
            options[key] = text
        }
        let positional = options.removeValue(forKey: "argument").map { [$0] } ?? []
        return core.execute(self, arguments: .init(rawInput: source, commandName: metadata.primaryCommand,
            positional: positional, options: options), source: source)
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        let prefs = preferences()
        let check = {
            if let core = self.core, !core.isCurrent(self) { throw CoreContentFailure.invalidTarget }
            try self.validateBeforeWrite?()
        }
        try check()
        let baseline = try AppearanceLanguageHistory.Baseline(field: kind.field, prefs: prefs)
        guard let before = baseline.value(kind.field) else {
            throw AppearanceLanguageHistory.failure("pref.feedback.readUnavailable", prefs: prefs)
        }
        let token = SettingsAndPrivacyActions.extractValueToken(arguments, keys: kind.options)
        let value: LocalPreferenceValue
        do { value = try kind.parse(token, before: before) }
        catch { throw ActionExecutionError.executionFailed(L10n.string("pref.feedback.invalidValue", locale: prefs.resolvedLocale)) }
        let outcome = baseline.write(value, prefs: prefs, validate: check)
        let result = try AppearanceLanguageFeedback.confirm(outcome, requested: value, prefs: prefs)
        guard let after = AppearanceLanguageHistory.Baseline(confirmed: outcome) else {
            throw AppearanceLanguageHistory.failure("pref.feedback.readUnavailable", prefs: prefs)
        }
        let history = prefs.appearanceLanguageHistory
        guard let transition = history.confirm(before: baseline, after: after, from: before, to: value) else {
            return .init(message: result.summary, recordsHistory: false)
        }
        var replay: String?
        return .init(message: result.summary, diff: kind.diff(before: before, after: value),
            undoClosure: { replay = try history.replay(transition, undo: true, prefs: prefs) },
            redoClosure: { replay = try history.replay(transition, undo: false, prefs: prefs) },
            replayFeedback: { replay })
    }

    func validatingInput<Value>(_ isCurrent: @escaping () -> Bool, perform: () -> Value) -> Value {
        let previous = validateBeforeWrite
        validateBeforeWrite = {
            guard isCurrent() else { throw CoreContentFailure.invalidTarget }
        }
        defer { validateBeforeWrite = previous }
        return perform()
    }

    var inputChangedFeedback: String { L10n.string("pref.feedback.inputChanged", locale: preferences().resolvedLocale) }

    /// Picker 已有类型化值，无需再解析文本，也不占用命令撤销栈。
    func choose(_ value: LocalPreferenceValue, validate: (() throws -> Void)? = nil) -> String? {
        let prefs = preferences()
        do {
            guard value.field == kind.field else { throw CoreContentFailure.invalidTarget }
            let check = {
                if let core = self.core, !core.isCurrent(self) { throw CoreContentFailure.invalidTarget }
                try validate?()
            }
            try check()
            let outcome = prefs.setLocalPreference(value, validateBeforeWrite: check)
            let result = try AppearanceLanguageFeedback.confirm(outcome, requested: value, prefs: prefs)
            prefs.appearanceLanguageHistory.invalidate(value.field)
            return result.warning
        }
        catch { return error.localizedDescription }
    }
}
