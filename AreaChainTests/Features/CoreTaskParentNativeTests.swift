import AppKit
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskParentNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func originalTaskEditorShowsAndOpensItsDirectRelationships(language: String) async throws {
        let f = try CoreTaskSessionFixture(withTaskParents: true)
        defer { f.close() }
        let parent = try f.seed("Parent native"), child = try f.seed("Child native")
        f.session.commandDraft = #"/task parent "Child native" --parent "Parent native""#
        #expect(f.session.submitCommand())
        f.session.beginEditing(parent)
        let host = try CoreTaskNativeHost(data: f, language: language,
            scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let before = try host.strings(identifier: "core.task.parent.details")
        #expect(before.contains(L10n.string("core.task.parent.children", locale: host.locale)))
        #expect(before.contains(child.definition.title))
        let childNode = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String ==
                "core.task.parent.open." + child.definition.reference.object.object.rawValue.uuidString
        })
        try await SettingsButtonTestSupport.reveal(childNode, in: host.window)
        try await SettingsButtonTestSupport.click(childNode, in: host.window)
        try await SystemPageHost.settle(host.window)
        #expect(f.session.activeEditDraft?.baseline == child)
        let after = try host.strings(identifier: "core.task.parent.details")
        #expect(after.contains(L10n.string("core.task.parent.label", locale: host.locale)))
        #expect(after.contains(parent.definition.title))
    }
}
