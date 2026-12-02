import AppKit
import Observation

enum OrdinarySearchShortcutValue: Equatable {
    case standard, disabled, custom(ShortcutChord)

    var chord: ShortcutChord? {
        switch self {
        case .standard: ShortcutAction.search.defaultChord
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

    static func decode(_ raw: OrdinarySearchShortcutRaw) -> Self? {
        if raw == .missing { return .standard }
        guard case .data(let data) = raw, data.count == 2 || data.count == 5 else { return nil }
        let bytes = Array(data)
        if bytes == [1, 0] { return .disabled }
        guard bytes.count == 5, bytes[0] == 1, bytes[1] == 1 else { return nil }
        let chord = ShortcutChord(keyCode: UInt32(bytes[2]), modifiers: UInt32(bytes[3]) << 8 | UInt32(bytes[4]))
        return OrdinarySearchShortcut.valid(chord) && chord != ShortcutAction.search.defaultChord ? .custom(chord) : nil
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
    case saved, conflict, invalid, stale, failed, unknown
    var messageKey: String { "shortcut.search.setting." + rawValue }
}

@MainActor @Observable
final class OrdinarySearchShortcut {
    static let key = "areachain.prefs.ordinary.searchShortcut"
    private let storage: OrdinarySearchShortcutStorage
    private let source = UUID()
    private var revision = UUID()
    private var history = UUID()
    private var raw: OrdinarySearchShortcutRaw?
    @ObservationIgnored private var applying = false

    init(storage: OrdinarySearchShortcutStorage) {
        self.storage = storage
        raw = try? storage.read()
    }

    convenience init(defaults: UserDefaults, suite: String) {
        self.init(storage: .init(read: {
            guard let value = defaults.persistentDomain(forName: suite)?[Self.key] else { return .missing }
            return (value as? Data).map(OrdinarySearchShortcutRaw.data) ?? .wrongType
        }, write: { data in
            if let data { defaults.set(data, forKey: Self.key) }
            else { defaults.removeObject(forKey: Self.key) }
        }))
    }

    var value: OrdinarySearchShortcutValue? { raw.flatMap(OrdinarySearchShortcutValue.decode) }
    var canReset: Bool { raw != nil && raw != .wrongType && raw != .missing }
    var chord: ShortcutChord? {
        guard let chord = value?.chord, !Self.conflicts(chord) else { return nil }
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
        guard value?.chord?.matches(event) == true else { return nil }
        let ticket = capture()
        return chord?.matches(event) == true ? ticket : nil
    }

    func apply(_ proposed: OrdinarySearchShortcutValue, from ticket: OrdinarySearchShortcutSnapshot,
               validate: () -> Bool = { true }) -> OrdinarySearchShortcutResult {
        guard !applying, matches(ticket) else { return .stale }
        guard let before = raw, before != .wrongType else { return .failed }
        let value: OrdinarySearchShortcutValue
        if case .custom(let chord) = proposed {
            guard Self.valid(chord) else { return .invalid }
            guard !Self.conflicts(chord) else { return .conflict }
            value = chord == ShortcutAction.search.defaultChord ? .standard : proposed
        } else { value = proposed }
        guard self.value != nil || value == .standard else { return .failed }
        guard validate() else { return .stale }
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
        guard current.source == origin.source, current.history == origin.history, current.raw == origin.raw,
              let raw = destination.raw, let value = OrdinarySearchShortcutValue.decode(raw) else { return .stale }
        let result = apply(value, from: current, validate: validate)
        if result == .saved { history = destination.history }
        return result
    }

    nonisolated static func valid(_ chord: ShortcutChord) -> Bool {
        let allowed = ShortcutModifier.required | ShortcutModifier.shift
        return chord.isBindable && chord.modifiers & ~allowed == 0
    }

    static func conflicts(_ chord: ShortcutChord) -> Bool {
        if chord == ShortcutAction.search.defaultChord { return false }
        // 保留文本系统的非 Command 组合、原生编辑控制键和已有实际菜单等效键。
        guard chord.modifiers & ShortcutModifier.command != 0,
              let symbol = ShortcutKey.symbol(for: chord.keyCode)?.lowercased(), symbol != "⌫" else { return true }
        return conflicts(symbol: symbol, chord: chord)
    }

    static func conflicts(_ event: NSEvent) -> Bool {
        guard let chord = ShortcutChord.captured(from: event), chord.modifiers & ShortcutModifier.command != 0,
              let symbol = event.charactersIgnoringModifiers?.lowercased(), symbol.count == 1 else { return true }
        if chord == ShortcutAction.search.defaultChord { return symbol != "f" }
        return conflicts(symbol: symbol, chord: chord)
    }

    private static func conflicts(symbol: String, chord: ShortcutChord) -> Bool {
        let unmodified = chord.modifiers == ShortcutModifier.command
        let shifted = chord.modifiers == ShortcutModifier.command | ShortcutModifier.shift
        if unmodified && ["a", "c", "v", "x", "b", "i", "u", "w", "q", "s", "z", "o", "g", "h", "m", "n", "p", "t", "r", "l", "f", ","].contains(symbol) {
            return true
        }
        if shifted && ["z", "s", "g", "a", "v", "c", "w", "q"].contains(symbol) { return true }
        if symbol == "f", chord.modifiers == ShortcutModifier.command | ShortcutModifier.control { return true }
        return menuContains(NSApp?.mainMenu, key: symbol, chord: chord)
    }

    private static func menuContains(_ menu: NSMenu?, key: String, chord: ShortcutChord) -> Bool {
        menu?.items.contains { item in
            let flags = item.keyEquivalentModifierMask
            let modifiers = ShortcutModifier.mask(command: flags.contains(.command), shift: flags.contains(.shift),
                option: flags.contains(.option), control: flags.contains(.control))
            let match = item.keyEquivalent.lowercased() == key && (modifiers == chord.modifiers ||
                (item.keyEquivalent != key && modifiers | ShortcutModifier.shift == chord.modifiers))
            return match ||
                menuContains(item.submenu, key: key, chord: chord)
        } ?? false
    }
}
