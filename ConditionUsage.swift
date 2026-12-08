import SwiftUI

struct RunConditionTarget: Equatable {
    let run: String
    let condition: String
    private let visit = UUID()
}

struct RunConditions: Decodable {
    let rows: [ConditionRow]
    let warning: String?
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
        let host: String?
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

    private let columns = [("Condition", 145.0), ("Reporter", 142.0), ("Strain", 130.0),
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
        .task(id: refresh) {
            error = nil
            do {
                let reply = try await send(ExperimentRecordRequest(action: "conditions", run: run))
                if !Task.isCancelled { result = reply.conditions }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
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
                            VStack(alignment: .leading, spacing: 3) {
                                if let strain = row.strain {
                                    catalogLink(strain.code, available: strain.available) { openLibraryRecord(strain.id) }
                                    if let host = strain.host, !host.isEmpty {
                                        Text(host).foregroundStyle(.secondary)
                                    }
                                } else if row.status == "noStrain" {
                                    Text("No strain").foregroundStyle(.secondary)
                                } else {
                                    Text("Needs review").foregroundStyle(.orange)
                                }
                                if let note = row.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                            }.conditionColumn(width: columns[2].1)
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
                            }.conditionColumn(width: columns[3].1)
                            conditionCell(row.parameters, width: columns[4].1)
                            conditionCell(row.setup, width: columns[5].1)
                            conditionWells(row, width: columns[6].1)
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

struct StrainExperimentTable: View {
    let strain: String
    let send: (LibraryRequest) async throws -> LibraryReply
    let openCondition: (String, String) -> Void

    @State private var result: StrainExperiments?
    @State private var error: String?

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
                        table(result.runs)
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
            do {
                let reply = try await send(LibraryRequest(action: "strain_experiments", id: strain))
                if !Task.isCancelled { result = reply.strainExperiments }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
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
