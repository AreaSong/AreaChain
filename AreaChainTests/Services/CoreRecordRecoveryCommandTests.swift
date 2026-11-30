import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreRecordRecoveryCommandTests {
    @Test func unpersistedCreateCanResolveAndRetryThroughCommandsWithTheOriginalRequestAndDay() throws {
        let fixture = try RecordRecoveryFixture(); defer { fixture.close() }
        fixture.port.next = .notWritten
        #expect(!(try fixture.command("/record create \"frozen body\" --title \"Pending\"")).success)
        let original = try #require(fixture.port.requests.first)
        guard case .create(let snapshot) = original.mutation else { Issue.record("应为真实创建请求"); return }
        let object = snapshot.metadata.reference.object
        #expect(try fixture.store.readRecord(object) == nil)
        #expect(fixture.records.pendingReferences == [object])
        let clockReads = fixture.clock.reads
        fixture.clock.date += 172_800
        #expect(snapshot.metadata.day != (try CoreRecordDates.day("", defaultAt: fixture.clock.date, calendar: fixture.calendar)))
        #expect(try fixture.command("/record resolve " + fixture.reference(object)).success)
        #expect(fixture.port.resolutions == [original.reference])
        #expect(fixture.records.pendingReferences == [object])
        #expect(try fixture.command("/record retry " + fixture.reference(object)).success)
        #expect(fixture.port.requests == [original, original])
        #expect(fixture.clock.reads == clockReads)
        #expect(fixture.records.pendingReferences.isEmpty)
        let saved = try #require(try fixture.store.readRecord(object))
        #expect(saved == snapshot)
        #expect(fixture.port.targetReads == 0)
    }

    @Test func recoveryRejectsWrongScopeAndAmbiguousPendingNamesWithoutChoosingARecord() throws {
        let fixture = try RecordRecoveryFixture(); defer { fixture.close() }
        for body in ["first", "second"] {
            fixture.port.next = .notWritten
            #expect(!(try fixture.command("/record create \"\(body)\" --title \"Same\"")).success)
        }
        let references = fixture.records.pendingReferences
        #expect(references.count == 2)
        var frozenMetadata: [ObjectRef: RecordMetadata] = [:]
        var frozenSummaries: [ObjectRef: String] = [:]
        for (index, request) in fixture.port.requests.enumerated() {
            guard case .create(let snapshot) = request.mutation else { Issue.record("应为创建请求"); return }
            let object = snapshot.metadata.reference.object
            frozenMetadata[object] = snapshot.metadata
            frozenSummaries[object] = ["first", "second"][index]
            #expect(snapshot.metadata.title == "Same")
            #expect(fixture.records.pendingMetadata(object) == snapshot.metadata)
            #expect(fixture.records.pendingBodySummary(object) == frozenSummaries[object])
        }
        #expect(Set(frozenMetadata.values.map(\.day)).count == 1)
        #expect(Set(frozenSummaries.values) == Set(["first", "second"]))
        fixture.records.creator.title = "Later creator"
        fixture.records.creator.dayText = "2035-01-02"
        try fixture.records.creator.document.stage(.insert(
            ContentBlock(id: .fresh(), content: .paragraph("later creator body")), before: nil))
        fixture.buffer.text = "/record create \"later buffer body\" --title \"Later\" --date \"2035-01-02\""
        fixture.clock.date += 172_800
        for object in references {
            #expect(fixture.records.pendingMetadata(object) == frozenMetadata[object])
            #expect(fixture.records.pendingBodySummary(object) == frozenSummaries[object])
            #expect(try fixture.store.readRecord(object) == nil)
        }
        let first = try #require(references.first)
        let wrong = ObjectRef(library: .fresh(), object: first.object)
        #expect(throws: ContractViolation.self) { _ = try fixture.command("/record resolve " + fixture.reference(wrong)) }
        let result = try? fixture.command("/record retry \"Same\"")
        #expect(result?.success != true)
        #expect(fixture.port.requests.count == 2)
        #expect(fixture.port.resolutions.isEmpty)
        #expect(fixture.records.pendingReferences == references)
        #expect(fixture.port.targetReads == 0)
        #expect(try fixture.store.listRecords(limit: 10).items.isEmpty)
    }

    @Test func createdRecordWithLostReplyKeepsTheSingleEditableOwnerAndLaterInputOnResolve() throws {
        let fixture = try RecordRecoveryFixture(); defer { fixture.close() }
        let creator = fixture.records.creator
        creator.title = "Before"
        let block = try ContentBlock(id: .fresh(), content: .paragraph("submitted body"))
        try creator.document.stage(.insert(block, before: nil))
        fixture.port.next = .writtenWithoutReply
        #expect(!fixture.records.saveCreator())
        let object = try #require(fixture.records.pendingReferences.first)
        #expect(try fixture.store.readRecord(object) != nil)
        #expect(fixture.records.refresh())
        #expect(fixture.records.open(object))
        let editable = fixture.records.activeDraft?.document ?? fixture.records.creator.document
        if let draft = fixture.records.activeDraft { draft.title = "Later title" }
        else { fixture.records.creator.title = "Later title" }
        try editable.stage(.replaceText(block.id, "later body"))
        #expect(fixture.records.resolve(object))
        let retained = try #require(fixture.records.drafts[object])
        #expect(retained.title == "Later title")
        #expect(retained.document === editable)
        #expect(try retained.document.text(at: .block(block.id)) == "later body")
        #expect(retained.document.isDirty)
        #expect(fixture.records.creator.document.baseline.owner.object != object)
        #expect(fixture.records.creator.document.document.blocks.isEmpty)
        let saved = try #require(try fixture.store.readRecord(object))
        #expect(saved.metadata.title == "Before")
        #expect(try saved.document.text(at: .init(owner: object, position: .block(block.id))) == "submitted body")
        #expect(fixture.records.save(retained))
        #expect(try fixture.store.readRecord(object)?.metadata.title == "Later title")
    }

    @Test(arguments: ["none", "changed", "retyped"])
    func confirmedEditAfterAnotherConnectionRecyclesTheRecordKeepsOnlyActualLaterDraft(later: String) throws {
        let fixture = try RecordRecoveryFixture(); defer { fixture.close() }
        let object = try fixture.seed("Original")
        try #require(fixture.records.open(object))
        let draft = try #require(fixture.records.activeDraft)
        let baseline = draft.baseline
        let block = try #require(baseline.document.blocks.first)
        try draft.document.stage(.replaceText(block.id, "Submitted body"))
        fixture.port.next = .writtenWithoutReply
        #expect(!fixture.records.save(draft))
        if later == "changed" {
            draft.title = "Later title"
            try draft.document.stage(.replaceText(block.id, "Later body"))
        } else if later == "retyped" { draft.title = "Original" }
        let saved = try #require(try fixture.store.readRecord(object))
        try fixture.recycleFromAnotherConnection(saved)
        fixture.buffer.text = "Exact later command text"
        #expect(fixture.records.resolve(object))
        #expect(fixture.records.messageKey == "records.saved.inactive")
        #expect(fixture.records.pendingReferences.isEmpty && fixture.records.editing == nil)
        #expect(fixture.buffer.text == "Exact later command text")
        #expect(fixture.records.items.isEmpty && !fixture.records.writableDocuments.contains { $0 === draft.document })
        let tombstone = try fixture.store.readRecycledRecordTarget(.reference(object))
        #expect(tombstone.document == saved.document)
        if later != "none" {
            #expect(fixture.records.recycling.heldDrafts == [object])
            #expect(fixture.records.drafts[object] === draft && draft.baseline == baseline)
            #expect(draft.title == (later == "changed" ? "Later title" : "Original") && draft.document.pending == nil)
            #expect(try draft.document.text(at: .block(block.id)) == (later == "changed" ? "Later body" : "Submitted body"))
            #expect(!fixture.records.save(draft) && !fixture.records.prepareToClose())
            #expect(!fixture.invoke(.draftDiscard, object: object).success)
            #expect(try fixture.command("/record restore " + fixture.reference(object)).success)
            #expect(try fixture.store.readRecord(object)?.document == saved.document)
            #expect(fixture.records.recycling.heldDrafts == [object] && fixture.records.drafts[object] === draft)
            #expect(!fixture.records.open(object) && !fixture.records.prepareToClose())
            #expect(try fixture.command("/record draft-discard " + fixture.reference(object)).success)
            #expect(fixture.records.open(object))
        } else {
            #expect(fixture.records.recycling.heldDrafts.isEmpty && fixture.records.drafts[object] == nil)
        }
        #expect(fixture.records.prepareToClose())
    }

    @Test func oldAcknowledgementCannotClearSameTextRetypedForAnotherCurrentObject() throws {
        let fixture = try RecordRecoveryFixture(); defer { fixture.close() }
        let a = try fixture.seed("A"), b = try fixture.seed("B")
        #expect(fixture.records.open(a))
        let source = "/record edit @current --title \"New\" --body \"same body\""
        fixture.port.next = .writtenWithoutReply
        #expect(!(try fixture.command(source)).success)
        fixture.buffer.text = ""
        #expect(fixture.records.open(b))
        fixture.buffer.text = source
        #expect(fixture.records.resolve(a))
        #expect(fixture.buffer.text == source)
        #expect(try fixture.command(source, replaceInput: false).success)
        #expect(fixture.buffer.text.isEmpty)
        #expect(try fixture.store.readRecord(b)?.metadata.title == "New")
    }
}

@MainActor private final class RecordRecoveryClock {
    var date = Date(timeIntervalSince1970: 1_795_000_000)
    private(set) var reads = 0
    func now() -> Date { reads += 1; return date }
}

@MainActor private final class RecordRecoveryFixture {
    private let existing: CoreTaskSessionFixture
    let port: RecordRecoveryFaultPort
    let records: CoreRecordSession
    let buffer: CoreCommandBuffer
    let clock: RecordRecoveryClock
    let calendar: Calendar
    private let actions: [BaseAction]
    var store: TemporaryTaskStore { existing.store }

    init() throws {
        let existing = try CoreTaskSessionFixture()
        self.existing = existing
        let port = RecordRecoveryFaultPort(existing.store)
        self.port = port
        let buffer = CoreCommandBuffer(), clock = RecordRecoveryClock()
        self.buffer = buffer; self.clock = clock
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let frozenCalendar = gregorian
        calendar = frozenCalendar
        let records = try CoreRecordSession(port: port, library: existing.library, commandBuffer: buffer,
            clock: { clock.now() }, calendar: { frozenCalendar })
        self.records = records
        actions = StandardActionCatalog.coreRecordActions(records: records, reveal: {})
    }

    func command(_ source: String, replaceInput: Bool = true) throws -> CoreCommandResult {
        if replaceInput { buffer.text = source }
        guard case .command(let pipeline) = try CommandParser.parse(source) else { throw CoreRecordFailure.invalidInput }
        let registered = actions.compactMap { $0 as? any CoreCommandAction }
        let bound = try CommandBinder.bind(pipeline, registrations: registered.map(\.registration))
        let step = try #require(bound.steps.first)
        #expect(bound.steps.count == 1)
        let action = try #require(registered.first { $0.registration.contract == step.registration.contract })
        return try action.performCommand(step, source: source)
    }

    func invoke(_ operation: CoreRecordOperation, object: ObjectRef) -> CoreCommandResult {
        let action = actions.compactMap { $0 as? CoreRecordAction }.first { $0.operation == operation }
        return action?.invoke(.init(target: object)) ?? .init(success: false, messageKey: "test.missing")
    }

    func seed(_ title: String) throws -> ObjectRef {
        let before = Set(try store.listRecords(limit: 100).items.map { $0.metadata.reference.object })
        #expect(try command("/record create \"initial body\" --title \"\(title)\"").success)
        let created = try store.listRecords(limit: 100).items.first { !before.contains($0.metadata.reference.object) }
        return try #require(created).metadata.reference.object
    }

    func recycleFromAnotherConnection(_ record: RecordAggregateSnapshot) throws {
        let peer = try TemporaryTaskStore(temporaryRoot: existing.root, scope: .init(library: existing.library))
        defer { try? peer.close() }
        let edit = RecordStatusEdit(expected: record.metadata.reference, newRevision: .fresh(),
            modifiedAt: record.metadata.modifiedAt, recycled: true, effectiveAt: record.metadata.modifiedAt)
        guard case .committed = try peer.commitRecord(.init(reference: existing.request(), mutation: .setRecycled(edit))) else {
            throw CoreRecordFailure.rejected
        }
    }

    func reference(_ object: ObjectRef) -> String { "id:\(object.library.rawValue.uuidString)/\(object.object.rawValue.uuidString)" }
    func close() { existing.close() }
}

private final class RecordRecoveryFaultPort: RecordPersistencePort, RecordRecyclingPort, @unchecked Sendable {
    enum Mode { case normal, notWritten, writtenWithoutReply }
    private let store: TemporaryTaskStore
    private let lock = NSRecursiveLock()
    private var mode: Mode = .normal
    private var commits: [LocalRecordRequest] = []
    private var resolved: [CommitRequestRef] = []
    private var lookups = 0
    init(_ store: TemporaryTaskStore) { self.store = store }
    var next: Mode {
        get { lock.lock(); defer { lock.unlock() }; return mode }
        set { lock.lock(); defer { lock.unlock() }; mode = newValue }
    }
    var requests: [LocalRecordRequest] { lock.lock(); defer { lock.unlock() }; return commits }
    var resolutions: [CommitRequestRef] { lock.lock(); defer { lock.unlock() }; return resolved }
    var targetReads: Int { lock.lock(); defer { lock.unlock() }; return lookups }
    func readRecord(_ reference: ObjectRef) throws -> RecordAggregateSnapshot? { try store.readRecord(reference) }
    func readRecordTarget(_ lookup: RecordTargetLookup) throws -> RecordAggregateSnapshot {
        lock.lock(); lookups += 1; lock.unlock()
        return try store.readRecordTarget(lookup)
    }
    func listRecords(limit: Int, after: RecordListCursor?) throws -> RecordPage { try store.listRecords(limit: limit, after: after) }
    func listRecords(on day: CivilDate, limit: Int, after: RecordDayListCursor?) throws -> RecordDayPage {
        try store.listRecords(on: day, limit: limit, after: after)
    }
    func readRecycledRecordTarget(_ lookup: RecordTargetLookup) throws -> RecordAggregateSnapshot {
        try store.readRecycledRecordTarget(lookup)
    }
    func listRecycledRecords(limit: Int, after: RecycledRecordCursor?) throws -> RecycledRecordPage {
        try store.listRecycledRecords(limit: limit, after: after)
    }
    func resolveRecord(_ reference: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>? {
        lock.lock(); resolved.append(reference); lock.unlock()
        return try store.resolveRecord(reference)
    }
    func commitRecord(_ request: LocalRecordRequest) throws -> CommitOutcome<RecordAggregateSnapshot> {
        lock.lock(); commits.append(request); let selected = mode; mode = .normal; lock.unlock()
        if selected == .notWritten { return .indeterminate(request.reference) }
        let actual = try store.commitRecord(request)
        if selected == .writtenWithoutReply {
            switch actual {
            case .committed, .alreadyCommitted, .noChange: return .indeterminate(request.reference)
            default: break
            }
        }
        return actual
    }
}
