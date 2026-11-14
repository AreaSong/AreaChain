import AppKit
import CoreContracts
import LocalData
import SwiftData
import SwiftUI

/// 同一 App 的隔离装配；不经过生产启动工厂，也不复制一份事项模型。
@MainActor final class InteractiveQAWorkspace {
    private let descriptor: InteractiveQASessionDescriptor
    private var store: TemporaryTaskStore
    private let container: ModelContainer
    private let navigation = WorkspaceNavigation(boardSelection: BoardSelection())
    let tasks: CoreTaskSession

    init(descriptor: InteractiveQASessionDescriptor) throws {
        self.descriptor = descriptor
        let library = LibraryID(rawValue: descriptor.libraryID)
        let opened = try TemporaryTaskStore(temporaryRoot: descriptor.root, scope: .init(library: library))
        store = opened
        container = try AppStartup.memoryContainer()
        tasks = CoreTaskSession(port: opened, library: library)
        navigation.selectedTab = .allItems
        tasks.installReconnect { [weak self] in
            guard let self else { throw InteractiveQASessionDescriptor.Failure.invalidSession }
            let current = try InteractiveQASessionDescriptor.load(
                path: self.descriptor.root.appendingPathComponent("session.json").path,
                identifier: self.descriptor.bundleIdentifier)
            guard current == self.descriptor else { throw InteractiveQASessionDescriptor.Failure.invalidSession }
            try self.store.close()
            let next = try TemporaryTaskStore(temporaryRoot: current.root, scope: .init(library: library))
            self.store = next
            return next
        }
        try tasks.refresh()
    }

    func show() {
        AppWindows.workspaceViewProvider = { [self] in
            AnyView(MainSplitWorkspaceView(navigation: navigation, coreTasks: tasks, presentsSearchOnAppear: false)
                .appChrome().modelContainer(container))
        }
        AppWindows.revealWorkspace(opening: .init(navigation: navigation, dismissOverlay: {},
            activate: AppWindows.activateForOpening, show: AppWindows.showWorkspaceWindow))
    }

    func close() throws {
        guard tasks.prepareToClose() else { throw CoreTaskFailure.unresolvedRequest }
        try store.close()
    }
}
