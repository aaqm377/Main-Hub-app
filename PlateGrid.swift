import AppKit
import SwiftUI

func nativePlateColor(_ value: String?) -> Color? {
    guard let value, value.count == 7, let hex = UInt32(value.dropFirst(), radix: 16) else { return nil }
    return Color(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                 blue: Double(hex & 255) / 255)
}

struct NativePlateGrid: View {
    let cells: [SetupReply.Plate.Cell]
    let columns: Int
    let selected: Set<String>
    let select: (Set<String>) -> Void
    let copy: () -> Void
    let paste: () -> Void

    @FocusState private var focused: Bool
    @State private var dragSelection: Set<String>?
    @State private var additive = false
    private let width = 112.0
    private let height = 68.0
    private let spacing = 4.0

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: spacing), count: columns), spacing: spacing) {
            ForEach(cells) { cell in
                let active = (dragSelection ?? selected).contains(cell.well)
                let fill = nativePlateColor(cell.color)
                Button {
                    focused = true
                    select([cell.well])
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(cell.well).font(.caption.bold())
                        if cell.text != cell.well {
                            let lines = cell.text.components(separatedBy: "\n")
                            if let last = lines.last, last.hasPrefix("Rep"), Int(last.dropFirst(3)) != nil {
                                Text(lines.dropLast().joined(separator: "\n")).font(.caption2).lineLimit(2)
                                Text(last).font(.caption2)
                            } else {
                                Text(cell.text).font(.caption2).lineLimit(3)
                            }
                        }
                    }
                    .padding(5)
                    .frame(width: width, height: height, alignment: .topLeading)
                    .foregroundStyle(fill == nil ? Color.primary : .black)
                    .background(fill ?? Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 4))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(active ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: active ? 3 : 1)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(cell.summary)
                .accessibilityAddTraits(active ? .isSelected : [])
                .help(cell.summary)
            }
        }
        .frame(width: Double(columns) * (width + spacing) - spacing)
        .contentShape(.rect)
        .focusable()
        .focused($focused)
        .highPriorityGesture(DragGesture(minimumDistance: 0)
            .onChanged { event in
                if dragSelection == nil {
                    focused = true
                    let flags = NSApp.currentEvent?.modifierFlags ?? []
                    additive = flags.contains(.command) || flags.contains(.control)
                }
                let rectangle = wells(from: event.startLocation, to: event.location)
                dragSelection = additive ? selected.union(rectangle) : rectangle
            }
            .onEnded { _ in
                if let dragSelection { select(dragSelection) }
                dragSelection = nil
            })
        .onKeyPress(phases: .down) { event in
            guard event.modifiers.contains(.command) || event.modifiers.contains(.control) else { return .ignored }
            switch event.characters.lowercased() {
            case "c": copy(); return .handled
            case "v": paste(); return .handled
            default: return .ignored
            }
        }
    }

    private func wells(from start: CGPoint, to end: CGPoint) -> Set<String> {
        let rows = max(1, (cells.count + columns - 1) / columns)
        func location(_ point: CGPoint) -> (row: Int, column: Int) {
            let row = max(0, min(rows - 1, Int(point.y / (height + spacing))))
            let column = max(0, min(columns - 1, Int(point.x / (width + spacing))))
            return (row, column)
        }
        let a = location(start)
        let b = location(end)
        var result: Set<String> = []
        for row in min(a.row, b.row)...max(a.row, b.row) {
            for column in min(a.column, b.column)...max(a.column, b.column) {
                let index = row * columns + column
                if cells.indices.contains(index) { result.insert(cells[index].well) }
            }
        }
        return result
    }
}
