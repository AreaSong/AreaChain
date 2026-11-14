import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

enum ContentSearchExamples {
    static func query(_ text: String = "needle") -> ContentSearchQuery {
        .init(library: DomainExamples.scope.library, text: text, localeIdentifier: "en_US")
    }
    static func search(_ store: TemporaryTaskStore, _ text: String = "needle",
                       budget: ContentSearchBudget = .init()) throws -> ContentSearchSnapshot {
        try store.search(.init(query: query(text), budget: budget), cancellation: .init())
    }
    static func task(_ store: TemporaryTaskStore, index: Int = 0, title: String = "needle task",
                     blocks: [ContentBlock]? = nil) throws -> TaskAggregateSnapshot {
        let value = try TaskAggregateExamples.snapshot(index, title: title)
        let document = try ContentDocument(owner: value.document.owner, revision: value.document.revision,
                                           blocks: blocks ?? value.document.blocks)
        let snapshot = try TaskAggregateSnapshot(definition: value.definition, occurrence: value.occurrence, document: document)
        return try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(snapshot))))
    }
    static func record(_ store: TemporaryTaskStore, index: Int = 0, title: String? = "needle record",
                       blocks: [ContentBlock]? = nil) throws -> RecordAggregateSnapshot {
        let value = try RecordPersistenceExamples.snapshot(index, title: title)
        let document = try ContentDocument(owner: value.document.owner, revision: value.document.revision,
                                           blocks: blocks ?? value.document.blocks)
        return try RecordPersistenceExamples.output(store.commitRecord(RecordPersistenceExamples.operation(.create(
            .init(metadata: value.metadata, document: document)))))
    }
    static func items(_ snapshot: ContentSearchSnapshot) throws -> [ContentSearchHit] {
        var result: [ContentSearchHit] = [], cursor: ContentSearchCursor?
        repeat {
            let page = try snapshot.page(query: snapshot.query, after: cursor, limit: 100)
            result += page.items; cursor = page.next
        } while cursor != nil
        return result
    }
    static func table(_ text: String = "needle cell") throws -> ContentBlock {
        try .init(id: DocumentExamples.block(1), content: .table(.init(columns: [DocumentExamples.column(0)], rows: [
            .init(id: DocumentExamples.row(0), cells: [.init(column: DocumentExamples.column(0), text: text)])
        ])))
    }
}
