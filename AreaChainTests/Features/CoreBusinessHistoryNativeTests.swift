import AppKit
import Domain
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreBusinessHistoryNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func ordinaryParentAssignmentAndWindowKeysRestoreOnlyTheRelationship(language: String) async throws {
        let f = try CoreTaskSessionFixture(directStore: true)
        defer { f.close() }
        let workspace = try CoreWorkspaceAssembly(tasks: f.session, recordPort: f.store, objects: f.store, search: f.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        workspace.navigation.selectedTab = .allItems
        let parent = try f.seed("Native history parent"), child = try f.seed("Native history child")
        let tasks = workspace.tasks
        tasks.commandDraft = #"/task complete "Native history child""#
        try #require(tasks.submitCommand())
        let completed = try #require(try f.store.readTask(child.occurrence.reference))
        try #require(completed.occurrence.effectiveState.completion != nil)
        tasks.commandDraft = #"/task parent "Native history child" --parent "Native history parent""#
        try #require(tasks.submitCommand())
        tasks.beginEditing(completed)
        let draft = try #require(tasks.activeEditDraft)
        draft.body = "Unsubmitted native body"
        let size = language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize
        let window = WorkspacePanelWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        let host = try CoreTaskNativeHost(data: f, language: language, scheme: language == "en" ? .light : .dark,
            size: size, workspace: workspace, suppliedWindow: window)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        #expect(try host.strings(identifier: "core.task.parent.details").contains(parent.definition.title))
        let displayed = try #require(tasks.taskParents.relations?.assignment)
        let ticket = tasks.taskParents.ticket(for: displayed, session: tasks)
        let history = try #require(workspace.businessHistory)
        try #require(window.makeFirstResponder(nil))
        window.sendEvent(try shortcut(in: window, redo: false))
        await history.work?.value
        try await SystemPageHost.settle(window)
        #expect(tasks.taskParents.relations?.assignment.parent == nil)
        #expect(try host.strings(identifier: "core.task.parent.details").contains(L10n.string("core.task.parent.none", locale: host.locale)))
        tasks.taskParents.open(parent.definition.reference.object, from: ticket, session: tasks)
        #expect(tasks.activeEditDraft === draft && tasks.taskParents.relations?.assignment.parent == nil)
        #expect(window.performKeyEquivalent(with: try shortcut(in: window, redo: true)))
        await history.work?.value
        try await SystemPageHost.settle(window)
        #expect(tasks.taskParents.relations?.assignment.parent == parent.definition.reference.object)
        #expect(try host.strings(identifier: "core.task.parent.details").contains(parent.definition.title))
        #expect(tasks.activeEditDraft === draft && draft.body == "Unsubmitted native body")
        #expect(try f.store.readTask(child.occurrence.reference) == completed)
    }

    @Test(arguments: ["en", "zh-Hans"])
    func groupButtonAndTypedHistoryRestoreOnlyTheOriginalGroupAfterAMove(language: String) async throws {
        let f = try CoreTaskSessionFixture(directStore: true)
        defer { f.close() }
        let workspace = try CoreWorkspaceAssembly(tasks: f.session, recordPort: f.store, objects: f.store, search: f.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        workspace.navigation.selectedTab = .allItems
        let root = try f.seed("Root"), child = try f.seed("Group member marker"), other = try f.seed("Other parent")
        let tasks = workspace.tasks
        tasks.commandDraft = #"/task parent "Group member marker" --parent "Root""#
        try #require(tasks.submitCommand())
        tasks.beginEditing(root)
        let before = try #require(tasks.taskParents.relations?.assignment)
        let host = try CoreTaskNativeHost(data: f, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let button = try SettingsButtonTestSupport.button("core.task.complete-group", locale: language, in: host.window, unique: true)
        try await SettingsButtonTestSupport.reveal(button, in: host.window)
        try await SettingsButtonTestSupport.click(button, in: host.window)
        await tasks.taskGroup.work?.value
        let done = try #require(try f.store.readTask(child.occurrence.reference))
        #expect(done.occurrence.state == .completed)
        let history = try #require(workspace.businessHistory)

        try await submitInSearch(#"/task parent "Group member marker" --parent "Other parent""#, host: host)
        let movedDisplay = try host.strings(identifier: "core.task.parent.details")
        #expect(!movedDisplay.contains(child.definition.title))
        try await submitInSearch("/undo", host: host)
        await history.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(try host.strings(identifier: "core.task.parent.details").contains(child.definition.title))
        #expect(tasks.taskParents.relations?.assignment.revision != before.revision)
        #expect(try f.store.readTask(child.occurrence.reference) == done)

        try await submitInSearch("/undo", host: host)
        await history.work?.value
        #expect(try f.store.readTask(root.occurrence.reference)?.occurrence.state == .pending)
        #expect(try f.store.readTask(child.occurrence.reference)?.occurrence.state == .pending)
        #expect(try f.store.readTask(other.occurrence.reference) == other)
        try await submitInSearch("/redo", host: host)
        await history.work?.value
        #expect(try f.store.readTask(child.occurrence.reference)?.occurrence.effectiveState == done.occurrence.effectiveState)
        #expect(try f.store.readTask(other.occurrence.reference) == other)
    }

    private func submitInSearch(_ command: String, host: CoreTaskNativeHost) async throws {
        let field = try await focus(host)
        let editor = try #require(field.currentEditor() as? NSTextView)
        enter(command, in: editor)
        host.window.sendEvent(try host.returnEvent())
        try await SystemPageHost.settle(host.window)
    }

    @Test(arguments: ["en", "zh-Hans"])
    func recordPageSaveAndWorkspaceKeysRestoreTheCompleteMetadataEdit(language: String) async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedRecord("Original record", body: "Body preserved")
        try #require(f.command(#"/record open "Original record""#))
        let size = language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize
        let window = WorkspacePanelWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: language == "en" ? .light : .dark,
            size: size, workspace: f.workspace, suppliedWindow: window)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        try writeRecordField("records.title.optional", text: "Edited record", using: host)
        try writeRecordField("records.day", text: "2001-02-03", using: host)
        window.sendEvent(try host.returnEvent())
        try await SystemPageHost.settle(window)
        let object = item.metadata.reference.object
        let edited = try f.task.store.readRecord(object)
        #expect(edited?.metadata.title == "Edited record" && edited?.metadata.day.year == 2001 && edited?.document == item.document)
        let history = try #require(f.workspace.businessHistory)
        try #require(window.makeFirstResponder(nil))
        window.sendEvent(try shortcut(in: window, redo: false))
        await history.work?.value
        let restored = try f.task.store.readRecord(object)
        #expect(restored?.metadata.title == item.metadata.title && restored?.metadata.day == item.metadata.day && restored?.document == item.document)
        #expect(f.records.activeDraft?.baseline == restored)
        let redo = try shortcut(in: window, redo: true)
        #expect(window.performKeyEquivalent(with: redo))
        await history.work?.value
        let redone = try f.task.store.readRecord(object)
        #expect(redone?.metadata.title == "Edited record" && redone?.metadata.day.year == 2001 && redone?.document == item.document)
        #expect(history.snapshot?.events.map(\.kind) == [.redo, .undo, .recordEdit, .record])
    }

    private func writeRecordField(_ key: String.LocalizationValue, text: String, using host: CoreTaskNativeHost) throws {
        let label = L10n.string(key, locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == label })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        enter(text, in: editor)
    }

    @Test(arguments: ["en", "zh-Hans"])
    func itemButtonAndWorkspaceKeysUseTheSameExecutionHistory(language: String) async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedTask("History item")
        try f.task.session.refresh()
        let size = language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize
        let window = WorkspacePanelWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: language == "en" ? .light : .dark,
            size: size, workspace: f.workspace, suppliedWindow: window)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let label = L10n.string("core.task.complete", locale: host.locale)
        let button = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityLabel") as? String == label
        })
        try await SettingsButtonTestSupport.reveal(button, in: window)
        try await SettingsButtonTestSupport.click(button, in: window)
        let completed = try f.task.store.readTask(item.occurrence.reference)
        #expect(completed?.occurrence.state == .completed)
        let history = try #require(f.workspace.businessHistory)
        try #require(window.makeFirstResponder(nil))
        window.sendEvent(try shortcut(in: window, redo: false))
        await history.work?.value
        let undone = try f.task.store.readTask(item.occurrence.reference)
        #expect(undone?.occurrence.state == .pending)
        let redo = try shortcut(in: window, redo: true)
        #expect(window.performKeyEquivalent(with: redo))
        await history.work?.value
        let redone = try f.task.store.readTask(item.occurrence.reference)
        #expect(redone?.occurrence.effectiveState == completed?.occurrence.effectiveState)
        #expect(history.snapshot?.events.map(\.kind) == [.redo, .undo, .taskState, .task])
    }

    @Test(arguments: ["en", "zh-Hans"])
    func nativeCommandsUseBusinessHistoryAndCommandZKeepsTextUndo(language: String) async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let object = try await f.create("Before")
        try await f.command("/collection rename Before --title After")
        let size = language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize
        let window = WorkspacePanelWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        let host = try CoreTaskNativeHost(data: f.base.task, language: language, scheme: language == "en" ? .light : .dark,
            size: size, workspace: f.workspace, suppliedWindow: window)
        defer { host.close() }
        let history = try #require(f.workspace.businessHistory)
        let field = try await focus(host)
        let initially = try #require(field.currentEditor() as? NSTextView)
        enter(language == "en" ? "/history --limit 2" : "/历史 --limit 2", in: initially)
        host.window.sendEvent(try host.returnEvent())
        await history.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(history.isPresented && history.snapshot?.events.map(\.title).contains("After") == true)
        #expect(NativeSyntaxUI.identifiers(in: window).contains("core.history.panel"))
        history.isPresented = false
        try await verifyTextUndo(host)
        let afterTextUndo = try f.base.task.store.readCollection(object)
        #expect(afterTextUndo?.title == "After" && history.snapshot?.total == 2)
        try #require(window.makeFirstResponder(nil))
        window.sendEvent(try shortcut(in: window, redo: false))
        await history.work?.value
        let afterBusinessUndo = try f.base.task.store.readCollection(object)
        #expect(afterBusinessUndo?.title == "Before" && history.messageKey == "core.history.undone")
        let redo = try shortcut(in: window, redo: true)
        #expect(window.performKeyEquivalent(with: redo))
        await history.work?.value
        let afterBusinessRedo = try f.base.task.store.readCollection(object)
        #expect(afterBusinessRedo?.title == "After" && history.messageKey == "core.history.redone" && history.snapshot?.total == 4)
        let detached = try #require(window.businessHistoryKeys)
        window.contentView = NSView(frame: .zero)
        let staleKey = try shortcut(in: window, redo: false)
        #expect(!detached.perform(staleKey))
        #expect(history.work == nil)
    }

    @Test(arguments: ["en", "zh-Hans"])
    func nativeScheduleCommandUndoRedoAndHistoryShareTheOpenedDetail(language: String) async throws {
        let f = try CoreSearchFixture()
        defer { f.close() }
        let fields = "--plan-start 2026-11-01T01:15:00-04:00 --plan-end 2026-11-01T01:15:00-05:00 --plan-zone America/New_York"
        try #require(f.command("/task create \"Schedule history\" \(fields) --deadline-date 2026-11-02 --deadline-zone Asia/Shanghai"))
        let item = try f.task.store.readTarget(.name("Schedule history"))
        f.task.session.beginEditing(item)
        let isChinese = language == "zh-Hans"
        let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: isChinese ? .dark : .light,
            size: isChinese ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize, workspace: f.workspace)
        defer { host.close() }
        let history = try #require(f.workspace.businessHistory)
        let operation = isChinese ? "/事项 改期" : "/task schedule"
        try await sendHistoryCommand(operation + " @current --clear-plan", host: host, history: history)
        let changed = try f.task.store.readTarget(.name("Schedule history"))
        #expect(changed.occurrence.timing.plan == .unscheduled && changed.occurrence.timing.deadline == item.occurrence.timing.deadline)
        #expect(detailText("core.task.detail.plan", host: host).contains(isChinese ? "未安排计划" : "No plan"))
        try await sendHistoryCommand(isChinese ? "/撤销" : "/undo", host: host, history: history)
        #expect(f.task.session.activeEditDraft?.baseline.occurrence.timing == item.occurrence.timing)
        #expect(detailText("core.task.detail.plan", host: host).contains("America/New_York"))
        #expect(history.messageKey == "core.history.undone")
        try await sendHistoryCommand(isChinese ? "/重做" : "/redo", host: host, history: history)
        #expect(f.task.session.activeEditDraft?.baseline.occurrence.timing == changed.occurrence.timing)
        #expect(history.messageKey == "core.history.redone")
        try await sendHistoryCommand("/history --limit 1", host: host, history: history)
        #expect(history.isPresented)
        let visible = try #require(history.visibleEvents(locale: host.locale).first)
        #expect(visible.kind == .redo && visible.previousSchedule == item.occurrence.timing.schedule)
        #expect(visible.schedule == changed.occurrence.timing.schedule)
        #expect(detailText("core.history.schedule.before", host: host).contains("America/New_York"))
        #expect(detailText("core.history.schedule.after", host: host).contains(isChinese ? "未安排计划" : "No plan"))
    }

    private func sendHistoryCommand(_ source: String, host: CoreTaskNativeHost, history: CoreBusinessHistorySession) async throws {
        let field = try await focus(host)
        let editor = try #require(field.currentEditor() as? NSTextView)
        enter(source, in: editor)
        host.window.sendEvent(try host.returnEvent())
        await history.work?.value
        try await SystemPageHost.settle(host.window)
    }

    private func detailText(_ id: String, host: CoreTaskNativeHost) -> String {
        let nodes = SettingsButtonTestSupport.elements(host.window.contentView)
        guard let node = nodes.first(where: { SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id }) else {
            Issue.record("Missing accessibility element \(id): \(NativeSyntaxUI.identifiers(in: host.window))")
            return ""
        }
        return ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"]
            .compactMap { SettingsButtonTestSupport.value(node, $0) as? String }.joined(separator: " ")
    }

    private func verifyTextUndo(_ host: CoreTaskNativeHost) async throws {
        let textField = try await focus(host)
        let editor = try #require(textField.currentEditor() as? NSTextView)
        editor.breakUndoCoalescing()
        enter("text-only edit", in: editor)
        try await SystemPageHost.settle(host.window)
        try #require(editor.undoManager?.canUndo == true)
        host.window.sendEvent(try shortcut(in: host.window, redo: false))
        try await SystemPageHost.settle(host.window)
        #expect(editor.string != "text-only edit")
        host.window.sendEvent(try shortcut(in: host.window, redo: true))
        try await SystemPageHost.settle(host.window)
        #expect(editor.string == "text-only edit")
        editor.undoManager?.removeAllActions()
        host.window.sendEvent(try shortcut(in: host.window, redo: false))
        try await SystemPageHost.settle(host.window)
        #expect(editor.string == "text-only edit")
    }

    private func shortcut(in window: NSWindow, redo: Bool) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: redo ? [.command, .shift] : .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: redo ? "Z" : "z", charactersIgnoringModifiers: redo ? "Z" : "z", isARepeat: false, keyCode: 6))
    }

    private func focus(_ host: CoreTaskNativeHost) async throws -> DaybookAppKitTextField {
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let field = try #require(host.fields.first { $0.placeholderString == L10n.string("content.search.currentList", locale: host.locale) })
        try #require(host.window.makeFirstResponder(field))
        return field
    }

    private func enter(_ text: String, in editor: NSTextView) {
        editor.insertText(text, replacementRange: .init(location: 0, length: editor.string.utf16.count))
    }
}
