import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskPlanDayTests {
    @Test func planDaySearchPaginatesSparseMatchesAndKeepsAllReferenceCandidates() throws {
        let f = try PlanDayWorkspaceFixture(); defer { f.close() }
        let utc = try PlanningTimeZone("UTC")
        let previous = try Instant(Date(timeIntervalSince1970: 1_772_956_799))
        let onDay = try Instant(Date(timeIntervalSince1970: 1_772_956_800))
        for index in 0..<101 {
            _ = try f.seed(index, title: "Other \(index)", plan: .point(.init(instant: previous, timeZone: utc)))
        }
        let matches = try (101..<226).map { try f.seed($0, title: "On selected day \($0)", plan: .point(.init(instant: onDay, timeZone: utc))) }
        try #require(f.submit("/task list"))
        #expect(f.tasks.items.count == 100 && f.tasks.items.allSatisfy { $0.definition.title.hasPrefix("Other") })

        let clock = ContinuousClock(), start = clock.now
        try #require(f.submit("/事项 列表 --plan-day 2026-03-08 --zone America/Los_Angeles"))
        let first = start.duration(to: clock.now)
        #expect(f.tasks.planDayQuery?.zone.identifier == "America/Los_Angeles")
        #expect(f.tasks.visibleItems == Array(matches.prefix(100)) && f.tasks.listHasMore)
        f.tasks.query = "absent title"
        #expect(f.tasks.visibleItems.isEmpty && f.tasks.listHasMore)
        f.tasks.query = ""
        let resume = clock.now
        try #require(f.submit("/task more"))
        let second = resume.duration(to: clock.now)
        let measurement = "226 synthetic one-time occurrences, 125 matches, first/second filtered page after unfiltered read: \(first), \(second)"
        Attachment.record(Data(measurement.utf8), named: "task-plan-day-scan.txt")
        #expect(f.tasks.listItems == matches && !f.tasks.listHasMore && f.tasks.next != nil)
        try #require(f.submit("/task more --scope references"))
        #expect(f.tasks.items.count == 200 && f.tasks.listItems == matches)
        try #require(f.submit("/task refresh --scope references"))
        #expect(f.tasks.items.count == 100 && f.tasks.listItems == matches)

        try #require(f.submit("/task refresh"))
        let firstPage = f.tasks.listItems
        _ = try f.seed(230, title: "Independent write", plan: .unscheduled)
        #expect(!f.submit("/task more"))
        #expect(f.tasks.messageKey == "core.task.list.refreshNeeded" && f.tasks.commandDraft == "/task more")
        #expect(f.tasks.listItems == firstPage && f.tasks.listHasMore)
        try #require(f.submit("/task refresh"))
        try #require(f.submit("/task more"))
        #expect(f.tasks.listItems == matches)
        try #require(f.submit("/task list"))
        #expect(f.tasks.planDayQuery == nil && f.tasks.listItems == f.tasks.items && f.tasks.listHasMore)
    }

    @Test func invalidInputsAndUnqualifiedPagesPreserveScopeCommandAndDrafts() throws {
        let f = try PlanDayWorkspaceFixture(); defer { f.close() }
        for (language, prefix) in [("en", "/task list"), ("zh-Hans", "/事项 列表")] {
            let entries = CoreCommandCatalog.entries(registry: f.workspace.registry, locale: Locale(identifier: language), input: prefix)
            let synopsis = try #require(entries.first { $0.prefix == prefix }?.synopsis)
            #expect(synopsis.contains("--plan-day") && synopsis.contains("--zone"))
        }
        let day = try CoreRecordDates.explicitDay("1582-10-10", validation: .storedCivilDate)
        let a = try f.seed(1, title: "Historic", plan: .allDay(.singleDay(day)))
        let other = try f.seed(2, title: "Other", plan: .allDay(.singleDay(day.nextDay())))
        f.workspace.navigation.selectedTab = .diary
        let valid = "/task list --plan-day 1582-10-10 --zone UTC"
        try #require(f.submit(valid))
        #expect(f.tasks.listItems == [a] && f.workspace.navigation.selectedTab == .allItems)
        try #require(f.submit("/task open Historic"))
        let draft = try #require(f.tasks.activeEditDraft)
        draft.title = "Unsaved title"; f.tasks.createBody = "Unsaved composer"
        for bad in ["/task list --plan-day 1582-10-10", "/task list --zone UTC", "/task list --plan-day 1582-10-10 --zone Unknown/Zone",
                    "/task list --plan-day 2026-02-29 --zone UTC", "/task list --plan-day 1582-10-1０ --zone UTC"] {
            #expect(!f.submit(bad))
            #expect(f.tasks.commandDraft == bad && f.tasks.listItems == [a] && f.tasks.planDayQuery?.day == day)
        }
        for page in [[a, other], [a, a]] {
            f.port.plannedPageOverride = .init(items: page, next: nil)
            #expect(!f.submit(valid))
            #expect(f.tasks.commandDraft == valid && f.tasks.listItems == [a] && f.tasks.planDayQuery?.day == day)
        }
        #expect(f.tasks.activeEditDraft === draft && draft.title == "Unsaved title" && f.tasks.createBody == "Unsaved composer")
        #expect(f.port.requests.isEmpty)
    }

    @Test func reschedulingAndRecoveringOriginalRequestUpdateFilteredListWithoutHidingDirtyEditor() throws {
        let f = try PlanDayWorkspaceFixture(); defer { f.close() }
        let day = try CoreRecordDates.explicitDay("2026-03-08")
        let moved = try f.seed(1, title: "Moves out", plan: .allDay(.singleDay(day)))
        let incoming = try f.seed(2, title: "Moves in", plan: .unscheduled)
        try #require(f.submit("/task list --plan-day 2026-03-08 --zone UTC"))
        try #require(f.submit(#"/task open "Moves out""#))
        let draft = try #require(f.tasks.activeEditDraft)
        let move = #"/task schedule "Moves out" --plan-start 2026-03-09T00:00:00Z --plan-end 2026-03-09T01:00:00Z --plan-zone UTC"#
        f.port.behavior = .loseReply
        #expect(!f.submit(move))
        let pending = try #require(f.tasks.pendingRequest)
        #expect(pending.mutation.target == moved.occurrence.reference && f.tasks.listItems == [moved])
        draft.body = "Later draft body"
        try #require(f.submit("/task list --plan-day 2026-03-08 --zone UTC"))
        #expect(f.tasks.activeEditDraft === draft && f.tasks.listItems.isEmpty && f.tasks.pendingRequest == pending)
        try #require(f.submit("/task resolve"))
        #expect(f.tasks.pendingRequest == nil && f.tasks.activeEditDraft === draft && draft.isDirty)
        #expect(draft.body == "Later draft body" && f.port.requests == [pending])
        let into = #"/task schedule "Moves in" --plan-start 2026-03-08T00:00:00Z --plan-end 2026-03-08T01:00:00Z --plan-zone UTC"#
        try #require(f.submit(into))
        #expect(f.tasks.listItems.map(\.occurrence.reference) == [incoming.occurrence.reference])
        #expect(f.tasks.activeEditDraft === draft && draft.body == "Later draft body")
        #expect(f.tasks.planDayQuery?.day == day)
        try #require(f.submit("/task list"))
        #expect(f.tasks.listItems.count == 2 && f.tasks.activeEditDraft === draft)
    }
}

@MainActor private final class PlanDayWorkspaceFixture {
    let disk: OrdinaryLibraryWorkspaceFixture
    let store: TemporaryTaskStore
    let port: CoreTaskFaultPort
    let workspace: CoreWorkspaceSession
    var tasks: CoreTaskSession { workspace.tasks }

    init() throws {
        disk = try OrdinaryLibraryWorkspaceFixture()
        let opened = try disk.slot.createAndOpen()
        store = opened.store; port = CoreTaskFaultPort(opened.store)
        let tasks = CoreTaskSession(port: port, library: opened.library)
        let records = try CoreRecordSession(port: store, library: opened.library, commandBuffer: tasks.commandBuffer)
        workspace = .init(tasks: tasks, records: records, objects: store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
    }

    func close() { try? store.close() }

    func submit(_ command: String) -> Bool {
        tasks.commandDraft = command; return tasks.submitCommand()
    }

    func seed(_ index: Int, title: String, plan: OccurrencePlan) throws -> TaskAggregateSnapshot {
        let id = try #require(UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index + 1)))
        let object = ObjectRef(library: workspace.library, object: .init(rawValue: id))
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: title, kind: .oneTime)
        let occurrence = try TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh(), timing: .init(plan: plan))
        let body = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(),
            blocks: [try ContentBlock(id: .fresh(), content: .paragraph("Original description"))])
        let result = try TaskAggregateSnapshot(definition: definition, occurrence: occurrence, document: body)
        let request = LocalTaskRequest(reference: .init(library: workspace.library, invocation: .fresh(), request: .fresh()), mutation: .create(result))
        let output = try store.commit(request)
        guard case .committed(let receipt) = output else { throw CoreTaskFailure.invalidInput }
        return receipt.output
    }
}
