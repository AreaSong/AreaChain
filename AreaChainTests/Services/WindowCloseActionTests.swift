import AppKit
import ApplicationCore
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow))
@MainActor struct WindowCloseActionTests {
    @Test func explicitCloseUsesNativeProofAndRejectsAmbiguousAndInvalidCommands() {
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { registry.reset() }
        let first = CloseTestOwner("first", registry: registry), second = CloseTestOwner("second", registry: registry)
        let a = first.mount(), b = second.mount()
        let actions = actions(for: registry)
        let context = ActionContext(activeWindowID: first.windowID)
        for source in ["/win-close --all=maybe", "/win-close --all --all=false", "/win-close --target",
                       "/win-close --target pair", "/win-close --target missing", "/win-close --force",
                       "/win-close --confirm", "/win-close --all --target first",
                       "first > /win-close --target second", "first > /win-close second"] {
            #expect(!actions.executeCLI(source, context: context).isSuccess)
            #expect(first.isOpen && second.isOpen && first.closeCount == 0 && second.closeCount == 0)
        }
        #expect(actions.executeCLI("/close-window --all=false --target second", context: context).isSuccess)
        #expect(first.hostedWindow === a && first.isOpen && !b.isVisible && second.closeCount == 1)
        first.rejectNative = true
        #expect(!actions.executeCLI("/win-close", context: context).isSuccess)
        #expect(first.isOpen && first.closeCount == 0)
        first.rejectNative = false
        #expect(actions.executeCLI("/关闭窗口 --target first", context: context).isSuccess)
        #expect(!first.isOpen && first.closeCount == 1)
        #expect(!actions.executeCLI("/win-close", context: context).isSuccess)
    }

    @Test func batchPreflightsEveryTargetAndReportsWhatActuallyClosed() {
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { registry.reset() }
        let first = CloseTestOwner("first", registry: registry), second = CloseTestOwner("second", registry: registry)
        _ = first.mount()
        _ = second.mount()
        let actions = actions(for: registry)
        let context = ActionContext(confirmed: true)
        second.dirty = true
        let blocked = actions.executeCLI("/win-close --all", context: context)
        #expect(blocked.message == localizedWindowFeedback("window.close.blocked"))
        #expect(first.isOpen && second.isOpen && first.closeCount == 0 && second.closeCount == 0)
        second.dirty = false
        let sheet = NSWindow(contentRect: .init(x: 0, y: 0, width: 120, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        second.hostedWindow?.beginSheet(sheet)
        #expect(!actions.executeCLI("/win-close --all", context: context).isSuccess)
        #expect(first.closeCount == 0 && second.closeCount == 0)
        second.hostedWindow?.endSheet(sheet)
        first.afterClose = { second.dirty = true }
        let partial = actions.executeCLI("/win-close --all", context: context)
        #expect(!partial.isSuccess)
        #expect(partial.message == L10n.format("window.close.partial", locale: AppPreferences.shared.resolvedLocale, arguments: ["1", "1"]))
        #expect(!first.isOpen && first.closeCount == 1 && second.isOpen && second.closeCount == 0)
        second.dirty = false
        #expect(actions.executeCLI("/win-close --all=true", context: context).isSuccess)
        #expect(!second.isOpen && second.closeCount == 1)
    }

    @Test func replacedMountDoesNotBecomeTheSecondBatchTarget() {
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { registry.reset() }
        let first = CloseTestOwner("first", registry: registry), second = CloseTestOwner("second", registry: registry)
        _ = first.mount()
        let original = second.mount()
        first.afterClose = { second.markWindowClosedInRegistry(); second.attachHostedWindow(original) }
        let result = actions(for: registry).executeCLI("/win-close --all", context: .init())
        #expect(!result.isSuccess && first.closeCount == 1 && second.isOpen && second.closeCount == 0)
    }

    @Test func coreCloseUsesOnlyTrustedMountAndExactOriginatingInput() throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { registry.reset() }
        let owner = CloseTestOwner("core", registry: registry), outside = CloseTestOwner("outside", registry: registry)
        let native = owner.mount()
        _ = outside.mount()
        owner.core = f.workspace
        f.workspace.installWindowClosing(registry: registry, windows: [owner], current: owner)
        let source = "/window close @current"
        let rejected = "/window close --target outside"
        #expect(!f.command(rejected) && outside.isOpen && f.task.session.commandDraft == rejected)
        f.task.session.createTitle = "Synthetic task draft"
        #expect(!f.command(source) && owner.isOpen && f.task.session.commandDraft == source)
        f.task.session.createTitle = ""
        let ownBuffer = f.task.session.commandBuffer
        let otherBuffer = CoreCommandBuffer()
        otherBuffer.text = source
        #expect(f.workspace.hasWindowCloseProtection(excluding: .core(otherBuffer, ownBuffer.capture(source))))

        let old = f.workspace.registry.action(for: "win.close") as? WindowCloseAction
        let retained = try #require(old)
        guard case .command(let syntax) = try CommandParser.parse(source) else { Issue.record("Expected command"); return }
        let binding = try f.workspace.registry.bindCoreCommand(syntax)
        let step = try #require(binding.steps.first)
        f.workspace.installWindowClosing(registry: registry, windows: [owner], current: owner)
        #expect(try !retained.performCommand(step, source: source).success)
        owner.markWindowClosedInRegistry(); owner.attachHostedWindow(native)
        #expect(!f.command(source) && f.task.session.messageKey == "window.target.changed")
        f.workspace.installWindowClosing(registry: registry, windows: [owner], current: owner)
        owner.afterClose = { f.task.session.commandDraft = source }
        #expect(f.command(source) && !owner.isOpen && outside.isOpen && f.task.session.commandDraft == source)
    }

    @Test func dailyBridgePreservesLaterInputAndRejectsAnOlderCommand() throws {
        let f = try UnifiedSearchResultsFixture()
        defer { f.stop() }
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { registry.reset() }
        let owner = CloseTestOwner("daily", registry: registry)
        _ = owner.mount()
        let actions = actions(for: registry), bridge = f.controller.cliSession
        let context = ActionContext(activeWindowID: owner.windowID)
        let source = "/win-close"
        let initial = try #require(f.controller.publishOperation(text: source))
        f.controller.replaceOperationInputText("later daily input")
        #expect(!bridge.execute(text: source, context: context, controller: f.controller, source: initial, registry: actions).isSuccess)
        #expect(!bridge.execute(text: source, context: context, controller: f.controller, registry: actions).isSuccess)
        #expect(owner.closeCount == 0 && owner.isOpen)
        let fresh = try #require(f.controller.publishOperation(text: source))
        owner.afterClose = { _ = f.controller.publishOperation(text: source) }
        #expect(bridge.execute(text: source, context: context, controller: f.controller, source: fresh, registry: actions).isSuccess)
        #expect(owner.closeCount == 1 && f.controller.buffer.text == source)
    }

    @Test func observedCloseAllowsOnlyItsOwnDisplayMaskToChangeBeforeAcknowledgment() throws {
        let f = try UnifiedSearchResultsFixture()
        defer { f.stop() }
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { registry.reset() }
        let owner = CloseTestOwner("daily", registry: registry)
        _ = owner.mount()
        let actions = actions(for: registry), bridge = f.controller.cliSession
        let source = try #require(f.controller.publishOperation(text: "/win-close"))
        owner.afterClose = {
            try? f.controller.session.loseFocus(expecting: source.lease.ownership)
            #expect(f.controller.session.isMasked && f.controller.buffer.version != source.version)
        }
        #expect(bridge.execute(text: source.text, context: .init(), controller: f.controller, source: source, registry: actions).isSuccess)
        #expect(owner.closeCount == 1 && f.controller.buffer.text.isEmpty)
    }

    @Test func aRenderedActionCannotRetargetAndExternalConfirmationCannotDiscard() throws {
        let f = try UnifiedSearchResultsFixture()
        defer { f.stop() }
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { registry.reset() }
        let first = CloseTestOwner("first", registry: registry), second = CloseTestOwner("second", registry: registry)
        let native = first.mount()
        _ = second.mount()
        let actions = actions(for: registry), bridge = f.controller.cliSession
        let candidate = actions.action(for: "win.close") as? WindowCloseAction
        let action = try #require(candidate)
        registry.markActivated(first)
        let target = try #require(action.freezeCurrentTarget())
        let suggested = try #require(f.controller.publishOperation(text: "close"))
        first.markWindowClosedInRegistry(); first.attachHostedWindow(native)
        registry.markActivated(second)
        #expect(!bridge.execute(text: "/win-close", context: .init(), controller: f.controller,
                               source: suggested, registry: actions, closeTarget: target).isSuccess)
        #expect(first.isOpen && second.isOpen && f.controller.buffer.text == suggested.text)
        let suite = try #require(UserDefaults(suiteName: "AreaChain.CloseGateway." + UUID().uuidString))
        let gateway = ExternalActionGateway(defaults: suite, registry: actions)
        second.dirty = true
        let denied = gateway.executeCLI("/win-close --target second --force", context: .init(confirmed: true))
        let blocked = gateway.executeCLI("/win-close --target second", context: .init(confirmed: true))
        #expect(!denied.succeeded && !blocked.succeeded && second.closeCount == 0)
    }

    @Test func reentrantCloseCannotBorrowTheFirstCommandInput() throws {
        let f = try UnifiedSearchResultsFixture()
        defer { f.stop() }
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        defer { registry.reset() }
        let first = CloseTestOwner("first", registry: registry), second = CloseTestOwner("second", registry: registry)
        _ = first.mount()
        _ = second.mount()
        let actions = actions(for: registry)
        second.legacy = f.controller
        let input = try #require(f.controller.publishOperation(text: "/win-close --target first"))
        first.afterClose = {
            #expect(!actions.executeCLI("/win-close --target second", context: .init()).isSuccess)
        }
        #expect(f.controller.cliSession.execute(text: input.text, context: .init(), controller: f.controller,
                                               source: input, registry: actions).isSuccess)
        #expect(first.closeCount == 1 && second.isOpen && second.closeCount == 0)
    }

    private func actions(for registry: WindowRegistry) -> ActionRegistry {
        let actions = ActionRegistry(historyStore: .inMemory(), registerBuiltins: false)
        actions.register(WindowCloseAction(scope: .registered(registry)))
        return actions
    }
}

@MainActor private final class CloseTestOwner: BaseWindow {
    let identity: String
    var dirty = false
    var rejectNative = false
    private(set) var closeCount = 0
    var afterClose: (() -> Void)?
    weak var core: CoreWorkspaceSession?
    weak var legacy: UnifiedSearchController?
    override var windowID: String { identity }
    override var windowCategory: String { "pair" }

    init(_ identity: String, registry: WindowRegistry) {
        self.identity = identity
        super.init(registry: registry)
    }

    func mount() -> NSWindow {
        let window = NSWindow(contentRect: .init(x: 20, y: 20, width: 280, height: 180), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = self
        attachHostedWindow(window)
        return window
    }

    override func hasUnsavedChanges() -> Bool { dirty }
    override func hasUnsavedChangesForWindowClose(excluding submission: WindowCloseSubmission?) -> Bool {
        if dirty || core?.hasWindowCloseProtection(excluding: submission) == true { return true }
        guard let legacy, !legacy.buffer.text.isEmpty else { return false }
        if case .legacy(let origin, let source, _, _) = submission, origin === legacy, origin.validatesWindowCloseInput(source) { return false }
        return true
    }

    override func windowShouldClose(_ sender: NSWindow) -> Bool {
        !rejectNative && super.windowShouldClose(sender)
    }

    override func windowWillClose(_ notification: Notification) {
        super.windowWillClose(notification)
        closeCount += 1
        afterClose?()
    }
}
