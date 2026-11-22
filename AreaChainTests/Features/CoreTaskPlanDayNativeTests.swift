import AppKit
import ApplicationCore
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskPlanDayNativeTests {
    @Test(arguments: ["en", "zh-Hans"], [false, true])
    func planDateReturnAndCommandShareScopeWhileReferencePickerStillOffersOtherDays(language: String, minimum: Bool) async throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let records = try CoreRecordSession(port: f.store, library: f.library, commandBuffer: f.session.commandBuffer)
        let workspace = CoreWorkspaceSession(tasks: f.session, records: records, objects: f.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
        workspace.navigation.selectedTab = .allItems
        try seed(f, title: "On planned date", start: "08:15:00", end: "09:30:00")
        try seed(f, title: "Other planned date", start: "01:15:00", end: "02:30:00")
        let other = try f.session.readTarget(.name("Other planned date"))
        let host = try CoreTaskNativeHost(data: f, language: language, scheme: minimum ? .dark : .light,
            size: minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        try await input("2026-03-08", key: "core.task.list.dateField", host: host)
        try await input("America/Los_Angeles", key: "core.task.list.zoneField", submit: true, host: host)
        #expect(f.session.listItems.map(\.definition.title) == ["On planned date"])
        let scope = try host.strings(identifier: "core.task.list.scope")
        #expect(scope.contains(L10n.format("core.task.list.dayScope", locale: host.locale, "2026-03-08", "America/Los_Angeles")))
        #expect(scope.contains(L10n.format("core.task.list.loaded", locale: host.locale, 1)))
        try host.attachPNG("task-plan-day-\(language)-\(minimum ? "minimum" : "normal")")
        try await attachReference(other, workspace: workspace, host: host)
        let command = language == "en" ? "/task list" : "/事项 列表"
        try await input(command, key: "content.search.currentList", submit: true, host: host)
        #expect(f.session.planDayQuery == nil && f.session.listItems.count == 2)
        #expect(records.creator.document.isDirty && f.session.commandDraft.isEmpty)
    }

    @Test(arguments: ["en", "zh-Hans"])
    func historicalTimedPlansLandOnTheSameCivilDateShownInTheirNativeRows(language: String) async throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let instant = try Instant(Date(timeIntervalSince1970: -12_219_724_799.75))
        let stop = try Instant(instant.value.addingTimeInterval(60))
        let zone = try PlanningTimeZone("Asia/Shanghai")
        try seedPlan(.point(.init(instant: instant, timeZone: zone)), title: "Historical point", deadline: .instant(instant), f: f)
        try seedPlan(.interval(.init(start: instant, endExclusive: stop, timeZone: zone)), title: "Historical interval", f: f)
        f.session.commandDraft = "/task list --plan-day 1582-10-10 --zone Asia/Shanghai"
        try #require(f.session.submitCommand())
        #expect(f.session.listItems.count == 2)
        let minimum = language == "zh-Hans"
        let host = try CoreTaskNativeHost(data: f, language: language, scheme: minimum ? .dark : .light,
            size: minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize)
        defer { host.close() }
        try await SystemPageHost.settle(host.window)
        let scope = try host.strings(identifier: "core.task.list.scope")
        #expect(scope.contains("1582-10-10"))
        let elements = SettingsButtonTestSupport.elements(host.window.contentView)
        let rows = elements.filter {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "core.task.plan"
        }
        try #require(rows.count == 2)
        let dayLabel = language == "en" ? "10/10/1582" : "1582/10/10"
        for row in rows {
            let values = nativeText(row)
            #expect(values.contains(dayLabel))
            #expect(values.contains("+08:05:43") && values.contains("43.250"))
        }
        let deadline = try #require(elements.first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "core.task.deadline"
        })
        #expect(nativeText(deadline).contains(dayLabel) && nativeText(deadline).contains(".250"))
    }

    private func nativeText(_ node: NSObject) -> String {
        ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"].compactMap {
            SettingsButtonTestSupport.value(node, $0) as? String
        }.joined(separator: " ")
    }

    private func seedPlan(_ plan: OccurrencePlan, title: String, deadline: OccurrenceDeadline? = nil, f: CoreTaskSessionFixture) throws {
        let mutation = try CoreTaskRequests.mutation(.create, fields: ["title": title], item: nil, library: f.library)
        guard case .create(let initial) = mutation else { throw CoreTaskFailure.invalidInput }
        let occurrence = try TaskOccurrence(definition: initial.definition, id: initial.occurrence.reference.occurrence,
            revision: initial.occurrence.revision, timing: .init(plan: plan, deadline: deadline))
        let aggregate = try TaskAggregateSnapshot(definition: initial.definition, occurrence: occurrence, document: initial.document)
        let outcome = try f.store.commit(.init(reference: f.request(), mutation: .create(aggregate)))
        guard case .committed = outcome else { throw CoreTaskFailure.invalidInput }
    }

    private func seed(_ f: CoreTaskSessionFixture, title: String, start: String, end: String) throws {
        f.session.commandDraft = "/task create \"\(title)\" --plan-start 2026-03-08T\(start)Z --plan-end 2026-03-08T\(end)Z --plan-zone UTC"
        try #require(f.session.submitCommand())
    }

    private func input(_ value: String, key: String, submit: Bool = false, host: CoreTaskNativeHost) async throws {
        let placeholder = L10n.string(String.LocalizationValue(key), locale: host.locale)
        if !host.fields.contains(where: { $0.placeholderString == placeholder }) {
            let node = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
                SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == key
            })
            try await SettingsButtonTestSupport.reveal(node, in: host.window)
        }
        let field = try #require(host.fields.first { $0.placeholderString == placeholder })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(value, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        if submit { host.window.sendEvent(try host.returnEvent()) }
        try await SystemPageHost.settle(host.window)
    }

    private func attachReference(_ other: TaskAggregateSnapshot, workspace: CoreWorkspaceSession, host: CoreTaskNativeHost) async throws {
        let editor = workspace.records.creator.document
        workspace.documentActions(editor, save: {}, discard: {}).insertReference()
        try await SystemPageHost.settle(host.window)
        let sheet = try #require(host.window.attachedSheet)
        let object = other.definition.reference.object
        let button = try #require(SettingsButtonTestSupport.elements(sheet.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "content.reference.current." + object.object.rawValue.uuidString
        })
        try await SettingsButtonTestSupport.reveal(button, in: sheet)
        try await SettingsButtonTestSupport.click(button, in: sheet)
        try await SystemPageHost.settle(host.window)
        #expect(workspace.referencePicker == nil && workspace.tasks.listItems.map(\.definition.title) == ["On planned date"])
        #expect(editor.document.relations.first?.target.object == object)
    }
}
