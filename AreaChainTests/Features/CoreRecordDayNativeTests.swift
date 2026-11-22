import AppKit
import ApplicationCore
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreRecordDayNativeTests {
    @Test(arguments: ["en", "zh-Hans"], [false, true])
    func recordDateFieldAndWorkspaceCommandUseTheSameListAndKeepOtherDateReferences(language: String, minimum: Bool) async throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let records = try CoreRecordSession(port: f.store, library: f.library, commandBuffer: f.session.commandBuffer)
        let workspace = CoreWorkspaceSession(tasks: f.session, records: records, objects: f.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
        workspace.navigation.selectedTab = .diary
        for (date, title) in [("2026-11-14", "On date"), ("2026-11-15", "Other date")] {
            f.session.commandDraft = "/record create --title \"\(title)\" --date \(date)"
            try #require(f.session.submitCommand())
        }
        let other = try records.readTarget(.name("Other date"))
        let host = try CoreTaskNativeHost(data: f, language: language, scheme: minimum ? .dark : .light,
            size: minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        try await submit("2026-11-14", field: "records.list.dateField", reveal: "records.list.dateField", host: host)
        #expect(records.listItems.map(\.metadata.title) == ["On date"])
        let scope = try host.strings(identifier: "records.list.scope")
        #expect(scope.contains(L10n.format("records.list.dateScope", locale: host.locale, "2026-11-14")))
        #expect(scope.contains(L10n.format("records.list.loaded", locale: host.locale, 1)))
        try host.attachPNG("record-day-\(language)-\(minimum ? "minimum" : "normal")")
        try await attachOtherDateReference(other, workspace: workspace, host: host)
        let command = language == "en" ? "/record list" : "/记录 列表"
        try await submit(command, field: "content.search.currentList", host: host)
        #expect(records.listDay == nil && records.listItems.count == 2)
        #expect(records.creator.document.isDirty && f.session.commandDraft.isEmpty)
    }

    private func submit(_ value: String, field: String.LocalizationValue, reveal identifier: String? = nil,
                        host: CoreTaskNativeHost) async throws {
        let placeholder = L10n.string(field, locale: host.locale)
        if !host.fields.contains(where: { $0.placeholderString == placeholder }), let identifier {
            let node = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
                SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == identifier
            })
            try await SettingsButtonTestSupport.reveal(node, in: host.window)
        }
        let input = try #require(host.fields.first { $0.placeholderString == placeholder })
        try #require(host.window.makeFirstResponder(input))
        let editor = try #require(input.currentEditor() as? NSTextView)
        editor.insertText(value, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        host.window.sendEvent(try host.returnEvent())
        try await SystemPageHost.settle(host.window)
    }

    private func attachOtherDateReference(_ other: RecordAggregateSnapshot, workspace: CoreWorkspaceSession,
                                          host: CoreTaskNativeHost) async throws {
        let records = workspace.records
        let editor = records.creator.document
        workspace.documentActions(editor, save: {}, discard: {}).insertReference()
        try await SystemPageHost.settle(host.window)
        let sheet = try #require(host.window.attachedSheet)
        let elements = SettingsButtonTestSupport.elements(sheet.contentView)
        let titles = elements.flatMap { element in
            ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"].compactMap {
                SettingsButtonTestSupport.value(element, $0) as? String
            }
        }
        #expect(titles.contains("Other date"))
        let action = try #require(elements.first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String ==
                "content.reference.current." + other.metadata.reference.object.object.rawValue.uuidString
        })
        try await SettingsButtonTestSupport.reveal(action, in: sheet)
        try await SettingsButtonTestSupport.click(action, in: sheet)
        try await SystemPageHost.settle(host.window)
        #expect(workspace.referencePicker == nil && records.listItems.map(\.metadata.title) == ["On date"])
        #expect(editor.document.relations.first?.target.object == other.metadata.reference.object)
    }
}
