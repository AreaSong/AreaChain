import ApplicationCore
import SwiftUI

struct CoreTaskRecurrenceCreateControls: View {
    @Bindable var session: CoreTaskSession
    private let series: CoreTaskSharedTicket?
    @State private var pattern = "daily"
    @State private var timing = "all-day"
    @State private var fields: [String: String] = [:]
    @State private var mode: String

    private let patterns = ["daily", "weekly", "month-day", "month-end", "month-weekday", "yearly", "elapsed"]
    private let timings = ["all-day", "point", "interval"]
    private var modes: [String] {
        let actions = ["repeat-rule", "pause-repeat", "resume-repeat", "end-repeat"]
        return series == nil ? ["create"] + actions : actions
    }

    init(session: CoreTaskSession, series: CoreTaskSharedTicket? = nil) {
        self.session = session; self.series = series
        _mode = State(initialValue: series == nil ? "create" : "repeat-rule")
    }

    var body: some View {
        DisclosureGroup("core.task.recurrence.manage") {
            VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                DaybookPicker("core.task.recurrence.operation", selection: $mode, options: options(modes))
                    .accessibilityIdentifier("core.task.recurrence.operation")
                if takesRule {
                    DaybookPicker("core.task.recurrence.pattern", selection: $pattern, options: options(patterns))
                        .accessibilityIdentifier("core.task.recurrence.pattern")
                    DaybookPicker("core.task.recurrence.timing", selection: $timing, options: options(timings))
                        .accessibilityIdentifier("core.task.recurrence.timing")
                }
                ForEach(activeFields, id: \.self) { key in
                    CoreTaskRecurrenceField(key: key, text: Binding(
                        get: { fields[key, default: ""] }, set: { fields[key] = $0 }), submit: create)
                }
                Button(LocalizedStringKey("core.task.recurrence.option." + mode), action: create)
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .disabled(session.hasPendingWrite || !hasTarget)
                    .accessibilityIdentifier("core.task.recurrence.create")
            }
        }
    }

    private var activeFields: [String] {
        let target = mode == "create" ? [] : series == nil ? ["series", "from-slot"] : ["from-slot"]
        guard takesRule else { return target }
        let newTrack = mode == "repeat-rule" ? ["new-from", "new-from-zone"] : []
        return target + ["repeat-from", "repeat-until", "repeat-zone"] + CoreTaskRecurrenceInput.usedKeys(pattern: pattern, shape: timing) + newTrack
    }

    private var takesRule: Bool { mode == "create" || mode == "repeat-rule" }

    private var hasTarget: Bool {
        if let series { return series.matches(in: session) }
        return mode == "create" ? !session.createTitle.isEmpty : !fields["series", default: ""].isEmpty
    }

    private func options(_ keys: [String]) -> [DaybookPickerOption<String>] {
        keys.map { .init($0, String.LocalizationValue("core.task.recurrence.option." + $0)) }
    }

    private func create() {
        let visible = Dictionary(uniqueKeysWithValues: activeFields.compactMap { key in
            fields[key].flatMap { $0.isEmpty ? nil : (key, $0) }
        })
        var specification = visible
        if takesRule { specification["repeat"] = pattern; specification["repeat-plan"] = timing }
        if let series, let operation = CoreTaskOperation(rawValue: "task." + mode) {
            guard series.matches(in: session) else { return }
            let verify = {
                guard series.matches(in: session) else { throw CoreTaskFailure.invalidInput }
            }
            session.invoke(operation, input: .init(beforeLifecycleAction: verify, fields: specification,
                recurrenceLookup: .definition(series.content.definition.reference.object)))
        } else if mode == "create" {
            session.createFromDraft(fields: specification)
        } else if let operation = CoreTaskOperation(rawValue: "task." + mode), let series = specification.removeValue(forKey: "series") {
            session.invoke(operation, input: .init(fields: specification, recurrenceLookup: .name(series)))
        }
    }
}

struct CoreTaskPlanRangeControls: View {
    let session: CoreTaskSession
    @State private var from = ""
    @State private var through = ""
    @State private var zone = ""

    var body: some View {
        DisclosureGroup("core.task.recurrence.range") {
            VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                HStack {
                    CoreTaskRecurrenceField(key: "plan-from", text: $from, submit: apply)
                    CoreTaskRecurrenceField(key: "plan-through", text: $through, submit: apply)
                    CoreTaskRecurrenceField(key: "zone", text: $zone, submit: apply)
                }
                HStack {
                    Button("core.task.recurrence.range", action: apply)
                        .disabled(from.isEmpty || through.isEmpty || zone.isEmpty)
                        .accessibilityIdentifier("core.task.recurrence.range.apply")
                    if session.recurrence.range != nil {
                        Button("core.task.list.all") { session.invoke(.list) }
                    }
                }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
        }
    }

    private func apply() {
        session.invoke(.list, input: .init(fields: ["plan-from": from, "plan-through": through, "zone": zone]))
    }
}

struct CoreTaskPlanRangeRows: View {
    let session: CoreTaskSession
    let range: CoreTaskRecurrenceSession.Range
    let navigation: WorkspaceNavigation?
    @Environment(\.locale) private var locale

    var body: some View {
        if range.items.isEmpty, range.unresolved.isEmpty, range.next == nil {
            DaybookEmptyState(title: range.filter.isActive ? "core.task.filter.empty" : "core.task.list.empty",
                compact: true, alignment: .leading)
        }
        ForEach(range.items, id: \.reference) { row($0) }
        if !range.unresolved.isEmpty {
            DaybookSectionHeader(title: "core.task.recurrence.unresolved", icon: "calendar.badge.exclamationmark")
            ForEach(range.unresolved, id: \.reference) { row($0) }
        }
        if range.next != nil {
            Text("core.task.recurrence.incomplete").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                .accessibilityIdentifier("core.task.recurrence.incomplete")
        }
    }

    private func row(_ item: TaskRecurrencePlanItem) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            summary(item)
            if session.editing != item.reference {
                CoreTaskRangeReminderDisclosure(session: session, item: item, navigation: navigation)
            }
        }
    }

    @ViewBuilder private func summary(_ item: TaskRecurrencePlanItem) -> some View {
        switch item {
        case .recorded(let actual):
            CoreTaskItemRow(session: session, item: actual, inRange: true, navigation: navigation)
        case .derived(let definition, let selection):
            let ticket = CoreTaskRangeTicket(item, in: session, navigation: navigation)
            HStack(spacing: DaybookSpacing.sm) {
                CoreTaskStateControls(session: session, item: item, inRange: true, navigation: navigation)
                Button("core.task.fix-repeat") {
                    var input = CoreTaskActionInput(target: selection.reference, recurrenceTarget: selection)
                    guard ticket.qualify(&input, in: session) else { return }
                    session.invoke(.fixRepeat, input: input)
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .accessibilityIdentifier("core.task.recurrence.fixed")
                VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                    Text(definition.title).font(DaybookType.body)
                    if let value = CoreTaskTimingDisplay.plan(item.plan, locale: locale) {
                        Text(verbatim: value).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                    }
                }
                Spacer()
            }
            .padding(DaybookSpacing.sm)
            .background(DaybookPalette.fill.surface, in: RoundedRectangle(cornerRadius: DaybookRadius.card))
        }
    }
}

private struct CoreTaskRecurrenceField: View {
    let key: String
    @Binding var text: String
    let submit: () -> Void
    @Environment(\.locale) private var locale
    @State private var focused = false

    var body: some View {
        let label = String.LocalizationValue("core.task.recurrence.field." + key)
        DaybookInputShell(kind: .composer, focused: focused, leading: { EmptyView() }, field: {
            DaybookTextField(text: $text, placeholder: L10n.string(label, locale: locale), focus: $focused,
                onSubmit: submit, allowsShiftNewline: false)
            .accessibilityLabel(Text(LocalizedStringKey("core.task.recurrence.field." + key)))
            .accessibilityIdentifier("core.task.recurrence.field." + key)
        }, trailing: { EmptyView() })
    }
}
