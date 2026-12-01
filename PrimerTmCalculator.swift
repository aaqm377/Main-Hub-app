import SwiftUI

enum PrimerTmProfile: String, CaseIterable, Codable, Identifiable {
    case phusion, superfi, taq

    var id: Self { self }

    var name: String {
        switch self {
        case .phusion: "Phusion / Phire"
        case .superfi: "Platinum SuperFi"
        case .taq: "DreamTaq / Taq-based"
        }
    }

    var method: String {
        switch self {
        case .phusion: "Modified Breslauer nearest-neighbor model · 50 mM salt"
        case .superfi: "Modified Allawi–SantaLucia nearest-neighbor model"
        case .taq: "Taq nearest-neighbor model · Fixed concentration terms"
        }
    }
}

struct PrimerTmInput: Encodable, Equatable {
    var profile = PrimerTmProfile.phusion
    var forward = ""
    var reverse = ""
    var concentration = "0.5"

    var hasPrimers: Bool {
        !forward.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !reverse.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct PrimerTmResult: Decodable {
    enum RunSetup: String, Decodable {
        case standard, twoStep, rejected
    }

    let forwardTm: Double
    let reverseTm: Double
    let annealingTemperature: Double
    let forwardGcPercent: Double
    let reverseGcPercent: Double
    let primerTmGap: Double
    let runSetup: RunSetup
    let runTemperature: Double?
    let highGcBufferSuggested: Bool
}

struct PrimerTmOligo: Decodable, Equatable, Identifiable {
    let code: String
    let sequence: String?
    var id: String { code }
}

struct PrimerTmCatalog: Decodable {
    struct Fragment: Decodable, Identifiable {
        let id: String
        let code: String
    }

    let fragments: [Fragment]
    let oligos: [PrimerTmOligo]
    let bufferChoices: [String]
}

struct PrimerTmFragment: Decodable {
    let code: String
    let polymerase: String
    let profile: PrimerTmProfile?
    let forwardCode: String
    let reverseCode: String
    let forward: String
    let reverse: String
    let recordedTemperature: Double?

    func matches(_ input: PrimerTmInput) -> Bool {
        input.forward.filter { !$0.isWhitespace }.caseInsensitiveCompare(forward) == .orderedSame
            && input.reverse.filter { !$0.isWhitespace }.caseInsensitiveCompare(reverse) == .orderedSame
    }
}

struct PrimerTmCalculator: View {
    let send: (LibraryRequest) async throws -> LibraryReply
    let onFragmentCreated: () -> Void
    @State private var input = PrimerTmInput()
    @State private var catalog: PrimerTmCatalog?
    @State private var forwardOligo: PrimerTmOligo?
    @State private var reverseOligo: PrimerTmOligo?
    @State private var selectedFragment = ""
    @State private var reference: PrimerTmFragment?
    @State private var calculation: (input: PrimerTmInput, result: PrimerTmResult)?
    @State private var fragmentDraft: CalculatedFragmentDraft?
    @State private var fragmentNotice = ""
    @State private var catalogError = ""
    @State private var fragmentError = ""
    @State private var calculationError = ""
    @State private var loadingFragment = false
    @State private var calculating = false

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Melting Temperature (Tₘ) Calculator")
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    form.disabled(fragmentDraft != nil)
                    if let result = calculation, result.input == input {
                        results(result.result)
                    }
                    if let draft = fragmentDraft {
                        CalculatedFragmentForm(draft: draft, cancel: { fragmentDraft = nil }) { fields in
                            try await saveFragment(draft, fields: fields)
                        }
                        .id("newPCRFragment")
                    }
                    if !fragmentNotice.isEmpty {
                        Text(fragmentNotice).font(.callout).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: 690, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: fragmentDraft != nil) { _, drafting in
                if drafting {
                    withAnimation { scroll.scrollTo("newPCRFragment", anchor: .bottom) }
                }
            }
        }
        .task { await loadCatalog() }
        .task(id: selectedFragment) { await loadFragment(selectedFragment) }
        .onChange(of: input) { _, _ in calculationError = "" }
    }

    private var form: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 18) {
                        polymerasePicker.frame(width: 190, alignment: .leading)
                        polymeraseNote.frame(width: 400, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        polymerasePicker
                        polymeraseNote
                    }
                }
                Divider()
                Picker("PCR Fragment", selection: $selectedFragment) {
                    Text("Manual entry").tag("")
                    ForEach(catalog?.fragments ?? []) { item in Text(item.code).tag(item.id) }
                }
                if let reference {
                    Text(fragmentDescription(reference))
                        .font(.callout).foregroundStyle(.secondary)
                }
                status(catalogError)
                status(fragmentError)
                Divider()
                if input.profile != .taq {
                    LabeledContent("Primer concentration (µM)") {
                        TextField("Primer concentration (µM)", text: $input.concentration)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                    }
                }
                PrimerTmOligoField(direction: "Forward", oligos: catalog?.oligos ?? [],
                                  source: $forwardOligo, sequence: $input.forward)
                    .disabled(loadingFragment)
                PrimerTmOligoField(direction: "Reverse", oligos: catalog?.oligos ?? [],
                                  source: $reverseOligo, sequence: $input.reverse)
                    .disabled(loadingFragment)
                HStack(spacing: 10) {
                    Button("Calculate") { Task { await calculate() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!input.hasPrimers || loadingFragment || calculating)
                    if loadingFragment || calculating { ProgressView().controlSize(.small) }
                }
                status(calculationError)
            }.padding(8)
        }
    }

    private var polymerasePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Polymerase").font(.headline)
            Picker("Polymerase", selection: $input.profile) {
                ForEach(PrimerTmProfile.allCases) { profile in Text(profile.name).tag(profile) }
            }
            .labelsHidden()
            Text(input.profile.method).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var polymeraseNote: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Phusion and Platinum SuperFi", systemImage: "info.circle")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Thermo Fisher’s summary groups both under modified Allawi–SantaLucia. Its detailed help describes two methods. Main Hub uses modified Breslauer for Phusion / Phire and modified Allawi–SantaLucia for Platinum SuperFi.")
            Text("At 0.5 µM per primer, the website returned the same values for both selections in our checks. Those values match Main Hub’s SuperFi estimates and disagree with the documented Phusion calculation.")
            VStack(alignment: .leading, spacing: 5) {
                Text("Forward / reverse primer Tₘ").fontWeight(.semibold)
                Text("**fAQM076** · Phusion 73.5 / 78.6 °C · SuperFi 69.3 / 72.9 °C")
                Text("**fAQM081** · Phusion 61.8 / 65.3 °C · SuperFi 60.9 / 64.8 °C")
            }
            Text("The earlier website values we used for these pairs reflect SuperFi, including readings taken with Phusion selected.")
            Link("Thermo Fisher calculator and methods", destination: Self.source)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.blue.opacity(0.08), in: .rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.blue.opacity(0.24)) }
    }

    private func results(_ result: PrimerTmResult) -> some View {
        GroupBox("Results") {
            VStack(alignment: .leading, spacing: 12) {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
                    GridRow {
                        Text("Forward primer Tₘ")
                        temperature(result.forwardTm)
                        gcContent(result.forwardGcPercent)
                    }
                    GridRow {
                        Text("Reverse primer Tₘ")
                        temperature(result.reverseTm)
                        gcContent(result.reverseGcPercent)
                    }
                    GridRow {
                        Text("Primer Tₘ gap")
                        temperature(result.primerTmGap)
                    }
                    GridRow {
                        Text("Model pair annealing temperature").bold()
                        temperature(result.annealingTemperature).bold()
                    }
                    if result.runSetup == .twoStep, let runTemperature = result.runTemperature {
                        GridRow {
                            Text("Suggested temperature for 2-step PCR")
                            temperature(runTemperature)
                        }
                    }
                    if let reference, reference.matches(input), let recorded = reference.recordedTemperature {
                        Divider()
                        GridRow {
                            Text("Recorded run temperature")
                            temperature(recorded, places: 0...2)
                        }
                        GridRow {
                            Text("Model − recorded run")
                            temperature(result.annealingTemperature - recorded)
                        }
                    }
                }
                if result.runSetup == .rejected {
                    Label("Primer pair excluded because the Tₘ gap exceeds 5 °C.",
                          systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                }
                if result.highGcBufferSuggested {
                    Label("High-GC buffer recommended because at least one primer exceeds 60% GC.",
                          systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
                if let runTemperature = result.runTemperature, let catalog {
                    Button("Create Fragment…") {
                        if let forwardOligo, let reverseOligo {
                            fragmentNotice = ""
                            fragmentDraft = CalculatedFragmentDraft(
                                input: input, forwardCode: forwardOligo.code, reverseCode: reverseOligo.code,
                                temperature: runTemperature, twoStep: result.runSetup == .twoStep,
                                bufferChoices: catalog.bufferChoices,
                                suggestedBuffer: result.highGcBufferSuggested ? "High GC Buffer" : "Buffer"
                            )
                        }
                    }
                    .disabled(forwardOligo == nil || reverseOligo == nil || fragmentDraft != nil)
                    if forwardOligo == nil || reverseOligo == nil {
                        Text("Select both oligo IDs to create a Fragment.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
    }

    private func temperature(_ value: Double, places: ClosedRange<Int> = 1...1) -> Text {
        Text(value.formatted(.number.precision(.fractionLength(places))) + " °C").monospacedDigit()
    }

    private func gcContent(_ value: Double) -> Text {
        Text((value / 100).formatted(.percent.precision(.fractionLength(1))) + " GC").monospacedDigit()
    }

    @ViewBuilder private func status(_ message: String) -> some View {
        if !message.isEmpty {
            Text(message).font(.callout).foregroundStyle(.red).textSelection(.enabled)
        }
    }

    private func fragmentDescription(_ fragment: PrimerTmFragment) -> String {
        let name = fragment.polymerase.isEmpty ? "Unspecified" : fragment.polymerase
        if fragment.profile == nil {
            return "Recorded polymerase · \(name). Choose a profile for this calculation."
        }
        return "Recorded polymerase · \(name)"
    }

    private func loadCatalog() async {
        do {
            catalog = try await send(LibraryRequest(action: "tm_catalog")).tmCatalog
        } catch {
            if !Task.isCancelled { catalogError = "Couldn’t load the primer and Fragment catalog. " + error.localizedDescription }
        }
    }

    private func loadFragment(_ id: String) async {
        reference = nil
        fragmentError = ""
        if id.isEmpty {
            loadingFragment = false
            return
        }
        input.forward = ""
        input.reverse = ""
        forwardOligo = nil
        reverseOligo = nil
        calculation = nil
        loadingFragment = true
        defer { if selectedFragment == id { loadingFragment = false } }
        do {
            let reply = try await send(LibraryRequest(action: "tm_fragment", id: id))
            guard !Task.isCancelled, selectedFragment == id, let fragment = reply.tmFragment else { return }
            if let profile = fragment.profile { input.profile = profile }
            input.forward = fragment.forward
            input.reverse = fragment.reverse
            forwardOligo = PrimerTmOligo(code: fragment.forwardCode, sequence: fragment.forward)
            reverseOligo = PrimerTmOligo(code: fragment.reverseCode, sequence: fragment.reverse)
            reference = fragment
        } catch {
            if !Task.isCancelled, selectedFragment == id { fragmentError = error.localizedDescription }
        }
    }

    private func calculate() async {
        let submitted = input
        calculation = nil
        calculationError = ""
        calculating = true
        defer { calculating = false }
        do {
            let reply = try await send(LibraryRequest(action: "calculate_tm", tm: submitted))
            if submitted == input, let result = reply.tmResult { calculation = (submitted, result) }
        } catch {
            if submitted == input { calculationError = error.localizedDescription }
        }
    }

    private func saveFragment(_ draft: CalculatedFragmentDraft, fields: [String: String]) async throws {
        let reply = try await send(LibraryRequest(action: "create_tm_fragment", fields: fields, tm: draft.input))
        fragmentNotice = reply.message ?? "Created PCR Fragment."
        fragmentDraft = nil
        onFragmentCreated()
        await loadCatalog()
    }

    private static let source = URL(string: "https://www.thermofisher.com/us/en/home/brands/thermo-scientific/molecular-biology/molecular-biology-learning-center/molecular-biology-resource-library/thermo-scientific-web-tools/tm-calculator.html")!
}

struct PrimerTmOligoField: View {
    let direction: String
    let oligos: [PrimerTmOligo]
    @Binding var source: PrimerTmOligo?
    @Binding var sequence: String
    @State private var query = ""
    @State private var message = ""
    @FocusState private var searching: Bool

    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sequenceLabel: String { direction + " annealing sequence" }

    private var matches: [PrimerTmOligo] {
        guard !searchTerm.isEmpty else { return [] }
        let term = searchTerm.lowercased()
        let hits = oligos.filter { $0.code.lowercased().contains(term) }
        return hits.filter { $0.code.lowercased().hasPrefix(term) }
            + hits.filter { !$0.code.lowercased().hasPrefix(term) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(sequenceLabel).font(.subheadline.weight(.medium))
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(direction + " oligo ID", text: $query, prompt: Text("Search oligo ID"))
                    .labelsHidden()
                    .accessibilityLabel(direction + " oligo ID")
                    .textFieldStyle(.roundedBorder)
                    .focused($searching)
                    .onSubmit { acceptSearch() }
            }
            if searching, !searchTerm.isEmpty {
                suggestions
            }
            if !message.isEmpty {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            TextField(sequenceLabel, text: $sequence, prompt: Text("Enter annealing bases 5′ to 3′"), axis: .vertical)
                .labelsHidden()
                .accessibilityLabel(sequenceLabel)
                .font(.body.monospaced())
                .lineLimit(2...5)
                .textFieldStyle(.roundedBorder)
        }
        .onChange(of: source, initial: true) { _, selected in
            query = selected?.code ?? ""
            message = ""
        }
        .onChange(of: query) { _, _ in message = "" }
        .onChange(of: sequence) {
            if let saved = source?.sequence, saved != sequence { source = nil }
        }
    }

    @ViewBuilder private var suggestions: some View {
        let results = matches
        if results.isEmpty {
            Text("No matching oligo IDs").font(.caption).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(results.prefix(6)) { oligo in
                    Button { select(oligo) } label: {
                        HStack {
                            Text(oligo.code)
                            Spacer()
                            if oligo.sequence == nil {
                                Text("No annealing sequence").foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if results.count > 6 {
                    Text("Keep typing to narrow results.").font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                }
            }
            .padding(4)
            .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 6))
        }
    }

    private func acceptSearch() {
        let hits = matches
        let exact = hits.first { $0.code.caseInsensitiveCompare(searchTerm) == .orderedSame }
        if let selected = exact ?? (hits.count == 1 ? hits.first : nil) {
            select(selected)
        }
    }

    private func select(_ oligo: PrimerTmOligo) {
        guard let saved = oligo.sequence else {
            message = "\(oligo.code) has no saved annealing sequence."
            return
        }
        sequence = saved
        source = oligo
        query = oligo.code
        message = ""
        searching = false
    }
}
