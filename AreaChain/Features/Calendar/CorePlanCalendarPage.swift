import ApplicationCore
import Domain
import SwiftUI

struct CorePlanCalendarPage: View {
    let workspace: CoreWorkspaceSession
    @Environment(\.locale) private var locale
    private var calendar: CorePlanBrowseSession { workspace.tasks.calendar }

    var body: some View {
        let source = workspace.calendarSource
        GeometryReader { geometry in
            if let context = calendar.context {
                content(context, size: geometry.size)
            } else {
                DaybookEmptyState(title: "core.calendar.loading", compact: true, alignment: .leading)
            }
        }
        .padding(.horizontal, DaybookSpacing.page)
        .workspaceHeader(actions: [
            .init(id: "calendar.refresh", title: "core.task.refresh", systemImage: "arrow.clockwise") { act(.refresh, .init(source: source)) }
        ])
        .onAppear(perform: loadIfNeeded)
        .onChange(of: workspace.tasks.documentPortGeneration) { _, _ in loadIfNeeded() }
        .onChange(of: workspace.searchLocaleIdentifier) { _, _ in act(.refresh) }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in calendar.refreshToday() }
    }

    @ViewBuilder private func content(_ context: CorePlanBrowseSession.Context, size: CGSize) -> some View {
        let source = workspace.calendarSource
        let key = CoreRecordDates.key(context.day)
        let displayedToday = calendar.today.map(CoreRecordDates.key) ?? ""
        VStack(alignment: .leading, spacing: DaybookSpacing.md) {
            controls(context, source: source)
            if context.span == .month, size.width >= 540 {
                HStack(alignment: .top, spacing: DaybookSpacing.md) {
                    dates(context, today: displayedToday, size: size, source: source).frame(width: 320)
                    DaybookDivider()
                    dayList(context, source: source)
                }
            } else {
                dates(context, today: displayedToday, size: size, source: source)
                dayList(context, source: source)
            }
        }
        .environment(\.calendar, layoutCalendar(context))
        .calendarGridKeys(enabled: true, selectedKey: key, onSelect: { _ in },
            onEnterList: { act(.list, .init(source: source)) }, onStep: { act(.dayStep, .init(offset: $0.days, source: source)) },
            onListKey: calendar.listFocused ? { listKey($0, source: source) } : nil, requiresHost: true)
        .accessibilityIdentifier("core.calendar.page")
    }

    private func controls(_ context: CorePlanBrowseSession.Context, source: CorePlanBrowseSource) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookSegmentedControl(selection: Binding(get: { context.span }, set: { act(.mode, .init(span: $0, source: source)) }),
                options: CalendarSpan.allCases.map { DaybookSegmentOption($0, String.LocalizationValue($0.titleKey)) })
                .frame(maxWidth: 220)
                .accessibilityIdentifier("calendar.span")
            DaybookPeriodBar(title: title(context), onPrev: { act(.previous, .init(source: source)) },
                onNext: { act(.next, .init(source: source)) }, onToday: { act(.today, .init(source: source)) },
                prevLabel: context.span == .month ? "calendar.prev" : "calendar.week.prev",
                nextLabel: context.span == .month ? "calendar.next" : "calendar.week.next")
        }
    }

    @ViewBuilder private func dates(_ context: CorePlanBrowseSession.Context, today: String, size: CGSize, source: CorePlanBrowseSource) -> some View {
        let selected = CoreRecordDates.key(context.day), days = keys(context)
        let counts = calendar.openCounts()
        let changed: (String) -> Void = { key in
            guard let date = try? CoreRecordDates.explicitDay(key, validation: .storedCivilDate) else { return }
            act(.day, .init(day: date, source: source))
        }
        if context.span == .month {
            CalendarMonthGrid(dates: .init(monthKey: selected, todayKey: today, selectedKey: selected), counts: counts,
                isCompact: size.height < 560, onSelect: changed, civilCells: monthCells(context, keys: days), dateLabels: labels)
        } else {
            CalendarWeekStrip(days: days, todayKey: today, selectedKey: selected, counts: counts, onSelect: changed, dateLabels: labels)
        }
    }

    private func dayList(_ context: CorePlanBrowseSession.Context, source: CorePlanBrowseSource) -> some View {
        let rows = calendar.dayRows(), key = CoreRecordDates.key(context.day)
        return VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text(verbatim: dateText(key, template: "yMMMdEEE") + " · " + context.zone.identifier)
                .font(DaybookType.subtitle).accessibilityIdentifier("core.calendar.day")
            if let error = calendar.messageKey {
                Text(LocalizedStringKey(error)).font(DaybookType.caption).accessibilityIdentifier("core.calendar.status")
            } else if !calendar.isComplete {
                Text(calendar.work == nil ? "core.task.recurrence.incomplete" : "core.calendar.loading")
                    .font(DaybookType.caption).accessibilityIdentifier("core.calendar.status")
            }
            if !["core.tasks.ready", "core.calendar.ready"].contains(workspace.tasks.messageKey),
               workspace.tasks.messageKey != calendar.messageKey {
                Text(verbatim: workspace.tasks.feedbackText(locale: locale))
                    .font(DaybookType.caption).accessibilityIdentifier("core.calendar.action-feedback")
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                        if calendar.isComplete, rows.scheduled.isEmpty, rows.unresolved.isEmpty {
                            DaybookEmptyState(title: "core.task.list.empty", compact: true, alignment: .leading)
                        }
                        ForEach(rows.scheduled, id: \.reference) { row($0, source: source).id($0.reference) }
                        if !rows.unresolved.isEmpty {
                            DaybookSectionHeader(title: "core.task.recurrence.unresolved", icon: "calendar.badge.exclamationmark")
                            ForEach(rows.unresolved, id: \.reference) { row($0, source: source).id($0.reference) }
                        }
                        if calendar.canExtend {
                            Button("core.task.more") { act(.more, .init(source: source)) }
                                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("core.calendar.more")
                        }
                    }
                }
                .daybookScroll()
                .onChange(of: calendar.occurrence) { _, occurrence in if let occurrence { proxy.scrollTo(occurrence) } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ item: TaskRecurrencePlanItem, source: CorePlanBrowseSource) -> some View {
        let title: String
        switch item {
        case .recorded(let snapshot): title = snapshot.definition.title
        case .derived(let definition, _): title = definition.title
        }
        return HStack(spacing: DaybookSpacing.sm) {
            VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                Button { act(.select, .init(item: item, source: source)) } label: { Text(verbatim: title) }
                    .buttonStyle(DaybookButtonStyle(calendar.occurrence == item.reference ? .active : .quiet, size: .compact))
                    .accessibilityIdentifier("core.calendar.select-row")
                if let plan = CoreTaskTimingDisplay.plan(item.plan, locale: locale) {
                    Text(verbatim: plan).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                }
                if case .recorded(let snapshot) = item, snapshot.occurrence.state != .pending {
                    Text(snapshot.occurrence.state.labelKey).font(DaybookType.caption)
                }
                CoreTaskStateControls(session: workspace.tasks, item: item, inRange: true,
                    navigation: workspace.navigation, browseSource: source)
            }
            Spacer(minLength: 0)
            Button("core.task.open") { act(.open, .init(item: item, source: source)) }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact)).accessibilityIdentifier("core.calendar.open-row")
        }
        .padding(DaybookSpacing.sm)
        .daybookSurface(.card, isSelected: calendar.occurrence == item.reference)
    }

    private func listKey(_ key: UInt16, source: CorePlanBrowseSource) -> Bool {
        switch key {
        case ItemsListKey.escape: act(.focusDates, .init(source: source))
        case ItemsListKey.arrowUp: act(.rowStep, .init(offset: -1, source: source))
        case ItemsListKey.arrowDown: act(.rowStep, .init(offset: 1, source: source))
        case ItemsListKey.returnKey: act(.open, .init(source: source))
        default: return false
        }
        return true
    }

    private func loadIfNeeded() {
        if calendar.range == nil, !calendar.hasCurrentRead, calendar.messageKey == nil { act(.refresh) }
    }

    private func act(_ operation: CoreCalendarOperation, _ input: CoreCalendarInput = .init()) {
        workspace.invokeCalendar(operation, input: input)
    }

    private func keys(_ context: CorePlanBrowseSession.Context) -> [String] {
        guard let dateRange = try? context.dates else { return [] }
        var date = dateRange.start, result: [String] = []
        while date < dateRange.endExclusive {
            result.append(CoreRecordDates.key(date))
            guard let next = try? date.nextDay() else { break }
            date = next
        }
        return result
    }

    private func monthCells(_ context: CorePlanBrowseSession.Context, keys: [String]) -> [DaybookMonthGridDay] {
        guard let dates = try? context.dates else { return [] }
        let padding = (CivilCalendarGrid.weekday(dates.start) - context.firstWeekday + 7) % 7
        return (0..<padding).map { .init(id: "padding.\($0)", key: nil) } + keys.map { .init(id: $0, key: $0) }
    }

    private func title(_ context: CorePlanBrowseSession.Context) -> String {
        if context.span == .month { return dateText(CoreRecordDates.key(context.day), template: "yMMMM") }
        let days = keys(context)
        guard let start = days.first, let end = days.last else { return CoreRecordDates.key(context.day) }
        return dateText(start, template: "MMMd") + " – " + dateText(end, template: "MMMd")
    }

    private func labels(_ key: String) -> DaybookDateCellLabels {
        .init(day: Int(key.suffix(2)).map(String.init) ?? key, full: dateText(key, template: "yMMMMdEEEE"))
    }

    private func dateText(_ key: String, template: String) -> String {
        CorePlanDateLabel.text(key, template: template, locale: locale)
    }

    private func layoutCalendar(_ context: CorePlanBrowseSession.Context) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale; calendar.timeZone = .gmt; calendar.firstWeekday = context.firstWeekday
        return calendar
    }
}

enum CorePlanDateLabel {
    static func text(_ key: String, template: String, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian); formatter.timeZone = .gmt
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.gregorianStartDate = .distantPast
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: key) else { return key }
        formatter.locale = locale; formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}
