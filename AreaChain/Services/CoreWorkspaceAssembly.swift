import ApplicationCore
import CoreContracts

/// 已打开的内容端口共用一个输入缓冲、动作注册表和导航。
@MainActor
struct CoreWorkspaceAssembly {
    let tasks: CoreTaskSession
    private let records: CoreRecordSession
    private let objects: any DocumentObjectPersistencePort
    private let search: any ContentSearchPort
    private let navigation: WorkspaceNavigation
    private let preferences: AppPreferences?

    init(port: any TaskAggregatePersistencePort & RecordPersistencePort & DocumentObjectPersistencePort & ContentSearchPort,
         library: LibraryID, navigation: WorkspaceNavigation, commandBuffer: CoreCommandBuffer? = nil,
         preferences: AppPreferences? = nil, appHistory: ActionHistoryStore? = nil) throws {
        try self.init(tasks: CoreTaskSession(port: port, library: library, commandBuffer: commandBuffer, appHistory: appHistory), recordPort: port,
            objects: port, search: port, navigation: navigation, preferences: preferences)
    }

    init(tasks: CoreTaskSession, recordPort: any RecordPersistencePort, objects: any DocumentObjectPersistencePort,
         search: any ContentSearchPort, navigation: WorkspaceNavigation, preferences: AppPreferences? = nil) throws {
        self.tasks = tasks
        records = try CoreRecordSession(port: recordPort, library: tasks.library, commandBuffer: tasks.commandBuffer)
        self.objects = objects
        self.search = search
        self.navigation = navigation
        self.preferences = preferences
    }

    func makeWorkspace(companions: CoreWorkspaceCompanions = .init()) -> CoreWorkspaceSession {
        let workspace = CoreWorkspaceSession(tasks: tasks, records: records, objects: objects, navigation: navigation, searchPort: search,
            resources: companions.resources, resourceSourceReader: companions.sourceReader, ocr: companions.ocr,
            capture: companions.capture, imageEdits: companions.imageEdits, resourceDelivery: companions.delivery,
            clipboard: companions.clipboard)
        if let port = objects as? any BookmarkPersistencePort {
            workspace.bookmarks = .init(port: port, library: tasks.library, buffer: tasks.commandBuffer)
            workspace.registry.register(CoreBookmarkOperation.allCases.map { CoreBookmarkAction($0, workspace: workspace) })
            if let archives = objects as? any BookmarkOfflinePersistencePort, let resources = objects as? any ResourcePersistencePort {
                workspace.installBookmarkArchive(port: archives, resources: resources, client: companions.bookmarkFetch,
                    observeWrite: companions.bookmarkArchiveWrite)
            }
        }
        if let preferences {
            StandardActionCatalog.installCorePreferences(preferences, registry: tasks.registry, buffer: tasks.commandBuffer,
                workspace: workspace, isMounted: { true })
        }
        return workspace
    }
}

/// 由宿主提供已装配的伴随服务；基础事项、记录和搜索无需创建这些依赖。
struct CoreWorkspaceCompanions {
    var resources: CoreResourceSession?
    var sourceReader: CoreResourceSourceReader?
    var ocr: CoreOCRSession?
    var capture: CoreCaptureWorkspace?
    var imageEdits: CoreImageEditSession?
    var delivery: CoreResourceDeliverySession?
    var clipboard: CoreClipboardSession?
    var bookmarkFetch: CoreBookmarkHTTP?
    var bookmarkArchiveWrite: CoreBookmarkArchiveWriteObservation?
}
