import Foundation
import Observation

struct CoreTaskCreateSubmission {
    let generation: UUID
    let fields: [String: String]
}

@MainActor @Observable
final class CoreTaskCreateDraft {
    private var generation = UUID()
    var title = "" { didSet { generation = UUID() } }
    var body = "" { didSet { generation = UUID() } }
    var allowsSkipping = false { didSet { generation = UUID() } }

    var isDirty: Bool { !title.isEmpty || !body.isEmpty || allowsSkipping }

    func submission() -> CoreTaskCreateSubmission {
        .init(generation: generation, fields: ["title": title, "body": body, "allow-skip": allowsSkipping ? "true" : "false"])
    }

    func acknowledge(_ submitted: CoreTaskCreateSubmission) {
        guard generation == submitted.generation else { return }
        title = ""
        body = ""
        allowsSkipping = false
    }
}

extension CoreTaskSession {
    @discardableResult
    func createFromDraft(fields: [String: String] = [:]) -> Bool {
        let submitted = createDraft.submission()
        let request = fields.merging(submitted.fields) { _, current in current }
        return invoke(.create, input: .init(fields: request, origin: .composer(submitted)))
    }
}
