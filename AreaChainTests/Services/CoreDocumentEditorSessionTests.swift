import CoreContracts
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreDocumentEditorSessionTests {
    @Test(arguments: [DocumentOwner.Kind.taskDescription, .record])
    func bothConsumersKeepBlockIdentityTextAndDraftUndo(kind: DocumentOwner.Kind) throws {
        let first = try ContentBlock(id: .fresh(), content: .paragraph("original"))
        let second = try ContentBlock(id: .fresh(), content: .heading(level: 2, text: "heading"))
        let document = try document(kind, blocks: [first, second])
        let editor = CoreDocumentEditorSession(document)
        try editor.stage([.replaceText(first.id, "合成正文\nEnglish"), .move(first.id, before: nil)])
        #expect(editor.document.blocks.map(\.id) == [second.id, first.id])
        #expect(try editor.text(at: .block(first.id)) == "合成正文\nEnglish")
        try editor.undoDraft()
        #expect(editor.document == document)
        try editor.redoDraft()
        #expect(editor.document.blocks.map(\.id) == [second.id, first.id])
        #expect(editor.baseline == document)
    }

    @Test func tableRowsColumnsAndCellLocationsDoNotRebindAfterMoves() throws {
        let column = TableColumnID.fresh(), row = TableRowID.fresh(), blockID = BodyBlockID.fresh()
        let table = try DocumentTable(columns: [column], rows: [.init(id: row, cells: [.init(column: column, text: "old")])])
        let source = try document(.record, blocks: [try ContentBlock(id: blockID, content: .table(table))])
        let editor = CoreDocumentEditorSession(source)
        let newRow = TableRowID.fresh(), newColumn = TableColumnID.fresh()
        try editor.stage(.table(blockID, .insertRow(.init(id: newRow, cells: [.init(column: column, text: "new")]), before: row)))
        try editor.stage(.table(blockID, .insertColumn(newColumn, values: [row: "old column", newRow: "多行\ntext"], before: column)))
        try editor.stage(.table(blockID, .moveRow(newRow, before: nil)))
        try editor.stage(.table(blockID, .moveColumn(newColumn, before: nil)))
        #expect(try editor.text(at: .tableCell(block: blockID, row: newRow, column: newColumn)) == "多行\ntext")
        try editor.stage(.table(blockID, .removeRow(row)))
        try editor.stage(.table(blockID, .removeColumn(column)))
        #expect(try editor.text(at: .tableCell(block: blockID, row: newRow, column: newColumn)) == "多行\ntext")
        #expect(editor.document.blocks.first?.id == blockID)
    }

    @Test func invalidStructuralEditLeavesTheWholeDraftAndIDsIntact() throws {
        let column = TableColumnID.fresh(), row = TableRowID.fresh(), block = BodyBlockID.fresh()
        let table = try DocumentTable(columns: [column], rows: [.init(id: row, cells: [.init(column: column, text: "retain")])])
        let source = try document(.record, blocks: [try ContentBlock(id: block, content: .table(table))])
        let editor = CoreDocumentEditorSession(source)
        #expect(throws: (any Error).self) { try editor.stage(.table(block, .removeRow(row))) }
        #expect(editor.document == source && editor.edits.isEmpty)
        try editor.stage(.table(block, .setCell(row: row, column: column, text: "draft")))
        let before = editor.document
        #expect(throws: (any Error).self) {
            try editor.stage(.table(block, .insertColumn(.fresh(), values: [:], before: nil)))
        }
        #expect(editor.document == before)
        #expect(try editor.text(at: .tableCell(block: block, row: row, column: column)) == "draft")
    }

    @Test(arguments: [DocumentOwner.Kind.taskDescription, .record])
    func pendingSubmissionAcknowledgementKeepsLaterTypingAndUndoAgainstSavedRevision(kind: DocumentOwner.Kind) throws {
        let block = try ContentBlock(id: .fresh(), content: .paragraph("old"))
        let source = try document(kind, blocks: [block])
        let editor = CoreDocumentEditorSession(source)
        try editor.stage(.replaceText(block.id, "submitted"))
        let submission = try editor.prepareSubmission()
        try editor.stage(.replaceText(block.id, "later"))
        try editor.stage(.replaceText(block.id, "later again"))
        #expect(editor.edits.count == 2)
        let saved = try source.applying(submission.edits, context: submission.context).document
        try editor.acknowledge(submission, saved: saved)
        #expect(editor.baseline == saved)
        #expect(editor.pending == nil)
        #expect(editor.isDirty)
        #expect(try editor.text(at: .block(block.id)) == "later again")
        try editor.undoDraft()
        #expect(try editor.text(at: .block(block.id)) == "submitted")
        try editor.redoDraft()
        #expect(try editor.text(at: .block(block.id)) == "later again")
        let next = try editor.prepareSubmission()
        #expect(next.context.expectedRevision == saved.revision)
        #expect(next.edits.count == 1)
    }

    @Test(arguments: [DocumentOwner.Kind.taskDescription, .record])
    func acknowledgementChecksCompleteDocumentAndFrozenSubmission(kind: DocumentOwner.Kind) throws {
        let block = try ContentBlock(id: .fresh(), content: .paragraph("old"))
        let source = try document(kind, blocks: [block])
        let editor = CoreDocumentEditorSession(source)
        try editor.stage(.replaceText(block.id, "saved"))
        let submission = try editor.prepareSubmission()
        let expected = try source.applying(submission.edits, context: submission.context).document
        let wrongRevision = try ContentDocument(owner: expected.owner, revision: .fresh(), blocks: expected.blocks)
        #expect(throws: (any Error).self) { try editor.acknowledge(submission, saved: wrongRevision) }
        let wrongOwner = try ContentDocument(owner: .init(object: .init(library: source.owner.object.library, object: .fresh()),
            kind: source.owner.kind), revision: expected.revision, blocks: expected.blocks)
        #expect(throws: (any Error).self) { try editor.acknowledge(submission, saved: wrongOwner) }
        let changed = CoreDocumentSubmission(id: submission.id, editorID: submission.editorID, baseline: source,
            preview: submission.preview, edits: submission.edits,
            context: .init(owner: source.owner, expectedRevision: source.revision, newRevision: .fresh()))
        #expect(throws: (any Error).self) { try editor.acknowledge(changed, saved: expected) }
        #expect(editor.pending == submission)
        #expect(try editor.text(at: .block(block.id)) == "saved")
        try editor.acknowledge(submission, saved: expected)
        #expect(editor.baseline == expected && !editor.isDirty)
    }

    @Test func noChangeAcknowledgementKeepsOriginalRevisionAndEmptyBatchPreservesRedo() throws {
        let block = try ContentBlock(id: .fresh(), content: .paragraph("old"))
        let source = try document(.record, blocks: [block])
        let editor = CoreDocumentEditorSession(source)
        let submission = try editor.prepareSubmission()
        #expect(throws: (any Error).self) {
            try editor.acknowledge(submission, saved: ContentDocument(owner: source.owner, revision: .fresh(), blocks: source.blocks))
        }
        try editor.acknowledge(submission, saved: source)
        #expect(editor.baseline.revision == source.revision)
        try editor.stage(.replaceText(block.id, "draft"))
        try editor.undoDraft()
        #expect(editor.canRedo)
        try editor.stage([])
        #expect(editor.canRedo && !editor.canUndo)
        try editor.redoDraft()
        #expect(try editor.text(at: .block(block.id)) == "draft")
    }

    @Test(arguments: [DocumentOwner.Kind.taskDescription, .record])
    func acknowledgementRetainsLaterRedoWhenTailWasUndoneDuringPending(kind: DocumentOwner.Kind) throws {
        let block = try ContentBlock(id: .fresh(), content: .paragraph("old"))
        let source = try document(kind, blocks: [block])
        let editor = CoreDocumentEditorSession(source)
        try editor.stage(.replaceText(block.id, "submitted"))
        let submission = try editor.prepareSubmission()
        try editor.stage(.replaceText(block.id, "later"))
        try editor.undoDraft()
        let saved = try source.applying(submission.edits, context: submission.context).document
        try editor.acknowledge(submission, saved: saved)
        #expect(editor.canRedo && !editor.isDirty)
        try editor.redoDraft()
        #expect(try editor.text(at: .block(block.id)) == "later")
    }

    @Test func pendingPrefixCannotBeUndoneOrAcknowledgedByAnotherResult() throws {
        let block = try ContentBlock(id: .fresh(), content: .paragraph("old"))
        let source = try document(.record, blocks: [block])
        let editor = CoreDocumentEditorSession(source)
        try editor.stage(.replaceText(block.id, "unique draft"))
        let submission = try editor.prepareSubmission()
        #expect(throws: (any Error).self) { try editor.undoDraft() }
        #expect(throws: (any Error).self) { try editor.acknowledge(submission, saved: source) }
        #expect(try editor.text(at: .block(block.id)) == "unique draft")
        #expect(editor.pending == submission)
        editor.rejected(submission)
        try editor.undoDraft()
        #expect(editor.document == source)
    }

    private func document(_ kind: DocumentOwner.Kind, blocks: [ContentBlock]) throws -> ContentDocument {
        try .init(owner: .init(object: .init(library: .fresh(), object: .fresh()), kind: kind), revision: .fresh(), blocks: blocks)
    }
}
