import AppKit
import SwiftUI

struct LibraryTableGroup: Decodable, Identifiable {
    let id: String
    let table: LibraryTableData
}

struct LibraryColumnEditor: Decodable {
    enum Kind: String, Decodable {
        case choice, date, integer, number, formula
    }

    let kind: Kind
    let choices: [String]?
    let allowOther: Bool?
    let markers: [String]?

    var hasPicker: Bool { kind == .choice || kind == .date }
}

struct LibraryTableData: Decodable {
    struct Row: Decodable, Equatable {
        let id: String
        let editable: Bool
        let cells: [String]
        let displayValues: [String: String]?
        let boldSequenceSuffix: String?
    }

    let columns: [String]
    let editors: [String: LibraryColumnEditor]
    let editableColumns: Set<String>
    let newRecordColumns: Set<String>
    let rows: [Row]
}

struct LibraryTable: NSViewRepresentable {
    struct Edit {
        let recordID: String
        let column: String
        let original: String
        let value: String
    }

    struct NewRow {
        let id = UUID().uuidString
        let idField: String
    }

    let columns: [String]
    let editors: [String: LibraryColumnEditor]
    let rows: [LibraryTableData.Row]
    let editableColumns: Set<String>
    let newRow: NewRow?
    let editing: Bool
    let changes: [String: [String: String]]
    @Binding var selection: String?
    let onEdit: ([Edit]) -> Void
    let onSelectRows: (Set<String>) -> Void
    let onPasteStatus: (String) -> Void

    private func cellValue(_ record: LibraryTableData.Row, _ column: String, original: String) -> String {
        if editing { return changes[record.id]?[column] ?? original }
        return record.displayValues?[column] ?? original
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = GridTable()
        table.grid = context.coordinator
        table.headerView = NSTableHeaderView()
        table.rowHeight = 25
        table.usesAlternatingRowBackgroundColors = true
        table.gridStyleMask = [.solidVerticalGridLineMask, .solidHorizontalGridLineMask]
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.allowsColumnReordering = false
        table.allowsColumnResizing = true
        table.setAccessibilityLabel("Library records")
        table.dataSource = context.coordinator
        table.delegate = context.coordinator

        let scroll = NSScrollView()
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        context.coordinator.update(table, content: self)
    }

    private final class GridTable: NSTableView {
        weak var grid: Coordinator?

        override func mouseDown(with event: NSEvent) {
            if grid?.selectCell(with: event, in: self, dragging: false) != true { super.mouseDown(with: event) }
        }

        override func mouseDragged(with event: NSEvent) {
            if grid?.selectCell(with: event, in: self, dragging: true) != true { super.mouseDragged(with: event) }
        }

        override func keyDown(with event: NSEvent) {
            if grid?.gridKey(event, in: self) != true { super.keyDown(with: event) }
        }

        @objc func copy(_ sender: Any?) { grid?.copyCells() }
        @objc func paste(_ sender: Any?) { grid?.pasteCells() }
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
        private struct Cell: Equatable {
            let row: Int
            let column: Int
        }

        private struct CellRange {
            let anchor: Cell
            let end: Cell
            var rows: ClosedRange<Int> { min(anchor.row, end.row)...max(anchor.row, end.row) }
            var columns: ClosedRange<Int> { min(anchor.column, end.column)...max(anchor.column, end.column) }
        }

        private static let fullSequenceColumn = "Sequence (5' to 3')"
        private static let annealingColumn = "Annealing Sequence"
        private static let cellFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        private static let textAttributes: [NSAttributedString.Key: Any] = {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            return [.font: cellFont, .paragraphStyle: paragraph]
        }()

        private weak var tableView: NSTableView?
        private var columns: [String] = []
        private var rows: [LibraryTableData.Row] = []
        private var rowHeights: [Int: CGFloat] = [:]
        private var changedPickerRows = IndexSet()
        private var content: LibraryTable?
        private var browseSelection: String?
        private var synchronizing = false
        private var datePopover: NSPopover?
        private var range: CellRange?

        func update(_ table: NSTableView, content: LibraryTable) {
            tableView = table
            let modeChanged = self.content?.editing != content.editing
            let showNewRow = content.newRow?.id != self.content?.newRow?.id
            let selectionChanged = browseSelection != content.selection
            browseSelection = content.selection
            let scroll = table.enclosingScrollView
            let origin = scroll?.contentView.bounds.origin
            let visibleRows = modeChanged ? table.rows(in: table.visibleRect) : NSRange(location: 0, length: 0)
            let topRow = visibleRows.length > 0 ? visibleRows.location : nil
            let topRowOffset = topRow.map { (origin?.y ?? 0) - table.rect(ofRow: $0).minY } ?? 0
            self.content = content
            synchronizing = true
            defer { synchronizing = false }

            let columnsChanged = columns != content.columns
            if columnsChanged {
                columns = content.columns
                for column in table.tableColumns { table.removeTableColumn(column) }
                for (index, name) in columns.enumerated() {
                    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
                    column.title = name
                    column.minWidth = 50
                    column.width = initialWidth(for: name)
                    table.addTableColumn(column)
                }
            }

            // Draft changes arrive while AppKit's field editor has focus.
            let rowsChanged = rows != content.rows
            if rowsChanged || modeChanged || columnsChanged {
                if range != nil {
                    range = nil
                    DispatchQueue.main.async { [weak self] in
                        if self?.range == nil { self?.content?.onSelectRows([]) }
                    }
                }
                table.selectionHighlightStyle = content.editing ? .none : .regular
                rows = content.rows
                rowHeights.removeAll(keepingCapacity: true)
                table.reloadData()
            } else if !changedPickerRows.isEmpty {
                for row in changedPickerRows { rowHeights[row] = nil }
                table.noteHeightOfRows(withIndexesChanged: changedPickerRows)
            }
            changedPickerRows.removeAll()
            if modeChanged, !columnsChanged, !rowsChanged, var origin, let scroll {
                if let topRow, rows.indices.contains(topRow) {
                    origin.y = table.rect(ofRow: topRow).minY + topRowOffset
                }
                scroll.contentView.scroll(to: origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }

            // The record displayed below the grid is independent of the active editor.
            guard !content.editing else {
                if showNewRow, let newRow = content.newRow { focusNewRow(newRow, in: table) }
                return
            }
            let selectedIndex = rows.firstIndex { $0.id == content.selection } ?? -1
            if table.selectedRow != selectedIndex {
                if selectedIndex >= 0 {
                    table.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
                    if selectionChanged || columnsChanged { table.scrollRowToVisible(selectedIndex) }
                } else {
                    table.deselectAll(nil)
                }
            }
        }

        private func focusNewRow(_ newRow: NewRow, in table: NSTableView) {
            guard let row = rows.firstIndex(where: { $0.id == newRow.id }),
                  let column = columns.firstIndex(of: newRow.idField) else { return }
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
            table.scrollColumnToVisible(column)
            DispatchQueue.main.async { [weak self, weak table] in
                guard let self, self.content?.newRow?.id == newRow.id, let table,
                      let cell = table.view(atColumn: column, row: row, makeIfNecessary: true) as? CellView,
                      let field = cell.textField, field.isEditable, field.currentEditor() == nil else { return }
                self.select(Cell(row: row, column: column), extend: false, in: table)
                field.selectText(nil)
            }
        }

        private func initialWidth(for name: String) -> CGFloat {
            switch name {
            case "Box", "Position", "Tm": return 65
            case "Date", "Date Ordered": return 140
            case "Notes", "Description", Self.fullSequenceColumn, "Benchling Name": return 260
            case "Overhang Sequence", Self.annealingColumn: return 165
            case "Name", "Plasmid Name", "Plasmid(s)", "Project Name": return 245
            default: return max(114, CGFloat(name.count) * 7 + 20)
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            if let height = rowHeights[row] { return height }
            guard rows.indices.contains(row) else { return tableView.rowHeight }
            let record = rows[row]
            var height = tableView.rowHeight
            for (column, original) in zip(tableView.tableColumns, record.cells) {
                let value = content?.cellValue(record, column.title, original: original) ?? original
                guard !value.isEmpty else { continue }
                let pickerWidth: CGFloat = content?.editing == true && record.editable
                    && content?.editors[column.title]?.hasPicker == true ? 20 : 0
                let availableWidth = max(1, column.width - tableView.intercellSpacing.width - 14 - pickerWidth)
                let size = CGSize(width: availableWidth, height: .greatestFiniteMagnitude)
                let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
                let bounds = Self.styledSequence(value, column: column.title, fullSequenceSuffix: record.boldSequenceSuffix)?
                    .boundingRect(with: size, options: options)
                    ?? (value as NSString).boundingRect(with: size, options: options, attributes: Self.textAttributes)
                height = max(height, ceil(bounds.height) + 10)
            }
            rowHeights[row] = height
            return height
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            guard !synchronizing, let table = notification.object as? NSTableView else { return }
            rowHeights.removeAll(keepingCapacity: true)
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: rows.indices))
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let content, let column = tableColumn, let index = Int(column.identifier.rawValue),
                  rows.indices.contains(row), columns.indices.contains(index),
                  rows[row].cells.indices.contains(index) else { return nil }
            let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? CellView
                ?? makeCell(identifier: column.identifier)
            guard let label = cell.textField as? CellField else { return cell }
            let record = rows[row]
            let name = columns[index]
            let original = record.cells[index]
            let value = content.cellValue(record, name, original: original)
            let isNew = content.newRow?.id == record.id
            let editable = canEdit(row: row, column: index, content: content)
            let editor = content.editors[name]
            let showPicker = editable && editor?.hasPicker == true
            let allowsText = editable && (!showPicker || (isNew && editor?.kind == .date))
            label.recordID = record.id
            label.column = name
            label.original = original
            if let sequence = Self.styledSequence(value, column: name, fullSequenceSuffix: record.boldSequenceSuffix) {
                label.attributedStringValue = sequence
            } else {
                label.stringValue = value
            }
            if isNew && name == content.newRow?.idField {
                label.placeholderString = "Required"
            } else {
                label.placeholderString = isNew && editor?.kind == .date ? "YYYY-MM-DD" : nil
            }
            label.isEditable = allowsText
            label.isSelectable = allowsText
            label.alignment = editor?.kind == .integer || editor?.kind == .number ? .right : .left
            label.drawsBackground = editable
            label.backgroundColor = .controlAccentColor.withAlphaComponent(0.07)
            label.setAccessibilityLabel(label.isEditable ? name : nil)
            cell.picker.isHidden = !showPicker
            cell.picker.image = NSImage(systemSymbolName: editor?.kind == .date ? "calendar" : "chevron.down",
                                        accessibilityDescription: nil)
            cell.picker.setAccessibilityLabel("Choose \(name)")
            cell.textTrailing.constant = showPicker ? -24 : -5
            if editor?.kind == .formula && !editable {
                cell.toolTip = "Imported formula result"
            } else {
                cell.toolTip = value.isEmpty ? nil : value
            }
            paintSelection(cell, row: row, column: index)
            return cell
        }

        private func canEdit(row: Int, column: Int, content: LibraryTable) -> Bool {
            let record = rows[row]
            return content.editing && record.editable && content.editableColumns.contains(columns[column])
                && (content.newRow == nil || content.newRow?.id == record.id)
        }

        private func paintSelection(_ cell: NSView, row: Int, column: Int) {
            let selected = content?.editing == true && range?.rows.contains(row) == true
                && range?.columns.contains(column) == true
            cell.layer?.backgroundColor = selected ? NSColor.controlAccentColor.withAlphaComponent(0.23).cgColor : nil
            cell.layer?.borderWidth = selected ? 1 : 0
            cell.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
        }

        private func select(_ cell: Cell, extend: Bool, in table: NSTableView) {
            range = CellRange(anchor: extend ? range?.anchor ?? cell : cell, end: cell)
            table.enumerateAvailableRowViews { rowView, row in
                for col in 0..<rowView.numberOfColumns {
                    if let cell = rowView.view(atColumn: col) as? NSView {
                        self.paintSelection(cell, row: row, column: col)
                    }
                }
            }
            if let range { content?.onSelectRows(Set(range.rows.map { rows[$0].id })) }
        }

        func selectCell(with event: NSEvent, in table: NSTableView, dragging: Bool) -> Bool {
            guard content?.editing == true else { return false }
            let point = table.convert(event.locationInWindow, from: nil)
            let row = table.row(at: point)
            let col = table.column(at: point)
            guard rows.indices.contains(row), columns.indices.contains(col) else { return true }
            if !dragging { table.window?.makeFirstResponder(table) }
            select(Cell(row: row, column: col), extend: dragging || event.modifierFlags.contains(.shift), in: table)
            if dragging { table.autoscroll(with: event) }
            if !dragging, event.clickCount == 2 { editCell(row: row, column: col, in: table) }
            return true
        }

        func gridKey(_ event: NSEvent, in table: NSTableView) -> Bool {
            guard content?.editing == true, let end = range?.end else { return false }
            if event.modifierFlags.contains(.command) {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "c": copyCells()
                case "v": pasteCells()
                default: return false
                }
                return true
            }
            let next: Cell
            switch event.keyCode {
            case 123: next = Cell(row: end.row, column: end.column - 1)
            case 124: next = Cell(row: end.row, column: end.column + 1)
            case 125: next = Cell(row: end.row + 1, column: end.column)
            case 126: next = Cell(row: end.row - 1, column: end.column)
            case 36, 76:
                editCell(row: end.row, column: end.column, in: table)
                return true
            default: return false
            }
            if rows.indices.contains(next.row), columns.indices.contains(next.column) {
                select(next, extend: event.modifierFlags.contains(.shift), in: table)
                table.scrollRowToVisible(next.row)
                table.scrollColumnToVisible(next.column)
            }
            return true
        }

        func copyCells() {
            guard let content, content.editing, let range else { return }
            let values = range.rows.map { row in range.columns.map { column in
                content.cellValue(rows[row], columns[column], original: rows[row].cells[column])
            } }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ConditionPlanClipboard.encode(values), forType: .string)
        }

        func pasteCells() {
            guard let content, content.editing, let range, let tableView,
                  let text = NSPasteboard.general.string(forType: .string) else { return }
            let values = ConditionPlanClipboard.decode(text)
            let width = values.map(\.count).max() ?? 0
            let rowStart = range.rows.lowerBound
            let colStart = range.columns.lowerBound
            let rowCount = values.count == 1 && width == 1 ? range.rows.count : values.count
            let colCount = values.count == 1 && width == 1 ? range.columns.count : width
            guard width > 0, rowStart + rowCount <= rows.count, colStart + colCount <= columns.count,
                  content.newRow == nil || rowStart + rowCount == 1 else {
                content.onPasteStatus("The pasted cells extend past the editable table.")
                return
            }
            var edits: [Edit] = []
            var skipped = 0
            for index in 0..<rowCount {
                let row = rowStart + index
                let source = values[index % values.count]
                for offset in 0..<(width == 1 && values.count == 1 ? colCount : source.count) {
                    let col = colStart + offset
                    let original = rows[row].cells[col]
                    let value = source[offset % source.count]
                    guard value != content.cellValue(rows[row], columns[col], original: original) else { continue }
                    guard canEdit(row: row, column: col, content: content) else { skipped += 1; continue }
                    edits.append(Edit(recordID: rows[row].id, column: columns[col], original: original, value: value))
                    changedPickerRows.insert(row)
                    if let cell = tableView.view(atColumn: col, row: row, makeIfNecessary: false) as? CellView {
                        cell.textField?.stringValue = value
                    }
                }
            }
            content.onEdit(edits)
            content.onPasteStatus(skipped == 0 ? "Pasted \(edits.count) cells." : "Pasted \(edits.count) cells. Skipped \(skipped) read-only cells.")
            select(Cell(row: rowStart, column: colStart), extend: false, in: tableView)
            select(Cell(row: rowStart + rowCount - 1, column: colStart + colCount - 1), extend: true, in: tableView)
        }

        private static func styledSequence(_ value: String, column: String,
                                           fullSequenceSuffix: String?) -> NSAttributedString? {
            let suffix: String?
            switch column {
            case annealingColumn: suffix = value
            case fullSequenceColumn: suffix = fullSequenceSuffix
            default: return nil
            }
            guard let suffix, !suffix.isEmpty, value.hasSuffix(suffix) else { return nil }
            let text = NSMutableAttributedString(string: value, attributes: textAttributes)
            let length = (suffix as NSString).length
            text.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: cellFont.pointSize),
                              range: NSRange(location: text.length - length, length: length))
            return text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let label = notification.object as? CellField, let content, content.editing else { return }
            let value = label.currentEditor()?.string ?? label.stringValue
            content.onEdit([Edit(recordID: label.recordID, column: label.column, original: label.original, value: value)])
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            guard let field = notification.object as? CellField, let tableView,
                  let row = rows.firstIndex(where: { $0.id == field.recordID }),
                  let col = columns.firstIndex(of: field.column) else { return }
            select(Cell(row: row, column: col), extend: false, in: tableView)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let label = notification.object as? CellField,
                  content?.changes[label.recordID]?[label.column] != nil,
                  let row = rows.firstIndex(where: { $0.id == label.recordID }) else { return }
            rowHeights[row] = nil
            tableView?.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
        }

        private func editCell(row: Int, column: Int, in table: NSTableView) {
            guard content?.editing == true, rows.indices.contains(row), columns.indices.contains(column),
                  let cell = table.view(atColumn: column, row: row, makeIfNecessary: false) as? CellView,
                  let field = cell.textField, field.currentEditor() == nil else { return }
            if field.isEditable {
                field.selectText(nil)
            } else if !cell.picker.isHidden {
                openPicker(cell.picker)
            }
        }

        @objc private func openPicker(_ button: NSButton) {
            guard let field = (button.superview as? CellView)?.textField as? CellField,
                  let content, content.editing, let editor = content.editors[field.column] else { return }
            let rowID = field.recordID
            let column = field.column
            let original = field.original
            let current = field.currentEditor()?.string ?? content.changes[rowID]?[column] ?? original
            let apply: (String) -> Void = { [weak self] value in
                self?.updatePickerValue(value, rowID: rowID, column: column, original: original)
            }
            if editor.kind == .date {
                if field.currentEditor() != nil { field.window?.makeFirstResponder(nil) }
                let popover = NSPopover()
                popover.behavior = .transient
                popover.contentViewController = NSHostingController(rootView:
                    LibraryDateEditor(column: column, current: current, markers: editor.markers ?? []) { [weak popover] value in
                        popover?.close()
                        apply(value)
                    }
                )
                datePopover = popover
                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
                return
            }

            let menu = NSMenu()
            menu.autoenablesItems = false
            for value in editor.choices ?? [] {
                let item = addOption(value, to: menu) { apply(value) }
                item.state = value == current ? .on : .off
            }
            menu.addItem(.separator())
            if editor.allowOther == true {
                addOption("Other…", to: menu) { [weak field] in
                    guard let field, field.recordID == rowID, field.column == column else { return }
                    field.isEditable = true
                    field.isSelectable = true
                    field.selectText(nil)
                }
            }
            addOption("Clear", to: menu) { apply("") }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
        }

        @discardableResult
        private func addOption(_ title: String, to menu: NSMenu, action: @escaping () -> Void) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(selectMenuOption(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
            menu.addItem(item)
            return item
        }

        @objc private func selectMenuOption(_ item: NSMenuItem) {
            (item.representedObject as? () -> Void)?()
        }

        private func updatePickerValue(_ value: String, rowID: String, column: String, original: String) {
            guard let content, content.editing, let tableView,
                  let row = rows.firstIndex(where: { $0.id == rowID }), let index = columns.firstIndex(of: column) else {
                return
            }
            changedPickerRows.insert(row)
            content.onEdit([Edit(recordID: rowID, column: column, original: original, value: value)])
            if let cell = tableView.view(atColumn: index, row: row, makeIfNecessary: false) as? CellView {
                cell.textField?.stringValue = value
                cell.toolTip = value.isEmpty ? nil : value
            }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !synchronizing, let content, !content.editing,
                  let table = notification.object as? NSTableView else { return }
            let index = table.selectedRow
            content.selection = rows.indices.contains(index) ? rows[index].id : nil
        }

        private final class CellField: NSTextField {
            var recordID = ""
            var column = ""
            var original = ""

            weak var gridTable: GridTable?

            override func mouseDown(with event: NSEvent) {
                if let gridTable, gridTable.grid?.selectCell(with: event, in: gridTable, dragging: false) == true { return }
                super.mouseDown(with: event)
            }

            override func mouseDragged(with event: NSEvent) {
                if let gridTable, gridTable.grid?.selectCell(with: event, in: gridTable, dragging: true) == true { return }
                super.mouseDragged(with: event)
            }

            override func performKeyEquivalent(with event: NSEvent) -> Bool {
                if currentEditor() != nil, event.modifierFlags.contains(.command),
                   event.charactersIgnoringModifiers?.lowercased() == "v",
                   let text = NSPasteboard.general.string(forType: .string), let gridTable {
                    let block = ConditionPlanClipboard.decode(text)
                    if block.count > 1 || (block.first?.count ?? 0) > 1 {
                        window?.makeFirstResponder(gridTable)
                        gridTable.grid?.pasteCells()
                        return true
                    }
                }
                return super.performKeyEquivalent(with: event)
            }
        }

        private final class CellView: NSTableCellView {
            let picker = NSButton()
            var textTrailing: NSLayoutConstraint!
        }

        private func makeCell(identifier: NSUserInterfaceItemIdentifier) -> CellView {
            let cell = CellView()
            cell.identifier = identifier
            cell.wantsLayer = true
            let label = CellField()
            label.gridTable = tableView as? GridTable
            label.isBordered = false
            label.focusRingType = .none
            label.delegate = self
            label.font = Self.cellFont
            label.lineBreakMode = .byWordWrapping
            label.usesSingleLineMode = false
            label.maximumNumberOfLines = 0
            label.cell?.wraps = true
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            cell.textField = label
            let picker = cell.picker
            picker.target = self
            picker.action = #selector(openPicker(_:))
            picker.isBordered = false
            picker.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(picker)
            cell.textTrailing = label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -5)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 5),
                cell.textTrailing,
                label.topAnchor.constraint(equalTo: cell.topAnchor, constant: 5),
                label.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -5),
                picker.widthAnchor.constraint(equalToConstant: 18),
                picker.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -3),
                picker.topAnchor.constraint(equalTo: cell.topAnchor, constant: 4)
            ])
            return cell
        }
    }
}

private struct LibraryDateEditor: View {
    let column: String
    let markers: [String]
    let apply: (String) -> Void
    @State private var date: Date

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    init(column: String, current: String, markers: [String], apply: @escaping (String) -> Void) {
        self.column = column
        self.markers = markers
        self.apply = apply
        _date = State(initialValue: Self.formatter.date(from: current) ?? .now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DatePicker(column, selection: $date, displayedComponents: .date)
                .datePickerStyle(.graphical)
            HStack {
                Button("Clear") { apply("") }
                if !markers.isEmpty {
                    Menu("Status") {
                        ForEach(markers, id: \.self) { marker in Button(marker) { apply(marker) } }
                    }
                    .fixedSize()
                }
                Spacer()
                Button("Set Date") { apply(Self.formatter.string(from: date)) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .frame(width: 288)
    }
}
