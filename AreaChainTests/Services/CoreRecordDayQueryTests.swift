import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreRecordDayQueryTests {
    @Test func recordDayCommandsPagePastOneHundredOffDateRowsWithoutChangingReferenceRange() throws {
        let f = try RecordDayQueryFixture(); defer { f.close() }
        let day = try CoreRecordDates.explicitDay("2026-11-14"), other = try day.nextDay()
        var expected: [RecordAggregateSnapshot] = []
        for index in 0..<125 {
            expected.append(try f.seed("Earlier \(index)", day: day, created: 10))
        }
        for index in 0..<101 { _ = try f.seed("Newer \(index)", day: other, created: 20) }
        expected.sort { $0.metadata.reference.object.object.rawValue.uuidString < $1.metadata.reference.object.object.rawValue.uuidString }
        try #require(f.submit("/record list"))
        #expect(f.records.items.count == 100 && f.records.items.allSatisfy { $0.metadata.day == other })

        let clock = ContinuousClock()
        let start = clock.now
        try #require(f.submit("/记录 列表 --day 2026-11-14"))
        let first = start.duration(to: clock.now)
        #expect(f.records.listDay == day && f.records.listItems == Array(expected.prefix(100)) && f.records.listHasMore)
        f.records.query = "no title match"
        #expect(f.records.visibleItems.isEmpty && f.records.listHasMore)
        f.records.query = ""
        let resume = clock.now
        try #require(f.submit("/record more"))
        let second = resume.duration(to: clock.now)
        let timings = "226 synthetic records, 125 matches, first and second date pages after all-record page: \(first), \(second)"
        Attachment.record(Data(timings.utf8), named: "record-day-scan.txt")
        #expect(f.records.visibleItems == expected && !f.records.listHasMore)
        try #require(f.submit("/record more --scope references"))
        #expect(f.records.items.count == 200 && f.records.listItems == expected)
        try #require(f.submit("/record refresh --scope references"))
        #expect(f.records.items.count == 100 && f.records.listItems == expected)
        try #require(f.submit("/record refresh"))
        let beforeWrite = f.records.listItems
        _ = try f.seed("Concurrent ordinary write", day: other, created: 5)
        #expect(!f.submit("/record more"))
        #expect(f.records.messageKey == "records.list.refreshNeeded")
        #expect(f.records.listItems == beforeWrite && f.records.listHasMore && f.workspace.tasks.commandDraft == "/record more")
        try #require(f.submit("/record refresh"))
        try #require(f.submit("/record more"))
        #expect(f.records.listItems == expected)
        try #require(f.submit("/record list"))
        #expect(f.records.listDay == nil && f.records.visibleItems.allSatisfy { $0.metadata.day == other })
    }

    @Test func recordDayQueryReadsTheStoredCivilDateAcrossTheGregorianReform() throws {
        let f = try RecordDayQueryFixture(); defer { f.close() }
        let input = "1582-10-10"
        let day = try CivilDate(year: 1582, month: 10, day: 10)
        let record = try f.seed("Historical record", day: day, created: 10)
        try #require(f.submit("/record list --day " + input))
        #expect(f.records.listItems == [record] && f.records.listDay == day)
        let inputDate = try? CoreRecordDates.explicitDay(input)
        #expect((inputDate != nil) == DayKey.isCanonicalDay(input))
        for malformed in ["1582-10-100", "1582-010-10", "1582-10-1０", "1582-10-00", "0000-10-10"] {
            let command = "/record list --day " + malformed
            #expect(!f.submit(command))
            #expect(f.records.listItems == [record] && f.workspace.tasks.commandDraft == command)
        }
    }

    @Test func invalidDateAndFailedReadKeepTheDateProjectionCommandAndDrafts() throws {
        let f = try RecordDayQueryFixture(); defer { f.close() }
        let day = try CoreRecordDates.explicitDay("2026-11-14"), other = try day.nextDay()
        let a = try f.seed("A", day: day, created: 10)
        _ = try f.seed("B", day: other, created: 12)
        try #require(f.submit("/record open A"))
        let draft = try #require(f.records.activeDraft)
        draft.title = "unsaved"
        let task = f.workspace.tasks
        task.createTitle = "task draft"
        try #require(f.submit("/record list --day 2026-11-14"))
        let previous = f.records.listItems
        for invalid in ["/record list --day 2026-02-29", "/record list --day 2026-1-14", #"/record list --day """#] {
            #expect(!f.submit(invalid))
            #expect(task.commandDraft == invalid && f.records.listItems == previous && f.records.listDay == day)
        }
        f.port.failNextDayList()
        let failure = "/record list --day 2026-11-15"
        #expect(!f.submit(failure))
        #expect(task.commandDraft == failure && f.records.listItems == previous && f.records.listDay == day)
        #expect(f.records.activeDraft === draft && draft.title == "unsaved" && task.createTitle == "task draft")
        let stored = try f.store.readRecord(a.metadata.reference.object)
        #expect(stored == a && f.port.requests.isEmpty)
        try #require(f.submit("/record list --day 2026-11-16"))
        #expect(f.records.listItems.isEmpty && !f.records.listHasMore)
    }

    @Test func savingAnEditedDateAndRecoveringTheOriginalRequestRefreshOnlyTheActiveDay() throws {
        let f = try RecordDayQueryFixture(); defer { f.close() }
        let day = try CoreRecordDates.explicitDay("2026-11-14"), other = try day.nextDay()
        let a = try f.seed("A", day: day, created: 10), b = try f.seed("B", day: other, created: 12)
        try #require(f.submit("/record list --day 2026-11-14"))
        try #require(f.submit("/record open A"))
        let draft = try #require(f.records.activeDraft)
        draft.dayText = "2026-11-15"
        f.port.loseNextReply()
        #expect(!f.submit("/record draft-save @current"))
        try #require(f.records.pendingReferences == [a.metadata.reference.object])
        try #require(f.submit("/record list --day 2026-11-15"))
        #expect(f.records.activeDraft === draft && draft.isDirty && f.records.pendingReferences == [a.metadata.reference.object])
        try #require(f.submit("/record resolve @current"))
        #expect(f.records.pendingReferences.isEmpty && f.records.listDay == other && f.records.activeDraft === draft)
        #expect(f.records.listItems.map(\.metadata.reference.object) == [b.metadata.reference.object, a.metadata.reference.object])
        try #require(f.submit("/record edit B --date 2026-11-14"))
        #expect(f.records.listItems.map(\.metadata.reference.object) == [a.metadata.reference.object])
        try #require(f.submit("/record refresh"))
        #expect(f.records.listDay == other)
        try #require(f.submit("/record refresh --scope references"))
        #expect(f.records.items.count == 2 && f.records.listItems.count == 1)
    }
}

@MainActor private final class RecordDayQueryFixture {
    let fixture: OrdinaryLibraryWorkspaceFixture
    let store: TemporaryTaskStore
    let workspace: CoreWorkspaceSession
    let port: CoreRecordAcknowledgementPort
    var records: CoreRecordSession { workspace.records }

    init() throws {
        fixture = try OrdinaryLibraryWorkspaceFixture()
        let opened = try fixture.slot.createAndOpen()
        store = opened.store
        port = CoreRecordAcknowledgementPort(opened.store)
        let tasks = CoreTaskSession(port: opened.store, library: opened.library)
        let records = try CoreRecordSession(port: port, library: opened.library, commandBuffer: tasks.commandBuffer)
        workspace = CoreWorkspaceSession(tasks: tasks, records: records, objects: opened.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
    }

    func close() { try? store.close() }

    func submit(_ text: String) -> Bool {
        workspace.tasks.commandDraft = text
        return workspace.tasks.submitCommand()
    }

    func seed(_ title: String, day: CivilDate, created: Double) throws -> RecordAggregateSnapshot {
        let object = ObjectRef(library: workspace.library, object: .fresh())
        let instant = try Instant(Date(timeIntervalSinceReferenceDate: created))
        let metadata = RecordMetadata(reference: .init(object: object, revision: .fresh()), title: title,
            day: day, createdAt: instant, modifiedAt: instant)
        let document = try ContentDocument(owner: .init(object: object, kind: .record), revision: .fresh(), blocks: [])
        let value = try RecordAggregateSnapshot(metadata: metadata, document: document)
        let request = LocalRecordRequest(reference: .init(library: workspace.library, invocation: .fresh(), request: .fresh()),
            mutation: .create(value))
        let outcome = try store.commitRecord(request)
        guard case .committed = outcome else { throw TaskPersistenceError.corruptRecord }
        return value
    }
}
