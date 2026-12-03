import ApplicationCore
import Domain
import SwiftUI

struct CoreDashboardHeatmap: View {
    let snapshot: ApplicationCore.DashboardSnapshot
    let select: (CivilDate) -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        let days = snapshot.anchor.query.completionDays
        let starts = Array(stride(from: 0, to: days.count, by: DashboardHeatmapLayout.daysPerColumn))
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookSectionHeader(title: "core.dashboard.completion.title", icon: "calendar")
            HStack {
                Text(verbatim: endpoint(days.first) + " – " + endpoint(days.last))
                Spacer()
                Text("dashboard.heatmap.legend.less")
                ForEach(0..<5, id: \.self) { level in
                    square(level).accessibilityHidden(true)
                }
                Text("dashboard.heatmap.legend.more")
            }
            .font(DaybookType.caption)
            .foregroundStyle(DaybookPalette.text.secondary)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: DaybookMetrics.Heatmap.gap) {
                    ForEach(starts, id: \.self) { first in
                        VStack(spacing: DaybookMetrics.Heatmap.gap) {
                            ForEach(days[first..<min(first + DashboardHeatmapLayout.daysPerColumn, days.count)], id: \.self) { day in
                                cell(day)
                            }
                        }
                    }
                }
            }
            .defaultScrollAnchor(.trailing)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("core.dashboard.heatmap")
    }

    private func square(_ level: Int) -> some View {
        RoundedRectangle(cornerRadius: DaybookRadius.xxs)
            .fill(DaybookPalette.heatmap.color(for: level))
            .frame(width: DaybookMetrics.Heatmap.cell, height: DaybookMetrics.Heatmap.cell)
    }

    private func cell(_ day: CivilDate) -> some View {
        let count = snapshot.count(.completion(day)), dayKey = CoreRecordDates.key(day)
        let label = endpoint(day) + " · " + count.formatted(.number.locale(locale))
        return Button { select(day) } label: { square(min(count, 4)) }
            .buttonStyle(.plain) // control: 保留热力图原生日格的点击与聚焦面积
            .help(label)
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityIdentifier("core.dashboard.heatmap." + dayKey)
    }

    private func endpoint(_ day: CivilDate?) -> String {
        guard let day else { return "" }
        return CorePlanDateLabel.text(CoreRecordDates.key(day), template: "yMMMd", locale: locale)
    }
}
