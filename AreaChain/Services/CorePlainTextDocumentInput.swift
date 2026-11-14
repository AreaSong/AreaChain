import Domain

/// 普通完整命令的文字参数只允许无损表达空正文/单段落；富正文必须走结构化操作。
enum CorePlainTextDocumentInput {
    static func edits(_ text: String, in document: ContentDocument) throws -> [DocumentEdit] {
        if document.blocks.isEmpty {
            return [.insert(try ContentBlock(id: .fresh(), content: .paragraph(text)), before: nil)]
        }
        guard document.blocks.count == 1, let block = document.blocks.first, case .paragraph = block.content else {
            throw CoreContentFailure.richBody
        }
        return [.replaceText(block.id, text)]
    }
}
