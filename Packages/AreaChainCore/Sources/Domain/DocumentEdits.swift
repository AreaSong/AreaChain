import CoreContracts

public struct DocumentEditContext: Equatable, Sendable {
    public let owner: DocumentOwner
    public let expectedRevision: ContentRevision
    public let newRevision: ContentRevision
    public init(owner: DocumentOwner, expectedRevision: ContentRevision, newRevision: ContentRevision) {
        self.owner = owner; self.expectedRevision = expectedRevision; self.newRevision = newRevision
    }
}

public enum DocumentEdit: Equatable, Sendable {
    case insert(ContentBlock, before: BodyBlockID?)
    case remove(BodyBlockID)
    case move(BodyBlockID, before: BodyBlockID?)
    case replaceText(BodyBlockID, String)
    case replaceReference(BodyBlockID, target: ContentReference)
    case setChecklist(BodyBlockID, checked: Bool)
    case table(BodyBlockID, DocumentTableEdit)

    public static func == (lhs: DocumentEdit, rhs: DocumentEdit) -> Bool {
        switch (lhs, rhs) {
        case (.insert(let left, let anchor), .insert(let right, let other)): return left == right && anchor == other
        case (.remove(let left), .remove(let right)): return left == right
        case (.move(let left, let anchor), .move(let right, let other)): return left == right && anchor == other
        case (.replaceText(let left, let text), .replaceText(let right, let other)):
            return left == right && DocumentText.equal(text, other)
        case (.replaceReference(let id, let target), .replaceReference(let otherID, let otherTarget)):
            return id == otherID && target == otherTarget
        case (.setChecklist(let left, let checked), .setChecklist(let right, let other)): return left == right && checked == other
        case (.table(let left, let edit), .table(let right, let other)): return left == right && edit == other
        default: return false
        }
    }
}

public struct DocumentRelationChanges: Equatable, Sendable {
    public let inserted: [RelationRef]
    public let removed: [RelationRef]
}

public struct DocumentChange: Equatable, Sendable {
    public let document: ContentDocument
    public let relations: DocumentRelationChanges
}

public enum DocumentMutation: Equatable, Sendable {
    case changed(DocumentChange)
    case noChange(ContentDocument)
    public var document: ContentDocument {
        switch self {
        case .changed(let change): change.document
        case .noChange(let document): document
        }
    }
}

extension ContentDocument {
    /// 只返回整个合法候选；中途失败不发布半份正文，也不把引用解除解释为目标资源删除。
    public func applying(_ edits: [DocumentEdit], context: DocumentEditContext) throws -> DocumentMutation {
        guard context.owner == owner else { throw DocumentValidation.ownerMismatch }
        guard context.expectedRevision == revision else { throw DomainValidation.staleRevision }
        var candidate = self
        var identities = DocumentIdentityUse(document: self)
        for edit in edits {
            try identities.reserve(edit)
            candidate = try ContentDocument(owner: owner, revision: revision, blocks: candidate.applyingOne(edit))
        }
        return try replacingBlocks(candidate.blocks, context: context)
    }

    /// 恢复只由已核对的业务历史调度。使用原结构身份，内容版本由该次补偿发布。
    package func restoringHistory(from source: ContentDocument, context: DocumentEditContext) throws -> DocumentMutation {
        guard source.owner == owner, context.owner == owner else { throw DocumentValidation.ownerMismatch }
        guard context.expectedRevision == revision else { throw DomainValidation.staleRevision }
        return try replacingBlocks(source.blocks, context: context)
    }

    private func replacingBlocks(_ blocks: [ContentBlock], context: DocumentEditContext) throws -> DocumentMutation {
        guard blocks != self.blocks else { return .noChange(self) }
        guard context.newRevision != revision else { throw DomainValidation.unchangedRevision }
        let changed = try ContentDocument(owner: owner, revision: context.newRevision, blocks: blocks)
        let before = Set(relations), after = Set(changed.relations)
        let delta = DocumentRelationChanges(inserted: changed.relations.filter { !before.contains($0) },
            removed: relations.filter { !after.contains($0) })
        return .changed(DocumentChange(document: changed, relations: delta))
    }

    private func applyingOne(_ edit: DocumentEdit) throws -> [ContentBlock] {
        var blocks = blocks
        switch edit {
        case .insert(let block, let anchor): blocks.insert(block, at: try index(anchor, in: blocks))
        case .remove(let id): blocks.remove(at: try index(id, in: blocks))
        case .move(let id, let anchor):
            let source = try index(id, in: blocks)
            if id == anchor { return blocks }
            let block = blocks.remove(at: source)
            blocks.insert(block, at: try index(anchor, in: blocks))
        case .replaceText(let id, let text):
            let position = try index(id, in: blocks)
            blocks[position] = try blocks[position].replacingText(text)
        case .replaceReference(let id, let target):
            let position = try index(id, in: blocks)
            guard case .reference(let kind, let relation) = blocks[position].content else { throw DocumentValidation.notText }
            let changed = try RelationRef(id: relation.id, source: relation.source, target: target)
            blocks[position] = try ContentBlock(id: id, content: .reference(kind: kind, relation: changed))
        case .setChecklist(let id, let checked):
            let position = try index(id, in: blocks)
            guard case .listItem(.checklist, let text) = blocks[position].content else { throw DocumentValidation.notText }
            blocks[position] = try ContentBlock(id: id, content: .listItem(marker: .checklist(checked), text: text))
        case .table(let id, let edit):
            let position = try index(id, in: blocks)
            guard case .table(let table) = blocks[position].content else { throw DocumentValidation.invalidTable }
            blocks[position] = try ContentBlock(id: id, content: .table(table.applying(edit)))
        }
        return blocks
    }

    private func index(_ id: BodyBlockID?, in blocks: [ContentBlock]) throws -> Int {
        guard let id else { return blocks.count }
        guard let index = blocks.firstIndex(where: { $0.id == id }) else { throw DocumentValidation.missingBlock }
        return index
    }
}
