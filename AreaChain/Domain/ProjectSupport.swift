import Foundation

/// 应用内版本、支持和关于的稳定入口。问题报告只拼接环境字段，不能把用户正文放进这个类型。
enum ProjectSupport {
    static let repository = URL(string: "https://github.com/AreaSong/AreaChain")!
    static let usageHelp = URL(string: "https://github.com/AreaSong/AreaChain/discussions/categories/q-a")!
    static let featureRequest = URL(string: "https://github.com/AreaSong/AreaChain/discussions/categories/ideas")!
    static let bugReport = URL(string: "https://github.com/AreaSong/AreaChain/issues/new?template=bug-report.yml")!
    static let license = URL(string: "https://github.com/AreaSong/AreaChain/blob/main/LICENSE")!

    struct Environment: Equatable {
        var appVersion: String
        var buildNumber: String
        var macOSVersion: String
        var interfaceLanguage: String

        static func current(locale: Locale) -> Self {
            let bundle = Bundle.main
            return observed(appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                buildNumber: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                system: ProcessInfo.processInfo.operatingSystemVersion, locale: locale)
        }

        static func observed(appVersion: String?, buildNumber: String?, system: OperatingSystemVersion, locale: Locale) -> Self {
            .init(appVersion: version(appVersion, fallback: ""), buildNumber: version(buildNumber, fallback: ""),
                macOSVersion: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
                interfaceLanguage: locale.identifier.hasPrefix("zh") ? "zh-Hans" : "en")
        }

        var versionText: String { "\(appVersion) (\(buildNumber))" }

        func diagnosticValues(unknown: String) -> Self {
            .init(appVersion: Self.version(appVersion, fallback: unknown),
                buildNumber: Self.version(buildNumber, fallback: unknown),
                macOSVersion: Self.version(macOSVersion, fallback: unknown),
                interfaceLanguage: ["en", "zh-Hans"].contains(interfaceLanguage) ? interfaceLanguage : unknown)
        }

        private static func version(_ value: String?, fallback: String) -> String {
            guard let value, (1...40).contains(value.utf8.count) else { return fallback }
            let fields = value.split(separator: ".", omittingEmptySubsequences: false)
            guard fields.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return fallback }
            return value
        }
    }

    enum DiagnosticRole: String { case application, development, testing, isolatedQA, unknown }
    enum DiagnosticStorage: String { case opened, fallback, unknown }
    enum DiagnosticPermission: String { case authorized, denied, notDetermined, limited, unknown }

    struct DiagnosticSnapshot {
        let environment: Environment
        let role: DiagnosticRole
        let storage: DiagnosticStorage
        let calendar: CalendarSyncPhase?
        let notification: DiagnosticPermission

        func text(locale: Locale) -> String {
            let unknown = localized("project.diagnostics.unknown", locale: locale)
            let sync = calendar.map { localized($0.messageKey, locale: locale) } ?? unknown
            return [
                ProjectSupport.environmentReport(environment.diagnosticValues(unknown: unknown)),
                row("role", localized("project.diagnostics.role." + role.rawValue, locale: locale), locale: locale),
                row("storage", localized("project.diagnostics.storage." + storage.rawValue, locale: locale), locale: locale),
                row("sync", sync, locale: locale),
                row("notifications", localized("project.diagnostics.permission." + notification.rawValue, locale: locale), locale: locale)
            ].joined(separator: "\n")
        }

        private func row(_ field: String, _ value: String, locale: Locale) -> String {
            L10n.format("project.diagnostics.field." + field, locale: locale, value)
        }

        private func localized(_ key: String, locale: Locale) -> String {
            L10n.string(String.LocalizationValue(key), locale: locale)
        }
    }

    enum IssueHandoff: Equatable {
        case copied
        case copiedBrowserFailed
        case copyFailed
    }

    /// 标题与 GitHub 问题表单的占位格式一致，不随界面语言改写，方便直接粘贴。
    static func environmentReport(_ environment: Environment) -> String {
        """
        ### 环境 / Environment
        App 版本 / App version: \(environment.appVersion) (\(environment.buildNumber))
        macOS: \(environment.macOSVersion)
        界面语言 / Interface language: \(environment.interfaceLanguage)
        """
    }

    static func issueHandoff(copied: Bool, opened: Bool) -> IssueHandoff {
        guard copied else { return .copyFailed }
        return opened ? .copied : .copiedBrowserFailed
    }
}
