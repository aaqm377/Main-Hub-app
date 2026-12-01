import AppKit
import SwiftUI

struct ResultsRequest: Encodable {
    let action: String
    let run: String
    var table: String? = nil
    var query: String? = nil
    var page: Int? = nil
}

struct ResultsReply: Decodable {
    struct File: Decodable, Identifiable {
        let id: String
        let label: String
        let kind: String
        let size: String
    }
    struct TableChoice: Decodable, Identifiable {
        let id: String
        let label: String
    }
    struct Plate: Decodable, Identifiable {
        struct Row: Decodable {
            struct Cell: Decodable {
                let well: String
                let value: String
                let fill_color: String?
                let text_color: String?
            }
            let label: String
            let cells: [Cell]
        }
        let name: String
        let title: String
        let column_headers: [String]
        let rows: [Row]
        var id: String { name }
    }
    var status: String?
    var path: String?
    var report: String?
    var summary: [String]?
    var warnings: [String]?
    var plots: [GalleryPlot]?
    var files: [File]?
    var tables: [TableChoice]?
    var plates: [Plate]?
    var columns: [String]?
    var rows: [[String]]?
    var count: Int?
    var page: Int?
}

struct ResultsBrowser: View {
    let run: String
    let send: (ResultsRequest) async throws -> ResultsReply
    @State private var overview = ResultsReply()
    @State private var table = ResultsReply()
    @State private var tableID = ""
    @State private var query = ""
    @State private var page = 0
    @State private var section = "Summary"
    @State private var status = ""
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if run.isEmpty {
                    Text("Select a run to browse its results.")
                } else {
                    Button("Refresh Results") { Task { await loadOverview() } }.disabled(busy)
                    Picker("Results section", selection: $section) {
                        ForEach(["Summary", "Tables", "Plate setup", "Files"], id: \.self) { Text($0).tag($0) }
                    }.pickerStyle(.segmented)
                    if busy { ProgressView().controlSize(.small) }
                    if !status.isEmpty { Text(status) }
                    switch section {
                    case "Tables": tables
                    case "Plate setup": plates
                    case "Files": files
                    default: summary
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .task(id: run) { await loadOverview() }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let state = overview.status { Text(state).font(.headline) }
            ForEach(overview.summary ?? [], id: \.self) { Text($0) }
            ForEach(overview.warnings ?? [], id: \.self) { Text($0).foregroundStyle(.orange) }
            HStack {
                if let folder = overview.path {
                    Button("Open Run Folder") { open(folder) }
                }
                if let report = overview.report {
                    Button("Open Portable Report") { open(report) }
                }
                Button("Generate Report") {
                    Task {
                        await perform {
                            let result = try await send(ResultsRequest(action: "report", run: run))
                            overview.report = result.path
                            if let path = result.path { open(path) }
                        }
                    }
                }.disabled(busy || overview.path == nil)
            }
        }
    }

    private var files: some View {
        ForEach(overview.files ?? []) { file in
            HStack {
                Button(file.label) { open(file.id) }.buttonStyle(.link)
                Spacer()
                Text("\(file.kind) · \(file.size)").foregroundStyle(.secondary)
            }
        }
    }

    private var plates: some View {
        ForEach(overview.plates ?? []) { plate in
            DisclosureGroup(plate.title) {
                ScrollView(.horizontal) {
                    Grid(alignment: .topLeading, horizontalSpacing: 2, verticalSpacing: 2) {
                        GridRow {
                            Text("Row")
                            ForEach(plate.column_headers, id: \.self) { Text($0) }
                        }
                        ForEach(plate.rows.indices, id: \.self) { index in
                            GridRow {
                                Text(plate.rows[index].label)
                                ForEach(plate.rows[index].cells, id: \.well) { cell in
                                    Text(cell.value).font(.caption).padding(4)
                                        .frame(width: 160, height: 95, alignment: .topLeading)
                                        .foregroundStyle(color(cell.text_color) ?? .primary)
                                        .background(color(cell.fill_color) ?? .secondary.opacity(0.08))
                                        .help(cell.well)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var tables: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Table", selection: $tableID) {
                Text("Choose a table").tag("")
                ForEach(overview.tables ?? []) { Text($0.label).tag($0.id) }
            }.onChange(of: tableID) { _, _ in Task { await loadTable(0) } }
            HStack {
                TextField("Search rows", text: $query).onSubmit { Task { await loadTable(0) } }
                Button("Search") { Task { await loadTable(0) } }
            }.disabled(tableID.isEmpty || busy)
            if let count = table.count {
                HStack {
                    Button("Previous") { Task { await loadTable(page - 1) } }.disabled(page == 0 || busy)
                    Text("\(count) rows · Page \(page + 1)")
                    Button("Next") { Task { await loadTable(page + 1) } }.disabled((page + 1) * 50 >= count || busy)
                }
            }
            if let columns = table.columns, let rows = table.rows {
                ScrollView(.horizontal) {
                    Grid(alignment: .topLeading, horizontalSpacing: 12) {
                        GridRow { ForEach(columns, id: \.self) { Text($0).font(.caption.bold()).frame(width: 135, alignment: .leading) } }
                        ForEach(rows.indices, id: \.self) { index in
                            GridRow {
                                ForEach(rows[index].indices, id: \.self) { col in
                                    Text(rows[index][col]).font(.caption).textSelection(.enabled)
                                        .frame(width: 135, alignment: .leading)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func color(_ value: String?) -> Color? {
        guard let value, let hex = UInt32(value.dropFirst(), radix: 16) else { return nil }
        return Color(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                     blue: Double(hex & 255) / 255)
    }

    private func open(_ path: String) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }

    @MainActor private func loadOverview() async {
        overview = ResultsReply()
        table = ResultsReply()
        tableID = ""
        guard !run.isEmpty else { return }
        await perform {
            let result = try await send(ResultsRequest(action: "overview", run: run))
            if !Task.isCancelled { overview = result }
        }
    }

    @MainActor private func loadTable(_ requested: Int) async {
        guard !tableID.isEmpty else { table = ResultsReply(); return }
        await perform {
            table = try await send(ResultsRequest(action: "table", run: run, table: tableID,
                                                  query: query, page: requested))
            page = table.page ?? 0
        }
    }

    @MainActor private func perform(_ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        status = ""
        defer { busy = false }
        do { try await work() }
        catch { status = error.localizedDescription }
    }
}
