import CoreContracts

public struct DocumentOwner: Equatable, Sendable {
    public enum Kind: String, Sendable { case record, taskDescription, bookmarkOffline }
    public let object: ObjectRef
    public let kind: Kind
    public init(object: ObjectRef, kind: Kind) { self.object = object; self.kind = kind }
}

/// 记录正文与事项说明使用同一值模型；owner 类型是输入描述，不证明对象存在或访问资格。
public struct ContentDocument: Equatable, Sendable {
    public let owner: DocumentOwner
    public let revision: ContentRevision
    public let blocks: [ContentBlock]

    public var version: ContentVersionRef { .init(object: owner.object, contentRevision: revision) }
    public var relations: [RelationRef] {
        blocks.compactMap { if case .reference(_, let relation) = $0.content { return relation }; return nil }
    }

    public init(owner: DocumentOwner, revision: ContentRevision, blocks: [ContentBlock]) throws {
        guard Set(blocks.map(\.id)).count == blocks.count else { throw DocumentValidation.duplicateBlockID }
        var relationIDs: Set<RelationID> = []
        for block in blocks {
            switch block.content {
            case .reference(_, let relation):
                try LibraryScope(library: owner.object.library).validate(relation.target.object)
                guard relation.source == BodyLocation(owner: owner.object, position: .block(block.id)) else {
                    throw DocumentValidation.referencePositionMismatch
                }
                guard relationIDs.insert(relation.id).inserted else { throw DocumentValidation.duplicateRelationID }
            default: break
            }
        }
        self.owner = owner; self.revision = revision; self.blocks = blocks
    }

    public func contains(_ location: BodyLocation) -> Bool {
        guard location.owner == owner.object else { return false }
        switch location.position {
        case .object: return true
        case .block(let id): return blocks.contains { $0.id == id }
        case .tableCell(let block, let row, let column):
            guard let content = blocks.first(where: { $0.id == block })?.content, case .table(let table) = content else { return false }
            return (try? table.text(row: row, column: column)) != nil
        }
    }

    public func text(at location: BodyLocation) throws -> String {
        guard location.owner == owner.object else { throw DocumentValidation.ownerMismatch }
        switch location.position {
        case .object: throw DocumentValidation.notText
        case .block(let id):
            guard let block = blocks.first(where: { $0.id == id }) else { throw DocumentValidation.missingBlock }
            guard let text = block.literalText else { throw DocumentValidation.notText }
            return text
        case .tableCell(let id, let row, let column):
            guard let block = blocks.first(where: { $0.id == id }) else { throw DocumentValidation.missingBlock }
            guard case .table(let table) = block.content else { throw DocumentValidation.notText }
            return try table.text(row: row, column: column)
        }
    }
}
