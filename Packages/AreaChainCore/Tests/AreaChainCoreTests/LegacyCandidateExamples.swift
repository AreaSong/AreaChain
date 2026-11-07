import CoreData
import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

enum LegacyCandidateExamples {
    static func sqliteV1(_ fixture: TaskStoreExamples) throws -> DatabaseQueue {
        var configuration = Configuration(); configuration.journalMode = .wal
        let connection = try DatabaseQueue(path: fixture.url.path, configuration: configuration)
        try connection.writeWithoutTransaction { try $0.execute(sql: "PRAGMA wal_autocheckpoint=0; PRAGMA synchronous=FULL") }
        let definition = try DomainExamples.definition()
        let occurrence = try DomainExamples.occurrence()
        try connection.write { db in
            try db.execute(sql: """
                CREATE TABLE store_scope (library TEXT PRIMARY KEY NOT NULL, format INTEGER NOT NULL CHECK(format=1));
                CREATE TABLE tasks (library TEXT NOT NULL, object TEXT NOT NULL, revision TEXT NOT NULL, payload BLOB NOT NULL,
                    PRIMARY KEY(library, object), FOREIGN KEY(library) REFERENCES store_scope(library));
                CREATE TABLE occurrences (library TEXT NOT NULL, task TEXT NOT NULL, occurrence TEXT NOT NULL, revision TEXT NOT NULL, payload BLOB NOT NULL,
                    PRIMARY KEY(library, task, occurrence), FOREIGN KEY(library, task) REFERENCES tasks(library, object));
                PRAGMA user_version=1;
                """)
            try db.execute(sql: "INSERT INTO store_scope VALUES (?,1)", arguments: [ContractExamples.library.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO tasks VALUES (?,?,?,?)", arguments: [ContractExamples.library.rawValue.uuidString,
                ContractExamples.task.object.rawValue.uuidString, definition.reference.revision.rawValue.uuidString, TaskSnapshotCoding.encode(definition)])
            try db.execute(sql: "INSERT INTO occurrences VALUES (?,?,?,?,?)", arguments: [ContractExamples.library.rawValue.uuidString,
                ContractExamples.task.object.rawValue.uuidString, occurrence.reference.occurrence.rawValue.uuidString,
                occurrence.revision.rawValue.uuidString, TaskSnapshotCoding.encode(occurrence)])
        }
        return connection
    }

    static func coreDataV1(_ fixture: TaskStoreExamples) throws -> NSPersistentStoreCoordinator {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: legacyModel())
        let store = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: fixture.url,
            options: [NSSQLitePragmasOption: ["journal_mode": "WAL", "wal_autocheckpoint": "0"]])
        var metadata = coordinator.metadata(for: store)
        metadata["AreaChainCandidateFormat"] = 1; metadata["AreaChainCandidateLibrary"] = ContractExamples.library.rawValue.uuidString
        coordinator.setMetadata(metadata, for: store)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator; context.mergePolicy = NSMergePolicy.error
        try context.performAndWait {
            let scope = NSEntityDescription.insertNewObject(forEntityName: "Scope", into: context)
            scope.setValue("bound", forKey: "key"); scope.setValue(ContractExamples.library.rawValue.uuidString, forKey: "library")
            scope.setValue(1, forKey: "format")
            let task = NSEntityDescription.insertNewObject(forEntityName: "Task", into: context)
            task.setValue(ContractExamples.library.rawValue.uuidString, forKey: "library")
            task.setValue(ContractExamples.task.object.rawValue.uuidString, forKey: "object")
            task.setValue(DomainExamples.taskRevision.rawValue.uuidString, forKey: "revision")
            task.setValue(try TaskSnapshotCoding.encode(DomainExamples.definition()), forKey: "payload")
            task.setValue(scope, forKey: "scope")
            let occurrence = NSEntityDescription.insertNewObject(forEntityName: "Occurrence", into: context)
            occurrence.setValue(ContractExamples.library.rawValue.uuidString, forKey: "library")
            occurrence.setValue(ContractExamples.task.object.rawValue.uuidString, forKey: "task")
            occurrence.setValue(DomainExamples.occurrenceID.rawValue.uuidString, forKey: "occurrence")
            occurrence.setValue(DomainExamples.initialRevision.rawValue.uuidString, forKey: "revision")
            occurrence.setValue(try TaskSnapshotCoding.encode(DomainExamples.occurrence()), forKey: "payload")
            occurrence.setValue(task, forKey: "parent")
            try context.save()
        }
        return coordinator
    }

    static func readLegacyCoreData(_ coordinator: NSPersistentStoreCoordinator) throws -> TaskOccurrence {
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return try context.performAndWait {
            let rows = try context.fetch(NSFetchRequest<NSManagedObject>(entityName: "Occurrence"))
            guard rows.count == 1, let data = rows[0].value(forKey: "payload") as? Data else { throw TaskPersistenceError.corruptRecord }
            return try TaskSnapshotCoding.occurrence(from: data)
        }
    }

    static func close(_ coordinator: NSPersistentStoreCoordinator) throws {
        for store in coordinator.persistentStores { try coordinator.remove(store) }
    }

    static func legacyModel() -> NSManagedObjectModel {
        let scope = entity("Scope", fields: [("key", .stringAttributeType), ("library", .stringAttributeType), ("format", .integer16AttributeType)])
        scope.uniquenessConstraints = [["key"]]
        let task = entity("Task", fields: [("library", .stringAttributeType), ("object", .stringAttributeType),
            ("revision", .stringAttributeType), ("payload", .binaryDataAttributeType)])
        task.uniquenessConstraints = [["library", "object"]]
        let occurrence = entity("Occurrence", fields: [("library", .stringAttributeType), ("task", .stringAttributeType),
            ("occurrence", .stringAttributeType), ("revision", .stringAttributeType), ("payload", .binaryDataAttributeType)])
        occurrence.uniquenessConstraints = [["library", "task", "occurrence"]]
        relate(scope, task, parent: "scope", children: "tasks")
        relate(task, occurrence, parent: "parent", children: "occurrences")
        let model = NSManagedObjectModel(); model.entities = [scope, task, occurrence]
        model.versionIdentifiers = ["AreaChainCoreDataCandidate1"]
        return model
    }

    private static func entity(_ name: String, fields: [(String, NSAttributeType)]) -> NSEntityDescription {
        let entity = NSEntityDescription(); entity.name = name; entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        entity.properties = fields.map { name, type in
            let field = NSAttributeDescription(); field.name = name; field.attributeType = type; field.isOptional = false
            return field
        }
        return entity
    }
    private static func relate(_ parentEntity: NSEntityDescription, _ childEntity: NSEntityDescription, parent: String, children: String) {
        let one = NSRelationshipDescription(); one.name = parent; one.destinationEntity = parentEntity
        one.minCount = 0; one.maxCount = 1; one.isOptional = true; one.deleteRule = .nullifyDeleteRule
        let many = NSRelationshipDescription(); many.name = children; many.destinationEntity = childEntity
        many.minCount = 0; many.maxCount = 0; many.isOptional = true; many.deleteRule = .denyDeleteRule
        one.inverseRelationship = many; many.inverseRelationship = one
        parentEntity.properties.append(many); childEntity.properties.append(one)
    }
}

struct CandidateFileBytes: Equatable {
    let main: Data
    let wal: Data?
    init(_ url: URL) throws {
        main = try Data(contentsOf: url)
        let walURL = URL(fileURLWithPath: url.path + "-wal")
        wal = try FileManager.default.fileExists(atPath: walURL.path) ? Data(contentsOf: walURL) : nil
    }
}
