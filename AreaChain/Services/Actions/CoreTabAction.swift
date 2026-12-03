import AppKit
import ApplicationCore
import Observation

struct CoreTabNavigationSource: Equatable {
    let mount: UUID
    let tab: UUID
    let presentation: UUID
    let port: UUID?
    let recordPort: UUID?
    let search: CoreSearchSource?
    let queryPort: UUID?
    let searchPresentation: UUID?
    let previewIntent: UUID?
    let smartReturn: UUID?
    let trashReturn: UUID?
    let picker: UUID?
}

@MainActor @Observable final class CoreTabAction: BaseAction, CoreCommandAction {
    static let actionID: ActionID = "nav.tab"
    let registration = CommandRegistration(contract: .init(id: "nav.tab", version: 1), syntax: .init(
        paths: [["tab"], ["去页面"], ["go"]], parameters: [.init(key: "page", type: .text, required: true, positional: true)],
        input: .none, output: .none))
    private weak var workspace: CoreWorkspaceSession?
    private weak var library: OrdinaryLibraryWorkspaceSession?
    private weak var navigation: WorkspaceNavigation?
    private weak var registry: ActionRegistry?
    private weak var buffer: CoreCommandBuffer?
    private let ordinary: Bool
    private let mount = UUID()
    private let window: () -> NSWindow?
    private(set) var feedback: String?

    init(library: OrdinaryLibraryWorkspaceSession, window: ManagedWindowTarget) {
        self.library = library; workspace = library.workspace
        navigation = library.navigation; registry = library.registry; buffer = library.commandBuffer
        ordinary = true; self.window = { try? window.resolve().window }
        super.init(id: Self.actionID, titleKey: "nav.tab.title", englishTitle: "Switch Page", chineseTitle: "切换页面",
            commandNames: ["tab", "go", "去页面"], iconName: "sidebar.leading", category: .navigation, recordsUndo: false)
    }

    init(workspace: CoreWorkspaceSession, window: @escaping () -> NSWindow?) {
        self.workspace = workspace
        navigation = workspace.navigation; registry = workspace.registry; buffer = workspace.tasks.commandBuffer
        ordinary = false; self.window = window
        super.init(id: Self.actionID, titleKey: "nav.tab.title", englishTitle: "Switch Page", chineseTitle: "切换页面",
            commandNames: ["tab", "go", "去页面"], iconName: "sidebar.leading", category: .navigation, recordsUndo: false)
    }

    private var tabs: [WorkspaceTab] { ordinary ? library?.availableWorkspaceTabs ?? [] : workspace?.availableTabs ?? [] }
    var canShowSearchGuide: Bool { tabs.contains(.searchGuide) }

    func capture(requiresKey: Bool = true) -> CoreTabNavigationSource? {
        capture { window in window.isVisible && (!requiresKey || window.isKeyWindow) }
    }

    private func capture(windowIsEligible: (NSWindow) -> Bool) -> CoreTabNavigationSource? {
        guard let registry, let navigation, let buffer, registry.action(for: id) === self,
              let window = window(), windowIsEligible(window) else { return nil }
        if ordinary {
            guard let library, library.registry === registry, library.navigation === navigation,
                  library.commandBuffer === buffer, library.workspace === workspace else { return nil }
        } else if workspace == nil { return nil }
        if let workspace, !workspace.tasks.documentEditingAvailable { return nil }
        return .init(mount: mount, tab: navigation.tabGeneration, presentation: navigation.pageHelp.generation,
            port: workspace?.tasks.documentPortGeneration, recordPort: workspace?.records.documentPortGeneration, search: workspace?.search?.source,
            queryPort: workspace?.search?.portGeneration, searchPresentation: workspace?.search?.presentationGeneration,
            previewIntent: workspace?.previewIntentID, smartReturn: workspace?.currentSmartReturn?.id,
            trashReturn: workspace?.currentTrashInspection?.id, picker: workspace?.referencePicker?.id)
    }

    func invoke(_ tab: WorkspaceTab, source: CoreTabNavigationSource, command: CoreCommandSubmission? = nil,
                requiresKey: Bool = true) -> CoreCommandResult {
        guard let navigation, let buffer, capture(requiresKey: requiresKey) == source, command.map(buffer.matches) != false else {
            return .init(success: false, messageKey: "nav.tab.stale")
        }
        guard tabs.contains(tab) else { return reject("unified.page.unavailable") }
        if let workspace, let failure = workspace.retirePagePresentationForNavigation() { return reject(failure) }
        navigation.revealTab(tab)
        buffer.closeCommandHelp()
        feedback = nil
        if let command, buffer.matches(command) {
            if let workspace { workspace.restoreSearchInput("") }
            else { buffer.acknowledge(command) }
        }
        return .init(success: true, messageKey: "nav.tab.switched")
    }

    func sidebarChoice() -> ((WorkspaceTab) -> Void)? {
        // 普通面板可能在显示前构建侧栏，受管窗口票仍绑定该次挂载。操作时另核可见性与焦点。
        guard let source = capture(windowIsEligible: { ordinary || $0.isVisible }) else { return nil }
        return { [weak self] tab in _ = self?.invoke(tab, source: source) }
    }

    private func reject(_ key: String) -> CoreCommandResult {
        feedback = key
        return .init(success: false, messageKey: key)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let buffer, step.registration == registration, case .text(let word) = step.parameters["page"]?.first,
              let ticket = capture() else { return .init(success: false, messageKey: "nav.tab.stale") }
        let submitted = buffer.capture(source)
        guard buffer.matches(submitted) else { return .init(success: false, messageKey: "nav.tab.stale") }
        guard let tab = Self.match(word, in: tabs) else { return reject("unified.page.unavailable") }
        return invoke(tab, source: ticket, command: submitted)
    }

    static func match(_ word: String, in tabs: [WorkspaceTab]) -> WorkspaceTab? {
        let name = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = tabs.filter { tab in
            let titles = ["en", "zh-Hans"].map { L10n.string(String.LocalizationValue(tab.coreTitleKeyName), locale: Locale(identifier: $0)) }
            let words = [tab.rawValue] + WindowAndNavActions.aliases(for: tab) + titles
            return words.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        return matches.count == 1 ? matches.first : nil
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard context.host == "workspace", case .command(let syntax) = try CommandParser.parse(arguments.rawInput),
              let step = try CommandBinder.bind(syntax, registrations: [registration]).steps.first else {
            throw CoreContentFailure.invalidTarget
        }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func installCoreTabAction(library: OrdinaryLibraryWorkspaceSession, window: ManagedWindowTarget) {
        library.registry.register(CoreTabAction(library: library, window: window))
    }
}

extension WorkspaceTab {
    var coreTitleKeyName: String { self == .attachments ? "resources.title" : titleKeyName }
}

extension OrdinaryLibraryWorkspaceSession {
    var shortcutManagement: CoreSearchShortcutAction? {
        registry.action(for: CoreSearchShortcutAction.managementID) as? CoreSearchShortcutAction
    }
    var availableWorkspaceTabs: [WorkspaceTab] {
        (workspace?.availableTabs ?? []) + (mountedPreferenceChoice() == nil ? [] : [.settings])
            + (shortcutManagement == nil ? [] : [.shortcuts])
            + (registry.action(for: CoreTabAction.actionID) is CoreTabAction ? [.searchGuide] : [])
    }
}
