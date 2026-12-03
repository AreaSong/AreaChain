import AppKit
import Observation

enum OrdinarySearchShortcutValue: Equatable {
    case standard, disabled, custom(ShortcutChord)

    var chord: ShortcutChord? { chord(for: .search) }

    func chord(for action: ShortcutAction) -> ShortcutChord? {
        switch self {
        case .standard: action.defaultChord
        case .disabled: nil
        case .custom(let chord): chord
        }
    }

    fileprivate var bytes: Data? {
        switch self {
        case .standard: nil
        case .disabled: Data([1, 0])
        case .custom(let chord):
            Data([1, 1, UInt8(chord.keyCode), UInt8(truncatingIfNeeded: chord.modifiers >> 8), UInt8(truncatingIfNeeded: chord.modifiers)])
        }
    }

    static func decode(_ raw: OrdinarySearchShortcutRaw, for action: ShortcutAction = .search) -> Self? {
        if raw == .missing { return .standard }
        guard case .data(let data) = raw, data.count == 2 || data.count == 5 else { return nil }
        let bytes = Array(data)
        if bytes == [1, 0] { return .disabled }
        guard bytes.count == 5, bytes[0] == 1, bytes[1] == 1 else { return nil }
        let chord = ShortcutChord(keyCode: UInt32(bytes[2]), modifiers: UInt32(bytes[3]) << 8 | UInt32(bytes[4]))
        return OrdinarySearchShortcut.valid(chord, for: action) && chord != action.defaultChord ? .custom(chord) : nil
    }
}

enum OrdinarySearchShortcutRaw: Equatable {
    case missing, data(Data), wrongType
}

@MainActor struct OrdinarySearchShortcutStorage {
    let read: () throws -> OrdinarySearchShortcutRaw
    let write: (Data?) throws -> Void
}

struct OrdinarySearchShortcutSnapshot: Equatable {
    let source: UUID
    let revision: UUID
    let raw: OrdinarySearchShortcutRaw?
    let history: UUID
}

enum OrdinarySearchShortcutResult: String {
    case saved, conflict, invalid, stale, failed, unknown, partialRestore
    var messageKey: String { "shortcut.search.setting." + rawValue }
}

@MainActor @Observable
final class OrdinarySearchShortcut {
    static let key = "areachain.prefs.ordinary.searchShortcut"
    let action: ShortcutAction
    private let storage: OrdinarySearchShortcutStorage
    @ObservationIgnored var occupiedByPeer: ((ShortcutChord, Bool) -> Bool)?
    @ObservationIgnored weak var nativeMenuItem: NSMenuItem?
    @ObservationIgnored weak var legacyWorkspaceMenuItem: NSMenuItem?
    private let source = UUID()
    private var revision = UUID()
    private var history = UUID()
    private var raw: OrdinarySearchShortcutRaw?
    @ObservationIgnored private var applying = false

    init(storage: OrdinarySearchShortcutStorage, action: ShortcutAction = .search) {
        self.storage = storage
        self.action = action
        raw = try? storage.read()
    }

    convenience init(defaults: UserDefaults, suite: String, action: ShortcutAction = .search) {
        let key = Self.key(for: action)
        self.init(storage: .init(read: {
            guard let value = defaults.persistentDomain(forName: suite)?[key] else { return .missing }
            return (value as? Data).map(OrdinarySearchShortcutRaw.data) ?? .wrongType
        }, write: { data in
            if let data { defaults.set(data, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }), action: action)
    }

    static func key(for action: ShortcutAction) -> String {
        action == .search ? key : "areachain.prefs.ordinary.shortcut." + action.rawValue
    }

    func decode(_ raw: OrdinarySearchShortcutRaw) -> OrdinarySearchShortcutValue? {
        OrdinarySearchShortcutValue.decode(raw, for: action)
    }

    var value: OrdinarySearchShortcutValue? { raw.flatMap(decode) }
    var storedChord: ShortcutChord? { value?.chord(for: action) }
    var canReset: Bool { raw != nil && raw != .wrongType && raw != .missing }
    var chord: ShortcutChord? {
        guard let chord = storedChord, !rejects(chord) else { return nil }
        return chord
    }

    func capture() -> OrdinarySearchShortcutSnapshot {
        let current = try? storage.read()
        if current != raw { raw = current; revision = UUID(); history = UUID() }
        return published
    }

    var published: OrdinarySearchShortcutSnapshot { .init(source: source, revision: revision, raw: raw, history: history) }

    func matches(_ ticket: OrdinarySearchShortcutSnapshot) -> Bool { capture() == ticket }

    func match(_ event: NSEvent) -> OrdinarySearchShortcutSnapshot? {
        guard storedChord?.matches(event) == true else { return nil }
        let ticket = capture()
        return chord?.matches(event) == true ? ticket : nil
    }

    func apply(_ proposed: OrdinarySearchShortcutValue, from ticket: OrdinarySearchShortcutSnapshot,
               validate: () -> Bool = { true }) -> OrdinarySearchShortcutResult {
        apply(proposed, from: ticket, restoringLegacySearch: false, validate: validate)
    }

    private func apply(_ proposed: OrdinarySearchShortcutValue, from ticket: OrdinarySearchShortcutSnapshot,
                       restoringLegacySearch: Bool, validate: () -> Bool) -> OrdinarySearchShortcutResult {
        guard !applying, matches(ticket) else { return .stale }
        guard let before = raw, before != .wrongType else { return .failed }
        let value: OrdinarySearchShortcutValue
        if case .custom(let chord) = proposed {
            guard Self.valid(chord, for: action) else { return .invalid }
            value = chord == action.defaultChord ? .standard : proposed
        } else { value = proposed }
        guard self.value != nil || value == .standard else { return .failed }
        if let chord = value.chord(for: action), rejects(chord, restoringLegacySearch: restoringLegacySearch) { return .conflict }
        guard matches(ticket), validate() else { return .stale }
        let wanted = value.bytes.map(OrdinarySearchShortcutRaw.data) ?? .missing
        if wanted == before { revision = UUID(); return .saved }
        applying = true
        defer { applying = false; revision = UUID() }
        do {
            try storage.write(value.bytes)
            let observed = try storage.read()
            if observed == wanted { raw = observed; history = UUID(); return .saved }
            if observed == before { return .failed }
        } catch {
            if (try? storage.read()) == before { return .failed }
        }
        raw = nil
        history = UUID()
        return .unknown
    }

    func replay(from origin: OrdinarySearchShortcutSnapshot, to destination: OrdinarySearchShortcutSnapshot,
                validate: () -> Bool) -> OrdinarySearchShortcutResult {
        let current = capture()
        guard current.source == origin.source, destination.source == current.source,
              current.history == origin.history, current.raw == origin.raw,
              let raw = destination.raw, let value = decode(raw) else { return .stale }
        let result = apply(value, from: current, restoringLegacySearch: true, validate: validate)
        if result == .saved { history = destination.history }
        return result
    }

    nonisolated static func valid(_ chord: ShortcutChord, for action: ShortcutAction = .search) -> Bool {
        let allowed = ShortcutModifier.required | ShortcutModifier.shift
        guard chord.isBindable, chord.modifiers & ~allowed == 0 else { return false }
        if action != .search, chord.modifiers & ShortcutModifier.shift != 0 {
            // AppKit 的 Shift 标点/数字在键等效层可能变成另一个字符。
            return ShortcutKey.symbol(for: chord.keyCode)?.allSatisfy(\.isLetter) == true
        }
        return true
    }

    func rejects(_ chord: ShortcutChord, restoringLegacySearch: Bool = false) -> Bool {
        // 普通工作台在接入菜单等效键以前允许搜索自设 ⌘0。
        let legacySearch = action == .search && chord == ShortcutAction.openWorkspace.defaultChord &&
            (storedChord == chord || restoringLegacySearch)
        if occupiedByPeer?(chord, legacySearch) == true { return true }
        if legacySearch {
            return Self.conflicts(symbol: "0", chord: chord, checkingMenu: true, excluding: legacyWorkspaceMenuItem)
        }
        return Self.conflicts(chord, for: action, excluding: nativeMenuItem)
    }

    static func conflicts(_ chord: ShortcutChord) -> Bool { conflicts(chord, for: .search) }

    static func conflicts(_ chord: ShortcutChord, for action: ShortcutAction, checkingMenu: Bool = true,
                          excluding ownMenuItem: NSMenuItem? = nil) -> Bool {
        if chord == action.defaultChord {
            guard checkingMenu, action != .search, let ownMenuItem,
                  let symbol = ShortcutKey.symbol(for: chord.keyCode)?.lowercased() else { return false }
            return menuMatches(NSApp?.mainMenu, key: symbol, chord: chord).contains { $0 !== ownMenuItem }
        }
        // 各默认命令保留原所有者，停用后也允许无歧义恢复。
        if ShortcutAction.ordinaryManaged.contains(where: { $0.defaultChord == chord }) { return true }
        guard chord.modifiers & ShortcutModifier.command != 0,
              let symbol = ShortcutKey.symbol(for: chord.keyCode)?.lowercased(), symbol != "⌫" else { return true }
        return conflicts(symbol: symbol, chord: chord, checkingMenu: checkingMenu, excluding: ownMenuItem)
    }

    static func conflicts(_ event: NSEvent, for action: ShortcutAction = .search) -> Bool {
        guard let chord = ShortcutChord.captured(from: event), chord.modifiers & ShortcutModifier.command != 0,
              let symbol = event.charactersIgnoringModifiers?.lowercased(), symbol.count == 1 else { return true }
        if action == .search {
            if chord == action.defaultChord { return symbol != "f" }
            return conflicts(symbol: symbol, chord: chord, checkingMenu: true)
        }
        guard valid(chord, for: action), symbol == ShortcutKey.symbol(for: chord.keyCode)?.lowercased() else { return true }
        return conflicts(chord, for: action, checkingMenu: false)
    }

    private static func conflicts(symbol: String, chord: ShortcutChord, checkingMenu: Bool, excluding ownMenuItem: NSMenuItem? = nil) -> Bool {
        let unmodified = chord.modifiers == ShortcutModifier.command
        let shifted = chord.modifiers == ShortcutModifier.command | ShortcutModifier.shift
        if unmodified && ["a", "c", "v", "x", "b", "i", "u", "w", "q", "s", "z", "o", "g", "h", "m", "n", "p", "t", "r", "l", "f", ","].contains(symbol) {
            return true
        }
        if shifted && ["z", "s", "g", "a", "v", "c", "w", "q"].contains(symbol) { return true }
        if symbol == "f", chord.modifiers == ShortcutModifier.command | ShortcutModifier.control { return true }
        return checkingMenu && menuMatches(NSApp?.mainMenu, key: symbol, chord: chord).contains { $0 !== ownMenuItem }
    }

    private static func menuMatches(_ menu: NSMenu?, key: String, chord: ShortcutChord) -> [NSMenuItem] {
        guard let menu else { return [] }
        return menu.items.flatMap { item -> [NSMenuItem] in
            let flags = item.keyEquivalentModifierMask
            let modifiers = ShortcutModifier.mask(command: flags.contains(.command), shift: flags.contains(.shift),
                option: flags.contains(.option), control: flags.contains(.control))
            let match = item.keyEquivalent.lowercased() == key && (modifiers == chord.modifiers ||
                (item.keyEquivalent != key && modifiers | ShortcutModifier.shift == chord.modifiers))
            return (match ? [item] : []) + menuMatches(item.submenu, key: key, chord: chord)
        }
    }
}

@MainActor @Observable final class OrdinaryShortcutPreferences {
    var feedback: OrdinarySearchShortcutResult?
    var feedbackAction: ShortcutAction?
    private let bindings: [ShortcutAction: OrdinarySearchShortcut]

    init(defaults: UserDefaults, suite: String) {
        bindings = Dictionary(uniqueKeysWithValues: ShortcutAction.ordinaryManaged.map {
            ($0, OrdinarySearchShortcut(defaults: defaults, suite: suite, action: $0))
        })
        for (action, binding) in bindings {
            let peers = ShortcutAction.ordinaryManaged.filter { $0 != action }
            binding.occupiedByPeer = { chord, legacySearch in
                let domain = defaults.persistentDomain(forName: suite) ?? [:]
                return peers.contains { peer in
                    let saved = domain[OrdinarySearchShortcut.key(for: peer)]
                    let raw: OrdinarySearchShortcutRaw
                    if let saved { raw = (saved as? Data).map(OrdinarySearchShortcutRaw.data) ?? .wrongType }
                    else { raw = .missing }
                    let value = OrdinarySearchShortcutValue.decode(raw, for: peer)
                    if legacySearch && peer == .openWorkspace && value == .standard { return false }
                    return value?.chord(for: peer) == chord
                }
            }
        }
    }

    subscript(action: ShortcutAction) -> OrdinarySearchShortcut? { bindings[action] }
}

extension ShortcutAction {
    static var ordinaryManaged: [Self] { [.search, .openWorkspace, .openSettings, .quit, .saveDiary] }

    var ordinarySettingTitleKey: String { self == .saveDiary ? "shortcut.ordinary.recordSave" : titleKey }
    var ordinaryHelpKey: String {
        switch self {
        case .search: "shortcut.search.setting.help"
        case .saveDiary: "shortcut.ordinary.recordSave.help"
        case .openWorkspace: "shortcut.ordinary.workspace.help"
        case .openSettings: "shortcut.ordinary.settings.help"
        case .quit: "shortcut.ordinary.quit.help"
        default: helpKey
        }
    }
}
