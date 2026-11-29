import AppKit
import ApplicationCore
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow))
@MainActor struct WindowGeometryActionTests {
    @Test func dailyCommandsSeparateSizeFromTargetAndReportTheNativeMinimumAndPreset() throws {
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { registry.reset() }
        let closed = GeometryTestWindow("window.closed", registry: registry)
        let current = GeometryTestWindow("window.geometry-current", registry: registry)
        let explicit = GeometryTestWindow("window.geometry-other", registry: registry)
        let window = current.attach()
        let other = explicit.attach()
        let originalOther = contentSize(other)
        let actions = makeActions(registry)
        let context = ActionContext(activeWindowID: current.windowID)

        let minimum = actions.executeCLI("/win-size 240x180", context: context)
        #expect(minimum.isSuccess)
        #expect(contentSize(window) == current.minimumContentSize && contentSize(other) == originalOther)
        #expect(minimum.message?.contains("420 × 320") == true)
        #expect(actions.executeCLI("/window-size --preset tall --target window.geometry-other", context: context).isSuccess)
        #expect(contentSize(other) == NSSize(width: 1000, height: 920))
        #expect(actions.executeCLI("window.geometry-other > resize 760*560", context: context).isSuccess)
        #expect(contentSize(other) == NSSize(width: 760, height: 560))

        for rejected in ["/resize 800x600 --target missing", "/resize 800x600 --target #1",
                         "/resize 800x600 --target geometry", "/resize 800x600 --all",
                         "/resize nanx600", "/resize infx600", "/resize 1e20x600", "/resize 800xx600",
                         "/center --target window.closed", "/center --target geometry"] {
            #expect(!actions.executeCLI(rejected, context: context).isSuccess)
        }
        #expect(!actions.executeCLI("/resize 800x600", context: .init(activeWindowID: "window.missing")).isSuccess)
        #expect(closed.hostedWindow == nil && contentSize(window) == current.minimumContentSize)
        #expect(contentSize(other) == NSSize(width: 760, height: 560))

        window.rejectsResize = true
        #expect(actions.executeCLI("/resize 800x600", context: context).message
                    == localizedWindowFeedback(WindowGeometryFailure.resizeFailed.messageKey))
        let invalidScreen = makeActions(registry) { NSRect(x: 0, y: 0, width: CGFloat.infinity, height: 800) }
        #expect(invalidScreen.executeCLI("/resize 1e100x600", context: context).message
                    == localizedWindowFeedback(WindowGeometryFailure.sizeLimit.messageKey))
        #expect(contentSize(window) == current.minimumContentSize)

    }

    @Test func explicitLegacyTargetRequiresOneValuedOptionWithoutDiscardingLegalValues() {
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { registry.reset() }
        let first = GeometryTestWindow("window.first", registry: registry)
        let index = first.attach()
        let truth = GeometryTestWindow("window.true", registry: registry).attach()
        let yes = GeometryTestWindow("window.yes", registry: registry).attach()
        let original = [index.frame, truth.frame, yes.frame]
        let actions = makeActions(registry)
        let context = ActionContext(activeWindowID: first.windowID)

        #expect(!actions.executeCLI("/resize 700x500 --target", context: context).isSuccess)
        #expect(!actions.executeCLI("/center --target", context: context).isSuccess)
        #expect(!actions.executeCLI("/resize 700x500 --TARGET=true --target yes", context: context).isSuccess)
        #expect(!actions.executeCLI("/center --target true --target yes", context: context).isSuccess)
        #expect([index.frame, truth.frame, yes.frame] == original)

        #expect(actions.executeCLI("/resize 680x510 --target 1", context: context).isSuccess)
        #expect(actions.executeCLI("/resize 700x500 --target true", context: context).isSuccess)
        #expect(actions.executeCLI("/resize 720x540 --target yes", context: context).isSuccess)
        #expect(contentSize(index) == NSSize(width: 680, height: 510))
        #expect(contentSize(truth) == NSSize(width: 700, height: 500))
        #expect(contentSize(yes) == NSSize(width: 720, height: 540))
    }

    @Test func centerMovesTheActualFrameWithoutChangingItsSizeAndRejectsMissingScreens() throws {
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { registry.reset() }
        let owner = GeometryTestWindow("window.geometry-center", registry: registry)
        let window = owner.attach()
        let visibleFrame = try #require(AppWindows.activeScreenVisibleFrame())
        let start = window.frame
        let actions = makeActions(registry) { visibleFrame }
        #expect(!owner.supportsPinning)
        window.rejectsMove = true
        #expect(!actions.executeCLI("/center-window window.geometry-center", context: .init()).isSuccess)
        #expect(window.frame == start)
        window.rejectsMove = false
        #expect(actions.executeCLI("/center-window window.geometry-center", context: .init()).isSuccess)
        let centered = AppWindows.centeredFrame(size: start.size, in: visibleFrame)
        #expect(window.frame == centered)
        #expect(window.frame != start)
        let actual = window.frame

        let missingScreen = makeActions(registry) { nil }
        #expect(!missingScreen.executeCLI("/win-center", context: .init(activeWindowID: owner.windowID)).isSuccess)
        #expect(!AppWindows.centerWindow(window, in: nil))
        #expect(window.frame == actual)
        let empty = makeActions(WindowRegistry(activationPolicyHandler: { _ in }))
        #expect(!empty.executeCLI("/center", context: .init()).isSuccess)
        #expect(!empty.executeCLI("/resize compact", context: .init()).isSuccess)
    }

    @Test func coreGeometryIsScopedToTheRegisteredMountAndCarriesFormattedContentDimensions() throws {
        let fixture = try CoreSearchFixture()
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { fixture.close(); registry.reset() }
        let owner = GeometryTestWindow("window.geometry-core", registry: registry)
        let outside = GeometryTestWindow("window.geometry-outside", registry: registry)
        let window = owner.attach()
        let other = outside.attach()
        let startOutside = other.frame
        let visible = try #require(AppWindows.activeScreenVisibleFrame())
        #expect(!fixture.command("/window resize 510x420"))

        fixture.workspace.installWindowGeometry(registry: registry, windows: [owner], current: owner, visibleFrame: { visible })
        #expect(fixture.command("/window resize 240x180 --target @current"))
        let session = fixture.task.session
        #expect(contentSize(window) == owner.minimumContentSize && session.commandDraft.isEmpty)
        #expect(session.messageKey == "window.geometry.resized" && session.messageArguments == ["420", "320"])
        #expect(session.feedbackText(locale: Locale(identifier: "en")).contains("420 × 320"))
        #expect(session.feedbackText(locale: Locale(identifier: "zh-Hans")).contains("窗口内容尺寸"))
        let previousSize = window.frame.size
        #expect(fixture.command("/窗口 居中 @current"))
        #expect(window.frame == AppWindows.centeredFrame(size: previousSize, in: visible))
        #expect(session.messageArguments.isEmpty)

        let rejected = "/window resize 700x560 --target window.geometry-outside"
        #expect(!fixture.command(rejected))
        #expect(other.frame == startOutside && session.commandDraft == rejected)
        let frame = window.frame
        owner.markWindowClosedInRegistry()
        owner.attachHostedWindow(window)
        #expect(!fixture.command("/窗口 尺寸 810x560"))
        #expect(session.messageKey == ManagedWindowFailure.changed.messageKey && window.frame == frame)
        #expect(session.commandDraft == "/窗口 尺寸 810x560")

        fixture.workspace.installWindowGeometry(registry: registry, windows: [owner], current: owner, visibleFrame: { nil })
        #expect(!fixture.command("/window center @current"))
        #expect(session.messageKey == WindowGeometryFailure.noScreen.messageKey && window.frame == frame)
        #expect(session.commandDraft == "/window center @current")
        window.afterResize = { session.commandDraft = "later Core input" }
        #expect(fixture.command("/窗口 尺寸 --preset 紧凑"))
        #expect(contentSize(window) == NSSize(width: 900, height: 620) && session.commandDraft == "later Core input")
    }

    @Test func dailyGeometryAcknowledgesOnlyItsOwnInputAfterPlatformWork() throws {
        let fixture = try UnifiedSearchResultsFixture()
        defer { fixture.stop() }
        let owner = GeometryTestWindow("window.geometry-buffer", registry: .shared)
        let window = owner.attach()
        defer { owner.detachHostedWindow(); owner.registry.unregister(owner) }
        let bridge = fixture.controller.cliSession
        let context = ActionContext(activeWindowID: owner.windowID)

        let invalid = try #require(fixture.controller.publishOperation(text: "/resize 1e20x600"))
        #expect(!bridge.execute(text: invalid.text, context: context, controller: fixture.controller, source: invalid).isSuccess)
        #expect(fixture.controller.buffer.text == invalid.text)
        let initial = try #require(fixture.controller.publishOperation(text: "/resize 800x600"))
        #expect(bridge.execute(text: initial.text, context: context, controller: fixture.controller, source: initial).isSuccess)
        #expect(fixture.controller.buffer.text.isEmpty)
        let resize = try #require(fixture.controller.publishOperation(text: "/resize 830x620"))
        window.afterResize = { fixture.controller.replaceOperationInputText("later daily input") }
        #expect(bridge.execute(text: resize.text, context: context, controller: fixture.controller, source: resize).isSuccess)
        #expect(contentSize(window) == NSSize(width: 830, height: 620) && fixture.controller.buffer.text == "later daily input")
        #expect(!bridge.execute(text: initial.text, context: context, controller: fixture.controller, source: initial).isSuccess)
        #expect(contentSize(window) == NSSize(width: 830, height: 620))
    }

    @Test func coreGeometryRejectsChangedDeclarationAndRegistryOnTheSameMount() throws {
        let fixture = try CoreSearchFixture(), windows = WindowRegistry(activationPolicyHandler: { _ in })
        defer { fixture.close(); windows.reset() }
        let owner = GeometryTestWindow("window.geometry-replaced", registry: windows)
        let window = owner.attach(), initialFrame = window.frame, mount = owner.mountLifetime.generation
        let command = "/window resize 880x600", workspace = fixture.workspace
        var screenReads = 0
        fixture.workspace.installWindowGeometry(registry: windows, windows: [owner], current: owner, visibleFrame: {
            screenReads += 1
            workspace.installWindowGeometry(registry: windows, windows: [owner], current: owner, visibleFrame: { nil })
            return nil
        })
        let action = try #require(workspace.registry.action(for: "win.resize") as? WindowGeometryAction)
        let registration = action.registration
        let wrong = CommandRegistration(contract: .init(id: registration.contract.id, version: registration.contract.version + 1),
            syntax: registration.syntax)
        guard case .command(let parsed) = try CommandParser.parse(command) else { throw ManagedWindowFailure.invalid }
        let incorrect = try #require(CommandBinder.bind(parsed, registrations: [wrong]).steps.first)
        let exact = try #require(CommandBinder.bind(parsed, registrations: [registration]).steps.first)
        workspace.tasks.commandDraft = command
        #expect(!(try action.performCommand(incorrect, source: command)).success)
        #expect(window.frame == initialFrame && screenReads == 0 && workspace.tasks.commandDraft == command)
        #expect(!(try action.performCommand(exact, source: command)).success)
        #expect(window.frame == initialFrame && screenReads == 1 && workspace.tasks.commandDraft == command)
        #expect(!(try action.performCommand(exact, source: command)).success)
        #expect(screenReads == 1 && owner.mountLifetime.generation == mount)
        #expect(fixture.command(command) && contentSize(window) == NSSize(width: 880, height: 600))
    }

    private func makeActions(_ registry: WindowRegistry,
                             screen: @escaping @MainActor () -> NSRect? = { AppWindows.activeScreenVisibleFrame() }) -> ActionRegistry {
        let actions = ActionRegistry(historyStore: .inMemory(), registerBuiltins: false)
        actions.register([WindowGeometryAction(.resize, scope: .registered(registry), visibleFrame: screen),
                          WindowGeometryAction(.center, scope: .registered(registry), visibleFrame: screen)])
        return actions
    }

    private func contentSize(_ window: NSWindow) -> NSSize { window.contentRect(forFrameRect: window.frame).size }
}

@MainActor private final class GeometryTestWindow: BaseWindow {
    let identity: String
    override var windowID: String { identity }
    override var windowTitle: String { identity }
    override var supportsPinning: Bool { false }
    override var minimumContentSize: NSSize { .init(width: 420, height: 320) }

    init(_ identity: String, registry: WindowRegistry) {
        self.identity = identity
        super.init(registry: registry)
    }

    func attach() -> GeometryTestNativeWindow {
        let window = GeometryTestNativeWindow(contentRect: .init(x: 64, y: 88, width: 600, height: 480),
                                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentMinSize = minimumContentSize
        attachHostedWindow(window)
        return window
    }
}

@MainActor private final class GeometryTestNativeWindow: NSWindow {
    var afterResize: (() -> Void)?
    var rejectsResize = false
    var rejectsMove = false

    override func setContentSize(_ size: NSSize) {
        guard !rejectsResize else { return }
        super.setContentSize(size)
        afterResize?()
    }

    override func setFrameOrigin(_ point: NSPoint) {
        guard !rejectsMove else { return }
        super.setFrameOrigin(point)
    }
}
