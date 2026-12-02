import AppKit
import ApplicationCore
import CoreContracts
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreQuadrantNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func nativeMenuKeyboardAndReturnUseOriginalTaskActions(language: String) async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        let rows = try await seedQuadrants(f), workspace = f.workspace
        let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let lane = workspace.tasks.quadrant
        let first = try #require(rows.first)
        try await filterQuadrant(host, language: language, lane: lane)
        let menuButton = try rowMenu(in: .rest, host: host)
        let menu = try await MenuButtonTestSupport.openAndEscape(menuButton, in: host.window)
        try MenuButtonTestSupport.dispatch(L10n.string("quadrant.u", locale: host.locale), in: menu)
        try await waitForPriority(.urgent, object: first.reference.task, in: f, showsExecution: false)
        #expect(lane.isComplete && lane.rows.isEmpty && lane.range?.filter.priority == .p4)
        let clear = try SettingsButtonTestSupport.button("core.task.filter.clear", locale: language, in: host.window, unique: true)
        try await SettingsButtonTestSupport.reveal(clear, in: host.window)
        try await SettingsButtonTestSupport.click(clear, in: host.window)
        await lane.work?.value
        #expect(lane.rows.contains { $0.reference == first.reference && $0.quadrantSlot == .urgent })
        try #require(f.command("/undo")); await workspace.businessHistory?.work?.value
        try await waitForPriority(.unmarked, object: first.reference.task, in: f)
        try #require(f.command("/redo")); await workspace.businessHistory?.work?.value
        try await waitForPriority(.urgent, object: first.reference.task, in: f)
        for row in rows {
            let execution = try f.task.store.readTask(row.reference)
            #expect(execution == nil)
        }

        try #require(host.window.makeFirstResponder(nil))
        try #require(!(host.window.firstResponder is NSTextView))
        try await postKey(125, chars: "\u{f72d}", in: host.window)
        #expect(lane.occurrence == nil)
        try await firstDown(in: host.window, lane: lane)
        try await postKey(125, chars: "\u{f701}", in: host.window)
        let completedRef = try #require(lane.occurrence)
        #expect(completedRef.task == first.reference.task)
        try await checkEditableTextKeepsItsKeys(in: host, workspace: workspace, selected: completedRef)
        let stillDerived = try f.task.store.readTask(completedRef)
        #expect(stillDerived == nil)
        try #require(host.window.makeFirstResponder(nil))
        try await postKey(49, chars: " ", in: host.window)
        await lane.work?.value
        let completed = try f.task.store.readTask(completedRef)
        #expect(completed?.occurrence.state == .completed)
        let other = try #require(rows.first { $0.reference != completedRef })
        let beforeOpen = try f.task.store.readTask(other.reference)
        #expect(beforeOpen == nil)
        try await postKey(125, chars: "\u{f701}", in: host.window)
        try await postKey(125, chars: "\u{f701}", in: host.window)
        try await postKey(36, chars: "\r", in: host.window)
        #expect(workspace.currentQuadrantReturn?.occurrence == other.reference && workspace.navigation.selectedTab == .allItems)
        let back = try node("core.quadrant.back", in: host.window)
        try await SettingsButtonTestSupport.reveal(back, in: host.window)
        try await SettingsButtonTestSupport.click(back, in: host.window)
        await lane.work?.value
        #expect(workspace.navigation.selectedTab == .quadrant && lane.occurrence == other.reference)
        let afterBack = try f.task.store.readTask(other.reference)
        #expect(afterBack == nil)
    }

    private func filterQuadrant(_ host: CoreTaskNativeHost, language: String, lane: CorePlanBrowseSession) async throws {
        let placeholder = L10n.string("content.search.currentList", locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == placeholder })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        let source = language == "en" ? "/task filter --priority p4" : "/事项 筛选 --priority p4"
        editor.insertText(source, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await postKey(36, chars: "\r", in: host.window)
        await lane.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(lane.rows.map(\.definition.title) == ["Repeat", "Repeat"])
        #expect(lane.range?.filter.priority == .p4)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["AREACHAIN_CORE_QUADRANT_DRAG_QA"] == "1"))
    func realDragMovesTheOriginalDefinitionIntoTheRenderedQuadrant() async throws {
        let f = try CoreCalendarFixture(); defer { f.close() }
        let rows = try await seedQuadrants(f), workspace = f.workspace
        let host = try CoreTaskNativeHost(data: f.task, language: "en", workspace: workspace)
        defer { host.close() }
        host.window.title = "Core Quadrant Drag QA"
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let first = try #require(rows.first)
        let launch = try writeNativeDragRequest(to: .importantUrgent, in: host.window)
        defer { try? FileManager.default.removeItem(at: launch.file) }
        var sawSource = false, sawClaim = false, reached = false
        for _ in 0..<1200 {
            if workspace.tasks.quadrantDrag != nil { sawSource = true }
            if workspace.tasks.quadrantDrag?.claim != nil { sawClaim = true }
            let stored = try f.task.store.readTaskDefinitionContent(.definition(first.reference.task))
            if stored.definition.priority == .importantAndUrgent { reached = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let operation = launch.grip.lastOperation.map { String($0.rawValue) } ?? "pending"
        try #require(sawSource && reached, "AppKit drag must reach the target. Observed claim: \(sawClaim), source end: \(operation)")
        await workspace.tasks.quadrant.work?.value
        let actual = workspace.tasks.quadrant.dayRows().scheduled.filter { $0.reference.task == first.reference.task }
        #expect(actual.count == rows.count && actual.allSatisfy { $0.quadrantSlot == .importantUrgent })
        let history = try f.task.store.readBusinessHistory()
        #expect(history.events.filter { $0.priority == .importantAndUrgent }.count == 1)
        for row in rows {
            let execution = try f.task.store.readTask(row.reference)
            #expect(execution == nil)
        }
    }

    private func writeNativeDragRequest(to slot: QuadrantSlot, in window: NSWindow) throws -> (file: URL, grip: CoreQuadrantDragHandle.Grip) {
        try #require(window.isKeyWindow)
        let rest = try SettingsButtonTestSupport.frame(node("quadrant.cell.\(QuadrantSlot.rest.rawValue)", in: window), in: window)
        let source = try #require(ScrollNativeEvidence.views(window).compactMap { $0 as? CoreQuadrantDragHandle.Grip }
            .first { grip in
                let center = grip.convert(CGPoint(x: grip.bounds.midX, y: grip.bounds.midY), to: nil)
                return !grip.isHiddenOrHasHiddenAncestor && rest.contains(center)
            })
        let start = window.convertPoint(toScreen: source.convert(NSPoint(x: source.bounds.midX, y: source.bounds.midY), to: nil))
        let rect = try SettingsButtonTestSupport.frame(node("quadrant.cell.\(slot.rawValue)", in: window), in: window)
        let target = window.convertPoint(toScreen: CGPoint(x: rect.midX, y: rect.midY))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("AreaChainCoreQuadrantDragQA.json")
        let request: [String: Any] = ["pid": ProcessInfo.processInfo.processIdentifier, "window": window.windowNumber,
            "bundle": Bundle.main.bundleIdentifier ?? "", "title": window.title,
            "source": [start.x, start.y], "target": [target.x, target.y], "scale": window.backingScaleFactor,
            "frame": [window.frame.minX, window.frame.minY, window.frame.width, window.frame.height]]
        let payload = try JSONSerialization.data(withJSONObject: request)
        try payload.write(to: file, options: .atomic)
        return (file, source)
    }

    private func waitForPriority(_ expected: TaskPriority, object: ObjectRef, in fixture: CoreCalendarFixture,
                                 showsExecution: Bool = true) async throws {
        for _ in 0..<250 {
            let value = try fixture.task.store.readTaskDefinitionContent(.definition(object))
            let lane = fixture.workspace.tasks.quadrant
            let visible = lane.dayRows().scheduled.filter { $0.reference.task == object }
            let presentationMatches = showsExecution ? !visible.isEmpty && visible.allSatisfy { $0.definition.priority == expected }
                : visible.isEmpty
            if value.definition.priority == expected, lane.isComplete, presentationMatches { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Target priority not reached: \(expected.rawValue)")
        throw CoreSearchFixtureError.timeout
    }

    private func rowMenu(in slot: QuadrantSlot, host: CoreTaskNativeHost) throws -> NSObject {
        let cell = try node("quadrant.cell.\(slot.rawValue)", in: host.window)
        let bounds = try SettingsButtonTestSupport.frame(cell, in: host.window)
        let items = SettingsButtonTestSupport.elements(host.window.contentView).filter {
            guard SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "core.quadrant.move-row",
                  let frame = try? SettingsButtonTestSupport.frame($0, in: host.window) else { return false }
            return bounds.contains(.init(x: frame.midX, y: frame.midY))
        }
        return try #require(items.first)
    }

    private func checkEditableTextKeepsItsKeys(in host: CoreTaskNativeHost, workspace: CoreWorkspaceSession,
                                              selected: OccurrenceRef) async throws {
        let label = L10n.string("content.search.currentList", locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == label })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView), command = "/quadrant today"
        editor.insertText(command, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        editor.setSelectedRange(.init(location: 2, length: 0))
        try await postKey(124, chars: "\u{f703}", in: host.window)
        #expect(editor.selectedRange().location == 3 && workspace.tasks.commandDraft == command)
        editor.setSelectedRange(.init(location: editor.string.utf16.count, length: 0))
        try await postKey(49, chars: " ", in: host.window)
        #expect(workspace.tasks.commandDraft == command + " ")
        try await postKey(125, chars: "\u{f701}", in: host.window)
        #expect(workspace.tasks.quadrant.occurrence == selected)
        editor.insertText("", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
    }

    private func node(_ identifier: String, in window: NSWindow) throws -> NSObject {
        try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == identifier
        }, "Native quadrant element \(identifier)")
    }

    private func postKey(_ code: UInt16, chars: String = "", in window: NSWindow) async throws {
        NSApp.postEvent(try PickerNativeTestSupport.key(code: code, chars: chars, in: window), atStart: false)
        try await SystemPageHost.settle(window)
    }

    private func firstDown(in window: NSWindow, lane: CorePlanBrowseSession) async throws {
        var observed = "not observed"
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 125 {
                observed = "window \(event.windowNumber), flags \(event.modifierFlags.rawValue)"
            }
            return event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        try await postKey(125, chars: "\u{f701}", in: window)
        try #require(lane.occurrence != nil,
            "Native down arrow must focus a card in window \(window.windowNumber); event \(observed); rows \(lane.rows.count)")
    }
}
