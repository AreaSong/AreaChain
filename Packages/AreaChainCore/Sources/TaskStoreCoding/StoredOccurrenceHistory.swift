import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct StoredOccurrenceHistory: Codable {
    struct State: Codable {
        let state: String
        let completion: Time?

        init(_ value: OccurrenceEffectiveState) {
            state = value.state.rawValue; completion = value.completion.map(Time.init)
        }

        func value() throws -> OccurrenceEffectiveState {
            guard let state = OccurrenceState(rawValue: state), (state == .completed) == (completion != nil) else {
                throw TaskPersistenceError.corruptRecord
            }
            return try .init(state: state, completion: completion?.value())
        }
    }

    struct Time: Codable {
        let occurred: Double?
        let recorded: Double
        let source: String

        init(_ value: OccurrenceFactInput) {
            if case .known(let instant) = value.occurredAt { occurred = instant.value.timeIntervalSinceReferenceDate } else { occurred = nil }
            recorded = value.recordedAt.value.timeIntervalSinceReferenceDate
            source = value.source == .user ? "user" : "imported"
        }

        func value() throws -> OccurrenceFactInput {
            guard source == "user" || source == "imported" else { throw TaskPersistenceError.corruptRecord }
            return try .init(occurredAt: occurred.map { .known(try Instant(Date(timeIntervalSinceReferenceDate: $0))) } ?? .unknown,
                recordedAt: Instant(Date(timeIntervalSinceReferenceDate: recorded)), source: source == "user" ? .user : .imported)
        }
    }

    let library: String
    let invocation: String
    let request: String
    let expected: State
    let restored: State

    init(_ value: OccurrenceHistoryRestoration) {
        library = value.original.library.rawValue.uuidString; invocation = value.original.invocation.rawValue.uuidString
        request = value.original.request.rawValue.uuidString
        expected = .init(value.expected); restored = .init(value.restored)
    }

    func value() throws -> OccurrenceHistoryRestoration {
        try .init(original: .init(library: .init(rawValue: StoreCoding.uuid(library)), invocation: .init(rawValue: StoreCoding.uuid(invocation)),
            request: .init(rawValue: StoreCoding.uuid(request))), expected: expected.value(), restored: restored.value())
    }
}
