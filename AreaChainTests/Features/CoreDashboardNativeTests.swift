import AppKit
import ApplicationCore
import CoreContracts
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreDashboardNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func statisticAndCompletionDateReachTheOriginalExecution(language: String) async throws {
        let fixture = try CoreCalendarFixture()
        defer { fixture.close() }
        let workspace = fixture.workspace, dashboard = workspace.dashboard
        let clock = try CoreTodayFixtureClock(); clock.attach(workspace.tasks.today)
        clock.now = try todayFixtureDate("2026-03-08T23:55:00Z")
        let reference = try seedDashboardCompletion(fixture)
        let bookmark = language == "en" ? try seedBookmark(in: fixture, now: clock.now) : nil
        try #require(fixture.command(language == "en" ? "/dashboard show --zone UTC" : "/总览 打开 --zone UTC"))
        await awaitDashboard(dashboard)
        let host = try CoreTaskNativeHost(data: fixture.task, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        await awaitDashboard(dashboard)
        try await SystemPageHost.settle(host.window)
        let noData = language == "en" ? "No applicable data" : "无适用数据"
        let displayed = try host.strings()
        #expect(displayed.contains(noData))
        try await click("core.dashboard.metric.today.processed", host: host)
        await awaitDashboard(dashboard)
        try await SystemPageHost.settle(host.window)
        let day = try CivilDate(year: 2026, month: 3, day: 8)
        #expect(dashboard.rows.isEmpty && dashboard.drill?.metric == .plan(.day(day), .processed))
        try await click("core.dashboard.drill.back", host: host)

        let action = language == "en" ? "/dashboard drill completion --day 2026-03-08" : "/总览 查看明细 completion --day 2026-03-08"
        try await submit(action, host: host)
        await awaitDashboard(dashboard)
        try await SystemPageHost.settle(host.window)
        #expect(dashboard.rows.map(\.identity) == [.execution(reference)])
        try await click("core.dashboard.drill.back", host: host)
        if language == "en" {
            try await revealCompletionGrid(in: host)
            try await click("core.dashboard.heatmap.2026-03-08", host: host)
            await awaitDashboard(dashboard)
            try await SystemPageHost.settle(host.window)
            #expect(dashboard.drill?.metric == .completion(day))
            #expect(dashboard.rows.map(\.identity) == [.execution(reference)])
        } else {
            try await submit(action, host: host)
            await awaitDashboard(dashboard)
            try await SystemPageHost.settle(host.window)
        }
        try await click("core.dashboard.row." + reference.occurrence.rawValue.uuidString, host: host)
        #expect(workspace.tasks.activeEditDraft?.baseline.occurrence.reference == reference)
        try await click("core.dashboard.detail.back", host: host)
        await awaitDashboard(dashboard)
        try await SystemPageHost.settle(host.window)
        #expect(workspace.navigation.selectedTab == .dashboard)
        #expect(dashboard.rows.map(\.identity) == [.execution(reference)])
        if let bookmark { try await verifyBookmark(bookmark, in: workspace, host: host) }
    }

    @Test(arguments: ["en", "zh-Hans"])
    func distributionCardOpensUnscheduledExecutionAndReturns(language: String) async throws {
        let fixture = try CoreCalendarFixture()
        defer { fixture.close() }
        let workspace = fixture.workspace, dashboard = workspace.dashboard
        let clock = try CoreTodayFixtureClock(); clock.attach(workspace.tasks.today)
        try #require(fixture.command("/task create \"Unscheduled original\""))
        let target = try workspace.tasks.readTarget(.name("Unscheduled original"))
        try #require(fixture.command("/dashboard show --zone UTC"))
        await awaitDashboard(dashboard)
        let host = try CoreTaskNativeHost(data: fixture.task, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        await awaitDashboard(dashboard)
        try await SystemPageHost.settle(host.window)
        let identifier = "core.dashboard.metric.distribution.open"
        try await revealDistribution(identifier, in: host)
        try await click(identifier, host: host)
        await awaitDashboard(dashboard)
        try await SystemPageHost.settle(host.window)
        #expect(dashboard.drill?.metric == .distribution(.priority(nil)))
        #expect(dashboard.rows.map(\.identity) == [.execution(target.occurrence.reference)])
        try await click("core.dashboard.row." + target.occurrence.reference.occurrence.rawValue.uuidString, host: host)
        #expect(workspace.tasks.activeEditDraft?.baseline.occurrence.reference == target.occurrence.reference)
        try await click("core.dashboard.detail.back", host: host)
        await awaitDashboard(dashboard)
        #expect(dashboard.drill?.metric == .distribution(.priority(nil)))
    }

    private func revealDistribution(_ id: String, in host: CoreTaskNativeHost) async throws {
        for _ in 0..<5 {
            let nodes = SettingsButtonTestSupport.elements(host.window.contentView)
            if nodes.contains(where: { SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id }) { return }
            let scroll = try #require(nodes.compactMap { $0 as? NSScrollView }.filter {
                ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height
            }.max { $0.bounds.width < $1.bounds.width })
            let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                wheel1: -210, wheel2: 0, wheel3: 0))
            scroll.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
            try await SystemPageHost.settle(host.window)
        }
    }

    private func seedBookmark(in fixture: CoreCalendarFixture, now: Date) throws -> ObjectRef {
        let time = try Instant(now), object = ObjectRef(library: fixture.task.library, object: .fresh())
        let bookmark = try BookmarkSnapshot(reference: .init(object: object, revision: .fresh()), url: "https://example.test/native",
            title: "Native recent bookmark", notes: "", createdAt: time, modifiedAt: time)
        guard case .committed = try fixture.task.store.commitBookmark(.init(reference: fixture.task.request(), mutation: .create(bookmark))) else {
            throw TaskPersistenceError.unavailable
        }
        return object
    }

    private func verifyBookmark(_ bookmark: ObjectRef, in workspace: CoreWorkspaceSession, host: CoreTaskNativeHost) async throws {
        try await submit("/dashboard drill bookmark", host: host)
        await awaitDashboard(workspace.dashboard)
        try await SystemPageHost.settle(host.window)
        try await click("core.dashboard.row." + bookmark.object.rawValue.uuidString, host: host)
        #expect(workspace.navigation.selectedTab == .bookmarks)
        #expect(workspace.bookmarks?.editing == bookmark)
        try await click("core.dashboard.detail.back", host: host)
        await awaitDashboard(workspace.dashboard)
        #expect(workspace.dashboard.drill?.metric == .recent(.bookmark))
        #expect(workspace.dashboard.rows.map(\.identity) == [.object(bookmark)])
    }

    private func revealCompletionGrid(in host: CoreTaskNativeHost) async throws {
        let nodes = SettingsButtonTestSupport.elements(host.window.contentView)
        if nodes.contains(where: { SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String ==
            "core.dashboard.heatmap.2026-03-08" }) { return }
        let scroll = try #require(nodes.compactMap { $0 as? NSScrollView }.filter {
            ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height
        }.max { $0.bounds.width < $1.bounds.width })
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
            wheel1: -220, wheel2: 0, wheel3: 0))
        scroll.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        try await SystemPageHost.settle(host.window)
    }

    private func click(_ identifier: String, host: CoreTaskNativeHost) async throws {
        let elements = SettingsButtonTestSupport.elements(host.window.contentView)
        let ids = elements.compactMap { SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String }
        let found = elements.first { SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == identifier }
        let node = try #require(found, "Native dashboard element \(identifier); visible dashboard IDs: \(ids.filter { $0.hasPrefix("core.dashboard") })")
        try await SettingsButtonTestSupport.reveal(node, in: host.window)
        try await SettingsButtonTestSupport.click(node, in: host.window)
        try await SystemPageHost.settle(host.window)
    }

    private func submit(_ command: String, host: CoreTaskNativeHost) async throws {
        let label = L10n.string("content.search.currentList", locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == label })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(command, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        NSApp.postEvent(try PickerNativeTestSupport.key(code: 36, chars: "\r", in: host.window), atStart: false)
        try await SystemPageHost.settle(host.window)
    }
}
