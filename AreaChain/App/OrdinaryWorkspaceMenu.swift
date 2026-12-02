import AppKit
import SwiftUI

extension AppLaunchPolicy {
    var showsOrdinaryStatusMenu: Bool { self == .application }
}

@MainActor
enum OrdinaryWorkspaceMenuItem: CaseIterable {
    case workspace, search, settings, quit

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

    var body: some View {
        ForEach(OrdinaryWorkspaceMenuItem.allCases, id: \.self) { item in
            if item == .quit { Divider() }
            OrdinaryWorkspaceMenuButton(item: item, delegate: delegate)
        }
    }
}

struct OrdinaryWorkspaceMenuButton: View {
    let item: OrdinaryWorkspaceMenuItem
    @ObservedObject var delegate: AppDelegate

    var body: some View {
        Button {
            _ = NSApp.sendAction(item.selector, to: delegate, from: nil)
        } label: {
            Text(verbatim: item.title(in: delegate))
        }
        .disabled(!item.isEnabled(in: delegate))
    }
}
