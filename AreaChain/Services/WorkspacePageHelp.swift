import Foundation
import Observation

struct WorkspacePageHelpSource: Equatable {
    let navigation: UUID
    let key: String
    var port: UUID?
    var search: UUID?
}

/// 页面代次和弹层代次分别约束旧按钮与旧的系统关闭回调。
@MainActor @Observable
final class WorkspacePageHelp {
    private(set) var generation = UUID()
    private var shown: (source: WorkspacePageHelpSource, id: UUID)?
    @ObservationIgnored private var header: UUID?

    func mount(_ header: UUID) {
        guard self.header != header else { return }
        self.header = header
        invalidate()
    }

    func unmount(_ header: UUID) {
        guard self.header == header else { return }
        self.header = nil
        invalidate()
    }

    func presentation(for source: WorkspacePageHelpSource) -> UUID? {
        guard source.navigation == generation, shown?.source == source else { return nil }
        return shown?.id
    }

    @discardableResult
    func set(_ visible: Bool, source: WorkspacePageHelpSource, presentation expected: UUID? = nil) -> Bool {
        guard source.navigation == generation, expected.map({ presentation(for: source) == $0 }) != false else { return false }
        if visible {
            if presentation(for: source) == nil { shown = (source, UUID()) }
        } else if presentation(for: source) != nil {
            shown = nil
        }
        return true
    }

    func invalidate() {
        generation = UUID()
        clear()
    }

    func clear() {
        shown = nil
    }
}

extension WorkspaceNavigation {
    var legacyPageHelpSource: WorkspacePageHelpSource? {
        guard !isSearching, !isShowingShellPreview, selectedTagID == nil,
              let key = selectedTab.helpKeyName() else { return nil }
        return .init(navigation: pageHelp.generation, key: key)
    }
}

extension CoreWorkspaceSession {
    var hasPreview: Bool { preview != nil || metadataPreview != nil || resourcePreview != nil }

    var availableTabs: [WorkspaceTab] {
        var tabs: [WorkspaceTab] = dashboardAvailable ? [.dashboard] : []
        if todayAvailable { tabs.append(.today) }
        if attentionAvailable { tabs.append(.pending) }
        tabs.append(.allItems)
        if tasks.recurrence.isAvailable { tabs.append(.calendar) }
        if quadrantAvailable { tabs.append(.quadrant) }
        if ganttAvailable { tabs.append(.gantt) }
        tabs.append(.diary)
        if collections != nil { tabs.append(.collections) }
        if tags != nil { tabs.append(.tags) }
        if bookmarks != nil { tabs.append(.bookmarks) }
        if resources != nil { tabs.append(.attachments) }
        if clipboard != nil { tabs.append(.clipboard) }
        if trash != nil { tabs.append(.trash) }
        return tabs
    }

    var pageHelpSource: WorkspacePageHelpSource? {
        guard tasks.documentEditingAvailable, !hasPreview, search?.isPresented != true,
              !navigation.isSearching, !navigation.isShowingShellPreview, navigation.selectedTagID == nil,
              availableTabs.contains(navigation.selectedTab),
              let key = navigation.selectedTab.helpKeyName(forCore: true) else { return nil }
        return .init(navigation: navigation.pageHelp.generation, key: key,
                     port: tasks.documentPortGeneration, search: search?.presentationGeneration)
    }

    func invalidatePageHelpIfChanged(_ wasAbsent: Bool, _ isAbsent: Bool) {
        if wasAbsent != isAbsent { navigation.pageHelp.invalidate() }
    }
}
