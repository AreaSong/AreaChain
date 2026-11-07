public struct ObjectRef: Hashable, Sendable {
    public let library: LibraryID
    public let object: ObjectID

    public init(library: LibraryID, object: ObjectID) {
        self.library = library
        self.object = object
    }
}

/// 仅核对定位范围，不代表对象存在、类型正确或调用者获得访问资格。
public struct LibraryScope: Hashable, Sendable {
    public let library: LibraryID

    public init(library: LibraryID) {
        self.library = library
    }

    public func validate(_ reference: ObjectRef) throws {
        guard reference.library == library else {
            throw ContractViolation.libraryMismatch(expected: library, actual: reference.library)
        }
    }
}

public struct ObjectRevisionRef: Hashable, Sendable {
    public let object: ObjectRef
    public let revision: ObjectRevision

    public init(object: ObjectRef, revision: ObjectRevision) {
        self.object = object
        self.revision = revision
    }
}

public struct ContentVersionRef: Hashable, Sendable {
    public let object: ObjectRef
    public let contentRevision: ContentRevision

    public init(object: ObjectRef, contentRevision: ContentRevision) {
        self.object = object
        self.contentRevision = contentRevision
    }
}

/// 固定版本不会因目标后续编辑而变成“当前”；解析与可用性由消费者负责。
public enum ContentReference: Hashable, Sendable {
    case current(ObjectRef)
    case fixed(ContentVersionRef)

    public var object: ObjectRef {
        switch self {
        case .current(let object): object
        case .fixed(let version): version.object
        }
    }
}

public struct OccurrenceRef: Hashable, Sendable {
    public let task: ObjectRef
    public let occurrence: OccurrenceID

    public init(task: ObjectRef, occurrence: OccurrenceID) {
        self.task = task
        self.occurrence = occurrence
    }
}

public struct BodyLocation: Hashable, Sendable {
    public enum Position: Hashable, Sendable {
        case object
        case block(BodyBlockID)
        case tableCell(block: BodyBlockID, row: TableRowID, column: TableColumnID)
    }

    public let owner: ObjectRef
    public let position: Position

    public init(owner: ObjectRef, position: Position) {
        self.owner = owner
        self.position = position
    }
}

public struct RelationRef: Hashable, Sendable {
    public let id: RelationID
    public let source: BodyLocation
    public let target: ContentReference

    public init(id: RelationID, source: BodyLocation, target: ContentReference) throws {
        try LibraryScope(library: source.owner.library).validate(target.object)
        self.id = id
        self.source = source
        self.target = target
    }
}

/// 不存在条件仍须由提交端核对永久删除屏障，值本身不证明可以创建。
public enum ExpectedState: Hashable, Sendable {
    case absent(ObjectRef)
    case revision(ObjectRevisionRef)
}

public struct CommitRequestRef: Hashable, Sendable {
    public let library: LibraryID
    public let invocation: InvocationID
    public let request: CommitRequestID

    public init(library: LibraryID, invocation: InvocationID, request: CommitRequestID) {
        self.library = library
        self.invocation = invocation
        self.request = request
    }
}
