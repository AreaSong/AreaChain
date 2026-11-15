import ApplicationCore
import Foundation

/// 只审核原始控制词，不用系统成功解码替未知目的地或对象语义背书。
enum CoreClipboardRichRTFScanner {
    static func inspect(_ data: Data, state: CoreClipboardRichState) -> Bool {
        let bytes = [UInt8](data)
        guard bytes.starts(with: Array("{\\rtf1".utf8)) else { state.issue(.invalidEncoding, "rtf.header"); return false }
        var cursor = 0, depth = 0, controls = 0, ended = false
        while cursor < bytes.count, !state.blocked {
            let byte = bytes[cursor]; cursor += 1
            if ended {
                if ![9, 10, 13, 32].contains(byte) { state.issue(.parseRepair, "rtf.trailing-content", blocking: true) }; continue
            }
            if byte == 123 { depth += 1; if depth > 64 { state.issue(.budget, "rtf.depth") }; continue }
            if byte == 125 {
                depth -= 1; if depth < 0 { state.issue(.parseRepair, "rtf.brace", blocking: true) }; if depth == 0 { ended = true }; continue
            }
            guard byte == 92 else { continue }
            controls += 1
            guard controls <= 20_000 else { state.issue(.budget, "rtf.tokens"); break }
            guard cursor < bytes.count else { state.issue(.parseRepair, "rtf.escape", blocking: true); break }
            let start = cursor - 1, symbol = bytes[cursor]
            if symbol == 42 {
                cursor += 1
                let suffix = String(decoding: bytes[cursor..<min(bytes.count, cursor + 24)], as: UTF8.self)
                if !suffix.hasPrefix("\\listtable") && !suffix.hasPrefix("\\listoverridetable") {
                    state.issue(.unknownFeature, "rtf.unknown-destination")
                }
                continue
            }
            if [92, 123, 125, 126, 95, 45].contains(symbol) { cursor += 1; continue }
            if symbol == 39 {
                guard cursor + 2 < bytes.count, hex(bytes[cursor + 1]), hex(bytes[cursor + 2]) else {
                    state.issue(.invalidEncoding, "rtf.hex[\(start)]"); break
                }
                cursor += 3; continue
            }
            guard letter(symbol) else { state.issue(.unknownFeature, "rtf[\(start)]:control-symbol"); break }
            let wordStart = cursor
            while cursor < bytes.count, letter(bytes[cursor]) { cursor += 1 }
            let word = String(decoding: bytes[wordStart..<cursor], as: UTF8.self)
            let numberStart = cursor
            if cursor < bytes.count, bytes[cursor] == 45 { cursor += 1 }
            while cursor < bytes.count, (48...57).contains(bytes[cursor]) { cursor += 1 }
            guard cursor - numberStart <= 11 else { state.issue(.budget, "rtf.parameter"); break }
            let number = numberStart == cursor ? nil : Int(String(decoding: bytes[numberStart..<cursor], as: UTF8.self))
            if cursor < bytes.count, bytes[cursor] == 32 { cursor += 1 }
            audit(word, number: number, offset: start, state: state)
        }
        if depth != 0 { state.issue(.parseRepair, "rtf.unclosed-group", blocking: true) }
        return !state.blocked
    }
    private static func audit(_ word: String, number: Int?, offset: Int, state: CoreClipboardRichState) {
        let detail = "rtf[\(offset)]:\\" + word + (number.map(String.init) ?? "")
        if ["object", "objdata", "objemb", "objlink", "field", "fldinst", "fldrslt", "pict", "bin", "filetbl", "datafield"].contains(word) {
            state.issue(.unknownFeature, detail); return
        }
        if ["nesttableprops", "nestcell", "nestrow", "clmgf", "clmrg", "clvmgf", "clvmrg"].contains(word) {
            state.issue(.nestedStructure, detail, blocking: true); return
        }
        if numeric.contains(word), number == nil { state.issue(.parseRepair, detail, blocking: true); return }
        if let number, !(-1_000_000...1_000_000).contains(number) { state.issue(.budget, detail); return }
        if word == "ansicpg", number != 1252 { state.issue(.invalidEncoding, detail); return }
        if word == "rtf", number != 1 { state.issue(.unknownFeature, detail); return }
        if word == "fcharset", ![0, 1].contains(number ?? -1) { state.issue(.invalidEncoding, detail); return }
        if word == "u", !(number.map { (-32768...32767).contains($0) } ?? false) { state.issue(.invalidEncoding, detail); return }
        if word == "uc", !(number.map { (0...8).contains($0) } ?? false) { state.issue(.invalidEncoding, detail); return }
        if word == "itap", number != 1 { state.issue(.nestedStructure, detail, blocking: true); return }
        if ["b", "i", "ul", "strike"].contains(word), number != 0 { state.issue(.inlineFormatting, detail) }
        if ["f", "fs", "cf", "highlight"].contains(word) { state.issue(.inlineFormatting, detail) }
        if ["qc", "qr", "qj", "fi", "li", "ri", "sa", "sb", "sl", "slmult", "outlinelevel"].contains(word) { state.issue(.layout, detail) }
        if ["paperw", "paperh", "margl", "margr", "margt", "margb", "widctlpar", "widowctrl", "deftab", "viewkind", "viewscale"]
            .contains(word) {
            state.issue(.layout, detail)
        }
        guard supported.contains(word) || structural.contains(word) else { state.issue(.unknownFeature, detail); return }
    }
    private static func letter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }
    private static func hex(_ byte: UInt8) -> Bool { (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte) }
    private static let numeric: Set<String> = [
        "rtf", "ansicpg", "deff", "uc", "u", "f", "fs", "cf", "highlight", "lang", "langfe", "deflang", "fcharset", "fprq",
        "fi", "li", "ri", "sa", "sb", "sl", "slmult", "paperw", "paperh", "margl", "margr", "margt", "margb",
        "viewkind", "viewscale", "deftab", "fet", "outlinelevel", "listid", "ls", "ilvl", "levelnfc", "levelnfcn",
        "levelstartat", "listoverridecount", "cellx", "itap", "leveljc", "leveljcn", "levelfollow"
    ]
    private static let structural: Set<String> = [
        "listtable", "list", "listlevel", "listid", "listtemplateid", "listhybrid", "listname", "listoverridetable", "listoverride",
        "listoverridecount", "levelnfc", "levelnfcn", "levelstartat", "leveltext", "levelnumbers", "leveljc", "leveljcn",
        "levelfollow", "ls", "ilvl", "listtext", "trowd", "cellx", "intbl", "cell", "row", "itap"
    ]
    private static let supported: Set<String> = [
        "rtf", "ansi", "ansicpg", "deff", "uc", "u", "par", "line", "tab", "plain", "pard", "b", "i", "ul", "ulnone", "strike",
        "f", "fs", "cf", "highlight", "lang", "langfe", "deflang", "fcharset", "fonttbl", "colortbl", "red", "green", "blue",
        "froman", "fswiss", "fmodern", "fnil", "fscript", "fdecor", "ftech", "fbidi", "fprq", "ql", "qr", "qc", "qj",
        "fi", "li", "ri", "sa", "sb", "sl", "slmult", "paperw", "paperh", "margl", "margr", "margt", "margb", "viewkind",
        "viewscale", "widctlpar", "widowctrl", "deftab", "fet", "outlinelevel"
    ]
}
