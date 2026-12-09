import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct GenBankDocument: Decodable {
    struct Primer: Decodable, Identifiable {
        struct Use: Decodable, Identifiable {
            let id: String
            let code: String
            let role: String

            var key: String { id + ":" + role }
        }

        let id: String
        let code: String
        let name: String
        let overhang: String
        let annealing: String
        let uses: [Use]?
    }

    let filename: String
    var records: [GenBankRecord]
    let relatedPrimers: [Primer]
    let warnings: [String]
}

struct GenBankRecord: Decodable, Identifiable {
    struct Feature: Decodable, Identifiable {
        struct Segment: Decodable {
            let start: Int
            let end: Int
            let strand: Int?

            func coordinates(length: Int, circular: Bool) -> String {
                if start == end {
                    return "\(start)^\(circular && start == length ? 1 : start + 1)"
                }
                return "\(start + 1)–\(end)"
            }
        }

        let id: Int
        let type: String
        var label: String
        let qualifiers: [String: [String]]
        let location: String?
        let segments: [Segment]
        let oligo: GenBankDocument.Primer?
        let isPrimer: Bool
        var annotationKey: String

        var aminoAcids: String? {
            guard let text = qualifiers["translation"]?.first else { return nil }
            let protein = text.filter { !$0.isWhitespace }.uppercased()
            return protein.isEmpty ? nil : protein
        }

        func dnaSequence(in sequence: GenBankSequenceData) -> [UInt8] {
            dna(in: sequence, segments: codingSegments(in: sequence))
        }

        func residues(in sequence: GenBankSequenceData) -> [Int: UInt8] {
            guard let protein = aminoAcids else { return [:] }
            let indices = codingSegments(in: sequence).flatMap { segment -> [Int] in
                let range = segment.start..<segment.end
                return segment.strand == -1 ? Array(range.reversed()) : Array(range)
            }
            let first = (1...3).contains(codonStart) ? codonStart - 1 : 0
            guard first + 3 <= indices.count else { return [:] }
            let anchors = stride(from: first + 1, to: indices.count - 1, by: 3)
            var residues: [Int: UInt8] = [:]
            for (anchor, letter) in zip(anchors, protein.utf8) {
                residues[indices[anchor]] = letter
            }
            return residues
        }

        private var codonStart: Int { qualifiers["codon_start"]?.first.flatMap(Int.init) ?? 1 }

        private func codingSegments(in sequence: GenBankSequenceData) -> [Segment] {
            guard segments.allSatisfy({ 0 <= $0.start && $0.start <= $0.end && $0.end <= sequence.bases.count })
            else { return [] }
            guard id < 0, type == "translation", let display = segments.first?.strand else { return segments }
            let template = (display == -1 ? Array(segments.reversed()) : segments).map {
                Segment(start: $0.start, end: $0.end, strand: 1)
            }
            let strand = qualifiers["translation_strand"]?.first.flatMap(Int.init) ?? originalStrand(
                in: sequence, template: template, fallback: display
            )
            return strand == -1 ? template.reversed().map { Segment(start: $0.start, end: $0.end, strand: -1) } : template
        }

        private func originalStrand(in sequence: GenBankSequenceData, template: [Segment], fallback: Int) -> Int {
            // Older saved translations stored the display arrow, which can differ from the translated strand.
            let bases = dna(in: sequence, segments: template)
            let forward = GenBankSequenceData.translate(bases, strand: .forward, frame: 0).aminoAcids == aminoAcids
            let reverse = GenBankSequenceData.translate(bases, strand: .reverse, frame: 0).aminoAcids == aminoAcids
            return forward == reverse ? fallback : reverse ? -1 : 1
        }

        private func dna(in sequence: GenBankSequenceData, segments: [Segment]) -> [UInt8] {
            segments.flatMap { segment in
                let bases = sequence.bases[segment.start..<segment.end]
                return segment.strand == -1 ? bases.reversed().map(GenBankSequenceData.complement) : Array(bases)
            }
        }

        var primerOverhang: String? {
            guard isPrimer else { return nil }
            let recorded = qualifiers["overhang"]?.first ?? qualifiers["five_prime_overhang"]?.first
            return [recorded, oligo?.overhang].compactMap { value in
                value?.filter { !$0.isWhitespace }.uppercased()
            }.first { !$0.isEmpty }
        }

        var fivePrimeSegment: Int? { segments.firstIndex { $0.start < $0.end } }

        var threePrimeSegment: Int? { segments.lastIndex { $0.start < $0.end } }

        func tipDirection(for segment: Int) -> Int {
            guard segment == threePrimeSegment,
                  let strand = segments[segment].strand, strand == 1 || strand == -1,
                  segments.allSatisfy({ $0.start == $0.end || $0.strand == strand }) else { return 0 }
            return strand
        }

        var tint: Color {
            if isPrimer { return .pink }
            switch type {
            case "CDS", "gene": return .blue
            case "translation": return .mint
            case "promoter", "regulatory", "terminator": return .orange
            case "rep_origin", "oriT": return .purple
            default: return .teal
            }
        }
    }

    let id: Int
    let name: String
    let accession: String
    let description: String
    let topology: String?
    let length: Int
    let sequence: String?
    let sequenceKey: String
    var features: [Feature]

    var circular: Bool { topology?.lowercased() == "circular" }
    var nameToDisplay: String { accession == name ? name : "\(name) · \(accession)" }

    func selectionRegion(for feature: Feature) -> GenBankRegion? {
        let spans = feature.segments.compactMap { segment in
            segment.start < segment.end ? segment.start..<segment.end : nil
        }
        return GenBankCoordinates(length: length, origin: 0).enclosingRegion(for: spans, circular: circular)
    }

    func coordinates(for feature: Feature, origin: Int = 0) -> String {
        guard !feature.segments.isEmpty else { return "Unplaced" }
        let coordinates = GenBankCoordinates(length: length, origin: origin)
        let segments = feature.segments.flatMap { segment -> [String] in
            if segment.start == segment.end {
                let boundary = origin == 0 ? segment.start : coordinates.displayIndex(segment.start)
                return [Feature.Segment(start: boundary, end: boundary, strand: segment.strand)
                    .coordinates(length: length, circular: circular)]
            }
            return coordinates.displaySpans(.init(start: segment.start, count: segment.end - segment.start))
                .map { "\($0.lowerBound + 1)–\($0.upperBound)" }
        }
        let strands = Set(feature.segments.compactMap(\.strand))
        let direction = strands == [1] ? " · Forward" : strands == [-1] ? " · Reverse" : ""
        return segments.joined(separator: ", ") + direction
    }
}

struct GenBankTranslationInput: Encodable {
    let start: Int
    let count: Int
    let strand: Int
    let frame: Int
    let name: String
    let direction: GenBankAnnotationDirection
}

struct GenBankAnnotationInput: Encodable {
    let start: Int
    let count: Int
    let name: String
    let direction: GenBankAnnotationDirection
}

struct GenBankCopySelection: View {
    let sequence: GenBankSequenceData
    let region: GenBankRegion

    var body: some View {
        Button("Copy Selected DNA Sequence") { Self.copy(sequence.slice(region)) }
        Button("Copy Reverse Complement") {
            Self.copy(GenBankSequenceData.reverseComplement(sequence.slice(region)))
        }
    }

    static func copy(_ bases: [UInt8]) {
        copy(String(decoding: bases, as: UTF8.self))
    }

    static func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}

struct GenBankFeatureMenu: View {
    let feature: GenBankRecord.Feature
    let bases: String?
    let rename: () -> Void
    let delete: () -> Void

    var body: some View {
        if let bases, feature.segments.contains(where: { $0.start < $0.end }) {
            Button("Copy DNA Sequence") { GenBankCopySelection.copy(feature.dnaSequence(in: .init(bases))) }
        }
        if let translation = feature.aminoAcids {
            Button("Copy Translation") { GenBankCopySelection.copy(translation) }
        }
        if let overhang = feature.primerOverhang {
            Button("Copy Overhang") { GenBankCopySelection.copy(overhang) }
        }
        Divider()
        Button("Rename Annotation…", action: rename)
        Button("Delete Annotation…", role: .destructive, action: delete)
    }
}

struct GenBankSelectionHandle: View {
    let edge: GenBankSelectionEdge
    let height: CGFloat

    var body: some View {
        Capsule().fill(Color.accentColor).frame(width: 2, height: height)
            .overlay(alignment: edge == .start ? .top : .bottom) {
                Circle().fill(Color.accentColor).overlay { Circle().strokeBorder(.background, lineWidth: 1) }
                    .frame(width: 8, height: 8)
            }
    }
}

struct GenBankFeatureBar: Shape {
    let direction: Int

    func path(in rect: CGRect) -> Path {
        guard direction != 0 else { return RoundedRectangle(cornerRadius: 3).path(in: rect) }
        let tip = min(rect.height / 2, rect.width * 0.60)
        let left = direction < 0 ? rect.minX + tip : rect.minX
        let right = direction > 0 ? rect.maxX - tip : rect.maxX
        return Path { path in
            path.move(to: CGPoint(x: left, y: rect.minY))
            path.addLine(to: CGPoint(x: right, y: rect.minY))
            if direction > 0 { path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
            path.addLine(to: CGPoint(x: right, y: rect.maxY))
            path.addLine(to: CGPoint(x: left, y: rect.maxY))
            if direction < 0 { path.addLine(to: CGPoint(x: rect.minX, y: rect.midY)) }
            path.closeSubpath()
        }
    }
}

typealias GenBankRequest = (LibraryRequest) async throws -> LibraryReply

struct GenBankFilesPage: View {
    let send: GenBankRequest
    let openLibraryRecord: (String) -> Void
    @State private var path: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Open GenBank File…", action: chooseFile).buttonStyle(.borderedProminent)
                Spacer()
            }
            .padding(12)
            .background(.bar)
            Divider()
            if let path {
                GenBankFileView(path: path, template: nil, send: send, openLibraryRecord: openLibraryRecord)
            } else {
                ContentUnavailableView("Open a GenBank file", systemImage: "doc.magnifyingglass",
                                       description: Text("Choose a .gb, .gbk, or .genbank file to inspect its sequence and annotations."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["gb", "gbk", "genbank"].map {
            UTType(filenameExtension: $0, conformingTo: .data) ?? .data
        }
        if panel.runModal() == .OK { path = panel.url?.path }
    }
}

struct IndexedGenBankView: View {
    let item: CatalogItem
    let send: GenBankRequest
    let openLibraryRecord: (String) -> Void
    @State private var chosenPath: String?

    var body: some View {
        VStack(spacing: 0) {
            if item.genBankResources.count > 1 {
                Picker("GenBank source", selection: $chosenPath) {
                    ForEach(item.genBankResources) { source in
                        Text(URL(fileURLWithPath: source.path).lastPathComponent).tag(Optional(source.path))
                    }
                }
                .padding(10)
                .task { chosenPath = chosenPath ?? item.genBankResources.first?.path }
            }
            if let path = chosenPath ?? item.genBankResources.first?.path {
                GenBankFileView(path: path, template: item.title, mapTitle: mapTitle,
                                send: send, openLibraryRecord: openLibraryRecord)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var mapTitle: String {
        let name = item.detail.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return name.isEmpty || name == item.title ? item.title : item.title + "\n" + name
    }
}

private struct GenBankFileView: View {
    let path: String
    let template: String?
    var mapTitle: String? = nil
    let send: GenBankRequest
    let openLibraryRecord: (String) -> Void
    @State private var document: GenBankDocument?
    @State private var error = ""

    var body: some View {
        Group {
            if let document {
                GenBankViewer(document: document, mapTitle: mapTitle, openLibraryRecord: openLibraryRecord,
                              loadRestrictions: loadRestrictions, saveTranslation: saveTranslation,
                              saveAnnotation: saveAnnotation, editAnnotation: editAnnotation).id(path)
            } else if !error.isEmpty {
                ContentUnavailableView("GenBank file unavailable", systemImage: "exclamationmark.circle",
                                       description: Text(error))
            } else {
                ProgressView("Reading GenBank file…").controlSize(.small)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: path) { await load() }
    }

    private func load() async {
        document = nil
        error = ""
        do {
            let reply = try await send(LibraryRequest(action: "genbank_document", id: template, path: path))
            guard !Task.isCancelled else { return }
            document = reply.genbankDocument
            if document == nil { error = "The sequence could not be loaded." }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func loadRestrictions(_ record: GenBankRecord) async throws -> [GenBankRestrictionEnzyme] {
        let reply = try await send(LibraryRequest(action: "genbank_restrictions", path: path,
                                                   sequenceKey: record.sequenceKey))
        guard let enzymes = reply.genbankRestrictions else {
            throw EngineError(message: "The restriction sites could not be loaded.")
        }
        return enzymes
    }

    private func saveTranslation(_ record: GenBankRecord, _ input: GenBankTranslationInput) async throws -> Int {
        try await saveFeature(LibraryRequest(action: "genbank_save_translation", path: path,
                                              sequenceKey: record.sequenceKey, translation: input),
                              sequenceKey: record.sequenceKey)
    }

    private func saveAnnotation(_ record: GenBankRecord, _ input: GenBankAnnotationInput) async throws -> Int {
        try await saveFeature(LibraryRequest(action: "genbank_save_annotation", path: path,
                                              sequenceKey: record.sequenceKey, annotation: input),
                              sequenceKey: record.sequenceKey)
    }

    private func editAnnotation(_ record: GenBankRecord, _ feature: GenBankRecord.Feature, _ name: String?) async throws {
        let action = name == nil ? "genbank_delete_annotation" : "genbank_rename_annotation"
        let reply = try await send(LibraryRequest(action: action, path: path, sequenceKey: record.sequenceKey,
                                                  annotationID: feature.id, annotationKey: feature.annotationKey,
                                                  annotationName: name))
        guard let index = document?.records.firstIndex(where: { $0.sequenceKey == record.sequenceKey }) else { return }
        if name == nil {
            document?.records[index].features.removeAll { $0.id == feature.id }
        } else {
            guard let renamed = reply.genbankFeature else {
                throw EngineError(message: "The annotation could not be renamed.")
            }
            if let position = document?.records[index].features.firstIndex(where: { $0.id == feature.id }) {
                document?.records[index].features[position].label = renamed.label
                document?.records[index].features[position].annotationKey = renamed.annotationKey
            }
        }
    }

    private func saveFeature(_ request: LibraryRequest, sequenceKey: String) async throws -> Int {
        let reply = try await send(request)
        guard let feature = reply.genbankFeature else {
            throw EngineError(message: "The annotation could not be saved.")
        }
        if let index = document?.records.firstIndex(where: { $0.sequenceKey == sequenceKey }) {
            if let position = document?.records[index].features.firstIndex(where: { $0.id == feature.id }) {
                document?.records[index].features[position] = feature
            } else {
                document?.records[index].features.append(feature)
            }
        }
        return feature.id
    }
}

private struct GenBankViewer: View {
    enum Page: String, CaseIterable {
        case map = "Map", sequence = "Sequence", features = "Features", primers = "Primers"
        case restrictions = "Restriction Sites", split = "Split"
    }

    let document: GenBankDocument
    let mapTitle: String?
    let openLibraryRecord: (String) -> Void
    let loadRestrictions: (GenBankRecord) async throws -> [GenBankRestrictionEnzyme]
    let saveTranslation: (GenBankRecord, GenBankTranslationInput) async throws -> Int
    let saveAnnotation: (GenBankRecord, GenBankAnnotationInput) async throws -> Int
    let editAnnotation: (GenBankRecord, GenBankRecord.Feature, String?) async throws -> Void
    @State private var recordID = 0
    @State private var page = Page.map
    @State private var selectedFeature: Int?
    @State private var region: GenBankRegion?
    @State private var origin = 0
    @State private var filter = ""
    @State private var showPrimerSites = true
    @State private var showAnnotations = true
    @State private var showSourceWarnings = false
    @State private var restrictions: [Int: [GenBankRestrictionEnzyme]] = [:]
    @State private var annotatedEnzymes: [Int: Set<String>] = [:]
    @State private var showRestrictionCuts = true
    @State private var sequenceJump: Int?
    @State private var annotationEdit: AnnotationEdit?

    private struct AnnotationEdit: Identifiable {
        let feature: GenBankRecord.Feature
        let deleting: Bool
        var id: Int { feature.id }
    }

    var body: some View {
        if let record = document.records.first(where: { $0.id == recordID }) {
            VStack(spacing: 0) {
                header(record)
                Divider()
                switch page {
                case .map: map(record)
                case .sequence: sequence(record)
                case .features: annotationList(record, primersOnly: false)
                case .primers: annotationList(record, primersOnly: true)
                case .restrictions: restrictionSites(record)
                case .split:
                    VSplitView {
                        map(record).frame(minHeight: 160, idealHeight: 250)
                        sequence(record).frame(minHeight: 150, maxHeight: .infinity)
                    }
                }
                if let selection = record.features.first(where: { $0.id == selectedFeature }) {
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(selection.label).font(.callout.weight(.semibold)).lineLimit(1)
                            Text(record.coordinates(for: selection, origin: origin)).font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary).lineLimit(2)
                            if let overhang = selection.primerOverhang {
                                Text("5′ overhang · " + overhang).font(.caption.monospaced())
                                    .foregroundStyle(.orange).textSelection(.enabled).lineLimit(2)
                            }
                            if let protein = selection.aminoAcids {
                                Text(GenBankSequenceData.groupedTranslation(protein)).font(.caption.monospaced())
                                    .textSelection(.enabled).lineLimit(2)
                            }
                        }
                        Spacer()
                        if page == .map, let bounds = record.selectionRegion(for: selection) {
                            Button("Show Bases") { region = bounds; page = .sequence }
                        }
                        if page == .sequence || page == .split {
                            Button("Show Feature") { page = selection.isPrimer ? .primers : .features }
                        }
                    }.padding(.horizontal, 12).padding(.vertical, 7).background(.bar)
                        .contextMenu { annotationMenu(selection, record: record) }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: recordID) { _, _ in
                    selectedFeature = nil
                    region = nil
                    origin = 0
                    sequenceJump = nil
                }
                .onChange(of: page) { oldPage, _ in
                    filter = ""
                    if oldPage == .sequence { sequenceJump = nil }
                }
                .sheet(item: $annotationEdit) { edit in
                    GenBankFeatureEditSheet(feature: edit.feature, deleting: edit.deleting) { name in
                        try await editAnnotation(record, edit.feature, name)
                        if edit.deleting && selectedFeature == edit.feature.id {
                            selectedFeature = nil
                            region = nil
                        }
                    }
                }
        }
    }

    @ViewBuilder private func restrictionSites(_ record: GenBankRecord) -> some View {
        if record.sequence?.isEmpty == false {
            GenBankRestrictionList(record: record, origin: origin, enzymes: Binding(
                get: { restrictions[record.id] }, set: { restrictions[record.id] = $0 }
            ), annotatedEnzymes: Binding(
                get: { annotatedEnzymes[record.id, default: []] },
                set: { annotatedEnzymes[record.id] = $0; showRestrictionCuts = true }
            ), load: { try await loadRestrictions(record) }, show: { enzyme, site, onMap in
                selectedFeature = nil
                if !site.cuts.isEmpty {
                    annotatedEnzymes[record.id, default: []].insert(enzyme.name)
                    showRestrictionCuts = true
                }
                if onMap {
                    region = .init(start: site.start, count: site.count)
                    page = .map
                } else {
                    region = nil
                    sequenceJump = site.cuts.first?.forward ?? site.start
                    page = .sequence
                }
            }).id(record.id)
        } else {
            ContentUnavailableView("Sequence bases unavailable", systemImage: "scissors")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func header(_ record: GenBankRecord) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.nameToDisplay).font(.headline).lineLimit(1).textSelection(.enabled)
                        .help(record.description)
                    Text("\(record.length.formatted()) bp · \(record.topology?.capitalized ?? "Topology unspecified") · \(document.filename)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if record.circular, page == .map || page == .sequence || page == .split {
                    Button("Invert Selection") {
                        // A keyboard shortcut may reuse this action after the range changes.
                        guard let current = region,
                              let activeRecord = document.records.first(where: { $0.id == recordID }),
                              activeRecord.circular else { return }
                        region = GenBankCoordinates(length: activeRecord.length, origin: origin).inverted(current)
                        selectedFeature = nil
                    }
                    .buttonStyle(.borderless)
                    .keyboardShortcut("i", modifiers: .command)
                    .disabled(region == nil)
                    .help("Select all bases outside the current range (⌘I)")
                }
                if !document.warnings.isEmpty {
                    Button { showSourceWarnings.toggle() } label: {
                        Label("GenBank source warnings", systemImage: "exclamationmark.triangle")
                            .labelStyle(.iconOnly).foregroundStyle(.orange)
                    }
                    .help("Show GenBank source warnings")
                    .popover(isPresented: $showSourceWarnings) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("GenBank source warnings").font(.headline)
                                ForEach(document.warnings, id: \.self) { warning in
                                    Text(warning).font(.callout).textSelection(.enabled)
                                }
                            }.padding(12).frame(width: 360, alignment: .leading)
                        }.frame(maxHeight: 250)
                    }
                }
                if document.records.count > 1 {
                    Picker("Sequence record", selection: $recordID) {
                        ForEach(document.records) { molecule in
                            Text(molecule.nameToDisplay).tag(molecule.id)
                        }
                    }.labelsHidden()
                }
            }
            Picker("GenBank view", selection: $page) {
                ForEach(Page.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
            }.pickerStyle(.segmented).labelsHidden()
        }.padding(.horizontal, 12).padding(.vertical, 8).background(.bar)
    }

    private func map(_ record: GenBankRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle("Primer sites", isOn: $showPrimerSites).toggleStyle(.checkbox)
                Toggle("Features", isOn: $showAnnotations).toggleStyle(.checkbox)
                Spacer()
                if region != nil {
                    Button("Show Region") { page = .sequence }.buttonStyle(.borderless)
                }
                if selectedFeature != nil || region != nil {
                    Button("Clear Selection") { selectedFeature = nil; region = nil }.buttonStyle(.borderless)
                }
            }.padding(.horizontal, 12).padding(.top, 7)
            GenBankMap(record: record, title: mapTitle ?? record.name, origin: origin, showPrimers: showPrimerSites,
                       showAnnotations: showAnnotations, restrictionEnzymes: visibleRestrictionEnzymes(record),
                       selection: $selectedFeature, region: $region,
                       showSequence: { page = .sequence }, annotationMenu: { annotationMenu($0, record: record) })
        }
    }

    private func visibleRestrictionEnzymes(_ record: GenBankRecord) -> [GenBankRestrictionEnzyme] {
        guard showRestrictionCuts else { return [] }
        let names = annotatedEnzymes[record.id, default: []]
        return (restrictions[record.id] ?? []).filter { names.contains($0.name) }
    }

    @ViewBuilder private func sequence(_ record: GenBankRecord) -> some View {
        if let bases = record.sequence, !bases.isEmpty {
            let names = annotatedEnzymes[record.id, default: []]
            let enzymes = (restrictions[record.id] ?? []).filter { names.contains($0.name) }
            GenBankSequencePane(record: record, sequence: GenBankSequenceData(bases),
                                origin: $origin, region: $region, selectedFeature: $selectedFeature,
                                showAnnotations: $showAnnotations, showPrimers: $showPrimerSites,
                                showRestrictionCuts: $showRestrictionCuts, restrictionEnzymes: enzymes,
                                sequenceJump: sequenceJump,
                                saveTranslation: { try await saveTranslation(record, $0) },
                                saveAnnotation: { try await saveAnnotation(record, $0) },
                                annotationMenu: { annotationMenu($0, record: record) })
        } else {
            ContentUnavailableView("Sequence bases unavailable", systemImage: "text.alignleft")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func annotationList(_ record: GenBankRecord, primersOnly: Bool) -> some View {
        let features = record.features.filter { feature in
            (!primersOnly || feature.isPrimer) && matches([feature.label, feature.type])
        }
        let related = document.relatedPrimers.filter { matches([$0.code, $0.name] + ($0.uses ?? []).map(\.code)) }
        return VStack(spacing: 0) {
            TextField(primersOnly ? "Filter primers" : "Filter features", text: $filter)
                .textFieldStyle(.roundedBorder).padding(10)
            ScrollViewReader { scroll in
                List {
                    if !features.isEmpty {
                        Section(primersOnly ? "Annotated in GenBank" : "Annotations") {
                            ForEach(features) { feature in
                                annotationRow(feature, record: record).id(feature.id)
                            }
                        }
                    }
                    if primersOnly, !related.isEmpty {
                        Section("Related via PCR Fragment") {
                            ForEach(related) { primer in
                                primerRow(primer)
                            }
                        }
                    }
                    if features.isEmpty && (!primersOnly || related.isEmpty) {
                        Text(filter.isEmpty ? "No \(primersOnly ? "primers" : "features") in this view." : "No matches")
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.inset)
                .onChange(of: selectedFeature, initial: true) { _, value in
                    if let value, features.contains(where: { $0.id == value }) {
                        scroll.scrollTo(value, anchor: .center)
                    }
                }
            }
        }
    }

    private func matches(_ fields: [String]) -> Bool {
        filter.split(whereSeparator: \.isWhitespace)
            .allSatisfy { term in fields.contains { $0.localizedCaseInsensitiveContains(term) } }
    }

    private func annotationMenu(_ feature: GenBankRecord.Feature, record: GenBankRecord) -> GenBankFeatureMenu {
        GenBankFeatureMenu(feature: feature, bases: record.sequence,
                           rename: { annotationEdit = AnnotationEdit(feature: feature, deleting: false) },
                           delete: { annotationEdit = AnnotationEdit(feature: feature, deleting: true) })
    }

    private func annotationRow(_ feature: GenBankRecord.Feature, record: GenBankRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                region = record.selectionRegion(for: feature)
                selectedFeature = feature.id
            } label: {
                HStack {
                    Circle().fill(feature.tint).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(feature.label).fontWeight(.medium)
                    Spacer(minLength: 6)
                    Text(record.coordinates(for: feature, origin: origin)).font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityAddTraits(selectedFeature == feature.id ? .isSelected : [])
            if let protein = feature.aminoAcids {
                Text(GenBankSequenceData.groupedTranslation(protein)).font(.caption.monospaced())
                    .lineLimit(selectedFeature == feature.id ? nil : 2).textSelection(.enabled)
            }
            if selectedFeature == feature.id {
                Text(feature.type).font(.caption).foregroundStyle(.secondary)
                if let location = feature.location {
                    Text(location).font(.caption.monospaced()).textSelection(.enabled)
                }
                ForEach(feature.qualifiers.keys.sorted().filter { $0 != "translation" }, id: \.self) { key in
                    Text(key + " · " + (feature.qualifiers[key] ?? []).joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let oligo = feature.oligo {
                    primerRow(oligo)
                }
                if let bounds = record.selectionRegion(for: feature) {
                    Button("Show Bases") { region = bounds; page = .sequence }
                        .controlSize(.small)
                }
            }
        }.padding(.vertical, 3)
            .contextMenu { annotationMenu(feature, record: record) }
    }

    private func primerRow(_ primer: GenBankDocument.Primer) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(primer.code) { openLibraryRecord(primer.id) }.buttonStyle(.link)
            if primer.name != primer.code {
                Text(primer.name).font(.caption).foregroundStyle(.secondary)
            }
            if !primer.overhang.isEmpty { primerSequence("Overhang", bases: primer.overhang) }
            if !primer.annealing.isEmpty { primerSequence("Annealing", bases: primer.annealing) }
            ForEach(primer.uses ?? [], id: \.key) { use in
                HStack(spacing: 6) {
                    Button(use.code) { openLibraryRecord(use.id) }.buttonStyle(.link)
                    Text(use.role).font(.caption).foregroundStyle(.secondary)
                }
            }
        }.padding(.vertical, 3)
    }

    private func primerSequence(_ label: String, bases: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(bases).font(.caption.monospaced()).textSelection(.enabled)
        }
    }
}

private struct GenBankFeatureEditSheet: View {
    let feature: GenBankRecord.Feature
    let deleting: Bool
    let apply: (String?) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @State private var name = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(deleting ? "Delete Annotation" : "Rename Annotation").font(.headline)
            if deleting {
                Text("Remove “\(feature.label)” from the Sequence Viewer in this workspace?")
            } else {
                TextField("Annotation name", text: $name).textFieldStyle(.roundedBorder).focused($nameFocused)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.disabled(saving)
                Button(deleting ? "Delete" : "Rename", role: deleting ? .destructive : nil) {
                    Task { await save() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(saving || (!deleting && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .padding(18).frame(width: 390)
        .task {
            name = feature.label
            nameFocused = !deleting
        }
        .interactiveDismissDisabled(saving)
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            try await apply(deleting ? nil : name)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
