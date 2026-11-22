import AppKit
import Observation
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct ProjectDiagnosticsNativeTests {
    @Test(arguments: ["en", "zh-Hans"], [false, true])
    func supportsPreviewAndNativeButtonsWithTheSameRegistry(language: String, minimum: Bool) async throws {
        let f = try ProjectDiagnosticFixture(language: language); defer { f.close() }
        let settings = try SettingsButtonTestSupport(isolatedPreferences: true); defer { settings.cleanup() }
        let window = settings.window(Form { ProjectSupportSections(diagnostics: f.diagnostics, diagnosticsRegistry: f.registry) }
            .formStyle(.grouped), locale: language, scheme: minimum ? .dark : .light,
            size: minimum ? NSSize(width: 420, height: 560) : NSSize(width: 560, height: 720))
        defer { SystemPageHost.release(window) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let preview = try #require(f.diagnostics.previewText)
        #expect(!f.filesExist && f.filesCount == 0)
        let export = try SettingsButtonTestSupport.button("project.diagnostics.export", locale: language, in: window)
        try await SettingsButtonTestSupport.reveal(export, in: window)
        try await SettingsButtonTestSupport.click(export, in: window)
        let reports = try f.reports()
        let report = try #require(reports.first)
        let contents = try String(contentsOf: report, encoding: .utf8)
        #expect(contents == preview && f.diagnostics.messageKey == "project.diagnostics.saved")
        let reveal = try SettingsButtonTestSupport.button("project.diagnostics.reveal", locale: language, in: window)
        try await SettingsButtonTestSupport.reveal(reveal, in: window)
        try await SettingsButtonTestSupport.click(reveal, in: window)
        #expect(f.displayed.map(\.path) == [report.path])
        #expect(f.diagnostics.messageKey == "project.diagnostics.revealed")
        try SettingsButtonTestSupport.snapshot(window, name: "diagnostics-\(language)-\(minimum)")
    }

    @Test func switchingLanguageInVisibleSupportResamplesPreviewWithoutLosingLastReport() async throws {
        let f = try ProjectDiagnosticFixture(); defer { f.close() }
        let settings = try SettingsButtonTestSupport(isolatedPreferences: true); defer { settings.cleanup() }
        let locale = DiagnosticTestLocale()
        let window = settings.window(DiagnosticLocalizedSupport(fixture: f, selection: locale))
        defer { SystemPageHost.release(window) }
        try await SystemPageHost.settle(window)
        let english = try #require(f.diagnostics.previewText)
        #expect(english.contains("Notifications: Unknown"))
        try f.diagnostics.export(locale: f.locale)
        let original = try f.reports()
        f.sourceState = .denied
        locale.value = .init(identifier: "zh-Hans")
        try await SystemPageHost.settle(window)
        let chinese = try #require(f.diagnostics.previewText)
        #expect(chinese.contains("通知权限：已拒绝") && chinese.contains("Interface language: zh-Hans"))
        #expect(f.diagnostics.hasReport && f.collectCount == 2)
        try f.diagnostics.reveal()
        #expect(f.displayed.map(\.path) == original.map(\.path))
        let exported = f.registry.executeCLI("/diagnostics export", context: .init())
        #expect(exported.isSuccess)
        let reports = try f.reports()
        let latest = try #require(reports.first { !original.contains($0) })
        let text = try String(contentsOf: latest, encoding: .utf8)
        #expect(text == chinese)
    }
}

@MainActor @Observable private final class DiagnosticTestLocale {
    var value = Locale(identifier: "en")
}

@MainActor private struct DiagnosticLocalizedSupport: View {
    let fixture: ProjectDiagnosticFixture
    let selection: DiagnosticTestLocale

    var body: some View {
        Form { ProjectSupportSections(diagnostics: fixture.diagnostics, diagnosticsRegistry: fixture.registry) }
            .formStyle(.grouped)
            .environment(\.locale, selection.value)
    }
}
