import AppKit
import ApplicationCore
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskStateNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func originalRowsStartCancelReopenAndSkipAnExplicitOccurrence(language: String) async throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let tasks = CoreTaskSession(port: fixture.store, library: fixture.library, commandBuffer: fixture.session.commandBuffer)
        let records = try CoreRecordSession(port: fixture.store, library: fixture.library, commandBuffer: tasks.commandBuffer)
        let navigation = WorkspaceNavigation(boardSelection: BoardSelection())
        let workspace = CoreWorkspaceSession(tasks: tasks, records: records, objects: fixture.store, navigation: navigation, searchPort: fixture.store)
        navigation.selectedTab = .allItems
        let host = try CoreTaskNativeHost(data: fixture, language: language, size: language == "en"
            ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        #expect(!tasks.createDraft.allowsSkipping)
        try await tap("core.task.allowSkip", in: host)
        #expect(tasks.createDraft.allowsSkipping)
        tasks.createTitle = "Native checkbox"
        try #require(tasks.createFromDraft())
        let fromForm = try fixture.store.readTarget(.name("Native checkbox"))
        #expect(fromForm.definition.allowsSkipping && fromForm.occurrence.allowsSkipping && !tasks.createDraft.allowsSkipping)

        func submit(_ source: String) -> Bool { tasks.commandDraft = source; return tasks.submitCommand() }
        let create = "/task create Review --allow-skip --repeat daily --repeat-from 2026-03-02 --repeat-zone UTC --repeat-plan all-day"
        try #require(submit(create))
        try #require(submit("/task list --plan-from 2026-03-02 --plan-through 2026-03-02 --zone UTC"))
        let first = try #require(tasks.recurrence.range?.items.first?.reference)
        try await tap("core.task.recurrence.start", in: host)
        #expect(try fixture.store.readTask(first)?.occurrence.state == .inProgress)
        try await tap("core.task.recurrence.cancel", in: host)
        #expect(try fixture.store.readTask(first)?.occurrence.state == .cancelled)
        #expect(button("core.task.recurrence.complete", in: host) == nil)
        try await tap("core.task.recurrence.reopen", in: host)
        #expect(try fixture.store.readTask(first)?.occurrence.state == .pending)

        try #require(submit("/task list --plan-from 2026-03-03 --plan-through 2026-03-03 --zone UTC"))
        let second = try #require(tasks.recurrence.range?.items.first?.reference)
        try await tap("core.task.recurrence.skip", in: host)
        #expect(try fixture.store.readTask(second)?.occurrence.state == .skipped)
        #expect(button("core.task.recurrence.complete", in: host) == nil)
        try await tap("core.task.recurrence.reopen", in: host)
        #expect(try fixture.store.readTask(second)?.occurrence.state == .pending)
        #expect(try fixture.store.readTask(first)?.occurrence.facts.map(\.command) == [.start, .cancel, .reopen])
        #expect(try fixture.store.readTask(second)?.occurrence.facts.map(\.command) == [.skip, .reopen])
    }

    private func button(_ id: String, in host: CoreTaskNativeHost) -> NSObject? {
        SettingsButtonTestSupport.elements(host.window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
        }
    }

    private func tap(_ id: String, in host: CoreTaskNativeHost) async throws {
        try await SystemPageHost.settle(host.window)
        if button(id, in: host) == nil {
            for scroll in SettingsButtonTestSupport.elements(host.window.contentView).compactMap({ $0 as? NSScrollView }) {
                let frame = scroll.convert(scroll.bounds, to: nil)
                guard frame.width > WorkspaceLayout.sidebarWidth, let document = scroll.documentView else { continue }
                let edge = max(document.bounds.minY, document.bounds.maxY - scroll.contentView.bounds.height)
                let y = document.isFlipped ? edge : document.bounds.minY
                scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            try await SystemPageHost.settle(host.window)
        }
        let control = try #require(button(id, in: host))
        try await SettingsButtonTestSupport.reveal(control, in: host.window)
        try await SettingsButtonTestSupport.click(control, in: host.window)
        try await SystemPageHost.settle(host.window)
    }
}
