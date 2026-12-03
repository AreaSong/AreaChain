import AppKit
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct OrdinaryWorkspaceStatusMenuTests {
    @Test func theOnlySceneStatusItemTracksItsRealMenuDuringTheTestLease() async throws {
        try #require(AppStartup.compiledForQA && AppStartup.policy == .testing)
        let fixture = try CoreSearchFocusNativeTests.FocusFixture(language: "en")
        defer { fixture.close() }
        fixture.delegate.invokeTermination = { Issue.record("状态项验收不退出测试宿主") }
        let presentation = OrdinaryStatusMenuPresentation.shared
        try #require(presentation.lease == nil)
        try #require(statusExtras().isEmpty)
        await #expect(throws: AppLaunchPolicy.Rejection.testRuntime) {
            try await presentation.withTestLease(owner: AppDelegate(), host: fixture.host) {
                Issue.record("未装配该合成宿主的代理取得了状态项租约")
            }
        }
        try await presentation.withTestLease(owner: fixture.delegate, host: fixture.host) {
            try await verifyTrackedMenus(fixture)
        }
        try await waitForStatusButton(visible: false)
        #expect(presentation.lease == nil && statusExtras().isEmpty)
    }

    @Test func cancellingTheLeaseRetiresTheSceneBeforeTheBlockedOperationReturns() async throws {
        let fixture = try CoreSearchFocusNativeTests.FocusFixture(language: "en")
        defer { fixture.close() }
        fixture.delegate.invokeTermination = { Issue.record("状态项验收不退出测试宿主") }
        let presentation = OrdinaryStatusMenuPresentation.shared
        let paused = StatusLeasePause()
        let active = Task {
            try await presentation.withTestLease(owner: fixture.delegate, host: fixture.host) { await paused.wait() }
        }
        defer { active.cancel(); paused.release() }
        try await waitForStatusButton(visible: true)
        let expired = try #require(presentation.lease?.id)
        let oldBinding = presentation.insertion(application: false, leaseID: expired)
        try #require(oldBinding.wrappedValue)
        try #require(paused.isWaiting && presentation.accepts(expired, owner: fixture.delegate))
        active.cancel()
        try await waitForStatusButton(visible: false)
        #expect(paused.isWaiting && !presentation.accepts(expired, owner: fixture.delegate))
        try await presentation.withTestLease(owner: fixture.delegate, host: fixture.host) {
            let newID = try #require(presentation.lease?.id)
            #expect(newID != expired)
            oldBinding.wrappedValue = false
            paused.release()
            try await active.value
            #expect(presentation.accepts(newID, owner: fixture.delegate) && !presentation.accepts(expired, owner: fixture.delegate))
            #expect(!oldBinding.wrappedValue)
            try await waitForStatusButton(visible: true)
        }
        try await waitForStatusButton(visible: false)
    }

    @Test func retainedOpeningFocusDoesNotOverrideLaterInputOrAnEditor() async throws {
        let fixture = try CoreSearchFocusNativeTests.FocusFixture(language: "en")
        defer { fixture.close() }
        fixture.host.show()
        let window = try #require(fixture.host.window.hostedWindow as? WorkspacePanelWindow)
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
        let session = fixture.host.session
        let field = try fixture.field(in: window, key: "library.command")
        let action = try fixture.action()
        let original = session.commandBuffer.text
        try #require(action.invoke().success)
        action.deferAfterOpening(window, navigation: session.navigation, retainMountedFocus: true)
        try #require(window.makeFirstResponder(nil))
        session.commandBuffer.text = "Later input"
        session.commandBuffer.text = original
        try await SystemPageHost.settle(window)
        #expect(field.currentEditor() == nil && session.commandBuffer.text == original)

        let editor = NSTextView(frame: .init(x: 4, y: 4, width: 120, height: 35))
        let contents = try #require(window.contentView)
        let parent = try #require(contents.superview)
        parent.addSubview(editor, positioned: .above, relativeTo: contents)
        defer { editor.removeFromSuperview() }
        try #require(action.invoke().success)
        action.deferAfterOpening(window, navigation: session.navigation, retainMountedFocus: true)
        try #require(window.makeFirstResponder(editor))
        try await SystemPageHost.settle(window)
        #expect(window.firstResponder === editor && field.currentEditor() == nil)
    }

    private func verifyTrackedMenus(_ fixture: CoreSearchFocusNativeTests.FocusFixture) async throws {
        try await waitForStatusButton(visible: true)
        let button = try #require(statusButtons().first)
        #expect(button.title.isEmpty && button.image?.isTemplate == true)
        let owner = fixture.delegate
        let shortcuts = try #require(fixture.preferences.ordinarySearchShortcut)
        try verifyTrackingTitle(button, owner: owner, shortcuts: shortcuts)
        try await Task.sleep(for: .milliseconds(130))
        let english = try openSystemMenu(button, selecting: .workspace, for: owner)
        try verifyItems(in: english, owner: owner)
        try #require(fixture.host.window.isOpen)
        let first = try #require(fixture.host.window.hostedWindow)
        try await NativeSyntaxUI.prepareFocus(in: first)
        try await SystemPageHost.settle(first)
        first.performClose(nil)
        try #require(!first.isVisible && !fixture.host.window.isOpen)

        fixture.preferences.language = .chinese
        try #require(shortcuts.apply(.disabled, from: shortcuts.capture()) == .saved)
        try await Task.sleep(for: .milliseconds(80))
        let before = statusFocusState(fixture)
        let chinese = try openSystemMenu(button, selecting: .search, for: owner) { statusFocusState(fixture) }
        Attachment.record(Data((before + "\n" + statusFocusState(fixture)).utf8), named: "native-status-search-focus.txt")
        try verifyItems(in: chinese, owner: owner)
        try #require(fixture.host.window.isOpen)
        let reopened = try #require(fixture.host.window.hostedWindow)
        try #require(reopened.isKeyWindow)
        try await SystemPageHost.settle(reopened)
        let field = try fixture.field(in: reopened, key: "library.command")
        #expect(field.currentEditor().map { reopened.firstResponder === $0 } == true,
                Comment(rawValue: "settled \(statusFocusState(fixture))"))

        let settings = try openSystemMenu(button, selecting: .settings, for: owner)
        try verifyItems(in: settings, owner: owner)
        try await SystemPageHost.settle(reopened)
        #expect(!NativeSyntaxUI.identifiers(in: reopened).contains("syntax.shortcut.record.search"))
        #expect(fixture.host.session.navigation.selectedTab == .settings && fixture.host.session.workspace == nil)
        #expect(try fixture.libraryContents() == fixture.originalContents)
    }

    private func verifyItems(in menu: NSMenu, owner: AppDelegate) throws {
        let expected = OrdinaryWorkspaceMenuItem.allCases.map { $0.title(in: owner) }
        let found = menu.items.filter { !$0.isSeparatorItem }
        try #require(found.map(\.title) == expected)
        #expect(found.allSatisfy { $0.isEnabled && $0.keyEquivalent.isEmpty })
        Attachment.record(Data(found.map(\.title).joined(separator: "\n").utf8), named: "status-menu-\(owner.ordinaryMenuLocale.identifier).txt")
    }

    private func waitForStatusButton(visible: Bool) async throws {
        let until = ContinuousClock.now + .seconds(5)
        let expected = visible ? [OrdinaryStatusMenuPresentation.testingLabel] : []
        while statusExtras() != expected && ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(30))
        }
        let report = "bundle=\(Bundle.main.bundleIdentifier ?? "") pid=\(ProcessInfo.processInfo.processIdentifier) " +
            "AX extras=\(statusExtras()) native buttons=\(statusButtons().count)"
        Attachment.record(Data(report.utf8), named: "actual-status-menu-\(visible ? "visible" : "removed").txt")
        try #require(statusExtras() == expected, Comment(rawValue: report))
        if visible { try #require(statusButtons().count == 1) }
    }

    private func statusButtons() -> [NSStatusBarButton] {
        NSApp.windows.filter(\.isVisible).flatMap { buttons(in: $0.contentView) }.filter {
            let label = OrdinaryStatusMenuPresentation.testingLabel
            return $0.accessibilityLabel() == label || $0.image?.accessibilityDescription == label
        }
    }

    private func buttons(in root: NSView?) -> [NSStatusBarButton] {
        guard let root else { return [] }
        return (root as? NSStatusBarButton).map { [$0] } ?? root.subviews.flatMap { buttons(in: $0) }
    }

    private func statusExtras() -> [String] {
        let read = SettingsButtonTestSupport.value
        guard let root = read(NSApp, "accessibilityExtrasMenuBar") as? NSObject,
              let children = read(root, "accessibilityChildren") as? [NSObject] else { return [] }
        return children.filter { read($0, "accessibilityRole") as? String == "AXMenuBarItem" }.map {
            read($0, "accessibilityLabel") as? String ?? ""
        }
    }

    private func verifyTrackingTitle(_ button: NSStatusBarButton, owner: AppDelegate,
                                     shortcuts: OrdinarySearchShortcut) throws {
        let standard = OrdinaryWorkspaceMenuItem.search.title(in: owner)
        let change = ShortcutChord(keyCode: 0x28, modifiers: ShortcutModifier.command | ShortcutModifier.shift)
        let state = OpenStatusMenuTitle()
        let tracking = try driveSystemMenu(button) { events in
            guard let title = events.tracked?.items.dropFirst().first?.title else { events.dismiss(); return }
            if state.before == nil {
                state.before = title
                #expect(shortcuts.apply(.custom(change), from: shortcuts.capture()) == .saved)
                state.during = events.tracked?.items.dropFirst().first?.title
            } else {
                events.dismiss()
            }
        }
        let updated = OrdinaryWorkspaceMenuItem.search.title(in: owner)
        let ended = tracking.titlesAtEnd.dropFirst().first
        let title = L10n.string("shortcut.search", locale: owner.ordinaryMenuLocale)
        let expected = title + " (" + change.displayName(locale: owner.ordinaryMenuLocale) + ")"
        #expect(state.before == standard && updated == expected)
        let report = "before=\(state.before ?? "") after changing binding=\(state.during ?? "") " +
            "end=\(ended ?? "") next menu model=\(updated)"
        Attachment.record(Data(report.utf8), named: "status-title-while-tracking.txt")
    }

    private func statusFocusState(_ fixture: CoreSearchFocusNativeTests.FocusFixture) -> String {
        let key = NSApp.keyWindow.map { "\(type(of: $0))#\($0.windowNumber)" } ?? "none"
        let state = fixture.host.window.hostedWindow.map { fixture.focusState(in: $0) } ?? "unmounted"
        let ticket = (fixture.host.window.hostedWindow as? WorkspacePanelWindow)?.coreSearchFocusOpening != nil
        return "key=\(key) hostOpen=\(fixture.host.window.isOpen) openingTicket=\(ticket) \(state)"
    }

    private func openSystemMenu(_ button: NSStatusBarButton, selecting selection: OrdinaryWorkspaceMenuItem,
                                for owner: AppDelegate, describe: (@MainActor () -> String)? = nil) throws -> NSMenu {
        let expected = OrdinaryWorkspaceMenuItem.allCases.map { $0.title(in: owner) }
        let target = selection.title(in: owner)
        let events = try driveSystemMenu(button, describe: describe) { $0.choose(target, expecting: expected) }
        let menu = try #require(events.tracked)
        try #require(events.ended === menu && events.sentTitles == [target], Comment(rawValue: "\(events.states)"))
        return menu
    }

    private func driveSystemMenu(_ button: NSStatusBarButton, describe: (@MainActor () -> String)? = nil,
                                 drive: @escaping @MainActor (StatusTracking) -> Void) throws -> StatusTracking {
        let events = try StatusTracking(window: #require(button.window))
        let center = NotificationCenter.default
        let begin = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated { events.tracked = note.object as? NSMenu }
        }
        let end = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated { events.end(note.object as? NSMenu, describe) }
        }
        let willSend = center.addObserver(forName: NSMenu.willSendActionNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated { events.action("willSend", note, describe) }
        }
        let didSend = center.addObserver(forName: NSMenu.didSendActionNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated { events.action("didSend", note, describe) }
        }
        let until = ContinuousClock.now + .seconds(3)
        let timer = Timer(timeInterval: 0.18, repeats: true) { _ in
            MainActor.assumeIsolated {
                if ContinuousClock.now >= until { events.dismiss() }
                else { drive(events) }
            }
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        defer {
            timer.invalidate()
            [begin, end, willSend, didSend].forEach { center.removeObserver($0) }
        }
        button.performClick(nil)
        let evidence = "begin=\(events.tracked?.items.map(\.title) ?? []) end=\(events.ended?.items.map(\.title) ?? []) " +
            "highlights=\(events.highlights)\n" + events.states.joined(separator: "\n")
        Attachment.record(Data(evidence.utf8), named: "native-status-menu-tracking.txt")
        let tracked = try #require(events.tracked, Comment(rawValue: evidence))
        try #require(events.ended === tracked)
        return events
    }
}

@MainActor
private final class OpenStatusMenuTitle {
    var before: String?
    var during: String?
}

@MainActor
private final class StatusLeasePause {
    private var continuation: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { continuation != nil }

    func wait() async {
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private final class StatusTracking {
    var tracked: NSMenu?
    private(set) var ended: NSMenu?
    private(set) var titlesAtEnd: [String] = []
    private(set) var didSelect = false
    private(set) var states: [String] = []
    private(set) var sentTitles: [String] = []
    private(set) var highlights: [String] = []
    private let escape: NSEvent
    private let next: NSEvent
    private let select: NSEvent

    init(window: NSWindow) throws {
        escape = try PickerNativeTestSupport.key(code: 53, chars: "\u{1B}", in: window)
        next = try PickerNativeTestSupport.key(code: 125, chars: "\u{F701}", in: window)
        select = try PickerNativeTestSupport.key(code: 36, chars: "\r", in: window)
    }

    func choose(_ title: String, expecting expected: [String]) {
        let choices = tracked?.items.filter { !$0.isSeparatorItem && $0.isEnabled }.map(\.title)
        guard !didSelect, choices == expected, highlights.count < expected.count + 2 else {
            NSApp.postEvent(escape, atStart: false)
            return
        }
        let highlighted = tracked?.highlightedItem?.title
        highlights.append(highlighted ?? "")
        if highlighted == title {
            didSelect = true
            NSApp.postEvent(select, atStart: false)
        } else {
            NSApp.postEvent(next, atStart: false)
        }
    }

    func dismiss() { NSApp.postEvent(escape, atStart: false) }

    func end(_ menu: NSMenu?, _ describe: (@MainActor () -> String)?) {
        ended = menu
        titlesAtEnd = menu?.items.map(\.title) ?? []
        if let describe { states.append("end \(describe())") }
    }

    func action(_ event: String, _ note: Notification, _ describe: (@MainActor () -> String)?) {
        let titles = note.userInfo?.values.compactMap { ($0 as? NSMenuItem)?.title } ?? []
        if event == "didSend" { sentTitles += titles }
        states.append("\(event) items=\(titles) \(describe?() ?? "")")
    }
}
