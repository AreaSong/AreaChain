import AppKit
import ApplicationCore
import Foundation
import Observation

/// 复用 native window 对象的宿主也必须区分两次打开。
@MainActor @Observable final class WindowMountLifetime {
    private(set) var generation = UUID()
    func advance() { generation = UUID() }
}

enum ManagedWindowFailure: String, Error {
    case missing, ambiguous, changed, invalid
    var messageKey: String { "window.target." + rawValue }
}

@MainActor final class ManagedWindowTarget {
    private(set) weak var owner: BaseWindow?
    private weak var window: NSWindow?
    let generation: UUID

    init?(_ owner: BaseWindow) {
        // 视图在 body 中读取这代宿主；重开同一个面板时也会刷新按钮闭包。
        generation = owner.mountLifetime.generation
        guard owner.isOpen, let window = owner.hostedWindow else { return nil }
        self.owner = owner; self.window = window
    }

    func resolve() throws -> (owner: BaseWindow, window: NSWindow) {
        guard let owner, let window, owner.isOpen, owner.hostedWindow === window,
              owner.mountLifetime.generation == generation,
              owner.registry.windows.contains(where: { $0 === owner }) else { throw ManagedWindowFailure.changed }
        return (owner, window)
    }
}

@MainActor
enum ManagedWindowScope {
    case registered(WindowRegistry)
    case owned(registry: WindowRegistry, targets: [ManagedWindowTarget], current: ManagedWindowTarget?)

    static func capture(registry: WindowRegistry, windows: [BaseWindow], current: BaseWindow?) -> Self {
        let targets = windows.compactMap { window -> ManagedWindowTarget? in
            guard window.registry === registry, registry.windows.contains(where: { $0 === window }) else { return nil }
            return ManagedWindowTarget(window)
        }
        return .owned(registry: registry, targets: targets, current: targets.first { $0.owner === current })
    }

    private var registry: WindowRegistry {
        switch self {
        case .registered(let registry), .owned(let registry, _, _): registry
        }
    }

    func permits(_ target: ManagedWindowTarget, owner: BaseWindow) -> Bool {
        guard owner.registry === registry else { return false }
        if case .owned(_, let targets, _) = self { return targets.contains { $0 === target } }
        return true
    }

    func resolve(_ targetQuery: String?, all: Bool = false, activeID: String? = nil) throws -> ManagedWindowTarget {
        let targets: [ManagedWindowTarget]?
        let currentID: String?
        switch self {
        case .registered(let registry):
            targets = nil
            currentID = activeID ?? registry.lastActivatedWindowID
        case .owned(_, let captured, let current):
            if targetQuery == nil && !all {
                guard let current else { throw ManagedWindowFailure.missing }
                return current
            }
            targets = captured
            currentID = nil
        }
        let candidates = registry.windows.filter { window in
            window.registry === registry && (targets?.contains { $0.owner === window } ?? true)
        }
        let matches: [BaseWindow]
        if all {
            matches = candidates
        } else if let targetQuery {
            let query = targetQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { throw ManagedWindowFailure.missing }
            let exact = candidates.filter { $0.windowID.caseInsensitiveCompare(query) == .orderedSame }
            matches = exact.isEmpty ? registry.resolveWindows(target: query, limitedTo: candidates) : exact
        } else {
            guard let currentID else { throw ManagedWindowFailure.missing }
            matches = candidates.filter { $0.windowID.caseInsensitiveCompare(currentID) == .orderedSame }
        }
        guard matches.count < 2 else { throw ManagedWindowFailure.ambiguous }
        guard let match = matches.first,
              let target = targets?.first(where: { $0.owner === match }) ?? ManagedWindowTarget(match) else {
            throw ManagedWindowFailure.missing
        }
        return target
    }

    func closeBatch() throws -> [ManagedWindowTarget] {
        let targets: [ManagedWindowTarget]
        switch self {
        case .registered(let registry):
            targets = try registry.openWindows.map {
                guard let target = ManagedWindowTarget($0) else { throw ManagedWindowFailure.changed }
                return target
            }
        case .owned(_, let captured, _): targets = captured
        }
        guard !targets.isEmpty else { throw ManagedWindowFailure.missing }
        return targets
    }
}

struct ManagedWindowCommandTarget {
    let query: String?
    let all: Bool

    static func validateLegacy(_ arguments: ParsedActionArguments) throws {
        guard !arguments.flags.contains(where: { $0.caseInsensitiveCompare("target") == .orderedSame }) else {
            throw ManagedWindowFailure.missing
        }
        guard !ActionCLIParser.hasRepeatedOption("target", in: arguments.rawInput) else { throw ManagedWindowFailure.invalid }
    }

    init(_ step: BoundCommandStep) throws {
        let value = step.parameters["target"]?.first
        if let value, case .target(let word) = value, word.isQuoted || word.value != "@current" {
            query = word.value
        } else {
            query = nil
        }
        all = step.parameters["all"]?.first == .boolean(true)
        guard !all || value == nil else { throw ManagedWindowFailure.invalid }
    }
}

@MainActor
func localizedWindowFeedback(_ key: String) -> String {
    L10n.string(String.LocalizationValue(key), locale: AppPreferences.shared.resolvedLocale)
}
