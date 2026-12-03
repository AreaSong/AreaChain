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
            if !isPrefilling { onChange?(text) }
        }
    }
    @ObservationIgnored var onChange: ((String) -> Void)?
    @ObservationIgnored private var isPrefilling = false
    private(set) var commandHelp: UUID?
    private var generation = UUID()
    func capture(_ source: String) -> CoreCommandSubmission { .init(source: source, generation: generation) }
    func matches(_ submitted: CoreCommandSubmission) -> Bool {
        generation == submitted.generation && text.utf8.elementsEqual(submitted.source.utf8)
    }
    func acknowledge(_ submitted: CoreCommandSubmission) {
        if matches(submitted) { text = "" }
    }

    /// 示例只更新可见文本及代次，不触发普通输入的业务观察回调。
    func prefillCommand(_ value: String) {
        let previous = isPrefilling
        isPrefilling = true
        defer { isPrefilling = previous }
        text = value
    }

    func presentCommandHelp() { if commandHelp == nil { commandHelp = UUID() } }

    func closeCommandHelp(_ presented: UUID? = nil) {
        if presented == nil || presented == commandHelp { commandHelp = nil }
    }
}
