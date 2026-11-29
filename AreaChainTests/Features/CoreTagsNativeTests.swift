import AppKit
import ApplicationCore
import CoreContracts
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor struct CoreTagsNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func returnShowsTheSameDirectoryAndItsRealMember(language: String) async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedTask("Synthetic page member")
        let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: f.workspace)
        defer { host.close() }
        let create = language == "en" ? "/tag create \"样本标签\"" : "/标签 新建 \"样本标签\""
        try await submit(create, host: host)
        #expect(f.task.session.commandDraft.isEmpty)
        let assign = language == "en" ? "/tag assign" : "/标签 添加"
        try await submit(assign + " \"样本标签\" --kind task --target \"Synthetic page member\"", host: host)
        let find = language == "en" ? "/tag find" : "/标签 成员"
        try await submit(find + " \"样本标签\"", host: host)
        try await SystemPageHost.settle(host.window)
        #expect(f.workspace.tags?.shownMembers.first?.object == item.definition.reference)
        #expect(f.workspace.navigation.selectedTab == .tags && f.task.session.commandDraft.isEmpty)
        let ids = NativeSyntaxUI.identifiers(in: host.window)
        #expect(ids.contains("core.tags.page") && ids.contains("core.tags.member"))
        let member = try #require(SettingsButtonTestSupport.buttons(in: host.window).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "core.tags.member"
        })
        try await SettingsButtonTestSupport.reveal(member, in: host.window)
        try await SettingsButtonTestSupport.click(member, in: host.window)
        #expect(f.task.session.editing == item.occurrence.reference && f.workspace.navigation.selectedTab == .allItems)
        let tagBack = try SettingsButtonTestSupport.button("core.tags.action.back", locale: language, in: host.window)
        try await SettingsButtonTestSupport.reveal(tagBack, in: host.window)
        try await SettingsButtonTestSupport.click(tagBack, in: host.window)
        #expect(f.workspace.navigation.selectedTab == .tags && f.workspace.tags?.shownMembers.count == 1)
        try await submit("/tag list --kind task --target \"Synthetic page member\"", host: host)
        try await SystemPageHost.settle(host.window)
        let reverse = try #require(SettingsButtonTestSupport.buttons(in: host.window).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "core.tags.reverse.open"
        })
        try await SettingsButtonTestSupport.reveal(reverse, in: host.window)
        try await SettingsButtonTestSupport.click(reverse, in: host.window)
        #expect(f.workspace.tags?.memberResult == nil && f.workspace.tags?.shownMembers.first?.object == item.definition.reference)
        try await submit("样本标签", host: host)
        try await f.settle()
        let tag = try #require(f.search.items.first?.object.object)
        let source = "/search open id:\(tag.library.rawValue.uuidString)/\(tag.object.rawValue.uuidString) --title"
        try await submit(source, host: host)
        await f.search.pendingOperation?.value
        try await SystemPageHost.settle(host.window)
        #expect(f.task.session.commandDraft == "样本标签" && f.workspace.canReturnFromTagSearch)
        let back = try SettingsButtonTestSupport.button("core.tags.backToSearch", locale: language, in: host.window)
        try await SettingsButtonTestSupport.reveal(back, in: host.window)
        try await SettingsButtonTestSupport.click(back, in: host.window)
        #expect(f.search.isPresented && f.search.query?.text == "样本标签")
        try await submit("/tag recycle \"样本标签\"", host: host)
        try await submit("/tag list", host: host)
        try await SystemPageHost.settle(host.window)
        let recycled = try SettingsButtonTestSupport.button("core.tags.recycled", locale: language, in: host.window)
        try await SettingsButtonTestSupport.reveal(recycled, in: host.window)
        try await SettingsButtonTestSupport.click(recycled, in: host.window)
        #expect(f.workspace.tags?.showsRecycled == true && f.workspace.tags?.catalog.first?.isRecycled == true)
    }

    @Test func eachOriginalDetailAssignsThroughTheSameTagAction() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let data = f.task, store = data.store
        let resources = CoreResourceSession(port: store, library: data.library, commandBuffer: data.session.commandBuffer)
        let navigation = WorkspaceNavigation(boardSelection: BoardSelection())
        let workspace = try CoreWorkspaceAssembly(tasks: data.session, recordPort: store, objects: store, search: f.port, navigation: navigation)
            .makeWorkspace(companions: .init(resources: resources))
        let collections = CoreCollectionsSession(port: store, library: data.library, commandBuffer: data.session.commandBuffer)
        workspace.installCollections(collections)
        let item = try f.seedTask("Task"), note = try f.seedRecord("Note", body: "Synthetic")
        let seeded = try secondaryObjects(in: data)
        let tagRef = ObjectRef(library: data.library, object: .fresh())
        let tag = try LibraryTag(reference: .init(object: tagRef, revision: .fresh()), name: "Scope tag")
        guard case .committed = try store.commitTag(.init(reference: data.request(), mutation: .create(tag))) else {
            Issue.record("Expected the synthetic tag to persist")
            return
        }
        let host = try CoreTaskNativeHost(data: data, language: "en", workspace: workspace)
        defer { host.close() }
        let members: [(WorkspaceTab, TagMemberRef)] = [
            (.allItems, .init(object: item.definition.reference.object, kind: .task)),
            (.diary, .init(object: note.metadata.reference.object, kind: .record)),
            (.attachments, .init(object: seeded.resource.metadata.reference.object, kind: .resource)),
            (.bookmarks, .init(object: seeded.bookmark.reference.object, kind: .bookmark)),
            (.collections, .init(object: seeded.collection.reference.object, kind: .collection))
        ]
        for (tab, member) in members {
            workspace.navigation.selectedTab = tab
            switch member.kind {
            case .task: try #require(data.session.invoke(.open, input: .init(snapshot: item)))
            case .record: try #require(workspace.records.open(member.object))
            case .resource: try #require(resources.open(member.object))
            case .bookmark: try workspace.bookmarks?.open(seeded.bookmark)
            case .collection:
                try collections.open(.reference(member.object))
                await collections.work?.value
            }
            try await enterAssignment("Scope tag", host: host)
            let edge = try store.readTagMembership(tagRef, member: member)
            #expect(edge?.isLinked == true)
        }
        let page = try store.tagMembers(tagRef, limit: 20, after: nil)
        #expect(Set(page.items.map(\.relationship.member)) == Set(members.map(\.1)))
        for (tab, member) in members {
            let target = "id:\(member.object.library.rawValue.uuidString)/\(member.object.object.rawValue.uuidString)"
            let open = "/tag open-member \"Scope tag\" --kind \(member.kind.rawValue) --target \(target)"
            try #require(workspace.submitFromTagTest(open))
            await collections.work?.value
            #expect(workspace.navigation.selectedTab == tab && workspace.currentTagMember(member.kind) == member.object)
            try #require(workspace.submitFromTagTest("/tag back"))
        }
        workspace.navigation.selectedTab = .collections
        try await openAssignedTag(host: host)
        #expect(workspace.navigation.selectedTab == .tags && workspace.tags?.current?.reference == tag.reference)
        let collectionRef = seeded.collection.reference.object
        let target = "id:\(collectionRef.library.rawValue.uuidString)/\(collectionRef.object.rawValue.uuidString)"
        try #require(workspace.submitFromTagTest("/tag open-member \"Scope tag\" --kind collection --target \(target)"))
        await collections.work?.value
        try await SystemPageHost.settle(host.window)
        let collection = TagMemberRef(object: seeded.collection.reference.object, kind: .collection)
        #expect(workspace.tags?.attached[.collection]?.member == collection)
        #expect(workspace.tags?.attached[.collection]?.edges.first?.isLinked == true)
        let remove = try SettingsButtonTestSupport.button("core.tags.action.unassign", in: host.window)
        try await SettingsButtonTestSupport.reveal(remove, in: host.window)
        try await SettingsButtonTestSupport.click(remove, in: host.window)
        let edge = try store.readTagMembership(tagRef, member: collection)
        #expect(edge?.isLinked == false)
    }

    private func openAssignedTag(host: CoreTaskNativeHost) async throws {
        try await SystemPageHost.settle(host.window)
        let button = try #require(SettingsButtonTestSupport.buttons(in: host.window).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "core.tags.assigned.open"
        })
        try await SettingsButtonTestSupport.reveal(button, in: host.window)
        try await SettingsButtonTestSupport.click(button, in: host.window)
    }

    private func secondaryObjects(in data: CoreTaskSessionFixture) throws
        -> (resource: ResourceSnapshot, bookmark: BookmarkSnapshot, collection: ManualCollectionSnapshot) {
        let time = try Instant(Date(timeIntervalSince1970: 100)), store = data.store
        func reference() -> ObjectRevisionRef { .init(object: .init(library: data.library, object: .fresh()), revision: .fresh()) }
        let resource = reference(), request = data.request()
        let content = try store.stageResource(.init(request: request, version: .init(object: resource.object, contentRevision: .fresh()),
            filename: "fixture.txt", mediaType: "text/plain", data: Data("Synthetic".utf8)))
        let saved = try ResourceSnapshot(metadata: .init(reference: resource, name: "Resource", notes: "", createdAt: time, modifiedAt: time),
            content: content)
        let bookmark = try BookmarkSnapshot(reference: reference(), url: "https://example.test/", title: "Bookmark", notes: "",
            createdAt: time, modifiedAt: time)
        let collection = try ManualCollectionSnapshot(reference: reference(), title: "Collection", createdAt: time, modifiedAt: time, members: [])
        guard case .committed = try store.commitResource(.init(reference: request, mutation: .create(saved))),
              case .committed = try store.commitBookmark(.init(reference: data.request(), mutation: .create(bookmark))),
              case .committed = try store.commitCollection(.init(reference: data.request(), mutation: .create(collection))) else {
            throw LibraryTagError.unavailable
        }
        return (saved, bookmark, collection)
    }

    private func enterAssignment(_ name: String, host: CoreTaskNativeHost) async throws {
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let placeholder = L10n.string("core.tags.name", locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == placeholder })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(name, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        host.window.sendEvent(try host.returnEvent())
    }

    private func submit(_ source: String, host: CoreTaskNativeHost) async throws {
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let placeholder = L10n.string("content.search.currentList", locale: host.locale)
        let field = try #require(host.fields.first { $0.placeholderString == placeholder })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(source, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        host.window.sendEvent(try host.returnEvent())
    }
}

private extension CoreWorkspaceSession {
    func submitFromTagTest(_ source: String) -> Bool {
        tasks.commandDraft = source
        return tasks.submitCommand()
    }
}
