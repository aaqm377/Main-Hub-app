import SwiftUI

struct LibraryRecordSheet: View {
    let schemas: [LibrarySchema]
    let existing: LibraryDetail?
    let save: (String, [String: String]) async throws -> Void

    @State private var kind: String
    @State private var fields: [String: String]

    init(schemas: [LibrarySchema], existing: LibraryDetail?, defaultKind: String,
         save: @escaping (String, [String: String]) async throws -> Void) {
        self.schemas = schemas
        self.existing = existing
        self.save = save
        _kind = State(initialValue: schemas.contains { $0.id == defaultKind }
                      ? defaultKind : (schemas.first?.id ?? ""))
        _fields = State(initialValue: Dictionary(uniqueKeysWithValues: (existing?.fields ?? []).map { ($0.id, $0.value) }))
    }

    private var schema: LibrarySchema? { schemas.first { $0.id == kind } }
    private var fieldNames: [String] { existing?.fields.map(\.id) ?? schema?.fields ?? [] }
    private var invalid: Bool {
        guard let schema else { return true }
        let required = schema.idField.isEmpty ? ["Box", "Position", "Plasmid"] : [schema.idField]
        return required.contains { fields[$0, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(existing == nil ? "New Library Record" : "Edit " + (existing?.code ?? "Record"))
                .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if existing == nil {
                Picker("Category", selection: $kind) {
                    ForEach(schemas) { schema in Text(schema.label).tag(schema.id) }
                }.onChange(of: kind) { _, _ in fields = [:] }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(fieldNames, id: \.self) { name in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(name).font(.caption.weight(.medium)).accessibilityHidden(true)
                            let binding = Binding(get: { fields[name, default: ""] }, set: { fields[name] = $0 })
                            TextField(name, text: binding, axis: .vertical).labelsHidden()
                                .lineLimit(1...5).textFieldStyle(.roundedBorder)
                                .disabled(existing != nil
                                          && (name == schema?.idField || (kind == "stock" && ["Box", "Position"].contains(name))))
                        }
                    }
                }.padding(.trailing, 8)
            }
            Divider()
            LibrarySheetActions(title: "Save Record", disabled: invalid) { try await save(kind, fields) }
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
                    Text(item.code).fontWeight(.semibold)
                    if item.title != item.code { Text(item.title).font(.caption).foregroundStyle(.secondary) }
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

private struct LibrarySheetActions: View {
    let title: String
    var disabled = false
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
                Button("Cancel") { dismiss() }.disabled(busy)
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
