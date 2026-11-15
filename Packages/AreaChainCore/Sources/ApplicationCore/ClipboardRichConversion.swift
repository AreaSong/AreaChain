import CoreContracts
import Domain
import Foundation

public enum ClipboardRichIssueKind: String, CaseIterable, Sendable {
    case inlineFormatting, hyperlink, image, nestedStructure, tableSpan, layout, activeContent
    case unknownFeature, invalidEncoding, parseRepair, budget
}
/// 精确issue ID随提案冻结；未知语义/编码/预算不是可用通用force绕过的普通样式损失。
public struct ClipboardRichIssue: Equatable, Sendable {
    public let id: String
    public let kind: ClipboardRichIssueKind
    public let detail: String
    public let blocking: Bool
    public init(id: String, kind: ClipboardRichIssueKind, detail: String, blocking: Bool = false) {
        self.id = id; self.kind = kind; self.detail = detail
        self.blocking = blocking || [.unknownFeature, .invalidEncoding, .budget].contains(kind)
    }
    package static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 58, 95].contains($0)
        }
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id.utf8.elementsEqual(rhs.id.utf8) && lhs.kind == rhs.kind && lhs.detail.utf8.elementsEqual(rhs.detail.utf8) &&
            lhs.blocking == rhs.blocking
    }
}
/// 被动解析输出只包含既有可编辑块；固定来源引用由集成层一次创建并随完整Record请求保存。
public struct ClipboardRichResult: Equatable, Sendable {
    public let converterID: String
    public let converterVersion: String
    public let encoding: String
    public let blocks: [ContentBlock]
    public let issues: [ClipboardRichIssue]
    public init(converterID: String, converterVersion: String, encoding: String,
                blocks: [ContentBlock], issues: [ClipboardRichIssue]) throws {
        guard !converterID.isEmpty, !converterVersion.isEmpty, !encoding.isEmpty, blocks.count <= 1000,
              Set(blocks.map(\.id)).count == blocks.count, Set(issues.map(\.id)).count == issues.count,
              issues.allSatisfy({ ClipboardRichIssue.validID($0.id) }), !blocks.contains(where: {
                  if case .reference = $0.content { return true }; return false
              }) else { throw ResourceValidation.invalidMetadata }
        self.converterID = converterID; self.converterVersion = converterVersion; self.encoding = encoding
        self.blocks = blocks; self.issues = issues
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.converterID.utf8.elementsEqual(rhs.converterID.utf8) && lhs.converterVersion.utf8.elementsEqual(rhs.converterVersion.utf8) &&
            lhs.encoding.utf8.elementsEqual(rhs.encoding.utf8) && lhs.blocks == rhs.blocks && lhs.issues == rhs.issues
    }
}
