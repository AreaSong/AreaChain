import AppKit
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreDocumentCSVPerformanceProbeTests {
    @Test(arguments: [16, 32, 256, 1_000])
    func importedRowsMountInTheExistingEditorAndTheFirstCellAcceptsInput(rows: Int) async throws {
        let f = try CSVWorkspaceFixture(); defer { f.close() }
        let columns = rows == 256 ? 128 : 8
        let csv = (0..<rows).map { row in (0..<columns).map { "Probe \(row):\($0)" }.joined(separator: ",") }.joined(separator: "\r\n")
        _ = try f.source(csv)
        try f.create("record")
        #expect(!f.command("/content table-import Owner --owner record --resource CSV"))
        await f.workspace.tableImport.work?.value
        try #require(f.command("/record open Owner"))
        let editor = try #require(f.records.activeDraft?.document)
        let block = try #require(CoreDocumentOperations.tableBlocks(in: editor.document).first)
        let original = try CoreDocumentOperations.table(block.id, in: editor.document)
        #expect(original.rows.count == rows && original.columns.count == columns)
        let prefs = AppPreferences(defaults: try #require(UserDefaults(suiteName: "CoreCSVProbe." + UUID().uuidString)))
        let container = try AppStartup.memoryContainer()
        let root = MainSplitWorkspaceView(isolatedCore: f.workspace.navigation, workspace: f.workspace)
        let before = Phase1Clock.probe()
        let window = SystemPageHost.window(root, container: container, scheme: .light, locale: "en",
            size: DaybookMetrics.Window.workspaceMinSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let mounted = Phase1Clock.probe()
        let fields = editors(window.contentView).filter { $0.string.hasPrefix("Probe ") }
        #expect(fields.count <= 48)
        let cell = try #require(fields.first { $0.string == "Probe 0:0" })
        try #require(window.makeFirstResponder(cell))
        let beforeInput = Phase1Clock.probe()
        cell.insertText("edited", replacementRange: NSRange(location: 0, length: cell.string.utf16.count))
        window.contentView?.layoutSubtreeIfNeeded()
        let afterInput = Phase1Clock.probe()
        let updated = try CoreDocumentOperations.table(block.id, in: editor.document)
        #expect(updated.rows[0].cells[0].text == "edited" && editor.isDirty)
        let mountTime = Phase1Clock.delta(before, mounted), inputTime = Phase1Clock.delta(beforeInput, afterInput)
        let report = """
            \(rows)x\(columns) synthetic imported cells in minimum native window; mounted cell editors \(fields.count)
            mount including focus and host settle \(mountTime.wallMs) ms / main CPU \(mountTime.mainCpuMs) ms
            first cell native input + synchronous layout \(inputTime.wallMs) ms / main CPU \(inputTime.mainCpuMs) ms
            process resident bytes \(before.rss) -> \(mounted.rss) -> \(afterInput.rss); footprint \(before.footprint) -> \(mounted.footprint)
            """
        Attachment.record(Data(report.utf8), named: "table-native-\(rows)x\(columns).txt")
        if rows == 256 {
            try #require(f.command("/record draft-save @current"))
            SystemPageHost.release(window)
            try f.store.close()
            try await verifyColdExport(f.disk, rows: rows, columns: columns)
        }
    }

    private func verifyColdExport(_ disk: OrdinaryLibraryWorkspaceFixture, rows: Int, columns: Int) async throws {
        let reopened = try CSVWorkspaceFixture(existing: disk)
        defer { reopened.close() }
        #expect(!reopened.command("/content table-export Owner --owner record --table-index 1 --name full.csv"))
        await reopened.delivery.work?.value
        #expect(reopened.delivery.items.last?.status == .delivered)
        let exported = try reopened.exportRows("full.csv")
        var expected = (0..<rows).map { row in (0..<columns).map { "Probe \(row):\($0)" } }
        expected[0][0] = "edited"
        #expect(reopened.textBytes(exported) == reopened.textBytes(expected))
    }

    private func editors(_ view: NSView?) -> [DaybookAppKitTextView] {
        guard let view else { return [] }
        if let editor = view as? DaybookAppKitTextView, !editor.isFieldEditor { return [editor] }
        return view.subviews.flatMap(editors)
    }
}
