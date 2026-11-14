import Domain

public enum DocumentPersistenceError: Error, Equatable, Sendable {
    case wrongOwnerKind, missingTask, invalidDocument, metadataRequired
}

/// 只保存当前正文；引用目标可定位不代表已存在、可读取或已经授权。
public protocol DocumentPersistencePort: Sendable {
    func createDocument(_ document: ContentDocument) throws
    func readDocument(_ owner: DocumentOwner) throws -> ContentDocument?
    func applyDocument(_ edits: [DocumentEdit], context: DocumentEditContext) throws -> DocumentMutation
}
