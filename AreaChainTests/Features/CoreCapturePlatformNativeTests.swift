import AppKit
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreCapturePlatformNativeTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func explicitPlatformPanelAndActualControlHostReachTheFrozenActionPolicy(language: String, scheme: ColorScheme) async throws {
        let fixture = try PlatformActionFixture(); defer { fixture.close() }
        for minimum in [false, true] {
            fixture.workspace.navigation.selectedTab = .attachments
            let size = minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
            let host = try CoreTaskNativeHost(data: fixture.fixture.task, language: language, scheme: scheme, size: size, workspace: fixture.workspace)
            defer { host.close() }
            try await SystemPageHost.settle(host.window)
            let id = try #require(UInt32(exactly: host.window.windowNumber))
            #expect(fixture.capture.policy.controlWindowIDs == [id])
            let other = NSWindow(contentRect: .init(x: 0, y: 0, width: 80, height: 80), styleMask: [], backing: .buffered, defer: false)
            other.isReleasedWhenClosed = false; other.orderBack(nil); defer { other.close() }
            let otherID = try #require(UInt32(exactly: other.windowNumber))
            fixture.backend.windows = [id, otherID].map {
                .init(id: $0, processID: ProcessInfo.processInfo.processIdentifier, identityFrame: .init(x: 0, y: 0, width: 8, height: 8),
                    captureContentRect: .init(x: 0, y: 0, width: 8, height: 8), nativeScale: 1, pixelWidth: 8, pixelHeight: 8)
            }
            #expect(!fixture.command("/capture platform-sources")); await fixture.capture.work?.value
            try await SystemPageHost.settle(host.window)
            let text = try host.strings(identifier: "capture.platform.sources")
            #expect(text.contains(L10n.string("capture.platform.scope", locale: host.locale)))
            #expect(text.contains(L10n.string("capture.action.platform-sources", locale: host.locale)))
            #expect(text.contains(L10n.string("capture.platform.ready", locale: host.locale)))
            #expect(text.contains(L10n.string("capture.platform.captureRegion", locale: host.locale)))
            #expect(text.contains(L10n.string("capture.platform.controlWindow", locale: host.locale)))
            let snapshot = try #require(fixture.capture.platformSnapshot), display = try #require(snapshot.surfaces.first)
            #expect(!fixture.workspace.invokeCapture(.display, input: .init(target: .display(display), origin: .platform,
                directoryGeneration: snapshot.generation)))
            await fixture.capture.work?.value
            let request = try #require(fixture.backend.captures.last)
            guard case .display(_, _, let excluded) = request else { Issue.record("expected display capture plan"); return }
            #expect(excluded == [id] && !excluded.contains(otherID))
            let target = try #require(snapshot.windows.first { $0.id == id })
            #expect(!fixture.workspace.invokeCapture(.window, input: .init(target: .window(target), origin: .platform,
                directoryGeneration: snapshot.generation)))
            await fixture.capture.work?.value
            #expect(fixture.backend.captures.last == .window(fixture.backend.windows[0]))
            #expect(fixture.capture.policy.exclusions(for: .window(target)).isEmpty)
            if language == "en", scheme == .light, !minimum { try host.attachPNG("capture-platform-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("capture-platform-zh-dark-minimum") }
            host.close(); try await SystemPageHost.settle(host.window)
            #expect(!fixture.capture.policy.controlWindowIDs.contains(id))
        }
    }
}

@Suite(.serialized) @MainActor
struct CoreCapturePlatformInputTests {
    @Test func regionInputProtectsCompositionAndUndoBeforeExplicitPlatformDispatch() async throws {
        let fixture = try PlatformActionFixture(); defer { fixture.close() }
        fixture.workspace.navigation.selectedTab = .attachments
        let retainedName = "Capture name retained"
        fixture.capture.name = retainedName
        let host = try CoreTaskNativeHost(data: fixture.fixture.task, workspace: fixture.workspace); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let id = try #require(UInt32(exactly: host.window.windowNumber))
        fixture.backend.windows = [.init(id: id, processID: ProcessInfo.processInfo.processIdentifier,
            identityFrame: .init(x: 0, y: 0, width: 8, height: 8), captureContentRect: .init(x: 0, y: 0, width: 8, height: 8),
            nativeScale: 1, pixelWidth: 8, pixelHeight: 8)]
        #expect(!fixture.command("/capture platform-sources")); await fixture.capture.work?.value
        try await SystemPageHost.settle(host.window)
        let field = try #require(fields(host.window.contentView).first {
            $0.placeholderString == L10n.string("capture.platform.region", locale: host.locale)
        })
        let nameField = try #require(fields(host.window.contentView).first { $0.stringValue == retainedName })
        try await SettingsButtonTestSupport.reveal(field, in: host.window)
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("-3,-3,2,2", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        editor.setMarkedText("组合", selectedRange: .init(location: 2, length: 0), replacementRange: .init(location: editor.string.utf16.count, length: 0))
        #expect(field.performKeyEquivalent(with: try host.returnEvent(command: true)))
        #expect(editor.hasMarkedText() && fixture.capture.work == nil && fixture.backend.captures.isEmpty)
        #expect(fixture.capture.name == retainedName && nameField.stringValue == retainedName)
        editor.unmarkText()
        editor.insertText("-3,-3,2,2", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
        let undo = try #require(editor.undoManager); undo.removeAllActions(); editor.breakUndoCoalescing()
        editor.insertText("3", replacementRange: .init(location: editor.string.utf16.count - 1, length: 1))
        try await SystemPageHost.settle(host.window)
        #expect(editor.string == "-3,-3,2,3")
        #expect(fixture.capture.name == retainedName && nameField.stringValue == retainedName)
        undo.undo(); try await SystemPageHost.settle(host.window)
        #expect(editor.string == "-3,-3,2,2")
        #expect(fixture.capture.name == retainedName && nameField.stringValue == retainedName)
        undo.redo(); try await SystemPageHost.settle(host.window)
        #expect(editor.string == "-3,-3,2,3")
        #expect(fixture.capture.name == retainedName && nameField.stringValue == retainedName)
        #expect(field.performKeyEquivalent(with: try host.returnEvent(command: true)))
        await fixture.capture.work?.value
        let captured = try #require(fixture.capture.session.current)
        #expect(captured.request.target == fixture.capture.regionTarget(.init(x: -3, y: -3, width: 2, height: 3), origin: .platform))
        #expect(fixture.capture.name == retainedName && nameField.stringValue == retainedName)
        #expect(captured.frames[0].image.width == 2 && captured.frames[0].image.height == 3 && fixture.backend.captures.count == 1)
    }
    private func fields(_ view: NSView?) -> [DaybookAppKitTextField] {
        guard let view else { return [] }
        return (view as? DaybookAppKitTextField).map { [$0] } ?? view.subviews.flatMap { fields($0) }
    }
}
