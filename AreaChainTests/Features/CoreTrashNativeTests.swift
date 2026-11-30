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
        for item in originals {
            try #require(submit(list + " --kind " + item.kind.rawValue, in: host))
            await trash.work?.value
            try #require(trash.items == [item])
            let id = item.tombstone.object.object.rawValue.uuidString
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
            #expect(workspace.navigation.selectedTab == .trash && trash.query?.kind == item.kind)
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
