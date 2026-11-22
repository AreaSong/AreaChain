import Foundation

/// 用户反馈只承诺本次读回或已确认文件提交；展示失败不回退已经确认的值。
@MainActor
enum AppearanceLanguageFeedback {
    static func confirm(_ outcome: AppPreferences.LocalWrite, requested: LocalPreferenceValue,
                        prefs: AppPreferences) throws -> (summary: String, warning: String?) {
        var warnings: [String] = []
        switch outcome {
        case .legacy(let result):
            guard result.readback == .matches else {
                let key: String
                if result.rejection == .executionInvalidated { key = "pref.feedback.inputChanged" }
                else if result.readback == .unavailable || result.rejection == .unreadableStorage { key = "pref.feedback.readUnavailable" }
                else if result.write == .threw { key = "pref.feedback.writeUnconfirmed" }
                else if result.readback == .differs { key = "pref.feedback.readbackMismatch" }
                else { key = "pref.feedback.notApplied" }
                throw ActionExecutionError.executionFailed(localized(key, prefs: prefs))
            }
            if result.write == .threw { warnings.append("pref.feedback.writeWarning") }
            if result.appearance == .threw { warnings.append("pref.feedback.appearanceWarning") }
            if result.event == .threw { warnings.append("pref.feedback.eventWarning") }
        case .file(let result):
            let record: LocalPreferenceRecord
            let didCommit: Bool
            switch result {
            case .committed(let value): record = value; didCommit = true
            case .noChange(let value): record = value; didCommit = false
            case .committedCleanupPending(let value):
                record = value
                didCommit = true
                warnings.append("pref.feedback.cleanupPending")
            case .unknown:
                throw ActionExecutionError.executionFailed(localized("pref.feedback.writeUnconfirmed", prefs: prefs))
            default:
                throw ActionExecutionError.executionFailed(localized("pref.feedback.notApplied", prefs: prefs))
            }
            guard prefs.committedLocalPreferenceRecord == record, record.values.value(for: requested.field) == requested else {
                throw ActionExecutionError.executionFailed(localized("pref.feedback.readbackMismatch", prefs: prefs))
            }
            if didCommit, let presentation = prefs.localPreferencePresentation(for: record.commitID) {
                if presentation.appearance == .threw { warnings.append("pref.feedback.appearanceWarning") }
                if presentation.event == .threw { warnings.append("pref.feedback.eventWarning") }
            }
        }
        let label = label(requested)
        let key = requested.field == .appearance ? "pref.feedback.themeApplied" : "pref.feedback.languageApplied"
        let summary = L10n.format(key, locale: prefs.resolvedLocale, localized(label, prefs: prefs))
        guard !warnings.isEmpty else { return (summary, nil) }
        let message = ([summary] + warnings.map { localized($0, prefs: prefs) }).joined(separator: " ")
        return (message, message)
    }

    private static func label(_ value: LocalPreferenceValue) -> String {
        switch value {
        case .appearance(let appearance): "appearance." + appearance.rawValue
        case .language(let language): "language." + language.rawValue
        default: ""
        }
    }

    private static func localized(_ key: String, prefs: AppPreferences) -> String {
        L10n.string(String.LocalizationValue(key), locale: prefs.resolvedLocale)
    }
}
