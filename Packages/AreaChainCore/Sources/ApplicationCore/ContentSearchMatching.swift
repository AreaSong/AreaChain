import CoreContracts
import Domain
import Foundation

/// 沿普通文字发现忽略大小写/重音，保留全半角差异；locale在查询准备时固定，不改写存储原文。
package enum ContentSearchMatching {
    package static func contains(_ text: String, query: ContentSearchQuery) -> Bool {
        guard !query.text.isEmpty else { return false }
        return text.range(of: query.text, options: [.caseInsensitive, .diacriticInsensitive],
                          locale: Locale(identifier: query.localeIdentifier)) != nil
    }

    package static func hit(object: ObjectRevisionRef, kind: ContentSearchObjectKind, title: String?, document: ContentDocument?,
                            query: ContentSearchQuery, cancellation: ContentSearchCancellation) throws -> ContentSearchHit? {
        try cancellation.check()
        if let document {
            let kindMatches = switch kind {
            case .task: document.owner.kind == .taskDescription
            case .record: document.owner.kind == .record
            case .bookmark: document.owner.kind == .bookmarkOffline
            case .collection, .resource, .tag: false
            }
            guard document.owner.object == object.object, kindMatches else { throw TaskPersistenceError.corruptRecord }
        }
        var locations: [ContentSearchLocation] = [], preview = ""
        if let title, contains(title, query: query) { locations.append(.title); preview = String(title.prefix(160)) }
        for block in document?.blocks ?? [] {
            try cancellation.check()
            switch block.content {
            case .paragraph(let text), .heading(_, let text), .quote(let text), .listItem(_, let text), .code(_, let text):
                if contains(text, query: query) {
                    locations.append(.body(.init(owner: object.object, position: .block(block.id))))
                    if preview.isEmpty { preview = String(text.prefix(160)) }
                }
            case .table(let table):
                for row in table.rows {
                    for cell in row.cells {
                        try cancellation.check()
                        if contains(cell.text, query: query) {
                            locations.append(.body(.init(owner: object.object,
                                position: .tableCell(block: block.id, row: row.id, column: cell.column))))
                            if preview.isEmpty { preview = String(cell.text.prefix(160)) }
                        }
                    }
                }
            case .reference: break
            }
        }
        try cancellation.check()
        guard !locations.isEmpty else { return nil }
        return .init(object: object, kind: kind, title: title, documentVersion: document?.version, locations: locations, preview: preview)
    }
}
