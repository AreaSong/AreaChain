import AppKit
import SwiftUI

/// 支持按键等效拦截（如 ⌘↩）的 AppKit 文本框
final class DaybookAppKitTextField: NSTextField {
    var onCommandReturn: (() -> Void)?
    var commandChord: ShortcutChord?
    var onWindowAttached: (() -> Void)?
    var commandFocusMount: UUID?
    var focusForCommand: (() -> Bool)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if commandFocusMount != nil { commandFocusMount = UUID() }
        if window != nil { onWindowAttached?() }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // 只比较动作修饰键，不让 Caps Lock 阻断 ⌘Return。
        if ShortcutChordMatching.accepts(event, chord: commandChord) {
            if let editor = currentEditor() as? NSTextView,
               window?.firstResponder === editor {
                guard !DaybookTextEditing.isProtected(editor) else { return true }
                onCommandReturn?()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// AppKit 单行输入，避开 SwiftUI TextField 在 NSPopover 里错位的系统附件按钮。
struct DaybookTextField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var fontSize: CGFloat = DaybookType.bodySize
    var fontWeight: NSFont.Weight = .regular
    var focus: Binding<Bool>
    var autocomplete: SyntaxAutocompleteState? = nil
    var availableTags: [String] = []
    var highlightsSyntax: Bool = false
    var onSubmit: () -> Void
    var onCommandReturn: (() -> Void)? = nil
    var commandChord: ShortcutChord? = nil
    var onCommitAutocomplete: ((SyntaxCandidate) -> Void)? = nil
    var allowsShiftNewline: Bool = true
    var newlinePolicy: DaybookNewlinePolicy = .capture
    var onEscape: (() -> Void)? = nil
    var onMoveDown: (() -> Bool)? = nil
    var unifiedSearch: UnifiedSearchInputState? = nil
    var searchBuffer: UnifiedSearchBuffer? = nil
    var searchConfiguration: UnifiedSearchInputConfiguration? = nil
    var commandSelectionStamp: (() -> UUID)? = nil
    var onNativeMount: ((DaybookAppKitTextField) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    private var nativeFont: NSFont {
        // 常规字体沿用既有入口；只在显式指定其他字重时切换字体构造方式。
        fontWeight == .regular
            ? .systemFont(ofSize: fontSize)
            : .systemFont(ofSize: fontSize, weight: fontWeight)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = DaybookAppKitTextField(string: "")
        if unifiedSearch != nil {
            let cell = UnifiedSearchFieldCell(textCell: "")
            cell.searchEditor.onBegin = { [weak field, weak coordinator = context.coordinator] editor in
                guard let field else { return }
                coordinator?.beginEditing(field, editor: editor)
            }
            field.cell = cell
            field.isEditable = true
            field.isSelectable = true
        } else {
            field.cell = DaybookTextFieldCell(textCell: "")
            field.isEditable = true
            field.isSelectable = true
        }
        field.placeholderString = placeholder
        field.font = nativeFont
        field.textColor = NSColor(DaybookPalette.text.primary)
        field.drawsBackground = false
        field.backgroundColor = .clear
        field.isBordered = false
        field.isBezeled = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        if let cell = field.cell as? NSTextFieldCell {
            cell.wraps = false
            cell.isScrollable = true
            cell.usesSingleLineMode = !allowsShiftNewline && newlinePolicy != .verbatim
            (cell as? DaybookTextFieldCell)?.preservesNewlines = newlinePolicy == .verbatim
        }
        field.setContentHuggingPriority(.defaultHigh, for: .vertical)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        if onNativeMount != nil {
            field.commandFocusMount = UUID()
            field.focusForCommand = { [weak field, weak coordinator = context.coordinator] in
                guard let field else { return false }
                return coordinator?.focusForCommand(in: field) == true
            }
        }
        field.onWindowAttached = { [weak field, weak coordinator = context.coordinator] in
            guard let field else { return }
            coordinator?.parent.onNativeMount?(field)
            coordinator?.requestFocus(in: field)
        }
        if highlightsSyntax && !text.isEmpty {
            field.attributedStringValue = SyntaxHighlighter.attributedString(for: text, font: nativeFont)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        unifiedSearch?.configure(searchConfiguration)
        context.coordinator.configureRestoration(in: field)
        if let field = field as? DaybookAppKitTextField {
            field.commandChord = commandChord
            if field.window != nil { onNativeMount?(field) }
        }
        (field as? DaybookAppKitTextField)?.onCommandReturn = { [weak field] in
            guard let field else { return }
            if let search = context.coordinator.parent.unifiedSearch { search.submit(); return }
            context.coordinator.commandReturn(in: field)
        }
        if let unifiedSearch, let searchBuffer { unifiedSearch.synchronize(searchBuffer, field: field) }
        else { Self.synchronizeText(text, in: field, highlightsSyntax: highlightsSyntax, font: nativeFont) }
        if let autocomplete = context.coordinator.parent.autocomplete,
           (field.currentEditor() as? NSTextView).map(DaybookTextEditing.isProtected) != true {
            if autocomplete.inputText != text || autocomplete.availableTags != context.coordinator.parent.availableTags {
                let cursor = (field.currentEditor() as? NSTextView)?.selectedRange().location ?? (text as NSString).length
                autocomplete.update(text: text, cursorLocation: cursor, availableTags: context.coordinator.parent.availableTags)
            }
        }
        if let cell = field.cell as? NSTextFieldCell {
            cell.usesSingleLineMode = !allowsShiftNewline && newlinePolicy != .verbatim
            (cell as? DaybookTextFieldCell)?.preservesNewlines = newlinePolicy == .verbatim
        }
        (field.currentEditor() as? DaybookFieldEditor)?.usesSingleLineInput = !allowsShiftNewline && newlinePolicy != .verbatim
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
        field.font = nativeFont
        field.textColor = NSColor(DaybookPalette.text.primary)
        context.coordinator.requestFocus(in: field)
    }

    /// 同步外部草稿更新，但不打断中文输入法的组合文本。
    static func synchronizeText(_ text: String, in field: NSTextField, highlightsSyntax: Bool = false, font: NSFont? = nil) {
        let editor = field.currentEditor() as? NSTextView
        let current = editor?.string ?? field.stringValue
        guard current != text, editor.map(DaybookTextEditing.isProtected) != true else { return }
        let length = (text as NSString).length
        let delta = length - (current as NSString).length
        let cursor = min(length, max(0, (editor?.selectedRange().location ?? 0) + delta))
        if highlightsSyntax, let font {
            field.attributedStringValue = SyntaxHighlighter.attributedString(for: text, font: font)
            if let editor, let storage = editor.textStorage {
                SyntaxHighlighter.applyHighlighting(to: storage, font: font)
            } else {
                field.stringValue = text
            }
        } else {
            field.stringValue = text
            editor?.string = text
        }
        editor?.setSelectedRange(NSRange(location: cursor, length: 0))
    }

    static func sanitizeSingleLineText(_ input: String) -> String {
        guard input.contains("\n") else { return input }
        let lines = input.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count > 1 else {
            return input.replacingOccurrences(of: "\n", with: " ")
        }
        let first = lines[0]
        let rest = lines.dropFirst().joined(separator: " ")
        if first.contains("//") || first.contains("／／") {
            return "\(first) \(rest)"
        } else {
            return "\(first) // \(rest)"
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: DaybookTextField
        private weak var observedEditor: NSTextView?
        private var lastSelection = NSRange(location: 0, length: 0)
        private var commandSelection: (text: String, range: NSRange, stamp: UUID)?

        init(_ parent: DaybookTextField) {
            self.parent = parent
        }

        func requestFocus(in field: NSTextField) {
            guard parent.focus.wrappedValue, field.window != nil, field.currentEditor() == nil else { return }
            // 首次更新可能早于挂载；窗口就绪后重试，并尊重最新的焦点请求。
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, let field, self.parent.focus.wrappedValue,
                      field.currentEditor() == nil, let window = field.window else { return }
                window.makeFirstResponder(field)
            }
        }

        func configureRestoration(in field: NSTextField) {
            parent.autocomplete?.restoreEditing = { [weak self, weak field] in
                guard let self, let field, let window = field.window else { return }
                self.parent.focus.wrappedValue = true
                guard field.currentEditor() == nil else { return }
                let selection = self.lastSelection
                window.makeFirstResponder(field)
                if let editor = field.currentEditor() as? NSTextView {
                    let length = (editor.string as NSString).length
                    let start = min(selection.location, length)
                    editor.setSelectedRange(NSRange(location: start, length: min(selection.length, length - start)))
                }
            }
        }

        func focusForCommand(in field: NSTextField) -> Bool {
            guard let window = field.window else { return false }
            if let editor = field.currentEditor(), window.firstResponder === editor { return true }
            guard window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView,
                  window.firstResponder === editor else { return false }
            if let saved = commandSelection, saved.stamp == parent.commandSelectionStamp?(),
               editor.string.utf8.elementsEqual(saved.text.utf8) {
                editor.setSelectedRange(saved.range)
            }
            return true
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @objc func submitted(_ sender: Any? = nil) {
            if let event = NSApp.currentEvent, parent.acceptsCommand(event), let extra = parent.onCommandReturn {
                extra()
            } else {
                parent.onSubmit()
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else {
                parent.text = ""
                return
            }
            if let search = parent.unifiedSearch, let editor = field.currentEditor() as? NSTextView {
                search.changed(editor)
                return
            }
            let editor = field.currentEditor() as? NSTextView
            observeText(editor?.string ?? field.stringValue, editor: editor)
        }

        @objc private func editorDidChangeSelection(_ notification: Notification) {
            if let search = parent.unifiedSearch { search.refresh(); return }
            guard let autocomplete = parent.autocomplete,
                  let textView = notification.object as? NSTextView else { return }
            if textView.window?.firstResponder === textView { lastSelection = textView.selectedRange() }
            guard !DaybookTextEditing.isProtected(textView) else { autocomplete.dismissSuggestionsOnly(); return }
            let cursor = textView.selectedRange().location
            autocomplete.update(text: textView.string, cursorLocation: cursor, availableTags: parent.availableTags)
        }

        @objc private func editorDidChangeText(_ notification: Notification) {
            if let search = parent.unifiedSearch, let editor = notification.object as? NSTextView {
                search.changed(editor)
                return
            }
            guard let textView = notification.object as? NSTextView else { return }
            observeText(textView.string, editor: textView)
        }

        private func observeText(_ value: String, editor: NSTextView?) {
            // 原生导入的撤销会通知多行中间态；只观察，绝不改变原撤销记录的替换长度。
            parent.text = value
            guard editor.map(DaybookTextEditing.isProtected) != true else {
                parent.autocomplete?.dismissSuggestionsOnly()
                return
            }
            if parent.highlightsSyntax, let storage = editor?.textStorage {
                SyntaxHighlighter.applyHighlighting(to: storage, font: parent.nativeFont)
            }
            let cursor = editor?.selectedRange().location ?? (value as NSString).length
            parent.autocomplete?.update(text: value, cursorLocation: cursor, availableTags: parent.availableTags)
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField, let editor = field.currentEditor() as? NSTextView else { return }
            beginEditing(field, editor: editor)
        }

        func beginEditing(_ field: NSTextField, editor: NSTextView) {
            parent.focus.wrappedValue = true
            parent.autocomplete?.editor = editor
            parent.unifiedSearch?.begin(field, editor: editor)

            if parent.highlightsSyntax, let storage = editor.textStorage, !DaybookTextEditing.isProtected(editor) {
                SyntaxHighlighter.applyHighlighting(to: storage, font: parent.nativeFont)
            }

            if let autocomplete = parent.autocomplete {
                let cursor = editor.selectedRange().location
                autocomplete.update(text: editor.string, cursorLocation: cursor, availableTags: parent.availableTags)
            }

            // 注意：不能将 editor.delegate 设为 self！
            // NSTextField 内部强依赖自身作为 fieldEditor 的 delegate 来同步状态与派发通知。
            // 若覆盖 delegate，NSTextField 将不会向此 Coordinator 转发 controlTextDidChange 与 doCommandBy。
            if observedEditor !== editor {
                if let old = observedEditor {
                    NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification, object: old)
                    NotificationCenter.default.removeObserver(self, name: NSText.didChangeNotification, object: old)
                }
                observedEditor = editor
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(editorDidChangeSelection(_:)),
                    name: NSTextView.didChangeSelectionNotification,
                    object: editor
                )
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(editorDidChangeText(_:)),
                    name: NSText.didChangeNotification,
                    object: editor
                )
            }

            editor.allowsUndo = true
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            if #available(macOS 15.1, *) {
                editor.writingToolsBehavior = .none
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.focus.wrappedValue = false
            parent.unifiedSearch?.end()
            parent.autocomplete?.dismiss()
            parent.autocomplete?.editor = nil
            if parent.highlightsSyntax, observedEditor.map(DaybookTextEditing.isProtected) != true {
                (obj.object as? NSTextField)?.attributedStringValue = SyntaxHighlighter.attributedString(for: parent.text, font: parent.nativeFont)
            }
            if let editor = observedEditor {
                if let stamp = parent.commandSelectionStamp?() { commandSelection = (editor.string, editor.selectedRange(), stamp) }
                NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification, object: editor)
                NotificationCenter.default.removeObserver(self, name: NSText.didChangeNotification, object: editor)
                observedEditor = nil
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !DaybookTextEditing.isProtected(textView) else { return false }
            if let search = parent.unifiedSearch { return search.command(commandSelector, editor: textView) }
            if let autocomplete = parent.autocomplete, autocomplete.hasPresentation {
                if handleAutocompleteCommand(commandSelector, textView: textView, autocomplete: autocomplete) {
                    return true
                }
            }
            if commandSelector == #selector(NSResponder.moveDown(_:)), parent.onMoveDown?() == true {
                return true
            }
            if handleShiftNewline(commandSelector, textView: textView) { return true }
            if handleCommandReturn(commandSelector, textView: textView) { return true }
            if handleReturnSubmit(commandSelector, textView: textView) { return true }
            if handleEscapeAndDismiss(commandSelector, textView: textView) { return true }
            return false
        }

        private func handleAutocompleteCommand(_ selector: Selector, textView: NSTextView, autocomplete: SyntaxAutocompleteState) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                if autocomplete.showsAttributes {
                    autocomplete.dismiss()
                    return true
                }
                if autocomplete.isActive && !autocomplete.candidates.isEmpty {
                    autocomplete.dismissSuggestionsOnly()
                    return true
                }
                if autocomplete.showsPreview {
                    autocomplete.dismissPreview()
                    return true
                }
                autocomplete.dismiss()
                return true
            }
            guard autocomplete.isActive else { return false }
            if selector == #selector(NSResponder.moveUp(_:)) {
                autocomplete.selectPrevious()
                return true
            }
            if selector == #selector(NSResponder.moveDown(_:)) {
                guard !autocomplete.candidates.isEmpty else { return false }
                autocomplete.selectNext()
                return true
            }
            if selector == #selector(NSResponder.insertTab(_:)) || selector == #selector(NSResponder.insertNewline(_:)) {
                guard let candidate = autocomplete.selectedCandidate(), autocomplete.commit(candidate, in: textView) else {
                    return false
                }
                parent.text = textView.string
                parent.onCommitAutocomplete?(candidate)
                return true
            }
            return false
        }

        private func handleShiftNewline(_ selector: Selector, textView: NSTextView) -> Bool {
            let isShiftNewline = selector == #selector(NSResponder.insertNewline(_:)) && NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            guard selector == #selector(NSResponder.insertLineBreak(_:)) || isShiftNewline else { return false }
            if parent.allowsShiftNewline {
                textView.insertNewlineIgnoringFieldEditor(nil)
            }
            return true
        }

        private func handleCommandReturn(_ selector: Selector, textView: NSTextView) -> Bool {
            guard selector == Selector(("noop:")) else { return false }
            let event = NSApp.currentEvent
            guard let event, parent.acceptsCommand(event),
                  parent.onCommandReturn != nil || parent.newlinePolicy == .searchWhitespace else { return false }
            guard prepareSubmission(editor: textView) else { return true }
            if let extra = parent.onCommandReturn {
                parent.autocomplete?.dismiss()
                extra()
            }
            return true
        }

        private func handleReturnSubmit(_ selector: Selector, textView: NSTextView) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else { return false }
            guard prepareSubmission(editor: textView) else { return true }
            submitted()
            return true
        }

        private func handleEscapeAndDismiss(_ selector: Selector, textView: NSTextView) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                if let onEscape = parent.onEscape {
                    onEscape()
                    return true
                }
                textView.window?.makeFirstResponder(nil)
                parent.focus.wrappedValue = false
                return true
            }
            if selector == #selector(NSResponder.moveDown(_:)), textView.string.isEmpty {
                textView.window?.makeFirstResponder(nil)
                parent.focus.wrappedValue = false
                return true
            }
            return false
        }
    }
}

extension DaybookTextField {
    /// 兼容现有 SwiftUI 焦点调用；原生搜索可直接绑定自己的焦点状态，避免结果区切换重置输入。
    init(
        text: Binding<String>, placeholder: String, fontSize: CGFloat = DaybookType.bodySize,
        fontWeight: NSFont.Weight = .regular,
        focus: FocusState<Bool>.Binding, autocomplete: SyntaxAutocompleteState? = nil,
        availableTags: [String] = [], highlightsSyntax: Bool = false, onSubmit: @escaping () -> Void,
        onCommandReturn: (() -> Void)? = nil, commandChord: ShortcutChord? = nil,
        onCommitAutocomplete: ((SyntaxCandidate) -> Void)? = nil,
        allowsShiftNewline: Bool = true, newlinePolicy: DaybookNewlinePolicy = .capture,
        onEscape: (() -> Void)? = nil, onMoveDown: (() -> Bool)? = nil
    ) {
        self.init(
            text: text, placeholder: placeholder, fontSize: fontSize, fontWeight: fontWeight,
            focus: Binding(get: { focus.wrappedValue }, set: { focus.wrappedValue = $0 }),
            autocomplete: autocomplete, availableTags: availableTags, highlightsSyntax: highlightsSyntax, onSubmit: onSubmit,
            onCommandReturn: onCommandReturn, commandChord: commandChord, onCommitAutocomplete: onCommitAutocomplete,
            allowsShiftNewline: allowsShiftNewline, newlinePolicy: newlinePolicy, onEscape: onEscape, onMoveDown: onMoveDown
        )
    }
}

extension DaybookTextField {
    func acceptsCommand(_ event: NSEvent) -> Bool {
        ShortcutChordMatching.accepts(event, chord: commandChord)
    }
}
