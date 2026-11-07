import CoreData
import Foundation

enum CoreDataModel {
    static let formatKey = "AreaChainCandidateFormat"
    static let libraryKey = "AreaChainCandidateLibrary"

    static func make() -> NSManagedObjectModel {
        let scope = entity("Scope", attributes: [attribute("key"), attribute("library"), attribute("format", type: .integer16AttributeType)])
        scope.uniquenessConstraints = [["key"]]
        let task = entity("Task", attributes: [attribute("library"), attribute("object"), attribute("revision"),
            attribute("payload", type: .binaryDataAttributeType)])
        task.uniquenessConstraints = [["library", "object"]]
        let occurrence = entity("Occurrence", attributes: [attribute("library"), attribute("task"), attribute("occurrence"),
            attribute("revision"), attribute("payload", type: .binaryDataAttributeType)])
        occurrence.uniquenessConstraints = [["library", "task", "occurrence"]]
        relate(parent: scope, children: task, childrenKey: "tasks", parentKey: "scope")
        relate(parent: task, children: occurrence, childrenKey: "occurrences", parentKey: "parent")
        let model = NSManagedObjectModel()
        model.versionIdentifiers = ["AreaChainCoreDataCandidate1"]
        model.entities = [scope, task, occurrence]
        return model
    }

    private static func attribute(_ name: String, type: NSAttributeType = .stringAttributeType) -> NSAttributeDescription {
        let attribute = NSAttributeDescription()
        attribute.name = name; attribute.attributeType = type; attribute.isOptional = false
        return attribute
    }

    private static func entity(_ name: String, attributes: [NSAttributeDescription]) -> NSEntityDescription {
        let entity = NSEntityDescription()
        entity.name = name; entity.managedObjectClassName = NSStringFromClass(CandidateRecord.self)
        entity.properties = attributes
        return entity
    }

    private static func relate(parent: NSEntityDescription, children: NSEntityDescription, childrenKey: String, parentKey: String) {
        let many = NSRelationshipDescription()
        many.name = childrenKey; many.destinationEntity = children; many.minCount = 0; many.maxCount = 0
        many.isOptional = true; many.deleteRule = .denyDeleteRule
        let one = NSRelationshipDescription()
        one.name = parentKey; one.destinationEntity = parent; one.minCount = 0; one.maxCount = 1
        // Core Data 唯一约束不支持 mandatory inverse + deny；业务必需关系由实体验证与仓储共同守住。
        one.isOptional = true; one.deleteRule = .nullifyDeleteRule
        one.inverseRelationship = many; many.inverseRelationship = one
        parent.properties.append(many); children.properties.append(one)
    }
}

@objc(AreaChainCandidateRecord)
final class CandidateRecord: NSManagedObject {
    override func validateForInsert() throws { try super.validateForInsert(); try validateParent() }
    override func validateForUpdate() throws { try super.validateForUpdate(); try validateParent() }

    private func validateParent() throws {
        let key: String
        switch entity.name {
        case "Task": key = "scope"
        case "Occurrence": key = "parent"
        default: return
        }
        guard let parent = value(forKey: key) as? NSManagedObject, !parent.isDeleted else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSValidationMissingMandatoryPropertyError,
                          userInfo: [NSValidationKeyErrorKey: key])
        }
    }
}
