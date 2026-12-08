import SwiftUI

struct LibraryRecordSheet: View {
    let record: LibraryDetail
    let idField: String?
    let save: ([String: String]) async throws -> Void

    @State private var fields: [String: String]

    init(record: LibraryDetail, idField: String?, save: @escaping ([String: String]) async throws -> Void) {
        self.record = record
        self.idField = idField
        self.save = save
        _fields = State(initialValue: Dictionary(uniqueKeysWithValues:
            record.fields.filter { $0.readOnly != true }.map { ($0.id, $0.value) }
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit " + record.code)
                .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(record.fields) { field in
                        let name = field.id
                        VStack(alignment: .leading, spacing: 4) {
                            Text(name).font(.caption.weight(.medium)).accessibilityHidden(true)
                            if field.readOnly == true {
                                field.formattedValue.textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                let binding = Binding(get: { fields[name, default: ""] }, set: { fields[name] = $0 })
                                TextField(name, text: binding, axis: .vertical).labelsHidden()
                                    .lineLimit(1...5).textFieldStyle(.roundedBorder)
                                    .disabled(name == idField)
                            }
                        }
                    }
                }.padding(.trailing, 8)
            }
            Divider()
            LibrarySheetActions(title: "Save Record", disabled: idField == nil) { try await save(fields) }
        }.padding(20).frame(width: 570, height: 540)
    }
}

struct LibraryLinkSheet: View {
    let record: LibraryDetail
    let items: [LibraryItem]
    let save: (String, String) async throws -> Void

    @State private var relation = ""
    @State private var query = ""
    @State private var selection: String?

    var body: some View {
        let role = record.relations.first { $0.id == relation }
        let choices = items.filter { item in
            item.id != record.id && role?.allowed.contains(item.kind) == true && item.matches(query)
        }
        VStack(alignment: .leading, spacing: 12) {
            Text("Link a record to " + record.code).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Picker("Relationship", selection: $relation) {
                ForEach(record.relations) { rule in Text(rule.label).tag(rule.id) }
            }.onChange(of: relation) { _, _ in selection = nil }
            TextField("Search matching records", text: $query).textFieldStyle(.roundedBorder)
            List(choices, selection: $selection) { item in
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.displayTitle ?? item.code).fontWeight(.semibold)
                    if item.displayTitle == nil && item.title != item.code {
                        Text(item.title).font(.caption).foregroundStyle(.secondary)
                    }
                }.tag(item.id)
            }.listStyle(.inset)
            Divider()
            LibrarySheetActions(title: "Create Link", disabled: selection == nil) {
                if let selection { try await save(relation, selection) }
            }
        }
        .task { if relation.isEmpty { relation = record.relations.first?.id ?? "" } }
        .padding(20).frame(width: 550, height: 485)
    }
}

struct LibraryImportSheet: View {
    let review: LibraryImportReview
    let commit: () async throws -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review Workbook Import").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(review.filename).textSelection(.enabled)
            HStack(spacing: 15) {
                count("New records", review.newRecords)
                count("Updated workbook rows", review.updatedRecords)
                count("Unchanged rows", review.unchanged)
                count("Local edits kept", review.keptLocalEdits)
            }
            if !review.notices.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(review.notices.enumerated()), id: \.offset) { _, notice in
                            Text(notice).font(.callout).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 170)
            }
            Divider()
            LibrarySheetActions(title: "Import Records", run: commit)
        }.padding(20).frame(width: 595)
    }

    private func count(_ label: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value, format: .number).font(.title3.monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CalculatedFragmentDraft {
    let input: PrimerTmInput
    let forwardCode: String
    let reverseCode: String
    let temperature: Double
    let twoStep: Bool
    let bufferChoices: [String]
    let suggestedBuffer: String
}

struct CalculatedFragmentForm: View {
    let draft: CalculatedFragmentDraft
    let cancel: () -> Void
    let save: ([String: String]) async throws -> Void

    @State private var template = ""
    @State private var length = ""
    @State private var buffer: String

    init(draft: CalculatedFragmentDraft, cancel: @escaping () -> Void,
         save: @escaping ([String: String]) async throws -> Void) {
        self.draft = draft
        self.cancel = cancel
        self.save = save
        _buffer = State(initialValue: draft.suggestedBuffer)
    }

    private var lengthText: String { length.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var extensionSeconds: Int? {
        guard let bp = Int(lengthText), bp > 0 else { return nil }
        return max(30, (bp / 100) * 3 + ((bp % 100) * 3 + 99) / 100)
    }

    var body: some View {
        GroupBox("New PCR Fragment") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Primer pair", value: "\(draft.forwardCode), \(draft.reverseCode)")
                LabeledContent("Polymerase profile", value: draft.input.profile.name)
                LabeledContent("Temperature") {
                    Text(draft.temperature, format: .number.precision(.fractionLength(1))) + Text(" °C")
                }
                LabeledContent("PCR note", value: draft.twoStep ? "2-step PCR" : "Standard PCR")
                Divider()
                Picker("Buffer", selection: $buffer) {
                    ForEach(draft.bufferChoices, id: \.self) { option in Text(option).tag(option) }
                }
                LabeledContent("Template") {
                    TextField("Template", text: $template)
                        .labelsHidden().textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Template")
                }
                LabeledContent("Expected length (bp)") {
                    TextField("Expected length (bp)", text: $length)
                        .labelsHidden().textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Expected length (bp)")
                }
                LabeledContent("Extension time", value: extensionSeconds.map { "\($0) s" } ?? "—")
                if !lengthText.isEmpty, extensionSeconds == nil {
                    Text("Enter a positive whole length in base pairs.").font(.caption).foregroundStyle(.red)
                }
                Divider()
                LibrarySheetActions(title: "Create Fragment", disabled: !lengthText.isEmpty && extensionSeconds == nil,
                                    cancel: cancel) {
                    try await save([
                        "F-Primer": draft.forwardCode, "R-Primer": draft.reverseCode, "Buffer": buffer,
                        "Template": template, "Expected Length": lengthText,
                    ])
                }
            }
            .padding(8)
        }
    }
}

struct LibrarySheetActions: View {
    let title: String
    var disabled = false
    var cancel: (() -> Void)?
    let run: () async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") {
                    if let cancel { cancel() } else { dismiss() }
                }.disabled(busy)
                Button(title) {
                    Task {
                        busy = true
                        defer { busy = false }
                        error = ""
                        do { try await run() }
                        catch { self.error = error.localizedDescription }
                    }
                }.buttonStyle(.borderedProminent).disabled(busy || disabled)
            }
        }
    }
}
