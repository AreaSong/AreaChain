import ApplicationCore
import CoreContracts
import Foundation
import LocalData
import Observation

@MainActor struct OrdinaryClipboardSource {
    let reader: CoreClipboardObservationReader
    var makeRecordPort: ((any ClipboardRecordPort) -> any ClipboardRecordPort) = { $0 }

    func connect(store: TemporaryTaskStore, library: LibraryID, buffer: CoreCommandBuffer) -> CoreClipboardSession {
        let records = CoreClipboardRecords(port: makeRecordPort(store), library: library, commandBuffer: buffer)
        return CoreClipboardSession(port: store, library: library, commandBuffer: buffer, reader: reader, records: records)
    }
}

@MainActor struct OrdinaryClipboardFilesSource {
    private let testSession: InteractiveQASessionDescriptor
    let boardName: String
    var observePublication: ((CoreClipboardFilePublicationStage) throws -> Void)?

    init(testSession: InteractiveQASessionDescriptor) throws {
        try testSession.requireTestingTemporary()
        self.testSession = testSession
        boardName = testSession.bundleIdentifier + ".clipboard.files." + testSession.sessionID.uuidString
    }

    func reader(library: LibraryID) throws -> CoreClipboardFilesReader {
        try testSession.requireTestingTemporary()
        return try .init(name: boardName, sourceReader: .init(root: testSession.resourceSources()), library: library)
    }
}

@MainActor struct OrdinaryDeliveryTargets {
    private let files: CoreResourceDeliveryFiles
    let pasteboard: CoreResourceDeliveryPasteboard
    var confirmWrite: ((CoreResourceDeliveryReceipt) -> Bool)?
    var exportRoot: URL { files.root }

    init(testSession: InteractiveQASessionDescriptor, pasteboard: CoreResourceDeliveryPasteboard) throws {
        files = try CoreResourceDeliveryFiles.testing(session: testSession)
        self.pasteboard = pasteboard
    }

    func effects() -> CoreResourceDeliveryEffects {
        var effects = CoreResourceDeliveryEffects(files: files, pasteboard: pasteboard)
        guard let confirmWrite else { return effects }
        let write = effects.write
        effects.write = { id, target, payload in
            let receipt = try await write(id, target, payload)
            guard confirmWrite(receipt) else { throw CoreResourceDeliveryFailure.uncertain }
            return receipt
        }
        return effects
    }
}

@MainActor struct OrdinaryBookmarkSource {
    var observeArchiveWrite: CoreBookmarkArchiveWriteObservation?

    func client() -> CoreBookmarkHTTP? { CoreBookmarkOfflineFixture.client() }
}

@MainActor struct OrdinarySyntheticCaptureSource {
    var observeWrite: ((CoreCaptureWriteStage) throws -> Void)?

    func connect(store: TemporaryTaskStore, library: LibraryID) -> CoreCaptureWorkspace {
        let scene = CoreSyntheticCaptureScene()
        return .init(session: .init(provider: scene.provider(), limits: scene.limits),
            bridge: .init(port: store, library: library, observeWrite: observeWrite), targets: scene.targets, policy: .init())
    }
}

/// 一个工作台根保留当前会话；生命周期动作从不走全局注册表或旧库。
@MainActor @Observable final class OrdinaryLibraryWorkspaceSession {
    private struct OpenWorkspace {
        let store: TemporaryTaskStore
        let workspace: CoreWorkspaceSession
    }
    private let slot: OrdinaryLocalLibrary.Slot
    let preferences: AppPreferences?
    private let appHistory: ActionHistoryStore
    private let bookmarkSource: OrdinaryBookmarkSource?
    private let captureSource: OrdinarySyntheticCaptureSource?
    private let deliveryTargets: OrdinaryDeliveryTargets?
    private let ocrOutput: CoreResourceDeliveryPasteboard?
    private let clipboardSource: OrdinaryClipboardSource?
    private let clipboardFilesSource: OrdinaryClipboardFilesSource?
    private let resourceSourceReader: CoreResourceSourceReader?
    private let diagnosticOutput: ProjectDiagnostics.Output?
    private let closeStore: (TemporaryTaskStore) throws -> Void
    private var closedRegistry: ActionRegistry
    private let closedNavigation = WorkspaceNavigation(boardSelection: BoardSelection())
    private var closedBuffer = CoreCommandBuffer()
    @ObservationIgnored var workspaceDidChange: (() -> Void)?
    @ObservationIgnored private var confirmApplicationQuit: ((CoreCommandSubmission) -> Bool)?
    private var active: OpenWorkspace? {
        didSet { workspaceDidChange?() }
    }
    private(set) var work: Task<Void, Never>?
    private(set) var messageKey = "library.choose"
    private(set) var messageArguments: [String] = []
    var workspace: CoreWorkspaceSession? { active?.workspace }
    var commandBuffer: CoreCommandBuffer { workspace?.tasks.commandBuffer ?? closedBuffer }
    var navigation: WorkspaceNavigation { workspace?.navigation ?? closedNavigation }
    var registry: ActionRegistry { workspace?.registry ?? closedRegistry }
    @ObservationIgnored private(set) lazy var diagnostics: ProjectDiagnostics? =
        diagnosticOutput.flatMap { ProjectDiagnostics.ordinary(shell: self, output: $0) }

    init(slot: OrdinaryLocalLibrary.Slot, resourceSourceReader: CoreResourceSourceReader? = nil,
         clipboardSource: OrdinaryClipboardSource? = nil, clipboardFilesSource: OrdinaryClipboardFilesSource? = nil,
         ocrOutput: CoreResourceDeliveryPasteboard? = nil,
         deliveryTargets: OrdinaryDeliveryTargets? = nil, bookmarkSource: OrdinaryBookmarkSource? = nil,
         preferences: AppPreferences? = nil, captureSource: OrdinarySyntheticCaptureSource? = nil,
         diagnosticOutput: ProjectDiagnostics.Output? = nil,
         closeStore: @escaping (TemporaryTaskStore) throws -> Void = { try $0.close() }) {
        self.slot = slot; self.resourceSourceReader = resourceSourceReader; self.clipboardSource = clipboardSource
        self.preferences = preferences
        let history = ActionHistoryStore.inMemory()
        appHistory = history
        closedRegistry = ActionRegistry(historyStore: history, registerBuiltins: false)
        self.clipboardFilesSource = clipboardFilesSource
        self.closeStore = closeStore
        self.ocrOutput = ocrOutput
        self.deliveryTargets = deliveryTargets
        self.bookmarkSource = bookmarkSource
        self.captureSource = captureSource
        self.diagnosticOutput = diagnosticOutput
        closedNavigation.selectedTab = .allItems
        registerClosedActions()
    }

    @discardableResult func submit() -> Bool {
        if let workspace { return workspace.submit(commandBuffer.text) }
        do {
            switch try CommandParser.parse(commandBuffer.text) {
            case .command(let pipeline):
                let result = try registry.performCoreCommand(pipeline, source: commandBuffer.text)
                return feedback(result.success, result.messageKey, arguments: result.messageArguments).success
            case .help:
                commandBuffer.presentCommandHelp()
                return feedback(true, "content.command.help").success
            case .search: return feedback(false, "library.choose").success
            }
        } catch { return feedback(false, "core.tasks.invalid").success }
    }

    func execute(_ operation: OrdinaryLibraryOperation, command: CoreCommandSubmission?) -> CoreCommandResult {
        guard work == nil else { return feedback(false, "library.processing") }
        if let command, !commandBuffer.matches(command) { return feedback(false, "library.sessionChanged") }
        switch operation {
        case .create, .open:
            guard active == nil else { return feedback(false, "library.sessionChanged") }
            startOpen(create: operation == .create, command: command)
            return feedback(false, "library.processing")
        case .close:
            guard let active else { return feedback(false, "library.sessionChanged") }
            guard active.workspace.checkCanClose(libraryCloseCommand: command) else {
                return feedback(false, active.workspace.messageKey)
            }
            active.workspace.tasks.taskGroup.cancelPreparation()
            do { try closeStore(active.store) }
            catch { return feedback(false, "library.closeFailed") }
            active.workspace.retireDocumentAccess()
            let buffer = active.workspace.tasks.commandBuffer
            buffer.onChange = nil
            active.workspace.clipboard?.retire()
            active.workspace.imageEdits?.retire()
            active.workspace.ocr?.retire()
            active.workspace.resourceDelivery?.retire()
            active.workspace.bookmarks?.archive?.retire()
            active.workspace.capture?.retire()
            active.workspace.finishClosing()
            if let command { buffer.acknowledge(command) }
            closedBuffer = CoreCommandBuffer()
            closedBuffer.text = buffer.text
            closedRegistry = ActionRegistry(historyStore: appHistory, registerBuiltins: false)
            registerClosedActions()
            self.active = nil
            return feedback(true, "library.closed")
        }
    }

    func prepareToTerminate(command: CoreCommandSubmission? = nil) -> Bool {
        if let command, !commandBuffer.matches(command) || !OrdinaryApplicationQuitAction.isRegisteredCommand(command.source, in: registry) {
            return false
        }
        let exclusion = command.map { WindowCloseSubmission.core(commandBuffer, $0) }
        guard !blocksWindowClosing(excluding: exclusion) else { return false }
        if active != nil { return execute(.close, command: command).success }
        if let command { commandBuffer.acknowledge(command) }
        return true
    }

    func installApplicationQuit(_ confirm: @escaping (CoreCommandSubmission) -> Bool) {
        confirmApplicationQuit = confirm
        installQuitAction(in: registry)
    }

    func requestApplicationQuit(_ command: CoreCommandSubmission) -> CoreCommandResult {
        guard commandBuffer.matches(command), let confirmApplicationQuit else { return feedback(false, "library.sessionChanged") }
        let prior = messageKey
        return confirmApplicationQuit(command)
            ? .init(success: true, messageKey: "core.tasks.ready")
            : .init(success: false, messageKey: messageKey == prior ? "workspace.quit.cancelled" : messageKey)
    }

    private func installQuitAction(in registry: ActionRegistry) {
        if confirmApplicationQuit != nil { registry.register(OrdinaryApplicationQuitAction(workspace: self)) }
    }

    func blocksWindowClosing(excluding submission: WindowCloseSubmission?) -> Bool {
        if work != nil { _ = feedback(false, "library.processing"); return true }
        guard active == nil else { return false }
        if case .core(let buffer, let command) = submission, buffer === closedBuffer, buffer.matches(command) { return false }
        let input = closedBuffer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.hasPrefix("/"), input != "/" else { return false }
        _ = feedback(false, "core.tasks.unsaved")
        return true
    }

    private func startOpen(create: Bool, command: CoreCommandSubmission?) {
        let slot = slot, input = closedBuffer
        work = Task {
            defer { self.work = nil }
            do {
                let opened = try await Task.detached { try create ? slot.createAndOpen() : slot.openExisting() }.value
                do {
                    try Task.checkCancellation()
                    let buffer = CoreCommandBuffer()
                    if command.map(input.matches) != true { buffer.text = input.text }
                    let navigation = WorkspaceNavigation(boardSelection: BoardSelection())
                    navigation.selectedTab = .allItems
                    let assembly = try CoreWorkspaceAssembly(port: opened.store, library: opened.library,
                        navigation: navigation, commandBuffer: buffer, appHistory: self.appHistory)
                    let resources = CoreResourceSession(port: opened.store, library: opened.library, commandBuffer: buffer)
                    let files = try self.makeClipboardFiles(store: opened.store, library: opened.library, buffer: buffer)
                    let clipboard = try self.makeClipboard(store: opened.store, library: opened.library, buffer: buffer, hasFiles: files != nil)
                    let capture = try self.makeCapture(store: opened.store, library: opened.library)
                    let images = CoreImageEditSession(resources: opened.store, library: opened.library, commandBuffer: buffer,
                        publications: .init(port: opened.store), draftPersistence: .init(port: opened.store))
                    let ocr = CoreOCRSession(port: opened.store, resources: opened.store, library: opened.library, commandBuffer: buffer,
                        outputs: .init(tasks: opened.store, records: opened.store), copyText: self.ocrOutput?.writeText)
                    let delivery = self.deliveryTargets.map { targets in
                        CoreResourceDeliverySession(resources: opened.store, library: opened.library, commandBuffer: buffer, effects: targets.effects())
                    }
                    let workspace = assembly.makeWorkspace(companions: .init(
                        resources: resources, sourceReader: self.resourceSourceReader, ocr: ocr, capture: capture, imageEdits: images,
                        delivery: delivery, clipboard: clipboard, bookmarkFetch: self.bookmarkSource?.client(),
                        bookmarkArchiveWrite: self.bookmarkSource?.observeArchiveWrite))
                    if let clipboard {
                        workspace.installClipboardRich(.init(port: opened.store, resources: opened.store,
                            clipboard: clipboard, decoder: { try CoreClipboardRichDecoder.decode(bytes: $0, mediaType: $1) }))
                    }
                    workspace.installCollections(.init(port: opened.store, library: opened.library, commandBuffer: buffer))
                    if let files { workspace.installClipboardFiles(files) }
                    try workspace.tasks.prepareForLibraryMount()
                    guard workspace.records.refresh(), resources.refresh() else { throw CoreContentFailure.invalidTarget }
                    workspace.registry.register(StandardActionCatalog.ordinaryLibraryActions([.close], workspace: self))
                    self.installQuitAction(in: workspace.registry)
                    try Task.checkCancellation()
                    self.active = .init(store: opened.store, workspace: workspace)
                } catch {
                    try? opened.store.close()
                    throw error
                }
                if let command { input.acknowledge(command) }
                _ = self.feedback(true, create ? "library.created" : "library.opened")
            } catch { _ = self.feedback(false, self.message(for: error)) }
        }
    }

    private func makeCapture(store: TemporaryTaskStore, library: LibraryID) throws -> CoreCaptureWorkspace? {
        if let captureSource {
            guard AppStartup.requireAllowed() == .testing else { throw AppLaunchPolicy.Rejection.testRuntime }
            return captureSource.connect(store: store, library: library)
        }
        guard try !store.listCapturedImports(limit: 1, after: nil).items.isEmpty else { return nil }
        return .init(session: .init(provider: nil, limits: CoreSyntheticCaptureScene.defaultLimits),
            bridge: .init(port: store, library: library), targets: [], policy: .init())
    }

    func installPreferences(for target: ManagedWindowTarget) {
        guard let preferences else { return }
        let registry = registry
        let checkMount = { [weak self, weak registry] in
            guard let self, let registry else { return false }
            return self.registry === registry && (try? target.resolve()) != nil
        }
        StandardActionCatalog.installCorePreferences(preferences, registry: registry, buffer: commandBuffer, workspace: workspace, isMounted: checkMount)
    }

    func mountedPreferenceChoice() -> ((LocalPreferenceValue, AppearanceLanguageAction.Kind) -> String?)? {
        guard let theme = registry.action(for: "pref.theme") as? AppearanceLanguageAction,
              let language = registry.action(for: "pref.language") as? AppearanceLanguageAction else { return nil }
        let navigation = navigation, generation = navigation.tabGeneration
        return { [weak self, weak navigation] value, kind in
            let action = kind == .theme ? theme : language
            return action.choose(value, validate: {
                guard let self, let navigation, self.navigation === navigation,
                      navigation.selectedTab == .settings, navigation.tabGeneration == generation else {
                    throw CoreContentFailure.invalidTarget
                }
            })
        }
    }

    private func makeClipboardFiles(store: TemporaryTaskStore, library: LibraryID, buffer: CoreCommandBuffer) throws -> CoreClipboardFilesSession? {
        let reader = try clipboardFilesSource?.reader(library: library)
        if reader == nil, try store.listFileImportBatches(limit: 1).items.isEmpty { return nil }
        return .init(port: store, library: library, commandBuffer: buffer, reader: reader,
            observePublication: clipboardFilesSource?.observePublication)
    }

    private func makeClipboard(store: TemporaryTaskStore, library: LibraryID, buffer: CoreCommandBuffer,
                               hasFiles: Bool) throws -> CoreClipboardSession? {
        if let clipboardSource { return clipboardSource.connect(store: store, library: library, buffer: buffer) }
        if !hasFiles, try !hasClipboardHistory(in: store) { return nil }
        return .init(port: store, library: library, commandBuffer: buffer, reader: nil,
            records: .init(port: store, library: library, commandBuffer: buffer))
    }

    private func hasClipboardHistory(in store: TemporaryTaskStore) throws -> Bool {
        if try !store.listClipboardRetentions(limit: 1).items.isEmpty { return true }
        if try !store.listClipboardRecords(limit: 1).items.isEmpty { return true }
        return try !store.listClipboardRich(limit: 1).items.isEmpty
    }

    private func registerClosedActions() {
        closedRegistry.register(StandardActionCatalog.ordinaryLibraryActions([.create, .open], workspace: self))
        installQuitAction(in: closedRegistry)
    }

    private func message(for error: Error) -> String {
        switch error as? OrdinaryLocalLibraryError {
        case .missingLibrary: "library.missing"
        case .incompleteCreation: "library.incomplete"
        case .alreadyExists: "library.exists"
        case .ambiguousSelection: "library.ambiguous"
        case .busy: "library.busy"
        default: "library.failed"
        }
    }

    func reportUnavailableEntry() { _ = feedback(false, "workspace.entry.unavailable") }

    func feedbackText(locale: Locale) -> String {
        if messageArguments.isEmpty { return L10n.string(String.LocalizationValue(messageKey), locale: locale) }
        return L10n.format(messageKey, locale: locale, arguments: messageArguments)
    }

    private func feedback(_ success: Bool, _ key: String, arguments: [String] = []) -> CoreCommandResult {
        messageKey = key
        messageArguments = arguments
        return .init(success: success, messageKey: key, messageArguments: arguments)
    }
}

private extension CoreTaskSession {
    /// 新会话沿原聚合首读准入，列表页面挂载后再启动自身的读取。
    func prepareForLibraryMount() throws {
        try refreshAll()
        reportListRefresh()
    }
}
