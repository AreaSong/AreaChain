import AppKit
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskGroupNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func detailsButtonAndTypedCommandUseTheSameTaskGroupAction(language: String) async throws {
        let data = try CoreTaskSessionFixture(directStore: true)
        defer { data.close() }
        let root = try data.seed("Group root"), child = try data.seed("Group child")
        let session = data.session
        session.commandDraft = #"/task parent "Group child" --parent "Group root""#
        try #require(session.submitCommand())
        session.beginEditing(root)
        let host = try CoreTaskNativeHost(data: data, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let button = try SettingsButtonTestSupport.button("core.task.complete-group", locale: language, in: host.window, unique: true)
        try await SettingsButtonTestSupport.reveal(button, in: host.window)
        try await SettingsButtonTestSupport.click(button, in: host.window)
        await session.taskGroup.work?.value
        #expect(try data.store.readOccurrence(root.occurrence.reference)?.state == .completed)
        #expect(try data.store.readOccurrence(child.occurrence.reference)?.state == .completed)
        let previous = try data.store.readBusinessHistory().total

        let input = try #require(host.fields.first { $0.placeholderString == L10n.string("core.tasks.search", locale: host.locale) })
        try #require(host.window.makeFirstResponder(input))
        let editor = try #require(input.currentEditor() as? NSTextView)
        let command = language == "en" ? #"/task complete-group "Group root""# : #"/事项 整组完成 "Group root""#
        editor.insertText(command, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        NSApp.postEvent(try PickerNativeTestSupport.key(code: 36, chars: "\r", in: host.window), atStart: false)
        try await SystemPageHost.settle(host.window)
        await session.taskGroup.work?.value
        #expect(session.commandDraft.isEmpty && session.messageKey == "core.task.complete-group.unchanged")
        #expect(try data.store.readBusinessHistory().total == previous)
    }
}
