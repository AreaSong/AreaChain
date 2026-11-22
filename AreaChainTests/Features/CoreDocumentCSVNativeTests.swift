import AppKit
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreDocumentCSVNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func sharedEditorImportsFromTheResourcePickerAndExportsOnlyTheSavedTable(language: String) async throws {
        let f = try CSVWorkspaceFixture(); defer { f.close() }
        let resource = try f.source("Text,中文\r\n\"with, comma\",tail")
        let owner = language == "en" ? "task" : "record"
        try f.create(owner)
        try #require(f.command("/\(owner) open Owner"))
        let draft = owner == "task" ? f.tasks.activeEditDraft?.document : f.records.activeDraft?.document
        let editor = try #require(draft)
        let nav = f.workspace.navigation, minimum = language != "en"
        let prefs = AppPreferences(defaults: try #require(UserDefaults(suiteName: "CoreDocumentCSVNative." + UUID().uuidString)))
        let root = MainSplitWorkspaceView(isolatedCore: nav, workspace: f.workspace)
        let window = SystemPageHost.window(root, container: try AppStartup.memoryContainer(), scheme: minimum ? .dark : .light,
            locale: language, size: minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        try await click("content.table.csv.import", in: window)
        let sheet = try #require(window.attachedSheet)
        try await click("content.table.csv.source." + resource.metadata.reference.object.object.rawValue.uuidString, in: sheet)
        await f.workspace.tableImport.work?.value
        try await SystemPageHost.settle(window)
        #expect(editor.isDirty && CoreDocumentOperations.tableBlocks(in: editor.document).count == 1)
        let persisted = try f.saved(owner)
        #expect(CoreDocumentOperations.tableBlocks(in: persisted).isEmpty)
        try await click("content.table.csv.exportSaved", in: window)
        #expect(f.delivery.items.isEmpty && f.tasks.messageKey == "content.table.csv.saveOrRefresh")
        try #require(f.command("/\(owner) draft-save @current"))
        if owner == "task" { try #require(f.command("/task open Owner")) }
        try await SystemPageHost.settle(window)
        try await click("content.table.csv.exportSaved", in: window)
        await f.delivery.work?.value
        let result = try #require(f.delivery.items.last)
        guard case .file(let filename) = result.target else { throw CoreResourceDeliveryFailure.invalidInput }
        #expect(result.status == .delivered && filename.hasSuffix(".csv"))
        let exported = try f.exportRows(filename)
        #expect(exported == [["Text", "中文"], ["with, comma", "tail"]])
    }

    private func click(_ identifier: String, in window: NSWindow) async throws {
        let node = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == identifier
        })
        try await SettingsButtonTestSupport.reveal(node, in: window)
        try await SettingsButtonTestSupport.click(node, in: window)
        try await SystemPageHost.settle(window)
    }

    @Test func pagedTableKeepsMarkedInputAndExportsEditsFromTheFirstAndLastPage() async throws {
        let f = try CSVWorkspaceFixture(); defer { f.close() }
        let rows = (0..<9).map { row in (0..<7).map { "Cell \(row):\($0)" } }
        _ = try f.source(rows.map { $0.joined(separator: ",") }.joined(separator: "\n"))
        try f.create("record")
        #expect(!f.command("/content table-import Owner --owner record --resource CSV"))
        await f.workspace.tableImport.work?.value
        try #require(f.command("/record open Owner"))
        let prefs = AppPreferences(defaults: try #require(UserDefaults(suiteName: "CoreDocumentCSVPages." + UUID().uuidString)))
        let view = MainSplitWorkspaceView(isolatedCore: f.workspace.navigation, workspace: f.workspace)
        let window = SystemPageHost.window(view, container: try AppStartup.memoryContainer(), scheme: .light,
            locale: "en", size: DaybookMetrics.Window.workspaceMinSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        try await protectMarkedCellThenEdit(in: window)
        try await click("content.table.page.rows.next", in: window)
        try await click("content.table.page.columns.next", in: window)
        let last = try #require(editors(window.contentView).first { $0.string == "Cell 8:6" })
        try #require(window.makeFirstResponder(last))
        last.insertText("last edit", replacementRange: .init(location: 0, length: last.string.utf16.count))
        try await SystemPageHost.settle(window)
        try #require(f.command("/content row-remove @current --owner record --draft --table-index 1 --row-index 9"))
        try await SystemPageHost.settle(window)
        #expect(editors(window.contentView).contains { $0.string == "Cell 0:6" })
        try #require(f.command("/content draft-undo @current --owner record --draft"))
        try #require(f.command("/content draft-redo @current --owner record --draft"))
        try #require(f.command("/content draft-undo @current --owner record --draft"))
        try #require(f.command("/record draft-save @current"))
        try #require(f.command("/record open Owner"))
        #expect(!f.command("/content table-export Owner --owner record --table-index 1 --name all.csv"))
        await f.delivery.work?.value
        var expected = rows
        expected[0][0] = "first edit"; expected[8][6] = "last edit"
        let exported = try f.exportRows("all.csv")
        #expect(exported == expected && f.delivery.items.last?.status == .delivered)
    }

    private func protectMarkedCellThenEdit(in window: NSWindow) async throws {
        let cell = try #require(editors(window.contentView).first { $0.string == "Cell 0:0" })
        try #require(window.makeFirstResponder(cell))
        cell.setMarkedText("组", selectedRange: .init(location: 1, length: 0), replacementRange: .init(location: NSNotFound, length: 0))
        try await SystemPageHost.settle(window)
        let next = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "content.table.page.rows.next"
        })
        #expect((next.value(forKey: "accessibilityEnabled") as? NSNumber)?.boolValue == false)
        #expect(window.firstResponder === cell && cell.hasMarkedText())
        cell.unmarkText()
        cell.insertText("first edit", replacementRange: .init(location: 0, length: cell.string.utf16.count))
        try await SystemPageHost.settle(window)
    }

    @Test func flatTableFinishesMarkedTextBeforeGrowthCanHideItsLastColumn() async throws {
        let f = try CSVWorkspaceFixture(); defer { f.close() }
        let source = (0..<4).map { row in (0..<12).map { "Cell \(row):\($0)" }.joined(separator: ",") }.joined(separator: "\n")
        _ = try f.source(source)
        try f.create("record")
        #expect(!f.command("/content table-import Owner --owner record --resource CSV"))
        await f.workspace.tableImport.work?.value
        try #require(f.command("/record open Owner"))
        let prefs = AppPreferences(defaults: try #require(UserDefaults(suiteName: "CoreDocumentCSVGrowth." + UUID().uuidString)))
        let view = MainSplitWorkspaceView(isolatedCore: f.workspace.navigation, workspace: f.workspace)
        let window = SystemPageHost.window(view, container: try AppStartup.memoryContainer(), scheme: .light,
            locale: "en", size: DaybookMetrics.Window.workspaceMinSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let last = try #require(editors(window.contentView).first { $0.string == "Cell 3:11" })
        try #require(window.makeFirstResponder(last))
        last.setMarkedText("组", selectedRange: .init(location: 1, length: 0), replacementRange: .init(location: NSNotFound, length: 0))
        try await SystemPageHost.settle(window)
        let add = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "content.table.row.add"
        })
        #expect((add.value(forKey: "accessibilityEnabled") as? NSNumber)?.boolValue == false)
        #expect(window.firstResponder === last && last.hasMarkedText())
        last.unmarkText()
        last.insertText("kept", replacementRange: .init(location: 0, length: last.string.utf16.count))
        try await SystemPageHost.settle(window)
        try await click("content.table.row.add", in: window)
        let document = try #require(f.records.activeDraft?.document.document)
        let block = try #require(CoreDocumentOperations.tableBlocks(in: document).first)
        let table = try CoreDocumentOperations.table(block.id, in: document)
        #expect(table.rows.count == 5 && table.rows[3].cells[11].text == "kept")
        #expect(!editors(window.contentView).contains { $0 === last })
    }

    private func editors(_ view: NSView?) -> [DaybookAppKitTextView] {
        guard let view else { return [] }
        if let cell = view as? DaybookAppKitTextView, !cell.isFieldEditor { return [cell] }
        return view.subviews.flatMap(editors)
    }
}
