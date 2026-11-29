import SwiftUI

/// 任务行：只读状态快照加动作派发。
struct TaskRow: View {
    @Environment(\.workspaceHostContext) var hostContext
    @WorkspaceBoardContext var boardSelection
    @WorkspaceDraftContext var editDrafts
    var navigationDraftKey: String { (state.isResident ? "routine-" : "todo-") + state.id.uuidString }
    let state: TaskRowState
    let dispatch: (TaskRowAction) -> Void
    var onSaveTitle: ((String) -> Bool)? = nil

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) var locale
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.workspaceEmbedded) var embedded
    @Environment(\.clipboardTextWriter) var clipboardWriter

    @State var editing = false
    @State private var chrome = BoardRowChrome()
    @State var hasCopied = false
    @State var hasNoteCopied = false
    @State var draft = ""
    @State var pickingDay = false
    @State var pickingTime = false
    @State var subtaskExpansionOverride: Bool? = nil
    @State var isTagHovered = false
    @State var growsUpward = false
    @State private var bubbleShiftX: CGFloat = 0
    @State private var rowMaxX: CGFloat = 0
    @State private var renderedTitleWidth: CGFloat? = nil
    // 输入由 NSTextField 承载，焦点请求使用原生绑定，避免 SwiftUI 焦点树将其复位。
    @State var editorFocused = false
    @State var hoveredQuickActionTip: String? = nil

    private var isRowHovered: Bool {
        get { chrome.isRowHovered }
        nonmutating set { chrome.isRowHovered = newValue }
    }

    private var isNoteHovered: Bool {
        get { chrome.isNoteHovered }
        nonmutating set { chrome.isNoteHovered = newValue }
    }

    private var isNoteBubbleHovered: Bool {
        get { chrome.isNoteBubbleHovered }
        nonmutating set { chrome.isNoteBubbleHovered = newValue }
    }

    private var isTitleTextHovered: Bool {
        get { chrome.isTitleTextHovered }
        nonmutating set { chrome.isTitleTextHovered = newValue }
    }

    private var isTitleBubbleHovered: Bool {
        get { chrome.isTitleBubbleHovered }
        nonmutating set { chrome.isTitleBubbleHovered = newValue }
    }

    var isCommandPressed: Bool {
        get { chrome.isCommandPressed }
        nonmutating set { chrome.isCommandPressed = newValue }
    }

    var isHovered: Bool {
        isRowHovered || isNoteBubbleHovered || isTitleBubbleHovered || isTitleTextHovered || isTagHovered
    }

    // MARK: - 现代标准构造器 (State + Action)

    init(state: TaskRowState, onSaveTitle: ((String) -> Bool)? = nil, dispatch: @escaping (TaskRowAction) -> Void) {
        self.state = state
        self.onSaveTitle = onSaveTitle
        self.dispatch = dispatch
    }

    var body: some View {
        rowContent
            .windowCloseDraft(active: editing) { !draft.utf8.elementsEqual(state.title.utf8) }
            .onHover { chrome.handleRowHover($0, reduceMotion: reduceMotion) }
            .animation(DaybookMotion.interactive(reduceMotion), value: isHovered)
            .animation(DaybookMotion.interactive(reduceMotion), value: isCommandPressed)
            .animation(DaybookMotion.interactive(reduceMotion), value: state.isSelected)
            .contextMenu { menus }
            .popover(isPresented: $pickingDay) {
                daySchedulePopover
            }
            .popover(isPresented: $pickingTime) {
                timePicker
            }
            .task(id: hasCopied) {
                guard hasCopied else { return }
                try? await Task.sleep(for: .milliseconds(1200))
                if !Task.isCancelled {
                    withAnimation(DaybookMotion.interactive(reduceMotion)) {
                        hasCopied = false
                    }
                }
            }
            .task(id: hasNoteCopied) {
                guard hasNoteCopied else { return }
                try? await Task.sleep(for: .milliseconds(1200))
                if !Task.isCancelled {
                    withAnimation(DaybookMotion.interactive(reduceMotion)) {
                        hasNoteCopied = false
                    }
                }
            }
            .onAppear {
                if hostContext != nil, let retained = editDrafts.titles[navigationDraftKey] {
                    draft = retained
                    editing = true
                } else { draft = state.title }
            }
            .onChange(of: draft) { _, text in
                if hostContext != nil, editing { editDrafts.titles[navigationDraftKey] = text }
            }
            .onChange(of: shouldShowTitleBubble) { _, visible in
                if !visible { chrome.resetTitleHover() }
            }
            .onDisappear {
                if hostContext != nil, editing { editDrafts.titles[navigationDraftKey] = draft }
                resetTitleTracking()
                chrome.stop()
            }
            .onChange(of: state.title) { _, value in
                if !editing { draft = value }
                resetTitleTracking()
            }
            .onChange(of: state.isExternalEditing) { _, value in
                if value && !editing { beginEdit() }
            }
            .zIndex((shouldShowTitleBubble || shouldShowNoteBubble || shouldShowTagBubble) ? 120 : (isHovered ? 100 : 1))
    }

    @ViewBuilder
    private var rowContent: some View {
        let hasSubs = isSubtasksExpanded && !state.subtasks.isEmpty
        HStack(alignment: (hasSubs || editing) ? .top : .center, spacing: 8) {
            if state.allowsCompletion {
                let isPending = PendingCompletionManager.shared.pendingDoneIDs.contains(state.id)
                ModernCheckbox(isDone: state.isDone, isPending: isPending) {
                    PendingCompletionManager.shared.toggle(
                        id: state.id,
                        currentlyDone: state.isDone,
                        reduceMotion: reduceMotion
                    ) {
                        dispatch(.toggleDone)
                    }
                }
            } else {
                Image(systemName: "calendar")
                    .font(DaybookType.body)
                    .foregroundStyle(DaybookPalette.text.secondary)
                    .accessibilityLabel("items.routine.notDue")
                    .help("items.routine.notDue")
            }

            if editing {
                editor
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if isHovered && isCommandPressed {
                commandActionStrip
                    .transition(.opacity)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    selectableContent
                        .zIndex(10)
                    if hasSubs {
                        TaskRowSubtaskInlineList(subtasks: state.subtasks) { subtaskID in
                            dispatch(.toggleSubtask(subtaskID))
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                        .padding(.top, 2)
                        .zIndex(1)
                    }
                }
                .zIndex(10)

                if hasVisibleMetadata {
                    metadataCluster
                }

                actionCluster
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: DaybookMetrics.rowHeight)
        .background {
            TaskRowSubtaskProgressBar(
                subtasks: state.subtasks,
                isParentDone: state.isDone,
                reduceMotion: reduceMotion
            )
        }
        .daybookSurface(.row, isHovered: isHovered, isSelected: state.isSelected)
        .contentShape(RoundedRectangle(cornerRadius: DaybookRadius.small, style: .continuous))
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { updateVerticalPlacement(proxy) }
                    .onChange(of: proxy.frame(in: .global).minY) { _, _ in updateVerticalPlacement(proxy) }
                    .onChange(of: proxy.frame(in: .global).maxX) { _, _ in updateVerticalPlacement(proxy) }
            }
        }
    }

    @ViewBuilder
    private var daySchedulePopover: some View {
        if let todayKey = state.todayKey {
            DaySchedulePicker(initialKey: state.currentDayKey ?? todayKey) { key in
                dispatch(.moveToDay(key))
                pickingDay = false
            }
            .environment(\.locale, locale)
            .environment(\.calendar, calendar)
        }
    }

    // MARK: - Subviews

    var fullNoteText: String? { TaskCopyContent.notes(state.notes, fallback: state.note) }
    /// 行内备注图标仅在存在用户备注（或非习惯的显式摘要）时展示，避免习惯默认周期说明占用行宽。
    var displayNoteText: String? { TaskCopyContent.notes(state.notes, fallback: state.isResident ? nil : state.note) }

    private var isTitleTruncated: Bool {
        if let renderedTitleWidth, renderedTitleWidth > 0 {
            let font = NSFont.systemFont(ofSize: DaybookType.bodySize)
            let fullWidth = ceil((state.title as NSString).size(withAttributes: [.font: font]).width)
            return fullWidth > renderedTitleWidth + 4
        }
        let threshold: Double = (!embedded && hasVisibleMetadata) ? 4.0 : 10.0
        return TaskTitleTruncation.isTruncated(state.title, threshold: threshold)
    }

    private var shouldShowTitleBubble: Bool {
        !editing && !pickingDay && !pickingTime && !isCommandPressed
            && (isTitleTextHovered || isTitleBubbleHovered) && !isNoteHovered && !isNoteBubbleHovered && isTitleTruncated
    }

    private var shouldShowNoteBubble: Bool {
        !editing && !pickingDay && !pickingTime && !isCommandPressed
            && (isNoteHovered || isNoteBubbleHovered) && displayNoteText != nil
    }

    private func selectImmediately(_ modifiers: TaskSelectionModifiers = []) {
        DaybookHaptics.tap()
        chrome.revealRow(reduceMotion: reduceMotion)
        dispatch(.select(modifiers))
    }

    private func selection(shift: Bool, command: Bool) -> TaskSelectionModifiers {
        var modifiers = TaskSelectionModifiers()
        if shift { modifiers.insert(.shift) }
        if command { modifiers.insert(.command) }
        return modifiers
    }

    private var selectableContent: some View {
        HStack(alignment: .center, spacing: 5) {
            titleContent
                .layoutPriority(1)
                .overlay(
                    BoardRowPointerRegion(
                        id: state.id,
                        plainDoubleClick: true,
                        dragPayload: state.dragPayload,
                        onSelect: {
                            selectImmediately(selection(shift: $0, command: $1))
                            if !$0 && !$1 { copyTitleInline() }
                        },
                        onDoubleClick: beginEdit,
                        onHover: { hovering in
                            chrome.isTitlePointerInside = hovering
                            chrome.handleTitleHover(hovering, reduceMotion: reduceMotion)
                        }
                    )
                    .padding(.top, -6)
                    .padding(.bottom, isSubtasksExpanded && !state.subtasks.isEmpty ? 0 : -6)
                    .accessibilityHidden(true)
                )
                .overlay(alignment: growsUpward ? .bottomLeading : .topLeading) {
                    titleBubbleOverlay
                }

            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 20)
                .contentShape(Rectangle())
                .overlay(
                    BoardRowPointerRegion(
                        id: state.id,
                        plainDoubleClick: true,
                        dragPayload: state.dragPayload,
                        onSelect: { selectImmediately(selection(shift: $0, command: $1)) },
                        onDoubleClick: beginEdit
                    )
                    .padding(.top, -6)
                    .padding(.bottom, isSubtasksExpanded && !state.subtasks.isEmpty ? 0 : -6)
                    .accessibilityHidden(true)
                )

            if displayNoteText != nil {
                noteIndicator
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(TodoDragIfNeeded(payload: state.dragPayload))
        .modifier(BoardReorderDrop(targetID: state.id))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(state.isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { selectImmediately() }
        .accessibilityAction(named: Text("row.edit"), beginEdit)
    }

    private var residentMark: some View {
        Image(systemName: "repeat")
            .font(DaybookType.badge.weight(.bold))
            .foregroundStyle(DaybookPalette.accent.base)
            .accessibilityLabel("row.resident")
            .help("row.resident")
    }

    @ViewBuilder
    private var noteBubbleOverlay: some View {
        if shouldShowNoteBubble, let noteText = displayNoteText {
            let arrowPadding = max(8, min(194, 8 - bubbleShiftX))
            let transformAnchor = UnitPoint(
                x: max(0.06, min(0.94, (arrowPadding + 3.5) / 210.0)),
                y: growsUpward ? 1.0 : 0.0
            )
            TaskNoteBubble(
                note: noteText,
                growsUpward: growsUpward,
                bubbleShiftX: bubbleShiftX,
                isExternallyCopied: hasNoteCopied,
                onCopy: { copyNoteInline() },
                onHover: { hovering in
                    isNoteBubbleHovered = hovering
                    if !hovering && !isNoteHovered {
                        withAnimation(DaybookMotion.interactive(reduceMotion)) {
                            isNoteHovered = false
                        }
                    }
                }
            )
            .reportingCopyResult { copyNoteInline() }
            .offset(x: -2.5 + bubbleShiftX, y: growsUpward ? -18 : 16)
            .transition(.asymmetric(
                insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: transformAnchor)),
                removal: .opacity
            ))
        }
    }

    private var notePlacementReader: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { updateBubblePlacement(proxy) }
                .onChange(of: proxy.frame(in: .global).minY) { _, _ in updateBubblePlacement(proxy) }
                .onChange(of: proxy.frame(in: .global).minX) { _, _ in updateBubblePlacement(proxy) }
        }
    }

    private var noteIndicator: some View {
        let iconColor = hasNoteCopied
            ? DaybookPalette.accent.base
            : (isNoteHovered ? DaybookPalette.accent.base : DaybookPalette.text.secondary.opacity(0.65)) // token-exempt: 65% 次要色没有对应令牌
        let fillColor = hasNoteCopied
            ? DaybookPalette.accent.base.opacity(0.16) // token-exempt: 16% 没有对应令牌
            : (isNoteHovered ? DaybookPalette.accent.fill : DaybookPalette.text.primary.opacity(0.04)) // token-exempt: 4% 没有对应令牌
        return Image(systemName: "text.alignleft")
            .font(DaybookType.micro.weight(.medium))
            .foregroundStyle(iconColor) // token-exempt: 65% 次要色没有对应令牌
            .frame(width: 11, height: 11)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: DaybookRadius.xxs, style: .continuous)
                    .fill(fillColor) // token-exempt: 16% 与 4% 没有对应令牌
            )
            .background(notePlacementReader)
            .contentShape(Rectangle())
            .onHover { chrome.handleNoteHover($0, reduceMotion: reduceMotion) }
            .onTapGesture {
                if copy(.notes) {
                    withAnimation(DaybookMotion.interactive(reduceMotion)) {
                        hasNoteCopied = true
                    }
                }
            }
            .overlay(alignment: growsUpward ? .bottomLeading : .topLeading) {
                noteBubbleOverlay
            }
    }

    private func updateVerticalPlacement(_ proxy: GeometryProxy) {
        let frame = proxy.frame(in: .global)
        let newGrowsUpward = frame.minY > 260
        if growsUpward != newGrowsUpward {
            growsUpward = newGrowsUpward
        }
        if rowMaxX != frame.maxX {
            rowMaxX = frame.maxX
        }
    }

    private func updateBubblePlacement(_ proxy: GeometryProxy) {
        let placement = bubblePlacement(proxy)
        if growsUpward != placement.growsUpward {
            growsUpward = placement.growsUpward
        }
        if bubbleShiftX != placement.bubbleShiftX {
            bubbleShiftX = placement.bubbleShiftX
        }
    }

    private func bubblePlacement(_ proxy: GeometryProxy) -> (growsUpward: Bool, bubbleShiftX: CGFloat) {
        let frame = proxy.frame(in: .global)
        return RowBubblePlacement.calculate(
            globalPoint: CGPoint(x: frame.minX, y: frame.minY),
            wideHost: embedded,
            hostMaxX: rowMaxX > 0 ? (rowMaxX - 8) : nil
        )
    }

    private func resetTitleTracking() {
        chrome.isTitlePointerInside = false
        chrome.resetTitleHover()
    }

    private var titleBubbleWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: DaybookType.subtitleSize, weight: .medium)
        let textWidth = ceil((state.title as NSString).size(withAttributes: [.font: font]).width)
        return min(260, max(140, textWidth + 38))
    }

    @ViewBuilder
    private var titleBubbleOverlay: some View {
        if shouldShowTitleBubble {
            TaskTitleBubble(
                title: state.title,
                growsUpward: growsUpward,
                isExternallyCopied: hasCopied,
                onCopy: { copyTitleInline() },
                onHover: { hovering in
                    isTitleBubbleHovered = hovering
                    if !hovering && !chrome.isTitlePointerInside {
                        chrome.handleTitleHover(false, reduceMotion: reduceMotion)
                    }
                }
            )
            .reportingCopyResult { copyTitleInline() }
            .observingWindowHover(onInvalidate: resetTitleTracking)
            .frame(width: titleBubbleWidth, alignment: .leading)
            .fixedSize()
            .offset(y: growsUpward ? -22 : 22)
            .transition(.asymmetric(
                insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: growsUpward ? .bottomLeading : .topLeading)),
                removal: .opacity
            ))
        }
    }

    private var textTruncation: Text.TruncationMode {
        AppPreferences.shared.contentTruncation.textTruncation
    }

    private var titleContent: some View {
        HStack(spacing: 5) {
            if state.isResident {
                residentMark
            }
            ModernTaskTitle(text: state.title, isDone: state.isDone, isHighlighted: hasCopied)
                .lineLimit(1)
                .truncationMode(textTruncation)
                .frame(minWidth: 28)
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { renderedTitleWidth = proxy.size.width }
                            .onChange(of: proxy.size.width) { _, width in renderedTitleWidth = width }
                    }
                )
        }
        .layoutPriority(1)
        .contentShape(Rectangle())
    }
}
