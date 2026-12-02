import ApplicationCore
import Domain
import SwiftUI

struct CoreTaskAttentionReasons: View {
    let row: TaskAttentionRow
    let lane: TaskAttentionLane
    @Environment(\.locale) private var locale

    var body: some View {
        if row.match.plan {
            Text(lane == .upcoming ? "core.pending.futurePlan" : "core.pending.plan-passed").font(DaybookType.caption)
        }
        if row.match.deadline {
            Text(lane == .upcoming ? "core.pending.futureDeadline" : "core.pending.deadline-overdue").font(DaybookType.caption)
            if case .recorded(let value) = row.item, let deadline = value.occurrence.timing.deadline {
                Text(verbatim: CoreTaskTimingDisplay.deadline(deadline, locale: locale)).font(DaybookType.caption)
            }
        }
    }
}
