import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SetupRequest: Encodable {
    let action: String
    var mode: String? = nil
    var flow: Bool? = nil
    var flowOptions: [String: Bool]? = nil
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
    var name: String? = nil
    var confirmed: Bool? = nil
    var overwriteName: String? = nil
    var preset: String? = nil
    var strainGroup: String? = nil
    var strainSelection: SetupStrainSelection? = nil
    var strainSelections: [String: SetupStrainSelection]? = nil
}

struct SetupReply: Decodable {
    struct Module: Decodable, Identifiable {
        let id: String
        let label: String
        let stage: String
        let description: String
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
        let fills: [[String?]]?
        var id: String { name }

        func fill(row: Int, column: Int) -> String? {
            guard let fills, fills.indices.contains(row), fills[row].indices.contains(column) else { return nil }
            return fills[row][column]
        }
    }
    var sources: [String]?
    var editSources: [String]?
    var mode: String?
    var message: String?
    var selectedPlate: Int?
    var wellValues: [String: String]?
    var renamed: String?
    var changes: [String]?
    var families: [String]?
    var conditionMarkdown: String?
    var conditionCSV: String?
    var flowOptions: [String: Bool]?
    var modules: [Module]?
    var defaultModules: [String: String]?
    var layoutFields: [String]?
    var layoutChoices: [String: [String]]?
    var conditionColumns: [String]?
    var plates: [Plate]?
    var name: String?
    var conditionRows: [[String: String]]?
    var yaml: String?
    var sheets: [Sheet]?
    var token: String?
    var saved: String?
    var strainGroups: [SetupStrainGroup]?
    var strainSelections: [String: SetupStrainSelection]?
    var strainPlasmids: [SetupStrainPlasmid]?
    var strainHosts: [String]?
    var strainMatches: [SetupStrainMatch]?
    var strainDirectory: [SetupLibraryStrain]?
    var createdLibraryID: String?
}

struct SetupWorkspace: View {
    let workspace: URL?
    let selectedRun: String
    let revision: Int
    let send: (SetupRequest) async throws -> SetupReply
    let onSaved: (String) -> Void
    let onRenamed: (String) -> Void
    @State private var catalog = SetupReply()
    @State private var draft = SetupReply()
    @State private var stage = "Start"
    @State private var mode = "new"
    @State private var flow = false
    @State private var flowHistograms = true
    @State private var flowViolins = true
    @State private var flowRatio = true
    private var flowOptions: [String: Bool] {
        ["histograms": flowHistograms, "violins": flowViolins, "include_ratio": flowRatio]
    }
    @State private var date = Self.today()
    @State private var family = ""
    @State private var source = ""
    @State private var format = 96
    @State private var plateCount = 1
    @State private var plateType = "Readout"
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
    @State private var overwriteName = ""
    @State private var renameName = ""
    @State private var renameConfirmed = false
    @State private var renameReview = SetupReply()
    @State private var renameConfirmation = false
    @State private var removeConfirmation = false
    @State private var originalYAML = ""
    @State private var originalRows: [[String: String]] = []
    @State private var layoutModified = false
    @State private var savedRows: [[String: String]] = []
    @State private var clipboardReady = false
    @State private var newPlateType = "Exposure"
    @State private var preset = "custom"
    @State private var legacyName = ""
    @State private var legacyFormat = 96
    @State private var strainSelections: [String: SetupStrainSelection] = [:]
    @State private var originalStrainSelections: [String: SetupStrainSelection] = [:]

    private struct CatalogKey: Equatable {
        let workspace: URL?
        let revision: Int
    }

    private var editMode: Bool { draft.mode == "edit" }
    private var editIsDirty: Bool {
        layoutModified || originalYAML != yaml || originalRows != rows || originalStrainSelections != strainSelections
    }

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
            source = ""
            mode = "new"
        }
        .task(id: CatalogKey(workspace: workspace, revision: revision)) {
            guard workspace != nil else { catalog = SetupReply(); return }
            do {
                let refreshed = try await send(SetupRequest(action: "catalog"))
                if !Task.isCancelled {
                    catalog = refreshed
                    if modules.isEmpty { modules = refreshed.defaultModules ?? [:] }
                }
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
        .onChange(of: yaml) { _, _ in preview = SetupReply() }
        .onChange(of: rows) { _, _ in preview = SetupReply() }
        .onChange(of: strainSelections) { _, _ in preview = SetupReply() }
        .confirmationDialog("Remove the selected plate?", isPresented: $removeConfirmation) {
            Button("Remove Plate", role: .destructive) { layoutAction("remove_plate") }
        }
        .alert("Rename this saved run?", isPresented: $renameConfirmation) {
            Button("Rename") { commitRename() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Save this experiment setup?", isPresented: $confirm) {
            Button("Save Experiment Setup") {
                Task {
                    await perform {
                        let result = try await send(SetupRequest(action: "save", token: preview.token,
                                                                confirmed: true, overwriteName: overwriteName))
                        status = "Saved \(result.saved ?? "")"
                        preview = SetupReply()
                        originalRows = rows
                        originalYAML = yaml
                        layoutModified = false
                        if let path = result.saved {
                            onSaved(URL(fileURLWithPath: path).lastPathComponent)
                        }
                    }
                }
            }
        }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 10) {
            if mode == "new" {
                Picker("Input", selection: $flow) {
                    Text("Plate Reader").tag(false)
                    Text("Flow").tag(true)
                }.pickerStyle(.segmented)
            }
            Picker("Mode", selection: $mode) {
                Text("Start a new family").tag("new")
                Text("Clone an existing run").tag("clone")
                Text("Edit a current run").tag("edit")
            }.onChange(of: mode) { _, _ in source = "" }
            if mode != "edit" {
                TextField("Run date (YYMMDD)", text: $date)
                TextField(mode == "clone" ? "Family (optional)" : "Family", text: $family)
            }
            if mode != "new" {
                Picker("Source", selection: $source) {
                    Text("Choose a run").tag("")
                    ForEach((mode == "edit" ? catalog.editSources : catalog.sources) ?? [], id: \.self) {
                        Text($0).tag($0)
                    }
                }
            } else {
                plateFormatPicker(selection: $format)
                Stepper("Plates: \(plateCount)", value: $plateCount, in: 1...8)
                plateTypePicker("Plate type", selection: $plateType)
                if flow {
                    Text("Match numbered .fcs or .facs files in raw_data to readout wells by $WELLID.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Toggle("Histograms", isOn: $flowHistograms)
                        Toggle("Dot violins", isOn: $flowViolins)
                        Toggle("Detector ratio", isOn: $flowRatio)
                    }.toggleStyle(.checkbox)
                }
            }
            Button(mode == "edit" ? "Load Saved Run" : "Create Setup Draft") {
                Task {
                    await perform {
                        let loaded = try await send(SetupRequest(action: "start", mode: mode, flow: flow, flowOptions: flowOptions, date: date, family: family,
                                                                 source: source, plateFormat: format, plateCount: plateCount,
                                                                 plateType: plateType))
                        loadDraft(loaded)
                        if mode != "edit" { stage = "Conditions" }
                    }
                }
            }.buttonStyle(.borderedProminent).disabled(mode == "new" ? (flow && !flowHistograms && !flowViolins) : source.isEmpty)
            if editMode { renameTools }
            if draft.mode != "new" && !selectedRun.isEmpty {
                DisclosureGroup("Build master_config.yaml for the selected run") {
                    SavedConfiguration(run: selectedRun, catalog: catalog.modules ?? [],
                                       defaultModules: catalog.defaultModules ?? [:], send: send,
                                       onSaved: { onRenamed(selectedRun) })
                        .id(selectedRun)
                        .padding(.top, 8)
                }
            }
            DisclosureGroup("Additional tools") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Experiment name", text: $legacyName)
                    plateFormatPicker(selection: $legacyFormat)
                    Button("Launch Legacy Plate Designer") {
                        Task {
                            await perform {
                                let result = try await send(SetupRequest(action: "legacy", family: legacyName,
                                                                         plateFormat: legacyFormat))
                                status = result.message ?? ""
                            }
                        }
                    }.disabled(legacyName.isEmpty)
                }.padding(.top, 8)
            }
        }.textFieldStyle(.roundedBorder)
    }

    private func loadDraft(_ loaded: SetupReply) {
        draft = loaded
        analysis = []
        nextAnalysis = ""
        modules = catalog.defaultModules ?? [:]
        if let options = loaded.flowOptions {
            flowHistograms = options["histograms"] ?? true
            flowViolins = options["violins"] ?? true
            flowRatio = options["include_ratio"] ?? true
            for item in catalog.modules ?? [] where item.id.contains(":flow:") {
                modules[item.stage] = item.id
            }
        }
        strainSelections = loaded.strainSelections ?? [:]
        originalStrainSelections = strainSelections
        plate = 1
        selection = []
        fields = [:]
        checked = []
        rows = loaded.conditionRows ?? []
        savedRows = rows
        yaml = loaded.yaml ?? ""
        originalRows = rows
        originalYAML = yaml
        clipboardReady = false
        layoutModified = false
        preview = SetupReply()
        overwriteName = ""
        renameName = ""
        renameReview = SetupReply()
        renameConfirmed = false
    }

    private var renameTools: some View {
        GroupBox("Rename saved run") {
            VStack(alignment: .leading, spacing: 9) {
                if editIsDirty { Text("Save the current layout and YAML edits before renaming.").foregroundStyle(.secondary) }
                TextField("New name (YYMMDD_family_rN)", text: $renameName)
                    .onChange(of: renameName) { _, _ in renameReview = SetupReply(); renameConfirmed = false }
                Button("Review Rename") {
                    Task {
                        await perform {
                            renameReview = SetupReply()
                            renameReview = try await send(SetupRequest(action: "rename_preview", name: renameName))
                        }
                    }
                }.disabled(editIsDirty || renameName.isEmpty)
                if let newName = renameReview.name {
                    Text("\(draft.name ?? "") → \(newName)").font(.headline)
                    DisclosureGroup("Metadata changes") {
                        ForEach(renameReview.changes ?? [], id: \.self) { Text($0).textSelection(.enabled) }
                        if let families = renameReview.families, !families.isEmpty {
                            Text("Family dossiers: " + families.joined(separator: ", "))
                        }
                    }
                    TextField("Type the current run name", text: $overwriteName)
                    Toggle("I reviewed the rename", isOn: $renameConfirmed)
                    Button("Rename Saved Run…") { renameConfirmation = true }
                        .disabled(editIsDirty || !renameConfirmed || overwriteName != draft.name)
                }
            }.padding(6)
        }
    }

    private func commitRename() {
        Task {
            await perform {
                let renamed = try await send(SetupRequest(action: "rename", token: renameReview.token,
                                                          confirmed: renameConfirmed, overwriteName: overwriteName))
                loadDraft(renamed)
                status = renamed.message ?? ""
                if let name = renamed.renamed {
                    source = name
                    onRenamed(name)
                }
            }
        }
    }

    private func plateFormatPicker(selection: Binding<Int>) -> some View {
        Picker("Plate format", selection: selection) {
            ForEach([6, 12, 24, 48, 96], id: \.self) { Text(String($0)).tag($0) }
        }
    }

    private func plateTypePicker(_ title: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text("Exposure").tag("Exposure")
            Text("Readout").tag("Readout")
        }
    }

    private func conditionTable(editable: Bool) -> some View {
        return VStack(alignment: .leading) {
            Text("Condition plan").font(.headline)
            if editable {
                ConditionPlanTable(columns: catalog.conditionColumns ?? [], rows: $rows) {
                    Button("Save Condition Plan") { saveConditions() }
                    Button("Export Markdown…") { saveConditions(export: .plainText) }
                    Button("Export CSV…") { saveConditions(export: .commaSeparatedText) }
                }.id(draft.name)
            } else {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading) {
                        GridRow {
                            ForEach(catalog.conditionColumns ?? [], id: \.self) {
                                Text($0).font(.caption.bold()).frame(width: 130, alignment: .leading)
                            }
                        }
                        ForEach(savedRows.indices.filter { index in
                            savedRows[index].values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        }, id: \.self) { index in
                            GridRow {
                                ForEach(catalog.conditionColumns ?? [], id: \.self) { key in
                                    Text(savedRows[index][key] ?? "").frame(width: 130, alignment: .leading)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func saveConditions(export: UTType? = nil) {
        Task {
            await perform {
                let result = try await send(SetupRequest(action: "conditions", conditionRows: rows))
                if let export {
                    let csv = export == .commaSeparatedText
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [csv ? .commaSeparatedText : (UTType(filenameExtension: "md") ?? .plainText)]
                    panel.nameFieldStringValue = (draft.name ?? "condition-plan") + "-conditions." + (csv ? "csv" : "md")
                    if panel.runModal() == .OK, let url = panel.url {
                        try (csv ? result.conditionCSV : result.conditionMarkdown)?.write(to: url, atomically: true, encoding: .utf8)
                    }
                } else {
                    savedRows = result.conditionRows ?? []
                    status = "Condition plan is ready to reference in Plate layout."
                }
            }
        }
    }

    private var plateView: some View {
        VStack(alignment: .leading, spacing: 10) {
            if savedRows.contains(where: { $0.values.contains(where: { !$0.isEmpty }) }) {
                conditionTable(editable: false)
            }
            HStack {
                Picker("Plate", selection: $plate) {
                    ForEach(draft.plates ?? []) { item in Text("Plate \(item.number) · \(item.kind)").tag(item.number) }
                }.onChange(of: plate) { _, _ in selection = []; fields = [:] }
                if let current = draft.plates?.first(where: { $0.number == plate }) {
                    plateTypePicker("Type", selection: Binding(get: { current.kind }, set: { layoutAction("plate_type", type: $0) }))
                }
            }
            Text("Readout layouts receive reader data. Reader plates are numbered in readout layout order.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Manage plates") {
                HStack {
                    plateTypePicker("New plate type", selection: $newPlateType)
                    Button("Add Plate") { layoutAction("add_plate", type: newPlateType) }
                        .disabled((draft.plates?.count ?? 0) >= 8)
                    Button("Remove Selected Plate…") { removeConfirmation = true }
                        .disabled((draft.plates?.count ?? 0) <= 1)
                }.padding(.vertical, 6)
            }
            DisclosureGroup("How to select and copy wells") {
                Text("Command-click to toggle a well. Drag across a rectangle to select wells, or hold Command or Control while dragging to add a region. Use ⌘C and ⌘V while the plate is focused.")
                    .foregroundStyle(.secondary).padding(.vertical, 6)
            }
            if let current = draft.plates?.first(where: { $0.number == plate }), let last = current.cells.last,
               let columns = Int(last.well.drop(while: \.isLetter)), columns > 0 {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        ScrollView(.horizontal) {
                            NativePlateGrid(cells: current.cells, columns: columns, selected: selection,
                                            select: selectWells, copy: { layoutAction("copy") },
                                            paste: { layoutAction("paste") }).id(plate)
                        }
                        HStack {
                            Button("Select All Wells") { selectWells(Set(current.cells.map(\.well))) }
                            Button("Clear Selection") { selectWells([]) }
                            Text("\(selection.count) selected").foregroundStyle(.secondary)
                        }
                        HStack {
                            Button("Copy Wells") { layoutAction("copy") }.disabled(selection.isEmpty)
                            Button("Paste Wells") { layoutAction("paste") }.disabled(selection.isEmpty || !clipboardReady)
                        }
                    }.frame(minWidth: 235, maxWidth: .infinity)
                    Divider()
                    wellEditor.frame(width: 280, alignment: .leading)
                }
            }
            if let groups = draft.strainGroups {
                SetupStrainTable(groups: groups, selections: $strainSelections, send: send)
                    .id(draft.name)
            }
        }
    }

    private var wellEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Well Values").font(.headline)
            HStack {
                Button("Check All") { checked = Set(catalog.layoutFields ?? []) }
                Button("Uncheck All") { checked = [] }
            }
            Picker("Preset", selection: $preset) {
                Text("Custom").tag("custom")
                Text("Standard blank").tag("blank")
                Text("MG1655 WT").tag("mg1655_wt")
            }
            ForEach(catalog.layoutFields ?? [], id: \.self) { field in
                let label = field.replacingOccurrences(of: "_", with: " ").capitalized
                HStack {
                    Toggle("Apply " + label, isOn: Binding(
                        get: { checked.contains(field) }, set: { enabled in
                            if enabled { checked.insert(field) } else { checked.remove(field) }
                        })).labelsHidden().toggleStyle(.checkbox)
                    wellValue(field: field, label: label)
                        .disabled(!checked.contains(field))
                }
            }.disabled(preset != "custom")
            HStack {
                Button("Apply to Wells") { layoutAction("edit_wells") }
                    .buttonStyle(.borderedProminent)
                    .disabled(selection.isEmpty || (preset == "custom" && checked.isEmpty))
                Button("Clear Wells") { layoutAction("clear_wells") }.disabled(selection.isEmpty)
            }
        }
    }

    @ViewBuilder private func wellValue(field: String, label: String) -> some View {
        let binding = Binding(get: { fields[field] ?? "" }, set: { fields[field] = $0 })
        if let choices = catalog.layoutChoices?[field] {
            let current = binding.wrappedValue
            Picker(label, selection: binding) {
                if !choices.contains(current) {
                    Text(current).tag(current)
                }
                ForEach(choices, id: \.self) { value in
                    Text(value.isEmpty ? "Not set" : value).tag(value)
                }
            }
        } else {
            TextField(label, text: binding, prompt: Text(label))
                .accessibilityLabel(label).textFieldStyle(.roundedBorder)
        }
    }

    private func selectWells(_ wells: Set<String>) {
        selection = wells
        let currentPlate = plate
        Task {
            do {
                let result = try await send(SetupRequest(action: "select_wells", plate: currentPlate, wells: wells.sorted()))
                if selection == wells, plate == currentPlate { fields = result.wellValues ?? [:] }
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private func layoutAction(_ action: String, type: String? = nil) {
        Task {
            await perform {
                let result = try await send(SetupRequest(action: action, plateType: type, plate: plate,
                                                         wells: selection.sorted(), values: fieldsForWells, preset: preset))
                status = result.message ?? ""
                if action == "copy" {
                    clipboardReady = true
                } else {
                    draft.plates = result.plates
                    draft.strainGroups = result.strainGroups
                    let groupIDs = Set((result.strainGroups ?? []).map(\.id))
                    strainSelections = strainSelections.filter { groupIDs.contains($0.key) }
                    if let next = result.selectedPlate { plate = next }
                    if action == "add_plate" || action == "remove_plate" { selection = [] }
                    fields = result.wellValues ?? [:]
                    layoutModified = true
                    preview = SetupReply()
                    renameReview = SetupReply()
                }
            }
        }
    }

    private var fieldsForWells: [String: String] {
        Dictionary(uniqueKeysWithValues: checked.map { ($0, fields[$0] ?? "") })
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 10) {
            ConfigurationModules(catalog: (catalog.modules ?? []).filter { $0.id.contains(":flow:") == (draft.flowOptions != nil) }, modules: $modules, analysis: $analysis,
                                 nextAnalysis: $nextAnalysis)
            Button("Build YAML") {
                Task {
                    await perform {
                        let result = try await send(SetupRequest(action: "build_yaml", flowOptions: draft.flowOptions, modules: modules, analysis: analysis))
                        yaml = result.yaml ?? ""
                        status = "Built and validated the master configuration."
                    }
                }
            }.disabled(modules.values.filter { !$0.isEmpty }.count != 3)
            Text("master_config.yaml").font(.headline)
            TextEditor(text: $yaml).font(.system(.body, design: .monospaced)).frame(minHeight: 300)
            Button("Validate YAML") {
                Task {
                    await perform {
                        let result = try await send(SetupRequest(action: "validate_yaml", yaml: yaml))
                        status = result.message ?? ""
                    }
                }
            }.disabled(yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  ? "Build and validate a YAML configuration in Configuration."
                  : "A YAML draft is ready for validation.",
                  systemImage: yaml.isEmpty ? "circle" : "doc.text")
            Label(preview.token == nil ? "Review a workbook preview before saving." : "Current workbook preview generated.",
                  systemImage: preview.token == nil ? "circle" : "checkmark.circle.fill")
            Button("Generate Workbook Preview") {
                Task {
                    await perform {
                        preview = SetupReply()
                        preview = try await send(SetupRequest(action: "preview", yaml: yaml, conditionRows: rows,
                                                              strainSelections: strainSelections))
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
                                        let fill = nativePlateColor(sheet.fill(row: row, column: col))
                                        Text(sheet.rows[row][col]).font(.caption)
                                            .frame(width: 110, alignment: .leading)
                                            .padding(4)
                                            .background(fill ?? .clear)
                                            .foregroundStyle(fill == nil ? Color.primary : Color.black)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if editMode {
                TextField("Type \(draft.name ?? "the run name") to authorize overwrite", text: $overwriteName)
                    .textFieldStyle(.roundedBorder)
            }
            Button("Save Experiment Setup…") { confirm = true }
                .buttonStyle(.borderedProminent)
                .disabled(preview.token == nil || (editMode && overwriteName != draft.name))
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

private struct ConfigurationModules: View {
    let catalog: [SetupReply.Module]
    @Binding var modules: [String: String]
    @Binding var analysis: [String]
    @Binding var nextAnalysis: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach([("data_import", "Data Import"), ("df_transform", "Transform"), ("plotting", "Plotting")], id: \.0) { key, title in
                Picker(title, selection: Binding(
                    get: { modules[key] ?? "" }, set: { modules[key] = $0 })) {
                    Text(key == "data_import" ? "Choose an importer" : "Choose a module").tag("")
                    ForEach(catalog.filter { $0.stage == key }) { Text($0.label).tag($0.id) }
                }
            }
            if catalog.contains(where: { $0.stage == "data_analysis" }) {
                HStack {
                    Picker("Analysis", selection: $nextAnalysis) {
                        Text("Optional").tag("")
                        ForEach(catalog.filter { $0.stage == "data_analysis" }) { Text($0.label).tag($0.id) }
                    }
                    Button("Add") { analysis.append(nextAnalysis) }.disabled(nextAnalysis.isEmpty)
                }
            }
            ForEach(analysis.indices, id: \.self) { index in
                HStack {
                    Text("\(index + 1). " + (catalog.first { $0.id == analysis[index] }?.label ?? analysis[index]))
                    Spacer()
                    Button { analysis.swapAt(index, index - 1) } label: {
                        Label("Move Up", systemImage: "arrow.up")
                    }.labelStyle(.iconOnly).disabled(index == 0)
                    Button { analysis.swapAt(index, index + 1) } label: {
                        Label("Move Down", systemImage: "arrow.down")
                    }.labelStyle(.iconOnly).disabled(index == analysis.count - 1)
                    Button("Remove") { analysis.remove(at: index) }
                }
            }
            let selected = catalog.filter { modules.values.contains($0.id) || analysis.contains($0.id) }
            if !selected.isEmpty {
                DisclosureGroup("Selected module details") {
                    ForEach(selected) { module in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(module.label).font(.callout.bold())
                            Text(module.description).foregroundStyle(.secondary)
                        }.padding(.top, 5)
                    }
                }
            }
        }
    }
}

private struct SavedConfiguration: View {
    let run: String
    let catalog: [SetupReply.Module]
    let defaultModules: [String: String]
    let send: (SetupRequest) async throws -> SetupReply
    let onSaved: () -> Void

    @State private var modules: [String: String] = [:]
    @State private var analysis: [String] = []
    @State private var nextAnalysis = ""
    @State private var yaml = ""
    @State private var status = ""
    @State private var token: String?
    @State private var busy = false
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(run).font(.callout).foregroundStyle(.secondary)
            ConfigurationModules(catalog: catalog, modules: $modules, analysis: $analysis, nextAnalysis: $nextAnalysis)
            HStack {
                Button("Reload Saved YAML") { load("open_config") }
                Button("Build YAML") { load("build_config") }
                    .disabled(modules.values.filter { !$0.isEmpty }.count != 3)
            }
            TextEditor(text: $yaml).font(.system(.body, design: .monospaced)).frame(minHeight: 230)
            HStack {
                Button("Validate YAML") {
                    Task {
                        await perform {
                            token = nil
                            let result = try await send(SetupRequest(action: "review_config", source: run, yaml: yaml))
                            token = result.token
                            status = result.message ?? ""
                        }
                    }
                }.disabled(yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Write master_config.yaml…") { confirm = true }
                    .buttonStyle(.borderedProminent).disabled(token == nil)
            }
            if !status.isEmpty { Text(status).textSelection(.enabled) }
        }
        .disabled(busy)
        .task {
            if modules.isEmpty { modules = defaultModules }
            await perform { try await loadDraft("open_config") }
        }
        .onChange(of: yaml) { _, _ in token = nil }
        .confirmationDialog("Write the validated configuration?", isPresented: $confirm) {
            Button("Write master_config.yaml") {
                Task {
                    await perform {
                        let result = try await send(SetupRequest(action: "save_config", source: run,
                                                                 token: token, confirmed: true))
                        status = result.message ?? ""
                        token = nil
                        onSaved()
                    }
                }
            }
        } message: {
            Text("The previous configuration is kept as master_config.before-main-hub.yaml.")
        }
    }

    private func load(_ action: String) {
        Task { await perform { try await loadDraft(action) } }
    }

    private func loadDraft(_ action: String) async throws {
        token = nil
        let value = try await send(SetupRequest(action: action, source: run, modules: modules, analysis: analysis))
        if action == "open_config", value.flowOptions != nil {
            for item in catalog where item.id.contains(":flow:") {
                modules[item.stage] = item.id
            }
        }
        yaml = value.yaml ?? ""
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
