import ApplicationCore

/// 一个动作目录供按钮、帮助、补全和完整命令共同使用。
enum CoreDocumentActionKind: String, CaseIterable {
    case insertText = "content.block-add", setText = "content.text-set", removeBlock = "content.block-remove", moveBlock = "content.block-move"
    case checklist = "content.checklist", insertTable = "content.table-add", setCell = "content.cell-set"
    case importCSV = "content.table-import"
    case insertRow = "content.row-add", removeRow = "content.row-remove", moveRow = "content.row-move"
    case insertColumn = "content.column-add", removeColumn = "content.column-remove", moveColumn = "content.column-move"
    case insertReference = "content.reference-add", replaceReference = "content.reference-change"
    case undoDraft = "content.draft-undo", redoDraft = "content.draft-redo"

    var command: String { String(rawValue.dropFirst("content.".count)) }
    private var editsTable: Bool {
        switch self {
        case .setCell, .insertRow, .removeRow, .moveRow, .insertColumn, .removeColumn, .moveColumn: true
        default: false
        }
    }
    private var acceptsTableIndex: Bool { editsTable || self == .removeBlock || self == .moveBlock }
    var indexAlternatives: [String: String] {
        var alternatives: [String: String] = [:]
        if acceptsTableIndex { alternatives["block"] = "table-index" }
        if [.setCell, .removeRow, .moveRow].contains(self) { alternatives["row"] = "row-index" }
        if [.setCell, .removeColumn, .moveColumn].contains(self) { alternatives["column"] = "column-index" }
        switch self {
        case .insertTable, .importCSV, .moveBlock: alternatives["before"] = "before-table-index"
        case .insertRow, .moveRow: alternatives["before"] = "before-row-index"
        case .insertColumn, .moveColumn: alternatives["before"] = "before-column-index"
        default: break
        }
        return alternatives
    }
    var chinese: String {
        switch self {
        case .insertText: "新增块"
        case .setText: "修改文字"
        case .removeBlock: "移除块"
        case .moveBlock: "移动块"
        case .checklist: "勾选清单"
        case .insertTable: "新增表格"
        case .importCSV: "导入表格"
        case .setCell: "修改单元格"
        case .insertRow: "新增行"
        case .removeRow: "移除行"
        case .moveRow: "移动行"
        case .insertColumn: "新增列"
        case .removeColumn: "移除列"
        case .moveColumn: "移动列"
        case .insertReference: "新增引用"
        case .replaceReference: "修改引用"
        case .undoDraft: "撤销草稿"
        case .redoDraft: "重做草稿"
        }
    }

    var registration: CommandRegistration {
        let alternatives = indexAlternatives
        var parameters: [CommandParameter] = [
            .init(key: "target", type: .target, required: true, positional: true),
            .init(key: "owner", type: .choice(["task", "record"]), required: true), .init(key: "draft", type: .boolean)
        ]
        if ![.insertText, .insertTable, .importCSV, .insertReference, .undoDraft, .redoDraft].contains(self) {
            parameters.append(.init(key: "block", type: .text, required: alternatives["block"] == nil))
        }
        if self == .insertText { parameters.append(.init(key: "kind", type: .choice(CoreDocumentTextKind.allCases.map(\.rawValue)))) }
        if [.insertText, .setText, .setCell].contains(self) { parameters.append(.init(key: "text", type: .text, required: self != .insertText)) }
        if [.insertText, .insertTable, .importCSV, .insertReference, .moveBlock, .insertRow, .moveRow, .insertColumn, .moveColumn].contains(self) {
            parameters.append(.init(key: "before", type: .text))
        }
        if alternatives["row"] != nil { parameters.append(.init(key: "row", type: .text)) }
        if alternatives["column"] != nil { parameters.append(.init(key: "column", type: .text)) }
        parameters += alternatives.values.sorted().map { CommandParameter(key: $0, type: .unsignedInteger) }
        if self == .checklist { parameters.append(.init(key: "checked", type: .boolean, required: true)) }
        if self == .importCSV { parameters += [.init(key: "resource", type: .target, required: true), .init(key: "version", type: .text)] }
        if [.insertReference, .replaceReference].contains(self) {
            parameters += [.init(key: "to", type: .target, required: true),
                           .init(key: "to-owner", type: .choice(["task", "record", "resource", "bookmark"]), required: true),
                           .init(key: "version", type: .text)]
        }
        return .init(contract: .init(id: rawValue, version: 1), syntax: .init(paths: [["content", command], ["正文", chinese]],
            parameters: parameters, input: .none, output: .none))
    }

    static func kind(_ operation: CoreDocumentOperation) -> Self {
        switch operation {
        case .insertText: .insertText
        case .setText: .setText
        case .removeBlock: .removeBlock
        case .moveBlock: .moveBlock
        case .checklist: .checklist
        case .insertTable: .insertTable
        case .importCSV: .importCSV
        case .setCell: .setCell
        case .insertRow: .insertRow
        case .removeRow: .removeRow
        case .moveRow: .moveRow
        case .insertColumn: .insertColumn
        case .removeColumn: .removeColumn
        case .moveColumn: .moveColumn
        case .insertReference: .insertReference
        case .replaceReference: .replaceReference
        case .undoDraft: .undoDraft
        case .redoDraft: .redoDraft
        }
    }
}
