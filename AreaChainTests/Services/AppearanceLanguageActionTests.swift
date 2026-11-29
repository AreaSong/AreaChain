import AppKit
import ApplicationCore
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct AppearanceLanguageActionTests {
    @Test func legacyAliasesRotateAndReplayTheObservedValueWithoutEmptyHistory() throws {
        let f = try AppearanceLanguageFixture(); defer { f.close() }
        let prefs = f.prefs
        let registry = f.registry
        #expect(prefs.appearance == .system)
        f.raw[.appearance] = .string("dark")
        try #require(registry.executeCLI("/appearance", context: .init()).isSuccess)
        #expect(prefs.appearance == .system)
        #expect(registry.historyStore.latestAppliedDiff?.changes.first?.before == "dark")
        try #require(registry.executeCLI("/undo", context: .init()).isSuccess)
        #expect(prefs.appearance == .dark)
        try #require(registry.executeCLI("/redo", context: .init()).isSuccess)
        #expect(prefs.appearance == .system)
        let history = registry.historyStore.appliedEntries.count, writes = f.writes
        try #require(registry.executeCLI("/主题 --mode system", context: .init()).isSuccess)
        #expect(registry.historyStore.appliedEntries.count == history && f.writes == writes + 1)
        try #require(registry.executeCLI("/语言 --lang 简体中文", context: .init()).isSuccess)
        #expect(prefs.language == .chinese)
        try #require(registry.executeCLI("/lang", context: .init()).isSuccess)
        #expect(prefs.language == .english)
        #expect(f.projected.map(\.0) == [.english, .chinese, .english])
        #expect(f.defaults.object(forKey: AppPreferences.languageKey) == nil)
    }

    @Test(arguments: [AppearanceLanguageFault.mismatch, .beforeWrite, .unreadableAfterWrite, .unreadableBeforeWrite])
    func unconfirmedWritesDoNotPublishOrRecord(fault: AppearanceLanguageFault) throws {
        let f = try AppearanceLanguageFixture(); defer { f.close() }
        let prefs = f.prefs, presentations = f.appearances
        f.fault = fault
        let result = f.registry.executeCLI("/theme dark", context: .init())
        #expect(!result.isSuccess && prefs.appearance == .system)
        #expect(f.registry.historyStore.appliedEntries.isEmpty)
        #expect(f.appearances == presentations && f.events.isEmpty)
        let key = switch fault {
        case .mismatch: "pref.feedback.readbackMismatch"
        case .beforeWrite: "pref.feedback.writeUnconfirmed"
        default: "pref.feedback.readUnavailable"
        }
        #expect(result.message == L10n.string(String.LocalizationValue(key), locale: prefs.resolvedLocale))
    }

    @Test func confirmedWriteWarningsRemainSeparateFromFailedUndoAndRedo() throws {
        let f = try AppearanceLanguageFixture(); defer { f.close() }
        let prefs = f.prefs
        f.fault = .afterWrite
        f.failAppearance = true; f.failEvent = true
        let result = f.registry.executeCLI("/theme dark", context: .init())
        try #require(result.isSuccess)
        #expect(prefs.appearance == .dark && f.registry.historyStore.appliedEntries.count == 1)
        for key in ["pref.feedback.writeWarning", "pref.feedback.appearanceWarning", "pref.feedback.eventWarning"] {
            let text = L10n.string(String.LocalizationValue(key), locale: prefs.resolvedLocale)
            #expect(result.message?.contains(text) == true)
        }
        f.fault = .mismatch
        #expect(!f.registry.executeCLI("/undo", context: .init()).isSuccess)
        #expect(f.registry.historyStore.appliedEntries.count == 1 && prefs.appearance == .dark)
        f.fault = .normal
        let undo = f.registry.executeCLI("/undo", context: .init())
        #expect(undo.isSuccess && prefs.appearance == .system && f.registry.historyStore.undoneEntries.count == 1)
        let notification = L10n.string("pref.feedback.eventWarning", locale: prefs.resolvedLocale)
        #expect(undo.message?.contains(notification) == true)
        f.fault = .unreadableAfterWrite
        #expect(!f.registry.executeCLI("/redo", context: .init()).isSuccess)
        #expect(f.registry.historyStore.undoneEntries.count == 1)
    }

    @Test func coreRegistrationRequiresTheSameHostInjectionAndKeepsLaterInput() async throws {
        let f = try AppearanceLanguageFixture(); defer { f.close() }
        let data = try CoreTaskSessionFixture(); defer { data.close() }
        let legacy = try CoreWorkspaceAssembly(port: data.store, library: data.library,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        let isolated = try CoreWorkspaceAssembly(port: data.store, library: data.library,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), preferences: f.prefs).makeWorkspace()
        #expect(legacy.registry.action(for: "pref.theme") == nil && legacy.registry.action(for: .undo) is CoreBusinessHistoryAction)
        legacy.tasks.commandDraft = "/undo --scope app"
        #expect(!legacy.tasks.submitCommand() && f.prefs.appearance == .system)
        legacy.tasks.commandDraft = "/theme dark"
        #expect(!legacy.tasks.submitCommand() && f.prefs.appearance == .system)
        let source = "/外观 --theme 夜间"
        isolated.tasks.commandDraft = source
        f.afterPost = { isolated.tasks.commandDraft = source }
        try #require(isolated.tasks.submitCommand())
        #expect(f.prefs.appearance == .dark && isolated.tasks.commandDraft == source)
        #expect(isolated.registry.historyStore.appliedEntries.count == 1 && f.registry.historyStore.appliedEntries.isEmpty)
        isolated.tasks.commandDraft = "/undo"
        try #require(isolated.tasks.submitCommand())
        await isolated.businessHistory?.work?.value
        #expect(f.prefs.appearance == .dark && isolated.businessHistory?.messageKey == "core.history.noUndo")
        isolated.tasks.commandDraft = "/undo --scope app"
        try #require(isolated.tasks.submitCommand())
        #expect(f.prefs.appearance == .system && isolated.tasks.commandDraft.isEmpty)
        isolated.tasks.commandDraft = "/redo --scope app"
        try #require(isolated.tasks.submitCommand())
        #expect(f.prefs.appearance == .dark && isolated.registry.historyStore.appliedEntries.count == 1)
    }

    @Test func sameValueDoesNotMirrorAnOlderUnrelatedEntryIntoExternalHistory() throws {
        let f = try AppearanceLanguageFixture(); defer { f.close() }
        let registry = f.registry
        try #require(registry.executeCLI("/lang zh", context: .init()).isSuccess)
        let externalHistory = ActionHistoryStore.inMemory()
        let gateway = ExternalActionGateway(defaults: f.defaults, registry: registry, historyStore: externalHistory)
        let result = gateway.executeCLI("/theme system")
        #expect(result.succeeded && registry.historyStore.appliedEntries.count == 1 && externalHistory.appliedEntries.isEmpty)
        #expect(registry.historyStore.latestAppliedDiff?.actionID == "pref.language")
        f.afterPost = {
            let nested = ActionDiff(actionID: "nested", actionTitle: "Nested", targetTitle: "Nested", changes: [])
            registry.historyStore.record(diff: nested, message: "Synthetic nested update")
        }
        #expect(gateway.executeCLI("/theme system").succeeded)
        #expect(registry.historyStore.latestAppliedDiff?.actionID == "nested" && externalHistory.appliedEntries.isEmpty)
    }

    @Test func staleCoreSourceAndReplacedActionDoNotReachAnyPreferenceStore() throws {
        let original = try AppearanceLanguageFixture(); defer { original.close() }
        let replaced = try AppearanceLanguageFixture(); defer { replaced.close() }
        let data = try CoreTaskSessionFixture(); defer { data.close() }
        let core = try CoreWorkspaceAssembly(port: data.store, library: data.library,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), preferences: original.prefs).makeWorkspace()
        core.tasks.commandDraft = "/theme light"
        try #require(core.tasks.submitCommand())
        let undo = try #require(core.registry.action(for: .undo) as? any CoreCommandAction)
        let redo = try #require(core.registry.action(for: .redo) as? any CoreCommandAction)
        core.tasks.commandDraft = "/theme dark"
        let oldUndo = try executeRetained(undo, source: "/undo --scope app")
        #expect(!oldUndo.success && original.prefs.appearance == .light && core.registry.historyStore.appliedEntries.count == 1)
        core.tasks.commandDraft = "/undo --scope app"
        try #require(core.tasks.submitCommand())
        core.tasks.commandDraft = "later input"
        let oldRedo = try executeRetained(redo, source: "/redo --scope app")
        #expect(!oldRedo.success && original.prefs.appearance == .system && core.registry.historyStore.undoneEntries.count == 1)
        let retained = try #require(core.registry.action(for: "pref.theme") as? any CoreCommandAction)
        core.registry.register(StandardActionCatalog.coreAppearanceLanguageActions(preferences: replaced.prefs,
            registry: core.registry, commandBuffer: core.tasks.commandBuffer))
        core.tasks.commandDraft = "/theme dark"
        let stale = try executeRetained(retained, source: "/theme dark")
        #expect(!stale.success && original.prefs.appearance == .system && replaced.writes == 0)
        try #require(core.tasks.submitCommand())
        #expect(original.prefs.appearance == .system && replaced.prefs.appearance == .dark)
    }

    @Test func injectedDefaultsDoNotSetProcessAppearance() throws {
        let f = try LocalPreferenceTestSupport(); defer { f.cleanup() }
        let previous = NSApp.appearance
        let prefs = AppPreferences(defaults: f.defaults)
        prefs.appearance = previous?.name == .darkAqua ? .light : .dark
        #expect(NSApp.appearance == previous)
        #expect(f.defaults.string(forKey: AppPreferences.appearanceKey) == prefs.appearance.rawValue)
    }

    private func executeRetained(_ action: any CoreCommandAction, source: String) throws -> CoreCommandResult {
        guard case .command(let syntax) = try CommandParser.parse(source) else { throw CoreContentFailure.invalidTarget }
        let bound = try CommandBinder.bind(syntax, registrations: [action.registration])
        let step = try #require(bound.steps.first)
        return try action.performCommand(step, source: source)
    }
}

enum AppearanceLanguageFault: Sendable {
    case normal, mismatch, beforeWrite, afterWrite, unreadableAfterWrite, unreadableBeforeWrite
}

@MainActor final class AppearanceLanguageFixture {
    private enum Fault: Error { case injected }

    let fixture: LocalPreferenceTestSupport
    var raw: [LocalPreferenceField: LocalPreferenceRawValue] = [.language: .string("english")]
    var projected: [(AppLanguage, LocalPreferenceEffects.LanguageProjection)] = []
    var appearances: [AppAppearance] = []
    var events: [LocalPreferenceChange] = []
    var writes = 0
    var fault: AppearanceLanguageFault = .normal
    var failAppearance = false
    var failEvent = false
    var afterPost: (() -> Void)?
    var readHook: (() -> Void)?
    private var unavailableReadback = false

    lazy var prefs: AppPreferences = {
        var storage = LocalPreferenceStorage(defaults: fixture.defaults)
        storage.read = { [unowned self] field in
            if let hook = readHook { readHook = nil; hook() }
            if fault == .unreadableBeforeWrite || unavailableReadback { throw Fault.injected }
            return raw[field] ?? .missing
        }
        storage.write = { [unowned self] value in
            writes += 1
            if fault == .beforeWrite { throw Fault.injected }
            if fault == .mismatch { return }
            raw[value.field] = value.raw
            if fault == .unreadableAfterWrite { unavailableReadback = true }
            if fault == .afterWrite { throw Fault.injected }
        }
        let effects = LocalPreferenceEffects(applyAppearance: { [unowned self] value in
            appearances.append(value)
            if failAppearance { throw Fault.injected }
        }, post: { [unowned self] note in
            if let event = note.object as? LocalPreferenceChange { events.append(event) }
            if let callback = afterPost { afterPost = nil; callback() }
            if failEvent { throw Fault.injected }
        }, projectLanguage: { [unowned self] in projected.append(($0, $1)) })
        return AppPreferences(defaults: fixture.defaults, localStorage: storage, effects: effects)
    }()

    lazy var registry: ActionRegistry = {
        let result = ActionRegistry(historyStore: .inMemory())
        result.register(SettingsAndPrivacyActions.all(preferences: prefs).filter { $0.id == "pref.theme" || $0.id == "pref.language" })
        return result
    }()

    var defaults: UserDefaults { fixture.defaults }
    init() throws { fixture = try LocalPreferenceTestSupport() }
    func close() { fixture.cleanup() }
}
