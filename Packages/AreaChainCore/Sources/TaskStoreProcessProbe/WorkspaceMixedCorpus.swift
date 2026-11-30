#if os(macOS)
import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import Foundation
import LocalData
import TaskStoreCoding

enum WorkspaceMixedCorpus {
    static let needle = "unique workspace record needle"
    static let editText = "workspace edit verified on reopen"

    static func object(_ index: Int, library: LibraryID) -> ObjectRef {
        .init(library: library, object: .init(rawValue: StorageExperimentCorpus.id(100_000 + index)))
    }

    static func request(_ index: Int, step: Int, library: LibraryID) -> CommitRequestRef {
        .init(library: library, invocation: .init(rawValue: StorageExperimentCorpus.id(92)),
            request: .init(rawValue: StorageExperimentCorpus.id(2_000_000 + index * 4 + step)))
    }

    static func time(_ index: Int) throws -> Instant { try .init(Date(timeIntervalSinceReferenceDate: Double(10_000 + index))) }

    static func item(_ index: Int, library: LibraryID) throws -> WorkspaceMixedItem {
        let reference = ObjectRevisionRef(object: object(index, library: library), revision: revision(2))
        let now = try time(index), start = index - index % 100
        let offset = index % 100
        let create = request(index, step: 0, library: library)
        let next = request(index, step: 1, library: library)
        let following = ObjectRevisionRef(object: reference.object, revision: revision(3))
        switch offset {
        case 0..<8:
            let asset = Data("Managed own bytes \(index)".utf8)
            let content = try ResourceContentVersion(reference: version(reference.object), filename: "asset-\(index).txt",
                mediaType: "text/plain", byteCount: asset.count, digest: SHA256.hash(data: asset).map { String(format: "%02x", $0) }.joined())
            let metadata = try ResourceMetadata(reference: reference, name: "Resource \(index)", createdAt: now, modifiedAt: now)
            let snapshot = try ResourceSnapshot(metadata: metadata, content: content)
            let archive = LocalResourceRequest(reference: next, mutation: .setRecycled(.init(expected: reference,
                newRevision: following.revision, modifiedAt: now, recycled: true, effectiveAt: now)))
            return .init(kind: .resource, create: .resource(.init(reference: create, mutation: .create(snapshot))),
                followup: offset == 7 ? .resource(archive) : nil, asset: asset)
        case 8..<48:
            let metadata = try recordMetadata(reference, index: index, now: now)
            let document = try body(index, owner: .init(object: reference.object, kind: .record))
            let snapshot = try RecordAggregateSnapshot(metadata: metadata, document: document)
            let archive = LocalRecordRequest(reference: next, mutation: .setRecycled(.init(expected: reference,
                newRevision: following.revision, modifiedAt: now, recycled: true, effectiveAt: now)))
            return .init(kind: .record, create: .record(.init(reference: create, mutation: .create(snapshot))),
                followup: offset == 47 ? .record(archive) : nil)
        case 48..<88:
            let definition = try TaskDefinition(reference: reference, title: "Mixed task \(index)", kind: .oneTime)
            let occurrence = try TaskOccurrence(definition: definition, id: .init(rawValue: StorageExperimentCorpus.id(50)), revision: revision(2))
            let document = try body(index, owner: .init(object: reference.object, kind: .taskDescription))
            let snapshot = try TaskAggregateSnapshot(definition: definition, occurrence: occurrence, document: document)
            let archive = TaskLifecycleRequest(reference: next, expected: reference, revision: following.revision, recycled: true, effectiveAt: now)
            return .init(kind: .task, create: .task(.init(reference: create, mutation: .create(snapshot))),
                followup: offset == 87 ? .taskLifecycle(archive) : nil)
        case 88..<92:
            let bookmark = try BookmarkSnapshot(reference: reference, url: "https://example.test/mixed/\(index)",
                title: "Bookmark \(index)", notes: "Synthetic own bookmark note", createdAt: now, modifiedAt: now)
            let archive = LocalBookmarkRequest(reference: next, mutation: .setRecycled(.init(object: reference.object,
                expected: reference.revision, revision: following.revision, modifiedAt: now, recycled: true, effectiveAt: now)))
            return .init(kind: .bookmark, create: .bookmark(.init(reference: create, mutation: .create(bookmark))),
                followup: offset == 91 ? .bookmark(archive) : nil)
        case 92..<96:
            let member = CollectionMember(id: relation(index, offset: 8), target: .record(object(start + 8, library: library)))
            let collection = try ManualCollectionSnapshot(reference: reference, title: "Collection \(index)",
                createdAt: now, modifiedAt: now, members: [member])
            let archive = LocalCollectionRequest(reference: next, mutation: .delete(.init(object: reference.object,
                expectedRevision: reference.revision, newRevision: following.revision, modifiedAt: now, effectiveAt: now)))
            return .init(kind: .collection, create: .collection(.init(reference: create, mutation: .create(collection))),
                followup: offset == 95 ? .collection(archive) : nil)
        default:
            let tag = try LibraryTag(reference: reference, name: "Tag \(index)")
            let followup = tagFollowup(offset, start: start, reference: reference, request: next, time: now)
            return .init(kind: .tag, create: .tag(.init(reference: create, mutation: .create(tag))), followup: followup)
        }
    }

    private static func tagFollowup(_ offset: Int, start: Int, reference: ObjectRevisionRef, request: CommitRequestRef, time: Instant)
        -> WorkspaceMixedWrite? {
        if offset == 99 {
            let edit = TagLifecycleEdit(expected: reference, newRevision: revision(3), isRecycled: true, effectiveAt: time)
            return .tag(.init(reference: request, mutation: .lifecycle(edit)))
        }
        guard offset == 96 else { return nil }
        let record = object(start + 8, library: reference.object.library)
        let edge = TagMembership(tag: reference.object, member: .init(object: record, kind: .record),
            id: relation(start + offset, offset: 9), revision: revision(4), isLinked: true)
        return .tag(.init(reference: request, mutation: .membership(.init(tag: reference, expectedRevision: nil, proposed: edge))))
    }

    private static func recordMetadata(_ reference: ObjectRevisionRef, index: Int, now: Instant) throws -> RecordMetadata {
        try .init(reference: reference, title: index == 8 ? nil : "Mixed record \(index)",
            day: CivilDate(year: 2026, month: 11, day: 30), createdAt: now, modifiedAt: now)
    }

    private static func body(_ index: Int, owner: DocumentOwner) throws -> ContentDocument {
        let baseline = try StorageExperimentCorpus.item(index, library: owner.object.library)
        var blocks = Array(baseline.document.blocks.prefix(4))
        if index == 8 { blocks[0] = try .init(id: blocks[0].id, content: .paragraph(needle)) }
        let start = index - index % 100
        let asset = object(start, library: owner.object.library)
        let target = index % 100 == 48 ? object(start + 8, library: owner.object.library) : asset
        let links: [(DocumentReferenceKind, ContentReference)] = [
            (.resource, .fixed(version(asset))),
            (target == asset ? .resource : .object, .current(target)),
        ]
        for (offset, link) in links.enumerated() {
            let id = BodyBlockID(rawValue: StorageExperimentCorpus.id(34 + offset))
            let source = BodyLocation(owner: owner.object, position: .block(id))
            let value = try RelationRef(id: relation(index, offset: offset), source: source, target: link.1)
            blocks.append(try .init(id: id, content: .reference(kind: link.0, relation: value)))
        }
        return try .init(owner: owner, revision: StorageExperimentCorpus.revision, blocks: blocks)
    }

    private static func version(_ object: ObjectRef) -> ContentVersionRef {
        .init(object: object, contentRevision: StorageExperimentCorpus.revision)
    }
    private static func revision(_ n: Int) -> ObjectRevision { .init(rawValue: StorageExperimentCorpus.id(n)) }
    private static func relation(_ index: Int, offset: Int) -> RelationID {
        .init(rawValue: StorageExperimentCorpus.id(1_000_000 + index * 10 + offset))
    }
}

struct WorkspaceMixedItem {
    let kind: ContentSearchObjectKind
    let create: WorkspaceMixedWrite
    let followup: WorkspaceMixedWrite?
    var asset: Data? = nil

    func fingerprint() throws -> StorageCorpusFingerprint {
        let values = try [create.encoded()] + (followup.map { try [$0.encoded()] } ?? [])
        return try .init(canonicalJSON: values, asset: asset)
    }
}

enum WorkspaceMixedWrite {
    case task(LocalTaskRequest), taskLifecycle(TaskLifecycleRequest), record(LocalRecordRequest)
    case resource(LocalResourceRequest), bookmark(LocalBookmarkRequest), collection(LocalCollectionRequest), tag(LocalTagRequest)

    func encoded() throws -> Data {
        switch self {
        case .task(let request): try TaskAggregateCoding.encode(request)
        case .record(let request): try RecordSnapshotCoding.encode(request)
        case .resource(let request): try ResourceSnapshotCoding.encode(request)
        case .bookmark(let request): try BookmarkSnapshotCoding.encode(request)
        case .collection(let request): try CollectionSnapshotCoding.encode(request)
        case .tag(let request): try TagCoding.encode(request)
        case .taskLifecycle(let request):
            // 此处编码生成器身份；实际生命周期仍由原账本按自己的格式发布。
            try JSONSerialization.data(withJSONObject: [
                "request": request.reference.request.rawValue.uuidString, "lifecycle": request.recycled,
                "object": request.expected.object.object.rawValue.uuidString, "before": request.expected.revision.rawValue.uuidString,
                "after": request.revision.rawValue.uuidString, "effective": request.effectiveAt.value.timeIntervalSinceReferenceDate,
            ], options: [.sortedKeys])
        }
    }

    func stageAsset(_ asset: Data, in store: TemporaryTaskStore) throws -> ResourceContentVersion {
        guard case .resource(let request) = self, case .create(let expected) = request.mutation else {
            throw TaskPersistenceError.corruptRecord
        }
        let content = expected.content
        let published = try store.stageResource(.init(request: request.reference, version: content.reference,
            filename: content.filename, mediaType: content.mediaType, data: asset))
        guard published == content else { throw TaskPersistenceError.corruptRecord }
        return published
    }

    func apply(to store: TemporaryTaskStore) throws {
        switch self {
        case .task(let request):
            let output = try committed(store.commit(request), request.reference)
            if case .create(let expected) = request.mutation, output == expected { return }
        case .taskLifecycle(let request):
            let output = try committed(store.commitTaskLifecycle(request), request.reference)
            if output.definition.isRecycled && output.definition.reference.revision == request.revision { return }
        case .record(let request):
            let output = try committed(store.commitRecord(request), request.reference)
            switch request.mutation {
            case .create(let expected) where output == expected: return
            case .setRecycled(let edit) where output.metadata.isRecycled && output.metadata.reference.revision == edit.newRevision: return
            default: break
            }
        case .resource(let request):
            let output = try committed(store.commitResource(request), request.reference)
            switch request.mutation {
            case .create(let expected) where output == expected: return
            case .setRecycled(let edit) where output.metadata.isRecycled && output.metadata.reference.revision == edit.newRevision: return
            default: break
            }
        case .bookmark(let request):
            let output = try committed(store.commitBookmark(request), request.reference)
            switch request.mutation {
            case .create(let expected) where output == expected: return
            case .setRecycled(let edit) where output.isRecycled && output.reference.revision == edit.revision: return
            default: break
            }
        case .collection(let request):
            let output = try committed(store.commitCollection(request), request.reference)
            switch request.mutation {
            case .create(let expected) where output == expected: return
            case .delete(let edit) where output.isDeleted && output.reference.revision == edit.newRevision: return
            default: break
            }
        case .tag(let request):
            let output = try committed(store.commitTag(request), request.reference)
            switch request.mutation {
            case .create(let expected) where output.tag == expected: return
            case .membership(let edit) where output.membership == edit.proposed: return
            case .lifecycle(let edit) where output.tag.isRecycled && output.tag.reference.revision == edit.newRevision: return
            default: break
            }
        }
        throw TaskPersistenceError.corruptRecord
    }
}

func committed<T>(_ outcome: CommitOutcome<T>, _ expected: CommitRequestRef) throws -> T {
    guard case .committed(let receipt) = outcome, receipt.request == expected else { throw TaskPersistenceError.unavailable }
    return receipt.output
}
#endif
