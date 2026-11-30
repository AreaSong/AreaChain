import AppKit
import ApplicationCore
import CoreContracts
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTrashNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func oneRecycleBinChecksAndRestoresAllSixOriginalIdentities(language: String) async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), host = fixture.makeSession()
        let prefs = try AppPreferences.ordinaryWindow()
        prefs.language = language == "en" ? .english : .chinese
        let window = SystemPageHost.window(OrdinaryLibraryWorkspaceRoot(session: host),
            container: try AppStartup.memoryContainer(), scheme: language == "en" ? .light : .dark, locale: language,
            size: DaybookMetrics.Window.workspaceSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        _ = submit("/library create", in: host)
        await host.work?.value
        let workspace = try #require(host.workspace)
        try await seed(fixture, host: host, workspace: workspace)
        let trash = try #require(workspace.trash)
        let list = language == "en" ? "/trash list" : "/回收站 列表"
        try #require(submit(list, in: host))
        await trash.work?.value
        try #require(trash.items.count == 6)
        let originals = trash.items
        #expect(trash.query?.sort == .recent && originals.map(\.recycledAt) == originals.map(\.recycledAt).sorted(by: >))
        let literal = "/trash find Still typing"
        host.commandBuffer.text = literal
        try await pickNameSort(in: window, language: language)
        await trash.work?.value
        #expect(trash.query?.sort == .name && host.commandBuffer.text == literal)
        #expect(trash.items.map(\.kind) == [.task, .record, .resource, .bookmark, .collection, .tag])
        try #require(submit(list + " --sort recent", in: host))
        await trash.work?.value
        #expect(trash.query?.sort == .recent && trash.items == originals)
        for item in originals {
            try #require(submit(list + " --sort name --kind " + item.kind.rawValue, in: host))
            await trash.work?.value
            try #require(trash.items == [item])
            let id = item.tombstone.object.object.rawValue.uuidString
            try await assertTimestamp(item, id: id, in: window, locale: prefs.resolvedLocale)
            try await activate("core.trash.inspect." + id, in: window)
            await workspace.resourcePreviewWork?.value
            let source = try #require(workspace.currentTrashInspection, Comment(rawValue: "Inspect \(item.kind.rawValue)"))
            #expect(source.subject == item)
            if item.kind == .tag {
                #expect(NativeSyntaxUI.identifiers(in: window).contains("core.tags.recycled.inspection"))
                #expect(!NativeSyntaxUI.identifiers(in: window).contains("core.tags.rename.name"))
            }
            try await activate("workspace.header.action.trash.back", in: window)
            await trash.work?.value
            #expect(workspace.navigation.selectedTab == .trash && trash.query?.kind == item.kind && trash.query?.sort == .name)
            #expect(trash.items == [item])
            try await activate("core.trash.restore." + id, in: window)
            await workspace.resourceWork?.value
            await workspace.collections?.work?.value
            try await SystemPageHost.settle(window)
            await trash.work?.value
            #expect(trash.items.isEmpty)
            let stillRecycled = try? trash.read(.object(item.tombstone.object, kind: item.kind))
            #expect(stillRecycled == nil)
        }
        try #require(submit(list, in: host))
        await trash.work?.value
        #expect(trash.items.isEmpty)
        try #require(submit("/search query Seed", in: host))
        await workspace.search?.pendingOperation?.value
        let restored = Set(workspace.search?.items.map(\.object.object) ?? [])
        #expect(restored == Set(originals.map(\.tombstone.object)))
        try #require(submit("/library close", in: host))
    }

    private func seed(_ fixture: OrdinaryLibraryWorkspaceFixture, host: OrdinaryLibraryWorkspaceSession,
                      workspace: CoreWorkspaceSession) async throws {
        for command in ["/task create TaskSeed --body TaskText", "/task recycle TaskSeed",
                        "/record create RecordText --title RecordSeed", "/record recycle RecordSeed",
                        "/bookmark create --url https://example.test/trash-seed --title BookmarkSeed", "/bookmark recycle BookmarkSeed",
                        "/tag create TagSeed", "/tag recycle TagSeed"] {
            try #require(submit(command, in: host), Comment(rawValue: command))
        }
        let file = try fixture.resourceFile()
        _ = submit("/resource import --source \"\(file.path)\" --name ResourceSeed", in: host)
        await workspace.resourceWork?.value
        _ = submit("/resource recycle ResourceSeed", in: host)
        await workspace.resourceWork?.value
        _ = submit("/collection create --title CollectionSeed", in: host)
        await workspace.collections?.work?.value
        _ = submit("/collection delete CollectionSeed", in: host)
        await workspace.collections?.work?.value
    }

    private func submit(_ source: String, in host: OrdinaryLibraryWorkspaceSession) -> Bool {
        OrdinaryLibraryWorkspaceFixture.submit(source, in: host)
    }

    private func pickNameSort(in window: NSWindow, language: String) async throws {
        try await SystemPageHost.settle(window)
        let label = MenuButtonTestSupport.localized("core.trash.sort.name", language)
        let picker = try #require(SettingsButtonTestSupport.elements(window.contentView).compactMap { $0 as? NSPopUpButton }
            .first { $0.menu?.item(withTitle: label) != nil })
        let menu = try #require(picker.menu)
        try MenuButtonTestSupport.dispatch(label, in: menu)
        try await Task.sleep(for: .milliseconds(180))
    }

    private func assertTimestamp(_ item: TrashListItem, id: String, in window: NSWindow, locale: Locale) async throws {
        try await SystemPageHost.settle(window)
        let element = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "core.trash.time." + id
        })
        let date = item.recycledAt.value.formatted(.dateTime.year().month().day().hour().minute().locale(locale))
        let strings = ["accessibilityValue", "accessibilityTitle", "accessibilityLabel"].compactMap {
            SettingsButtonTestSupport.value(element, $0) as? String
        }
        #expect(strings.contains(date))
    }

    private func activate(_ id: String, in window: NSWindow) async throws {
        try await SystemPageHost.settle(window)
        let button = try #require(SettingsButtonTestSupport.buttons(in: window).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
        }, Comment(rawValue: id))
        let press = NSSelectorFromString("accessibilityPerformPress")
        try #require(button.responds(to: press))
        _ = button.perform(press)
        try await SystemPageHost.settle(window)
    }
}
