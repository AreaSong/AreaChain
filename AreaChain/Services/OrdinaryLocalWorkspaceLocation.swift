import CoreContracts
import LocalData

/// 当前只推导候选位置；日用启动仍由原数据装配负责。
enum OrdinaryLocalWorkspaceLocation {
    static func candidate(library: LibraryID) throws -> OrdinaryLocalLibrary {
        guard AppStartup.policy == .application else { throw OrdinaryLocalLibraryError.invalidLocation }
        return try .managedCandidate(library: library)
    }
}
