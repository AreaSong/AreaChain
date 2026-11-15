import AppKit
import Domain
import Foundation

/// 原控制词声明与Data解码属性必须同时成立，不能从渲染外观猜列表或表格。
final class CoreClipboardRichRTFStructure {
    typealias Token = CoreClipboardRichRTFToken
    struct List {
        let decimal: Bool
        let start: Int
    }
    struct Paragraph {
        let list: Int?
        let cell: (row: Int, column: Int)?
    }
    struct Properties { var list: Int?; var level = 0; var inTable = false; var fallback = 1 }
    let state: CoreClipboardRichState
    private(set) var lists: [Int: List] = [:]
    private(set) var paragraphs: [Paragraph] = []
    private(set) var rows: [[Int]] = []
    private var definitions: [Int: List] = [:]
    private var pending = false
    private var finalProperties: Properties?
    private var activeRow: Int?
    private var cell = 0
    private var edges: [Int] = []
    private var compatibilityMarker: String?
    private var listCounts: [Int: Int] = [:]

    init(_ data: Data, state: CoreClipboardRichState) {
        self.state = state
        let tokens = Token.parse(data).filter { token in
            if case .byte(let byte) = token { return ![9, 10, 13, 32].contains(byte) }; return true
        }
        readHeaders(tokens)
        var properties = Properties()
        if tokens.count == 1, case .group(let root) = tokens[0] { walk(root, properties: &properties) }
        else { block("rtf.root-shape") }
        if pending { finish(finalProperties ?? properties) }
        if activeRow != nil { block("rtf.unfinished-row") }
    }

    private func block(_ detail: String) { state.issue(.nestedStructure, detail, blocking: true) }
    private func destination(_ tokens: [Token]) -> String? {
        for token in tokens {
            if case .word(let name, _) = token, name != "*" { return name }
            if case .byte = token { return nil }
        }
        return nil
    }
    private func value(_ name: String, _ tokens: [Token]) -> Int? {
        tokens.compactMap { if case .word(name, let number) = $0 { number } else { nil } }.first
    }
    private func groups(_ tokens: [Token], named name: String) -> [[Token]] {
        tokens.compactMap { if case .group(let children) = $0, destination(children) == name { children } else { nil } }
    }
    private func readHeaders(_ tokens: [Token], fallback: Int = 1) {
        var fallback = fallback
        for token in tokens {
            if case .word("uc", let value) = token, let value { fallback = value }
            guard case .group(let children) = token else { continue }
            switch destination(children) {
            case "listtable":
                for list in groups(children, named: "list") { readList(list, fallback: fallback) }
            case "listoverridetable":
                for item in groups(children, named: "listoverride") {
                    guard let id = value("listid", item), let index = value("ls", item), (1...2000).contains(index),
                          value("listoverridecount", item) == 0, let definition = definitions[id], lists[index] == nil else {
                        block("rtf.list-override"); continue
                    }
                    lists[index] = definition
                }
            default: readHeaders(children, fallback: fallback)
            }
        }
    }
    private func readList(_ tokens: [Token], fallback: Int) {
        let levels = groups(tokens, named: "listlevel")
        guard let id = value("listid", tokens), definitions[id] == nil, levels.count == 1, let level = levels.first,
              let format = value("levelnfc", level), [0, 23].contains(format),
              let start = value("levelstartat", level), (1...1_000_000).contains(start),
              let template = groups(level, named: "leveltext").first,
              validTemplate(template, decimal: format == 0, fallback: value("uc", level) ?? value("uc", tokens) ?? fallback),
              let numbers = groups(level, named: "levelnumbers").first,
              numbers.compactMap({ if case .byte(let byte) = $0 { Int(byte) } else { nil } }) == (format == 0 ? [1, 59] : [59]) else {
            block("rtf.list-definition"); return
        }
        if let other = value("levelnfcn", level), other != format { block("rtf.conflicting-list-format"); return }
        if let first = value("leveljc", level), let second = value("leveljcn", level), first != second {
            block("rtf.conflicting-list-alignment"); return
        }
        for name in ["leveljc", "leveljcn", "levelfollow"] {
            if let number = value(name, level), !(0...2).contains(number) { block("rtf.list-layout-value"); return }
                if let number = value(name, level), number != 0 { state.issue(.layout, "rtf.list." + name) }
        }
        definitions[id] = .init(decimal: format == 0, start: start)
    }
    private func validTemplate(_ tokens: [Token], decimal: Bool, fallback: Int) -> Bool {
        var units: [Int] = [], skip = 0, fallback = fallback
        for token in tokens {
            switch token {
            case .word("leveltext", _): break
            case .word("uc", let value): guard let value else { return false }; fallback = value
            case .word("u", let number):
                guard let number else { return false }; units.append(number); skip = fallback
            case .byte(let byte):
                if skip > 0 { skip -= 1 } else { units.append(Int(byte)) }
            default: return false
            }
        }
        if decimal {
            if units == [1, 0, 59] { state.issue(.layout, CoreClipboardRichRTFLoss.markerSuffix); return true }
            return units == [2, 0, 46, 59]
        }
        if units == [1, 183, 59] { state.issue(.inlineFormatting, CoreClipboardRichRTFLoss.bulletGlyph) }
        return units == [1, 8226, 59] || units == [1, 183, 59]
    }
    private func walk(_ tokens: [Token], properties: inout Properties) {
        for token in tokens where !state.blocked {
            switch token {
            case .group(let children):
                if destination(children) == "listtext" {
                    compatibilityMarker = markerText(children, fallback: properties.fallback)
                    if compatibilityMarker == nil { block("rtf.listtext-template") }; continue
                }
                if let name = destination(children), ["fonttbl", "colortbl", "listtable", "listoverridetable", "listtext"].contains(name) { continue }
                var nested = properties; walk(children, properties: &nested)
            case .byte(let byte): if ![10, 13].contains(byte) { mark(properties) }
            case .word(let name, let number): control(name, number, properties: &properties)
            }
        }
    }
    private func control(_ name: String, _ number: Int?, properties: inout Properties) {
        switch name {
        case "pard": properties = .init(fallback: properties.fallback)
        case "uc": properties.fallback = number ?? 1
        case "ls": properties.list = number == 0 ? nil : number
        case "ilvl": properties.level = number ?? -1
        case "intbl": properties.inTable = number != 0
        case "par": finish(properties); pending = false
        case "trowd":
            guard activeRow == nil, !pending else { block("rtf.row-overlap"); return }
            activeRow = rows.count; cell = 0; edges = []
        case "cellx":
            guard let number, edges.count < 100 else { block("rtf.cell-boundary"); return }
            guard number > (edges.last ?? 0) else { block("rtf.cell-boundary"); return }
            edges.append(number)
        case "cell":
            guard activeRow != nil, cell < edges.count else { block("rtf.cell-count"); return }
            finish(properties); pending = false; cell += 1
        case "row":
            guard activeRow != nil, !pending, !edges.isEmpty, cell == edges.count, rows.count < 200 else {
                block("rtf.row-count"); return
            }
            if let first = rows.first, first != edges { block("rtf.nonrectangular-grid") }
            rows.append(edges); activeRow = nil; cell = 0
        case "u", "tab", "line", "~", "_", "-": mark(properties)
        default: break
        }
    }
    private func mark(_ properties: Properties) { pending = true; finalProperties = properties }
    private func finish(_ properties: Properties) {
        if properties.level != 0 { block("rtf.nested-list") }
        if let list = properties.list, lists[list] == nil { block("rtf.unbound-list") }
        if properties.inTable != (activeRow != nil) { block("rtf.table-context") }
        if properties.list != nil, activeRow != nil { block("rtf.list-in-table") }
        if let id = properties.list, let list = lists[id] {
            let number = list.start + listCounts[id, default: 0]
            if let compatibilityMarker, compatibilityMarker != (list.decimal ? "\(number)." : "•") {
                block("rtf.listtext-marker-mismatch")
            }
            listCounts[id, default: 0] += 1
        } else if compatibilityMarker != nil { block("rtf.listtext-without-list") }
        compatibilityMarker = nil
        paragraphs.append(.init(list: properties.list, cell: activeRow.map { ($0, cell) }))
        if paragraphs.count > 10_000 { state.issue(.budget, "rtf.paragraphs") }
    }
    private func markerText(_ tokens: [Token], fallback: Int) -> String? {
        var units: [UInt16] = [], skip = 0, fallback = fallback
        for token in tokens {
            switch token {
            case .word("listtext", _): break
            case .word("uc", let value): fallback = value ?? 1
            case .word("u", let value):
                guard let value else { return nil }; units.append(UInt16(truncatingIfNeeded: value)); skip = fallback
            case .word("tab", _): units.append(9)
            case .byte(let byte):
                if skip > 0 { skip -= 1 } else { units.append(UInt16(byte)) }
            default: return nil
            }
        }
        return String(decoding: units, as: UTF16.self).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
    }
}
