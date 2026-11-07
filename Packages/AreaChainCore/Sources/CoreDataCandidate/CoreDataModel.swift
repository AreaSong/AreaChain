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
        let root = entity("ObjectRoot", attributes: [attribute("library"), attribute("object"), attribute("kind")])
        root.uniquenessConstraints = [["library", "object"]]
        let document = entity("Document", attributes: [attribute("library"), attribute("object"), attribute("kind"),
            attribute("revision"), attribute("payload", type: .binaryDataAttributeType)])
        document.uniquenessConstraints = [["library", "object"]]
        relate(parent: scope, children: task, childrenKey: "tasks", parentKey: "scope")
        relate(parent: task, children: occurrence, childrenKey: "occurrences", parentKey: "parent")
        relate(parent: scope, children: root, childrenKey: "objects", parentKey: "scope")
        relate(parent: root, children: task, childrenKey: "tasks", parentKey: "root")
        relate(parent: root, children: document, childrenKey: "documents", parentKey: "root")
        relate(parent: scope, children: document, childrenKey: "documents", parentKey: "scope")
        relate(parent: task, children: document, childrenKey: "descriptions", parentKey: "taskParent")
        let model = NSManagedObjectModel()
        model.versionIdentifiers = ["AreaChainCoreDataCandidate2"]
        model.entities = [scope, root, task, occurrence, document]
        return model
    }

    private static func attribute(_ name: String, type: NSAttributeType = .stringAttributeType) -> NSAttributeDescription {
        let attribute = NSAttributeDescription()
        attribute.name = name; attribute.attributeType = type; attribute.isOptional = false
        return attribute
    }

    private static func entity(_ name: String, attributes: [NSAttributeDescription]) -> NSEntityDescription {
        let entity = NSEntityDescription()
        entity.name = name
        switch name {
        case "Scope": entity.managedObjectClassName = NSStringFromClass(CandidateScopeRecord.self)
        case "ObjectRoot": entity.managedObjectClassName = NSStringFromClass(CandidateRootRecord.self)
        case "Task": entity.managedObjectClassName = NSStringFromClass(CandidateTaskRecord.self)
        case "Occurrence": entity.managedObjectClassName = NSStringFromClass(CandidateOccurrenceRecord.self)
        case "Document": entity.managedObjectClassName = NSStringFromClass(CandidateDocumentRecord.self)
        default: preconditionFailure("Unknown candidate entity")
        }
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
class CandidateRecord: NSManagedObject {
    override func validateForInsert() throws { try super.validateForInsert(); try validateParent() }
    override func validateForUpdate() throws { try super.validateForUpdate(); try validateParent() }

    private func validateParent() throws {
        let keys: [String]
        switch entity.name {
        case "Task", "Document": keys = ["scope", "root"]
        case "ObjectRoot": keys = ["scope"]
        case "Occurrence": keys = ["parent"]
        default: return
        }
        for key in keys {
            guard let parent = value(forKey: key) as? NSManagedObject, !parent.isDeleted else {
                throw NSError(domain: NSCocoaErrorDomain, code: NSValidationMissingMandatoryPropertyError,
                              userInfo: [NSValidationKeyErrorKey: key])
            }
        }
        if entity.name == "Document", value(forKey: "kind") as? String == "taskDescription", value(forKey: "taskParent") == nil {
            throw NSError(domain: NSCocoaErrorDomain, code: NSValidationMissingMandatoryPropertyError,
                          userInfo: [NSValidationKeyErrorKey: "taskParent"])
        }
    }
}
