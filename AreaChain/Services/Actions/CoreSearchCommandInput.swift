import ApplicationCore
import CoreContracts
import Domain
import Foundation

@MainActor struct CoreSearchCommandInput {
    let value: CoreSearchActionInput
    let tagBindings: [ObjectRef]
    init(_ step: BoundCommandStep, workspace: CoreWorkspaceSession) throws {
        var input = CoreSearchActionInput(), block: UUID?, row: UUID?, column: UUID?
        var metadata: [ContentSearchLocation] = []
        var types: String?, tags: String?
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreContentFailure.invalidTarget }
            switch (key, values[0]) {
            case ("text", .text(let text)): input.text = text
            case ("types", .text(let text)): types = text
            case ("tags", .text(let text)): tags = text
            case ("target", .target(let word)): input.object = try Self.target(word, workspace: workspace)
            case ("title", .boolean(let checked)): if checked { metadata.append(.title) }
            case ("url", .boolean(let checked)): if checked { metadata.append(.url) }
            case ("notes", .boolean(let checked)): if checked { metadata.append(.notes) }
            case ("block", .text(let text)): block = try Self.uuid(text)
            case ("row", .text(let text)): row = try Self.uuid(text)
            case ("column", .text(let text)): column = try Self.uuid(text)
            default: throw CoreContentFailure.invalidTarget
            }
        }
        if let object = input.object {
            if let location = metadata.first {
                guard metadata.count == 1, block == nil, row == nil, column == nil else { throw CoreContentFailure.invalidTarget }
                input.location = location
            } else if let block, let row, let column {
                input.location = .body(.init(owner: object, position: .tableCell(block: .init(rawValue: block),
                    row: .init(rawValue: row), column: .init(rawValue: column))))
            } else if let block, row == nil, column == nil {
                input.location = .body(.init(owner: object, position: .block(.init(rawValue: block))))
            } else if block != nil || row != nil || column != nil { throw CoreContentFailure.invalidTarget }
        }
        if step.registration.contract.id == CoreSearchOperation.query.rawValue, step.registration.contract.version == 3 {
            let prepared = try Self.prepare(text: input.text ?? "", types: types, tags: tags, workspace: workspace)
            input.query = prepared.query; tagBindings = prepared.tags
        } else {
            guard types == nil, tags == nil else { throw CoreContentFailure.invalidTarget }
            tagBindings = []
        }
        value = input
    }

    static func criteria(text: String, types: String?, tags: String?, workspace: CoreWorkspaceSession,
                         defaultTypes: Set<ContentSearchObjectKind>? = nil) throws -> ContentSearchQuery {
        try prepare(text: text, types: types, tags: tags, workspace: workspace, defaultTypes: defaultTypes).query
    }

    private static func prepare(text: String, types: String?, tags: String?, workspace: CoreWorkspaceSession,
                                defaultTypes: Set<ContentSearchObjectKind>? = nil) throws -> (query: ContentSearchQuery, tags: [ObjectRef]) {
        let literal = try ContentSearchFilterInput(text: text, types: types, tags: tags)
        let selectedTags = try literal.tags.map { operand -> ObjectRef in
            switch operand {
            case .reference(let id): return .init(library: workspace.library, object: id)
            case .name(let name):
                guard let tag = try workspace.tags?.port.readTag(.name(name)), !tag.isRecycled else { throw LibraryTagError.unavailable }
                return tag.reference.object
            }
        }
        let query = ContentSearchQuery(library: workspace.library, text: text, localeIdentifier: workspace.searchLocaleIdentifier,
            types: literal.types ?? defaultTypes, directTags: Set(selectedTags))
        guard query.hasConditions else { throw CoreContentFailure.invalidTarget }
        return (query, selectedTags)
    }

    private static func uuid(_ value: String) throws -> UUID {
        guard let id = UUID(uuidString: value) else { throw CoreContentFailure.invalidTarget }; return id
    }
    static func target(_ word: CommandWord, workspace: CoreWorkspaceSession, snapshot offered: ContentSearchSnapshot? = nil) throws -> ObjectRef {
        switch try CommandTargetResolver.classify(word, in: .init(library: workspace.library)) {
        case .lookup(.definition(let object)): return object
        case .lookup(.name(let name)):
            guard let snapshot = offered ?? workspace.search?.snapshot else { throw CoreContentFailure.invalidTarget }
            let query = snapshot.query
            guard
                  snapshot.status == .complete, query.library == workspace.library else { throw CoreContentFailure.invalidTarget }
            var matches: [ObjectRef] = [], cursor: ContentSearchCursor?
            repeat {
                let page = try snapshot.page(query: query, after: cursor, limit: 200)
                matches += page.items.filter { $0.title == name }.map { $0.object.object }
                cursor = page.next
            } while cursor != nil && matches.count < 2
            guard matches.count == 1, let object = matches.first else { throw CoreContentFailure.invalidTarget }
            return object
        case .lookup(.occurrence), .current, .selected: throw CoreContentFailure.invalidTarget
        }
    }
}
