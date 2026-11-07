import ApplicationCore
import CoreContracts
import CoreData
import Domain
import Foundation

/// 仅本地临时 SQLite-backed 对照；上下文与 ORM 实体不离开此模块的同步边界。
public final class TemporaryCoreDataTaskStore: TaskPersistencePort, DocumentPersistencePort, @unchecked Sendable {
    enum JournalMode: String, Sendable { case wal = "WAL", rollbackDelete = "DELETE" }
    let coordinator: NSPersistentStoreCoordinator
    let scope: LibraryScope
    let lock = NSLock()
    private var closed = false
    var omitNextOccurrencePayload = false
    var omitNextDocumentPayload = false

    public convenience init(temporaryRoot: URL, filename: String = "tasks.sqlite", scope: LibraryScope) throws {
        try self.init(temporaryRoot: temporaryRoot, filename: filename, scope: scope, experimentalJournal: .wal)
    }

    // 只供测试复现不兼容模式；公开候选仍只提供经过既有契约验证的 WAL 路径。
    init(temporaryRoot: URL, filename: String = "tasks.sqlite", scope: LibraryScope, experimentalJournal: JournalMode) throws {
        let url = try Self.location(root: temporaryRoot, filename: filename)
        self.scope = scope
        let model = CoreDataModel.make()
        let existing = FileManager.default.fileExists(atPath: url.path)
        if existing { try Self.preflight(url, model: model, scope: scope, journal: experimentalJournal) }
        coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let options: [AnyHashable: Any] = [NSMigratePersistentStoresAutomaticallyOption: false,
            NSInferMappingModelAutomaticallyOption: false, NSPersistentStoreTimeoutOption: 3,
            NSSQLitePragmasOption: ["journal_mode": experimentalJournal.rawValue, "synchronous": "FULL"]]
        do {
            let store = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url, options: options)
            if !existing {
                var metadata = coordinator.metadata(for: store)
                metadata[CoreDataModel.formatKey] = 2; metadata[CoreDataModel.libraryKey] = scope.library.rawValue.uuidString
                coordinator.setMetadata(metadata, for: store)
                try operation(write: true, initializing: true) { context in
                    let row = NSEntityDescription.insertNewObject(forEntityName: "Scope", into: context)
                    row.setValue("bound", forKey: "key"); row.setValue(scope.library.rawValue.uuidString, forKey: "library")
                    row.setValue(2, forKey: "format")
                }
            } else { try operation { try self.validateRelations($0) } }
        } catch {
            for store in coordinator.persistentStores { try? coordinator.remove(store) }
            throw Self.mapped(error)
        }
    }

    public func close() throws {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        do { for store in coordinator.persistentStores { try coordinator.remove(store) }; closed = true }
        catch { throw Self.mapped(error) }
    }

    func operation<T>(write: Bool = false, initializing: Bool = false, _ body: @Sendable (NSManagedObjectContext) throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { throw TaskPersistenceError.unavailable }
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        context.mergePolicy = NSMergePolicy.error; context.undoManager = nil; context.stalenessInterval = 0
        return try context.performAndWait {
            do {
                if !initializing { _ = try scopeRecord(context); try validateRootKeys(context) }
                if write && !initializing { try validateRelations(context) }
                let result = try body(context)
                if write && context.hasChanges {
                    try validateRelations(context)
                    let documents = context.insertedObjects.union(context.updatedObjects).filter { $0.entity.name == "Document" }
                    if omitNextDocumentPayload, let document = documents.first {
                        document.setValue(nil, forKey: "payload"); omitNextDocumentPayload = false
                    }
                    try context.save()
                }
                return result
            } catch { context.rollback(); throw Self.mapped(error) }
        }
    }

    func validate(_ reference: ObjectRef) throws {
        guard reference.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
    }

    private static func preflight(_ url: URL, model: NSManagedObjectModel, scope: LibraryScope, journal: JournalMode) throws {
        do {
            guard try ReadOnlyJournalMode.read(url) == journal.rawValue.lowercased() else { throw TaskPersistenceError.unsupportedStore }
            // 单独的 metadataForPersistentStore 在本机可能初始化陌生 SQLite 的元表；只读协调器才是准入边界。
            let probe = NSPersistentStoreCoordinator(managedObjectModel: model)
            let store = try probe.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url,
                options: [NSReadOnlyPersistentStoreOption: true, NSMigratePersistentStoresAutomaticallyOption: false,
                          NSInferMappingModelAutomaticallyOption: false])
            defer { try? probe.remove(store) }
            guard store.isReadOnly else { throw TaskPersistenceError.unsupportedStore }
            let metadata = probe.metadata(for: store)
            guard metadata[CoreDataModel.formatKey] as? Int == 2,
                  model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) else { throw TaskPersistenceError.unsupportedStore }
            guard metadata[CoreDataModel.libraryKey] as? String == scope.library.rawValue.uuidString else { throw TaskPersistenceError.wrongLibrary }
        } catch let error as TaskPersistenceError { throw error }
        catch { throw TaskPersistenceError.unsupportedStore }
    }

    private static func location(root: URL, filename: String) throws -> URL {
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let actualRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let actualFile = actualRoot.appendingPathComponent(filename).resolvingSymlinksInPath().standardizedFileURL
        var directory: ObjCBool = false
        guard root.isFileURL, !filename.isEmpty, ![".", ".."].contains(filename), !filename.contains("/"),
              actualRoot.pathComponents.count > temporary.pathComponents.count, actualRoot.pathComponents.starts(with: temporary.pathComponents),
              actualFile.deletingLastPathComponent() == actualRoot,
              FileManager.default.fileExists(atPath: actualRoot.path, isDirectory: &directory), directory.boolValue else {
            throw TaskPersistenceError.invalidLocation
        }
        return actualFile
    }

    static func mapped(_ error: Error) -> Error {
        if error is TaskPersistenceError || error is DomainValidation { return error }
        if error is DocumentValidation || error is DocumentPersistenceError { return error }
        if error is OccurrenceSnapshotValidation { return TaskPersistenceError.corruptRecord }
        let native = error as NSError
        let details = native.userInfo[NSDetailedErrorsKey] as? [NSError] ?? []
        let codes = [native] + details
        let constraintCodes = [NSManagedObjectConstraintMergeError, NSManagedObjectConstraintValidationError]
        if codes.contains(where: { $0.domain == NSCocoaErrorDomain && constraintCodes.contains($0.code) }) {
            return TaskPersistenceError.duplicateIdentity
        }
        if codes.contains(where: { $0.domain == NSCocoaErrorDomain && [NSManagedObjectMergeError, NSPersistentStoreSaveConflictsError].contains($0.code) }) {
            return TaskPersistenceError.staleRevision
        }
        if native.domain == NSCocoaErrorDomain && native.code == NSPersistentStoreTimeoutError { return TaskPersistenceError.busy }
        if codes.contains(where: { $0.domain == NSCocoaErrorDomain && (1550...1690).contains($0.code) }) { return TaskPersistenceError.invalidOccurrence }
        return TaskPersistenceError.unavailable
    }
}
