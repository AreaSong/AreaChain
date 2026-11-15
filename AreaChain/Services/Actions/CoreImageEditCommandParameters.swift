import Domain
import Foundation

@MainActor enum CoreImageEditCommandParameters {
    /// 完整动作头才拥有输入；恢复/采用控制命令的逐键前缀不能抢走旧原文。
    nonisolated static func ownsInput(_ text: String) -> Bool {
        let paths = CoreImageEditOperation.allCases.filter { $0 != .restoreCommand && $0 != .adoptOutput }
            .flatMap { $0.registration.syntax.paths }
        return paths.contains { path in
            let head = "/" + path.joined(separator: " ")
            guard text.hasPrefix(head) else { return false }
            let remainder = text.dropFirst(head.count)
            return remainder.isEmpty || remainder.first?.isWhitespace == true
        }
    }
    static func operation(_ operation: CoreImageEditOperation, fields: [String: String]) throws -> ImageEditOperation {
        switch operation {
        case .crop: return .crop(try rect(fields))
        case .redact:
            let color = try color(fields)
            guard color.alpha == 255 else { throw CoreImageEditSessionFailure.invalidInput }
            return .redact(.init(rect: try rect(fields), red: color.red, green: color.green, blue: color.blue))
        case .text:
            guard let text = fields["text"], let font = fields["font"], let size = fields["size"].flatMap(Double.init) else {
                throw CoreImageEditSessionFailure.invalidInput
            }
            return .text(try .init(text: text, rect: rect(fields), fontPostScriptName: font, fontSize: size, color: color(fields)))
        case .arrow:
            let points = try doubles(fields["points"], count: 4), head = try doubles(fields["head"], count: 2)
            guard let stroke = fields["stroke"].flatMap(Double.init) else { throw CoreImageEditSessionFailure.invalidInput }
            return .arrow(try .init(start: .init(x: points[0], y: points[1]), end: .init(x: points[2], y: points[3]),
                strokeWidth: stroke, headLength: head[0], headWidth: head[1], color: color(fields)))
        default: throw CoreImageEditSessionFailure.invalidInput
        }
    }
    private static func rect(_ fields: [String: String]) throws -> ImagePixelRect {
        guard let raw = fields["rect"] else { throw CoreImageEditSessionFailure.invalidInput }
        let tokens = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard tokens.count == 4 else { throw CoreImageEditSessionFailure.invalidInput }
        let values = try tokens.map { token -> Int in
            guard let value = Int(token) else { throw CoreImageEditSessionFailure.invalidInput }; return value
        }
        return try .init(x: values[0], y: values[1], width: values[2], height: values[3])
    }
    private static func color(_ fields: [String: String]) throws -> ImageRGBA8 {
        guard let raw = fields["color"] else { throw CoreImageEditSessionFailure.invalidInput }
        let tokens = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard tokens.count == 4 else { throw CoreImageEditSessionFailure.invalidInput }
        let values = try tokens.map { token -> UInt8 in
            guard let value = UInt8(token) else { throw CoreImageEditSessionFailure.invalidInput }; return value
        }
        return .init(red: values[0], green: values[1], blue: values[2], alpha: values[3])
    }
    private static func doubles(_ raw: String?, count: Int) throws -> [Double] {
        guard let raw else { throw CoreImageEditSessionFailure.invalidInput }
        let tokens = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard tokens.count == count else { throw CoreImageEditSessionFailure.invalidInput }
        return try tokens.map { token in
            guard let value = Double(token), value.isFinite else { throw CoreImageEditSessionFailure.invalidInput }; return value
        }
    }
}
