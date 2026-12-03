import AppKit
import SwiftUI

extension AppLaunchPolicy {
    var showsOrdinaryStatusMenu: Bool { self == .application }
}

@MainActor
final class OrdinaryStatusMenuPresentation: ObservableObject {
    static let shared = OrdinaryStatusMenuPresentation()
    static let testingLabel = "AreaChain QA"

    struct Lease {
        let id: UUID
        let owner: AppDelegate
    }

    @Published private(set) var lease: Lease?

    private init() {}

    func insertion(application: Bool, leaseID: UUID?) -> Binding<Bool> {
        if application { return .constant(true) }
        // 测试租约决定可见性，系统状态回写不能改变本次或后续租约。
        return Binding(get: { leaseID != nil && leaseID == self.lease?.id }, set: { _ in })
    }

    func accepts(_ leaseID: UUID?, owner: AppDelegate) -> Bool {
        leaseID != nil && leaseID == lease?.id && owner === lease?.owner
    }

    func label() -> some View {
        let title = lease == nil ? L10n.string("a11y.app", locale: AppLanguage.system.resolvedLocale) : Self.testingLabel
        let image = MenuBarStatusImage.make(status: nil)
        image.accessibilityDescription = title
        return Image(nsImage: image).accessibilityLabel(Text(verbatim: title))
    }

    func withTestLease(owner: AppDelegate, host: OrdinaryLibraryWorkspaceHost, run: () async throws -> Void) async throws {
        guard AppStartup.compiledForQA, AppStartup.policy == .testing,
              owner.ownsOrdinaryWorkspace(host), lease == nil else {
            throw AppLaunchPolicy.Rejection.testRuntime
        }
        try Task.checkCancellation()
        let id = UUID()
        lease = .init(id: id, owner: owner)
        defer { retire(id) }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await run()
        } onCancel: {
            Task { @MainActor in self.retire(id) }
        }
    }

    private func retire(_ id: UUID) {
        if lease?.id == id { lease = nil }
    }
}

@MainActor
enum OrdinaryWorkspaceMenuItem: CaseIterable {
    case workspace, search, settings, quit

    var nativeIdentifier: NSUserInterfaceItemIdentifier { .init("areachain.menu.ordinary." + String(describing: self)) }

    var shortcutAction: ShortcutAction? {
        switch self {
        case .workspace: .openWorkspace
        case .settings: .openSettings
        case .quit: .quit
        case .search: nil
        }
    }

    var selector: Selector {
        switch self {
        case .workspace: #selector(AppDelegate.openOrdinaryWorkspaceFromMenu(_:))
        case .search: #selector(AppDelegate.focusOrdinaryWorkspaceSearch(_:))
        case .settings: #selector(AppDelegate.openOrdinarySettingsFromMenu(_:))
        case .quit: #selector(AppDelegate.quitFromOrdinaryMenu(_:))
        }
    }

    func title(in delegate: AppDelegate) -> String {
        let key: String.LocalizationValue
        switch self {
        case .workspace: key = "window.workspace"
        case .search: return delegate.ordinarySearchMenuLabel
        case .settings: key = "window.settings"
        case .quit: key = "footer.quit"
        }
        return L10n.string(key, locale: delegate.ordinaryMenuLocale)
    }

    func isEnabled(in delegate: AppDelegate) -> Bool {
        self == .quit || delegate.canOpenOrdinaryMenuDestination
    }
}

struct OrdinaryWorkspaceMenu: View {
    @ObservedObject var delegate: AppDelegate
    let isCurrent: @MainActor () -> Bool

    var body: some View {
        ForEach(OrdinaryWorkspaceMenuItem.allCases, id: \.self) { item in
            if item == .quit { Divider() }
            OrdinaryWorkspaceMenuButton(item: item, delegate: delegate, isCurrent: isCurrent)
        }
    }
}

struct OrdinaryWorkspaceMenuButton: View {
    let item: OrdinaryWorkspaceMenuItem
    @ObservedObject var delegate: AppDelegate
    var isCurrent: @MainActor () -> Bool = { true }

    var body: some View {
        Button {
            guard isCurrent() else { return }
            _ = NSApp.sendAction(item.selector, to: delegate, from: nil)
        } label: {
            Text(verbatim: item.title(in: delegate))
        }
        .disabled(!item.isEnabled(in: delegate))
    }
}
