import SwiftUI

struct RunConditionTarget: Equatable {
    let run: String
    let condition: String
    private let visit = UUID()
}

struct RunConditions: Decodable {
    let rows: [ConditionRow]
    let warning: String?
    let reviewRevision: String?
}

struct StrainExperiments: Decodable {
    struct Run: Decodable, Identifiable {
        let id: String
        let rows: [ConditionRow]
    }

    let runs: [Run]
    let warnings: [String]
}

struct ConditionRow: Decodable, Identifiable {
    struct Strain: Decodable {
        let id: String
        let code: String
        let available: Bool
    }

    struct Plasmid: Decodable, Identifiable {
        let id: String
        let name: String
        let roles: [String]
        let available: Bool
    }

    let id: String
    let condition: [String: String]
    let wells: [RecordStrainAssociations.Plate]
    let host: String?
    let strain: Strain?
    let status: String?
    let plasmids: [Plasmid]?
    let note: String?

    var name: String { condition["condition"] ?? "—" }
    var reporter: String { condition["reporter"] ?? "—" }

    var parameters: String {
        let values = ["parameter_1", "parameter_2"].compactMap { key -> String? in
            let name = condition[key, default: ""]
            let value = condition[key + "_value", default: ""]
            let unit = condition[key + "_units", default: ""]
            let measurement = unit.hasPrefix("%") && !value.isEmpty ? value + unit : joined([value, unit])
            let parameter = joined([name, measurement])
            return parameter.isEmpty ? nil : parameter
        }
        return joined(values + [condition["Legacy treatment or extra source text", default: ""]], by: "\n")
    }

    var setup: String {
        joined(["selection", "control", "reference"].compactMap { key in
            condition[key].map { "\(key.capitalized) · \($0)" }
        }, by: "\n")
    }

    private func joined(_ parts: [String], by separator: String = " ") -> String {
        parts.filter { !$0.isEmpty }.joined(separator: separator)
    }
}

struct RunConditionTable: View {
    let run: String
    let target: RunConditionTarget?
    let refresh: Int
    let send: (ExperimentRecordRequest) async throws -> ExperimentRecordReply
    let openLibraryRecord: (String) -> Void

    @State private var result: RunConditions?
    @State private var error: String?
    @State private var match: Match?
    @State private var savedMatches = 0

    private struct Match: Identifiable {
        let row: ConditionRow
        let revision: String
        var id: String { row.id }
    }

    private struct LoadKey: Equatable {
        let refresh: Int
        let savedMatches: Int
    }

    private let columns = [("Condition", 145.0), ("Reporter", 142.0), ("Host", 125.0), ("Strain", 130.0),
                           ("Plasmids", 225.0), ("Parameters", 175.0), ("Setup", 130.0), ("Plate and wells", 175.0)]

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView("Couldn’t load conditions", systemImage: "exclamationmark.circle",
                                       description: Text(error))
            } else if let result {
                VStack(alignment: .leading, spacing: 8) {
                    if let warning = result.warning {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange).padding(.horizontal)
                    }
                    if let target, target.run == run, !result.rows.contains(where: { $0.id == target.condition }) {
                        Text("The linked condition is no longer in the saved layout.")
                            .font(.callout).foregroundStyle(.secondary).padding(.horizontal)
                    }
                    if result.rows.isEmpty {
                        ContentUnavailableView("No saved conditions", systemImage: "tablecells",
                                               description: Text("Condition groups appear here when this run has a saved plate layout."))
                    } else {
                        table(result.rows)
                    }
                }.padding(.vertical, 6)
            } else {
                ProgressView("Loading conditions…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: LoadKey(refresh: refresh, savedMatches: savedMatches)) {
            error = nil
            do {
                let reply = try await send(ExperimentRecordRequest(action: "conditions", run: run))
                if !Task.isCancelled { result = reply.conditions }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .background {
            GeometryReader { workspace in
                Color.clear.sheet(item: $match) { match in
                    ConditionStrainReview(run: run, row: match.row, revision: match.revision, send: send) {
                        savedMatches += 1
                        self.match = nil
                    }
                    .frame(width: workspace.size.width, height: workspace.size.height)
                }
            }
        }
    }

    private func table(_ rows: [ConditionRow]) -> some View {
        ScrollViewReader { proxy in
            ScrollView([.horizontal, .vertical]) {
                Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                    conditionHeaders(columns)
                    ForEach(rows) { row in
                        GridRow {
                            conditionCell(row.name, width: columns[0].1)
                            conditionCell(row.reporter, width: columns[1].1)
                            conditionCell(row.host ?? "", width: columns[2].1)
                            VStack(alignment: .leading, spacing: 3) {
                                if let strain = row.strain {
                                    catalogLink(strain.code, available: strain.available) { openLibraryRecord(strain.id) }
                                } else if row.status == "noStrain" {
                                    Text("No strain").foregroundStyle(.secondary)
                                } else {
                                    Text("Needs review").foregroundStyle(.orange)
                                    if let revision = result?.reviewRevision {
                                        Button("Match Strain…") { match = Match(row: row, revision: revision) }
                                            .buttonStyle(.link)
                                    }
                                }
                                if let note = row.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                            }.conditionColumn(width: columns[3].1)
                            VStack(alignment: .leading, spacing: 4) {
                                if let plasmids = row.plasmids, !plasmids.isEmpty {
                                    ForEach(plasmids) { plasmid in
                                        catalogLink(plasmid.name, available: plasmid.available) { openLibraryRecord(plasmid.id) }
                                        if !plasmid.roles.isEmpty {
                                            Text(plasmid.roles.map { $0.capitalized }.joined(separator: " / "))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                } else {
                                    Text("—").foregroundStyle(.secondary)
                                }
                            }.conditionColumn(width: columns[4].1)
                            conditionCell(row.parameters, width: columns[5].1)
                            conditionCell(row.setup, width: columns[6].1)
                            conditionWells(row, width: columns[7].1)
                        }
                        .background(target?.run == run && target?.condition == row.id
                                    ? Color.accentColor.opacity(0.16) : Color.clear)
                        .id(row.id)
                        Divider()
                    }
                }.padding(.horizontal, 12)
            }
            .onChange(of: target, initial: true) { _, target in scroll(to: target, rows: rows, proxy: proxy) }
            .onChange(of: rows.map(\.id)) { _, _ in scroll(to: target, rows: rows, proxy: proxy) }
        }
    }

    private func scroll(to target: RunConditionTarget?, rows: [ConditionRow], proxy: ScrollViewProxy) {
        guard let target, target.run == run, rows.contains(where: { $0.id == target.condition }) else { return }
        proxy.scrollTo(target.condition, anchor: .center)
    }

    @ViewBuilder private func catalogLink(_ label: String, available: Bool, open: @escaping () -> Void) -> some View {
        if available {
            Button(action: open) { Text(label).multilineTextAlignment(.leading) }.buttonStyle(.link)
        } else {
            Text(label)
        }
    }
}

private struct ConditionStrainReview: View {
    let run: String
    let row: ConditionRow
    let revision: String
    let send: (ExperimentRecordRequest) async throws -> ExperimentRecordReply
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selections: [String: SetupStrainSelection] = [:]
    @State private var saving = false
    @State private var error: String?

    private var group: SetupStrainGroup {
        SetupStrainGroup(id: row.id, condition: row.condition["condition", default: ""],
                         reporter: row.condition["reporter", default: ""],
                         wells: row.wells.map { .init(plate: $0.plate, wells: $0.wells) },
                         host: row.host)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Match Strain").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(run).font(.caption.monospaced()).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !row.parameters.isEmpty { Text(row.parameters).font(.callout).textSelection(.enabled) }
                    SetupStrainTable(groups: [group], selections: $selections, send: request, asForm: true)
                        .disabled(saving)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            if let error { Text(error).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.disabled(saving)
                Button("Save Match") { Task { await save() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(saving || (selections[row.id]?.strainID == nil && selections[row.id]?.noStrain != true))
            }
        }.padding(22)
    }

    private func request(_ setup: SetupRequest) async throws -> SetupReply {
        let reply = try await send(ExperimentRecordRequest(action: "match_condition", run: run, revision: revision,
                                                          conditionID: row.id, strainSetup: setup))
        return reply.strainSetup ?? SetupReply()
    }

    private func save() async {
        saving = true
        defer { saving = false }
        error = nil
        do {
            _ = try await request(SetupRequest(action: "strain_save", strainGroup: row.id,
                                               strainSelection: selections[row.id]))
            onSaved()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct StrainExperimentTable: View {
    let strain: String
    let send: (LibraryRequest) async throws -> LibraryReply
    let openCondition: (String, String) -> Void

    @State private var result: StrainExperiments?
    @State private var error: String?
    @State private var query = ""

    private let columns = [("Condition", 145.0), ("Reporter", 142.0), ("Parameters", 190.0),
                           ("Setup", 130.0), ("Plate and wells", 175.0)]

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView("Couldn’t load experiments", systemImage: "exclamationmark.circle",
                                       description: Text(error))
            } else if let result {
                VStack(alignment: .leading, spacing: 8) {
                    if !result.warnings.isEmpty {
                        DisclosureGroup("Some plate layouts could not be checked") {
                            Text(result.warnings.joined(separator: "\n")).textSelection(.enabled)
                        }.font(.caption).foregroundStyle(.orange).padding(.horizontal)
                    }
                    if result.runs.isEmpty {
                        ContentUnavailableView("No linked experiments", systemImage: "tablecells",
                                               description: Text("Confirmed uses of this strain will appear here."))
                    } else {
                        HStack {
                            TextField("Search experimental conditions", text: $query)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 380)
                                .help("Search run names, conditions, reporters, parameters, and wells.")
                            if !query.isEmpty {
                                Button { query = "" } label: {
                                    Label("Clear condition search", systemImage: "xmark.circle.fill")
                                }.labelStyle(.iconOnly).buttonStyle(.plain)
                            }
                            Spacer()
                        }.padding(.horizontal, 12)
                        let runs = filteredRuns(result.runs)
                        if runs.isEmpty {
                            ContentUnavailableView("No matching conditions", systemImage: "magnifyingglass",
                                                   description: Text("Try another condition, parameter, or run name."))
                        } else {
                            table(runs)
                        }
                    }
                }.padding(.vertical, 6)
            } else {
                ProgressView("Loading experiments…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: strain) {
            result = nil
            error = nil
            query = ""
            do {
                let reply = try await send(LibraryRequest(action: "strain_experiments", id: strain))
                if !Task.isCancelled { result = reply.strainExperiments }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func filteredRuns(_ runs: [StrainExperiments.Run]) -> [StrainExperiments.Run] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return runs }
        return runs.compactMap { run in
            let matches = run.rows.filter { row in
                let text = [run.id, row.parameters, row.parameters.filter { !$0.isWhitespace }]
                    + Array(row.condition.values) + row.wells.map(\.display)
                return matchesLibrarySearch(query, in: text.joined(separator: "\n"))
            }
            return matches.isEmpty ? nil : StrainExperiments.Run(id: run.id, rows: matches)
        }
    }

    private func table(_ runs: [StrainExperiments.Run]) -> some View {
        ScrollView([.horizontal, .vertical]) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                conditionHeaders(columns)
                ForEach(runs) { run in
                    GridRow {
                        Text(run.id).font(.callout.monospaced().weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(7)
                            .background(.quaternary).gridCellColumns(columns.count)
                    }
                    ForEach(run.rows) { row in
                        GridRow {
                            let label = row.name == "—" ? "Open condition" : row.name
                            Button { openCondition(run.id, row.id) } label: {
                                Text(label).multilineTextAlignment(.leading)
                            }.buttonStyle(.link)
                             .accessibilityLabel("Open \(label) in \(run.id)")
                             .conditionColumn(width: columns[0].1)
                            conditionCell(row.reporter, width: columns[1].1)
                            conditionCell(row.parameters, width: columns[2].1)
                            conditionCell(row.setup, width: columns[3].1)
                            conditionWells(row, width: columns[4].1)
                        }
                        Divider()
                    }
                }
            }.padding(.horizontal, 12)
        }
    }
}

private func conditionHeaders(_ columns: [(String, Double)]) -> some View {
    GridRow {
        ForEach(columns, id: \.0) { title, width in
            Text(title).font(.caption.weight(.semibold)).accessibilityAddTraits(.isHeader)
                .conditionColumn(width: width)
        }
    }.background(.quaternary)
}

private func conditionCell(_ text: String, width: Double) -> some View {
    Text(text.isEmpty ? "—" : text).textSelection(.enabled).conditionColumn(width: width)
}

private func conditionWells(_ row: ConditionRow, width: Double) -> some View {
    conditionCell(row.wells.map(\.display).joined(separator: "\n"), width: width)
}

private extension View {
    func conditionColumn(width: Double) -> some View {
        self.font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width - 16, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
    }
}
