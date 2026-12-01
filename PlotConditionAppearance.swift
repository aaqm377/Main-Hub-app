import AppKit
import SwiftUI

struct PlotBatchAppearance: View {
    fileprivate enum Property: String, CaseIterable {
        case color, line = "linestyle", marker, errorColor = "standard_error_color"

        var title: String {
            switch self {
            case .color: "Main color"
            case .line: "Line style"
            case .marker: "Marker"
            case .errorColor: "Standard error color"
            }
        }

        var isColor: Bool { self == .color || self == .errorColor }
    }

    struct Target: Identifiable {
        let id: String
        let label: String
        let hasLine: Bool
        let style: String?
        let errorColor: String?

        fileprivate func value(for property: Property) -> String? {
            if property == .errorColor { return errorColor }
            guard property == .color || hasLine,
                  let parts = style?.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false),
                  parts.count == 3 else { return nil }
            let index = property == .color ? 0 : (property == .line ? 1 : 2)
            return parts[index].trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    let targets: [Target]
    let styleChoices: [String: [Choice]]
    let apply: ([String], String, String) -> Void

    @State private var property: Property = .color
    @State private var selection: Set<String> = []
    @State private var draft = ""

    var body: some View {
        DisclosureGroup("Batch Appearance") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Property", selection: $property) {
                    ForEach(Property.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if targets.isEmpty {
                    Text("Display a condition to edit its appearance.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    DisclosureGroup("Select displayed conditions (\(selected.count))") {
                        HStack {
                            Button("Select All Eligible") {
                                selection.formUnion(targets.filter { $0.value(for: property) != nil }.map(\.id))
                            }
                            Button("Clear") { selection.removeAll() }
                        }
                        ForEach(targets) { target in
                            let eligible = target.value(for: property) != nil
                            Toggle(target.label, isOn: Binding(
                                get: { eligible && selection.contains(target.id) },
                                set: { included in
                                    if included { selection.insert(target.id) } else { selection.remove(target.id) }
                                }))
                                .fixedSize(horizontal: false, vertical: true)
                                .disabled(!eligible)
                                .help(eligible ? target.label : "This condition has no independently editable \(property.title.lowercased()).")
                        }
                    }
                    if property.isColor {
                        PlotHexField(title: property.title, hex: $draft, allowsEmpty: true)
                    } else {
                        Picker("Value", selection: $draft) {
                            Text("Choose a value").tag("")
                            if !draft.isEmpty && !choices.contains(where: { $0.id == draft }) {
                                Text("Current (\(draft))").tag(draft)
                            }
                            ForEach(choices) { Text($0.label).tag($0.id) }
                        }
                    }
                    Button("Apply to Selected Conditions") {
                        apply(selected.map(\.id), property.rawValue, draft.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    .disabled(selected.isEmpty || !validDraft)
                }
            }
            .padding(.vertical, 4)
        }
        .onChange(of: targets.map(\.id)) { _, displayed in selection.formIntersection(displayed) }
        .onChange(of: selection) { resetDraft() }
        .onChange(of: property) { resetDraft() }
        .onChange(of: currentValues) { resetDraft() }
    }

    private var selected: [Target] {
        targets.filter { selection.contains($0.id) && $0.value(for: property) != nil }
    }

    private var currentValues: Set<String> {
        Set(selected.compactMap { $0.value(for: property) })
    }

    private var choices: [Choice] {
        styleChoices[property == .line ? "line" : "marker"] ?? []
    }

    private var validDraft: Bool {
        property.isColor ? PlotHexField.rgbValue(draft) != nil : !draft.isEmpty
    }

    private func resetDraft() {
        draft = currentValues.count == 1 ? currentValues.first ?? "" : ""
    }
}

struct PlotConditionStyleFields: View {
    @Binding var style: String
    let hasLine: Bool
    let choices: [String: [Choice]]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PlotHexField(title: "Main color", hex: part(0))
            if hasLine {
                stylePicker("Line style", key: "line", value: part(1))
                stylePicker("Marker symbol", key: "marker", value: part(2))
            }
        }
    }

    private var parts: [String] {
        // The last token may itself be a vertical bar marker.
        style.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private func part(_ index: Int) -> Binding<String> {
        Binding {
            let values = parts
            return values.indices.contains(index) ? values[index] : ""
        } set: { value in
            var values = parts
            guard values.count == 3 else { return }
            values[index] = value
            style = values.joined(separator: " | ")
        }
    }

    private func stylePicker(_ title: String, key: String, value: Binding<String>) -> some View {
        let options = choices[key] ?? []
        return Picker(title, selection: value) {
            if !options.contains(where: { $0.id == value.wrappedValue }) {
                Text("Original (\(value.wrappedValue))").tag(value.wrappedValue)
            }
            ForEach(options) { item in Text(item.label).tag(item.id) }
        }
    }
}

struct PlotHexField: View {
    let title: String
    @Binding var hex: String
    var allowsEmpty = false
    @State private var lastValidColor: Color = .gray

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                HStack(spacing: 6) {
                    ColorPicker(title + " picker", selection: color, supportsOpacity: false).labelsHidden()
                    TextField(title + " HEX", text: $hex, prompt: Text("#RRGGBB"))
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 88)
                }
            }
            if parsedHex == nil && !(allowsEmpty && hex.isEmpty) {
                Text("Enter a six-digit HEX color such as #336699.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .onChange(of: parsedHex, initial: true) { _, value in
            guard let value else { return }
            lastValidColor = Color(.sRGB, red: Double((value >> 16) & 255) / 255,
                                   green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
        }
    }

    private var parsedHex: UInt32? {
        Self.rgbValue(hex)
    }

    static func rgbValue(_ hex: String) -> UInt32? {
        let value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = value.dropFirst()
        guard value.hasPrefix("#"), digits.count == 6, digits.allSatisfy(\.isHexDigit) else { return nil }
        return UInt32(digits, radix: 16)
    }

    private var color: Binding<Color> {
        Binding {
            lastValidColor
        } set: { value in
            guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
            let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
                .map { Int((min(max($0, 0), 1) * 255).rounded()) }
            hex = String(format: "#%02X%02X%02X", channels[0], channels[1], channels[2])
        }
    }
}
