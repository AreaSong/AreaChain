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
}
