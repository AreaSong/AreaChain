import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreFixedDocumentNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func theOriginalReferenceButtonsOpenFixedAndCurrentText(language: String) async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), session = fixture.makeSession(withSource: false)
        let prefs = try AppPreferences.ordinaryWindow()
        prefs.language = language == "en" ? .english : .chinese
        let window = SystemPageHost.window(OrdinaryLibraryWorkspaceRoot(session: session),
            container: try AppStartup.memoryContainer(), scheme: language == "en" ? .light : .dark, locale: language,
            size: DaybookMetrics.Window.workspaceSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        func submit(_ source: String) -> Bool { OrdinaryLibraryWorkspaceFixture.submit(source, in: session) }
        _ = submit("/library create")
        await session.work?.value
        let workspace = try #require(session.workspace)
        try #require(submit("/record create \"Original fixed body\" --title Target"))
        try #require(submit("/record create \"Two references\" --title Source"))
        let original = try workspace.records.readTarget(.name("Target"))
        let revision = original.document.revision.rawValue.uuidString
        try #require(submit("/content reference-add Source --owner record --to Target --to-owner record --version " + revision))
        try #require(submit("/content reference-add Source --owner record --to Target --to-owner record"))
        try #require(submit("/record edit Target --body \"Latest current body\""))
        let latest = try workspace.records.readTarget(.name("Target"))
        try #require(submit("/record open Source"))
        let links = try #require(workspace.records.activeDraft?.document.document.relations)
        try #require(links.count == 2)
        try await assertPreview(for: links[0], equals: original.document, fixed: true, workspace: workspace, in: window, language: language)
        try await press("content.preview.close", in: window, language: language)
        try await assertPreview(for: links[1], equals: latest.document, fixed: false, workspace: workspace, in: window, language: language)
        try await press("content.preview.close", in: window, language: language)
        try #require(submit("/library close"))
    }

    private func assertPreview(for relation: RelationRef, equals expected: ContentDocument, fixed: Bool,
                               workspace: CoreWorkspaceSession, in window: NSWindow, language: String) async throws {
        guard case .block(let block) = relation.source.position else { throw CoreContentFailure.invalidTarget }
        try await press("content.reference.open." + block.rawValue.uuidString, in: window, language: language)
        let preview = try #require(workspace.preview)
        #expect(preview.isFixed == fixed && preview.document.document == expected)
        #expect(preview.definition == nil)
        let ids = NativeSyntaxUI.identifiers(in: window)
        #expect(ids.contains("content.preview.fixed") == fixed)
    }

    private func press(_ id: String, in window: NSWindow, language: String) async throws {
        try await SystemPageHost.settle(window)
        let button = try SettingsButtonTestSupport.button(id, locale: language, in: window)
        let press = NSSelectorFromString("accessibilityPerformPress")
        try #require(button.responds(to: press))
        _ = button.perform(press)
        try await SystemPageHost.settle(window)
    }
}
