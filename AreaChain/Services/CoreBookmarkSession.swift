import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

struct CoreBookmarkText: Equatable {
    var url = "", title = "", notes = ""
    init() {}
    init(_ value: BookmarkSnapshot) { url = value.url; title = value.title ?? ""; notes = value.notes }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.url.utf8.elementsEqual(rhs.url.utf8) && lhs.title.utf8.elementsEqual(rhs.title.utf8) && lhs.notes.utf8.elementsEqual(rhs.notes.utf8)
    }
}

@MainActor @Observable final class CoreBookmarkDraft {
    let id = UUID()
    var baseline: BookmarkSnapshot?
    var text: CoreBookmarkText { didSet { generation = UUID() } }
    private(set) var generation = UUID()
    var isDirty: Bool { text != (baseline.map(CoreBookmarkText.init) ?? .init()) }
    init(_ baseline: BookmarkSnapshot? = nil) { self.baseline = baseline; text = baseline.map(CoreBookmarkText.init) ?? .init() }
}

enum CoreBookmarkFailure: Error { case invalid, dirty, unresolved, rejected, stale }

@MainActor @Observable final class CoreBookmarkSession {
    let library: LibraryID
    private var port: any BookmarkPersistencePort
    var archive: CoreBookmarkArchiveSession? { didSet { archive?.onConfirmedContentChange = onConfirmedContentChange } }
    @ObservationIgnored var onConfirmedContentChange: (() -> Void)? { didSet { archive?.onConfirmedContentChange = onConfirmedContentChange } }
    private let buffer: CoreCommandBuffer
    private let clock: () -> Date
    private(set) var creator = CoreBookmarkDraft()
    private(set) var drafts: [ObjectRef: CoreBookmarkDraft] = [:]
    private(set) var editing: ObjectRef? {
        didSet { if editing != oldValue { editorGeneration = UUID() } }
    }
    private(set) var editorGeneration = UUID()
    var inspectedTombstone: BookmarkSnapshot?
    var inspectionTab: UUID?
    var inspectionID = UUID()
    var activeDraft: CoreBookmarkDraft? { editing.flatMap { drafts[$0] } }
    private(set) var items: [BookmarkSnapshot] = []
    private(set) var next: ObjectID?
    private(set) var recycled = false
    private(set) var hasLoaded = false
    var inactiveDirtyDrafts: [CoreBookmarkDraft] {
        drafts.filter { $0.key != editing && $0.value.isDirty }.values.sorted { $0.id.uuidString < $1.id.uuidString }
    }
    private(set) var referenceItems: [BookmarkSnapshot] = []
    private(set) var referenceNext: ObjectID?
    private(set) var messageKey = "bookmarks.ready"

    private struct Intent {
        let request: LocalBookmarkRequest
        let baseline: BookmarkSnapshot?
        let expected: BookmarkSnapshot
        let origin: UUID?
        let draftGeneration: UUID?
        let creatorGeneration: UUID?
        let command: CoreCommandSubmission?
    }
    private var pending: [CommitRequestRef: Intent] = [:]
    private var heads: [ObjectRef: BookmarkSnapshot] = [:]
    private var known: [ObjectRevisionRef: BookmarkSnapshot] = [:]
    private var retired: Set<ObjectRevisionRef> = []
    private var tombstones: [ObjectRef: [ObjectRevisionRef: BookmarkSnapshot]] = [:]
    var pendingRequests: [CommitRequestRef] { pending.keys.sorted { $0.request.rawValue.uuidString < $1.request.rawValue.uuidString } }
    var canClose: Bool {
        archive?.work == nil && archive?.hasUnconfirmed != true && pending.isEmpty && !creator.isDirty && !drafts.values.contains(where: \.isDirty)
    }
    var closeIssue: String? {
        if archive?.work != nil { return "bookmarks.offline.processing" }
        if archive?.hasUnconfirmed == true { return "bookmarks.offline.uncertain" }
        if !pending.isEmpty { return "bookmarks.uncertain" }
        return canClose ? nil : "bookmarks.unsaved"
    }

    init(port: any BookmarkPersistencePort, library: LibraryID, buffer: CoreCommandBuffer,
         clock: @escaping () -> Date = { .now }) {
        self.port = port; self.library = library; self.buffer = buffer; self.clock = clock
    }

    func replacePort(_ port: any BookmarkPersistencePort) {
        self.port = port
        if let archives = port as? any BookmarkOfflinePersistencePort, let resources = port as? any ResourcePersistencePort {
            archive?.replacePorts(archives, resources: resources)
        }
    }

    func requireSavedArchiveSource(_ object: ObjectRef) throws {
        try requireNoPending(object)
        guard drafts[object]?.isDirty != true else { throw CoreBookmarkFailure.dirty }
    }

    func refresh(recycled newMode: Bool? = nil, more: Bool = false) throws {
        let mode = newMode ?? recycled, after = more ? next : nil
        if more && (after == nil || mode != recycled) { return }
        let page = try readPage(recycled: mode, after: after)
        items = more ? items + page.items : page.items
        next = page.next; recycled = mode; hasLoaded = true
        messageKey = "bookmarks.ready"
    }

    func refreshReferences(more: Bool = false) throws {
        if more && referenceNext == nil { return }
        let page = try readPage(recycled: false, after: more ? referenceNext : nil)
        referenceItems = more ? referenceItems + page.items : page.items
        referenceNext = page.next
        messageKey = "bookmarks.ready"
    }

    private func readPage(recycled mode: Bool, after: ObjectID?) throws -> BookmarkPage {
        let page = try port.listBookmarks(recycled: mode, limit: 50, after: after)
        var previous = after?.rawValue.uuidString ?? ""
        guard page.items.count <= 50 else { throw CoreBookmarkFailure.stale }
        for value in page.items {
            let id = value.reference.object.object.rawValue.uuidString
            guard value.isRecycled == mode, id > previous else { throw CoreBookmarkFailure.stale }
            previous = id
        }
        if let next = page.next, page.items.count != 50 || next != page.items.last?.reference.object.object { throw CoreBookmarkFailure.stale }
        try qualify(page.items)
        for value in page.items { remember(value) }
        return page
    }

    func readTarget(_ word: CommandWord, recycled: Bool = false, allowOtherStateForID: Bool = false) throws -> BookmarkSnapshot {
        let lookup: BookmarkTargetLookup
        switch try CommandTargetResolver.classify(word, in: .init(library: library)) {
        case .current:
            guard let editing else { throw CoreBookmarkFailure.invalid }; lookup = .object(editing)
        case .lookup(.definition(let object)): lookup = .object(object)
        case .lookup(.name(let name)): lookup = .name(name)
        default: throw CoreBookmarkFailure.invalid
        }
        let value: BookmarkSnapshot
        if allowOtherStateForID, case .object(let object) = lookup { value = try current(object) }
        else { value = try port.readBookmarkTarget(lookup, recycled: recycled) }
        if case .object(let object) = lookup, value.reference.object != object { throw CoreBookmarkFailure.stale }
        if case .name(let name) = lookup, value.title?.utf8.elementsEqual(name.utf8) != true && !value.url.utf8.elementsEqual(name.utf8) {
            throw CoreBookmarkFailure.stale
        }
        if value.isRecycled != recycled {
            guard allowOtherStateForID, case .object = lookup else { throw CoreBookmarkFailure.stale }
        }
        try qualify([value]); return value
    }

    func current(_ object: ObjectRef) throws -> BookmarkSnapshot {
        guard let value = try bookmarkIfPresent(object) else { throw CoreBookmarkFailure.invalid }
        return value
    }

    func bookmarkIfPresent(_ object: ObjectRef) throws -> BookmarkSnapshot? {
        guard object.library == library else { throw CoreBookmarkFailure.invalid }
        guard let value = try port.readBookmark(object) else { return nil }
        guard value.reference.object == object else { throw CoreBookmarkFailure.stale }
        return value
    }

    func activeTarget(_ lookup: BookmarkTargetLookup) throws -> BookmarkSnapshot {
        let value = try port.readBookmarkTarget(lookup, recycled: false)
        guard !value.isRecycled else { throw CoreBookmarkFailure.stale }
        switch lookup {
        case .object(let object): guard value.reference.object == object else { throw CoreBookmarkFailure.stale }
        case .name(let name):
            guard value.title?.utf8.elementsEqual(name.utf8) == true || value.url.utf8.elementsEqual(name.utf8) else {
                throw CoreBookmarkFailure.stale
            }
        }
        try qualify([value]); return value
    }

    func inspectRecycled(_ expected: ObjectRevisionRef, beforePresent: () throws -> Void) throws {
        let current = try port.readBookmarkTarget(.object(expected.object), recycled: true)
        try qualify([current])
        guard current.reference == expected, current.isRecycled else { throw CoreBookmarkFailure.stale }
        try beforePresent()
        inspectedTombstone = current
        inspectionID = UUID()
        messageKey = "core.trash.inspected"
    }

    func open(_ value: BookmarkSnapshot, command: CoreCommandSubmission? = nil) throws {
        try qualify([value]); try requireCurrent(command); remember(value)
        inspectedTombstone = nil
        inspectionTab = nil
        if drafts[value.reference.object]?.isDirty != true, !pending.values.contains(where: { $0.request.mutation.target == value.reference.object }) {
            drafts[value.reference.object] = .init(value)
        }
        archive?.closeReader()
        editorGeneration = UUID()
        editing = value.reference.object; messageKey = "bookmarks.ready"
    }

    func discard(_ object: ObjectRef?) throws {
        guard let object else { try requireNoPendingCreator(); creator = .init(); return }
        try requireNoPending(object)
        if editing == object { editing = nil }
        drafts.removeValue(forKey: object)
    }

    func create(_ text: CoreBookmarkText, origin: UUID? = nil, command: CoreCommandSubmission? = nil) throws {
        if origin != nil { try requireNoPendingCreator() }
        let time = try Instant(clock()), ref = ObjectRevisionRef(object: .init(library: library, object: .fresh()), revision: .fresh())
        let value = try snapshot(ref, text, createdAt: time, modifiedAt: time)
        try submit(.create(value), baseline: nil, origin: origin, command: command)
    }

    func edit(_ old: BookmarkSnapshot, text: CoreBookmarkText, origin: UUID? = nil, command: CoreCommandSubmission? = nil) throws {
        try requireNoPending(old.reference.object)
        if origin == nil, drafts[old.reference.object]?.isDirty == true { throw CoreBookmarkFailure.dirty }
        let next = try snapshot(.init(object: old.reference.object, revision: .fresh()), text, createdAt: old.createdAt,
            modifiedAt: max(old.modifiedAt, Instant(clock())))
        try submit(.replace(next, expected: old.reference.revision), baseline: old, origin: origin, command: command)
    }

    func setRecycled(_ old: BookmarkSnapshot, to value: Bool, command: CoreCommandSubmission? = nil) throws {
        try requireNoPending(old.reference.object)
        guard drafts[old.reference.object]?.isDirty != true else { throw CoreBookmarkFailure.dirty }
        let time = try Instant(clock())
        try submit(.setRecycled(.init(object: old.reference.object, expected: old.reference.revision, revision: .fresh(),
            modifiedAt: max(old.modifiedAt, time), recycled: value, effectiveAt: time)), baseline: old, origin: nil, command: command)
    }

    func recover(_ reference: CommitRequestRef, retry: Bool, command: CoreCommandSubmission?) throws {
        guard reference.library == library else { throw CoreBookmarkFailure.invalid }
        let draftGenerations = drafts.mapValues(\.generation)
        let recorded = try port.readBookmarkResult(reference)
        if let recorded, recorded.request.reference != reference { throw CoreBookmarkFailure.stale }
        if let intent = pending[reference] {
            if let recorded {
                guard recorded.request == intent.request, recorded.baseline == intent.baseline else { throw CoreBookmarkFailure.stale }
                try accept(recorded.outcome, intent)
            } else if retry {
                try requireCurrent(command)
                try accept(port.commitBookmark(intent.request), intent)
            }
            else { throw CoreBookmarkFailure.unresolved }
        } else {
            guard let recorded else { throw CoreBookmarkFailure.unresolved }
            // 冷重开只确认持久事实，不能让旧回执覆盖已读的新头。
            rememberTombstone(recorded.baseline)
            rememberTombstone(recorded.output)
            let generation = draftGenerations[recorded.output.reference.object]
            try reconcile(recorded.output, baseline: recorded.baseline, origin: nil, generation: generation)
            messageKey = "bookmarks.verified"
        }
        if let command { buffer.acknowledge(command) }
    }

    private func snapshot(_ reference: ObjectRevisionRef, _ text: CoreBookmarkText, createdAt: Instant, modifiedAt: Instant) throws -> BookmarkSnapshot {
        try .init(reference: reference, url: text.url, title: text.title, notes: text.notes, createdAt: createdAt, modifiedAt: modifiedAt)
    }

    private func requireNoPending(_ object: ObjectRef) throws {
        guard !pending.values.contains(where: { $0.request.mutation.target == object }) else { throw CoreBookmarkFailure.unresolved }
    }

    private func requireNoPendingCreator() throws {
        guard !pending.values.contains(where: { $0.origin == creator.id }) else { throw CoreBookmarkFailure.unresolved }
    }

    func requireCurrent(_ command: CoreCommandSubmission?) throws {
        if let command, !buffer.matches(command) { throw CoreBookmarkFailure.stale }
    }

    private func submit(_ mutation: BookmarkMutation, baseline: BookmarkSnapshot?, origin: UUID?,
                        command: CoreCommandSubmission?) throws {
        let reference = CommitRequestRef(library: library, invocation: .fresh(), request: .fresh())
        let request = LocalBookmarkRequest(reference: reference, mutation: mutation)
        let expected = try BookmarkPreparation.apply(mutation, current: baseline)
        let draft = baseline == nil ? creator : drafts[mutation.target]
        let draftGeneration = drafts[mutation.target]?.generation
        guard origin == nil || draft?.id == origin else { throw CoreBookmarkFailure.stale }
        let intent = Intent(request: request, baseline: baseline, expected: expected, origin: origin,
            draftGeneration: draftGeneration, creatorGeneration: baseline == nil ? creator.generation : nil, command: command)
        try requireCurrent(command)
        pending[reference] = intent
        try accept(port.commitBookmark(request), intent)
    }

    private func accept(_ outcome: CommitOutcome<BookmarkSnapshot>, _ intent: Intent) throws {
        let reference = intent.request.reference, changed = intent.baseline != intent.expected
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard changed, receipt.request == reference, receipt.output == intent.expected else { throw CoreBookmarkFailure.unresolved }
        case .noChange(let receipt):
            guard !changed, receipt.request == reference, receipt.output == intent.expected else { throw CoreBookmarkFailure.unresolved }
        case .indeterminate: throw CoreBookmarkFailure.unresolved
        case .rejected: pending[reference] = nil; throw CoreBookmarkFailure.rejected
        }
        rememberTombstone(intent.baseline)
        rememberTombstone(intent.expected)
        if changed { onConfirmedContentChange?() }
        pending[reference] = nil
        if let command = intent.command { buffer.acknowledge(command) }
        if intent.origin == creator.id, intent.creatorGeneration == creator.generation { creator = .init() }
        do {
            try reconcile(intent.expected, baseline: intent.baseline, origin: intent.origin, generation: intent.draftGeneration)
            messageKey = "bookmarks.saved"
        } catch { messageKey = "bookmarks.savedRefreshFailed" }
    }

    private func reconcile(_ expected: BookmarkSnapshot, baseline: BookmarkSnapshot?, origin: UUID?, generation: UUID?) throws {
        let object = expected.reference.object
        let updated = try current(object)
        guard updated.createdAt == expected.createdAt, updated.modifiedAt >= expected.modifiedAt,
              updated.reference != expected.reference || updated == expected else { throw CoreBookmarkFailure.stale }
        if let baseline, updated.reference == baseline.reference, updated.reference != expected.reference { throw CoreBookmarkFailure.stale }
        let history = [baseline, expected].compactMap { $0 }
        guard history.allSatisfy({ value in known[value.reference].map { $0 == value } ?? true }) else { throw CoreBookmarkFailure.stale }
        try qualify([updated]); remember(updated)
        for value in history where value.reference != updated.reference {
            known[value.reference] = value; retired.insert(value.reference)
        }
        let existing = drafts[object]
        let canRefresh = existing?.generation == generation && (existing?.id == origin || existing?.isDirty != true)
        if canRefresh {
            if let existing { existing.baseline = updated; existing.text = .init(updated) }
        }
        try refresh()
    }

    private func qualify(_ values: [BookmarkSnapshot]) throws {
        var checks: [BookmarkRestorationCheck] = []
        for value in values {
            let reference = value.reference
            guard reference.object.library == library, !retired.contains(reference), known[reference].map({ $0 == value }) ?? true,
                  heads[reference.object].map({ $0.createdAt == value.createdAt && $0.modifiedAt <= value.modifiedAt }) ?? true
            else { throw CoreBookmarkFailure.stale }
            if !value.isRecycled, let anchors = tombstones[reference.object] {
                checks += anchors.values.map { .init(tombstone: $0, current: value) }
            }
        }
        if !checks.isEmpty, try port.verifyBookmarkRestorations(checks) != checks.map({ .init(check: $0, verified: true) }) {
            throw CoreBookmarkFailure.stale
        }
    }

    private func remember(_ value: BookmarkSnapshot) {
        let reference = value.reference
        if let previous = heads[reference.object], previous.reference != reference { retired.insert(previous.reference) }
        known[reference] = value; heads[reference.object] = value
        rememberTombstone(value)
    }

    private func rememberTombstone(_ value: BookmarkSnapshot?) {
        guard let value, value.isRecycled else { return }
        tombstones[value.reference.object, default: [:]][value.reference] = value
    }

    @discardableResult func run(_ work: () throws -> Void) -> Bool {
        do { try work(); return true }
        catch {
            switch error {
            case BookmarkValidation.invalidURL: messageKey = "bookmarks.invalidURL"
            case TaskTargetLookupError.ambiguousName: messageKey = "bookmarks.ambiguous"
            case CoreBookmarkFailure.dirty: messageKey = "bookmarks.unsaved"
            case CoreBookmarkFailure.unresolved: messageKey = "bookmarks.uncertain"
            case CoreBookmarkFailure.stale, CoreBookmarkFailure.rejected: messageKey = "bookmarks.conflict"
            default: messageKey = "bookmarks.unavailable"
            }
            return false
        }
    }
}
