import AppKit
import ApplicationCore
import CoreContracts
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreCaptureNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func durableCaptureRecoveryRemainsInTheResourcePageWithAllRequestIdentityAndButtons(language: String, scheme: ColorScheme) async throws {
        let data = try await CoreCaptureNativeData(restored: true); defer { data.close() }
        let journal = try #require(data.capture.journals.first)
        for minimum in [false, true] {
            let size = minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
            let host = try CoreTaskNativeHost(data: data.fixture.task, language: language, scheme: scheme, size: size, workspace: data.workspace)
            defer { host.close() }
            try await SystemPageHost.settle(host.window)
            if language == "en", scheme == .light, !minimum { try host.attachPNG("capture-recovery-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("capture-recovery-zh-dark-minimum") }
            let strings = try host.strings(identifier: "capture.panel")
            #expect(strings.contains(L10n.string("capture.title", locale: host.locale)))
            #expect(strings.contains(L10n.string("capture.unverified", locale: host.locale)))
            #expect(strings.contains(journal.reference.request.rawValue.uuidString))
            #expect(strings.contains(journal.reference.invocation.rawValue.uuidString))
            #expect(strings.contains(L10n.string("capture.action.resolve", locale: host.locale)))
            #expect(strings.contains(L10n.string("capture.action.retry", locale: host.locale)))
            let buttons = try host.strings(role: "AXButton")
            #expect(buttons.contains(L10n.string("capture.action.display", locale: host.locale)))
            #expect(buttons.contains(L10n.string("capture.action.window", locale: host.locale)))
            #expect(buttons.contains(L10n.string("capture.action.region", locale: host.locale)))
            try SystemPageHost.assertContained(["syntax.workspace.header.bounds", "syntax.workspace.search.bounds",
                                                "syntax.workspace.actions.bounds"], in: host.window)
            #expect(host.window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == (scheme == .dark ? .darkAqua : .aqua))
        }
    }
}

@Suite(.serialized) @MainActor
struct CoreCaptureNativeInputTests {
    @Test func captureNameProtectsMarkedTextAndNativeUndoBeforeExplicitSave() async throws {
        let data = try await CoreCaptureNativeData(restored: false); defer { data.close() }
        let host = try CoreTaskNativeHost(data: data.fixture.task, workspace: data.workspace); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let field = try #require(host.fields.first { $0.stringValue == "Capture input" })
        try await SettingsButtonTestSupport.reveal(field, in: host.window)
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setSelectedRange(.init(location: editor.string.utf16.count, length: 0))
        editor.setMarkedText("组合", selectedRange: .init(location: 2, length: 0), replacementRange: .init(location: NSNotFound, length: 0))
        #expect(field.performKeyEquivalent(with: try host.returnEvent(command: true)))
        let beforeSave = try data.fixture.task.store.listResources(limit: 10, after: nil)
        #expect(editor.hasMarkedText() && data.capture.work == nil && beforeSave.items.isEmpty)
        editor.unmarkText(); try await SystemPageHost.settle(host.window)
        let baseline = editor.string, undo = try #require(editor.undoManager)
        undo.removeAllActions(); editor.breakUndoCoalescing()
        editor.insertText(" typed", replacementRange: .init(location: editor.string.utf16.count, length: 0))
        try await SystemPageHost.settle(host.window)
        #expect(data.capture.name == baseline + " typed")
        undo.undo(); try await SystemPageHost.settle(host.window)
        #expect(editor.string == baseline && data.capture.name == baseline)
        undo.redo(); try await SystemPageHost.settle(host.window)
        #expect(editor.string == baseline + " typed" && data.capture.name == editor.string)
        #expect(field.performKeyEquivalent(with: try host.returnEvent(command: true)))
        await data.capture.work?.value
        let saved = try data.fixture.task.store.listResources(limit: 10, after: nil)
        #expect(saved.items.count == 1 && saved.items.first?.metadata.name == baseline + " typed")
    }
}

@MainActor private final class CoreCaptureNativeData {
    let fixture: CoreResourceWorkspaceFixture
    let workspace: CoreWorkspaceSession
    let capture: CoreCaptureWorkspace
    init(restored: Bool) async throws {
        fixture = try CoreResourceWorkspaceFixture()
        let scene = CoreSyntheticCaptureScene(), provider = scene.provider()
        let session = CoreCaptureSession(provider: provider, limits: scene.limits)
        try session.capture(target: scene.targets[2], policy: .init()); await session.work?.value
        let batch = try #require(session.current)
        let bridge = CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library)
        if restored { _ = try await bridge.prepare(batch, name: "Durable native capture / 耐久原生截图") }
        capture = CoreCaptureWorkspace(session: restored ? CoreCaptureSession(provider: provider, limits: scene.limits) : session,
            bridge: restored ? CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library) : bridge,
            targets: scene.targets, policy: .init())
        capture.name = "Capture input"
        if restored { try capture.reload(); await capture.work?.value }
        workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources, capture: capture)
        workspace.navigation.selectedTab = .attachments
    }
    func close() { workspace.cancelSearchBeforeStoreClose(); fixture.close() }
}
