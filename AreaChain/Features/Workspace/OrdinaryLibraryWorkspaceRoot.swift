import SwiftUI

/// 同一个工作台根随显式资料库会话变化。
struct OrdinaryLibraryWorkspaceRoot: View {
    @Bindable var session: OrdinaryLibraryWorkspaceSession

    var body: some View {
        MainSplitWorkspaceView(isolatedCore: session.navigation, workspace: session.workspace)
            .environment(\.ordinaryLibraryWorkspace, session)
    }
}

struct OrdinaryLibraryClosedPage: View {
    @Bindable var session: OrdinaryLibraryWorkspaceSession
    @Environment(\.locale) private var locale

    var body: some View {
        Text(verbatim: session.feedbackText(locale: locale))
            .font(DaybookType.body)
            .foregroundStyle(DaybookPalette.text.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("library.feedback")
    }
}

extension EnvironmentValues {
    @Entry var ordinaryLibraryWorkspace: OrdinaryLibraryWorkspaceSession? = nil
}

extension OrdinaryLibraryWorkspaceSession {
    var commandDiscovery: CoreCommandDiscovery {
        .init(registry: registry, buffer: commandBuffer, navigation: navigation, workspace: workspace)
    }

    func appearanceSettings(choose: @escaping (LocalPreferenceValue, AppearanceLanguageAction.Kind) -> String?) -> some View {
        SettingsView(appearanceChoice: choose,
            searchShortcutAction: registry.action(for: CoreSearchShortcutAction.actionID) as? CoreSearchShortcutAction)
            .id(navigation.tabGeneration)
            .id(registry.action(for: "pref.theme").map(ObjectIdentifier.init))
    }

    func headerContent(merging content: WorkspaceHeaderContent) -> WorkspaceHeaderContent {
        let operations: [OrdinaryLibraryOperation] = workspace == nil ? [.create, .open] : [.close]
        let buttons = operations.compactMap { operation -> WorkspaceHeaderAction? in
            guard let action = registry.action(for: .init(operation.rawValue)) as? OrdinaryLibraryAction else { return nil }
            return .init(id: operation.rawValue, title: LocalizedStringKey(operation.title), systemImage: operation.icon, isEnabled: work == nil) {
                _ = action.invoke()
            }
        }
        let showFeedback = workspace != nil && !["library.created", "library.opened"].contains(messageKey)
        let status = !showFeedback ? content.status : AnyView(
            Text(LocalizedStringKey(messageKey)).font(DaybookType.caption)
                .foregroundStyle(DaybookPalette.text.secondary).lineLimit(1).accessibilityIdentifier("library.feedback"))
        return .init(actions: buttons + content.actions, status: status)
    }
}
