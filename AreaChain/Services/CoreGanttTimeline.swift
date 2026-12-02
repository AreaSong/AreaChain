import ApplicationCore
import CoreContracts
import Domain

/// 日列投影复用计划查询的交叠判断，每次发布读取结果时计算一次。
struct CoreGanttTimeline {
    enum Kind: Equatable { case point, interval }

    struct Placement: Equatable {
        let kind: Kind
        let columns: [Range<Int>]
    }

    let days: [CivilDate]
    let placements: [OccurrenceRef: Placement]

    init(windows: [CivilDate: OccurrencePlanRange], items: [TaskRecurrencePlanItem]) {
        let ordered = windows.sorted { $0.key < $1.key }
        days = ordered.map(\.key)
        placements = Dictionary(uniqueKeysWithValues: items.map { item in
            let indices = ordered.indices.filter { ordered[$0].value.contains(item.plan) }
            var columns: [Range<Int>] = []
            for index in indices {
                if let last = columns.last, last.upperBound == index {
                    columns[columns.count - 1] = last.lowerBound..<(index + 1)
                } else {
                    columns.append(index..<(index + 1))
                }
            }
            let kind: Kind
            if case .point = item.plan { kind = .point } else { kind = .interval }
            return (item.reference, .init(kind: kind, columns: columns))
        })
    }
}
