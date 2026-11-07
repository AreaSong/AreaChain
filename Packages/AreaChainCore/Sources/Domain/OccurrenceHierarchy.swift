import CoreContracts

/// 覆盖是输入事实描述，不是权限凭据；未知访问或读取失败不能标成完整空树。
public enum MembershipCoverage: Hashable, Sendable {
    case complete, incomplete, unknown
}

public struct OccurrenceParentLink: Hashable, Sendable {
    public let parent: OccurrenceRef
    public let child: OccurrenceRef

    public init(parent: OccurrenceRef, child: OccurrenceRef) {
        self.parent = parent
        self.child = child
    }
}

public struct OccurrenceHierarchy: Equatable, Sendable {
    public let scope: LibraryScope
    public let membershipRevision: ObjectRevision
    public let coverage: MembershipCoverage
    public let members: [TaskOccurrence]
    public let links: [OccurrenceParentLink]
    private let index: ForestIndex<OccurrenceRef>

    /// members 是已明确范围内的活执行，含已关闭状态；此层不执行回收过滤或访问判断。
    public init(scope: LibraryScope, membershipRevision: ObjectRevision, coverage: MembershipCoverage,
                members: [TaskOccurrence], links: [OccurrenceParentLink]) throws {
        for member in members { try scope.validate(member.reference.task) }
        for link in links {
            try scope.validate(link.parent.task)
            try scope.validate(link.child.task)
        }
        self.index = try ForestIndex(nodes: members.map(\.reference), links: links.map { ($0.parent, $0.child) })
        self.scope = scope
        self.membershipRevision = membershipRevision
        self.coverage = coverage
        self.members = members
        self.links = links
    }

    public func descendantsIncluding(_ root: OccurrenceRef) throws -> [TaskOccurrence] {
        try scope.validate(root.task)
        let references = try index.descendantsIncluding(root)
        let byReference = Dictionary(uniqueKeysWithValues: members.map { ($0.reference, $0) })
        return try references.map { reference in
            guard let member = byReference[reference] else { throw HierarchyValidation.missingEndpoint }
            return member
        }
    }
}
