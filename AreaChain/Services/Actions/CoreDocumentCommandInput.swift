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
        case .removeBlock: return .removeBlock(try tableOrBlock(in: document))
        case .moveBlock: return .moveBlock(try tableOrBlock(in: document), before: try beforeTableOrBlock(in: document))
        case .checklist:
            guard case .boolean(let value) = values["checked"] else { throw CoreContentFailure.invalidTarget }
            return .checklist(try block(), value)
        case .insertTable: return .insertTable(before: try beforeTableOrBlock(in: document))
        case .importCSV: throw CoreContentFailure.invalidTarget
        case .setCell, .insertRow, .removeRow, .moveRow, .insertColumn, .removeColumn, .moveColumn:
            return try tableOperation(kind, in: document)
        case .insertReference: return .insertReference(try reference(workspace), before: try optionalBlock("before"))
        case .replaceReference: return .replaceReference(try block(), try reference(workspace))
        case .undoDraft: return .undoDraft
        case .redoDraft: return .redoDraft
        }
    }

    @MainActor private func tableOperation(_ kind: CoreDocumentActionKind, in document: ContentDocument) throws -> CoreDocumentOperation {
        let block = try tableOrBlock(in: document)
        let table = try CoreDocumentOperations.table(block, in: document)
        func row() throws -> TableRowID {
            try require(resolve("row", index: "row-index", in: table.rows.map(\.id), TableRowID.init(rawValue:)))
        }
        func column() throws -> TableColumnID {
            try require(resolve("column", index: "column-index", in: table.columns, TableColumnID.init(rawValue:)))
        }
        func beforeRow() throws -> TableRowID? {
            try resolve("before", index: "before-row-index", in: table.rows.map(\.id), TableRowID.init(rawValue:))
        }
        func beforeColumn() throws -> TableColumnID? {
            try resolve("before", index: "before-column-index", in: table.columns, TableColumnID.init(rawValue:))
        }
        switch kind {
        case .setCell: return .setCell(block, row: try row(), column: try column(), text: try required("text"))
        case .insertRow: return .insertRow(block, before: try beforeRow())
        case .removeRow: return .removeRow(block, try row())
        case .moveRow: return .moveRow(block, try row(), before: try beforeRow())
        case .insertColumn: return .insertColumn(block, before: try beforeColumn())
        case .removeColumn: return .removeColumn(block, try column())
        case .moveColumn: return .moveColumn(block, try column(), before: try beforeColumn())
        default: throw CoreContentFailure.invalidTarget
        }
    }

    @MainActor func tableOrBlock(in document: ContentDocument) throws -> BodyBlockID {
        try require(resolve("block", index: "table-index", in: CoreDocumentOperations.tableBlocks(in: document).map(\.id),
            BodyBlockID.init(rawValue:)))
    }

    @MainActor func beforeTableOrBlock(in document: ContentDocument) throws -> BodyBlockID? {
        try resolve("before", index: "before-table-index", in: CoreDocumentOperations.tableBlocks(in: document).map(\.id),
            BodyBlockID.init(rawValue:))
    }

    @MainActor func csvSource(in workspace: CoreWorkspaceSession) throws -> ContentVersionRef {
        guard case .target(let word) = values["resource"], let resources = workspace.resources else { throw CoreContentFailure.invalidTarget }
        let lookup: ResourceTargetLookup
        switch try CommandTargetResolver.classify(word, in: .init(library: workspace.library)) {
        case .current:
            guard let object = resources.editing else { throw CoreContentFailure.invalidTarget }
            lookup = .reference(object)
        case .lookup(.definition(let object)): lookup = .reference(object)
        case .lookup(.name(let name)): lookup = .name(name)
        default: throw CoreContentFailure.invalidTarget
        }
        let snapshot = try resources.readTarget(lookup)
        if let revision = try optionalUUID("version") {
            return .init(object: snapshot.metadata.reference.object, contentRevision: .init(rawValue: revision))
        }
        return snapshot.content.reference
    }

    func csvName() throws -> String { try required("name") }

    private func resolve<ID>(_ idKey: String, index indexKey: String, in ids: @autoclosure () -> [ID],
                             _ makeID: (UUID) -> ID) throws -> ID? {
        guard let index = values[indexKey] else { return try optionalUUID(idKey).map(makeID) }
        guard values[idKey] == nil, case .unsignedInteger(let number) = index, number > 0 else {
            throw CoreContentFailure.invalidTarget
        }
        let candidates = ids()
        guard number <= UInt(candidates.count) else { throw CoreContentFailure.invalidTarget }
        return candidates[Int(number) - 1]
    }

    private func require<ID>(_ value: ID?) throws -> ID {
        guard let value else { throw CoreContentFailure.invalidTarget }
        return value
    }

    @MainActor private func reference(_ workspace: CoreWorkspaceSession) throws -> ContentReference {
        guard case .target(let word) = values["to"], case .choice(let owner) = values["to-owner"] else {
            throw CoreContentFailure.invalidTarget
        }
        let object = try workspace.objectTarget(word, owner: owner)
        if let version = try optionalUUID("version") {
            guard owner != "bookmark" else { throw DocumentObjectReadError.versionUnavailable }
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
