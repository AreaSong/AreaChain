import CoreContracts
import Domain

enum DocumentExamples {
    static let record = DocumentOwner(object: ContractExamples.note, kind: .record)
    static let task = DocumentOwner(object: ContractExamples.task, kind: .taskDescription)
    static func block(_ number: Int) -> BodyBlockID { .init(rawValue: DomainExamples.numberedObject(200 + number).object.rawValue) }
    static func row(_ number: Int) -> TableRowID { .init(rawValue: DomainExamples.numberedObject(500 + number).object.rawValue) }
    static func column(_ number: Int) -> TableColumnID { .init(rawValue: DomainExamples.numberedObject(600 + number).object.rawValue) }
    static func relation(_ number: Int) -> RelationID { .init(rawValue: DomainExamples.numberedObject(700 + number).object.rawValue) }

    static func paragraph(_ number: Int, _ text: String) throws -> ContentBlock {
        try ContentBlock(id: block(number), content: .paragraph(text))
    }

    static func table() throws -> DocumentTable {
        try DocumentTable(columns: [column(0), column(1)], rows: [
            .init(id: row(0), cells: [.init(column: column(0), text: "甲"), .init(column: column(1), text: "乙")]),
            .init(id: row(1), cells: [.init(column: column(0), text: "丙"), .init(column: column(1), text: "丁")])
        ])
    }

    static func reference(_ block: Int, occurrence: Int, target: ContentReference = .current(ContractExamples.resource),
                          owner: ObjectRef = record.object) throws -> ContentBlock {
        let relation = try RelationRef(id: relation(occurrence), source: .init(owner: owner, position: .block(self.block(block))), target: target)
        return try ContentBlock(id: self.block(block), content: .reference(kind: .resource, relation: relation))
    }

    static func context(owner: DocumentOwner = record, expected: ContentRevision = ContractExamples.revision,
                        new: ContentRevision = ContractExamples.nextRevision) -> DocumentEditContext {
        .init(owner: owner, expectedRevision: expected, newRevision: new)
    }
}
