import AppKit
import ApplicationCore
import CoreContracts
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct OrdinaryLibraryWorkspaceNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func applicationAssemblyReusesOneWindowAndOnlyExplicitCommandsCreateOrOpenTheLibrary(language: String) async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), delegate = AppDelegate()
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let prefs = try AppPreferences.ordinaryWindow()
        prefs.language = language == "en" ? .english : .chinese
        let homeBefore = try FileManager.default.contentsOfDirectory(atPath: fixture.libraryRoot.path)
        let oldActivation = NSApp.activationPolicy()
        let host = try OrdinaryLibraryWorkspaceHost.assemble(slot: { fixture.slot }, preferences: { prefs }, registry: registry)
        try delegate.installOrdinaryWorkspaceFixture(host)
        defer {
            if let window = host.window.hostedWindow { SystemPageHost.release(window) }
            registry.reset()
            if let suite = prefs.ordinaryWindowSuite { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
            NSApp.setActivationPolicy(oldActivation)
        }
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let window = try #require(host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        #expect(host.session.workspace == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.libraryRoot.path) == homeBefore)
        delegate.showOrdinaryWorkspace(settings: true)
        #expect(host.session.navigation.selectedTab == .settings && host.window.hostedWindow === window)
        delegate.receiveOrdinaryWorkspaceURLs(try ["areachain://cli?command=delete", "areachain://quick-diary"].map { url in
            try #require(URL(string: url))
        })
        #expect(host.session.messageKey == "workspace.entry.unavailable")
        #expect(host.session.workspace == nil && host.window.hostedWindow === window)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.libraryRoot.path) == homeBefore)
        #expect(!delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true))
        #expect(host.window.hostedWindow === window)
        let open = language == "en" ? "/library open" : "/资料库 打开"
        let create = language == "en" ? "/library create" : "/资料库 创建"
        _ = OrdinaryLibraryWorkspaceFixture.submit(open, in: host.session)
        await host.session.work?.value
        #expect(host.session.workspace == nil && host.session.messageKey == "library.missing")
        _ = OrdinaryLibraryWorkspaceFixture.submit(create, in: host.session)
        await host.session.work?.value
        let library = try #require(host.session.workspace?.library)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host.session))
        _ = OrdinaryLibraryWorkspaceFixture.submit(open, in: host.session)
        await host.session.work?.value
        #expect(host.session.workspace?.library == library && host.window.hostedWindow === window)
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateNow)
        #expect(host.session.workspace == nil)
    }

    @Test(.tags(.backgroundWindow)) func chineseDarkMinimumWorkspaceShowsLocalControlsAndSharedPages() async throws {
        let f = try OrdinaryLibraryWorkspaceFixture(), session = f.makeSession()
        let prefs = AppPreferences(defaults: try #require(UserDefaults(suiteName: "AreaChain.OrdinaryWorkspace." + UUID().uuidString)))
        let size = DaybookMetrics.Window.workspaceMinSize
        let window = SystemPageHost.window(OrdinaryLibraryWorkspaceRoot(session: session),
            container: try AppStartup.memoryContainer(), scheme: .dark, locale: "zh-Hans", size: size, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await SystemPageHost.settle(window)
        let root = try #require(window.contentView)
        let input = SettingsButtonTestSupport.elements(root).compactMap { $0 as? DaybookAppKitTextField }
        #expect(input.contains { $0.placeholderString == "输入资料库命令" })
        #expect(root.bounds.width <= size.width + 1 && root.bounds.height <= size.height + 1)
        #expect(window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/资料库 创建", in: session))
        await session.work?.value
        let workspace = try #require(session.workspace)
        workspace.navigation.selectedTab = .diary
        try await SystemPageHost.settle(window)
        #expect(NativeSyntaxUI.identifiers(in: window).contains("records.feedback"))
        #expect(window.contentView === root)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/资料库 关闭", in: session))
    }

    @Test func createButtonAndCloseCommandChangeTheSameWindowRoot() async throws {
        let f = try OrdinaryLibraryWorkspaceFixture(), session = f.makeSession(withSource: false)
        let prefs = AppPreferences(defaults: try #require(UserDefaults(suiteName: "AreaChain.OrdinaryWorkspace." + UUID().uuidString)))
        let window = SystemPageHost.window(OrdinaryLibraryWorkspaceRoot(session: session),
            container: try AppStartup.memoryContainer(), scheme: .light, locale: "en", size: DaybookMetrics.Window.workspaceSize, prefs: prefs)
        defer { SystemPageHost.release(window) }
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let nativeRoot = try #require(window.contentView)
        let initial = NativeSyntaxUI.identifiers(in: window)
        #expect(initial.contains("workspace.header.action.library.open"))
        #expect(initial.contains("library.feedback") && !initial.contains("core.tasks.feedback"))
        let create = try #require(SettingsButtonTestSupport.elements(nativeRoot).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "workspace.header.action.library.create"
        })
        try await SettingsButtonTestSupport.click(create, in: window)
        await session.work?.value
        try await SystemPageHost.settle(window)
        let opened = try #require(session.workspace)
        let openedIDs = NativeSyntaxUI.identifiers(in: window)
        #expect(window.contentView === nativeRoot)
        #expect(openedIDs.contains("core.tasks.feedback") && openedIDs.contains("workspace.header.action.library.close"))
        #expect(!openedIDs.contains("workspace.header.action.library.create"))
        opened.navigation.selectedTab = .attachments
        try await SystemPageHost.settle(window)
        let resources = NativeSyntaxUI.identifiers(in: window)
        #expect(resources.contains("resources.page") && !resources.contains("workspace.header.action.resource.draft-new"))
        #expect(!resources.contains("resources.name") && !resources.contains("resources.save"))
        opened.navigation.selectedTab = .diary
        opened.tasks.createTitle = "Keep this draft"
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
        try await SystemPageHost.settle(window)
        #expect(session.workspace === opened && session.messageKey == "core.tasks.unsaved")
        #expect(NativeSyntaxUI.identifiers(in: window).contains("library.feedback"))
        opened.tasks.createTitle = ""
        opened.navigation.selectedTab = .allItems
        try await SystemPageHost.settle(window)
        let input = try #require(SettingsButtonTestSupport.elements(nativeRoot).compactMap { $0 as? DaybookAppKitTextField }.first {
            $0.placeholderString == L10n.string("content.search.currentList", locale: Locale(identifier: "en"))
        })
        try #require(window.makeFirstResponder(input))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("/library close", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SettingsButtonTestSupport.key(36, in: window)
        #expect(session.workspace == nil && session.commandBuffer.text.isEmpty)
        #expect(window.contentView === nativeRoot)
        #expect(NativeSyntaxUI.identifiers(in: window).contains("workspace.header.action.library.open"))
        #expect(!NativeSyntaxUI.identifiers(in: window).contains("core.tasks.feedback"))
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library open", in: session))
        await session.work?.value
        try await SystemPageHost.settle(window)
        #expect(session.workspace?.library == opened.library)
        #expect(NativeSyntaxUI.identifiers(in: window).contains("workspace.header.action.library.close"))
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
    }

    @Test(arguments: ["en", "zh-Hans"])
    func explicitCandidateUsesManagedWindowAndReopensTheSameLibrary(language: String) async throws {
        let f = try OrdinaryLibraryWorkspaceFixture(), delegate = AppDelegate()
        let prefs = try AppPreferences.ordinaryWindow()
        prefs.language = language == "en" ? .english : .chinese
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let candidate = try delegate.installOrdinaryWorkspaceCandidate(slot: f.slot, preferences: prefs, registry: registry)
        let session = candidate.session
        var legacyMounts = 0, legacyOpens = 0
        let legacyRoot = AppWindows.workspaceViewProvider, legacyShow = AppWindows.showWorkspaceWindow
        let activation = NSApp.activationPolicy()
        AppWindows.workspaceViewProvider = { legacyMounts += 1; return AnyView(EmptyView()) }
        AppWindows.showWorkspaceWindow = { legacyOpens += 1 }
        defer {
            session.commandBuffer.text = ""
            _ = session.prepareToTerminate()
            if let window = candidate.window.hostedWindow { SystemPageHost.release(window) }
            registry.reset()
            AppWindows.workspaceViewProvider = legacyRoot
            AppWindows.showWorkspaceWindow = legacyShow
            NSApp.setActivationPolicy(activation)
        }

        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let window = try #require(candidate.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        #expect(window is WorkspacePanelWindow && registry.openWindows.first === candidate.window)
        #expect(session.workspace == nil && legacyMounts == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.libraryRoot.path).isEmpty)
        try await verifyClosedCandidateGuard(candidate, delegate: delegate, window: window)
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
        let urls = ["quick-task", "quick-diary", "today", "action", "cli"].compactMap { URL(string: "areachain://" + $0) }
        delegate.application(NSApp, open: urls)
        #expect(legacyOpens == 0 && Set(NSApp.windows.map(ObjectIdentifier.init)) == windows)
        let create = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "workspace.header.action.library.create"
        })
        try await SettingsButtonTestSupport.click(create, in: window)
        await session.work?.value
        let opened = try #require(session.workspace)
        #expect(session.registry.action(for: "win.open") == nil && session.registry.action(for: "app.quit") == nil)
        let beforeCommands = Set(NSApp.windows.map(ObjectIdentifier.init))
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/win-open quick", in: session))
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/quit", in: session))
        #expect(Set(NSApp.windows.map(ObjectIdentifier.init)) == beforeCommands && session.workspace === opened)
        session.commandBuffer.text = ""
        try await exerciseCandidateContent(host: candidate, workspace: opened, window: window, locale: prefs.resolvedLocale)
        try await exerciseWindowReopen(candidate: candidate, delegate: delegate, workspace: opened, window: window)
        #expect(legacyMounts == 0 && legacyOpens == 0)
    }

    @Test(arguments: ["en", "zh-Hans"])
    func nativeCandidateClipboardRetainsTextAndFindsTheSameRecordAfterReopen(language: String) async throws {
        let f = try OrdinaryWorkspaceClipboardFixture()
        let preferences = try AppPreferences.ordinaryWindow()
        preferences.language = language == "en" ? .english : .chinese
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let host = try f.candidate(preferences: preferences, registry: registry)
        let activation = NSApp.activationPolicy()
        defer {
            host.session.commandBuffer.text = ""
            _ = host.session.prepareToTerminate()
            if let window = host.window.hostedWindow { SystemPageHost.release(window) }
            registry.reset()
            NSApp.setActivationPolicy(activation)
            f.shutdown()
        }
        f.delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let window = try #require(host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        let workspace = try await f.open(host, create: true)
        let record = try await nativeClipboardRecord(f, workspace: workspace, in: window, locale: preferences.resolvedLocale)
        try await sendCandidateCommand("/library close", in: window, locale: preferences.resolvedLocale)
        #expect(host.session.workspace == nil)
        let reopened = try await f.open(host, create: false)
        #expect(host.window.hostedWindow === window && reopened.library == workspace.library)
        #expect(reopened.records.items.map(\.metadata.reference.object) == [record])
    }

    private func nativeClipboardRecord(
        _ fixture: OrdinaryWorkspaceClipboardFixture, workspace: CoreWorkspaceSession, in window: NSWindow, locale: Locale
    ) async throws -> ObjectRef {
        let clipboard = try #require(workspace.clipboard), records = try #require(clipboard.records)
        let title = "Synthetic Clipboard"
        let literal = "Ordinary literal 原文\n/task create never-run"
        try fixture.seedText(literal)
        workspace.revealClipboard()
        try await SystemPageHost.settle(window)
        let observe = try SettingsButtonTestSupport.button("clipboard.observe-text", locale: locale.identifier, in: window)
        let name = SettingsButtonTestSupport.value(observe, "accessibilityLabel") as? String ??
            SettingsButtonTestSupport.value(observe, "accessibilityTitle") as? String
        #expect(name == L10n.string("clipboard.retention.action.observe-text", locale: locale))
        try await SettingsButtonTestSupport.click(observe, in: window)
        let snapshot = try #require(clipboard.observations.first)
        #expect(snapshot.text == literal)
        let operation = locale.identifier == "en" ? "/clipboard retain-record" : "/剪贴板 保留为记录"
        try await sendCandidateCommand(operation + " --observation \(snapshot.id) --name \"\(title)\"", in: window, locale: locale)
        await records.work?.value
        let saved = try workspace.records.readTarget(.name(title))
        let object = saved.metadata.reference.object
        #expect(try CoreClipboardTextFixture.text(saved) == literal)
        #expect(workspace.tasks.items.isEmpty && workspace.tasks.commandDraft.isEmpty)
        try await sendCandidateCommand("/search query \"Synthetic Clipboard\"", in: window, locale: locale)
        await workspace.search?.pendingOperation?.value
        #expect(workspace.search?.items.map(\.object.object) == [object])
        let reference = "id:" + object.library.rawValue.uuidString + "/" + object.object.rawValue.uuidString
        try await sendCandidateCommand("/search open " + reference, in: window, locale: locale)
        await workspace.search?.pendingOperation?.value
        #expect(workspace.preview?.object.owner.object == object)
        return object
    }

    @Test(arguments: ["en", "zh-Hans"])
    func nativePublishedImageEditAndOCRUseOriginalActions(language: String) async throws {
        let f = try OrdinaryWorkspaceClipboardFixture()
        let prefs = try AppPreferences.ordinaryWindow()
        prefs.language = language == "en" ? .english : .chinese
        let outputName = "com.areachain.privacy-qa.delivery.native-ocr." + UUID().uuidString
        let output = try language == "en" ? CoreResourceDeliveryPasteboard(name: outputName) : nil
        let outputBoard = output.map { NSPasteboard(name: .init($0.name)) }
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let host = try f.candidate(preferences: prefs, registry: registry, ocrOutput: output)
        let activation = NSApp.activationPolicy()
        defer {
            host.session.commandBuffer.text = ""
            _ = host.session.prepareToTerminate()
            if let window = host.window.hostedWindow { SystemPageHost.release(window) }
            registry.reset()
            NSApp.setActivationPolicy(activation)
            outputBoard?.releaseGlobally()
            f.shutdown()
        }
        f.delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let window = try #require(host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        let workspace = try await f.open(host, create: true)
        let original = try await f.retainOCRImage(in: workspace)
        let edited = try await nativeCropAndSave(original.version, in: workspace, window: window, locale: prefs.resolvedLocale)
        try await nativeRecognizeAndOutput(edited, in: workspace, window: window, locale: prefs.resolvedLocale, outputBoard: outputBoard)
    }

    private func nativeCropAndSave(
        _ original: ContentVersionRef, in workspace: CoreWorkspaceSession, window: NSWindow, locale: Locale
    ) async throws -> ContentVersionRef {
        let images = try #require(workspace.imageEdits), resources = try #require(workspace.resources)
        workspace.startResourcePreview(.fixed(original))
        await workspace.resourcePreviewWork?.value
        try await sendCandidateCommand(locale.identifier == "en" ? "/image open" : "/图片 编辑", in: window, locale: locale)
        await images.work?.value
        await workspace.resourcePreviewWork?.value
        #expect(images.activeDraft?.source == original)
        try await SystemPageHost.settle(window)
        let controls = NativeSyntaxUI.identifiers(in: window)
        #expect(workspace.resourceDelivery == nil && controls.contains("resources.preview"))
        #expect(!controls.contains("image.delivery.panel") && !controls.contains("image.delivery.exportResult"))
        try await sendCandidateCommand("/image crop --rect 0,0,1400,800", in: window, locale: locale)
        await images.activeDraftPersistenceWork?.value
        try await sendCandidateCommand(locale.identifier == "en" ? "/image save --format png" : "/图片 保存 --format png",
                                       in: window, locale: locale)
        await images.work?.value
        await workspace.resourcePreviewWork?.value
        await images.activeDraftPersistenceWork?.value
        let edited = try resources.readTarget(.reference(original.object)).content.reference
        #expect(edited.object == original.object && edited != original)
        workspace.startResourcePreview(.fixed(edited))
        await workspace.resourcePreviewWork?.value
        try await SystemPageHost.settle(window)
        return edited
    }

    private func nativeRecognizeAndOutput(
        _ edited: ContentVersionRef, in workspace: CoreWorkspaceSession, window: NSWindow, locale: Locale, outputBoard: NSPasteboard?
    ) async throws {
        let ocr = try #require(workspace.ocr)
        let recognize = try SettingsButtonTestSupport.button("ocr.recognizePage", locale: locale.identifier, in: window)
        try await SettingsButtonTestSupport.reveal(recognize, in: window)
        try await SettingsButtonTestSupport.click(recognize, in: window)
        await ocr.work?.value
        await workspace.resourcePreviewWork?.value
        try await SystemPageHost.settle(window)
        let job = try #require(ocr.activeJob)
        #expect(job.pages.first?.input.source == edited && job.pages.first?.text?.localizedCaseInsensitiveContains("ORANGE") == true)
        if let outputBoard {
            let copy = try SettingsButtonTestSupport.button("ocr.copy", locale: locale.identifier, in: window)
            let before = outputBoard.changeCount
            let press = NSSelectorFromString("accessibilityPerformPress")
            try #require(copy.responds(to: press))
            _ = copy.perform(press)
            try await SystemPageHost.settle(window)
            #expect(workspace.messageKey == "ocr.copied")
            #expect(outputBoard.changeCount != before)
            #expect(outputBoard.string(forType: .string) == job.pages.first?.text)
        } else {
            #expect(workspace.registry.action(for: "ocr.copy") == nil && !NativeSyntaxUI.identifiers(in: window).contains("ocr.copy"))
        }
        let operation = locale.identifier == "en" ? "/ocr new-record" : "/识别 新建记录"
        try await sendCandidateCommand(operation + " @current --title \"Native OCR record\"", in: window, locale: locale)
        await ocr.work?.value
        let saved = try workspace.records.readTarget(.name("Native OCR record"))
        #expect(saved.document.relations.first?.target == .fixed(edited))
        #expect(workspace.tasks.commandDraft.isEmpty)
    }

    private func verifyClosedCandidateGuard(
        _ candidate: OrdinaryLibraryWorkspaceHost, delegate: AppDelegate, window: NSWindow
    ) async throws {
        let session = candidate.session
        session.commandBuffer.text = "/library open"
        #expect(!candidate.window.windowShouldClose(window))
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateCancel)
        #expect(session.commandBuffer.text == "/library open")
        #expect(!session.submit())
        #expect(!candidate.window.windowShouldClose(window))
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/window close @current", in: session))
        #expect(candidate.window.isOpen && window.isVisible)
        await session.work?.value
        #expect(session.workspace == nil && session.commandBuffer.text == "/window close @current")
        session.commandBuffer.text = "ordinary search"
        #expect(candidate.window.windowShouldClose(window))
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/window close @current", in: session))
        #expect(!candidate.window.isOpen && !window.isVisible)
        #expect(!delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
        try await SystemPageHost.settle(window)
        #expect(candidate.window.hostedWindow === window && window.isVisible)
    }

    private func exerciseCandidateContent(
        host: OrdinaryLibraryWorkspaceHost, workspace: CoreWorkspaceSession, window: NSWindow, locale: Locale
    ) async throws {
        let session = host.session
        try await sendCandidateCommand(#"/task create "Candidate task""#, in: window, locale: locale)
        try await sendCandidateCommand(#"/record create "Stored body" --title "Candidate record""#, in: window, locale: locale)
        let task = try #require(workspace.tasks.items.first)
        let record = try #require(workspace.records.items.first)
        try await verifyCandidateSearch(workspace, window: window, locale: locale,
            task: task.definition.reference.object, record: record.metadata.reference.object)
        try await closeLibraryAndVerifyRetiredWindowAction(host, window: window, locale: locale)
        let open = try #require(session.registry.action(for: "library.open") as? OrdinaryLibraryAction)
        _ = open.invoke()
        await session.work?.value
        let reopened = try #require(session.workspace)
        #expect(reopened !== workspace && reopened.library == workspace.library)
        #expect(reopened.tasks.items == [task] && reopened.records.items == [record])
    }

    private func closeLibraryAndVerifyRetiredWindowAction(_ host: OrdinaryLibraryWorkspaceHost, window: NSWindow, locale: Locale) async throws {
        let session = host.session
        let oldRegistry = session.registry, oldBuffer = session.commandBuffer
        let retired = try #require(oldRegistry.action(for: "win.close") as? WindowCloseAction)
        let mounted = host.window.mountLifetime.generation
        try await sendCandidateCommand("/library close", in: window, locale: locale)
        #expect(session.workspace == nil && host.window.mountLifetime.generation != mounted)
        let close = "/window close @current"
        oldBuffer.text = close
        guard case .command(let pipeline) = try CommandParser.parse(close) else {
            Issue.record("The retired action fixture must bind a window close")
            return
        }
        let bound = try CommandBinder.bind(pipeline, registrations: [retired.registration])
        let step = try #require(bound.steps.first)
        #expect(oldRegistry.action(for: "win.close") === retired)
        #expect(!(try retired.performCommand(step, source: close)).success)
        #expect(window.isVisible && oldBuffer.text == close)
        #expect(OrdinaryLibraryWorkspaceFixture.submit(close, in: session))
        #expect(!window.isVisible)
        host.show()
        try await SystemPageHost.settle(window)
    }

    private func verifyCandidateSearch(
        _ workspace: CoreWorkspaceSession, window: NSWindow, locale: Locale, task: ObjectRef, record: ObjectRef
    ) async throws {
        let search = try #require(workspace.search)
        try await sendCandidateCommand(#"/search query "Candidate""#, in: window, locale: locale)
        await search.pendingOperation?.value
        #expect(Set(search.items.map(\.object.object)) == [task, record])
        for object in [task, record] {
            let reference = "id:" + object.library.rawValue.uuidString + "/" + object.object.rawValue.uuidString
            try await sendCandidateCommand("/search open " + reference, in: window, locale: locale)
            await search.pendingOperation?.value
            #expect(workspace.preview?.object.owner.object == object)
            try await sendCandidateCommand("/content close", in: window, locale: locale)
        }
    }

    private func exerciseWindowReopen(
        candidate: OrdinaryLibraryWorkspaceHost, delegate: AppDelegate, workspace: CoreWorkspaceSession, window: NSWindow
    ) async throws {
        let current = try #require(candidate.session.workspace)
        #expect(current.library == workspace.library)
        current.tasks.createTitle = "Preserve current draft"
        window.performClose(nil)
        try await SystemPageHost.settle(window)
        #expect(!window.isVisible && candidate.session.workspace === current)
        #expect(!delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
        try await SystemPageHost.settle(window)
        #expect(candidate.window.hostedWindow === window && window.isVisible && candidate.session.workspace === current)
        #expect(current.tasks.createTitle == "Preserve current draft")
        current.tasks.createTitle = ""
    }

    private func sendCandidateCommand(_ text: String, in window: NSWindow, locale: Locale) async throws {
        try await SystemPageHost.settle(window)
        let input = try #require(SettingsButtonTestSupport.elements(window.contentView).compactMap { $0 as? DaybookAppKitTextField }.first {
            $0.placeholderString == L10n.string("content.search.currentList", locale: locale)
        })
        try #require(window.makeFirstResponder(input))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(text, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SettingsButtonTestSupport.key(36, in: window)
    }
}
