import ApplicationCore
import CoreContracts
import Domain
import GRDB
@testable import LocalData
import XCTest

extension TaskGroupPersistenceTests {
    func testDeepAndWideCompleteClosureUsesIssuedPrimitiveValues() throws {
        let fixture = try TaskStoreExamples(), seedStore = try fixture.open()
        let tree = try (0...1701).map { try TaskAggregateExamples.snapshot($0) }
        try seedStore.queue.write { db in
            for item in tree {
                try seedStore.insertPrimitiveTask(item.definition, occurrence: item.occurrence, in: db)
                try seedStore.insertPrimitiveDocument(item.document, in: db)
            }
            try seedGroupEdges(tree, in: db)
        }
        try seedStore.close()
        let store = try fixture.open()
        defer { try? store.close() }
        let root = tree[0], sentinel = tree[1701]
        let firstPage = try store.readTaskRelations(root.definition.reference.object, limit: 200)
        XCTAssertNotNil(firstPage.next)
        let cancelled = ContentSearchCancellation()
        cancelled.cancel()
        XCTAssertThrowsError(try store.readTaskGroup(root.occurrence.reference, cancellation: cancelled))
        let issued = try group(root, store, time: 1000)
        XCTAssertEqual(issued.snapshot.nodes.count, 1701)
        guard case .committed(let receipt) = try store.commitTaskGroup(issued, requiring: nil) else {
            return XCTFail("多页与深链应完整提交")
        }
        XCTAssertEqual(receipt.output.changed.count, 1701)
        XCTAssertEqual(try store.readOccurrence(tree[1500].occurrence.reference)?.state, .completed)
        XCTAssertEqual(try store.readOccurrence(sentinel.occurrence.reference), sentinel.occurrence)
    }

    private func seedGroupEdges(_ tree: [TaskAggregateSnapshot], in db: Database) throws {
        let scope = DomainExamples.scope, library = scope.library.rawValue.uuidString
        var graph = try TaskParentStore.state(db, scope: scope).current
        for index in 1..<1701 {
            let child = tree[index].definition.reference.object
            let parent = tree[index <= 1500 ? index - 1 : 0].definition.reference.object
            let next = ObjectRevision.fresh()
            let request = TaskParentRequest(reference: reference(), child: child, parent: parent,
                context: .init(expectedRevision: graph, newRevision: next))
            try db.execute(sql: "INSERT INTO task_parent_links(library,child,parent) VALUES (?,?,?)",
                arguments: [library, child.object.rawValue.uuidString, parent.object.rawValue.uuidString])
            let record = try TaskParentRequestRecord(request: request,
                baseline: .init(child: child, parent: nil, revision: graph),
                output: .init(child: child, parent: parent, revision: next), commit: .init(rawValue: UUID()))
            try record.insert(in: db)
            graph = next
        }
        try db.execute(sql: "UPDATE task_parent_state SET revision=? WHERE library=?", arguments: [graph.rawValue.uuidString, library])
    }
}
