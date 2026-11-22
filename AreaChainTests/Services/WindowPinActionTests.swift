import AppKit
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow))
@MainActor struct WindowPinActionTests {
    @Test func dailyButtonAndCommandToggleOneRealWindowAndPreserveLaterInput() throws {
        let fixture = try UnifiedSearchResultsFixture()
        defer { fixture.stop() }
        let owner = PinTestWindow("window.synthetic.pin-button", registry: .shared)
        let native = owner.attach()
        defer { owner.detachHostedWindow(); owner.registry.unregister(owner) }
        let target = try #require(ManagedWindowTarget(owner))
        let bridge = fixture.controller.cliSession
        let context = ActionContext(activeWindowID: owner.windowID)

        try #expect(WindowPinAction.dailyButton(target))
        #expect(native.level == .floating && owner.isPinned)
        let unpin = try #require(fixture.controller.publishOperation(text: "/unpin-window"))
        #expect(bridge.execute(text: unpin.text, context: context, controller: fixture.controller, source: unpin).isSuccess)
        #expect(native.level == .normal && !owner.isPinned && fixture.controller.buffer.text.isEmpty)

        let pin = try #require(fixture.controller.publishOperation(text: "/win-pin"))
        owner.afterPin = { fixture.controller.replaceOperationInputText("后来输入") }
        #expect(bridge.execute(text: pin.text, context: context, controller: fixture.controller, source: pin).isSuccess)
        #expect(native.level == .floating && owner.isPinned && fixture.controller.buffer.text == "后来输入")
        #expect(!bridge.execute(text: unpin.text, context: context, controller: fixture.controller, source: unpin).isSuccess)
        #expect(native.level == .floating)
        try #expect(!WindowPinAction.dailyButton(target))
        #expect(native.level == .normal && !owner.isPinned)
    }

    @Test func legacySelectorRetainsPositionsAndRejectsAmbiguityAndUnsupportedTargets() throws {
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { registry.reset() }
        let closed = PinTestWindow("window.closed", registry: registry)
        let first = PinTestWindow("window.duplicate", title: "window.closed synthetic", registry: registry)
        let second = PinTestWindow("window.DUPLICATE", registry: registry)
        let unavailable = PinTestWindow("window.blocked", supportsPinning: false, registry: registry)
        let native = first.attach(), other = second.attach(), blocked = unavailable.attach()
        let actions = ActionRegistry(historyStore: .inMemory(), registerBuiltins: false)
        actions.register([WindowPinAction(pin: true, scope: .registered(registry)),
                          WindowPinAction(pin: false, scope: .registered(registry))])
        let context = ActionContext(activeWindowID: first.windowID)

        for invalid in ["/pin --target #1", "/pin --target window.closed", "/pin --target ' window.duplicate '",
                        "/pin --all", "/pin --target window.blocked", "/pin --target nonexistent"] {
            #expect(!actions.executeCLI(invalid, context: context).isSuccess)
        }
        #expect(closed.hostedWindow == nil && native.level == .normal && other.level == .normal && blocked.level == .normal)
        #expect(actions.executeCLI("/top 2", context: context).isSuccess)
        #expect(native.level == .floating && other.level == .normal)
        #expect(actions.executeCLI("window.closed synthetic > untop", context: context).isSuccess)
        #expect(native.level == .normal)
    }

    @Test func dailyPinRequiresOneValuedTargetOption() {
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { registry.reset() }
        let owner = PinTestWindow("window.synthetic.truth", title: "true", registry: registry)
        let native = owner.attach()
        let other = PinTestWindow("window.synthetic.yes", title: "yes", registry: registry).attach()
        let actions = ActionRegistry(historyStore: .inMemory(), registerBuiltins: false)
        actions.register([WindowPinAction(pin: true, scope: .registered(registry)),
                          WindowPinAction(pin: false, scope: .registered(registry))])
        let context = ActionContext(activeWindowID: owner.windowID)
        #expect(!actions.executeCLI("/pin --target", context: context).isSuccess)
        #expect(!actions.executeCLI("/pin --target true --TARGET=yes", context: context).isSuccess)
        #expect(native.level == .normal && other.level == .normal)
        #expect(actions.executeCLI("/pin --target true", context: context).isSuccess)
        #expect(native.level == .floating)
        #expect(!actions.executeCLI("/unpin --target", context: context).isSuccess)
        #expect(native.level == .floating)
        #expect(actions.executeCLI("/unpin --target true", context: context).isSuccess)
        #expect(native.level == .normal)
    }

    @Test func coreCommandsRequireTheInjectedWindowAndAcknowledgeOnlyAnActualChangeOfLevel() throws {
        let fixture = try CoreSearchFixture()
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { fixture.close(); registry.reset() }
        let owner = PinTestWindow("window.owned", registry: registry)
        let outside = PinTestWindow("window.outside", registry: registry)
        let unavailable = PinTestWindow("window.blocked", supportsPinning: false, registry: registry)
        let native = owner.attach(), other = outside.attach(), blocked = unavailable.attach()
        #expect(!fixture.command("/window pin @current"))
        #expect(native.level == .normal)

        fixture.workspace.installWindowPinning(registry: registry, windows: [owner, unavailable], current: owner)
        #expect(fixture.command("/window pin --target window.owned"))
        #expect(native.level == .floating && owner.isPinned && fixture.task.session.commandDraft.isEmpty)
        #expect(fixture.command("/窗口 取消置顶 @current"))
        #expect(native.level == .normal && !owner.isPinned)

        for invalid in ["/window pin window.outside", "/window pin window.blocked", "/window pin --all",
                        "/window pin --all @current", #"/window pin "@current""#] {
            #expect(!fixture.command(invalid))
            #expect(fixture.task.session.commandDraft == invalid)
        }
        #expect(other.level == .normal && blocked.level == .normal)
        owner.skipsPlatformWrite = true
        #expect(!fixture.command("/win-pin @current"))
        #expect(fixture.task.session.messageKey == WindowPinFailure.failed.messageKey)
        #expect(native.level == .normal && fixture.task.session.commandDraft == "/win-pin @current")

        owner.skipsPlatformWrite = false
        owner.afterPin = { fixture.task.session.commandDraft = "直接编辑的后来输入" }
        #expect(fixture.command("/win-pin @current"))
        #expect(native.level == .floating && fixture.task.session.commandDraft == "直接编辑的后来输入")
    }

    @Test func retainedTargetsCannotReachReopenedOrReplacedWindows() throws {
        let fixture = try CoreSearchFixture()
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { fixture.close(); registry.reset() }
        let owner = PinTestWindow("window.held", registry: registry)
        let native = owner.attach()
        let captured = try #require(ManagedWindowTarget(owner))
        let action = WindowPinAction(pin: true, scope: .registered(registry))
        fixture.workspace.installWindowPinning(registry: registry, windows: [owner], current: owner)

        owner.markWindowClosedInRegistry()
        owner.attachHostedWindow(native)
        #expect(throws: ManagedWindowFailure.changed) { try action.apply(captured) }
        #expect(!fixture.command("/window pin @current"))
        #expect(fixture.task.session.messageKey == ManagedWindowFailure.changed.messageKey && native.level == .normal)
        fixture.workspace.installWindowPinning(registry: registry, windows: [owner], current: owner)
        let reopened = try #require(ManagedWindowTarget(owner))
        #expect(fixture.command("/window pin @current"))
        #expect(native.level == .floating)

        let successor = PinTestWindow(owner.windowID, registry: registry)
        let replacement = successor.attach()
        #expect(!fixture.command("/window unpin @current"))
        #expect(replacement.level == .normal && native.level == .floating)
        registry.register(owner)
        #expect(throws: ManagedWindowFailure.changed) { try action.apply(reopened) }
        successor.detachHostedWindow()
    }
}

@MainActor private final class PinTestWindow: BaseWindow {
    private let identity: String
    private let title: String
    private let pinnable: Bool
    var skipsPlatformWrite = false
    var afterPin: (() -> Void)?
    override var windowID: String { identity }
    override var windowTitle: String { title }
    override var supportsPinning: Bool { pinnable }

    init(_ id: String, title: String = "Synthetic window", supportsPinning: Bool = true, registry: WindowRegistry) {
        identity = id; self.title = title; pinnable = supportsPinning
        super.init(registry: registry)
    }

    func attach() -> NSWindow {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        attachHostedWindow(window)
        return window
    }

    override func setPinned(_ pinned: Bool) {
        if skipsPlatformWrite { return }
        super.setPinned(pinned)
        afterPin?()
    }
}
