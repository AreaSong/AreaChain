import AppKit
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct OrdinarySearchShortcutTests {
    let first = ShortcutChord(keyCode: 0x28, modifiers: ShortcutModifier.command | ShortcutModifier.shift)

    @Test func onlyTheOrdinaryDomainPersistsTheSingleStrictKey() throws {
        let original = try AppPreferences.ordinaryWindow(), separate = try AppPreferences.ordinaryWindow()
        let suite = try #require(original.ordinaryWindowSuite), otherSuite = try #require(separate.ordinaryWindowSuite)
        let defaults = try #require(UserDefaults(suiteName: suite))
        let otherDefaults = try #require(UserDefaults(suiteName: otherSuite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            otherDefaults.removePersistentDomain(forName: otherSuite)
        }
        let key = OrdinarySearchShortcut.key
        let store = try #require(original.ordinarySearchShortcut)
        let other = try #require(separate.ordinarySearchShortcut)
        #expect(store.chord == ShortcutAction.search.defaultChord && store.value == .standard)
        let initial = store.capture()
        #expect(store.apply(.standard, from: initial) == .saved && !store.matches(initial))
        let originalDomain = defaults.persistentDomain(forName: suite) ?? [:]
        let before = store.capture()
        #expect(other.apply(.custom(first), from: before) == .stale)
        #expect(store.apply(.custom(first), from: before) == .saved)
        let domain = defaults.persistentDomain(forName: suite) ?? [:]
        #expect(Set(domain.keys) == Set(originalDomain.keys).union([key]))
        #expect(domain[key] as? Data == Data([1, 1, 0x28, 3, 0]))
        #expect(otherDefaults.persistentDomain(forName: otherSuite)?[key] == nil)

        let reopened = try #require(AppPreferences.ordinaryWindow(reopening: original).ordinarySearchShortcut)
        #expect(reopened.value == .custom(first))
        #expect(reopened.apply(.disabled, from: store.capture()) == .stale)
        #expect(reopened.apply(.disabled, from: reopened.capture()) == .saved)
        #expect(try AppPreferences.ordinaryWindow(reopening: original).ordinarySearchShortcut?.value == .disabled)
        #expect(reopened.apply(.standard, from: reopened.capture()) == .saved)
        #expect(defaults.persistentDomain(forName: suite)?[key] == nil)
        #expect(try AppPreferences.ordinaryWindow(reopening: original).ordinarySearchShortcut?.chord == ShortcutAction.search.defaultChord)
        let unqualified = AppPreferences(defaults: otherDefaults)
        #expect(unqualified.ordinarySearchShortcut == nil)
        #expect(throws: AppLaunchPolicy.Rejection.self) { try AppPreferences.ordinaryWindow(reopening: unqualified) }
    }

    @Test func malformedAndUnreadableValuesAreNeverSilentlyRewritten() throws {
        let state = StorageFixture()
        let store = state.store()
        for bytes in [Data([2, 0]), Data([1, 0, 0]), Data([1, 1, 255, 3, 0]), Data([1, 1, 0x28, 0x80, 0])] {
            state.raw = .data(bytes)
            let old = store.capture()
            #expect(store.value == nil && store.chord == nil)
            #expect(store.apply(.disabled, from: old) == .failed && state.raw == old.raw)
            #expect(store.apply(.standard, from: old) == .saved && state.raw == .missing)
        }
        state.raw = .wrongType
        let count = state.writes
        #expect(store.apply(.standard, from: store.capture()) == .failed && state.writes == count)
        state.readFails = true
        #expect(store.apply(.standard, from: store.capture()) == .failed && state.writes == count)
    }

    @Test func conflictsAndFailedReadbackDoNotPublishTheRequestedBinding() throws {
        let state = StorageFixture(), store = state.store()
        let before = store.capture()
        for reserved in ["z", "v", ","] {
            let key = try #require((UInt32(0)..<128).first { ShortcutKey.symbol(for: $0)?.lowercased() == reserved })
            #expect(store.apply(.custom(.init(keyCode: key, modifiers: ShortcutModifier.command)), from: before) == .conflict)
        }
        #expect(store.apply(.custom(.init(keyCode: first.keyCode, modifiers: ShortcutModifier.option)), from: before) == .conflict)
        #expect(store.apply(.custom(.init(keyCode: first.keyCode, modifiers: 0)), from: before) == .invalid)
        #expect(state.writes == 0 && store.value == .standard)
        state.ignoreWrite = true
        #expect(store.apply(.custom(first), from: before) == .failed && store.value == .standard)
        state.ignoreWrite = false
        state.writeFails = true
        #expect(store.apply(.custom(first), from: store.capture()) == .failed && store.value == .standard)
        state.writeFails = false
        state.loseReadback = true
        #expect(store.apply(.custom(first), from: store.capture()) == .unknown && store.chord == nil)
        #expect(state.raw == .data(Data([1, 1, 0x28, 3, 0])))
    }

    @Test func anExistingAppMenuEquivalentRejectsTheBindingWithoutChangingTheMenu() {
        let original = NSApp.mainMenu
        defer { NSApp.mainMenu = original }
        let menu = NSMenu(), item = NSMenuItem(title: "Fixture consumer", action: nil, keyEquivalent: "k")
        item.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(item)
        NSApp.mainMenu = menu
        let fixture = StorageFixture(), store = fixture.store()
        #expect(store.apply(.custom(first), from: store.capture()) == .conflict)
        #expect(fixture.writes == 0 && store.value == .standard)
        #expect(menu.item(at: 0) === item && item.keyEquivalentModifierMask == [.command, .shift])
    }

    @Test func equalValuesFromLaterGenerationsDoNotRenewRecorderOrHistoryTickets() {
        let state = StorageFixture(), store = state.store()
        let start = store.capture()
        #expect(store.apply(.custom(first), from: start) == .saved)
        let firstSave = store.published
        #expect(store.apply(.disabled, from: firstSave) == .saved)
        let secondSave = store.published
        #expect(store.replay(from: secondSave, to: firstSave, validate: { true }) == .saved)
        #expect(store.replay(from: firstSave, to: start, validate: { true }) == .saved)
        #expect(store.replay(from: start, to: firstSave, validate: { true }) == .saved)
        #expect(!store.matches(firstSave) && store.apply(.disabled, from: firstSave) == .stale)
        #expect(store.replay(from: firstSave, to: secondSave, validate: { false }) == .stale)
        #expect(store.replay(from: firstSave, to: secondSave, validate: { true }) == .saved)

        #expect(store.apply(.custom(first), from: store.capture()) == .saved)
        #expect(store.replay(from: firstSave, to: start, validate: { true }) == .stale)
        #expect(store.value == .custom(first))
    }

    private enum Failure: Error { case unavailable }

    @MainActor private final class StorageFixture {
        var raw: OrdinarySearchShortcutRaw = .missing
        var readFails = false
        var ignoreWrite = false
        var writeFails = false
        var loseReadback = false
        var writes = 0

        func store() -> OrdinarySearchShortcut {
            OrdinarySearchShortcut(storage: .init(read: {
                if self.readFails { throw Failure.unavailable }
                return self.raw
            }, write: { data in
                self.writes += 1
                if self.writeFails { throw Failure.unavailable }
                if !self.ignoreWrite { self.raw = data.map(OrdinarySearchShortcutRaw.data) ?? .missing }
                if self.loseReadback { self.readFails = true }
            }))
        }
    }
}
