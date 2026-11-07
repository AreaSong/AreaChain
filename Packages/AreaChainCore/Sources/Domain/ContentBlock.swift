import CoreContracts

public enum DocumentValidation: Error, Equatable, Sendable {
    case duplicateBlockID, duplicateTableRowID, duplicateTableColumnID, duplicateRelationID
    case emptyTable, invalidTable, missingBlock, missingRow, missingColumn, notText, ownerMismatch
    case referencePositionMismatch, invalidHeading, invalidListNumber, invalidCopyMap, copyNeedsNewOwner
}

public enum DocumentListMarker: Equatable, Sendable {
    case bullet, numbered(Int), checklist(Bool)
}

public enum DocumentReferenceKind: Equatable, Sendable { case object, resource }

/// 文字始终是字面数据；引用只持出现关系和值引用，不包含或复制目标资源。
public struct ContentBlock: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case paragraph(String)
        case heading(level: Int, text: String)
        case quote(String)
        case listItem(marker: DocumentListMarker, text: String)
        case code(language: String?, text: String)
        case reference(kind: DocumentReferenceKind, relation: RelationRef)
        case table(DocumentTable)

        public static func == (lhs: Content, rhs: Content) -> Bool {
            switch (lhs, rhs) {
            case (.paragraph(let left), .paragraph(let right)), (.quote(let left), .quote(let right)):
                return DocumentText.equal(left, right)
            case (.heading(let level, let left), .heading(let other, let right)):
                return level == other && DocumentText.equal(left, right)
            case (.listItem(let marker, let left), .listItem(let other, let right)):
                return marker == other && DocumentText.equal(left, right)
            case (.code(let language, let left), .code(let other, let right)):
                return DocumentText.equal(language, other) && DocumentText.equal(left, right)
            case (.reference(let kind, let left), .reference(let other, let right)): return kind == other && left == right
            case (.table(let left), .table(let right)): return left == right
            default: return false
            }
        }
    }

    public let id: BodyBlockID
    public let content: Content

    public init(id: BodyBlockID, content: Content) throws {
        if case .heading(let level, _) = content, !(1...6).contains(level) { throw DocumentValidation.invalidHeading }
        if case .listItem(.numbered(let number), _) = content, number < 1 { throw DocumentValidation.invalidListNumber }
        self.id = id; self.content = content
    }

    var literalText: String? {
        switch content {
        case .paragraph(let text), .quote(let text), .heading(_, let text), .listItem(_, let text), .code(_, let text): text
        case .reference, .table: nil
        }
    }

    func replacingText(_ text: String) throws -> ContentBlock {
        let replacement: Content
        switch content {
        case .paragraph: replacement = .paragraph(text)
        case .heading(let level, _): replacement = .heading(level: level, text: text)
        case .quote: replacement = .quote(text)
        case .listItem(let marker, _): replacement = .listItem(marker: marker, text: text)
        case .code(let language, _): replacement = .code(language: language, text: text)
        case .reference, .table: throw DocumentValidation.notText
        }
        return try ContentBlock(id: id, content: replacement)
    }
}

/// 原文与编辑计划共用字节相等，避免规范等价的不同输入被误合并为同一修改。
enum DocumentText {
    static func equal(_ left: String, _ right: String) -> Bool { left.utf8.elementsEqual(right.utf8) }
    static func equal(_ left: String?, _ right: String?) -> Bool {
        if let left, let right { return equal(left, right) }
        return left == nil && right == nil
    }

    static func equal(_ left: [TableRowID: String], _ right: [TableRowID: String]) -> Bool {
        guard left.count == right.count else { return false }
        return left.allSatisfy { row, text in
            guard let other = right[row] else { return false }
            return equal(text, other)
        }
    }
}
