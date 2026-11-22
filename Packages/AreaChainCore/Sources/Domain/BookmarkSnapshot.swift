import CoreContracts
import Foundation

public enum BookmarkValidation: Error, Equatable, Sendable {
    case invalidURL, invalidTime, invalidMutation, staleRevision, missing, recycled, duplicateIdentity
}

/// 普通链接收藏只保存用户给出的字面内容，地址本身不承担对象身份。
public struct BookmarkSnapshot: Equatable, Sendable {
    public let reference: ObjectRevisionRef
    public let url: String
    public let title: String?
    public let notes: String
    public let createdAt: Instant
    public let modifiedAt: Instant
    public let isRecycled: Bool

    public init(reference: ObjectRevisionRef, url: String, title: String?, notes: String, createdAt: Instant,
                modifiedAt: Instant, isRecycled: Bool = false) throws {
        guard Self.host(of: url) != nil else { throw BookmarkValidation.invalidURL }
        guard modifiedAt >= createdAt else { throw BookmarkValidation.invalidTime }
        self.reference = reference; self.url = url; self.title = title == "" ? nil : title; self.notes = notes
        self.createdAt = createdAt; self.modifiedAt = modifiedAt; self.isRecycled = isRecycled
    }

    public var displayTitle: String { title ?? Self.host(of: url) ?? url }

    public static func isWebAddress(_ text: String) -> Bool { host(of: text) != nil }

    public func hasSameText(as other: Self) -> Bool {
        url.utf8.elementsEqual(other.url.utf8) && RecordMetadata.literalTitleEqual(title, other.title) &&
            notes.utf8.elementsEqual(other.notes.utf8)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && lhs.hasSameText(as: rhs) && lhs.createdAt == rhs.createdAt &&
            lhs.modifiedAt == rhs.modifiedAt && lhs.isRecycled == rhs.isRecycled
    }

    private static func host(of text: String) -> String? {
        let blocked = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        guard !text.unicodeScalars.contains(where: blocked.contains), text.utf8.allSatisfy(allowedByte),
              let end = text.range(of: "://"), ["http", "https"].contains(text[..<end.lowerBound].lowercased()),
              validEscapes(text.utf8), let parts = URLComponents(string: text), parts.url != nil,
              parts.user == nil, parts.password == nil, let host = parts.host, !host.isEmpty else { return nil }
        let authority = text.unicodeScalars[end.upperBound...].prefix { !"/?#".unicodeScalars.contains($0) }
        let rest = text[authority.endIndex...]
        guard validAuthority(authority), !host.unicodeScalars.contains(where: blocked.contains),
              !host.unicodeScalars.contains(where: { "@/?#\\".unicodeScalars.contains($0) }),
              authority.first == "[" || !host.unicodeScalars.contains(where: { "[]:".unicodeScalars.contains($0) }),
              !rest.utf8.contains(91), !rest.utf8.contains(93), rest.utf8.filter({ $0 == 35 }).count <= 1 else { return nil }
        return host
    }

    private static let punctuation = Set("-._~:/?#[]@!$&'()*+,;=%".utf8)
    private static func allowedByte(_ byte: UInt8) -> Bool {
        byte >= 128 || (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || punctuation.contains(byte)
    }

    private static func validAuthority(_ authority: String.UnicodeScalarView.SubSequence) -> Bool {
        guard !authority.isEmpty, !authority.contains("@") else { return false }
        let suffix: String.UnicodeScalarView.SubSequence
        if authority.first == "[" {
            guard let end = authority.firstIndex(of: "]"),
                  validIPv6(Substring(String(authority[authority.index(after: authority.startIndex)..<end]))) else {
                return false
            }
            suffix = authority[authority.index(after: end)...]
        } else if let colon = authority.firstIndex(of: ":") { suffix = authority[colon...] }
        else { return true }
        if suffix.isEmpty { return true }
        guard suffix.first == ":" else { return false }
        let port = String(suffix.dropFirst())
        return !port.isEmpty && port.utf8.allSatisfy { (48...57).contains($0) } && Int(port).map { (1...65_535).contains($0) } == true
    }

    private static func validIPv6(_ literal: Substring) -> Bool {
        var address = String(literal)
        if literal.contains(".") {
            guard let colon = literal.lastIndex(of: ":"), validIPv4(literal[literal.index(after: colon)...]) else { return false }
            // 仅计组数，保留输入的地址字节；IPv4 尾段占两个十六位组。
            address = String(literal[..<colon]) + ":0:0"
        }
        let sides = address.components(separatedBy: "::")
        guard sides.count <= 2 else { return false }
        let groups = sides.filter { !$0.isEmpty }.flatMap { $0.split(separator: ":", omittingEmptySubsequences: false) }
        guard groups.allSatisfy({ (1...4).contains($0.utf8.count) && $0.utf8.allSatisfy(isHex) }) else { return false }
        return sides.count == 1 ? groups.count == 8 : groups.count < 8
    }

    private static func validIPv4(_ literal: Substring) -> Bool {
        let parts = literal.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            (1...3).contains(part.utf8.count) && (part.utf8.count == 1 || part.first != "0") &&
                part.utf8.allSatisfy { (48...57).contains($0) } && Int(part).map { (0...255).contains($0) } == true
        }
    }

    private static func validEscapes(_ input: String.UTF8View) -> Bool {
        var bytes = input.makeIterator()
        while let byte = bytes.next() {
            if byte != 37 { continue }
            guard let first = bytes.next(), let second = bytes.next(), isHex(first), isHex(second) else { return false }
        }
        return true
    }

    private static func isHex(_ value: UInt8) -> Bool {
        (48...57).contains(value) || (65...70).contains(value) || (97...102).contains(value)
    }
}
