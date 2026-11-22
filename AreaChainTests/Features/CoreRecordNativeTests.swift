import AppKit
import ApplicationCore
import CoreContracts
import Domain
import LocalData
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreRecordNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func bothRealConsumersRenderStructuredBodiesInTheExistingWorkspace(language: String, scheme: ColorScheme) async throws {
        let data = try CoreRecordNativeData(); defer { data.close() }
        for owner in ["task", "record"] {
            data.workspace.navigation.selectedTab = owner == "task" ? .allItems : .diary
            for minimum in [false, true] {
                let size = minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
                let host = try CoreTaskNativeHost(data: data.task, language: language, scheme: scheme,
                    size: size, workspace: data.workspace)
                defer { host.close() }
                try await SystemPageHost.settle(host.window)
                #expect(host.fields.contains {
                    $0.placeholderString == L10n.string("content.search.currentList", locale: host.locale)
                })
                let buttons = try host.strings(role: "AXButton")
                #expect(buttons.contains(L10n.string("core.tasks.save", locale: host.locale)))
                #expect(buttons.contains(L10n.string("content.draft.discard", locale: host.locale)))
                #expect(host.editors.contains { $0.string == "Shared structured body / 共用正文" })
                #expect(host.editors.contains { $0.string == "Table cell / 表格单元格" })
                let labels = try host.strings(role: "AXStaticText")
                #expect(labels.contains(L10n.format("content.table.number", locale: host.locale, 1)))
                #expect(labels.contains(L10n.format("content.table.number", locale: host.locale, 2)))
                #expect(labels.contains(L10n.format("content.table.row.number", locale: host.locale, 1)))
                #expect(labels.contains(L10n.format("content.table.column.number", locale: host.locale, 2)))
                try SystemPageHost.assertContained(["syntax.workspace.header.bounds", "syntax.workspace.search.bounds",
                                                   "syntax.workspace.actions.bounds"], in: host.window)
                #expect(host.window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == (scheme == .dark ? .darkAqua : .aqua))
                if owner == "record", language == "en", scheme == .light, !minimum {
                    try host.attachPNG("core-record-native-en-light-normal")
                }
                if owner == "record", language == "zh-Hans", scheme == .dark, minimum {
                    try host.attachPNG("core-record-native-zh-dark-minimum")
                }
            }
        }
    }
}

@Suite(.serialized) @MainActor
struct CoreRecordNativeInputTests {
    @Test func workspaceSearchReturnEditsTheNumberedTableDirectly() async throws {
        let data = try CoreRecordNativeData(); defer { data.close() }
        data.workspace.navigation.selectedTab = .diary
        let host = try CoreTaskNativeHost(data: data.task, language: "en", workspace: data.workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let field = try #require(host.fields.first {
            $0.placeholderString == L10n.string("content.search.currentList", locale: host.locale)
        })
        try #require(host.window.makeFirstResponder(field))
        let input = try #require(field.currentEditor() as? NSTextView)
        let command = #"/content cell-set "Structured record / 结构化记录" --owner record --table-index 2 --row-index 2 --column-index 1 --text targeted"#
        input.insertText(command, replacementRange: .init(location: 0, length: input.string.utf16.count))
        host.window.sendEvent(try host.returnEvent())
        try await SystemPageHost.settle(host.window)
        let saved = try data.records.readTarget(.name("Structured record / 结构化记录"))
        let tables = CoreDocumentOperations.tableBlocks(in: saved.document)
        let first = try CoreDocumentOperations.table(tables[0].id, in: saved.document)
        let second = try CoreDocumentOperations.table(tables[1].id, in: saved.document)
        #expect(first.rows[0].cells[0].text == "Table cell / 表格单元格")
        #expect(second.rows[1].cells[0].text == "targeted")
        #expect(host.editors.contains { $0.string == "targeted" })
        #expect(data.task.session.commandDraft.isEmpty)
    }

    @Test(arguments: ["task", "record"])
    func sharedBodyProtectsMarkedTextAndKeepsSingleInsertionUndoBeforeSaving(owner: String) async throws {
        let data = try CoreRecordNativeData(); defer { data.close() }
        data.workspace.navigation.selectedTab = owner == "task" ? .allItems : .diary
        let draft = owner == "task" ? try #require(data.task.session.activeEditDraft?.document) :
            try #require(data.records.activeDraft?.document)
        let host = try CoreTaskNativeHost(data: data.task, workspace: data.workspace); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let editor = try #require(host.editors.first { $0.string == "Shared structured body / 共用正文" })
        editor.scrollRangeToVisible(.init(location: 0, length: 0))
        try #require(host.window.makeFirstResponder(editor))
        let beforeTask = data.task.port.requests.count, beforeRecord = data.recordPort.commits
        editor.setMarkedText("组合", selectedRange: .init(location: 2, length: 0),
            replacementRange: .init(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        #expect(host.window.performKeyEquivalent(with: try host.returnEvent(command: true)))
        try await SystemPageHost.settle(host.window)
        #expect(data.task.port.requests.count == beforeTask && data.recordPort.commits == beforeRecord)
        #expect(editor.hasMarkedText())
        editor.unmarkText()
        try await SystemPageHost.settle(host.window)
        let baseline = editor.string
        let block = try #require(draft.document.blocks.first { block in
            (try? draft.text(at: .block(block.id))) == baseline
        })
        #expect(Array(try draft.text(at: .block(block.id)).utf8) == Array(baseline.utf8))
        let undo = try #require(editor.undoManager)
        undo.removeAllActions(); editor.breakUndoCoalescing()
        editor.insertText("Single insertion / 单次输入", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
        #expect(undo.canUndo)
        undo.undo()
        try await SystemPageHost.settle(host.window)
        #expect(Array(editor.string.utf8) == Array(baseline.utf8))
        #expect(Array(try draft.text(at: .block(block.id)).utf8) == Array(baseline.utf8))
        undo.redo()
        try await SystemPageHost.settle(host.window)
        #expect(editor.string == "Single insertion / 单次输入")
        #expect(try draft.text(at: .block(block.id)) == editor.string)
        #expect(host.window.performKeyEquivalent(with: try host.returnEvent(command: true)))
        try await SystemPageHost.settle(host.window)
        #expect(owner == "task" ? data.task.port.requests.count == beforeTask + 1 : data.recordPort.commits == beforeRecord + 1)
        let saved = try data.task.store.readObjectDocument(draft.document.owner.object)
        #expect(try saved?.document.text(at: .init(owner: draft.document.owner.object, position: .block(block.id))) == editor.string)
    }
}

@MainActor private final class CoreRecordNativeData {
    let task: CoreTaskSessionFixture
    let recordPort: CoreNativeRecordPort
    let records: CoreRecordSession
    let workspace: CoreWorkspaceSession
    init() throws {
        task = try CoreTaskSessionFixture()
        recordPort = CoreNativeRecordPort(task.store)
        records = try CoreRecordSession(port: recordPort, library: task.library, commandBuffer: task.session.commandBuffer)
        workspace = CoreWorkspaceSession(tasks: task.session, records: records, objects: task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
        let item = try task.seed("Structured task / 结构化事项")
        task.session.beginEditing(item)
        let taskEditor = try #require(task.session.activeEditDraft?.document)
        let first = try #require(taskEditor.document.blocks.first)
        try taskEditor.stage(.replaceText(first.id, "Shared structured body / 共用正文"))
        records.creator.title = "Structured record / 结构化记录"
        try CoreDocumentOperations.apply(.insertText(.paragraph, text: "Shared structured body / 共用正文", before: nil),
            to: records.creator.document)
        for editor in [taskEditor, records.creator.document] {
            try CoreDocumentOperations.apply(.insertTable(before: nil), to: editor)
            let block = try #require(editor.document.blocks.last)
            guard case .table(let table) = block.content else { throw CoreContentFailure.invalidTarget }
            try CoreDocumentOperations.apply(.setCell(block.id, row: table.rows[0].id,
                column: table.columns[0], text: "Table cell / 表格单元格"), to: editor)
            try CoreDocumentOperations.apply(.insertText(.paragraph, text: "Between tables / 表格之间", before: nil), to: editor)
            try CoreDocumentOperations.apply(.insertTable(before: nil), to: editor)
        }
        #expect(records.saveCreator())
    }
    func close() { task.close() }
}

private final class CoreNativeRecordPort: RecordPersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var count = 0
    var commits: Int { lock.lock(); defer { lock.unlock() }; return count }
    init(_ store: TemporaryTaskStore) { self.store = store }
    func readRecord(_ reference: ObjectRef) throws -> RecordAggregateSnapshot? { try store.readRecord(reference) }
    func readRecordTarget(_ lookup: RecordTargetLookup) throws -> RecordAggregateSnapshot { try store.readRecordTarget(lookup) }
    func listRecords(limit: Int, after: RecordListCursor?) throws -> RecordPage { try store.listRecords(limit: limit, after: after) }
    func listRecords(on day: CivilDate, limit: Int, after: RecordDayListCursor?) throws -> RecordDayPage {
        try store.listRecords(on: day, limit: limit, after: after)
    }
    func resolveRecord(_ request: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>? { try store.resolveRecord(request) }
    func commitRecord(_ request: LocalRecordRequest) throws -> CommitOutcome<RecordAggregateSnapshot> {
        lock.lock(); count += 1; lock.unlock()
        return try store.commitRecord(request)
    }
}
