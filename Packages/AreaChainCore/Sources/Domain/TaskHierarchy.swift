import CoreContracts

public enum HierarchyValidation: Error, Equatable, Sendable {
    case duplicateNode, missingEndpoint, duplicateLink, multipleParents, cycle
}

public struct HierarchyEditContext: Hashable, Sendable {
    public let expectedRevision: ObjectRevision
    public let newRevision: ObjectRevision

    public init(expectedRevision: ObjectRevision, newRevision: ObjectRevision) {
        self.expectedRevision = expectedRevision
        self.newRevision = newRevision
    }
}

/// 两种层级共用结构校验；定义归属不能代替某次执行已冻结的成员关系。
package struct ForestIndex<Reference: Hashable & Sendable>: Equatable, Sendable {
    let nodes: Set<Reference>
    let parents: [Reference: Reference]
    private let children: [Reference: [Reference]]

    init(nodes: [Reference], links: [(parent: Reference, child: Reference)]) throws {
        let unique = Set(nodes)
        guard unique.count == nodes.count else { throw HierarchyValidation.duplicateNode }
        var parents: [Reference: Reference] = [:]
        var children: [Reference: [Reference]] = [:]
        for link in links {
            guard unique.contains(link.parent), unique.contains(link.child) else { throw HierarchyValidation.missingEndpoint }
            if let previous = parents[link.child] {
                throw previous == link.parent ? HierarchyValidation.duplicateLink : HierarchyValidation.multipleParents
            }
            parents[link.child] = link.parent
            children[link.parent, default: []].append(link.child)
        }
        var queue = nodes.filter { parents[$0] == nil }
        var cursor = 0
        while cursor < queue.count {
            queue.append(contentsOf: children[queue[cursor]] ?? [])
            cursor += 1
        }
        guard queue.count == nodes.count else { throw HierarchyValidation.cycle }
        self.nodes = unique
        self.parents = parents
        self.children = children
    }

    /// 审计只需要父边，通过同一森林索引的规则沿祖先验证，不重建或扫描子表。
    package static func changeParent(
        _ child: Reference, to parent: Reference?, nodes: Set<Reference>,
        parents: inout [Reference: Reference]
    ) throws {
        guard nodes.contains(child), parent.map(nodes.contains) ?? true else { throw HierarchyValidation.missingEndpoint }
        guard parents[child] != parent else { return }
        var ancestor = parent
        while let current = ancestor {
            guard current != child else { throw HierarchyValidation.cycle }
            ancestor = parents[current]
        }
        parents[child] = parent
    }

    func descendantsIncluding(_ root: Reference) throws -> [Reference] {
        guard nodes.contains(root) else { throw HierarchyValidation.missingEndpoint }
        var queue = [root]
        var cursor = 0
        while cursor < queue.count {
            queue.append(contentsOf: children[queue[cursor]] ?? [])
            cursor += 1
        }
        return queue
    }
}

public struct TaskParentLink: Hashable, Sendable {
    public let parent: ObjectRef
    public let child: ObjectRef

    public init(parent: ObjectRef, child: ObjectRef) {
        self.parent = parent
        self.child = child
    }
}

public struct TaskHierarchy: Equatable, Sendable {
    public let scope: LibraryScope
    public let revision: ObjectRevision
    public let definitions: [TaskDefinition]
    public let links: [TaskParentLink]
    private let index: ForestIndex<ObjectRef>

    /// 只验证调用方提供的闭合定义快照；不能据此证明数据库或不可见对象的完整性。
    public init(scope: LibraryScope, revision: ObjectRevision, definitions: [TaskDefinition], links: [TaskParentLink]) throws {
        for definition in definitions { try scope.validate(definition.reference.object) }
        for link in links {
            try scope.validate(link.parent)
            try scope.validate(link.child)
        }
        self.index = try ForestIndex(nodes: definitions.map(\.reference.object), links: links.map { ($0.parent, $0.child) })
        self.scope = scope
        self.revision = revision
        self.definitions = definitions
        self.links = links
    }

    public func parent(of child: ObjectRef) throws -> ObjectRef? {
        try scope.validate(child)
        guard index.nodes.contains(child) else { throw HierarchyValidation.missingEndpoint }
        return index.parents[child]
    }

    public func reparenting(_ child: ObjectRef, to parent: ObjectRef?, context: HierarchyEditContext) throws -> Self {
        guard revision == context.expectedRevision else { throw DomainValidation.staleRevision }
        let previous = try self.parent(of: child)
        if let parent {
            try scope.validate(parent)
            guard index.nodes.contains(parent) else { throw HierarchyValidation.missingEndpoint }
        }
        guard previous != parent else { return self }
        guard revision != context.newRevision else { throw DomainValidation.unchangedRevision }
        var changed = links.filter { $0.child != child }
        if let parent { changed.append(TaskParentLink(parent: parent, child: child)) }
        return try Self(scope: scope, revision: context.newRevision, definitions: definitions, links: changed)
    }
}
