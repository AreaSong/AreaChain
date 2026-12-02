import AppKit
import ApplicationCore
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct OrdinaryProjectDiagnosticsNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func realSettingsAndCommandsShareTheOrdinaryReportAcrossLibraryMounts(language: String) async throws {
        let enhancedUI = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApp.accessibilityAttributeValue(enhancedUI)
        NSApp.accessibilitySetValue(true, forAttribute: enhancedUI)
        defer { NSApp.accessibilitySetValue(previous ?? false, forAttribute: enhancedUI) }
        let f = try OrdinaryDiagnosticsHost(language: language); defer { f.close() }
        let window = try await f.showSettings()
        let session = f.host.session
        let diagnostics = try #require(session.diagnostics)
        let old = try #require(session.registry.action(for: ProjectDiagnosticAction.actionID) as? ProjectDiagnosticAction)
        let oldStep = try f.binding("/diagnostics export")
        let oldBuffer = session.commandBuffer
        let closed = try #require(diagnostics.previewText)
        #expect(closed.contains(f.storage("unknown")) && !f.report.filesExist && session.workspace == nil)
        #expect(NativeSyntaxUI.identifiers(in: window).contains("project.version"))
        #expect(!NativeSyntaxUI.identifiers(in: window).contains("project.support.issue"))
        try await f.click("project.diagnostics.export", in: window)
        let first = try #require(f.report.reports().first)
        #expect(try Data(contentsOf: first) == Data(closed.utf8))
        try await f.submitNative(language == "en" ? "/diagnostics reveal" : "/诊断 显示", in: window)
        #expect(f.report.displayed.map(\.path) == [first.path] && oldBuffer.text.isEmpty)

        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: session))
        await session.work?.value
        let currentWindow = try await f.showSettings()
        #expect(currentWindow === window && old.captureSetting(requiresKey: false) == nil)
        oldBuffer.text = "/diagnostics export"
        #expect(try !old.performCommand(oldStep, source: oldBuffer.text).success)
        #expect(try f.report.reports().count == 1 && oldBuffer.text == "/diagnostics export")
        let opened = try #require(diagnostics.previewText)
        #expect(opened != closed && opened.contains(f.storage("opened")))
        try await f.submitNative(language == "en" ? "/diagnostics export" : "/诊断 导出", in: window)
        let paths = try f.report.reports()
        let second = try #require(paths.first { $0 != first })
        #expect(paths.count == 2 && session.commandBuffer.text.isEmpty)
        #expect(try Data(contentsOf: second) == Data(opened.utf8))
        #expect(try Data(contentsOf: first) == Data(closed.utf8))

        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
        _ = try await f.showSettings()
        #expect(diagnostics.previewText == closed && diagnostics.hasReport)
        try await f.click("project.diagnostics.reveal", in: window)
        #expect(f.report.displayed.map(\.path) == [first.path, second.path])
    }

    @Test func anotherKeyWindowAndReentrantOutputCannotUseAnOldDiagnosticIntent() async throws {
        let f = try OrdinaryDiagnosticsHost(language: "en"); defer { f.close() }
        let window = try await f.showSettings(), session = f.host.session
        let diagnostics = try #require(session.diagnostics)
        let action = try #require(session.registry.action(for: ProjectDiagnosticAction.actionID) as? ProjectDiagnosticAction)
        let tab = try #require(action.captureSetting())
        let owner = UUID()
        diagnostics.preparePreview(locale: f.report.locale, owner: owner)
        f.report.beforeFiles = { session.commandBuffer.text = "/record create Later" }
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/diagnostics export", in: session))
        #expect(session.commandBuffer.text == "/record create Later" && !f.report.filesExist && !diagnostics.hasReport)
        f.report.outputIssue = .cancelled
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/diagnostics export", in: session))
        #expect(session.commandBuffer.text == "/diagnostics export" && diagnostics.messageKey == "project.diagnostics.cancelled")
        f.report.outputIssue = nil
        try verifyNonLocalInputs(in: f)

        let other = try OrdinaryDiagnosticsHost(language: "en", enabled: false); defer { other.close() }
        let otherWindow = try await other.showSettings()
        try #require(otherWindow.isKeyWindow && window.isVisible && !window.isKeyWindow)
        #expect(other.host.session.diagnostics == nil)
        #expect(other.host.session.registry.action(for: ProjectDiagnosticAction.actionID) == nil)
        #expect(diagnostics.ownsPreview(owner))
        let filesCount = f.report.filesCount
        action.invokeSetting(.export, tab: tab, owner: owner)
        action.invokeSetting(.reveal, tab: tab, owner: owner)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/diagnostics export", in: session))
        #expect(f.report.filesCount == filesCount && !f.report.filesExist && f.report.displayed.isEmpty)
    }

    private func verifyNonLocalInputs(in f: OrdinaryDiagnosticsHost) throws {
        let session = f.host.session
        let filesBefore = f.report.filesCount
        let name = "AreaChain.OrdinaryDiagnosticGateway." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let gateway = ExternalActionGateway(defaults: defaults, registry: session.registry)
        gateway.policy = .allIncludingSystem
        #expect(!gateway.executeAction(identifierOrCommand: "diagnostics.report", rawArguments: "export").succeeded)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/diagnostics export > diagnostics reveal", in: session))
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/diagnostics export --path /tmp/unapproved", in: session))
        #expect(f.report.filesCount == filesBefore)
    }
}

@MainActor private final class OrdinaryDiagnosticsHost {
    let report: ProjectDiagnosticFixture
    let preferences: AppPreferences
    let host: OrdinaryLibraryWorkspaceHost
    private let library: OrdinaryLibraryWorkspaceFixture
    private let registry: WindowRegistry

    init(language: String, enabled: Bool = true) throws {
        let library = try OrdinaryLibraryWorkspaceFixture()
        let report = try ProjectDiagnosticFixture(language: language)
        let preferences = try AppPreferences.ordinaryWindow()
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        preferences.language = language == "en" ? .english : .chinese
        preferences.appearance = language == "en" ? .light : .dark
        host = try .init(slot: library.slot, preferences: preferences, registry: registry, diagnosticOutput: enabled ? report.destination : nil)
        self.library = library; self.report = report; self.preferences = preferences; self.registry = registry
    }

    func close() {
        if host.session.workspace != nil { _ = OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session) }
        if let window = host.window.hostedWindow { SystemPageHost.release(window) }
        registry.reset()
        if let suite = preferences.ordinaryWindowSuite { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        report.close()
    }

    func showSettings() async throws -> NSWindow {
        host.showSettings()
        let window = try #require(host.window.hostedWindow)
        if report.locale.identifier == "zh-Hans" { window.setContentSize(DaybookMetrics.Window.workspaceMinSize) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        return window
    }

    func storage(_ state: String) -> String {
        let key = String.LocalizationValue("project.diagnostics.storage." + state)
        return L10n.format("project.diagnostics.field.storage", locale: report.locale, L10n.string(key, locale: report.locale))
    }

    func binding(_ source: String) throws -> BoundCommandStep {
        guard case .command(let command) = try CommandParser.parse(source) else { throw CoreContentFailure.invalidTarget }
        return try #require(host.session.registry.bindCoreCommand(command).steps.first)
    }

    func click(_ key: String, in window: NSWindow) async throws {
        let button = try SettingsButtonTestSupport.button(key, locale: report.locale.identifier, in: window, unique: true)
        try await SettingsButtonTestSupport.reveal(button, in: window)
        try await SettingsButtonTestSupport.click(button, in: window)
    }

    func submitNative(_ source: String, in window: NSWindow) async throws {
        let key: String.LocalizationValue = host.session.workspace == nil ? "library.command" : "content.search.currentList"
        let placeholder = L10n.string(key, locale: report.locale)
        let field = try #require(ScrollNativeEvidence.views(window).compactMap { $0 as? DaybookAppKitTextField }
            .first { $0.placeholderString == placeholder })
        try #require(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(source, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SettingsButtonTestSupport.key(36, in: window)
        try await SystemPageHost.settle(window)
    }
}
