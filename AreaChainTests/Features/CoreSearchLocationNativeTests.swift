import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreSearchLocationNativeTests {
    @Test(arguments: ["task", "record"])
    func firstMountRevealsTheExactDeepCellInBothClipsWithoutContinuouslyPullingScroll(owner: String) async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let target = try makeDeepDocument(owner, fixture: f)
        #expect(f.workspace.open(.current(target.object), position: .object))
        let host = try CoreTaskNativeHost(data: f.task, size: DaybookMetrics.Window.workspaceMinSize, workspace: f.workspace)
        defer { host.close() }
        try await SystemPageHost.settle(host.window)
        let first = try #require(f.workspace.preview)
        let initialAnchor = try anchor(first.document.id, in: host.window)
        let outerBefore = try #require(scrolls(of: initialAnchor).last)
        let initialID = CoreDocumentLocationReveal.cellIdentifier(first.document.id, block: target.block, row: target.row, column: target.column)
        #expect(!SystemPageHost.identifiers(in: host.window).contains(initialID))
        #expect(outerBefore.contentView.bounds.origin.y == 0)
        f.workspace.invokePreviewClose()
        try await SystemPageHost.settle(host.window)
        #expect(f.workspace.preview == nil && initialAnchor.window == nil)
        f.task.session.commandDraft = "ExactDeepCellMarker"
        try await f.settle()
        let hit = try #require(f.search.items.first)
        #expect(hit.object.object == target.object && hit.locations == [.body(target.location)])
        #expect(f.workspace.invokeSearch(.open, input: .init(object: target.object,
            location: .body(target.location), source: f.search.source)))
        try await f.settle(); try await SystemPageHost.settle(host.window)
        let located = try #require(f.workspace.preview)
        #expect(located.document.id != first.document.id)
        let selected = try anchor(located.document.id, in: host.window)
        let clips = scrolls(of: selected)
        let outer = try #require(clips.last), inner = try #require(clips.first)
        try #require(outer !== inner)
        let exact = try cellFrame(located.document.id, target: target, in: host.window)
        let outerFrame = outer.contentView.convert(outer.contentView.bounds, to: nil)
        let innerFrame = inner.contentView.convert(inner.contentView.bounds, to: nil)
        #expect(outerFrame.insetBy(dx: -1, dy: -1).contains(exact))
        #expect(innerFrame.insetBy(dx: -1, dy: -1).contains(exact))
        #expect(outer.contentView.bounds.origin.y > 1 && inner.contentView.bounds.origin.x > 1)
        #expect(!selected.visibleRect.isEmpty)
        try host.attachPNG("core-search-deep-location-" + owner)
        outer.contentView.scroll(to: .zero); outer.reflectScrolledClipView(outer.contentView)
        try await SystemPageHost.settle(host.window)
        #expect(outer.contentView.bounds.origin.y == 0)
        let movedAway = try cellFrame(located.document.id, target: target, in: host.window)
        #expect(!movedAway.intersects(outer.contentView.convert(outer.contentView.bounds, to: nil)))
        #expect(f.workspace.invokeSearch(.open, input: .init(object: target.object,
            location: .body(target.location), source: f.search.source)))
        try await f.settle(); try await SystemPageHost.settle(host.window)
        let repeated = try #require(f.workspace.preview)
        #expect(repeated.document.id != located.document.id)
        let repeatedAnchor = try anchor(repeated.document.id, in: host.window)
        #expect(!repeatedAnchor.visibleRect.isEmpty)
        let repeatedOuter = try #require(scrolls(of: repeatedAnchor).last)
        #expect(repeatedOuter.contentView.bounds.origin.y > 1)
        #expect(f.command("/content close"))
        #expect(f.search.isPresented && f.task.session.commandDraft == "ExactDeepCellMarker")
        #expect(!f.workspace.hasPreview)
        #expect(f.workspace.open(.current(target.object), position: target.location.position))
        try await SystemPageHost.settle(host.window)
        #expect(f.workspace.open(.current(target.object), position: .object))
        try await SystemPageHost.settle(host.window)
        let reset = try #require(f.workspace.preview)
        let resetID = CoreDocumentLocationReveal.cellIdentifier(reset.document.id, block: target.block, row: target.row, column: target.column)
        #expect(!SystemPageHost.identifiers(in: host.window).contains(resetID))
    }

    private struct DeepTarget {
        let object: ObjectRef
        let block: BodyBlockID
        let row: TableRowID
        let column: TableColumnID
        var location: BodyLocation { .init(owner: object, position: .tableCell(block: block, row: row, column: column)) }
    }

    private func makeDeepDocument(_ owner: String, fixture f: CoreSearchFixture) throws -> DeepTarget {
        let task: TaskAggregateSnapshot?, record: RecordAggregateSnapshot?
        let editor: CoreDocumentEditorSession
        if owner == "task" {
            let value = try f.seedTask("Deep task", body: "top")
            task = value; record = nil; editor = CoreDocumentEditorSession(value.document)
        } else {
            let value = try f.seedRecord("Deep record", body: "top")
            task = nil; record = value; editor = CoreDocumentEditorSession(value.document)
        }
        for index in 0..<8 { try CoreDocumentOperations.apply(.insertText(.paragraph, text: "filler \(index)", before: nil), to: editor) }
        try CoreDocumentOperations.apply(.insertTable(before: nil), to: editor)
        let tableBlock = try #require(editor.document.blocks.last)
        for _ in 0..<10 { try CoreDocumentOperations.apply(.insertRow(tableBlock.id, before: nil), to: editor) }
        for _ in 0..<4 { try CoreDocumentOperations.apply(.insertColumn(tableBlock.id, before: nil), to: editor) }
        guard case .table(let table) = editor.document.blocks.last?.content else { throw CoreSearchFixtureError.unexpectedOutcome }
        let row = try #require(table.rows.last?.id), column = try #require(table.columns.last)
        try CoreDocumentOperations.apply(.setCell(tableBlock.id, row: row, column: column, text: "ExactDeepCellMarker"), to: editor)
        let submission = try editor.prepareSubmission()
        if let task {
            let mutation = try CoreTaskRequests.mutation(.edit, fields: ["title": task.definition.title], item: task,
                library: f.task.library, document: submission)
            guard case .committed = try f.task.store.commit(.init(reference: f.task.request(), mutation: mutation)) else {
                throw CoreSearchFixtureError.unexpectedOutcome
            }
        } else if let record {
            let draft = try CoreRecordEditDraft(record, document: editor)
            let mutation = try CoreRecordRequests.edit(draft, submission: submission, at: .now, calendar: .current)
            guard case .committed = try f.task.store.commitRecord(.init(reference: f.task.request(), mutation: mutation)) else {
                throw CoreSearchFixtureError.unexpectedOutcome
            }
        }
        return .init(object: editor.document.owner.object, block: tableBlock.id, row: row, column: column)
    }

    private func anchor(_ id: UUID, in window: NSWindow) throws -> NSView {
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let content = try #require(window.contentView)
        let candidates = views(content)
        return try #require(candidates.first {
            $0.identifier?.rawValue == CoreDocumentLocationReveal.identifier(id)
        })
    }
    private func cellFrame(_ id: UUID, target: DeepTarget, in window: NSWindow) throws -> CGRect {
        try NativeSyntaxUI.frame(CoreDocumentLocationReveal.cellIdentifier(id, block: target.block,
            row: target.row, column: target.column), in: window)
    }
    private func scrolls(of view: NSView) -> [NSScrollView] {
        var result: [NSScrollView] = [], current = view.superview
        while let node = current {
            if let scroll = node as? NSScrollView { result.append(scroll) }
            current = node.superview
        }
        return result
    }
}
