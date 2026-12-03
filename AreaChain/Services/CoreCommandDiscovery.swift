import Foundation

/// 指南和弹层都只为当前工作台输入生成预填操作。
@MainActor
struct CoreCommandDiscovery {
    enum Origin {
        case guide
        case help(UUID)

        @MainActor fileprivate func matches(_ navigation: WorkspaceNavigation, buffer: CoreCommandBuffer,
                                            workspace: CoreWorkspaceSession?) -> Bool {
            switch self {
            case .guide:
                navigation.selectedTab == .searchGuide && workspace?.hasPreview != true && workspace?.search?.isPresented != true
            case .help(let id): buffer.commandHelp == id
            }
        }
    }

    let registry: ActionRegistry
    let buffer: CoreCommandBuffer
    let navigation: WorkspaceNavigation
    let workspace: CoreWorkspaceSession?

    private var tab: CoreTabAction? { registry.action(for: CoreTabAction.actionID) as? CoreTabAction }

    func prefill(_ entry: CoreCommandHelpEntry, from origin: Origin) -> (() -> Bool)? {
        guard let tab, let page = tab.capture(requiresKey: false), origin.matches(navigation, buffer: buffer, workspace: workspace),
              let focus = registry.action(for: CoreSearchFocusAction.actionID) as? CoreSearchFocusAction,
              let field = focus.capture(requiresKey: false), entry.isCurrent(in: registry) else { return nil }
        let input = buffer.capture(buffer.text)
        return { [weak tab, weak focus, weak registry, weak buffer, weak navigation, weak workspace] in
            guard let tab, let focus, let registry, let buffer, let navigation else { return false }
            return focus.prefill(entry.prefillText, ticket: field, replacing: input) {
                tab.capture() == page && origin.matches(navigation, buffer: buffer, workspace: workspace)
                    && entry.isCurrent(in: registry)
            }
        }
    }

    func showGuide(from help: UUID) -> (() -> Void)? {
        guard let tab, tab.canShowSearchGuide, let page = tab.capture(requiresKey: false), buffer.commandHelp == help else { return nil }
        let input = buffer.capture(buffer.text)
        return { [weak tab, weak buffer] in
            guard let tab, let buffer, buffer.commandHelp == help, buffer.matches(input) else { return }
            _ = tab.invoke(.searchGuide, source: page)
        }
    }
}
