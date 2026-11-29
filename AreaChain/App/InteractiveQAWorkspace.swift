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
    private let preferences: AppPreferences
    private let navigation = WorkspaceNavigation(boardSelection: BoardSelection())
    var tasks: CoreTaskSession { workspace.tasks }
    var records: CoreRecordSession { workspace.records }
    let resources: CoreResourceSession
    let capture: CoreCaptureWorkspace
    let imageEdits: CoreImageEditSession
    let ocr: CoreOCRSession
    let workspace: CoreWorkspaceSession

    init(descriptor: InteractiveQASessionDescriptor) throws {
        self.descriptor = descriptor
        let library = LibraryID(rawValue: descriptor.libraryID)
        let opened = try TemporaryTaskStore(temporaryRoot: descriptor.root, scope: .init(library: library))
        store = opened
        container = try AppStartup.memoryContainer()
        let effects = LocalPreferenceEffects.live
        preferences = AppPreferences(effects: .init(applyAppearance: effects.applyAppearance, post: effects.post))
        let assembly = try CoreWorkspaceAssembly(port: opened, library: library, navigation: navigation, preferences: preferences)
        let commandBuffer = assembly.tasks.commandBuffer
        resources = CoreResourceSession(port: opened, library: library, commandBuffer: commandBuffer)
        ocr = CoreOCRSession(port: opened, resources: opened, library: library, commandBuffer: commandBuffer,
            outputs: .init(tasks: opened, records: opened), copyText: { try SystemClipboardTextWriter.shared.write($0) })
        imageEdits = CoreImageEditSession(resources: opened, library: library, commandBuffer: commandBuffer,
            publications: .init(port: opened), draftPersistence: .init(port: opened))
        let captureScene = CoreSyntheticCaptureScene()
        capture = CoreCaptureWorkspace(session: CoreCaptureSession(provider: captureScene.provider(), limits: captureScene.limits),
            bridge: CoreCapturedResourceBridge(port: opened, library: library), targets: captureScene.targets,
            policy: .init(), ownWindowSource: CoreCaptureOwnWindowSource.prepare, platformDirectory: CoreSCKCaptureDirectory())
        let sourceRoot = descriptor.root.appendingPathComponent("ResourceSources", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        guard let sourceInfo = try? sourceRoot.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
              sourceInfo.isSymbolicLink == false, sourceInfo.isDirectory == true,
              sourceRoot.resolvingSymlinksInPath().deletingLastPathComponent() == descriptor.root else {
            throw InteractiveQASessionDescriptor.Failure.invalidSession
        }
        workspace = assembly.makeWorkspace(companions: .init(
            resources: resources, sourceReader: CoreResourceSourceReader(root: sourceRoot), ocr: ocr, capture: capture, imageEdits: imageEdits,
            delivery: .init(resources: opened, library: library, commandBuffer: commandBuffer,
                effects: .init(files: try CoreResourceDeliveryFiles(session: descriptor),
                    pasteboard: try CoreResourceDeliveryPasteboard(name: descriptor.bundleIdentifier + ".delivery." + descriptor.sessionID.uuidString))),
            clipboard: CoreClipboardSession(port: opened, library: library, commandBuffer: commandBuffer,
                reader: try .init(name: descriptor.bundleIdentifier + ".clipboard." + descriptor.sessionID.uuidString),
                records: .init(port: opened, library: library, commandBuffer: commandBuffer)), bookmarkFetch: CoreBookmarkOfflineFixture.client()))
        workspace.installCollections(.init(port: opened, library: library, commandBuffer: commandBuffer))
        if let clipboard = workspace.clipboard {
            workspace.installClipboardFiles(.init(port: opened, library: library, commandBuffer: tasks.commandBuffer,
                reader: try .init(name: descriptor.bundleIdentifier + ".clipboard.files." + descriptor.sessionID.uuidString,
                    sourceReader: CoreResourceSourceReader(root: sourceRoot), library: library)))
            workspace.installClipboardRich(.init(port: opened, resources: opened, clipboard: clipboard,
                decoder: { try CoreClipboardRichDecoder.decode(bytes: $0, mediaType: $1) }))
        }
        navigation.selectedTab = .allItems
        tasks.installReconnect { [weak self] in
            guard let self else { throw InteractiveQASessionDescriptor.Failure.invalidSession }
            let current = try InteractiveQASessionDescriptor.load(
                path: self.descriptor.root.appendingPathComponent("session.json").path,
                identifier: self.descriptor.bundleIdentifier)
            guard current == self.descriptor else { throw InteractiveQASessionDescriptor.Failure.invalidSession }
            guard self.workspace.resourceWork == nil, !self.ocr.isBusy, !self.capture.isBusy, !self.imageEdits.isBusy,
                  !self.imageEdits.hasDraftPersistenceWork, self.workspace.resourceDelivery?.canClose != false,
                  self.workspace.clipboard?.canClose != false, self.workspace.collections?.canClose != false,
                  self.workspace.bookmarks?.canClose != false else {
                throw CoreResourceFailure.unresolvedRequest
            }
            self.workspace.cancelSearchBeforeStoreClose()
            try self.store.close()
            let next = try TemporaryTaskStore(temporaryRoot: current.root, scope: .init(library: library))
            self.store = next
            try self.workspace.collections?.replacePort(next)
            self.records.replacePort(next)
            self.resources.replacePort(next)
            self.ocr.replace(port: next, resources: next)
            self.ocr.outputs?.replace(tasks: next, records: next)
            self.capture.bridge.replacePort(next)
            self.imageEdits.replaceResources(next)
            self.workspace.resourceDelivery?.replaceResources(next)
            try self.workspace.clipboard?.replacePort(next)
            try self.workspace.clipboard?.files?.replacePort(next)
            try self.workspace.clipboard?.records?.replacePort(next)
            try self.workspace.clipboard?.rich?.replace(port: next, resources: next)
            self.imageEdits.publications?.replacePort(next)
            self.imageEdits.draftPersistence?.replacePort(next)
            self.workspace.replaceObjectPort(next)
            self.workspace.replaceSearchPort(next)
            _ = self.records.refresh(); _ = self.resources.refresh()
            return next
        }
        try tasks.refresh()
        guard resources.refresh() else { throw CoreResourceFailure.invalidInput }
        guard records.refresh() else { throw CoreRecordFailure.invalidInput }
    }

    func show() {
        AppWindows.workspacePreferences = preferences
        PanelWindowController.workspace.installManagedCloseWorkspace(workspace)
        AppWindows.workspaceViewProvider = { [self] in
            AnyView(MainSplitWorkspaceView(isolatedCore: workspace.navigation, workspace: workspace)
                .appChrome(prefs: preferences).modelContainer(container))
        }
        AppWindows.revealWorkspace(opening: .init(navigation: navigation, dismissOverlay: {},
            activate: AppWindows.activateForOpening, show: AppWindows.showWorkspaceWindow))
    }

    func close() throws {
        guard workspace.prepareToClose() else { throw CoreTaskFailure.unresolvedRequest }
        try store.close()
    }
}
