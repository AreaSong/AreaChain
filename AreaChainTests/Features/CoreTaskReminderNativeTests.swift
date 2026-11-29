import AppKit
import ApplicationCore
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskReminderNativeTests {
    private let first = "2026-11-01T01:30:00-04:00"
    private let second = "2026-11-01T01:30:00-05:00"
    private let third = "2026-11-01T09:10:00Z"

    @Test(arguments: ["en", "zh-Hans"])
    func rangeUsesTheSameReminderFieldWhenTheSelectedOccurrenceIsSaved(language: String) async throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let tasks = CoreTaskSession(port: f.store, library: f.library, commandBuffer: f.session.commandBuffer)
        let records = try CoreRecordSession(port: f.store, library: f.library, commandBuffer: tasks.commandBuffer)
        let navigation = WorkspaceNavigation(boardSelection: BoardSelection())
        let workspace = CoreWorkspaceSession(tasks: tasks, records: records, objects: f.store, navigation: navigation, searchPort: f.store)
        func submitCommand(_ source: String) -> Bool { tasks.commandDraft = source; return tasks.submitCommand() }
        try #require(submitCommand("/task create Review --repeat daily --repeat-from 2026-03-02 --repeat-zone UTC --repeat-plan all-day"))
        try #require(submitCommand("/task list --plan-from 2026-03-02 --plan-through 2026-03-02 --zone UTC"))
        let reference = try #require(tasks.recurrence.range?.items.first?.reference)
        let host = try CoreTaskNativeHost(data: f, language: language, workspace: workspace); defer { host.close() }
        try await SystemPageHost.settle(host.window)
        try await revealRangeReminders(host)
        let editor = try await focusField(first, host: host)
        let field = try #require(host.fields.first { $0.placeholderString == first })
        editor.setMarkedText(third, selectedRange: .init(location: third.utf16.count, length: 0),
            replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try #require(editor.hasMarkedText())
        host.window.sendEvent(try host.returnEvent())
        #expect(try f.store.readTask(reference) == nil)
        editor.unmarkText()
        try await submit(third, placeholder: first, host: host)
        let stored = try f.store.readTask(reference)
        let saved = try #require(stored)
        #expect(saved.occurrence.state == .pending && saved.occurrence.facts.isEmpty)
        #expect(saved.occurrence.timing.reminders == [try CoreTaskTimingInput.instant(third)])
        #expect(host.fields.first { $0.placeholderString == first } === field)

        let later = try await focusField(first, host: host)
        later.insertText(first, replacementRange: .init(location: 0, length: later.string.utf16.count))
        try await SystemPageHost.settle(host.window)
        try #require(tasks.reminderDraft(for: reference).text == first)
        try #require(submitCommand("/task list --plan-from 2026-03-04 --plan-through 2026-03-04 --zone UTC"))
        try #require(tasks.detachedReminderDrafts == [reference])
        try #require(submitCommand("/task open Review"))
        let shared = try #require(tasks.activeSharedDraft)
        shared.title = "Keep the later shared title"
        try await SystemPageHost.settle(host.window)
        try await scrollWorkArea(host, toBottom: false)
        let kept = try host.strings(identifier: "core.task.reminders.detachedDrafts")
        let originalPlan = try #require(CoreTaskTimingDisplay.plan(saved.occurrence.timing.plan, locale: host.locale))
        #expect(kept.contains("Review") && kept.contains(first) && kept.contains(originalPlan))
        try await tap("core.task.reminders.detachedDiscard", host: host)
        #expect(tasks.detachedReminderDrafts.isEmpty && tasks.reminderDrafts[reference] == nil)
        #expect(tasks.activeSharedDraft === shared && shared.title == "Keep the later shared title" && shared.isDirty)
        #expect(try f.store.readTask(reference) == saved)
    }

    @Test(arguments: ["en", "zh-Hans"])
    func detailAddsRemovesOneDuplicateAndClearsSavedReminders(language: String) async throws {
        let f = try CoreTaskSessionFixture()
        defer { f.close() }
        let host = try CoreTaskNativeHost(data: f, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize)
        defer { host.close() }
        let command = language == "en" ? "/task create" : "/事项 新建"
        let firstTime = try CoreTaskTimingInput.instant(first), secondTime = try CoreTaskTimingInput.instant(second)
        let thirdTime = try CoreTaskTimingInput.instant(third)
        try await submit("\(command) \"Synthetic reminders\" --remind-at \(first) --remind-at \(second) --remind-at \(first)",
                         placeholder: L10n.string("core.tasks.search", locale: host.locale), host: host)
        let original = try f.store.readTarget(.name("Synthetic reminders"))
        #expect(original.occurrence.timing.reminders == [firstTime, secondTime, firstTime] && f.session.commandDraft.isEmpty)
        f.session.beginEditing(original)
        try await SystemPageHost.settle(host.window)
        try await tap("core.task.reminders.remove.2", host: host)
        let removed = try f.store.readTask(original.occurrence.reference)
        #expect(removed?.occurrence.timing.reminders == [firstTime, secondTime])
        let editingReminder = try await focusField(first, host: host)
        let beforeMarked = f.port.requests.count
        editingReminder.setMarkedText(third, selectedRange: .init(location: third.utf16.count, length: 0),
                                     replacementRange: .init(location: 0, length: editingReminder.string.utf16.count))
        try #require(editingReminder.hasMarkedText())
        host.window.sendEvent(try host.returnEvent())
        #expect(f.port.requests.count == beforeMarked)
        editingReminder.unmarkText()
        try await submit(third, placeholder: first, host: host)
        let added = try f.store.readTask(original.occurrence.reference)
        #expect(added?.occurrence.timing.reminders == [firstTime, secondTime, thirdTime])
        #expect(f.session.activeEditDraft?.reminderDraft.text.isEmpty == true)
        try await tap("core.task.reminders.clear", host: host)
        let cleared = try f.store.readTask(original.occurrence.reference)
        #expect(cleared?.occurrence.timing.reminders == [] && cleared?.document == original.document)
        #expect(f.session.messageKey == "core.task.reminders.saved")
    }

    private func submit(_ source: String, placeholder: String, host: CoreTaskNativeHost) async throws {
        let editor = try await focusField(placeholder, host: host)
        editor.insertText(source, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        host.window.sendEvent(try host.returnEvent())
        try await SystemPageHost.settle(host.window)
    }

    private func focusField(_ placeholder: String, host: CoreTaskNativeHost) async throws -> NSTextView {
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let field = try #require(host.fields.first { $0.placeholderString == placeholder })
        try #require(host.window.makeFirstResponder(field))
        return try #require(field.currentEditor() as? NSTextView)
    }

    private func tap(_ id: String, host: CoreTaskNativeHost) async throws {
        let button = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
        })
        try await SettingsButtonTestSupport.reveal(button, in: host.window)
        try await SettingsButtonTestSupport.click(button, in: host.window)
        try await SystemPageHost.settle(host.window)
    }

    private func revealRangeReminders(_ host: CoreTaskNativeHost) async throws {
        let id = "core.task.recurrence.reminders", title = L10n.string("core.task.reminders", locale: host.locale)
        func disclosure() -> NSObject? {
            SettingsButtonTestSupport.elements(host.window.contentView).first {
                SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id ||
                    SettingsButtonTestSupport.value($0, "accessibilityTitle") as? String == title
            }
        }
        if disclosure() == nil { try await scrollWorkArea(host, toBottom: true) }
        let control = try #require(disclosure())
        try await SettingsButtonTestSupport.reveal(control, in: host.window)
        let press = NSSelectorFromString("accessibilityPerformPress")
        if control.responds(to: press) { _ = control.perform(press) }
        else { try await SettingsButtonTestSupport.click(control, in: host.window) }
        try await SystemPageHost.settle(host.window)
    }

    private func scrollWorkArea(_ host: CoreTaskNativeHost, toBottom: Bool) async throws {
        for scroll in SettingsButtonTestSupport.elements(host.window.contentView).compactMap({ $0 as? NSScrollView }) {
            let frame = scroll.convert(scroll.bounds, to: nil)
            guard frame.width > WorkspaceLayout.sidebarWidth, let document = scroll.documentView else { continue }
            let maxY = max(document.bounds.minY, document.bounds.maxY - scroll.contentView.bounds.height)
            let y = document.isFlipped == toBottom ? maxY : document.bounds.minY
            scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        try await SystemPageHost.settle(host.window)
    }
}
