import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable
final class CoreTagsSession {
    private(set) var port: any TagPersistencePort
    let library: LibraryID
    let buffer: CoreCommandBuffer
    private(set) var activeCatalog: [LibraryTag] = []
    private(set) var nextActiveTag: TagCursor?
    private var recycledCatalog: [LibraryTag] = []
    private var nextRecycledTag: TagCursor?
    var catalog: [LibraryTag] { showsRecycled ? recycledCatalog : activeCatalog }
    var nextTag: TagCursor? { showsRecycled ? nextRecycledTag : nextActiveTag }
    private(set) var showsRecycled = false
    private(set) var current: LibraryTag? { didSet { detailGeneration = UUID() } }
    private(set) var detailGeneration = UUID()
    private(set) var selectionIntent = UUID()
    private(set) var selection: TagMemberPage?
    private(set) var shownMembers: [TagMember] = []
    private(set) var attached: [TagMemberKind: AttachedTags] = [:]
    private(set) var memberResult: TagMemberRef?
    var searchReturn: UUID?
    private(set) var displayGeneration = UUID()
    var memberReturn: CoreTagMemberReturn?
    var memberNavigation = UUID()
    private(set) var pending: Pending?
    private(set) var portGeneration = UUID()
    private(set) var updates = UUID()
    @ObservationIgnored var onConfirmedContentChange: (() -> Void)?
    var createName = ""
    var renameNames: [ObjectRef: String] = [:]
    var memberNames: [TagMemberRef: String] = [:]

    struct Pending {
        let request: LocalTagRequest
        let output: TagStoredValue
        let changed: Bool
        let command: CoreCommandSubmission?
    }

    struct AttachedTags {
        let member: TagMemberRef
        let tags: [LibraryTag]
        let edges: [TagMembership]
        let next: TagCursor?
    }

    var canClose: Bool {
        pending == nil && createName.isEmpty && renameNames.isEmpty && memberNames.values.allSatisfy(\.isEmpty)
    }

    init(port: any TagPersistencePort, library: LibraryID, buffer: CoreCommandBuffer) {
        self.port = port; self.library = library; self.buffer = buffer
    }

    func replacePort(_ port: any TagPersistencePort) {
        guard pending == nil else { return }
        self.port = port; portGeneration = UUID(); updates = UUID()
        displayGeneration = UUID(); memberReturn = nil; memberNavigation = UUID(); selectionIntent = UUID()
        activeCatalog = []; nextActiveTag = nil; recycledCatalog = []; nextRecycledTag = nil
        current = nil; selection = nil; shownMembers = []; attached = [:]; memberResult = nil; searchReturn = nil
    }

    func list(more: Bool = false, recycled: Bool? = nil) throws {
        let wanted = recycled ?? showsRecycled
        guard !more || (wanted == showsRecycled && nextTag != nil) else { throw LibraryTagError.invalidPage }
        if wanted {
            let page = try port.listTags(recycled: true, limit: 50, after: more ? nextRecycledTag : nil)
            recycledCatalog = (more ? recycledCatalog : []) + page.items
            nextRecycledTag = page.next
        } else {
            try loadActiveCatalog(after: more ? nextActiveTag : nil)
        }
        showsRecycled = wanted
        memberResult = nil
        displayGeneration = UUID()
    }

    func loadActiveCatalog(after cursor: TagCursor? = nil) throws {
        guard cursor == nil || cursor == nextActiveTag else { throw LibraryTagError.invalidPage }
        let page = try port.listTags(recycled: false, limit: 50, after: cursor)
        activeCatalog = (cursor == nil ? [] : activeCatalog) + page.items
        nextActiveTag = page.next
    }

    func listMember(_ member: TagMemberRef, more: Bool = false, observed: TagCursor? = nil, reveal: Bool = false) throws {
        let old = attached[member.kind].flatMap { $0.member == member ? $0 : nil }
        guard !more || (old?.next != nil && (observed == nil || old?.next == observed)) else { throw LibraryTagError.invalidPage }
        let page = try port.tags(on: member, limit: 30, after: more ? old?.next : nil)
        attached[member.kind] = .init(member: member, tags: (more ? old?.tags ?? [] : []) + page.items,
            edges: (more ? old?.edges ?? [] : []) + page.memberships, next: page.next)
        if reveal { memberResult = member; displayGeneration = UUID() }
    }

    func find(_ tag: ObjectRef, more: Bool = false, expected: ObjectRevisionRef? = nil, restoreDepth: Int = 0,
              refreshing: Bool = false, beforePresent: (() throws -> Void)? = nil) throws {
        guard !more || (selection?.tag.reference.object == tag && selection?.next != nil) else { throw LibraryTagError.invalidPage }
        guard let value = try port.readTag(.reference(tag)),
              expected.map({ $0 == value.reference }) ?? true else { throw LibraryTagError.unavailable }
        if value.isRecycled {
            guard !more else { throw LibraryTagError.invalidPage }
            try beforePresent?()
            if !refreshing || current?.isRecycled != true { selectionIntent = UUID() }
            current = value; selection = nil; shownMembers = []; memberResult = nil; displayGeneration = UUID()
            return
        }
        var page = try port.tagMembers(tag, limit: 50, after: more ? selection?.next : nil)
        guard expected.map({ $0 == page.tag.reference }) ?? true else { throw LibraryTagError.staleRevision }
        var values = (more ? shownMembers : []) + page.items
        while values.count < restoreDepth, let next = page.next {
            let current = try port.tagMembers(tag, limit: 50, after: next)
            guard current.tag.reference == page.tag.reference, current.next != next else { throw LibraryTagError.staleRevision }
            values += current.items
            page = current
        }
        try beforePresent?()
        if !more && (!refreshing || current?.isRecycled != false) { selectionIntent = UUID() }
        shownMembers = values
        selection = page; current = page.tag; memberResult = nil; displayGeneration = UUID()
    }

    func create(_ name: String, command: CoreCommandSubmission?) throws -> CoreCommandResult {
        let tag = try LibraryTag(reference: .init(object: .init(library: library, object: .fresh()), revision: .fresh()), name: name)
        return try submit(.create(tag), baseline: nil, command: command)
    }

    func rename(_ tag: LibraryTag, name: String, command: CoreCommandSubmission?) throws -> CoreCommandResult {
        try submit(.rename(.init(expected: tag.reference, newRevision: .fresh(), name: name)),
            baseline: .init(tag: tag), command: command)
    }

    func setRecycled(_ tag: LibraryTag, recycled: Bool, command: CoreCommandSubmission?) throws -> CoreCommandResult {
        try submit(.lifecycle(.init(expected: tag.reference, newRevision: .fresh(), isRecycled: recycled, effectiveAt: Instant(.now))),
            baseline: .init(tag: tag), command: command)
    }

    func assign(_ tag: LibraryTag, member: TagMemberRef, prior: TagMembership?, linked: Bool,
                command: CoreCommandSubmission?) throws -> CoreCommandResult {
        let edge = TagMembership(tag: tag.reference.object, member: member, id: prior?.id ?? .fresh(), revision: .fresh(), isLinked: linked)
        return try submit(.membership(.init(tag: tag.reference, expectedRevision: prior?.revision, proposed: edge)),
            baseline: .init(tag: tag, membership: prior), command: command)
    }

    private func submit(_ mutation: TagMutation, baseline: TagStoredValue?, command: CoreCommandSubmission?) throws -> CoreCommandResult {
        guard pending == nil else { return .init(success: false, messageKey: "core.tags.uncertain") }
        let request = LocalTagRequest(reference: .init(library: library, invocation: .fresh(), request: .fresh()), mutation: mutation)
        let expected = try TagPreparation.apply(mutation, to: baseline)
        pending = .init(request: request, output: expected, changed: expected != baseline, command: command)
        return persist(request)
    }

    func recover(_ ref: CommitRequestRef?, retry: Bool) throws -> CoreCommandResult {
        guard let reference = ref ?? pending?.request.reference,
              pending.map({ $0.request.reference == reference }) ?? true else { throw LibraryTagError.unavailable }
        if let outcome = try port.resolveTag(reference) { return accept(outcome, reference: reference) }
        guard retry, let pending else { return .init(success: false, messageKey: "core.tags.notRecorded") }
        return persist(pending.request)
    }

    private func persist(_ request: LocalTagRequest) -> CoreCommandResult {
        do { return accept(try port.commitTag(request), reference: request.reference) }
        catch { return .init(success: false, messageKey: "core.tags.uncertain") }
    }

    private func accept(_ outcome: CommitOutcome<TagStoredValue>, reference: CommitRequestRef) -> CoreCommandResult {
        switch outcome {
        case .committed(let value), .alreadyCommitted(let value):
            return confirm(request: value.request, expected: reference, value: value.output, changed: true)
        case .noChange(let value):
            return confirm(request: value.request, expected: reference, value: value.output, changed: false)
        case .indeterminate: return .init(success: false, messageKey: "core.tags.uncertain")
        case .rejected(let reason):
            let restoreCollision: Bool
            if case .lifecycle(let edit)? = pending?.request.mutation {
                restoreCollision = !edit.isRecycled && reason == .invalidInput
            } else { restoreCollision = false }
            pending = nil
            return .init(success: false, messageKey: restoreCollision ? "core.tags.restoreConflict" : "core.tags.conflict")
        }
    }

    private func confirm(request: CommitRequestRef, expected: CommitRequestRef, value: TagStoredValue, changed: Bool) -> CoreCommandResult {
        guard request == expected, value.tag.reference.object.library == library,
              pending.map({ $0.output == value && $0.changed == changed }) ?? true else {
            return .init(success: false, messageKey: "core.tags.uncertain")
        }
        if let pending {
            if let command = pending.command { buffer.acknowledge(command) }
            else { acknowledgeDraft(pending.request.mutation, value: value) }
        }
        pending = nil; updates = UUID()
        if changed { onConfirmedContentChange?() }
        do {
            let member = memberResult
            try list()
            if let selected = current?.reference.object { try find(selected, refreshing: true) }
            if let member { try listMember(member, reveal: true) }
        } catch { return .init(success: true, messageKey: "core.tasks.savedRefreshFailed") }
        return .init(success: true, messageKey: changed ? "core.tags.saved" : "core.tags.noChange")
    }

    private func acknowledgeDraft(_ mutation: TagMutation, value: TagStoredValue) {
        switch mutation {
        case .create:
            if createName.trimmingCharacters(in: .whitespacesAndNewlines).utf8.elementsEqual(value.tag.name.utf8) { createName = "" }
        case .rename(let edit):
            if renameNames[edit.expected.object]?.utf8.elementsEqual(edit.name.utf8) == true {
                renameNames.removeValue(forKey: edit.expected.object)
            }
        case .membership(let edit):
            let member = edit.proposed.member
            if edit.proposed.isLinked, memberNames[member].map(LibraryTag.key(for:)) == value.tag.key {
                memberNames.removeValue(forKey: member)
            }
        case .lifecycle: break
        }
    }
}
