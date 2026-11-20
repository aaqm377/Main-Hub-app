import SwiftUI

struct SetupRequest: Encodable {
    let action: String
    var mode: String? = nil
    var date: String? = nil
    var family: String? = nil
    var source: String? = nil
    var plateFormat: Int? = nil
    var plateCount: Int? = nil
    var plateType: String? = nil
    var plate: Int? = nil
    var wells: [String]? = nil
    var values: [String: String]? = nil
    var modules: [String: String]? = nil
    var analysis: [String]? = nil
    var yaml: String? = nil
    var conditionRows: [[String: String]]? = nil
    var token: String? = nil
}

struct SetupReply: Decodable {
    struct Module: Decodable, Identifiable {
        let id: String
        let label: String
        let stage: String
    }
    struct Plate: Decodable, Identifiable {
        struct Cell: Decodable, Identifiable {
            let well: String
            let text: String
            let summary: String
            let color: String?
            var id: String { well }
        }
        let number: Int
        let kind: String
        let cells: [Cell]
        var id: Int { number }
    }
    struct Sheet: Decodable, Identifiable {
        let name: String
        let rows: [[String]]
        var id: String { name }
    }
    var sources: [String]?
    var modules: [Module]?
    var layoutFields: [String]?
    var conditionColumns: [String]?
    var plates: [Plate]?
    var name: String?
    var conditionRows: [[String: String]]?
    var yaml: String?
    var sheets: [Sheet]?
    var token: String?
    var saved: String?
}

struct SetupWorkspace: View {
    let workspace: URL?
    let send: (SetupRequest) async throws -> SetupReply
    @State private var catalog = SetupReply()
    @State private var draft = SetupReply()
    @State private var stage = "Start"
    @State private var mode = "new"
    @State private var date = Self.today()
    @State private var family = ""
    @State private var source = ""
    @State private var format = 96
    @State private var plateCount = 1
    @State private var plateType = "Exposure"
    @State private var plate = 1
    @State private var selection: Set<String> = []
    @State private var fields: [String: String] = [:]
    @State private var checked: Set<String> = []
    @State private var rows: [[String: String]] = []
    @State private var modules: [String: String] = [:]
    @State private var analysis: [String] = []
    @State private var nextAnalysis = ""
    @State private var yaml = ""
    @State private var preview = SetupReply()
    @State private var confirm = false
    @State private var busy = false
    @State private var status = ""

    private static func today() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyMMdd"
        return formatter.string(from: .now)
    }

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 5) {
                Text("Setup Stages").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.bottom, 5)
                ForEach(["Start", "Conditions", "Plate layout", "Configuration", "Review & save"], id: \.self) { label in
                    Button { stage = label } label: {
                        Label(label, systemImage: stage == label ? "circle.inset.filled" : "circle")
                            .fontWeight(stage == label ? .semibold : .regular)
                            .foregroundStyle(stage == label ? Color.accentColor : Color.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(
                                stage == label ? Color.accentColor.opacity(0.12) : .clear,
                                in: .rect(cornerRadius: 7)
                            )
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(stage == label ? .isSelected : [])
                    .disabled(label != "Start" && draft.name == nil)
                }
                Spacer()
            }
            .padding(12)
            .frame(width: 168)
            .background(Color(nsColor: .controlBackgroundColor))
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(stage).font(.title2.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        if let name = draft.name {
                            Text(name).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    if workspace == nil {
                        Text("Open an experiments workspace first.")
                    } else {
                        switch stage {
                        case "Conditions": conditionTable(editable: true)
                        case "Plate layout": plateView
                        case "Configuration": configuration
                        case "Review & save": review
                        default: start
                        }
                    }
                }.disabled(busy).frame(maxWidth: .infinity, alignment: .leading).padding(22)
                if busy { ProgressView().controlSize(.small) }
                if !status.isEmpty {
                    Text(status).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
                }
            }
        }
        .task(id: workspace) {
            draft = SetupReply()
            stage = "Start"
            preview = SetupReply()
            guard workspace != nil else { catalog = SetupReply(); return }
            await perform { catalog = try await send(SetupRequest(action: "catalog")) }
        }
        .onChange(of: yaml) { _, _ in preview = SetupReply() }
        .onChange(of: rows) { _, _ in preview = SetupReply() }
        .confirmationDialog("Save this experiment setup?", isPresented: $confirm) {
            Button("Save Experiment Setup") {
                Task {
                    await perform {
                        let result = try await send(SetupRequest(action: "save", token: preview.token))
                        status = "Saved \(result.saved ?? "")"
                        preview = SetupReply()
                        catalog = try await send(SetupRequest(action: "catalog"))
                    }
                }
            }
        }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Mode", selection: $mode) { Text("New run").tag("new"); Text("Clone run").tag("clone") }
            TextField("Run date (YYMMDD)", text: $date)
            TextField(mode == "clone" ? "Family (optional)" : "Family", text: $family)
            if mode == "clone" {
                Picker("Source", selection: $source) {
                    Text("Choose a source").tag("")
                    ForEach(catalog.sources ?? [], id: \.self) { Text($0).tag($0) }
                }
            } else {
                Picker("Plate format", selection: $format) {
                    ForEach([6, 12, 24, 48, 96], id: \.self) { Text(String($0)).tag($0) }
                }
                Stepper("Plates: \(plateCount)", value: $plateCount, in: 1...24)
                Picker("Plate type", selection: $plateType) {
                    Text("Exposure").tag("Exposure"); Text("Readout").tag("Readout")
                }
            }
            Button("Create Setup Draft") {
                Task {
                    await perform {
                        draft = try await send(SetupRequest(action: "start", mode: mode, date: date, family: family,
                                                           source: source, plateFormat: format, plateCount: plateCount,
                                                           plateType: plateType))
                        plate = 1
                        selection = []
                        rows = draft.conditionRows ?? []
                        yaml = draft.yaml ?? ""
                        preview = SetupReply()
                        stage = "Conditions"
                    }
                }
            }.buttonStyle(.borderedProminent).disabled(mode == "clone" && source.isEmpty)
        }.textFieldStyle(.roundedBorder)
    }

    private func conditionTable(editable: Bool) -> some View {
        VStack(alignment: .leading) {
            Text("Condition plan").font(.headline)
            ScrollView(.horizontal) {
                Grid(alignment: .leading) {
                    GridRow {
                        ForEach(catalog.conditionColumns ?? [], id: \.self) { Text($0).font(.caption.bold()).frame(width: 130, alignment: .leading) }
                    }
                    ForEach(rows.indices, id: \.self) { index in
                        if editable || rows[index].values.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                            GridRow {
                                ForEach(catalog.conditionColumns ?? [], id: \.self) { key in
                                    if editable {
                                        TextField(key, text: Binding(get: { rows[index][key] ?? "" },
                                                                    set: { rows[index][key] = $0 }))
                                            .textFieldStyle(.roundedBorder).frame(width: 130)
                                    } else {
                                        Text(rows[index][key] ?? "").frame(width: 130, alignment: .leading)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if editable { Button("Add Condition Row") { rows.append([:]) } }
        }
    }

    private var plateView: some View {
        VStack(alignment: .leading, spacing: 10) {
            if rows.contains(where: { $0.values.contains(where: { !$0.isEmpty }) }) {
                conditionTable(editable: false)
            }
            Picker("Plate", selection: $plate) {
                ForEach(draft.plates ?? []) { item in Text("Plate \(item.number) · \(item.kind)").tag(item.number) }
            }.onChange(of: plate) { _, _ in selection = [] }
            if let current = draft.plates?.first(where: { $0.number == plate }), let last = current.cells.last,
               let columns = Int(last.well.drop(while: \.isLetter)), columns > 0 {
                ScrollView(.horizontal) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(85)), count: columns)) {
                        ForEach(current.cells) { cell in
                            Button {
                                if selection.contains(cell.well) { selection.remove(cell.well) }
                                else { selection.insert(cell.well) }
                            } label: {
                                VStack {
                                    Text(cell.well).font(.caption.bold())
                                    if cell.text != cell.well { Text(cell.text).font(.caption2).lineLimit(3) }
                                }.frame(width: 80, height: 54)
                            }.buttonStyle(.borderedProminent)
                                .tint(selection.contains(cell.well) ? .accentColor : .secondary)
                                .help(cell.summary)
                        }
                    }
                }
                HStack {
                    Button("Select All Wells") { selection = Set(current.cells.map(\.well)) }
                    Button("Clear Selection") { selection = [] }
                    Text("\(selection.count) selected").foregroundStyle(.secondary)
                }
            }
            ForEach(catalog.layoutFields ?? [], id: \.self) { field in
                HStack {
                    Toggle(field.replacingOccurrences(of: "_", with: " "), isOn: Binding(
                        get: { checked.contains(field) }, set: { enabled in
                            if enabled { checked.insert(field) } else { checked.remove(field) }
                        }))
                    TextField(field, text: Binding(get: { fields[field] ?? "" }, set: { fields[field] = $0 }))
                        .textFieldStyle(.roundedBorder).disabled(!checked.contains(field))
                }
            }
            Button("Apply to Wells") {
                Task {
                    await perform {
                        draft = try await send(SetupRequest(action: "edit_wells", plate: plate,
                                                           wells: selection.sorted(), values: fieldsForWells))
                        preview = SetupReply()
                    }
                }
            }.disabled(selection.isEmpty || checked.isEmpty)
        }
    }

    private var fieldsForWells: [String: String] {
        Dictionary(uniqueKeysWithValues: checked.map { ($0, fields[$0] ?? "") })
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(["data_import", "df_transform", "plotting"], id: \.self) { key in
                Picker(key.replacingOccurrences(of: "_", with: " "), selection: Binding(
                    get: { modules[key] ?? "" }, set: { modules[key] = $0 })) {
                    Text("Choose a module").tag("")
                    ForEach((catalog.modules ?? []).filter { $0.stage == key }) { Text($0.label).tag($0.id) }
                }
            }
            HStack {
                Picker("Analysis step", selection: $nextAnalysis) {
                    Text("Optional").tag("")
                    ForEach((catalog.modules ?? []).filter { $0.stage == "data_analysis" }) { Text($0.label).tag($0.id) }
                }
                Button("Add") { analysis.append(nextAnalysis) }.disabled(nextAnalysis.isEmpty)
            }
            ForEach(analysis.indices, id: \.self) { index in
                HStack {
                    Text("\(index + 1). " + ((catalog.modules ?? []).first { $0.id == analysis[index] }?.label ?? analysis[index]))
                    Button("Remove") { analysis.remove(at: index) }
                }
            }
            Button("Build YAML") {
                Task {
                    await perform {
                        let result = try await send(SetupRequest(action: "build_yaml", modules: modules, analysis: analysis))
                        yaml = result.yaml ?? ""
                    }
                }
            }.disabled(modules.values.filter { !$0.isEmpty }.count != 3)
            Text("master_config.yaml").font(.headline)
            TextEditor(text: $yaml).font(.system(.body, design: .monospaced)).frame(minHeight: 300)
        }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("Generate Workbook Preview") {
                Task {
                    await perform {
                        preview = SetupReply()
                        preview = try await send(SetupRequest(action: "preview", yaml: yaml, conditionRows: rows))
                    }
                }
            }.disabled(yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ForEach(preview.sheets ?? []) { sheet in
                DisclosureGroup(sheet.name) {
                    ScrollView(.horizontal) {
                        Grid(alignment: .topLeading, horizontalSpacing: 8, verticalSpacing: 6) {
                            ForEach(sheet.rows.indices, id: \.self) { row in
                                GridRow {
                                    ForEach(sheet.rows[row].indices, id: \.self) { col in
                                        Text(sheet.rows[row][col]).font(.caption)
                                            .frame(width: 110, alignment: .leading)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Button("Save Experiment Setup…") { confirm = true }
                .buttonStyle(.borderedProminent).disabled(preview.token == nil)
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
