import ApplicationCore
import CoreContracts
import Foundation

package enum TaskCaptureCoding {
    private struct Tag: Codable {
        let name: String
        let object: UUID
        let revision: UUID
        let create: UUID
        let link: UUID
        let relation: UUID
        let relationRevision: UUID

        init(_ draft: TaskCaptureTagDraft) {
            name = draft.name
            object = draft.candidate.object.object.rawValue
            revision = draft.candidate.revision.rawValue
            create = draft.createRequest.rawValue
            link = draft.linkRequest.rawValue
            relation = draft.relation.rawValue
            relationRevision = draft.relationRevision.rawValue
        }

        func value(in library: LibraryID) -> TaskCaptureTagDraft {
            .init(name: name, candidate: .init(object: .init(library: library, object: .init(rawValue: object)),
                revision: .init(rawValue: revision)), createRequest: .init(rawValue: create), linkRequest: .init(rawValue: link),
                relation: .init(rawValue: relation), relationRevision: .init(rawValue: relationRevision))
        }
    }

    private struct Payload: Codable {
        let format: Int
        let parent: UUID
        let taskCreation: Data
        let tags: [Tag]
    }

    package static func encode(_ request: LocalTaskCaptureRequest) throws -> Data {
        _ = try request.effectiveTags()
        let payload = try Payload(format: 1, parent: request.reference.request.rawValue,
                                  taskCreation: TaskAggregateCoding.encode(request.taskCreation), tags: request.tags.map(Tag.init))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(payload)
    }

    package static func request(from data: Data) throws -> LocalTaskCaptureRequest {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let task = try TaskAggregateCoding.request(from: payload.taskCreation)
        guard payload.format == 1, case .create(let snapshot) = task.mutation else { throw ContractViolation.invalidIdentity }
        let reference = CommitRequestRef(library: task.reference.library, invocation: task.reference.invocation,
                                         request: .init(rawValue: payload.parent))
        let request = LocalTaskCaptureRequest(reference: reference, task: snapshot, taskRequest: task.reference.request,
                                              tags: payload.tags.map { $0.value(in: reference.library) })
        guard try encode(request) == data else { throw ContractViolation.invalidIdentity }
        return request
    }
}
