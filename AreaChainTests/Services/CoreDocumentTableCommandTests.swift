import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreDocumentTableCommandTests {
    @Test(arguments: ["task", "record"])
    func indicesFollowTableOrderAndKeepCellIdentityAfterReopening(owner: String) throws {
        let f = try TableCommandFixture(owner); defer { f.close() }
        try f.prepareTables()
        let initial = try f.tables()
        try #require(initial.count == 2)
        try f.run("cell-set", #"--table-index 2 --row-index 2 --column-index 1 --text "第一行\nSecond line""#, chinese: "修改单元格")
        try f.run("row-add", "--table-index 2 --before-row-index 2")
        try f.run("column-add", "--table-index 2 --before-column-index 1")
        let expanded = try f.table(2)
        let newRow = expanded.rows[1].id, newColumn = expanded.columns[0]
        #expect(expanded.rows.map(\.id) == [initial[1].table.rows[0].id, newRow, initial[1].table.rows[1].id])
        #expect(expanded.columns == [newColumn] + initial[1].table.columns)

        try f.run("row-move", "--table-index 2 --row-index 3 --before-row-index 1")
        try f.run("column-move", "--table-index 2 --column-index 2")
        try f.run("row-remove", "--table-index 2 --row-index 3")
        try f.run("column-remove", "--table-index 2 --column-index 1")
        let reordered = try f.table(2)
        #expect(reordered.rows.map(\.id) == Array(initial[1].table.rows.map(\.id).reversed()))
        #expect(reordered.columns == Array(initial[1].table.columns.reversed()))
        #expect(reordered.rows[0].cells[1].text == "第一行\nSecond line")

        try f.run("table-add", "--before-table-index 1")
        try f.run("block-move", "--table-index 3 --before-table-index 1")
        try f.run("block-remove", "--table-index 2")
        let final = try f.tables()
        #expect(final.map(\.block) == Array(initial.map(\.block).reversed()))
        #expect(final[0].table == reordered)
        #expect(final[1].table == initial[0].table)
        let stored = try f.stored()
        try f.store.close()
        let reopened = try f.disk.slot.openExisting().store
        defer { try? reopened.close() }
        let saved = try reopened.readObjectDocument(stored.owner.object)
        #expect(saved?.document == stored)
    }

    @Test(arguments: ["task", "record"])
    func oldIDsAndMixedAxesStillReferToTheExplicitTargets(owner: String) throws {
        let f = try TableCommandFixture(owner); defer { f.close() }
        try f.prepareTables()
        let tables = try f.tables()
        let entry = try #require(tables.last)
        let row = entry.table.rows[1].id, column = entry.table.columns[0]
        try f.run("cell-set", "--block \(entry.block.rawValue) --row \(row.rawValue) --column \(column.rawValue) --text stable")
        try f.run("row-add", "--table-index 2 --before \(row.rawValue)")
        try f.run("column-move", "--block \(entry.block.rawValue) --column-index 1")
        let current = try f.table(2)
        #expect(current.rows.last?.id == row)
        #expect(current.columns.last == column)
        #expect(current.rows.last?.cells.last?.text == "stable")
    }

    @Test(arguments: ["task", "record"])
    func rejectsInvalidSelectorsWithoutSubmittingAndUsesTheDraftOrderOnlyWhenRequested(owner: String) throws {
        let f = try TableCommandFixture(owner); defer { f.close() }
        try f.prepareTables()
        let original = try f.stored(), table = try f.table(2)
        let block = try #require(original.blocks.last)
        let textBlock = try #require(original.blocks.first)
        let writes = f.writeCount
        let invalid: [(String, String)] = [
            ("cell-set", "--row-index 1 --column-index 1 --text missing-table"),
            ("cell-set", "--table-index 0 --row-index 1 --column-index 1 --text zero"),
            ("cell-set", "--table-index 2 --row-index 1 --column-index 3 --text bounds"),
            ("cell-set", "--table-index 2 --column-index 1 --text missing-row"),
            ("cell-set", "--table-index 2 --row-index --column-index 1 --text missing-value"),
            ("cell-set", "--table-index 2 --row-index 18446744073709551615 --column-index 1 --text huge"),
            ("cell-set", "--block \(textBlock.id.rawValue) --row-index 1 --column-index 1 --text non-table"),
            ("row-remove", "--table-index 2 --block \(block.id.rawValue) --row-index 1"),
            ("row-remove", "--table-index 2 --row-index 1 --row \(table.rows[0].id.rawValue)"),
            ("column-remove", "--table-index 2 --column-index 1 --column \(table.columns[0].rawValue)"),
            ("row-add", "--table-index 2 --before-row-index 1 --before \(table.rows[0].id.rawValue)"),
            ("column-move", "--table-index 2 --column-index 1 --before-column-index 3"),
            ("block-move", "--table-index 3 --before-table-index 1")
        ]
        for (kind, arguments) in invalid {
            let input = f.source(kind, arguments)
            #expect(!f.submit(input), Comment(rawValue: input))
            #expect(f.tasks.commandDraft == input)
        }
        #expect(f.writeCount == writes)
        let afterRejections = try f.stored()
        #expect(afterRejections == original)
        try assertDraftOrder(f, original: original, originalTable: table)
        #expect(f.writeCount == writes)
    }

    private func assertDraftOrder(_ f: TableCommandFixture, original: ContentDocument, originalTable: DocumentTable) throws {
        try #require(f.submit("/\(f.owner) open \"Table subject\""))
        let draft = try #require(f.activeEditor)
        try f.run("row-add", "--table-index 2 --before-row-index 1 --draft")
        let localInput = "--table-index 2 --row-index 1 --column-index 1 --text local"
        try f.run("cell-set", localInput + " --draft")
        #expect(!f.submit(f.source("cell-set", localInput)))
        let localTable = try f.table(2, in: draft.document)
        #expect(localTable.rows[1].id == originalTable.rows[0].id)
        #expect(localTable.rows[0].cells[0].text == "local")
        let storedAfterDraft = try f.stored()
        #expect(storedAfterDraft == original)
        #expect(draft.isDirty)
    }

    @Test(arguments: ["task", "record"])
    func sameTextEnteredAfterAuthoritativeReadSurvivesItsOldAcknowledgement(owner: String) throws {
        let f = try TableCommandFixture(owner); defer { f.close() }
        try f.prepareTables()
        let input = f.source("cell-set", "--table-index 2 --row-index 1 --column-index 1 --text updated")
        f.afterNextRead { f.tasks.commandDraft = input }
        try #require(f.submit(input))
        #expect(f.tasks.commandDraft == input)
        let table = try f.table(2)
        #expect(table.rows[0].cells[0].text == "updated")
    }

    @Test(arguments: ["task", "record"])
    func concurrentReorderRejectsTheFrozenEditInsteadOfRetargetingIt(owner: String) throws {
        let f = try TableCommandFixture(owner); defer { f.close() }
        try f.prepareTables()
        let original = try f.table(2)
        f.afterNextRead { try f.reorderSecondTableOutsideCommandSession() }
        let input = f.source("cell-set", "--table-index 2 --row-index 1 --column-index 1 --text unsafe")
        #expect(!f.submit(input))
        #expect(f.tasks.commandDraft == input)
        let latest = try f.table(2)
        #expect(latest.rows.map(\.id) == Array(original.rows.map(\.id).reversed()))
        #expect(latest.columns == Array(original.columns.reversed()))
        #expect(latest.rows.flatMap(\.cells).allSatisfy { $0.text.isEmpty })
    }

    @Test(arguments: ["task", "record"], TableCommandRecovery.allCases)
    func historicalRecoveryKeepsNewerDisplayedOrderAndOriginalRequest(owner: String, recovery: TableCommandRecovery) throws {
        for noChange in [false, true] {
            try assertRecoveryOrder(owner: owner, recovery: recovery, noChange: noChange)
        }
    }

    private func assertRecoveryOrder(owner: String, recovery: TableCommandRecovery, noChange: Bool) throws {
        let f = try TableCommandFixture(owner); defer { f.close() }
        try f.prepareTables()
        let original = try f.table(2)
        let input = try f.loseReplyAndReorder(noChange: noChange)
        let reordered = try f.stored()
        let opened = noChange ? try #require(f.activeEditor) : try f.openEditor()
        #expect((opened.document == reordered) == !noChange)
        f.tasks.commandDraft = input
        let recovered = try f.recover(recovery)
        try #require(recovered)
        #expect(f.tasks.commandDraft == input)
        let currentEditor = try #require(f.activeEditor)
        #expect(currentEditor.document == reordered)
        if !noChange { #expect(currentEditor === opened) }
        let latest = try f.stored(), table = try f.table(2, in: latest)
        #expect(latest == reordered)
        #expect(table.rows.last?.id == original.rows[0].id)
        #expect(table.columns.last == original.columns[0])
        #expect(table.rows.last?.cells.last?.text == (noChange ? "" : "original-target"))
        let displayed = try f.table(2, in: currentEditor.document)
        try f.run("cell-set", "--table-index 2 --row-index 1 --column-index 1 --text visible-target")
        let saved = try f.table(2)
        #expect(saved.rows[0].id == displayed.rows[0].id && saved.columns[0] == displayed.columns[0])
        #expect(saved.rows[0].cells[0].text == "visible-target")
        #expect(saved.rows[1].cells[1].text == (noChange ? "" : "original-target"))
    }

    @Test(arguments: ["task", "record"], TableCommandRecovery.allCases)
    func recoveryReadFailureReportsTheConfirmedSaveWithoutInventingCurrentRecordAccess(owner: String, recovery: TableCommandRecovery) throws {
        let f = try TableCommandFixture(owner); defer { f.close() }
        try f.prepareTables()
        let input = try f.loseReplyAndReorder()
        let current = try f.stored()
        let opened = try f.openEditor()
        try #require(opened.document == current)
        f.tasks.commandDraft = input
        f.afterNextCurrentRead { throw TaskPersistenceError.unavailable }
        let recovered = try f.recover(recovery)
        try #require(recovered)
        #expect(f.tasks.messageKey == "core.tasks.savedRefreshFailed")
        #expect(f.tasks.feedbackText(locale: .init(identifier: "en")) == "Saved. Automatic refresh failed.")
        #expect(f.tasks.feedbackText(locale: .init(identifier: "zh-Hans")) == "已保存。自动刷新失败。")
        #expect(!f.tasks.hasPendingWrite && !f.records.hasPendingRequests)
        #expect(f.tasks.commandDraft == input)
        if owner == "record" {
            #expect(f.activeEditor == nil && !f.workspace.owns(opened))
            #expect(f.records.recycling.heldDrafts.isEmpty)
        } else { #expect(f.activeEditor === opened) }
        #expect(opened.document == current)
        let latest = try f.stored()
        #expect(latest == current)
    }

    @Test(arguments: ["task", "record"], TableCommandRecovery.allCases)
    func recoveryLeavesAnEditorWithNewerLocalChangesUntouched(owner: String, recovery: TableCommandRecovery) throws {
        let f = try TableCommandFixture(owner); defer { f.close() }
        try f.prepareTables()
        _ = try f.loseReplyAndReorder()
        let current = try f.stored()
        let opened = try f.openEditor()
        try #require(opened.document == current)
        try f.run("cell-set", "--table-index 2 --row-index 1 --column-index 1 --text draft-only --draft")
        let draft = opened.document
        var checkedRecordEligibility = false
        f.afterNextCurrentRead {
            if owner == "record" { checkedRecordEligibility = true }
            else { Issue.record("事项的脏稿恢复不读取新正文") }
        }
        let recovered = try f.recover(recovery)
        try #require(recovered)
        #expect(f.tasks.messageKey == "core.tasks.saved")
        #expect(checkedRecordEligibility == (owner == "record"))
        #expect(f.activeEditor === opened && opened.isDirty && opened.document == draft && opened.baseline == current)
        let latest = try f.stored()
        #expect(latest == current)
    }

    @Test(arguments: TableCommandRecovery.allCases)
    func recordRecoveryRefreshesANowCleanEditorAfterItsOwnSave(recovery: TableCommandRecovery) throws {
        let f = try TableCommandFixture("record"); defer { f.close() }
        try f.prepareTables()
        let editor = try f.openEditor()
        let draft = try #require(f.records.activeDraft)
        try f.run("cell-set", "--table-index 2 --row-index 1 --column-index 1 --text submitted --draft")
        f.recordPort.loseNextReply()
        try #require(!f.records.save(draft))
        try #require(editor.pending != nil)
        try f.reorderSecondTableOutsideCommandSession()
        try assertCurrentRecordAfterRecovery(f, recovery: recovery)
    }

    @Test(arguments: TableCommandRecovery.allCases)
    func recordRecoveryRefreshesTheCleanEditorCreatedFromItsOriginalReceipt(recovery: TableCommandRecovery) throws {
        let f = try TableCommandFixture("record"); defer { f.close() }
        f.records.creator.title = "Table subject"
        let editor = f.records.creator.document
        for _ in 0..<2 { try CoreDocumentOperations.apply(.insertTable(before: nil), to: editor) }
        f.recordPort.loseNextReply()
        try #require(!f.records.saveCreator())
        try #require(editor.pending != nil)
        try f.reorderSecondTableOutsideCommandSession()
        try assertCurrentRecordAfterRecovery(f, recovery: recovery)
    }

    private func assertCurrentRecordAfterRecovery(_ f: TableCommandFixture, recovery: TableCommandRecovery) throws {
        let current = try f.stored()
        let recovered = try f.recover(recovery)
        try #require(recovered)
        let opened = try #require(f.activeEditor)
        #expect(opened.document == current && !opened.isDirty && opened.pending == nil)
        let latest = try f.stored()
        #expect(latest == current)
        #expect(f.tasks.messageKey == "core.tasks.saved")
    }

    @Test(arguments: ["en", "zh-Hans"])
    func helpShowsExactlyOneLocatorPerRequiredAxis(locale: String) throws {
        let f = try TableCommandFixture("task"); defer { f.close() }
        let entries = CoreCommandCatalog.entries(registry: f.workspace.registry, locale: .init(identifier: locale), input: "/")
        let cell = try #require(entries.first { $0.id == "content.cell-set" })
        #expect(cell.prefix == (locale == "en" ? "/content cell-set" : "/正文 修改单元格"))
        for group in ["(--table-index <1+> | --block <UUID>)", "(--row-index <1+> | --row <UUID>)",
                      "(--column-index <1+> | --column <UUID>)"] {
            #expect(cell.synopsis.contains(group))
        }
        let move = try #require(entries.first { $0.id == "content.row-move" })
        #expect(move.synopsis.contains("[--before-row-index <1+> | --before <UUID>]"))
    }
}

enum TableCommandRecovery: CaseIterable { case resolve, retry }

@MainActor private final class TableCommandFixture {
    let disk: OrdinaryLibraryWorkspaceFixture
    let store: TemporaryTaskStore
    let owner: String
    let taskPort: CoreTaskFaultPort
    let recordPort: CoreRecordAcknowledgementPort
    let workspace: CoreWorkspaceSession
    var tasks: CoreTaskSession { workspace.tasks }
    var records: CoreRecordSession { workspace.records }
    var writeCount: Int { taskPort.requests.count + recordPort.requests.count }
    var activeEditor: CoreDocumentEditorSession? {
        owner == "task" ? tasks.activeEditDraft?.document : records.activeDraft?.document
    }

    init(_ owner: String) throws {
        self.owner = owner
        disk = try OrdinaryLibraryWorkspaceFixture()
        let opened = try disk.slot.createAndOpen()
        store = opened.store
        taskPort = CoreTaskFaultPort(store)
        recordPort = CoreRecordAcknowledgementPort(store)
        let tasks = CoreTaskSession(port: taskPort, library: opened.library)
        let records = try CoreRecordSession(port: recordPort, library: opened.library, commandBuffer: tasks.commandBuffer)
        workspace = CoreWorkspaceSession(tasks: tasks, records: records, objects: store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
    }

    func close() { try? store.close() }

    func prepareTables() throws {
        let create = owner == "task" ? #"/task create --title "Table subject" --body Intro"# :
            #"/record create Intro --title "Table subject""#
        try #require(submit(create))
        try run("table-add", "")
        try run("block-add", "--text separator")
        try run("table-add", "")
    }

    func source(_ kind: String, _ arguments: String, chinese: String? = nil) -> String {
        let action = chinese.map { "/正文 " + $0 } ?? "/content " + kind
        return action + " \"Table subject\" --owner " + owner + (arguments.isEmpty ? "" : " " + arguments)
    }

    func submit(_ input: String) -> Bool {
        tasks.commandDraft = input
        return tasks.submitCommand()
    }

    func run(_ kind: String, _ arguments: String, chinese: String? = nil) throws {
        let input = source(kind, arguments, chinese: chinese)
        try #require(submit(input), Comment(rawValue: input))
        #expect(tasks.commandDraft.isEmpty)
    }

    func stored() throws -> ContentDocument {
        if owner == "task" { return try store.readTarget(.name("Table subject")).document }
        return try store.readRecordTarget(.name("Table subject")).document
    }

    func tables() throws -> [(block: BodyBlockID, table: DocumentTable)] {
        try stored().blocks.compactMap { block in
            guard case .table(let table) = block.content else { return nil }
            return (block.id, table)
        }
    }

    func table(_ index: Int, in document: ContentDocument? = nil) throws -> DocumentTable {
        let document = try document ?? stored()
        let blocks = CoreDocumentOperations.tableBlocks(in: document)
        try #require(blocks.indices.contains(index - 1))
        let block = blocks[index - 1]
        return try CoreDocumentOperations.table(block.id, in: document)
    }

    func afterNextRead(_ action: @escaping () throws -> Void) {
        if owner == "task" { taskPort.afterNextTargetRead(action) }
        else { recordPort.afterNextTargetRead(action) }
    }

    func afterNextCurrentRead(_ action: @escaping () throws -> Void) {
        if owner == "task" { taskPort.afterNextTargetRead(action) }
        else { recordPort.afterNextCurrentRead(action) }
    }

    func loseReplyAndReorder(noChange: Bool = false) throws -> String {
        _ = try openEditor()
        if owner == "task" { taskPort.behavior = .loseReply }
        else { recordPort.loseNextReply() }
        let text = noChange ? #""""# : "original-target"
        let input = source("cell-set", "--table-index 2 --row-index 1 --column-index 1 --text " + text)
        try #require(!submit(input))
        #expect(tasks.commandDraft == input)
        if owner == "task" {
            let request = try #require(tasks.pendingRequest)
            let outcome = try store.resolve(request.reference)
            try assertReceipt(outcome, noChange: noChange)
        } else {
            let request = try #require(recordPort.requests.last)
            let outcome = try store.resolveRecord(request.reference)
            try assertReceipt(outcome, noChange: noChange)
        }
        try reorderSecondTableOutsideCommandSession()
        return input
    }

    func openEditor() throws -> CoreDocumentEditorSession {
        try #require(submit("/\(owner) open \"Table subject\""))
        return try #require(activeEditor)
    }

    private func assertReceipt<Output>(_ outcome: CommitOutcome<Output>?, noChange: Bool) throws {
        let matches: Bool
        switch (outcome, noChange) {
        case (.some(.noChange), true), (.some(.alreadyCommitted), false): matches = true
        default: matches = false
        }
        try #require(matches, "原请求必须已持久记录对应的结果")
    }

    func recover(_ operation: TableCommandRecovery) throws -> Bool {
        let writes = writeCount
        let replaying = operation == .retry
        if owner == "task" {
            let request = try #require(tasks.pendingRequest)
            let success = tasks.invoke(replaying ? .retry : .resolve)
            #expect(writeCount == writes + (replaying ? 1 : 0))
            if replaying { #expect(taskPort.requests.suffix(2).allSatisfy { $0 == request }) }
            #expect(tasks.pendingRequest == nil)
            return success
        }
        let object = try stored().owner.object
        let request = try #require(recordPort.requests.last)
        let success = workspace.invokeRecord(replaying ? .retry : .resolve, input: .init(target: object))
        #expect(writeCount == writes + (replaying ? 1 : 0))
        if replaying { #expect(recordPort.requests.suffix(2).allSatisfy { $0 == request }) }
        #expect(!records.hasPendingRequests)
        return success
    }

    func reorderSecondTableOutsideCommandSession() throws {
        if owner == "task" {
            let value = try store.readTarget(.name("Table subject"))
            let editor = CoreDocumentEditorSession(value.document)
            let submission = try stageReorder(in: editor)
            let mutation = try CoreTaskRequests.mutation(.edit, fields: ["title": value.definition.title], item: value,
                library: workspace.library, document: submission)
            guard case .committed = try store.commit(.init(reference: request(), mutation: mutation)) else {
                throw CoreTaskFailure.rejected
            }
        } else {
            let value = try store.readRecordTarget(.name("Table subject"))
            let draft = try CoreRecordEditDraft(value)
            let submission = try stageReorder(in: draft.document)
            let mutation = try CoreRecordRequests.edit(draft, submission: submission, at: .now, calendar: .current)
            guard case .committed = try store.commitRecord(.init(reference: request(), mutation: mutation)) else {
                throw CoreRecordFailure.rejected
            }
        }
    }

    private func stageReorder(in editor: CoreDocumentEditorSession) throws -> CoreDocumentSubmission {
        let block = try #require(CoreDocumentOperations.tableBlocks(in: editor.document).last)
        let original = try CoreDocumentOperations.table(block.id, in: editor.document)
        try CoreDocumentOperations.apply(.moveRow(block.id, original.rows[0].id, before: nil), to: editor)
        try CoreDocumentOperations.apply(.moveColumn(block.id, original.columns[0], before: nil), to: editor)
        return try editor.prepareSubmission()
    }

    private func request() -> CommitRequestRef { .init(library: workspace.library, invocation: .fresh(), request: .fresh()) }
}
