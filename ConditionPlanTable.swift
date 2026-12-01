import AppKit
import SwiftUI

struct ConditionPlanTable: View {
    let columns: [String]
    @Binding var rows: [[String: String]]

    private struct Cell: Hashable {
        let row: Int
        let column: Int
    }

    private struct Selection {
        let anchor: Cell
        let end: Cell

        var rows: ClosedRange<Int> { min(anchor.row, end.row)...max(anchor.row, end.row) }
        var columns: ClosedRange<Int> { min(anchor.column, end.column)...max(anchor.column, end.column) }

        func contains(_ cell: Cell) -> Bool {
            rows.contains(cell.row) && columns.contains(cell.column)
        }
    }

    @FocusState private var gridFocused: Bool
    @State private var selection: Selection?
    @State private var requestedEditor: Cell?
    @State private var clipboardMessage = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Copy Cells", action: copy).disabled(selection == nil)
                Button("Paste Cells", action: paste).disabled(selection == nil)
                Text("Click to edit. Tab moves across cells. Shift-click selects a range.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    grid
                        .focusable(interactions: .edit)
                        .focused($gridFocused)
                        .focusEffectDisabled()
                        .onKeyPress(phases: .down, action: keyPress)
                        .padding(1)
                }
                .onChange(of: selection?.end) { _, cell in
                    if let cell { scroll.scrollTo(cell) }
                }
            }
            if !clipboardMessage.isEmpty {
                Text(clipboardMessage).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var grid: some View {
        Grid(horizontalSpacing: 1, verticalSpacing: 1) {
            GridRow {
                header("#", width: 32)
                ForEach(columns, id: \.self) { header($0, width: 140) }
            }
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    Text("\(row + 1)").monospacedDigit().font(.caption)
                        .frame(width: 32, height: 28)
                        .foregroundStyle(.secondary)
                        .background(.quaternary.opacity(0.4))
                    ForEach(columns.indices, id: \.self) { column in
                        let cell = Cell(row: row, column: column)
                        valueCell(cell).id(cell)
                    }
                }
            }
        }
        .background(Color.secondary.opacity(0.24))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Condition plan table")
    }

    private func header(_ label: String, width: CGFloat) -> some View {
        Text(label).font(.caption.weight(.semibold))
            .padding(.horizontal, ConditionCellEditor.horizontalInset)
            .frame(width: width, height: 38, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
    }

    private func valueCell(_ cell: Cell) -> some View {
        let column = columns[cell.column]
        let selected = selection?.contains(cell) == true
        return ConditionCellEditor(
            label: "\(column), row \(cell.row + 1)",
            value: Binding(
                get: { rows.indices.contains(cell.row) ? rows[cell.row][column, default: ""] : "" },
                set: { if rows.indices.contains(cell.row) { rows[cell.row][column] = $0 } }),
            focusRequested: requestedEditor == cell,
            onFocus: {
                setSelection(cell)
                requestedEditor = nil
            },
            onExtend: { select(cell, extend: true) },
            onMove: { moveEditor(from: cell, by: $0) },
            onFinish: finishEditing,
            onPasteBlock: pasteFromEditor
        )
        .frame(width: 140, height: 28)
        .background(selected ? Color.accentColor.opacity(0.18) : Color(nsColor: .textBackgroundColor))
        .overlay {
            if selection?.end == cell {
                Rectangle().strokeBorder(Color.accentColor)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private func setSelection(_ cell: Cell, extend: Bool = false) {
        selection = Selection(anchor: extend ? selection?.anchor ?? cell : cell, end: cell)
        clipboardMessage = ""
    }

    private func select(_ cell: Cell, extend: Bool = false) {
        setSelection(cell, extend: extend)
        finishEditing()
    }

    private func edit(_ cell: Cell) {
        setSelection(cell)
        requestedEditor = cell
    }

    private func finishEditing() {
        requestedEditor = nil
        gridFocused = true
    }

    private func moveEditor(from cell: Cell, by move: ConditionCellEditor.Move) -> Bool {
        let index = cell.row * columns.count + cell.column + (move == .next ? 1 : -1)
        guard index >= 0, index < rows.count * columns.count else { return false }
        edit(Cell(row: index / columns.count, column: index % columns.count))
        return true
    }

    private func keyPress(_ press: KeyPress) -> KeyPress.Result {
        guard gridFocused, let selection else { return .ignored }
        if press.modifiers.contains(.command) {
            switch press.characters.lowercased() {
            case "c": copy(); return .handled
            case "v": paste(); return .handled
            default: return .ignored
            }
        }
        let cell = selection.end
        let move: (row: Int, column: Int)
        switch press.key {
        case .return:
            edit(cell)
            return .handled
        case .upArrow: move = (-1, 0)
        case .downArrow: move = (1, 0)
        case .leftArrow: move = (0, -1)
        case .rightArrow: move = (0, 1)
        default: return .ignored
        }
        let next = Cell(row: cell.row + move.row, column: cell.column + move.column)
        if rows.indices.contains(next.row), columns.indices.contains(next.column) {
            select(next, extend: press.modifiers.contains(.shift))
        }
        return .handled
    }

    private func copy() {
        guard let selection else { return }
        let block = selection.rows.map { row in
            selection.columns.map { rows[row][columns[$0], default: ""] }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ConditionPlanClipboard.encode(block), forType: .string)
        clipboardMessage = ""
        finishEditing()
    }

    private func paste() {
        guard let text = NSPasteboard.general.string(forType: .string) else {
            clipboardMessage = "The clipboard has no text to paste."
            return
        }
        paste(ConditionPlanClipboard.decode(text))
    }

    private func pasteFromEditor() -> Bool {
        guard let text = NSPasteboard.general.string(forType: .string) else { return false }
        let block = ConditionPlanClipboard.decode(text)
        guard block.count > 1 || (block.first?.count ?? 0) > 1 else { return false }
        paste(block)
        return true
    }

    private func paste(_ values: [[String]]) {
        guard let selection else { return }
        var block = values
        if block.count == 1, let row = block.first, row.count == 1 {
            block = Array(repeating: Array(repeating: row[0], count: selection.columns.count),
                          count: selection.rows.count)
        }
        let first = Cell(row: selection.rows.lowerBound, column: selection.columns.lowerBound)
        let width = block.map(\.count).max() ?? 0
        guard first.column + width <= columns.count else {
            clipboardMessage = "The copied cells extend past the last column. Choose a cell farther left."
            return
        }
        var updated = rows
        let needed = first.row + block.count
        if needed > updated.count {
            updated.append(contentsOf: Array(repeating: [:], count: needed - updated.count))
        }
        for (rowOffset, values) in block.enumerated() {
            for (columnOffset, value) in values.enumerated() {
                updated[first.row + rowOffset][columns[first.column + columnOffset]] = value
            }
        }
        rows = updated
        self.selection = Selection(anchor: first, end: Cell(row: needed - 1, column: first.column + width - 1))
        clipboardMessage = ""
        finishEditing()
    }
}

private struct ConditionCellEditor: NSViewRepresentable {
    enum Move { case next, previous }

    static let horizontalInset: CGFloat = 6

    let label: String
    @Binding var value: String
    let focusRequested: Bool
    let onFocus: () -> Void
    let onExtend: () -> Void
    let onMove: (Move) -> Bool
    let onFinish: () -> Void
    let onPasteBlock: () -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> CellView {
        let view = CellView()
        let field = view.field
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        field.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ view: CellView, context: Context) {
        let field = view.field
        let coordinator = context.coordinator
        let shouldFocus = focusRequested && !coordinator.content.focusRequested
        coordinator.content = self
        field.isEnabled = context.environment.isEnabled
        if let editor = field.currentEditor() as? NSTextView {
            // Clipboard changes may replace this cell while its field editor still has focus.
            if editor.string != value && !editor.hasMarkedText() { editor.string = value }
        } else if field.stringValue != value {
            field.stringValue = value
        }
        field.setAccessibilityLabel(label)
        field.toolTip = value.isEmpty ? nil : value
        if shouldFocus {
            DispatchQueue.main.async { [weak field, weak coordinator] in
                guard let field, let coordinator, coordinator.content.focusRequested,
                      field.window != nil, field.isEnabled else { return }
                field.selectText(nil)
                coordinator.content.onFocus()
            }
        }
    }

    final class CellView: NSView {
        let field = Field()

        override init(frame: NSRect) {
            super.init(frame: frame)
            field.translatesAutoresizingMaskIntoConstraints = false
            addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ConditionCellEditor.horizontalInset),
                field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ConditionCellEditor.horizontalInset),
                field.topAnchor.constraint(equalTo: topAnchor),
                field.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            return hit === self ? field : hit
        }
    }

    final class Field: NSTextField {
        weak var coordinator: Coordinator?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            if event.modifierFlags.contains(.shift) {
                coordinator?.content.onExtend()
            } else {
                coordinator?.content.onFocus()
                let point = convert(event.locationInWindow, from: nil)
                if !bounds.contains(point) {
                    selectText(nil)
                    let offset = point.x < bounds.minX ? 0 : (stringValue as NSString).length
                    currentEditor()?.selectedRange = NSRange(location: offset, length: 0)
                    return
                }
                super.mouseDown(with: event)
            }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if currentEditor() != nil, event.modifierFlags.contains(.command),
               event.charactersIgnoringModifiers?.lowercased() == "v",
               coordinator?.content.onPasteBlock() == true {
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var content: ConditionCellEditor

        init(_ content: ConditionCellEditor) { self.content = content }

        func controlTextDidBeginEditing(_ notification: Notification) { content.onFocus() }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            content.value = field.currentEditor()?.string ?? field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertTab(_:)):
                return content.onMove(.next)
            case #selector(NSResponder.insertBacktab(_:)):
                return content.onMove(.previous)
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)):
                content.onFinish()
                return true
            default:
                return false
            }
        }
    }
}

enum ConditionPlanClipboard {
    static func encode(_ rows: [[String]]) -> String {
        rows.map { row in
            row.map { value in
                guard value.isEmpty || value.contains(where: { $0 == "\"" || $0 == "\t" || $0.isNewline })
                else { return value }
                return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    static func decode(_ text: String) -> [[String]] {
        var input = text[...]
        var rows: [[String]] = []
        var row: [String] = []
        var value = ""
        var quoted = false
        var endedWithNewline = false

        while let character = input.popFirst() {
            endedWithNewline = false
            if quoted {
                if character == "\"" {
                    if input.first == "\"" {
                        value.append(character)
                        input.removeFirst()
                    } else {
                        quoted = false
                    }
                } else {
                    value.append(character)
                }
            } else if character == "\"", value.isEmpty {
                quoted = true
            } else if character == "\t" {
                row.append(value)
                value = ""
            } else if character.isNewline {
                rows.append(row + [value])
                row = []
                value = ""
                endedWithNewline = true
            } else {
                value.append(character)
            }
        }
        if quoted { return [[text]] }
        if !endedWithNewline { rows.append(row + [value]) }
        return rows
    }
}
