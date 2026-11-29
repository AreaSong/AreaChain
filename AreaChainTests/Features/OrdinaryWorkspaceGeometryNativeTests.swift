import AppKit
import ApplicationCore
import CoreContracts
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct OrdinaryWorkspaceGeometryNativeTests {
    @Test(arguments: ["en", "zh-Hans"])
    func geometryFollowsTheOwnedWindowAcrossEmptySlotAndLibraryMounts(language: String) async throws {
        let f = try OrdinaryLibraryWorkspaceFixture(), delegate = AppDelegate()
        let defaults = try #require(UserDefaults(suiteName: "AreaChain.OrdinaryGeometry." + UUID().uuidString))
        let prefs = AppPreferences(defaults: defaults)
        prefs.language = language == "en" ? .english : .chinese
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let host = try delegate.installOrdinaryWorkspaceCandidate(slot: f.slot, preferences: prefs, registry: registry)
        let other = GeometryUnownedWindow(registry: registry)
        let outside = NSWindow(contentRect: NSRect(x: 140, y: 100, width: 510, height: 360),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        outside.isReleasedWhenClosed = false
        other.attachHostedWindow(outside)
        let outsideFrame = outside.frame
        let activation = NSApp.activationPolicy()
        defer {
            host.session.commandBuffer.text = ""
            _ = host.prepareToTerminate()
            if let window = host.window.hostedWindow { SystemPageHost.release(window) }
            other.detachHostedWindow()
            SystemPageHost.release(outside)
            registry.reset()
            NSApp.setActivationPolicy(activation)
        }

        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let window = try #require(host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        let session = host.session, locale = prefs.resolvedLocale
        let resize = language == "en" ? "/window resize" : "/窗口 尺寸"
        let center = language == "en" ? "/window center" : "/窗口 居中"
        #expect(session.workspace == nil && session.registry.action(for: "win.pin") == nil)
        try await verifyGeometry(window, session: session, locale: locale, resize: resize + " 240x180", center: center,
            size: host.window.minimumContentSize)
        let empty = try ticket(session, command: resize + " 850x540")
        try await enter("/library create", session: session, in: window, locale: locale)
        await session.work?.value
        let active = try #require(session.workspace)
        let library = active.library
        #expect(host.window.hostedWindow === window && session.registry.action(for: "win.pin") == nil)
        let frame = window.frame
        try reject(empty, in: session, window: window, currentText: "New library input")
        #expect(window.frame == frame)
        try await verifyGeometry(window, session: session, locale: locale, resize: resize + " 850x540", center: center,
            size: .init(width: 850, height: 540))
        try await verifyRemounts(host, window: window, locale: locale, resize: resize, library: library)

        let rejected = resize + " 900x620 --target window.geometry-unowned"
        let beforeRejected = window.frame
        try await enter(rejected, session: session, in: window, locale: locale)
        #expect(session.commandBuffer.text == rejected && outside.frame == outsideFrame && window.frame == beforeRejected)
        #expect(session.workspace?.tasks.messageKey == ManagedWindowFailure.missing.messageKey && window.level == .normal)
        try await enter("/library close", session: session, in: window, locale: locale)
        #expect(session.workspace == nil)
    }

    private func verifyRemounts(_ host: OrdinaryLibraryWorkspaceHost, window: NSWindow, locale: Locale, resize: String,
                               library: LibraryID) async throws {
        let session = host.session
        let beforeHide = try ticket(session, command: resize + " 880x550")
        try await enter("/window close @current", session: session, in: window, locale: locale)
        try #require(!window.isVisible && session.workspace != nil)
        host.show()
        try await NativeSyntaxUI.prepareFocus(in: window)
        #expect(host.window.hostedWindow === window && window.isVisible)
        try reject(beforeHide, in: session, window: window, currentText: "New window input")
        try await enter(resize + " 900x570", session: session, in: window, locale: locale)
        #expect(contentSize(window) == NSSize(width: 900, height: 570) && session.commandBuffer.text.isEmpty)

        let beforeClose = try ticket(session, command: resize + " 820x510")
        try await enter("/library close", session: session, in: window, locale: locale)
        try #require(session.workspace == nil && window.isVisible)
        try await enter("/library open", session: session, in: window, locale: locale)
        await session.work?.value
        #expect(session.workspace?.library == library && host.window.hostedWindow === window)
        try reject(beforeClose, in: session, window: window, currentText: "Reopened library input")
        try await enter(resize + " 890x560", session: session, in: window, locale: locale)
        #expect(contentSize(window) == NSSize(width: 890, height: 560) && session.commandBuffer.text.isEmpty)
    }

    private func verifyGeometry(_ window: NSWindow, session: OrdinaryLibraryWorkspaceSession, locale: Locale,
                                resize: String, center: String, size: NSSize) async throws {
        let originalSize = contentSize(window)
        try await enter(resize, session: session, in: window, locale: locale)
        let result = contentSize(window)
        #expect(session.commandBuffer.text.isEmpty)
        #expect(window.isKeyWindow && window.firstResponder is NSTextView)
        if session.workspace == nil {
            // 带工具栏的通顶窗口可返回大于配置下限的原生内容区。
            #expect(result.width == max(size.width, window.contentMinSize.width))
            #expect(result.height >= max(size.height, window.contentMinSize.height))
            #expect(result.width < originalSize.width && result.height < originalSize.height)
            try await verifyEmptyFeedback(window, session: session, locale: locale, size: result)
        } else { #expect(result == size) }
        let visible = try #require(window.screen?.visibleFrame)
        window.setFrameOrigin(.init(x: visible.minX + 12, y: visible.minY + 16))
        let before = window.frame
        let expected = AppWindows.centeredFrame(size: before.size, in: visible)
        try await enter(center + " @current", session: session, in: window, locale: locale)
        let actual = window.frame
        let tolerance = 1 / max(window.backingScaleFactor, 1)
        #expect(abs(actual.minX - expected.minX) <= tolerance && abs(actual.minY - expected.minY) <= tolerance)
        #expect(actual.size == before.size && actual.origin != before.origin && session.commandBuffer.text.isEmpty)
        #expect(window.isKeyWindow && window.firstResponder is NSTextView)
    }

    private func verifyEmptyFeedback(_ window: NSWindow, session: OrdinaryLibraryWorkspaceSession, locale: Locale, size: NSSize) async throws {
        try await SystemPageHost.settle(window)
        let dimensions = [String(Int(size.width)), String(Int(size.height))]
        #expect(session.messageKey == "window.geometry.resized" && session.messageArguments == dimensions)
        let feedback = try #require(SettingsButtonTestSupport.elements(window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "library.feedback"
        })
        let labels = ["accessibilityValue", "accessibilityLabel", "accessibilityTitle"].compactMap {
            SettingsButtonTestSupport.value(feedback, $0) as? String
        }
        #expect(labels.contains(L10n.format("window.geometry.resized", locale: locale, arguments: dimensions)))
    }

    private func reject(_ ticket: GeometryCommandTicket, in session: OrdinaryLibraryWorkspaceSession, window: NSWindow,
                        currentText: String) throws {
        let before = window.frame
        ticket.buffer.text = ticket.command
        if ticket.buffer !== session.commandBuffer {
            #expect(ticket.registry.action(for: "win.resize") === ticket.action)
            session.commandBuffer.text = currentText
        }
        let current = session.commandBuffer.text
        #expect(!(try ticket.action.performCommand(ticket.step, source: ticket.command)).success)
        #expect(ticket.buffer.text == ticket.command && session.commandBuffer.text == current)
        #expect(window.frame == before)
    }

    private func ticket(_ session: OrdinaryLibraryWorkspaceSession, command: String) throws -> GeometryCommandTicket {
        let registry = session.registry
        let action = try #require(registry.action(for: "win.resize") as? WindowGeometryAction)
        guard case .command(let pipeline) = try CommandParser.parse(command) else { throw ManagedWindowFailure.invalid }
        let step = try #require(CommandBinder.bind(pipeline, registrations: [action.registration]).steps.first)
        return .init(registry: registry, buffer: session.commandBuffer, action: action, step: step, command: command)
    }

    private func enter(_ command: String, session: OrdinaryLibraryWorkspaceSession, in window: NSWindow, locale: Locale) async throws {
        try await SystemPageHost.settle(window)
        let key: String.LocalizationValue = session.workspace == nil ? "library.command" : "content.search.currentList"
        let field = try #require(SettingsButtonTestSupport.elements(window.contentView).compactMap { $0 as? DaybookAppKitTextField }.first {
            $0.placeholderString == L10n.string(key, locale: locale)
        })
        try #require(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(command, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SettingsButtonTestSupport.key(36, in: window)
    }

    private func contentSize(_ window: NSWindow) -> NSSize { window.contentRect(forFrameRect: window.frame).size }
}

@MainActor private struct GeometryCommandTicket {
    let registry: ActionRegistry
    let buffer: CoreCommandBuffer
    let action: WindowGeometryAction
    let step: BoundCommandStep
    let command: String
}

@MainActor private final class GeometryUnownedWindow: BaseWindow {
    override var windowID: String { "window.geometry-unowned" }
}
