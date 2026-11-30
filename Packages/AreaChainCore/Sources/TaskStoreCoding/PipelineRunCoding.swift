import ApplicationCore
import CoreContracts
import Domain
import Foundation

/// 只为普通合成库保存已绑定的数据与完整快照。旧命令和任务编码保持原格式。
package enum PipelineRunCoding {
    package static func encode(_ intent: PipelineRunIntent) throws -> Data {
        guard !intent.query.query.hasFilters else { throw PipelineRunError.unsupportedPlan }
        return try canonical(StoredPipelineIntent(intent))
    }
    package static func intent(from data: Data, steps: [BoundCommandStep]) throws -> PipelineRunIntent {
        let value = try StoreCoding.decode(StoredPipelineIntent.self, from: data).value(steps: steps)
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func encode(_ step: BoundCommandStep) throws -> Data { try canonical(step) }
    package static func step(from data: Data) throws -> BoundCommandStep {
        let value = try StoreCoding.decode(BoundCommandStep.self, from: data)
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func encode(_ snapshot: ContentSearchSnapshot) throws -> Data {
        guard snapshot.collectionOrigin == nil, !snapshot.query.hasFilters else { throw PipelineRunError.invalidOutput }
        try validateLocations(snapshot.hits)
        return try canonical(StoredPipelineSearch(snapshot))
    }
    package static func search(from data: Data, query: ContentSearchQuery) throws -> ContentSearchSnapshot {
        let value = try StoreCoding.decode(StoredPipelineSearch.self, from: data).value(query: query)
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func encode(_ hits: [ContentSearchHit]) throws -> Data {
        try validateLocations(hits)
        return try canonical(hits.map(StoredPipelineHit.init))
    }
    package static func hits(from data: Data, library: LibraryID) throws -> [ContentSearchHit] {
        let value = try StoreCoding.decode([StoredPipelineHit].self, from: data).map { try $0.value(library: library) }
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    private static func canonical<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    private static func validateLocations(_ hits: [ContentSearchHit]) throws {
        guard !hits.contains(where: { $0.locations.contains(.object) }) else { throw PipelineRunError.invalidOutput }
    }
}

private struct StoredPipelineIntent: Codable {
    let format: Int
    let id: String
    let library: String
    let source: String
    let text: String
    let locale: String
    let objects: Int
    let matches: Int
    let submittedAt: Double

    init(_ value: PipelineRunIntent) {
        format = 1; id = value.id.rawValue.uuidString; library = value.query.query.library.rawValue.uuidString
        source = value.source; text = value.query.query.text
        locale = value.query.query.localeIdentifier; objects = value.query.budget.maxObjects; matches = value.query.budget.maxMatches
        submittedAt = value.submittedAt.value.timeIntervalSinceReferenceDate
    }

    func value(steps: [BoundCommandStep]) throws -> PipelineRunIntent {
        guard format == 1 else { throw TaskPersistenceError.corruptRecord }
        return try .init(id: .init(rawValue: StoreCoding.uuid(id)), source: source, steps: steps,
            query: .init(query: .init(library: .init(rawValue: StoreCoding.uuid(library)), text: text, localeIdentifier: locale),
                budget: .init(maxObjects: objects, maxMatches: matches)), submittedAt: Instant(Date(timeIntervalSinceReferenceDate: submittedAt)))
    }
}

private struct StoredPipelineSearch: Codable {
    let id: String
    let library: String
    let text: String
    let locale: String
    let scannedObjects: Int
    let hits: [StoredPipelineHit]

    init(_ value: ContentSearchSnapshot) {
        id = value.id.uuidString; library = value.query.library.rawValue.uuidString; text = value.query.text
        locale = value.query.localeIdentifier; scannedObjects = value.scannedObjects; hits = value.hits.map(StoredPipelineHit.init)
    }

    func value(query: ContentSearchQuery) throws -> ContentSearchSnapshot {
        guard library == query.library.rawValue.uuidString, text.utf8.elementsEqual(query.text.utf8),
              locale.utf8.elementsEqual(query.localeIdentifier.utf8) else { throw TaskPersistenceError.corruptRecord }
        return try .init(id: StoreCoding.uuid(id), query: query, hits: hits.map { try $0.value(library: query.library) }, status: .complete,
            scannedObjects: scannedObjects)
    }
}

private struct StoredPipelineHit: Codable {
    let object: String
    let revision: String
    let kind: String
    let title: String?
    let document: String?
    let resource: String?
    let locations: [StoredPipelineLocation]
    let preview: String

    init(_ value: ContentSearchHit) {
        object = value.object.object.object.rawValue.uuidString; revision = value.object.revision.rawValue.uuidString
        kind = value.kind.rawValue; title = value.title; document = value.documentVersion?.contentRevision.rawValue.uuidString
        resource = value.resourceVersion?.contentRevision.rawValue.uuidString
        locations = value.locations.map(StoredPipelineLocation.init); preview = value.preview
    }

    func value(library: LibraryID) throws -> ContentSearchHit {
        guard let kind = ContentSearchObjectKind(rawValue: kind) else { throw TaskPersistenceError.corruptRecord }
        let reference = try ObjectRef(library: library, object: .init(rawValue: StoreCoding.uuid(object)))
        return try .init(object: .init(object: reference, revision: .init(rawValue: StoreCoding.uuid(revision))), kind: kind, title: title,
            documentVersion: document.map { try .init(object: reference, contentRevision: .init(rawValue: StoreCoding.uuid($0))) },
            locations: locations.map { try $0.value(owner: reference) }, preview: preview,
            resourceVersion: resource.map { try .init(object: reference, contentRevision: .init(rawValue: StoreCoding.uuid($0))) })
    }
}

private enum StoredPipelineLocation: Codable {
    case title, notes, url, object
    case block(String)
    case cell(block: String, row: String, column: String)

    init(_ value: ContentSearchLocation) {
        switch value {
        case .object: self = .object // 持久编码入口已拒绝整对象筛选投影。
        case .title: self = .title
        case .notes: self = .notes
        case .url: self = .url
        case .body(let location):
            switch location.position {
            case .object: self = .object
            case .block(let id): self = .block(id.rawValue.uuidString)
            case .tableCell(let block, let row, let column):
                self = .cell(block: block.rawValue.uuidString, row: row.rawValue.uuidString, column: column.rawValue.uuidString)
            }
        }
    }

    func value(owner: ObjectRef) throws -> ContentSearchLocation {
        switch self {
        case .title: .title
        case .notes: .notes
        case .url: .url
        case .object: .body(.init(owner: owner, position: .object))
        case .block(let id): try .body(.init(owner: owner, position: .block(.init(rawValue: StoreCoding.uuid(id)))))
        case .cell(let block, let row, let column):
            try .body(.init(owner: owner, position: .tableCell(block: .init(rawValue: StoreCoding.uuid(block)),
                row: .init(rawValue: StoreCoding.uuid(row)), column: .init(rawValue: StoreCoding.uuid(column)))))
        }
    }
}
