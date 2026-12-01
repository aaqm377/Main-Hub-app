import SwiftUI

struct ExperimentRecordGap: Decodable, Identifiable {
    let section: String
    let kind: String
    let entryID: String?
    let fields: [String]
    let guidance: String

    private enum CodingKeys: String, CodingKey {
        case section, kind, fields, guidance
        case entryID = "entry_id"
    }

    var id: String { section + ":" + (entryID ?? "") }
    var title: String { [section, entryID].compactMap { $0 }.joined(separator: " · ") }
}

enum ExperimentRecordFocus {
    case gap(ExperimentRecordGap)
    case figures
}

struct ExperimentRecordCompletion: Decodable, Identifiable {
    enum Status: String, Decodable, CaseIterable {
        case needsInformation, needsFigures, noGaps, unavailable

        var label: String {
            switch self {
            case .needsInformation: "Needs information"
            case .needsFigures: "No figures yet"
            case .noGaps: "No gaps detected"
            case .unavailable: "Unavailable"
            }
        }
    }

    let run: String
    let title: String
    let status: Status
    let figures: Int
    let gaps: [ExperimentRecordGap]
    let companions: [String]
    let history: [String]
    let error: String?
    var id: String { run }
    var gapCount: Int { gaps.reduce(0) { $0 + max(1, $1.fields.count) } }
}

struct ExperimentRecordCompletionWorkspace: View {
    let catalogRevision: Int
    let load: () async throws -> [ExperimentRecordCompletion]
    let send: (ExperimentRecordRequest) async throws -> ExperimentRecordReply

    @State private var rows: [ExperimentRecordCompletion] = []
    @State private var filter: ExperimentRecordCompletion.Status? = .needsInformation
    @State private var search = ""
    @State private var selectedRun: String?
    @State private var editing: Edit?
    @State private var refresh = 0
    @State private var loading = true
    @State private var error = ""

    private struct Edit: Identifiable {
        let row: ExperimentRecordCompletion
        let focus: ExperimentRecordFocus?
        var id: String { row.id }
    }

    private struct LoadKey: Equatable {
        let catalogRevision: Int
        let refresh: Int
    }

    private var filtered: [ExperimentRecordCompletion] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { row in
            (filter == nil || row.status == filter)
                && (query.isEmpty || ([row.run, row.title] + row.companions)
                    .contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }

    var body: some View {
        HSplitView {
            runList.frame(minWidth: 245, idealWidth: 300, maxWidth: 370)
            Group {
                if let row = rows.first(where: { $0.id == selectedRun }) {
                    detail(row).id(row.id)
                } else if loading {
                    ProgressView("Checking experiment records…")
                } else if !error.isEmpty {
                    ContentUnavailableView("Couldn’t check experiment records", systemImage: "exclamationmark.circle",
                                           description: Text(error))
                } else {
                    ContentUnavailableView("No experiments in this view", systemImage: "doc.text.magnifyingglass")
                }
            }.frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: LoadKey(catalogRevision: catalogRevision, refresh: refresh)) { await reload() }
        .onChange(of: filter) { _, _ in selectVisibleRun() }
        .onChange(of: search) { _, _ in selectVisibleRun() }
        .sheet(item: $editing) { edit in
            RecordCompletionEditor(run: edit.row.run, focus: edit.focus, send: send) { refresh += 1 }
        }
    }

    private var runList: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("Record Completion").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { refresh += 1 } label: {
                        Label("Refresh completion status", systemImage: "arrow.clockwise")
                            .labelStyle(.iconOnly)
                    }
                    .disabled(loading)
                }
                Picker("Show", selection: $filter) {
                    ForEach(ExperimentRecordCompletion.Status.allCases, id: \.self) { status in
                        Text("\(status.label) (\(rows.count { $0.status == status }))").tag(Optional(status))
                    }
                    Text("All records (\(rows.count))").tag(nil as ExperimentRecordCompletion.Status?)
                }
                TextField("Find an experiment", text: $search).textFieldStyle(.roundedBorder)
                if !error.isEmpty {
                    Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                }
            }.padding(12)
            Divider()
            List(selection: $selectedRun) {
                ForEach(filtered) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.title).font(.callout.weight(.medium)).lineLimit(2)
                        Text(row.run).font(.caption.monospaced()).lineLimit(1).foregroundStyle(.secondary)
                        Text(row.status == .needsInformation ? "\(row.gapCount) missing fields or sections" : row.status.label)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    .tag(row.id)
                }
            }
            .listStyle(.sidebar)
        }
    }

    private func detail(_ row: ExperimentRecordCompletion) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        Text(row.run).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    if row.status != .unavailable {
                        Button("Edit Record…") { editing = Edit(row: row, focus: nil) }
                    }
                }
                if !row.companions.isEmpty {
                    Text("Companion runs · " + row.companions.sorted().joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let error = row.error {
                    Label(error, systemImage: "exclamationmark.circle").textSelection(.enabled)
                } else {
                    figureStatus(row)
                    Divider()
                    if row.gaps.isEmpty {
                        Label("No gaps detected in the completion fields", systemImage: "checkmark.circle")
                    } else {
                        Text("Missing information").font(.headline).accessibilityAddTraits(.isHeader)
                        ForEach(row.gaps) { gap in gapRow(gap, for: row) }
                    }
                }
                if !row.history.isEmpty {
                    Divider()
                    DisclosureGroup("September 29, 2026 review notes") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("These notes reflect the earlier review. Check them against the current record.")
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(Array(row.history.enumerated()), id: \.offset) { _, item in
                                Text("• " + item).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                        }.padding(.top, 8)
                    }
                }
            }
            .frame(maxWidth: 800, alignment: .leading)
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func figureStatus(_ row: ExperimentRecordCompletion) -> some View {
        HStack {
            if row.figures == 0 {
                Label("No curated figures yet", systemImage: "photo.on.rectangle")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Choose Figures…") { editing = Edit(row: row, focus: .figures) }
            } else {
                Label(row.figures == 1 ? "1 curated figure" : "\(row.figures) curated figures",
                      systemImage: "photo.on.rectangle")
                    .foregroundStyle(.secondary)
            }
        }.font(.callout)
    }

    private func gapRow(_ gap: ExperimentRecordGap, for row: ExperimentRecordCompletion) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(gap.title).fontWeight(.medium)
                if !gap.fields.isEmpty {
                    Text(gap.fields.joined(separator: " · ")).foregroundStyle(.secondary)
                }
                if !gap.guidance.isEmpty {
                    Text(gap.guidance).font(.caption).foregroundStyle(.secondary)
                }
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Fill In…") { editing = Edit(row: row, focus: .gap(gap)) }
                .accessibilityLabel("Fill in " + gap.title)
        }
        .padding(10)
        .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 7))
    }

    private func selectVisibleRun() {
        if !filtered.contains(where: { $0.id == selectedRun }) { selectedRun = filtered.first?.id }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        do {
            let result = try await load()
            guard !Task.isCancelled else { return }
            rows = result
            error = ""
            if !rows.contains(where: { $0.id == selectedRun }) { selectVisibleRun() }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct RecordCompletionEditor: View {
    let run: String
    let focus: ExperimentRecordFocus?
    let send: (ExperimentRecordRequest) async throws -> ExperimentRecordReply
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var dirty = false
    @State private var confirmClose = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Record Completion").font(.headline)
                Spacer()
                Button("Close") {
                    if dirty { confirmClose = true } else { dismiss() }
                }
                .confirmationDialog("Close and discard unsaved record changes?", isPresented: $confirmClose) {
                    Button("Discard Changes", role: .destructive) { dismiss() }
                }
            }.padding(12)
            Divider()
            ExperimentRecordWorkspace(run: run, active: true, send: send, focus: focus,
                                      onSaved: onSaved, onDirtyChanged: { dirty = $0 })
        }
        .frame(minWidth: 710, idealWidth: 900, minHeight: 480, idealHeight: 650)
        .interactiveDismissDisabled(dirty)
    }
}
