import ApplicationCore
import CoreContracts
import Domain
import Foundation

/// 只为普通合成库保存已绑定的数据与完整快照。旧命令和任务编码保持原格式。
package enum PipelineRunCoding {
    package static func encode(_ intent: PipelineRunIntent) throws -> Data {
        guard intent.usesCurrentQuery || (!intent.query.query.hasFilters && intent.tagBindings.isEmpty),
              Set(intent.tagBindings) == intent.query.query.directTags,
              intent.tagBindings.allSatisfy({ $0.library == intent.query.query.library }) else { throw PipelineRunError.unsupportedPlan }
        return try canonical(StoredPipelineIntent(intent, format: intent.usesCurrentQuery ? 2 : 1))
    }
    package static func intent(from data: Data, steps: [BoundCommandStep]) throws -> PipelineRunIntent {
        let stored = try StoreCoding.decode(StoredPipelineIntent.self, from: data), value = try stored.value(steps: steps)
        let canonical = try steps.isEmpty ? Self.canonical(StoredPipelineIntent(value, format: stored.format)) : encode(value)
        guard canonical == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func encode(_ step: BoundCommandStep) throws -> Data { try canonical(step) }
    package static func step(from data: Data) throws -> BoundCommandStep {
        let value = try StoreCoding.decode(BoundCommandStep.self, from: data)
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func encode(_ snapshot: ContentSearchSnapshot, current: Bool = false) throws -> Data {
        guard snapshot.collectionOrigin == nil, snapshot.readStamp == nil,
              current || (!snapshot.query.hasFilters && snapshot.pipelineWitness == nil) else { throw PipelineRunError.invalidOutput }
        try validateLocations(snapshot.hits, current: current)
        return try canonical(StoredPipelineSearch(snapshot, current: current))
    }
    package static func search(from data: Data, query: ContentSearchQuery, current: Bool = false) throws -> ContentSearchSnapshot {
        let value = try StoreCoding.decode(StoredPipelineSearch.self, from: data).value(query: query, current: current)
        guard try encode(value, current: current) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func encode(_ hits: [ContentSearchHit], current: Bool = false) throws -> Data {
        try validateLocations(hits, current: current)
        let values = hits.map(StoredPipelineHit.init)
        return try current ? canonical(StoredPipelineTasks(format: 2, hits: values)) : canonical(values)
    }
    package static func hits(from data: Data, library: LibraryID, current: Bool = false) throws -> [ContentSearchHit] {
        let saved = try current ? StoreCoding.decode(StoredPipelineTasks.self, from: data).hits : StoreCoding.decode([StoredPipelineHit].self, from: data)
        let value = try saved.map { try $0.value(library: library) }
        guard try encode(value, current: current) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    private static func canonical<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    private static func validateLocations(_ hits: [ContentSearchHit], current: Bool) throws {
        guard current || !hits.contains(where: { $0.locations.contains(.object) }) else { throw PipelineRunError.invalidOutput }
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
    let types: [String]?
    let tagBindings: [String]?

    init(_ value: PipelineRunIntent, format: Int) {
        self.format = format; id = value.id.rawValue.uuidString; library = value.query.query.library.rawValue.uuidString
        source = value.source; text = value.query.query.text
        locale = value.query.query.localeIdentifier; objects = value.query.budget.maxObjects; matches = value.query.budget.maxMatches
        submittedAt = value.submittedAt.value.timeIntervalSinceReferenceDate
        types = format == 2 ? value.query.query.types?.map(\.rawValue).sorted() : nil
        tagBindings = format == 2 ? value.tagBindings.map { $0.object.rawValue.uuidString } : nil
    }

    func value(steps: [BoundCommandStep]) throws -> PipelineRunIntent {
        guard format == 1 || format == 2,
              steps.isEmpty || format == (steps.first?.registration == PipelineCompletionContract.query ? 2 : 1) else {
            throw TaskPersistenceError.corruptRecord
        }
        let scope = try LibraryID(rawValue: StoreCoding.uuid(library))
        let tags = try (tagBindings ?? []).map { try ObjectRef(library: scope, object: .init(rawValue: StoreCoding.uuid($0))) }
        let types = try types.map { try Set($0.map(StoredPipelineSearch.kind)) }
        return try .init(id: .init(rawValue: StoreCoding.uuid(id)), source: source, steps: steps,
            query: .init(query: .init(library: scope, text: text, localeIdentifier: locale, types: types, directTags: Set(tags)),
                budget: .init(maxObjects: objects, maxMatches: matches)), submittedAt: Instant(Date(timeIntervalSinceReferenceDate: submittedAt)),
            tagBindings: tags)
    }
}

private struct StoredPipelineSearch: Codable {
    let format: Int?
    let id: String
    let library: String
    let text: String
    let locale: String
    let scannedObjects: Int
    let hits: [StoredPipelineHit]
    let types: [String]?
    let tags: [String]?
    let witness: StoredPipelineWitness?

    init(_ value: ContentSearchSnapshot, current: Bool) {
        format = current ? 2 : nil
        id = value.id.uuidString; library = value.query.library.rawValue.uuidString; text = value.query.text
        locale = value.query.localeIdentifier; scannedObjects = value.scannedObjects; hits = value.hits.map(StoredPipelineHit.init)
        types = current ? value.query.types?.map(\.rawValue).sorted() : nil
        tags = current ? value.query.directTags.map { $0.object.rawValue.uuidString }.sorted() : nil
        witness = current ? value.pipelineWitness.map(StoredPipelineWitness.init) : nil
    }

    func value(query: ContentSearchQuery, current: Bool) throws -> ContentSearchSnapshot {
        guard library == query.library.rawValue.uuidString, text.utf8.elementsEqual(query.text.utf8),
              locale.utf8.elementsEqual(query.localeIdentifier.utf8), format == (current ? 2 : nil) else { throw TaskPersistenceError.corruptRecord }
        return try .init(id: StoreCoding.uuid(id), query: query, hits: hits.map { try $0.value(library: query.library) }, status: .complete,
            scannedObjects: scannedObjects, pipelineWitness: witness.map { try $0.value(library: query.library) })
    }

    static func kind(_ raw: String) throws -> ContentSearchObjectKind {
        guard let kind = ContentSearchObjectKind(rawValue: raw) else { throw TaskPersistenceError.corruptRecord }
        return kind
    }
}

private struct StoredPipelineTasks: Codable {
    let format: Int
    let hits: [StoredPipelineHit]
}

private struct StoredPipelineWitness: Codable {
    let run: String
    let revision: Int64
    let tags: [StoredPipelineTagWitness]
    init(_ value: PipelineSearchWitness) {
        run = value.version.id.rawValue.uuidString; revision = value.version.revision
        tags = value.tags.map(StoredPipelineTagWitness.init)
    }
    func value(library: LibraryID) throws -> PipelineSearchWitness {
        try .init(version: .init(id: .init(rawValue: StoreCoding.uuid(run)), revision: revision),
            tags: tags.map { try $0.value(library: library) })
    }
}

private struct StoredPipelineTagWitness: Codable {
    let tag: String
    let relation: String
    let edge: String
    let lifecycle: String?
    init(_ value: PipelineTagWitness) {
        tag = value.tag.object.rawValue.uuidString; relation = value.relation.rawValue.uuidString
        edge = value.edgeRevision.rawValue.uuidString; lifecycle = value.lifecycleRevision?.rawValue.uuidString
    }
    func value(library: LibraryID) throws -> PipelineTagWitness {
        try .init(tag: .init(library: library, object: .init(rawValue: StoreCoding.uuid(tag))),
            relation: .init(rawValue: StoreCoding.uuid(relation)), edgeRevision: .init(rawValue: StoreCoding.uuid(edge)),
            lifecycleRevision: lifecycle.map { try .init(rawValue: StoreCoding.uuid($0)) })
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
    case title, notes, url, object, wholeObject
    case block(String)
    case cell(block: String, row: String, column: String)

    init(_ value: ContentSearchLocation) {
        switch value {
        case .object: self = .wholeObject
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
        case .wholeObject: .object
        case .block(let id): try .body(.init(owner: owner, position: .block(.init(rawValue: StoreCoding.uuid(id)))))
        case .cell(let block, let row, let column):
            try .body(.init(owner: owner, position: .tableCell(block: .init(rawValue: StoreCoding.uuid(block)),
                row: .init(rawValue: StoreCoding.uuid(row)), column: .init(rawValue: StoreCoding.uuid(column)))))
        }
    }
}
