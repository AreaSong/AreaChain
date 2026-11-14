import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreDocumentCommandInput {
    let target: CommandWord
    let owner: String
    let draft: Bool
    private let values: [String: BoundCommandValue]

    init(_ step: BoundCommandStep) throws {
        var values: [String: BoundCommandValue] = [:]
        for (key, items) in step.parameters {
            guard items.count == 1 else { throw CoreContentFailure.invalidTarget }
            values[key] = items[0]
        }
        guard case .target(let target) = values["target"], case .choice(let owner) = values["owner"] else {
            throw CoreContentFailure.invalidTarget
        }
        self.target = target; self.owner = owner; self.values = values
        if case .boolean(let value) = values["draft"] { draft = value } else { draft = false }
    }

    @MainActor func operation(_ kind: CoreDocumentActionKind, document: ContentDocument,
                              workspace: CoreWorkspaceSession) throws -> CoreDocumentOperation {
        switch kind {
        case .insertText:
            return .insertText(CoreDocumentTextKind(rawValue: text("kind") ?? "paragraph") ?? .paragraph,
                text: text("text") ?? "", before: try optionalBlock("before"))
        case .setText: return .setText(try block(), try required("text"))
        case .removeBlock: return .removeBlock(try block())
        case .moveBlock: return .moveBlock(try block(), before: try optionalBlock("before"))
        case .checklist:
            guard case .boolean(let value) = values["checked"] else { throw CoreContentFailure.invalidTarget }
            return .checklist(try block(), value)
        case .insertTable: return .insertTable(before: try optionalBlock("before"))
        case .setCell: return .setCell(try block(), row: .init(rawValue: try uuid("row")),
            column: .init(rawValue: try uuid("column")), text: try required("text"))
        case .insertRow: return .insertRow(try block(), before: try optionalUUID("before").map(TableRowID.init(rawValue:)))
        case .removeRow: return .removeRow(try block(), .init(rawValue: try uuid("row")))
        case .moveRow: return .moveRow(try block(), .init(rawValue: try uuid("row")),
            before: try optionalUUID("before").map(TableRowID.init(rawValue:)))
        case .insertColumn: return .insertColumn(try block(), before: try optionalUUID("before").map(TableColumnID.init(rawValue:)))
        case .removeColumn: return .removeColumn(try block(), .init(rawValue: try uuid("column")))
        case .moveColumn: return .moveColumn(try block(), .init(rawValue: try uuid("column")),
            before: try optionalUUID("before").map(TableColumnID.init(rawValue:)))
        case .insertReference: return .insertReference(try reference(workspace), before: try optionalBlock("before"))
        case .replaceReference: return .replaceReference(try block(), try reference(workspace))
        case .undoDraft: return .undoDraft
        case .redoDraft: return .redoDraft
        }
    }

    @MainActor private func reference(_ workspace: CoreWorkspaceSession) throws -> ContentReference {
        guard case .target(let word) = values["to"], case .choice(let owner) = values["to-owner"] else {
            throw CoreContentFailure.invalidTarget
        }
        let object = try workspace.objectTarget(word, owner: owner)
        if let version = try optionalUUID("version") {
            let target = ContentReference.fixed(.init(object: object, contentRevision: .init(rawValue: version)))
            _ = try workspace.objects.readContentObject(target, position: .object)
            return target
        }
        return .current(object)
    }
    private func text(_ key: String) -> String? {
        switch values[key] {
        case .text(let value), .choice(let value): value
        default: nil
        }
    }
    private func required(_ key: String) throws -> String { guard let value = text(key) else { throw CoreContentFailure.invalidTarget }; return value }
    private func uuid(_ key: String) throws -> UUID { guard let value = UUID(uuidString: try required(key)) else { throw CoreContentFailure.invalidTarget }; return value }
    private func optionalUUID(_ key: String) throws -> UUID? { try text(key).map { value in
        guard let result = UUID(uuidString: value) else { throw CoreContentFailure.invalidTarget }; return result
    } }
    private func block() throws -> BodyBlockID { .init(rawValue: try uuid("block")) }
    private func optionalBlock(_ key: String) throws -> BodyBlockID? { try optionalUUID(key).map(BodyBlockID.init(rawValue:)) }
}
