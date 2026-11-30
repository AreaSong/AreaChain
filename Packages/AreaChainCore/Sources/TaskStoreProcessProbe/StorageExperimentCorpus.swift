#if os(macOS)
import ApplicationCore
import CoreContracts
import Domain
import Foundation
import TaskStoreCoding

struct StorageExperimentInput: Decodable {
    enum Engine: String, Decodable { case grdb, coreData }
    enum Scenario: String, Decodable { case legacy, workspaceMixed }
    enum Journal: String, Decodable { case wal, delete }
    enum Build: String, Decodable {
        case debug, release
        static var actual: Self {
            #if DEBUG
            .debug
            #else
            .release
            #endif
        }
    }
    let engine: Engine
    let scale: Int
    let samples: Int
    let seed: Int
    let journal: Journal
    let build: Build
    let scenario: Scenario?
    private(set) var connectionBusyMilliseconds: Int? = nil
    private enum CodingKeys: String, CodingKey { case engine, scale, samples, seed, journal, build, scenario }

    func bindingBusyMilliseconds(_ value: Int) throws -> Self {
        guard (0...3_000).contains(value), connectionBusyMilliseconds == nil || connectionBusyMilliseconds == value else {
            throw StorageExperimentIssue.invalidBusyMilliseconds
        }
        var bound = self
        bound.connectionBusyMilliseconds = value
        return bound
    }

    func validate() throws {
        guard [10, 100, 1_000, 10_000, 100_000].contains(scale), samples == 5, seed == 7_341,
              build == .actual, engine != .coreData || journal == .wal else { throw TaskPersistenceError.invalidOccurrence }
        if scenario == .workspaceMixed, engine != .grdb || journal != .wal || scale < 100 {
            throw TaskPersistenceError.invalidOccurrence
        }
    }
}

struct StorageCorpusItem: Sendable {
    let task: TaskDefinition?
    let occurrence: TaskOccurrence?
    let document: ContentDocument
    let payloadBytes: Int
}

enum StorageExperimentCorpus {
    static let revision = ContentRevision(rawValue: id(1))
    static let objectRevision = ObjectRevision(rawValue: id(2))

    static func id(_ value: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", value))!
    }

    static func item(_ index: Int, library: LibraryID) throws -> StorageCorpusItem {
        let object = ObjectRef(library: library, object: .init(rawValue: id(100_000 + index)))
        let task = index.isMultiple(of: 2)
        let size = index % 100 == 99 ? 65_536 : index % 10 == 9 ? 8_192 : 1_024
        let unit = "中文 / literal 🙂\n e\u{301} | > //\t"
        let text = "item=\(index)\n" + String(repeating: unit, count: size / unit.utf8.count + 1)
        let columns = [TableColumnID(rawValue: id(11)), TableColumnID(rawValue: id(12))]
        let table = try DocumentTable(columns: columns, rows: (0..<2).map { row in
            .init(id: .init(rawValue: id(20 + row)), cells: [.init(column: columns[0], text: "甲\n\(row)"),
                .init(column: columns[1], text: "=SUM(A1:A2)")])
        })
        let resource = ObjectRef(library: library, object: .init(rawValue: id(90)))
        var blocks = try [ContentBlock(id: .init(rawValue: id(30)), content: .paragraph(text)),
            ContentBlock(id: .init(rawValue: id(31)), content: .heading(level: 2, text: "事项/记录 \(index)")),
            ContentBlock(id: .init(rawValue: id(32)), content: .code(language: nil, text: "literal\n\u{0}\t/task complete")),
            ContentBlock(id: .init(rawValue: id(33)), content: .table(table))]
        for fixed in [false, true] {
            let block = BodyBlockID(rawValue: id(fixed ? 35 : 34))
            let target: ContentReference = fixed ? .fixed(.init(object: resource, contentRevision: revision)) : .current(resource)
            let relation = try RelationRef(id: .init(rawValue: id(1_000_000 + index * 2 + (fixed ? 1 : 0))),
                source: .init(owner: object, position: .block(block)), target: target)
            blocks.append(try ContentBlock(id: block, content: .reference(kind: .resource, relation: relation)))
        }
        let document = try ContentDocument(owner: .init(object: object, kind: task ? .taskDescription : .record), revision: revision, blocks: blocks)
        let definition = try task ? TaskDefinition(reference: .init(object: object, revision: objectRevision),
            title: "任务 English 中文 \(index)", kind: index % 20 == 0 ? .repeating : .oneTime, allowsSkipping: true) : nil
        let occurrence = try definition.map { try TaskOccurrence(definition: $0, id: .init(rawValue: id(50)), revision: objectRevision) }
        var bytes = try TaskSnapshotCoding.encode(document).count
        if let definition, let occurrence { bytes += try TaskSnapshotCoding.encode(definition).count + TaskSnapshotCoding.encode(occurrence).count }
        return StorageCorpusItem(task: definition, occurrence: occurrence, document: document, payloadBytes: bytes)
    }
}
#endif
