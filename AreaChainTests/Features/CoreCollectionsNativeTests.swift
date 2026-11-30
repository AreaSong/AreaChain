import AppKit
import ApplicationCore
import CoreContracts
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreCollectionsNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func selectedCollectionShowsDirectChildAndColdRecycledHistory(language: String, scheme: ColorScheme) async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let collections = installCollectionHierarchy(f)
        let parent = try await seedNativeCollection("Parent", in: f, collections: collections)
        let child = try await seedNativeCollection("Child", in: f, collections: collections)
        try await collectionCommand("/collection reparent Child --parent Parent", in: f, collections: collections)
        try await collectionCommand("/collection open Parent", in: f, collections: collections)
        for size in [DaybookMetrics.Window.workspaceSize, DaybookMetrics.Window.workspaceMinSize] {
            let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: scheme, size: size, workspace: f.workspace)
            defer { host.close() }
            try await SystemPageHost.settle(host.window)
            let identifier = "collection.open-child." + child.object.rawValue.uuidString
            let node = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
                SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == identifier
            })
            let frame = try SettingsButtonTestSupport.frame(node, in: host.window)
            #expect(frame.width > 0 && frame.minX >= -1 && frame.maxX <= host.window.contentLayoutRect.width + 1)
            #expect(collections.editing == parent)
            if language == "en", scheme == .light, size == DaybookMetrics.Window.workspaceSize {
                try await SettingsButtonTestSupport.reveal(node, in: host.window)
                try host.attachPNG("collections-hierarchy-en-light-normal")
            }
        }
        try await collectionCommand("/collection delete Child", in: f, collections: collections)
        let cold = installCollectionHierarchy(f)
        let reference = "id:\(child.library.rawValue)/\(child.object.rawValue)"
        try await collectionCommand("/collection parent-history \(reference)", in: f, collections: cold)
        let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: scheme,
            size: DaybookMetrics.Window.workspaceMinSize, workspace: f.workspace)
        defer { host.close() }
        try await SystemPageHost.settle(host.window)
        let request = try #require(cold.parents?.history?.entries.first?.request)
        let text = try host.strings(identifier: "collections.page")
        #expect(text.contains(request.request.rawValue.uuidString) && cold.listMode == .active && cold.editing == nil)
        if language == "zh-Hans", scheme == .dark { try host.attachPNG("collections-history-zh-dark-minimum") }
    }

    @Test(arguments: ["en", "zh-Hans"])
    func collectionPageShowsSharedWindowCommandFeedbackBesideItsOwnStatus(language: String) async throws {
        let f = try CollectionsAppFixture()
        defer { f.close() }
        f.workspace.navigation.selectedTab = .collections
        let host = try CoreTaskNativeHost(data: f.base.task, language: language, workspace: f.workspace, resizable: true)
        defer { host.close() }
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let owner = BaseWindow(registry: registry)
        owner.attachHostedWindow(host.window)
        defer { owner.detachHostedWindow(); registry.unregister(owner) }
        f.workspace.installWindowGeometry(registry: registry, windows: [owner], current: owner, visibleFrame: { nil })
        let collectionKey = f.collections.messageKey

        let size = "/window resize 1040x680"
        f.workspace.tasks.commandDraft = size
        #expect(f.workspace.tasks.submitCommand())
        try await SystemPageHost.settle(host.window)
        #expect(host.window.contentRect(forFrameRect: host.window.frame).size == NSSize(width: 1040, height: 680))
        #expect(try host.strings(identifier: "core.command.feedback").contains("1040 × 680"))
        #expect(try !host.strings(identifier: "collections.feedback").isEmpty)
        #expect(f.collections.messageKey == collectionKey)

        let center = "/window center"
        let frame = host.window.frame
        f.workspace.tasks.commandDraft = center
        #expect(!f.workspace.tasks.submitCommand())
        try await SystemPageHost.settle(host.window)
        let noScreen = L10n.string("window.geometry.noScreen", locale: host.locale)
        #expect(try host.strings(identifier: "core.command.feedback").contains(noScreen))
        #expect(host.window.frame == frame && f.workspace.tasks.commandDraft == center)
        #expect(f.workspace.tasks.messageArguments.isEmpty && f.collections.messageKey == collectionKey)
    }

    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func mixedCollectionUsesOnePageAndDisplaysCurrentFixedAndOrderedMembers(language: String, scheme: ColorScheme) async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let resource = try await f.seedMixed(), object = try await f.create("Mixed native / 集合")
        try await f.command("/collection add \"Mixed native / 集合\" --kind task --member \"Collection task\"")
        try await f.command("/collection add \"Mixed native / 集合\" --kind record --member \"Collection record\"")
        try await f.command("/collection add \"Mixed native / 集合\" --kind resource --member \"Collection resource\"")
        try await f.command("/collection add \"Mixed native / 集合\" --kind resource --member \"Collection resource\" --version \(resource.content.reference.contentRevision.rawValue.uuidString)")
        for minimum in [false, true] {
            let size = minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
            let host = try CoreTaskNativeHost(data: f.base.task, language: language, scheme: scheme, size: size, workspace: f.workspace)
            defer { host.close() }; try await SystemPageHost.settle(host.window)
            let text = try host.strings(identifier: "collections.page")
            #expect(text.contains("Collection task") && text.contains("Collection record") && text.contains("Collection resource"))
            #expect(text.contains(L10n.string("collections.resource.current", locale: host.locale)))
            #expect(text.contains(L10n.string("collections.resource.fixed", locale: host.locale)))
            #expect(text.contains(resource.content.reference.contentRevision.rawValue.uuidString))
            #expect(f.workspace.navigation.selectedTab == .collections && f.collections.editing == object)
            for id in ["collection.save", "collection.add", "collection.open-member", "collection.remove", "collection.delete"] {
                let node = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
                    SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
                })
                let frame = try SettingsButtonTestSupport.frame(node, in: host.window)
                #expect(frame.width > 0 && frame.minX >= -1 && frame.maxX <= host.window.contentLayoutRect.width + 1)
            }
            let member = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
                SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "collection.open-member"
            })
            try await SettingsButtonTestSupport.reveal(member, in: host.window)
            if language == "en", scheme == .light, !minimum { try host.attachPNG("collections-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("collections-zh-dark-minimum") }
        }
    }
}

@Suite(.serialized) @MainActor
struct CoreCollectionsNativeInputTests {
    @Test(arguments: ["en", "zh-Hans"])
    func nativeSmartQueryOpensOriginalRecordAndReturnsAfterItsEdit(language: String) async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        try #require(f.workspace.submit("/record create \"Original body\" --title Original"))
        let object = try f.base.task.store.readRecordTarget(.name("Original")).metadata.reference.object
        f.workspace.navigation.selectedTab = .collections
        let host = try CoreTaskNativeHost(data: f.base.task, language: language, workspace: f.workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        let create = language == "en" ? "/collection create-smart --title Smart --text Original --types record"
            : "/集合 创建智能 --title Smart --text Original --types record"
        try await submitSmartCommand(create, host: host)
        await f.collections.work?.value; await f.collections.smartSearch?.session.pendingOperation?.value
        let first = try #require(f.collections.smartSearch)
        #expect(first.session.items.map(\.object.object) == [object])
        try await click("collection.query.open", host: host)
        await first.session.pendingOperation?.value
        #expect(f.workspace.preview?.object.owner.object == object)
        let target = "id:\(object.library.rawValue.uuidString)/\(object.object.rawValue.uuidString)"
        try await submitSmartCommand("/record open " + target, host: host)
        try await SystemPageHost.settle(host.window)
        let title = try #require(host.fields.first { $0.stringValue == "Original" })
        try await type("Updated", into: title, host: host)
        try await submitSmartCommand("/record draft-save " + target, host: host)
        #expect(try f.base.task.store.readRecord(object)?.metadata.title == "Updated")
        try await click("workspace.header.action.collection.back-to-query", host: host)
        await f.collections.work?.value; await f.collections.smartSearch?.session.pendingOperation?.value
        #expect(f.collections.smartSearch?.session.items.first?.title == "Updated")
        try await submitSmartCommand("/collection edit-query Smart --types record --text Missing", host: host)
        await f.collections.work?.value; await f.collections.smartSearch?.session.pendingOperation?.value
        #expect(f.collections.smartSearch?.session.items.isEmpty == true)
        try await submitSmartCommand("/undo", host: host)
        await f.workspace.businessHistory?.work?.value; await f.collections.smartSearch?.session.pendingOperation?.value
        #expect(f.collections.smartSearch?.session.items.map(\.object.object) == [object])
    }

    private func submitSmartCommand(_ source: String, host: CoreTaskNativeHost) async throws {
        try await SystemPageHost.settle(host.window)
        let placeholder = L10n.string("content.search.currentList", locale: host.locale)
        try await type(source, into: field(placeholder, host: host), host: host)
        host.window.sendEvent(try host.returnEvent())
    }

    @Test func hierarchyButtonsMoveOpenAndDetachWithoutSavingTheTitleDraft() async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let collections = installCollectionHierarchy(f)
        let parent = try await seedNativeCollection("Parent", in: f, collections: collections)
        let child = try await seedNativeCollection("Child", in: f, collections: collections)
        try await collectionCommand("/collection open Child", in: f, collections: collections)
        let parents = try #require(collections.parents)
        let host = try CoreTaskNativeHost(data: f.task, language: "en", workspace: f.workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let title = try #require(host.fields.first { $0.stringValue == "Child" })
        try await type("Unsaved native title", into: title, host: host)
        let draft = try #require(collections.activeDraft)
        let fieldPlaceholder = L10n.string("collections.parent.name", locale: host.locale)
        let setParent = try node("collection.reparent", host: host)
        try await SettingsButtonTestSupport.reveal(setParent, in: host.window)
        try await type("Parent", into: try field(fieldPlaceholder, host: host), host: host)
        try await click("collection.reparent", host: host)
        await parents.work?.value
        #expect(parents.relations?.parent?.reference.object == parent)
        #expect(collections.activeDraft === draft && draft.title == "Unsaved native title")
        try await click("collection.open-parent", host: host)
        await parents.work?.value
        await collections.work?.value
        #expect(collections.editing == parent)
        try await click("collection.open-child." + child.object.rawValue.uuidString, host: host)
        await parents.work?.value
        await collections.work?.value
        #expect(collections.activeDraft === draft && draft.title == "Unsaved native title")
        try await click("collection.detach-parent", host: host)
        await parents.work?.value
        let stored = try f.task.store.readCollection(child)
        #expect(parents.relations?.parent == nil && stored?.title == "Child" && draft.isDirty)
    }

    @Test func originalPageInputsAndButtonsCreateRenameAddNoChangeAndOpenTheOriginalTask() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }; _ = try await f.seedMixed()
        f.workspace.navigation.selectedTab = .collections
        let host = try CoreTaskNativeHost(data: f.base.task, language: "en", workspace: f.workspace)
        defer { host.close() }; try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        try await type("Native collection / 集合", into: try field("Collection name", host: host), host: host)
        #expect(f.collections.creator.title == "Native collection / 集合")
        try await click("collection.create", host: host); await f.collections.work?.value
        let object = try #require(f.collections.items.first?.reference.object)
        try await SystemPageHost.settle(host.window)
        try await type("Collection task", into: try field("Existing member name", host: host), host: host)
        try await click("collection.add", host: host); await f.collections.work?.value
        let first = try #require(f.collections.items.first)
        #expect(first.members.count == 1)
        try await click("collection.add", host: host); await f.collections.work?.value
        #expect(f.collections.items.first == first)
        let title = try #require(host.fields.first { $0.stringValue == "Native collection / 集合" })
        try await type("Renamed native / 新名", into: title, host: host)
        #expect(f.collections.activeDraft?.isDirty == true)
        let add = try node("collection.add", host: host)
        #expect((add.value(forKey: "accessibilityEnabled") as? NSNumber)?.boolValue == false)
        try await click("collection.save", host: host); await f.collections.work?.value
        #expect(f.collections.activeDraft?.title == "Renamed native / 新名" && f.collections.activeDraft?.isDirty == false)
        #expect(try f.base.task.store.readCollection(object)?.members == first.members)
        try await click("collection.open-member", host: host); await f.collections.work?.value
        #expect(f.workspace.navigation.selectedTab == .allItems)
        #expect(f.base.task.session.activeEditDraft?.baseline.definition.reference.object == first.members[0].target.object)
        try host.attachPNG("collection-native-original-task")
    }
    @Test(arguments: ["en", "zh-Hans"])
    func recycleAndRestoreButtonsKeepSharedMembersInTheOriginalPage(language: String) async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let resource = try await f.seedMixed(), object = try await f.create("Native delete")
        try await f.command("/collection add \"Native delete\" --kind record --member \"Collection record\"")
        try await f.command("/collection add \"Native delete\" --kind resource --member \"Collection resource\"")
        let original = try #require(f.collections.items.first)
        let host = try CoreTaskNativeHost(data: f.base.task, language: language,
            scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize,
            workspace: f.workspace)
        defer { host.close() }; try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await click("collection.delete", host: host); await f.collections.work?.value
        #expect(f.collections.items.isEmpty && f.collections.editing == nil && f.workspace.navigation.selectedTab == .collections)
        let stored = try f.base.task.store.readCollection(object), tombstone = try #require(stored)
        #expect(tombstone.isDeleted && tombstone.members == original.members)
        #expect(try f.base.task.store.readResource(resource.metadata.reference.object) != nil)
        #expect(try f.base.task.store.readRecordTarget(.name("Collection record")).metadata.title == "Collection record")
        try await click("collections.mode.recycled", host: host); await f.collections.work?.value
        #expect(f.collections.displayedItems == [tombstone])
        try host.attachPNG("collection-recycled-" + language)
        try await click("collection.restore", host: host); await f.collections.work?.value
        let updated = try f.base.task.store.readCollection(object)
        #expect(updated?.isDeleted == false && updated?.members == original.members)
        #expect(f.collections.displayedItems.isEmpty && f.workspace.navigation.selectedTab == .collections)
        try await click("collections.mode.active", host: host); await f.collections.work?.value
        #expect(f.collections.displayedItems == updated.map { [$0] } ?? [])
    }
    private func node(_ id: String, host: CoreTaskNativeHost) throws -> NSObject {
        try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
        }, "Missing accessibility element: \(id)")
    }
    private func click(_ id: String, host: CoreTaskNativeHost) async throws {
        let value = try node(id, host: host)
        try await SettingsButtonTestSupport.reveal(value, in: host.window); try await SettingsButtonTestSupport.click(value, in: host.window)
    }
    private func field(_ placeholder: String, host: CoreTaskNativeHost) throws -> DaybookAppKitTextField {
        try #require(host.fields.first { $0.placeholderString == placeholder })
    }
    private func type(_ text: String, into field: DaybookAppKitTextField, host: CoreTaskNativeHost) async throws {
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(host.window.firstResponder as? NSTextView)
        editor.selectAll(nil); editor.insertText(text, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
    }
}

@MainActor private func installCollectionHierarchy(_ fixture: CoreResourceWorkspaceFixture) -> CoreCollectionsSession {
    let collections = CoreCollectionsSession(port: fixture.task.store, library: fixture.task.library,
        commandBuffer: fixture.task.session.commandBuffer)
    fixture.workspace.installCollections(collections)
    fixture.workspace.navigation.selectedTab = .collections
    return collections
}

@MainActor private func collectionCommand(_ source: String, in fixture: CoreResourceWorkspaceFixture,
                                          collections: CoreCollectionsSession) async throws {
    fixture.workspace.tasks.commandDraft = source
    _ = fixture.workspace.tasks.submitCommand()
    await collections.parents?.work?.value
    await collections.work?.value
    try #require(fixture.workspace.tasks.commandDraft.isEmpty, Comment(rawValue: source))
}

@MainActor private func seedNativeCollection(_ title: String, in fixture: CoreResourceWorkspaceFixture,
                                             collections: CoreCollectionsSession) async throws -> ObjectRef {
    try await collectionCommand("/collection create --title \(title)", in: fixture, collections: collections)
    return try #require(collections.items.first { $0.title == title }?.reference.object)
}
