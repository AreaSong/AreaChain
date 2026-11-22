import AppKit
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTaskTimingNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func nativeListShowsDifferentPlanAndDeadlineLinesWithOffsetsAcrossDST(language: String) async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), host = fixture.makeSession(withSource: false)
        _ = try await CoreTaskTimingTests.open(host, create: true)
        let fields = "--plan-start 2026-11-01T01:15:00-04:00 --plan-end 2026-11-01T01:15:00-05:00 --plan-zone America/New_York"
        #expect(OrdinaryLibraryWorkspaceFixture.submit(
            "/task create --title \"Fold plan\" \(fields) --deadline-date 2026-11-02 --deadline-zone Asia/Shanghai", in: host))
        let isChinese = language == "zh-Hans"
        let size = isChinese ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
        let prefs = AppPreferences(defaults: try #require(UserDefaults(suiteName: "CoreTaskTimingNative." + UUID().uuidString)))
        let window = SystemPageHost.window(OrdinaryLibraryWorkspaceRoot(session: host), container: try AppStartup.memoryContainer(),
            scheme: isChinese ? .dark : .light, locale: language, size: size, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await SystemPageHost.settle(window)
        let plan = try node("core.task.plan", in: window), deadline = try node("core.task.deadline", in: window)
        let planText = text(plan), deadlineText = text(deadline)
        #expect(planText.contains(isChinese ? "计划" : "Plan"))
        #expect(planText.contains("-04:00") && planText.contains("-05:00") && planText.contains("America/New_York"))
        #expect(deadlineText.contains(isChinese ? "截止" : "Deadline"))
        #expect(deadlineText.contains("2026-11-02") && deadlineText.contains("Asia/Shanghai"))
        try SettingsButtonTestSupport.assertBounds([plan, deadline], in: window)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host))
    }

    private func node(_ id: String, in window: NSWindow) throws -> NSObject {
        try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
        })
    }

    private func text(_ node: NSObject) -> String {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"]
            .compactMap { SettingsButtonTestSupport.value(node, $0) as? String }.joined(separator: " ")
    }
}
