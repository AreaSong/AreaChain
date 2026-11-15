import Foundation

/// 只读取RTF语法和原始元数据；文字解码仍由AppKit Data入口负责。
enum CoreClipboardRichRTFToken {
    case word(String, Int?), byte(UInt8), group([CoreClipboardRichRTFToken])

    var words: [(String, Int?)] {
        switch self {
        case .word(let name, let number): [(name, number)]
        case .group(let children): children.flatMap(\.words)
        case .byte: []
        }
    }
    static func parse(_ data: Data) -> [Self] {
        var cursor = 0
        let bytes = [UInt8](data)
        func group() -> [Self] {
            var result: [Self] = []
            while cursor < bytes.count {
                let value = bytes[cursor]; cursor += 1
                if value == 125 { return result }
                if value == 123 { result.append(.group(group())); continue }
                if value == 10 || value == 13 { continue }
                guard value == 92, cursor < bytes.count else { result.append(.byte(value)); continue }
                let next = bytes[cursor]; cursor += 1
                if next == 39, cursor + 1 < bytes.count {
                    let text = String(decoding: bytes[cursor..<(cursor + 2)], as: UTF8.self)
                    if let byte = UInt8(text, radix: 16) { result.append(.byte(byte)) }
                    cursor += 2; continue
                }
                if [92, 123, 125].contains(next) { result.append(.byte(next)); continue }
                if !letter(next) { result.append(.word(String(UnicodeScalar(next)), nil)); continue }
                let start = cursor - 1
                while cursor < bytes.count, letter(bytes[cursor]) { cursor += 1 }
                let name = String(decoding: bytes[start..<cursor], as: UTF8.self), numberStart = cursor
                if cursor < bytes.count, bytes[cursor] == 45 { cursor += 1 }
                while cursor < bytes.count, (48...57).contains(bytes[cursor]) { cursor += 1 }
                let number = Int(String(decoding: bytes[numberStart..<cursor], as: UTF8.self))
                if cursor < bytes.count, bytes[cursor] == 32 { cursor += 1 }
                result.append(.word(name, number))
            }
            return result
        }
        return group()
    }
    private static func letter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }
}
