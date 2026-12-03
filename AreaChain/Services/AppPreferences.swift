import AppKit
import Foundation
import Observation
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case chinese
    case english

    var id: String { rawValue }

    func resolvedCode(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch self {
        case .chinese:
            return "zh-Hans"
        case .english:
            return "en"
        case .system:
            let first = preferredLanguages.first ?? "en"
            if first.hasPrefix("zh") { return "zh-Hans" }
            return "en"
        }
    }

    var resolvedLocale: Locale {
        Locale(identifier: resolvedCode())
    }
}

enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var resolvedColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// 列表与卡片过长内容放不下一行时的省略位置。气泡预览始终从内容开头完整显示。
enum ContentTruncation: String, CaseIterable, Identifiable, Sendable {
    case tail
    case middle

    var id: String { rawValue }

    var textTruncation: Text.TruncationMode {
        self == .middle ? .middle : .tail
    }
}

typealias QuadrantTitleTruncation = ContentTruncation

/// 月历布局模式：左右分栏（专注当日）或完整平铺（全月鸟瞰）
enum CalendarMonthLayoutMode: String, CaseIterable, Identifiable, Sendable {
    case split
    case full

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .split: "calendar.layout.split"
        case .full: "calendar.layout.full"
        }
    }

    var icon: String {
        switch self {
        case .split: "rectangle.split.2x1"
        case .full: "rectangle.split.1x2"
        }
    }
}

@Observable
@MainActor
final class AppPreferences {
    static let shared = AppPreferences(effects: .live)

    nonisolated static let languageKey = "areachain.prefs.language"
    nonisolated static let appearanceKey = "areachain.prefs.appearance"
    nonisolated static let quadrantTitleTruncationKey = "areachain.prefs.quadrantTitleTruncation"
    nonisolated static let contentTruncationKey = quadrantTitleTruncationKey
    nonisolated static let stampCaptureAppKey = "areachain.prefs.stampCaptureApp"
    static let syncCalendarEventsKey = "areachain.prefs.syncCalendarEvents"
    static let isTagsExpandedKey = "areachain.prefs.isTagsExpanded"
    static let expandSubtasksByDefaultKey = "areachain.prefs.expandSubtasksByDefault"
    static let boardFiltersKey = "areachain.prefs.boardFilters"
    static let calendarMonthLayoutModeKey = "areachain.prefs.calendarMonthLayoutMode"

    private let defaults: UserDefaults
    private var isLoading = true

    @ObservationIgnored private var localState: LocalPreferencePublishedState
    @ObservationIgnored private let localStorage: LocalPreferenceStorage?
    @ObservationIgnored private let fileStore: LocalPreferenceFileStore?
    @ObservationIgnored private let effects: LocalPreferenceEffects
    private let presentations: LocalPreferencePresentationLedger
    @ObservationIgnored private var revisions: [LocalPreferenceField: UInt64] = [:]
    @ObservationIgnored private var historyRevisions: [LocalPreferenceField: UInt64] = [:]
    @ObservationIgnored let appearanceLanguageHistory = AppearanceLanguageHistory()
    @ObservationIgnored private var isApplyingLocalSetting = false
    let localPreferenceSource: LocalPreferenceSource
    let ordinaryWindowSuite: String?
    let ordinaryShortcuts: OrdinaryShortcutPreferences?
    var ordinarySearchShortcut: OrdinarySearchShortcut? { ordinaryShortcuts?[.search] }
    private(set) var localPreferenceBackend: LocalPreferenceBackendState
    private(set) var lastLocalPreferenceCommit: LocalPreferenceFileCommit?
    private(set) var lastLocalPreferenceRecovery: LocalPreferenceFileRecovery?
    private(set) var startupAppearance: PreferenceCallOutcome = .notCalled
    let startupEvent: PreferenceCallOutcome = .notCalled

    var usesLegacyLocalPreferences: Bool { fileStore == nil }
    var canWriteLocalPreferences: Bool { localPreferenceBackend.canWrite }
    var committedLocalPreferenceRecord: LocalPreferenceRecord? {
        access(keyPath: \.committedLocalPreferenceRecord)
        return localState.record
    }

    /// 显式权威读取不发布、不刷新草稿，也不尝试恢复；组准备只调用一次。
    func readLocalPreferenceRecord() -> LocalPreferenceFileRead {
        guard let fileStore else { return .unavailable(.invalidRequest) }
        return fileStore.read()
    }

    var language: AppLanguage {
        get { observeLocalPreference(\.language); return localState.values.language }
        set { setLocalPreference(.language(newValue)) }
    }

    var appearance: AppAppearance {
        get { observeLocalPreference(\.appearance); return localState.values.appearance }
        set { setLocalPreference(.appearance(newValue)) }
    }

    var quadrantTitleTruncation: QuadrantTitleTruncation {
        get { observeLocalPreference(\.quadrantTitleTruncation); return localState.values.quadrantTitleTruncation }
        set { setLocalPreference(.quadrantTitleTruncation(newValue)) }
    }

    var contentTruncation: ContentTruncation {
        get { quadrantTitleTruncation }
        set { quadrantTitleTruncation = newValue }
    }

    var stampCaptureApp: Bool {
        get { observeLocalPreference(\.stampCaptureApp); return localState.values.stampCaptureApp }
        set { setLocalPreference(.stampCaptureApp(newValue)) }
    }

    var syncCalendarEvents: Bool {
        didSet {
            guard !isLoading else { return }
            defaults.set(syncCalendarEvents, forKey: Self.syncCalendarEventsKey)
            notifyChange()
        }
    }

    var isTagsExpanded: Bool {
        didSet {
            guard !isLoading else { return }
            defaults.set(isTagsExpanded, forKey: Self.isTagsExpandedKey)
            notifyChange()
        }
    }

    var expandSubtasksByDefault: Bool {
        didSet {
            guard !isLoading else { return }
            defaults.set(expandSubtasksByDefault, forKey: Self.expandSubtasksByDefaultKey)
            notifyChange()
        }
    }

    var calendarMonthLayoutMode: CalendarMonthLayoutMode {
        didSet {
            guard !isLoading else { return }
            defaults.set(calendarMonthLayoutMode.rawValue, forKey: Self.calendarMonthLayoutModeKey)
            notifyChange()
        }
    }

    var resolvedLocale: Locale { language.resolvedLocale }

    var resolvedColorScheme: ColorScheme? { appearance.resolvedColorScheme }

    /// 普通候选只接由此构造的独立域，UserDefaults 实例身份不能证明所属域。
    static func ordinaryWindow(reopening previous: AppPreferences? = nil) throws -> AppPreferences {
        let prefix = "AreaChain.OrdinaryWindow."
        let suite = previous?.ordinaryWindowSuite ?? (prefix + UUID().uuidString)
        guard AppStartup.requireAllowed() == .testing, previous == nil || previous?.ordinaryWindowSuite == suite,
              suite.hasPrefix(prefix), UUID(uuidString: String(suite.dropFirst(prefix.count))) != nil,
              let defaults = UserDefaults(suiteName: suite) else {
            throw AppLaunchPolicy.Rejection.testRuntime
        }
        return .init(defaults: defaults, localStorage: nil, effects: nil, ordinaryWindowSuite: suite)
    }

    static func ordinaryApplicationWindow() throws -> AppPreferences {
        try AppStartup.requireOrdinaryApplicationSource()
        guard let identifier = AppStartup.evidence.bundleIdentifier else { throw AppLaunchPolicy.Rejection.buildIdentity }
        let suite = identifier + ".OrdinaryWorkspace"
        guard let defaults = UserDefaults(suiteName: suite) else { throw OrdinaryWorkspaceLaunchFailure.preferences }
        let storage = LocalPreferenceStorage(defaults: defaults, persistentDomain: suite)
        guard try LocalPreferenceField.allCases.allSatisfy({ try storage.read($0).canonicalValue(for: $0) != nil }) else {
            throw OrdinaryWorkspaceLaunchFailure.preferences
        }
        return .init(defaults: defaults, localStorage: storage, effects: .isolated, ordinaryWindowSuite: suite)
    }

    convenience init(defaults: UserDefaults = .standard, localStorage: LocalPreferenceStorage? = nil,
                     effects: LocalPreferenceEffects? = nil) {
        self.init(defaults: defaults, localStorage: localStorage, effects: effects, ordinaryWindowSuite: nil)
    }

    private init(defaults: UserDefaults, localStorage: LocalPreferenceStorage?, effects: LocalPreferenceEffects?, ordinaryWindowSuite: String?) {
        self.defaults = defaults
        self.ordinaryWindowSuite = ordinaryWindowSuite
        ordinaryShortcuts = ordinaryWindowSuite.map { OrdinaryShortcutPreferences(defaults: defaults, suite: $0) }
        let storage = localStorage ?? LocalPreferenceStorage(defaults: defaults)
        self.localStorage = storage
        fileStore = nil
        self.effects = effects ?? .isolated
        presentations = LocalPreferencePresentationLedger(effects: effects ?? .isolated)
        localPreferenceBackend = .legacy
        localPreferenceSource = LocalPreferenceSource(instanceID: UUID(), storageID: storage.identity)
        var values = LocalPreferenceValues.legacyDefaults
        for field in LocalPreferenceField.allCases {
            values.set(((try? storage.read(field)) ?? .unavailable).initialValue(for: field))
        }
        localState = .legacy(values)
        syncCalendarEvents = defaults.bool(forKey: Self.syncCalendarEventsKey)
        isTagsExpanded = defaults.object(forKey: Self.isTagsExpandedKey) as? Bool ?? true
        expandSubtasksByDefault = defaults.object(forKey: Self.expandSubtasksByDefaultKey) as? Bool ?? false
        if let raw = defaults.string(forKey: Self.calendarMonthLayoutModeKey),
           let mode = CalendarMonthLayoutMode(rawValue: raw) {
            calendarMonthLayoutMode = mode
        } else {
            calendarMonthLayoutMode = .split
        }
        isLoading = false
        self.effects.projectLanguage(values.language, .initial)
        startupAppearance = applyAppAppearance()
    }

    /// 显式隔离装配；defaults 只服务尚未迁移的偏好，四项没有旧键存储依赖。
    init(defaults: UserDefaults, fileStore: LocalPreferenceFileStore, startup: LocalPreferenceMigrationResult,
         effects: LocalPreferenceEffects) {
        self.defaults = defaults
        ordinaryWindowSuite = nil
        ordinaryShortcuts = nil
        localStorage = nil
        self.fileStore = fileStore
        self.effects = effects
        presentations = LocalPreferencePresentationLedger(effects: effects)
        localPreferenceSource = LocalPreferenceSource(instanceID: UUID(), storageID: ObjectIdentifier(fileStore))
        let loaded = LocalPreferenceLoad.initial(startup, store: fileStore)
        localState = loaded.published
        localPreferenceBackend = loaded.backend
        syncCalendarEvents = defaults.bool(forKey: Self.syncCalendarEventsKey)
        isTagsExpanded = defaults.object(forKey: Self.isTagsExpandedKey) as? Bool ?? true
        expandSubtasksByDefault = defaults.object(forKey: Self.expandSubtasksByDefaultKey) as? Bool ?? false
        if let raw = defaults.string(forKey: Self.calendarMonthLayoutModeKey),
           let mode = CalendarMonthLayoutMode(rawValue: raw) {
            calendarMonthLayoutMode = mode
        } else {
            calendarMonthLayoutMode = .split
        }
        isLoading = false
        effects.projectLanguage(loaded.published.values.language, .initial)
        startupAppearance = applyAppAppearance()
    }

    @discardableResult
    func applyAppAppearance() -> PreferenceCallOutcome {
        call { try effects.applyAppearance(appearance) }
    }

    /// 每次都重新读注入存储。运行内修订不能替代原始键核验，也不能检测外部 ABA。
    func readLocalSetting(_ field: LocalPreferenceField) -> LocalPreferenceSnapshot {
        let raw = (try? localStorage?.read(field)) ?? .unavailable
        return LocalPreferenceSnapshot(source: localPreferenceSource, field: field,
            revision: revisions[field, default: 0], value: localValue(field), raw: raw, historyRevision: historyRevisions[field, default: 0])
    }

    /// 保留旧 Binding 的同值写入/通知；命令的目标已满足判断不在这里做。
    /// matches 仅表示同句柄当前可见值一致，不保证磁盘耐久或跨进程原子性。
    @discardableResult
    func applyLocalSetting(_ value: LocalPreferenceValue, expecting expected: LocalPreferenceSnapshot? = nil,
                           validateBeforeWrite: (() throws -> Void)? = nil) -> LocalPreferenceWriteResult {
        guard let localStorage else {
            return LocalPreferenceWriteResult(requested: value, before: nil, after: nil, rejection: .unsupportedBackend)
        }
        guard !isApplyingLocalSetting else {
            return LocalPreferenceWriteResult(requested: value, before: nil, after: nil, rejection: .reentrant)
        }
        isApplyingLocalSetting = true
        defer { isApplyingLocalSetting = false }
        let before = readLocalSetting(value.field)
        guard before.raw != .unavailable else {
            return LocalPreferenceWriteResult(requested: value, before: before, after: nil, rejection: .unreadableStorage)
        }
        if let expected, before != expected {
            return LocalPreferenceWriteResult(requested: value, before: before, after: nil, rejection: .snapshotChanged)
        }
        do { try validateBeforeWrite?() } catch {
            return LocalPreferenceWriteResult(requested: value, before: before, after: nil, rejection: .executionInvalidated)
        }
        let write = call { try localStorage.write(value) }
        // 即使注入写入抛错也可能已有副作用，必须使旧字段证据失效。
        revisions[value.field, default: 0] += 1
        let raw = (try? localStorage.read(value.field)) ?? .unavailable
        let matches = raw == value.raw
        // 已知未改变原值的失败只推进尝试修订，不使原应用历史失效。
        if matches || raw != before.raw { historyRevisions[value.field, default: 0] += 1 }
        if matches { updateLocalValue(value) }
        let after = LocalPreferenceSnapshot(source: localPreferenceSource, field: value.field,
            revision: revisions[value.field, default: 0], value: localValue(value.field), raw: raw,
            historyRevision: historyRevisions[value.field, default: 0])
        var result = LocalPreferenceWriteResult(requested: value, before: before, after: after, write: write,
            readback: matches ? .matches : raw == .unavailable ? .unavailable : .differs)
        guard matches else { return result }
        if value.field == .appearance { result.appearance = applyAppAppearance() }
        let change = LocalPreferenceChange(source: localPreferenceSource, field: value.field, revision: after.revision)
        result.event = call { try effects.post(Notification(name: .localPreferenceDidChange, object: change)) }
        return result
    }

    private func localValue(_ field: LocalPreferenceField) -> LocalPreferenceValue {
        switch field {
        case .language: return .language(language)
        case .appearance: return .appearance(appearance)
        case .quadrantTitleTruncation: return .quadrantTitleTruncation(quadrantTitleTruncation)
        case .stampCaptureApp: return .stampCaptureApp(stampCaptureApp)
        }
    }

    private func updateLocalValue(_ value: LocalPreferenceValue) {
        var values = localState.values
        values.set(value)
        // 旧后端仍只使该字段的观察失效，避免无关赋值重绘语言/外观消费者。
        switch value.field {
        case .language:
            effects.projectLanguage(values.language, .changed)
            withMutation(keyPath: \.language) { localState = .legacy(values) }
        case .appearance: withMutation(keyPath: \.appearance) { localState = .legacy(values) }
        case .quadrantTitleTruncation: withMutation(keyPath: \.quadrantTitleTruncation) { localState = .legacy(values) }
        case .stampCaptureApp: withMutation(keyPath: \.stampCaptureApp) { localState = .legacy(values) }
        }
    }

    private func observeLocalPreference<Value>(_ legacyPath: KeyPath<AppPreferences, Value>) {
        if usesLegacyLocalPreferences { access(keyPath: legacyPath) }
        else { access(keyPath: \.committedLocalPreferenceRecord) }
    }

    enum LocalWrite {
        case legacy(LocalPreferenceWriteResult), file(LocalPreferenceFileCommit)
    }

    @discardableResult
    func setLocalPreference(_ value: LocalPreferenceValue, expecting expected: LocalPreferenceSnapshot? = nil,
                            validateBeforeWrite: (() throws -> Void)? = nil) -> LocalWrite {
        if usesLegacyLocalPreferences {
            return .legacy(applyLocalSetting(value, expecting: expected, validateBeforeWrite: validateBeforeWrite))
        }
        guard !isApplyingLocalSetting else { return .file(.notCommitted(.reentrant)) }
        guard let baseline = committedLocalPreferenceRecord else {
            return .file(.recoveryRequired(localPreferenceBackend.blockedRead))
        }
        return .file(applyLocalPreferences(basedOn: baseline, changes: [value], validateBeforeCommit: validateBeforeWrite))
    }

    /// 后续组适配的窄入口；一次后端 commit，文件结果不转换成 UserDefaults 读回事实。
    @discardableResult
    func applyLocalPreferences(basedOn baseline: LocalPreferenceRecord,
                               changes: [LocalPreferenceValue],
                               validateBeforeCommit: (() throws -> Void)? = nil,
                               recordCommit: ((LocalPreferenceFileCommit) -> Void)? = nil) -> LocalPreferenceFileCommit {
        guard !isApplyingLocalSetting else { return .notCommitted(.reentrant) }
        guard let fileStore else { return .notCommitted(.invalidRequest) }
        isApplyingLocalSetting = true
        defer { isApplyingLocalSetting = false }
        guard localPreferenceBackend == .ready else {
            return .recoveryRequired(localPreferenceBackend.blockedRead)
        }
        do { try validateBeforeCommit?() } catch { return .notCommitted(.qualificationChanged) }
        let result = fileStore.commit(basedOn: baseline, changes: changes)
        // 提交事实先于 Observation 与任何展示回调；重入不能交错覆盖本次发布。
        lastLocalPreferenceCommit = result
        // 命令本地事实先归原运行；回调不能介入后端最后核验与替换之间。
        recordCommit?(result)
        switch result {
        case .committed(let record):
            localPreferenceBackend = .ready
            publishLocalPreferences(record)
        case .committedCleanupPending(let record):
            localPreferenceBackend = LocalPreferenceLoad.verified(record, store: fileStore).backend
            publishLocalPreferences(record)
        case .unknown(let pending, let issue):
            localPreferenceBackend = .unknown(pending, issue)
        case .notCommitted:
            // 即使 current 尚健康，失败后也须显式核验再开放；不把可读等同于新写许可。
            localPreferenceBackend = .verificationRequired(fileStore.read())
        case .recoveryRequired(let state):
            localPreferenceBackend = .verificationRequired(state)
        case .conflict(let current), .noChange(let current):
            if current != committedLocalPreferenceRecord { localPreferenceBackend = .verificationRequired(.record(current)) }
        }
        return result
    }

    /// 显式核验/重装只复用后端恢复；不自动迁移、重放原提交或接纳其他 epoch。
    @discardableResult
    func verifyAndReloadLocalPreferences(recordRecovery: ((LocalPreferenceRecord, Bool) -> Void)? = nil) -> LocalPreferenceFileRecovery {
        guard !isApplyingLocalSetting else { return .blocked(.unavailable(.reentrant)) }
        guard let fileStore else { return .blocked(.unavailable(.invalidRequest)) }
        isApplyingLocalSetting = true
        defer { isApplyingLocalSetting = false }
        let recovery = fileStore.verifyPendingCommit()
        lastLocalPreferenceRecovery = recovery
        switch recovery {
        case .confirmed(let record), .confirmedCleanupPending(let record), .nothingToVerify(.record(let record)):
            let loaded = LocalPreferenceLoad.verified(record, store: fileStore)
            guard localState.acceptsReload(record) else {
                localPreferenceBackend = .verificationRequired(.unavailable(.inconsistentEvidence))
                return recovery
            }
            localPreferenceBackend = loaded.backend
            if let verified = loaded.published.record {
                let cleanup: Bool
                if case .confirmedCleanupPending = recovery { cleanup = true } else { cleanup = false }
                recordRecovery?(verified, cleanup)
                publishLocalPreferences(verified)
            }
        default:
            localPreferenceBackend = .verificationRequired(fileStore.read())
        }
        return recovery
    }

    func localPreferencePresentation(for commitID: UUID) -> LocalPreferencePresentation? {
        presentations.report(for: commitID)
    }

    @discardableResult
    func retryLocalPreferencePresentation(for commitID: UUID) -> LocalPreferencePresentation? {
        guard !isApplyingLocalSetting else { return nil }
        isApplyingLocalSetting = true
        defer { isApplyingLocalSetting = false }
        return presentations.apply(commitID) { self.committedLocalPreferenceRecord }
    }

    private func publishLocalPreferences(_ record: LocalPreferenceRecord) {
        guard record != committedLocalPreferenceRecord else { return }
        let fields = LocalPreferenceGroupChange.changedFields(from: committedLocalPreferenceRecord, to: record)
        let change = LocalPreferenceGroupChange(source: localPreferenceSource, record: record, fields: fields)
        presentations.begin(change)
        // 单次赋值包含四值、记录身份及全部字段修订；willSet 只能读到完整旧状态。
        effects.projectLanguage(record.values.language, .changed)
        withMutation(keyPath: \.committedLocalPreferenceRecord) { localState = .committed(record) }
        presentations.apply(record.commitID) { self.committedLocalPreferenceRecord }
    }

    private func call(_ action: () throws -> Void) -> PreferenceCallOutcome {
        do { try action(); return .returned } catch { return .threw }
    }

    func storedBoardFilters() -> BoardFilters {
        guard let data = defaults.data(forKey: Self.boardFiltersKey) else { return BoardFilters() }
        return BoardFilterCodec.decode(data) ?? BoardFilters()
    }

    func storeBoardFilters(_ filters: BoardFilters) {
        guard !isLoading, let data = BoardFilterCodec.encode(filters) else { return }
        defaults.set(data, forKey: Self.boardFiltersKey)
    }

    private func notifyChange() {
        try? effects.post(Notification(name: .appPreferencesDidChange, object: nil))
    }
}
