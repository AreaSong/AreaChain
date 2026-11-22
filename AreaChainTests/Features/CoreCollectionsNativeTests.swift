import AppKit
import ApplicationCore
import CoreContracts
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreCollectionsNativeRenderingTests {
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
        })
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
