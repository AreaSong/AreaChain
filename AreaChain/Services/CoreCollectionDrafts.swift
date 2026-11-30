import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable final class CoreCollectionCreateDraft {
    let id = UUID()
    let object: ObjectRef
    var title: String
    var query: ContentSearchQuery?
    var isDirty: Bool { !title.isEmpty || query != nil }
    var submission: CoreCollectionDraftSubmission { .init(id: id, title: title, query: query) }
    init(library: LibraryID, title: String = "", query: ContentSearchQuery? = nil) {
        object = .init(library: library, object: .fresh()); self.title = title; self.query = query
    }
}
@MainActor @Observable final class CoreCollectionEditDraft {
    let id = UUID()
    var baseline: CollectionSnapshot
    var title: String
    var query: ContentSearchQuery?
    init(_ value: CollectionSnapshot) { baseline = value; title = value.title; query = value.query }
    var isDirty: Bool { !title.utf8.elementsEqual(baseline.title.utf8) || query != baseline.query }
    var submission: CoreCollectionDraftSubmission { .init(id: id, title: title, query: query) }
}
struct CoreCollectionDraftSubmission: Sendable {
    let id: UUID
    let title: String
    let query: ContentSearchQuery?
}
enum CoreCollectionFailure: Error { case busy, invalidInput, unresolved, dirtyDraft, deleted, smartMembers }

extension CoreCollectionsSession {
    func idle() throws { guard work == nil else { throw CoreCollectionFailure.busy } }

    func match(_ value: CollectionSnapshot, lookup: CollectionTargetLookup) throws {
        switch lookup {
        case .reference(let object): guard value.reference.object == object else { throw CoreCollectionFailure.invalidInput }
        case .name(let name): guard value.title.utf8.elementsEqual(name.utf8) else { throw CoreCollectionFailure.invalidInput }
        }
    }

    func inspectRecycled(_ lookup: CollectionTargetLookup, expected: ObjectRevision?, beforePresent: () throws -> Void) throws {
        try idle()
        let current = try port.readCollectionRestoreTarget(lookup)
        try match(current, lookup: lookup)
        guard expected.map({ $0 == current.reference.revision }) != false, current.isDeleted, current.protection == .ordinary else {
            throw CoreCollectionFailure.invalidInput
        }
        try beforePresent()
        clearSmartSearch()
        inspectedTombstone = current
        inspectionID = UUID()
    }

    func restored(_ old: CollectionSnapshot, revision: ObjectRevision, time: Instant) throws -> CollectionSnapshot {
        try .init(reference: .init(object: old.reference.object, revision: revision), title: old.title,
            createdAt: old.createdAt, modifiedAt: time, protection: old.protection, contents: old.contents)
    }

    @discardableResult func create(_ title: String, query: ContentSearchQuery? = nil, fromCreator: Bool = false,
                                   command: CoreCommandSubmission? = nil) throws -> ObjectRef {
        try idle()
        let object = fromCreator ? creator.object : ObjectRef(library: library, object: .fresh())
        guard pending[object] == nil else { throw CoreCollectionFailure.unresolved }
        let time = try Instant(clock()), rule = fromCreator ? creator.query : query
        let value = try CollectionSnapshot(reference: .init(object: object, revision: .fresh()), title: title,
            createdAt: time, modifiedAt: time, contents: rule.map(CollectionContents.smart) ?? .manual([]))
        submit(.create(value), expected: value, changed: true, creator: fromCreator ? creator.submission : nil, editor: nil, command: command)
        return object
    }

    func save(_ draft: CoreCollectionEditDraft, command: CoreCommandSubmission? = nil) throws {
        try idle()
        guard pending[draft.baseline.reference.object] == nil else { throw CoreCollectionFailure.unresolved }
        let contents = draft.query.map(CollectionContents.smart) ?? .manual(draft.baseline.members)
        let value = try replacement(draft.baseline, title: draft.title, contents: contents)
        submit(.replace(value, expectedRevision: draft.baseline.reference.revision), expected: value,
            changed: value != draft.baseline, creator: nil, editor: draft.submission, command: command)
    }

    func mutate(_ lookup: CollectionTargetLookup, title: String? = nil, query: ContentSearchQuery? = nil,
                members: ((CollectionSnapshot) throws -> [CollectionMember])? = nil, command: CoreCommandSubmission? = nil) throws {
        try idle(); let port = port
        start {
            let old = try await Self.io { try port.readCollectionTarget(lookup) }
            try await self.qualify(old, deleted: false); try self.match(old, lookup: lookup); try self.clean(old.reference.object)
            let contents: CollectionContents
            if let members {
                guard old.kind == .manual else { throw CoreCollectionFailure.smartMembers }
                contents = try .manual(members(old))
            } else if let query {
                guard let baseline = old.query else { throw CoreCollectionFailure.invalidInput }
                contents = .smart(.init(library: query.library, text: query.text, localeIdentifier: baseline.localeIdentifier,
                    types: query.types, directTags: query.directTags))
            } else { contents = old.contents }
            let value = try self.replacement(old, title: title ?? old.title, contents: contents)
            if let command, !self.buffer.matches(command) { throw CoreCollectionFailure.invalidInput }
            let intent = self.freeze(.replace(value, expectedRevision: old.reference.revision), expected: value,
                changed: value != old, creator: nil, editor: self.drafts[old.reference.object]?.submission, command: command)
            _ = try await self.commit(intent)
        }
    }

    private func replacement(_ old: CollectionSnapshot, title: String, contents: CollectionContents) throws -> CollectionSnapshot {
        if title.utf8.elementsEqual(old.title.utf8), contents == old.contents { return old }
        return try .init(reference: .init(object: old.reference.object, revision: .fresh()), title: title,
            createdAt: old.createdAt, modifiedAt: Instant(clock()), protection: old.protection, contents: contents)
    }

}
