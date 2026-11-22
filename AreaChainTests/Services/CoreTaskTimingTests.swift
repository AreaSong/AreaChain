import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskTimingTests {
    @Test func ordinaryWorkspaceCreatesEditsAndClearsIndependentValuesAcrossColdReopen() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture()
        let host = fixture.makeSession(withSource: false)
        let workspace = try await Self.open(host, create: true)
        let options = "--plan-start 2026-03-08T01:30:00-05:00 --plan-end 2026-03-08T03:30:00-04:00 --plan-zone America/New_York"
        #expect(OrdinaryLibraryWorkspaceFixture.submit(
            "/task create --title \"Transition task\" \(options) --deadline-date 2026-03-10 --deadline-zone Asia/Shanghai", in: host))
        let original = try #require(workspace.tasks.items.first)
        guard case .interval(let start) = original.occurrence.timing.plan,
              case .date(let day, let zone) = original.occurrence.timing.deadline else { throw CoreTaskFailure.invalidTiming }
        #expect(start.timeZone.identifier == "America/New_York")
        #expect(start.endExclusive.value.timeIntervalSince(start.start.value) == 3_600)
        #expect(CoreRecordDates.key(day) == "2026-03-10" && zone.identifier == "Asia/Shanghai")

        let deadline = "--deadline-at 2026-03-09T00:00:00.125Z"
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/事项 改期 \"Transition task\" \(deadline)", in: host))
        let deadlineEdit = try #require(workspace.tasks.items.first)
        #expect(deadlineEdit.occurrence.timing.plan == original.occurrence.timing.plan)
        let overnight = "--plan-start 2026-03-08T23:30:00+09:00 --plan-end 2026-03-09T00:15:00+09:00 --plan-zone Asia/Tokyo"
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/task schedule \"Transition task\" \(overnight)", in: host))
        let actual = try #require(workspace.tasks.items.first)
        #expect(actual.occurrence.timing.deadline == deadlineEdit.occurrence.timing.deadline)
        #expect(actual.occurrence.reference == original.occurrence.reference)
        #expect(actual.definition == original.definition && actual.document == original.document)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host))

        let fresh = fixture.makeSession(withSource: false)
        let reopened = try await Self.open(fresh, create: false)
        #expect(reopened.tasks.items == [actual])
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/task schedule \"Transition task\" --clear-plan", in: fresh))
        let planCleared = try #require(reopened.tasks.items.first)
        #expect(planCleared.occurrence.timing.plan == .unscheduled)
        #expect(planCleared.occurrence.timing.deadline == actual.occurrence.timing.deadline)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/task schedule \"Transition task\" --clear-plan", in: fresh))
        #expect(reopened.tasks.items == [planCleared])
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/task schedule \"Transition task\" --clear-deadline", in: fresh))
        let cleared = try #require(reopened.tasks.items.first)
        #expect(cleared.occurrence.timing == .init())
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: fresh))
        let final = fixture.makeSession(withSource: false)
        let finalWorkspace = try await Self.open(final, create: false)
        #expect(finalWorkspace.tasks.items == [cleared])
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: final))
    }

    @Test func invalidOrConflictingTemporalInputAndDirtyDraftsDoNotWrite() throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let task = try f.seed("Keep current")
        let cases = [
            "--plan-start 2026-03-08T01:30:00-05:00",
            "--plan-start 2026-03-08T02:00:00 --plan-end 2026-03-08T03:30:00-04:00 --plan-zone America/New_York",
            "--plan-start 2026-03-08T23:00:00Z --plan-end 2026-03-08T22:00:00Z --plan-zone Etc/UTC",
            "--plan-start 2026-03-08T23:00:00Z --plan-end 2026-03-09T00:00:00Z --plan-zone Mars/Unknown",
            "--deadline-date 2026-02-30 --deadline-zone Asia/Shanghai",
            "--deadline-at 2026-02-30T10:00:00Z",
            "--deadline-at 2026-03-09T10:00:00Z --deadline-zone Asia/Shanghai",
            "--clear-deadline --deadline-at 2026-03-09T10:00:00Z",
            "--clear-plan --plan-zone Asia/Shanghai",
            "--clear-plan false"
        ]
        for fields in cases {
            let source = "/task schedule \"Keep current\" \(fields)"
            f.session.commandDraft = source
            #expect(!f.session.submitCommand(), "接受了无效时间字段：\(fields)")
            #expect(f.session.messageKey == "core.task.timing.invalid")
            #expect(f.session.commandDraft == source && f.port.requests.isEmpty)
        }
        f.session.beginEditing(task)
        f.session.activeEditDraft?.title = "Keep unsaved"
        f.session.commandDraft = "/task schedule \"Keep current\" --deadline-at 2026-03-09T10:00:00Z"
        #expect(!f.session.submitCommand() && f.session.messageKey == "content.draft.commandBlocked")
        #expect(f.session.activeEditDraft?.title == "Keep unsaved")
        #expect(try f.store.readTask(task.occurrence.reference) == task && f.port.requests.isEmpty)
    }

    @Test func historicalTimingReceiptRefreshesCurrentDraftAndKeepsLaterInput() throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let original = try f.seed("Retry timing")
        f.session.beginEditing(original)
        f.port.behavior = .loseReply
        f.session.commandDraft = "/task schedule \"Retry timing\" --deadline-date 2026-03-08 --deadline-zone Asia/Shanghai"
        #expect(!f.session.submitCommand())
        let pending = try #require(f.session.pendingRequest)
        let savedEarlier = try f.store.readTask(original.occurrence.reference)
        let earlier = try #require(savedEarlier)
        let now = try Instant(Date(timeIntervalSinceReferenceDate: 200))
        let newer = LocalTaskRequest(reference: f.request(), mutation: .timing(.init(reference: earlier.occurrence.reference,
            patch: .init(deadline: .set(.instant(now))), context: .init(expectedRevision: earlier.occurrence.revision, newRevision: .fresh()))))
        _ = try f.store.commit(newer)
        let storedCurrent = try f.store.readTask(original.occurrence.reference)
        let current = try #require(storedCurrent)
        f.session.commandDraft = "Newer user input"
        #expect(f.session.invoke(.retry))
        #expect(f.port.requests == [pending, pending])
        #expect(f.session.pendingRequest == nil && f.session.commandDraft == "Newer user input")
        #expect(f.session.items == [current] && f.session.activeEditDraft?.baseline == current)
    }

    @Test func wrongOccurrenceEffectsDoNotAcknowledgeAnOtherwiseMatchingTimingReceipt() throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        _ = try f.seed("Check result")
        f.port.behavior = .alterTimingReply
        let source = "/task schedule \"Check result\" --deadline-at 2026-03-09T10:00:00Z"
        f.session.commandDraft = source
        #expect(!f.session.submitCommand() && f.session.messageKey == "core.tasks.uncertain")
        #expect(f.session.commandDraft == source && f.session.pendingRequest != nil)
        #expect(f.session.invoke(.resolve))
        #expect(f.session.pendingRequest == nil && f.session.commandDraft.isEmpty)
        #expect(f.session.items.first?.occurrence.timing.reminders.isEmpty == true)
    }

    @Test func existingPointAndAllDayLabelsRemainExplicit() throws {
        let locale = Locale(identifier: "en")
        let day = try CivilDate(year: 2024, month: 2, day: 28)
        let exclusive = try CivilDate(year: 2024, month: 3, day: 1)
        let span = try CivilDateInterval(start: day, endExclusive: exclusive)
        let allDay = try #require(CoreTaskTimingDisplay.plan(.allDay(span), locale: locale))
        #expect(allDay.contains("2024-02-28") && allDay.contains("2024-02-29") && !allDay.contains("2024-03-01"))
        let instant = try Instant(Date(timeIntervalSinceReferenceDate: 100))
        let point = OccurrencePlan.point(.init(instant: instant, timeZone: try PlanningTimeZone("Europe/Paris")))
        let formatted = try #require(CoreTaskTimingDisplay.plan(point, locale: locale))
        #expect(formatted.contains("Europe/Paris") && !formatted.contains("–"))
        #expect(CoreTaskTimingDisplay.plan(.unscheduled, locale: locale) == nil)
    }

    @Test(arguments: ["en", "zh-Hans"])
    func displayRejectsExtremeFiniteInstantsAndKeepsTheLastCivilDayBoundary(language: String) throws {
        let locale = Locale(identifier: language), zone = try PlanningTimeZone("UTC")
        let unavailable = L10n.string("core.task.timing.unavailable", locale: locale)
        for extreme in [-Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude] {
            let instant = try Instant(Date(timeIntervalSinceReferenceDate: extreme))
            let plan = OccurrencePlan.point(.init(instant: instant, timeZone: zone))
            #expect(CoreTaskTimingDisplay.plan(plan, locale: locale)?.contains(unavailable) == true)
            #expect(CoreTaskTimingDisplay.deadline(.instant(instant), locale: locale).contains(unavailable))
        }
        let start = try Instant(Date(timeIntervalSince1970: 253_402_214_400)), end = try Instant(Date(timeIntervalSince1970: 253_402_300_800))
        let lastDay = try PlannedInterval(start: start, endExclusive: end, timeZone: zone)
        let label = try #require(CoreTaskTimingDisplay.plan(.interval(lastDay), locale: locale))
        #expect(label.contains("9999") && label.contains("10000") && !label.contains(unavailable))
    }

    static func open(_ host: OrdinaryLibraryWorkspaceSession, create: Bool) async throws -> CoreWorkspaceSession {
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(create ? "/library create" : "/library open", in: host))
        await host.work?.value
        return try #require(host.workspace)
    }
}
