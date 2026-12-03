import AppKit

/// 同一组应用菜单项目使用原 AppDelegate 动作，持有自己的原生身份以核对等效键归属。
@MainActor
final class OrdinaryApplicationMenu {
    let main: NSMenu
    private weak var owner: AppDelegate?
    private let appMenu: NSMenu
    private let windowMenu: NSMenu
    private let items: [OrdinaryWorkspaceMenuItem: NSMenuItem]
    private var tickets: [OrdinaryWorkspaceMenuItem: OrdinarySearchShortcutSnapshot] = [:]
    private let displaced: [DisplacedItem]

    private struct DisplacedItem {
        let menu: NSMenu
        let index: Int
        let item: NSMenuItem
    }

    init?(main: NSMenu, owner: AppDelegate) {
        guard let app = main.items.first?.submenu else { return nil }
        self.main = main
        self.owner = owner
        let window = NSApp.windowsMenu.flatMap { menu in
            main.items.contains { $0.submenu === menu } ? menu : nil
        } ?? app
        appMenu = app
        windowMenu = window
        let items = Dictionary(uniqueKeysWithValues: OrdinaryWorkspaceMenuItem.allCases.map { role in
            let item = NSMenuItem(title: role.title(in: owner), action: role.selector, keyEquivalent: "")
            item.identifier = role.nativeIdentifier
            item.target = owner
            return (role, item)
        })
        self.items = items
        let original = app.items
        displaced = original.enumerated().compactMap { index, item in
            if item.action == #selector(NSApplication.terminate(_:)),
               item.keyEquivalentModifierMask == .command { return .init(menu: app, index: index, item: item) }
            let settingsSelectors = ["showSettingsWindow:", "showPreferencesWindow:"]
            if let action = item.action, settingsSelectors.contains(NSStringFromSelector(action)) {
                return .init(menu: app, index: index, item: item)
            }
            return nil
        }
        for row in displaced { app.removeItem(row.item) }
        if let quit = items[.quit] { app.addItem(quit) }
        if let settings = items[.settings] { app.insertItem(settings, at: min(1, app.numberOfItems)) }
        for role in [OrdinaryWorkspaceMenuItem.search, .workspace] {
            if let item = items[role] { window.insertItem(item, at: 0) }
        }
    }

    func refresh() {
        guard let owner, NSApp.mainMenu === main else { return }
        owner.ordinarySearchMenuBinding?.legacyWorkspaceMenuItem = items[.workspace]
        for (role, item) in items {
            item.title = role.title(in: owner)
            item.isEnabled = role.isEnabled(in: owner)
            guard let binding = owner.ordinaryMenuBinding(for: role) else { continue }
            binding.nativeMenuItem = item
            tickets[role] = binding.published
            let chord = binding.chord
            item.keyEquivalent = chord.flatMap { ShortcutKey.symbol(for: $0.keyCode) }?.lowercased() ?? ""
            item.keyEquivalentModifierMask = chord?.appKitModifiers ?? []
        }
    }

    func accepts(_ item: NSMenuItem, role: OrdinaryWorkspaceMenuItem) -> Bool {
        guard let owner, NSApp.mainMenu === main, items[role] === item,
              item.menu === menu(for: role), role.isEnabled(in: owner) else { return false }
        guard role.shortcutAction != nil else { return true }
        guard let binding = owner.ordinaryMenuBinding(for: role), binding.nativeMenuItem === item,
              let ticket = tickets[role], binding.matches(ticket) else { return false }
        guard let event = NSApp.currentEvent, event.type == .keyDown, event.modifierFlags.contains(.command) else { return true }
        guard let chord = binding.chord, chord.matches(event),
              !OrdinarySearchShortcut.conflicts(event, for: binding.action) else { return false }
        return binding.matches(ticket)
    }

    private func menu(for role: OrdinaryWorkspaceMenuItem) -> NSMenu {
        role == .workspace || role == .search ? windowMenu : appMenu
    }

    func detach() {
        if let search = owner?.ordinarySearchMenuBinding, search.legacyWorkspaceMenuItem === items[.workspace] {
            search.legacyWorkspaceMenuItem = nil
        }
        for (role, item) in items {
            if let binding = owner?.ordinaryMenuBinding(for: role), binding.nativeMenuItem === item { binding.nativeMenuItem = nil }
            if item.menu === menu(for: role) { menu(for: role).removeItem(item) }
        }
        tickets.removeAll()
        for row in displaced {
            row.menu.insertItem(row.item, at: min(row.index, row.menu.numberOfItems))
        }
    }
}

private extension ShortcutChord {
    var appKitModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & ShortcutModifier.command != 0 { flags.insert(.command) }
        if modifiers & ShortcutModifier.shift != 0 { flags.insert(.shift) }
        if modifiers & ShortcutModifier.option != 0 { flags.insert(.option) }
        if modifiers & ShortcutModifier.control != 0 { flags.insert(.control) }
        return flags
    }
}
