import CoreContracts
import Domain
import Foundation

/// 命令中字面的筛选条件。标签名称由所属资料库解析成稳定身份。
public struct ContentSearchFilterInput: Sendable {
    public enum TagOperand: Sendable {
        case name(String), reference(ObjectID)
    }

    public let text: String
    public let types: Set<ContentSearchObjectKind>?
    public let tags: [TagOperand]

    public init(text: String, types: String?, tags: String?) throws {
        self.text = text
        self.types = try types.map { raw in
            try Set(Self.terms(raw).map {
                guard let kind = ContentSearchObjectKind(rawValue: $0.lowercased()) else { throw ContentSearchError.invalidQuery }
                return kind
            })
        }
        self.tags = try tags.map { raw in
            try Self.terms(raw).map {
                guard $0.hasPrefix("tag:") else { return .name($0) }
                guard let id = UUID(uuidString: String($0.dropFirst(4))) else { throw ContentSearchError.invalidQuery }
                return .reference(.init(rawValue: id))
            }
        } ?? []
        guard self.tags.count <= ContentSearchQuery.maximumDirectTags else { throw ContentSearchError.invalidQuery }
    }

    package init(_ step: BoundCommandStep) throws {
        func text(_ key: String) throws -> String? {
            guard let values = step.parameters[key] else { return nil }
            guard values.count == 1, case .text(let value) = values[0] else { throw ContentSearchError.invalidQuery }
            return value
        }
        try self.init(text: text("text") ?? "", types: text("types"), tags: text("tags"))
    }

    private static func terms(_ raw: String) throws -> [String] {
        let values = raw.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !values.isEmpty, values.allSatisfy({ !$0.isEmpty }) else { throw ContentSearchError.invalidQuery }
        return values
    }
}
