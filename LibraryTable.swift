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
    let onEdit: (String, String, String, String) -> Void

    private func cellValue(_ record: LibraryTableData.Row, _ column: String, original: String) -> String {
        if editing { return changes[record.id]?[column] ?? original }
        return record.displayValues?[column] ?? original
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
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
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.editClickedCell(_:))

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

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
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
                guard self?.content?.newRow?.id == newRow.id, let table,
                      let cell = table.view(atColumn: column, row: row, makeIfNecessary: true) as? CellView,
                      let field = cell.textField, field.isEditable, field.currentEditor() == nil else { return }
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
            let editable = content.editing && record.editable && content.editableColumns.contains(name)
                && (content.newRow == nil || isNew)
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
            return cell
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
            content.onEdit(label.recordID, label.column, label.original, value)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let label = notification.object as? CellField,
                  content?.changes[label.recordID]?[label.column] != nil,
                  let row = rows.firstIndex(where: { $0.id == label.recordID }) else { return }
            rowHeights[row] = nil
            tableView?.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
        }

        @objc func editClickedCell(_ table: NSTableView) {
            let row = table.clickedRow
            let column = table.clickedColumn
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
            content.onEdit(rowID, column, original, value)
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
        }

        private final class CellView: NSTableCellView {
            let picker = NSButton()
            var textTrailing: NSLayoutConstraint!
        }

        private func makeCell(identifier: NSUserInterfaceItemIdentifier) -> CellView {
            let cell = CellView()
            cell.identifier = identifier
            let label = CellField()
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
