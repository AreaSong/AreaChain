import Foundation
import Observation

struct CoreCommandSubmission: Equatable {
    let source: String
    let generation: UUID
}

/// 同文重输仍是新意图；旧请求回执只能确认其冻结的输入代次。
@MainActor @Observable
final class CoreCommandBuffer {
    var text = "" { didSet { generation = UUID() } }
    private var generation = UUID()
    func capture(_ source: String) -> CoreCommandSubmission { .init(source: source, generation: generation) }
    func acknowledge(_ submitted: CoreCommandSubmission) {
        if generation == submitted.generation, text.utf8.elementsEqual(submitted.source.utf8) { text = "" }
    }
}
