import SwiftUI

enum ReactionTool: String {
    case phusion, taq, dpniMix = "dpni_mix", pcr, touchdown = "td_pcr", dpniDigest = "dpni_digest"
    case gibson, goldenGate = "golden_gate"

    var isAssembly: Bool { self == .gibson || self == .goldenGate }
    var isMasterMix: Bool { self == .phusion || self == .taq }
    var isPCR: Bool { self == .pcr || self == .touchdown }
}

struct ReactionTable: Decodable {
    struct Setting: Decodable, Identifiable {
        let cell: String
        let label: String
        var id: String { cell }
    }

    let title: String
    let columns: [String]
    let rows: [[String]]
    let highlightedBatchCells: Set<String>?
    let summary: [[String]]
    let settings: [Setting]
    let inputs: [String: String]
    let notes: [String]
    let values: [String: String]
    let issues: [String]
    let maxInserts: Int
}

struct ReactionCatalog: Decodable {
    struct Fragment: Decodable, Identifiable {
        let id: String
        let code: String
        let number: String
        let length: String
        let concentration: String
        let temperature: String
        let extensionTime: String
        let profile: PrimerTmProfile?
        let forwardCode: String
        let reverseCode: String

        var label: String { number.isEmpty ? code : "\(number) · \(code)" }
    }

    let fragments: [Fragment]
    let oligos: [PrimerTmOligo]
}

struct LibraryReactionTool: View {
    let tool: ReactionTool
    let send: (LibraryRequest) async throws -> LibraryReply
    let onFragmentUpdated: () -> Void

    @State private var fields: [String: String] = [:]
    @State private var fragmentRows: [String: String] = [:]
    @State private var insertCount = 1
    @State private var table: ReactionTable?
    @State private var catalog: ReactionCatalog?
    @State private var revision: Int?
    @State private var completed: Calculation?
    @State private var calculationError = ""
    @State private var catalogError = ""
    @FocusState private var editingCell: String?

    private struct Calculation: Equatable {
        let fields: [String: String]
        let insertCount: Int
    }

    private var calculation: Calculation { Calculation(fields: fields, insertCount: insertCount) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let table {
                    Text(table.title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    if tool.isPCR {
                        PCRProtocolControls(tool: tool, catalog: catalog, revision: $revision, fields: $fields,
                                            canSave: completed == calculation && table.issues.isEmpty,
                                            send: send, reloadCatalog: loadCatalog, onSaved: onFragmentUpdated)
                    }
                    if !catalogError.isEmpty {
                        Text(catalogError).foregroundStyle(.red).textSelection(.enabled)
                    }
                    if !table.settings.isEmpty { settings(table) }
                    if tool.isMasterMix {
                        volumeTable(table, rows: table.rows, itemHeading: "Reagent", singleHeading: "Per sample")
                    } else {
                        if !table.summary.isEmpty {
                            volumeTable(table, rows: table.summary, itemHeading: "Component", singleHeading: "Per reaction")
                        }
                        grid(table)
                        if tool.isAssembly { insertActions(table) }
                    }
                    if !table.notes.isEmpty { notes(table) }
                    ForEach(table.issues, id: \.self) { Text($0).font(.callout).foregroundStyle(.orange) }
                } else if calculationError.isEmpty {
                    ProgressView("Loading reaction table…")
                }
                if !calculationError.isEmpty {
                    Text(calculationError).foregroundStyle(.red).textSelection(.enabled)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: calculation) {
            let submitted = calculation
            if table != nil {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            }
            await calculate(submitted)
        }
        .task {
            if tool.isPCR { _ = await loadCatalog() }
        }
    }

    private func settings(_ table: ReactionTable) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(table.settings) { setting in
                GridRow {
                    Text(setting.label)
                    cell(setting.cell, label: setting.label, table: table).frame(width: 95, alignment: .leading)
                }
            }
        }
    }

    private func grid(_ table: ReactionTable) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    ForEach(Array(table.columns.enumerated()), id: \.offset) { index, title in
                        Text(title).font(.caption.weight(.semibold))
                            .frame(width: width(index), alignment: .leading)
                    }
                    if tool.isAssembly {
                        Text("Insert : backbone").font(.caption.weight(.semibold)).frame(width: 90)
                    }
                }
                Divider()
                ForEach(table.rows, id: \.self) { row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { index, address in
                            cell(address, label: table.columns[index], table: table)
                                .frame(width: width(index), alignment: .leading)
                        }
                        if tool.isAssembly && row[0] != "A3" {
                            let address = "ratio" + row[0].dropFirst()
                            TextField("Insert-to-backbone ratio", text: Binding(
                                get: {
                                    if fields[row[3]] != nil { return table.values[address, default: ""] }
                                    return fields[address] ?? table.values[address, default: ""]
                                },
                                set: {
                                    fields.removeValue(forKey: row[3])
                                    fields[address] = $0
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func width(_ column: Int) -> CGFloat {
        if tool.isAssembly {
            if column == 0 { return 160 }
            if column == 6 || column == 7 { return 112 }
            return 86
        }
        if tool.isPCR { return column == 1 ? 180 : 105 }
        return column == 0 ? 205 : 145
    }

    @ViewBuilder private func cell(_ address: String, label: String, table: ReactionTable) -> some View {
        if table.inputs[address] == "fragment" {
            Picker(label, selection: Binding(
                get: { fragmentRows[address, default: ""] },
                set: { chooseFragment($0, at: address) }
            )) {
                Text("Manual entry").tag("")
                ForEach(catalog?.fragments ?? []) { fragment in Text(fragment.label).tag(fragment.id) }
            }
            .labelsHidden()
            .accessibilityLabel(label)
            .background(.yellow.opacity(0.18), in: .rect(cornerRadius: 4))
        } else if let input = table.inputs[address] {
            let unit = input == "temperature" ? "°C" : input == "seconds" ? "s" : ""
            TextField(label, text: Binding(
                get: {
                    if input == "seconds", editingCell != address, completed == calculation,
                       let value = table.values[address], !value.isEmpty {
                        return value
                    }
                    return fields[address] ?? table.values[address, default: ""]
                },
                set: { fields[address] = $0 }
            ), prompt: unit.isEmpty ? nil : Text(unit))
            .labelsHidden()
            .accessibilityLabel(unit.isEmpty ? label : "\(label) (\(unit))")
            .textFieldStyle(.roundedBorder)
            .focused($editingCell, equals: address)
            .background(.yellow.opacity(0.22), in: .rect(cornerRadius: 4))
        } else if tool.isAssembly, address.hasPrefix("G") || address.hasPrefix("H") {
            volumeReadout(table.values[address], label: label, size: 18, highlighted: address.hasPrefix("H"))
        } else {
            Text(table.values[address] ?? "").monospacedDigit().textSelection(.enabled)
        }
    }

    private func insertActions(_ table: ReactionTable) -> some View {
        HStack {
            Button("Add Insert", systemImage: "plus") { insertCount += 1 }
                .disabled(insertCount >= table.maxInserts)
            Button("Remove Last Insert", systemImage: "minus") { insertCount -= 1 }
                .disabled(insertCount <= 1)
        }
    }

    private func volumeTable(_ table: ReactionTable, rows: [[String]], itemHeading: String,
                             singleHeading: String) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Text("Reaction volumes").font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text(itemHeading).font(.subheadline.weight(.semibold))
                        Text(singleHeading).font(.subheadline.weight(.semibold))
                            .frame(width: 132, alignment: .trailing)
                        Text("Batch").font(.subheadline.weight(.semibold))
                            .frame(width: 132, alignment: .trailing)
                    }

                    ForEach(rows, id: \.self) { row in
                        let name = table.values[row[0], default: ""]
                        let isTotal = row == rows.last
                        let batchCell = row[2]
                        let highlighted = table.highlightedBatchCells?.contains(batchCell) ?? tool.isAssembly
                        let batchLabel = tool.isMasterMix && highlighted ? "master mix batch" : "batch"
                        if isTotal { Divider().gridCellUnsizedAxes(.horizontal) }
                        GridRow(alignment: .center) {
                            Text(name)
                                .font(.system(size: 16, weight: isTotal ? .semibold : .medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                            volumeReadout(table.values[row[1]], label: "\(name), \(singleHeading.lowercased())",
                                          size: 24, highlighted: false)
                                .frame(width: 132)
                            volumeReadout(table.values[batchCell], label: "\(name), \(batchLabel)",
                                          size: 24, highlighted: highlighted)
                                .frame(width: 132)
                        }
                    }
                }
            }
            .padding(8)
        }
        .frame(maxWidth: 780)
    }

    private func volumeReadout(_ value: String?, label: String, size: CGFloat, highlighted: Bool) -> some View {
        let amount = value ?? ""
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(amount.isEmpty ? "—" : amount)
                .font(.system(size: size, weight: .semibold))
                .monospacedDigit()
                .textSelection(.enabled)
            if !amount.isEmpty {
                Text("µL").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .foregroundStyle(amount.isEmpty ? Color.secondary : Color.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: size + 22, alignment: .trailing)
        .background(
            highlighted ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06),
            in: .rect(cornerRadius: 7)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(amount.isEmpty ? "No amount calculated" : "\(amount) microliters")
    }

    private func notes(_ table: ReactionTable) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Protocol notes").font(.headline)
            ForEach(table.notes, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
        }
        .font(.callout)
        .textSelection(.enabled)
    }

    private func chooseFragment(_ id: String, at address: String) {
        fragmentRows[address] = id
        guard let fragment = catalog?.fragments.first(where: { $0.id == id }) else {
            fields[address] = ""
            return
        }
        let row = address.dropFirst()
        fields[address] = fragment.label
        fields["C" + row] = fragment.length
        fields["F" + row] = fragment.concentration
    }

    private func fillWorkbookFragments(_ snapshot: ReactionTable) {
        guard let catalog else { return }
        var updated = fields
        for row in snapshot.rows {
            let address = row[0]
            guard updated[address] == nil, let reference = snapshot.values[address], !reference.isEmpty else {
                continue
            }
            let matches = catalog.fragments.filter {
                $0.number == reference || $0.code.caseInsensitiveCompare(reference) == .orderedSame
            }
            guard matches.count == 1, let fragment = matches.first else { continue }
            fragmentRows[address] = fragment.id
            updated[address] = fragment.label
            for (cell, measurement) in [(row[2], fragment.length), (row[5], fragment.concentration)] {
                let value = updated[cell] ?? snapshot.values[cell, default: ""]
                if (Double(value) ?? 0) <= 0, !measurement.isEmpty {
                    updated[cell] = measurement
                }
            }
        }
        if updated != fields { fields = updated }
    }

    private func calculate(_ submitted: Calculation) async {
        do {
            if tool.isAssembly, table == nil, catalog == nil { _ = await loadCatalog() }
            guard !Task.isCancelled, submitted == calculation else { return }
            let reply = try await send(LibraryRequest(action: "reaction_table", kind: tool.rawValue,
                                                      fields: submitted.fields, insertCount: submitted.insertCount))
            guard !Task.isCancelled, submitted == calculation else { return }
            if tool.isAssembly, let snapshot = reply.reactionTable {
                fillWorkbookFragments(snapshot)
                guard submitted == calculation else { return }
            }
            table = reply.reactionTable
            completed = submitted
            calculationError = ""
        } catch {
            if !Task.isCancelled, submitted == calculation { calculationError = error.localizedDescription }
        }
    }

    private func loadCatalog() async -> ReactionCatalog? {
        do {
            let reply = try await send(LibraryRequest(action: "reaction_catalog"))
            guard !Task.isCancelled else { return nil }
            catalog = reply.reactionCatalog
            revision = reply.revision
            catalogError = ""
            return reply.reactionCatalog
        } catch {
            if !Task.isCancelled { catalogError = error.localizedDescription }
            return nil
        }
    }
}

private struct PCRProtocolControls: View {
    let tool: ReactionTool
    let catalog: ReactionCatalog?
    @Binding var revision: Int?
    @Binding var fields: [String: String]
    let canSave: Bool
    let send: (LibraryRequest) async throws -> LibraryReply
    let reloadCatalog: () async -> ReactionCatalog?
    let onSaved: () -> Void

    @State private var fragmentID = ""
    @State private var input = PrimerTmInput()
    @State private var forward: PrimerTmOligo?
    @State private var reverse: PrimerTmOligo?
    @State private var status = ""
    @State private var error = ""
    @State private var busy = false

    private var extensionCells: [String] { tool == .touchdown ? ["D6", "D9"] : ["I16"] }
    private var temperatureCells: [String] { tool == .touchdown ? ["C5", "C8"] : ["H15"] }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("PCR Fragment", selection: $fragmentID) {
                        Text("Manual entry").tag("")
                        ForEach(catalog?.fragments ?? []) { Text($0.label).tag($0.id) }
                    }
                    .onChange(of: fragmentID) { loadFragment(from: catalog) }
                    Button("Reload Catalog") {
                        Task {
                            if let latest = await reloadCatalog() { loadFragment(from: latest) }
                        }
                    }
                }
                LabeledContent("Expected length (bp)") {
                    TextField("Expected length (bp)", text: Binding(
                        get: { fields["length", default: ""] },
                        set: { value in
                            fields["length"] = value
                            for address in extensionCells { fields.removeValue(forKey: address) }
                        }
                    ))
                    .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 110)
                }
                if tool == .touchdown {
                    LabeledContent("Fragment Tₘ (°C)") {
                        TextField("Fragment Tₘ (°C)", text: Binding(
                            get: { fields["tm", default: ""] }, set: { applyTemperature($0) }
                        ))
                        .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 110)
                    }
                }
                Picker("Polymerase", selection: $input.profile) {
                    ForEach(PrimerTmProfile.allCases) { Text($0.name).tag($0) }
                }
                if input.profile != .taq {
                    LabeledContent("Primer concentration (µM)") {
                        TextField("Primer concentration (µM)", text: $input.concentration)
                            .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 110)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top) { primerFields.frame(minWidth: 225) }
                    VStack(alignment: .leading) { primerFields }
                }
                HStack {
                    Button("Calculate Tₘ") { Task { await calculateTemperature() } }
                        .disabled(!input.hasPrimers || busy)
                    Button("Update Fragment Settings") { Task { await save() } }
                        .disabled(fragmentID.isEmpty || revision == nil || !canSave || busy)
                    if busy { ProgressView().controlSize(.small) }
                }
                if tool == .touchdown {
                    Text("Saves terminal temperature + 5 °C and the final-phase extension.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !status.isEmpty { Text(status).font(.callout).textSelection(.enabled) }
                if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            }
            .padding(6)
        }
    }

    @ViewBuilder private var primerFields: some View {
        PrimerTmOligoField(direction: "Forward", oligos: catalog?.oligos ?? [],
                          source: $forward, sequence: $input.forward)
        PrimerTmOligoField(direction: "Reverse", oligos: catalog?.oligos ?? [],
                          source: $reverse, sequence: $input.reverse)
    }

    private func loadFragment(from source: ReactionCatalog?) {
        guard let fragment = source?.fragments.first(where: { $0.id == fragmentID }) else {
            fragmentID = ""
            return
        }
        if let profile = fragment.profile { input.profile = profile }
        forward = source?.oligos.first { $0.code.caseInsensitiveCompare(fragment.forwardCode) == .orderedSame }
        reverse = source?.oligos.first { $0.code.caseInsensitiveCompare(fragment.reverseCode) == .orderedSame }
        input.forward = forward?.sequence ?? ""
        input.reverse = reverse?.sequence ?? ""
        fields["length"] = fragment.length
        applyTemperature(fragment.temperature)
        for address in extensionCells { fields[address] = fragment.extensionTime.isEmpty ? nil : fragment.extensionTime }
        status = ""
        error = ""
    }

    private func applyTemperature(_ temperature: String) {
        fields["tm"] = temperature
        for address in temperatureCells { fields.removeValue(forKey: address) }
    }

    private func calculateTemperature() async {
        let submitted = input
        let target = fragmentID
        busy = true
        status = ""
        error = ""
        defer { busy = false }
        do {
            let reply = try await send(LibraryRequest(action: "calculate_tm", tm: submitted))
            guard submitted == input, target == fragmentID, let result = reply.tmResult else { return }
            switch result.runSetup {
            case .standard:
                if let temperature = result.runTemperature {
                    applyTemperature(temperature.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))))
                    status = "Applied the Tₘ Calculator result to the table."
                }
            case .twoStep:
                error = "The calculator selected a two-step setup. This table has a separate annealing step."
            case .rejected:
                error = "The calculator rejected this primer pair because its Tₘ gap exceeds 5 °C."
            }
        } catch {
            if submitted == input && target == fragmentID { self.error = error.localizedDescription }
        }
    }

    private func save() async {
        busy = true
        status = ""
        error = ""
        let target = fragmentID
        defer { busy = false }
        do {
            let request = LibraryRequest(action: "save_pcr_protocol", id: target, kind: tool.rawValue,
                                         fields: fields, revision: revision)
            let reply = try await send(request)
            revision = reply.revision
            if fragmentID == target { status = reply.message ?? "Saved fragment settings." }
            _ = await reloadCatalog()
            onSaved()
        } catch {
            if fragmentID == target { self.error = error.localizedDescription }
        }
    }
}
