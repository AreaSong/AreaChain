import Foundation
import Observation

struct CoreCommandSubmission: Equatable {
    let source: String
    let generation: UUID
}

/// 同文重输仍是新意图；旧请求回执只能确认其冻结的输入代次。
@MainActor @Observable
final class CoreCommandBuffer {
    var text = "" {
        didSet {
            generation = UUID()
            onChange?(text)
        }
    }
    @ObservationIgnored var onChange: ((String) -> Void)?
    private var generation = UUID()
    func capture(_ source: String) -> CoreCommandSubmission { .init(source: source, generation: generation) }
    func matches(_ submitted: CoreCommandSubmission) -> Bool {
        generation == submitted.generation && text.utf8.elementsEqual(submitted.source.utf8)
    }
    func acknowledge(_ submitted: CoreCommandSubmission) {
        if matches(submitted) { text = "" }
    }
}
