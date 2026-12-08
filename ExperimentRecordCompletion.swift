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
    let strainRuns: [String]
    let history: [String]
    let error: String?
    var id: String { run }
    var gapCount: Int { gaps.reduce(0) { $0 + max(1, $1.fields.count) } }
}

private struct RecordCompletionRefresh: Equatable {
    let catalog: Int
    let manual: Int
}

struct ExperimentRecordCompletionWorkspace: View {
    let catalogRevision: Int
    let load: () async throws -> [ExperimentRecordCompletion]
    let send: (ExperimentRecordRequest) async throws -> ExperimentRecordReply
    let openLibraryRecord: (String) -> Void

    @State private var rows: [ExperimentRecordCompletion] = []
    @State private var filter: Filter = .all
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

    private enum Filter: Hashable {
        case all, associations, status(ExperimentRecordCompletion.Status)

        func includes(_ row: ExperimentRecordCompletion) -> Bool {
            switch self {
            case .all: true
            case .associations: !row.strainRuns.isEmpty
            case .status(let status): row.status == status
            }
        }
    }

    private var revision: RecordCompletionRefresh { .init(catalog: catalogRevision, manual: refresh) }

    private var filtered: [ExperimentRecordCompletion] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { row in
            filter.includes(row)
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
        .task(id: revision) { await reload() }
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
                    Text("All records (\(rows.count))").tag(Filter.all)
                    Text("With strain associations (\(rows.count { !$0.strainRuns.isEmpty }))").tag(Filter.associations)
                    ForEach(ExperimentRecordCompletion.Status.allCases, id: \.self) { status in
                        Text("\(status.label) (\(rows.count { $0.status == status }))").tag(Filter.status(status))
                    }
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
                }
                if !row.strainRuns.isEmpty {
                    Divider()
                    RecordStrainAssociationSection(recordRun: row.run, runs: row.strainRuns, revision: revision, send: send,
                                                   openLibraryRecord: openLibraryRecord)
                }
                if row.error == nil {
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
            selectVisibleRun()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct RecordStrainAssociations: Decodable {
    enum Status: String, Decodable {
        case linked, needsReview, noStrain
    }

    struct Plate: Decodable {
        let plate: Int
        let role: String
        let sheet: String
        let wells: [String]

        var display: String {
            "Plate \(plate) · \(role) · \(sheet) · " + wells.joined(separator: ", ")
        }
    }

    struct Group: Decodable, Identifiable {
        let id: String
        let status: Status
        let condition: [String: String]
        let wells: [Plate]
        let evidence: String
        let strainID: String?
        let candidateStrainID: String?
        let reason: String?

        var name: String {
            let names = [condition["condition"], condition["reporter"]].compactMap { $0 }
            return names.isEmpty ? "Condition group" : names.joined(separator: " + ")
        }

        var treatment: String {
            if let legacy = condition["Legacy treatment or extra source text"] { return legacy }
            return ["parameter_1", "parameter_2"].compactMap { key in
                guard let name = condition[key] else { return nil }
                return [name, condition[key + "_value"], condition[key + "_units"]].compactMap { $0 }
                    .joined(separator: " ")
            }.joined(separator: " · ")
        }
    }

    let groups: [Group]
}

private struct RecordStrainAssociationSection: View {
    let recordRun: String
    let runs: [String]
    let revision: RecordCompletionRefresh
    let send: (ExperimentRecordRequest) async throws -> ExperimentRecordReply
    let openLibraryRecord: (String) -> Void
    @State private var selectedRun = ""
    @State private var expanded = true
    @State private var associations: RecordStrainAssociations?
    @State private var failed: String?
    @State private var loading = true

    private struct LoadKey: Equatable {
        let run: String
        let revision: RecordCompletionRefresh
    }

    var body: some View {
        let run = runs.contains(selectedRun) ? selectedRun : runs.first ?? ""
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                if runs.count > 1 {
                    Picker("Plate layout run", selection: Binding(get: { run }, set: { selectedRun = $0 })) {
                        ForEach(runs, id: \.self) { Text($0).tag($0) }
                    }
                } else if run != recordRun {
                    Text("Plate layout · " + run).font(.caption).foregroundStyle(.secondary)
                }
                associationContent
            }.padding(.top, 6)
        } label: {
            HStack {
                Text("Strain associations").font(.headline).accessibilityAddTraits(.isHeader)
                if let associations {
                    let linked = associations.groups.filter { $0.status == .linked }.count
                    let pending = associations.groups.filter { $0.status == .needsReview }.count
                    let blanks = associations.groups.count - linked - pending
                    Text("\(linked) linked · \(pending) need review · \(blanks) without strains")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .task(id: LoadKey(run: run, revision: revision)) { await reload(run) }
    }

    @ViewBuilder private var associationContent: some View {
        if loading {
            ProgressView().controlSize(.small)
        } else if let failed {
            Label(failed, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        } else if let associations {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(associations.groups) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(group.name).fontWeight(.medium)
                            Spacer()
                            if let strain = group.strainID {
                                Button(strain) { openLibraryRecord(strain.lowercased()) }.buttonStyle(.link)
                            } else if let candidate = group.candidateStrainID {
                                Text("Suggested \(candidate)").foregroundStyle(.secondary)
                            }
                        }
                        ForEach(group.wells.indices, id: \.self) { index in
                            Text(group.wells[index].display)
                        }
                        if !group.treatment.isEmpty { Text(group.treatment) }
                        if let reason = group.reason { Text(reason).foregroundStyle(.orange) }
                        if !group.evidence.isEmpty { Text(group.evidence).foregroundStyle(.secondary) }
                        Divider()
                    }
                    .font(.callout).textSelection(.enabled)
                }
            }
        } else {
            Text("No strain associations have been recorded for this run.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func reload(_ run: String) async {
        loading = true
        failed = nil
        associations = nil
        defer { if !Task.isCancelled { loading = false } }
        do {
            let reply = try await send(ExperimentRecordRequest(action: "strain_associations", run: run))
            guard !Task.isCancelled else { return }
            associations = reply.strainAssociations
        } catch {
            if !Task.isCancelled { failed = error.localizedDescription }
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
