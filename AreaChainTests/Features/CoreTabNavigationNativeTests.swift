import AppKit
import ApplicationCore
import CoreContracts
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTabNavigationNativeTests {
    @Test func ordinarySidebarCanPrepareBeforeDisplayWithoutRebindingItsTicket() async throws {
        let fixture = try CoreSearchFocusNativeTests.FocusFixture(language: "en")
        defer { fixture.close() }
        fixture.host.show()
        let window = try #require(fixture.host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        let session = fixture.host.session
        let action = try #require(session.registry.action(for: CoreTabAction.actionID) as? CoreTabAction)
        window.orderOut(nil)
        let choice = try #require(action.sidebarChoice())
        try #require(!window.isVisible && action.capture() == nil && session.navigation.selectedTab != .searchGuide)
        choice(.searchGuide)
        #expect(session.navigation.selectedTab != .searchGuide)

        window.makeKeyAndOrderFront(nil)
        try await NativeSyntaxUI.prepareFocus(in: window)
        choice(.searchGuide)
        try #require(session.navigation.selectedTab == .searchGuide)
        choice(.settings)
        #expect(session.navigation.selectedTab == .searchGuide)
        let priorMount = try #require(action.sidebarChoice())
        try #require(fixture.host.window.closeWindow())
        fixture.host.show()
        let reopened = try #require(fixture.host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: reopened)
        let tab = session.navigation.selectedTab
        priorMount(tab == .searchGuide ? .settings : .searchGuide)
        #expect(session.navigation.selectedTab == tab)
        #expect(session.registry.action(for: CoreTabAction.actionID) !== action)
    }

    @Test(arguments: ["en", "zh-Hans"])
    func sidebarAndCommandsRetireActualOverlaysWithoutConsumingDrafts(language: String) async throws {
        let fixture = try CoreCalendarFixture()
        defer { fixture.close() }
        let workspace = fixture.workspace, tasks = workspace.tasks, search = try #require(workspace.search)
        try #require(fixture.command("/task create Retained"))
        try #require(fixture.command("/task open Retained"))
        let draft = try #require(tasks.activeSharedDraft)
        draft.title = "Uncommitted task draft"
        let record = workspace.records.creator
        record.title = "Uncommitted record title"
        try #require(fixture.command("/gantt month 2026-03-01 --zone UTC"))
        await tasks.gantt.work?.value
        let month = try #require(tasks.gantt.context)
        let english = language == "en"
        let host = try CoreTaskNativeHost(data: fixture.task, language: language, scheme: english ? .light : .dark,
            size: english ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)

        let query = ContentSearchQuery(library: workspace.library, text: "Retained", types: [.task])
        workspace.restoreSearchInput("Retained")
        await search.search(query, immediately: true)?.value
        try await SystemPageHost.settle(host.window)
        try #require(search.isPresented)
        try await click(.gantt, in: host.window)
        #expect(!search.isPresented && search.query == query && tasks.commandDraft == "Retained")
        #expect(workspace.navigation.selectedTab == .gantt && tasks.gantt.context == month)
        #expect(NativeSyntaxUI.identifiers(in: host.window).contains("core.gantt.page"))

        let task = try tasks.readTarget(.name("Retained"))
        try #require(workspace.open(.current(task.definition.reference.object), position: .object))
        try await SystemPageHost.settle(host.window)
        let action = try #require(workspace.registry.action(for: CoreTabAction.actionID) as? CoreTabAction)
        let prior = try #require(action.capture())
        let target = L10n.string(String.LocalizationValue(WorkspaceTab.gantt.coreTitleKeyName), locale: host.locale)
        try await enter((english ? "/go " : "/去页面 ") + "\"\(target)\"", host: host)
        #expect(!workspace.hasPreview && !search.isPresented && tasks.commandDraft.isEmpty)
        #expect(workspace.navigation.selectedTab == .gantt && tasks.gantt.context == month)
        #expect(NativeSyntaxUI.identifiers(in: host.window).contains("core.gantt.page"))
        #expect(!action.invoke(.today, source: prior).success && workspace.navigation.selectedTab == .gantt)
        #expect(draft.title == "Uncommitted task draft" && record.title == "Uncommitted record title")
        try await verifyPortAndPresentationABA(workspace, action: action, item: task, in: host.window)
    }

    @Test func ordinaryEmptySettingsUsesTheSameActionAndRetiresItsOldMount() async throws {
        let fixture = try CoreSearchFocusNativeTests.FocusFixture(language: "en")
        defer { fixture.close() }
        let session = fixture.host.session
        fixture.host.show()
        let window = try #require(fixture.host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let action = try #require(session.registry.action(for: CoreTabAction.actionID) as? CoreTabAction)
        #expect(session.availableWorkspaceTabs == [.settings, .searchGuide])
        let field = try fixture.field(in: window, key: "library.command")
        let contents = try fixture.libraryContents()
        try await fixture.enter("/go allItems", field: field, in: window)
        #expect(session.workspace == nil && session.commandBuffer.text == "/go allItems")
        _ = try NativeSyntaxUI.frame("syntax.workspace.sidebar.navigation.feedback", in: window)
        try await fixture.enter("/tab settings", field: field, in: window)
        #expect(session.navigation.selectedTab == .settings && session.commandBuffer.text.isEmpty)
        #expect(session.workspace == nil && session.work == nil)
        #expect(try fixture.libraryContents() == contents)
        let oldTicket = try #require(action.capture())
        try await fixture.enter("/library create", field: field, in: window)
        await session.work?.value
        try await SystemPageHost.settle(window)
        let current = try #require(session.registry.action(for: CoreTabAction.actionID) as? CoreTabAction)
        #expect(!current.invoke(.settings, source: oldTicket).success && session.navigation.selectedTab == .allItems)
        for page in session.availableWorkspaceTabs {
            let ticket = try #require(current.capture())
            #expect(current.invoke(page, source: ticket).success)
            #expect(session.navigation.selectedTab == page)
        }
        let settings = try #require(current.capture())
        try #require(current.invoke(.allItems, source: settings).success)
        fixture.host.showSettings()
        try await SystemPageHost.settle(window)
        #expect(session.navigation.selectedTab == .settings)
        #expect(NativeSyntaxUI.identifiers(in: window).contains("settings.preferences"))
    }

    @Test func sidebarRefusesUnsettledVisibleOutputAndShowsWhyBeforeRetrying() async throws {
        let fixture = try CoreResourceWorkspaceFixture()
        defer { fixture.close() }
        let asset = try await fixture.importFile(fixture.file("page.txt", Data("synthetic output".utf8)), name: "Visible source")
        var receipt: CoreResourceDeliveryReceipt?
        let effects = CoreResourceDeliveryEffects(changeCount: { 0 }, write: { _, _, payload in
            receipt = .init(destination: "synthetic.txt", byteCount: payload.byteCount, digest: payload.digest)
            throw CoreResourceDeliveryFailure.uncertain
        }, resolve: { _, _, _ in receipt })
        let delivery = CoreResourceDeliverySession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, effects: effects)
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources, resourceDelivery: delivery)
        workspace.startResourcePreview(.fixed(asset.content.reference))
        await workspace.resourcePreviewWork?.value
        let id = try delivery.begin(source: asset.content.reference, filename: "synthetic.txt")
        await delivery.work?.value
        try #require(delivery.items.first?.status == .uncertain && workspace.resourcePreview?.read != nil)
        workspace.restoreSearchInput("Later input")
        let host = try CoreTaskNativeHost(data: fixture.task, language: "en", workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let original = try #require(workspace.resourcePreview)
        try await click(.diary, in: host.window)
        let action = try #require(workspace.registry.action(for: CoreTabAction.actionID) as? CoreTabAction)
        #expect(action.feedback == "image.delivery.uncertain" && workspace.navigation.selectedTab == .attachments)
        #expect(workspace.resourcePreview?.id == original.id && workspace.tasks.commandDraft == "Later input")
        _ = try NativeSyntaxUI.frame("syntax.workspace.sidebar.navigation.feedback", in: host.window)
        try delivery.recover(id, retry: false)
        await delivery.work?.value
        try #require(delivery.items.first?.status == .delivered)
        try await click(.diary, in: host.window)
        #expect(action.feedback == nil && !workspace.hasPreview && workspace.navigation.selectedTab == .diary)
        #expect(workspace.tasks.commandDraft == "Later input")
    }

    @Test func visibleSavedTableOutputBlocksTheSourceEditorButNotARetainedDraftBehindSearch() async throws {
        let fixture = try CoreSearchFixture(); defer { fixture.close() }
        let record = try fixture.seedRecord("Visible table", body: "Original text", table: "Cell")
        let table = try #require(record.document.blocks.first {
            if case .table = $0.content { return true }
            return false
        })
        var releaseWrite = false
        defer { releaseWrite = true }
        var receipt: CoreResourceDeliveryReceipt?
        let effects = CoreResourceDeliveryEffects(changeCount: { 0 }, write: { _, target, payload in
            guard case .file(let name) = target else { throw CoreResourceDeliveryFailure.invalidInput }
            while !releaseWrite { try await Task.sleep(for: .milliseconds(5)) }
            receipt = .init(destination: name, byteCount: payload.byteCount, digest: payload.digest)
            throw CoreResourceDeliveryFailure.uncertain
        }, resolve: { _, _, _ in receipt })
        let delivery = CoreResourceDeliverySession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, effects: effects)
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), searchPort: fixture.port, resourceDelivery: delivery)
        try #require(workspace.records.open(record.metadata.reference.object))
        workspace.navigation.selectedTab = .diary
        let draft = try #require(workspace.records.activeDraft)
        try CoreDocumentOperations.apply(.insertText(.paragraph, text: "Retained local body", before: nil), to: draft.document)
        let retained = draft.document.document
        let host = try CoreTaskNativeHost(data: fixture.task, language: "en", workspace: workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        try #require(workspace.availableTabs.contains(.allItems) && workspace.availableTabs.contains(.diary))
        workspace.exportSavedTable(record.document, seen: table)
        let request = try #require(delivery.items.first)
        let work = try #require(delivery.work)
        try await click(.allItems, in: host.window)
        let action = try #require(workspace.registry.action(for: CoreTabAction.actionID) as? CoreTabAction)
        #expect(action.feedback == "image.delivery.uncertain" && workspace.navigation.selectedTab == .diary)
        _ = try NativeSyntaxUI.frame("syntax.workspace.sidebar.navigation.feedback", in: host.window)
        releaseWrite = true
        await work.value
        try #require(delivery.items.first?.status == .uncertain)
        try await click(.allItems, in: host.window)
        #expect(workspace.navigation.selectedTab == .diary && draft.document.document == retained)

        let search = try #require(workspace.search)
        await search.search("Visible table", localeIdentifier: "en", immediately: true)?.value
        try await SystemPageHost.settle(host.window)
        try #require(search.isPresented)
        try await click(.allItems, in: host.window)
        #expect(workspace.navigation.selectedTab == .allItems && !search.isPresented)
        #expect(delivery.items.first?.status == .uncertain && draft.document.document == retained)
        try await click(.diary, in: host.window)
        try delivery.recover(request.id, retry: false)
        await delivery.work?.value
        try #require(delivery.items.first?.status == .delivered)
        try await click(.allItems, in: host.window)
        #expect(workspace.navigation.selectedTab == .allItems && draft.document.document == retained && action.feedback == nil)
    }

    private func verifyPortAndPresentationABA(_ workspace: CoreWorkspaceSession, action: CoreTabAction,
                                              item: TaskAggregateSnapshot, in window: NSWindow) async throws {
        let tab = try #require(action.capture())
        workspace.navigation.revealTab(.today)
        workspace.navigation.revealTab(.gantt)
        #expect(!action.invoke(.today, source: tab).success)
        let port = try #require(action.capture())
        workspace.tasks.installReplacementPort(workspace.tasks.port)
        #expect(!action.invoke(.today, source: port).success)
        let target = ContentReference.current(item.definition.reference.object)
        try #require(workspace.open(target, position: .object))
        let first = try #require(action.capture())
        workspace.dismissPreview(returnToPreviousTab: false)
        try #require(workspace.open(target, position: .object))
        #expect(!action.invoke(.today, source: first).success && workspace.hasPreview)
        try await SystemPageHost.settle(window)
        let live = try #require(action.capture())
        let other = NSWindow(contentRect: .init(x: 40, y: 40, width: 260, height: 140),
            styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { SystemPageHost.release(other) }
        other.makeKeyAndOrderFront(nil)
        try await NativeSyntaxUI.prepareFocus(in: other)
        #expect(!action.invoke(.today, source: live).success && workspace.hasPreview)
    }

    private func click(_ tab: WorkspaceTab, in window: NSWindow) async throws {
        let view = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "workspace.sidebar.tab." + tab.rawValue
        })
        try await SettingsButtonTestSupport.reveal(view, in: window)
        try await SettingsButtonTestSupport.click(view, in: window)
    }

    private func enter(_ value: String, host: CoreTaskNativeHost) async throws {
        let label = L10n.string("content.search.currentList", locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == label })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(value, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        NSApp.postEvent(try PickerNativeTestSupport.key(code: 36, chars: "\r", in: host.window), atStart: false)
        try await SystemPageHost.settle(host.window)
    }
}
