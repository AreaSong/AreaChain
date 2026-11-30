import Foundation
import SwiftData

struct PersistenceSession {
    var container: ModelContainer
    var isFallback: Bool
    var openError: String?
}

enum Persistence {
    static let session: PersistenceSession = makeSession()

    static func permitsLegacySession(for policy: AppLaunchPolicy) -> Bool {
        policy == .testing || policy == .interactiveQA
    }

    static func makeSession() -> PersistenceSession {
        guard permitsLegacySession(for: AppStartup.requireAllowed()) else {
            fatalError("Legacy storage is unavailable in the application workspace")
        }
        do {
            let container = try ModelContainer(for: Schema(AreaChainSchema.models),
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            return PersistenceSession(container: container, isFallback: false, openError: nil)
        } catch {
            fatalError("无法打开内存库：\(error)")
        }
    }

    static func resetStoreOnDisk(
        base: URL = AppGroup.containerURL,
        removeItem: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) {
        // 同步基线属于被重置的数据集，不能随旧任务绑定遗留到新库。
        let filenames = ["areachain.store", "areachain.store-shm", "areachain.store-wal", CalendarSyncStorage.ledgerFilename]
        for filename in filenames {
            try? removeItem(base.appending(path: filename))
        }
        try? removeItem(AttachmentStore.directory())
    }
}
