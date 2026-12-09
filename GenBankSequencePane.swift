import AppKit
import SwiftUI

struct GenBankSequencePane: View {
    let record: GenBankRecord
    let sequence: GenBankSequenceData
    @Binding var origin: Int
    @Binding var region: GenBankRegion?
    @Binding var selectedFeature: Int?
    @Binding var showAnnotations: Bool
    @Binding var showPrimers: Bool
    @Binding var showRestrictionCuts: Bool
    let restrictionEnzymes: [GenBankRestrictionEnzyme]
    let sequenceJump: Int?
    let saveTranslation: (GenBankTranslationInput) async throws -> Int
    let saveAnnotation: (GenBankAnnotationInput) async throws -> Int
    let annotationMenu: (GenBankRecord.Feature) -> GenBankFeatureMenu
    @State private var showComplement = true
    @State private var showTranslation = false
    @State private var showAnnotation = false
    @State private var first = ""
    @State private var last = ""
    @State private var warning = ""
    @State private var selectionDrag: SelectionDrag?
    @State private var baseFrames: [Int: BaseFrame] = [:]
    @State private var scrollSpace = UUID()

    private let indexWidth = 62.0
    private let baseWidth = 11.0
    private let groupGap = 5.0
    private var coordinates: GenBankCoordinates { .init(length: sequence.bases.count, origin: origin) }
    private var selectedBases: [UInt8] { region.map(sequence.slice) ?? [] }
    private var showsCuts: Bool { showRestrictionCuts && !restrictionEnzymes.isEmpty }
    private var showsReverse: Bool { showComplement || showsCuts }

    var body: some View {
        GeometryReader { geometry in
            let groups = max(1, min(12, Int((geometry.size.width - indexWidth - 24) / (baseWidth * 10 + groupGap))))
            let columns = groups * 10
            let tracks = annotationTracks()
            let cutMarks = showsCuts
                ? GenBankRestrictionMark.marks(for: restrictionEnzymes, coordinates: coordinates, circular: record.circular)
                : []
            ScrollViewReader { scroll in
                VStack(spacing: 0) {
                    controls { target in
                        scroll.scrollTo(target / columns * columns, anchor: .top)
                    }
                    Divider()
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(alignment: .leading, spacing: 13) {
                            ForEach(Array(stride(from: 0, to: sequence.bases.count, by: columns)), id: \.self) { start in
                                row(start: start, count: min(columns, sequence.bases.count - start),
                                    tracks: tracks, cutMarks: cutMarks)
                                    .id(start)
                            }
                        }.padding(.horizontal, 8).padding(.vertical, 10)
                    }
                    .coordinateSpace(name: scrollSpace)
                    .onPreferenceChange(BaseFrames.self) { baseFrames = $0 }
                    Divider()
                    footer
                }
                .onChange(of: selectedFeature, initial: true) { _, id in
                    guard selectionDrag == nil else { return }
                    let feature = record.features.first { $0.id == id }
                    let target = feature.flatMap(record.selectionRegion)?.start ?? sequenceJump ?? region?.start
                    if let target {
                        scroll.scrollTo(coordinates.displayIndex(target) / columns * columns, anchor: .top)
                    }
                }
                .onChange(of: origin) { _, _ in
                    syncRangeFields()
                    scroll.scrollTo(0, anchor: .top)
                }
                .onChange(of: region, initial: true) { _, _ in syncRangeFields() }
            }
        }
    }

    private func controls(jump: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 9) { rangeControls(jump: jump); Spacer(minLength: 0); actions }
                VStack(alignment: .leading, spacing: 5) {
                    rangeControls(jump: jump)
                    actions
                }
            }
            if !warning.isEmpty { Text(warning).font(.caption).foregroundStyle(.orange) }
        }
        .padding(8)
        .background(.bar)
    }

    private func rangeControls(jump: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 5) {
            TextField("Start base", text: $first, prompt: Text("Start"))
                .frame(width: 60).accessibilityLabel("Start base").onSubmit { selectRange(jump: jump) }
            Text("–").foregroundStyle(.secondary)
            TextField("End base", text: $last, prompt: Text("End"))
                .frame(width: 60).accessibilityLabel("End base").onSubmit { selectRange(jump: jump) }
            Button("Select") { selectRange(jump: jump) }
                .help("Enter a start and optional end. For circular records, an earlier end crosses the origin.")
        }
        .textFieldStyle(.roundedBorder)
    }

    private var actions: some View {
        HStack(spacing: 6) {
            Button("Annotate…") { showAnnotation = true }.disabled(region == nil)
                .popover(isPresented: $showAnnotation) {
                    if let region {
                        GenBankAnnotationPopover { name, direction in
                            let id = try await saveAnnotation(.init(start: region.start, count: region.count,
                                                                     name: name, direction: direction))
                            selectedFeature = id
                            self.region = nil
                            showAnnotation = false
                        }
                    }
                }
            Button("Translate…") { showTranslation = true }.disabled(region == nil)
                .popover(isPresented: $showTranslation) {
                    if let region {
                        GenBankTranslationView(bases: sequence.slice(region)) { name, strand, frame, direction in
                            let id = try await saveTranslation(.init(start: region.start, count: region.count,
                                                                     strand: strand == .forward ? 1 : -1,
                                                                     frame: frame, name: name, direction: direction))
                            selectedFeature = id
                            self.region = nil
                            showTranslation = false
                        }
                    }
                }
            Menu("Region") {
                if let region { GenBankCopySelection(sequence: sequence, region: region) }
                Button("Copy Sequence") {
                    GenBankCopySelection.copy(sequence.slice(.init(start: origin, count: sequence.bases.count)))
                }
                if record.circular {
                    Divider()
                    Button("Set Origin to Selection Start") {
                        if let region { origin = region.start }
                    }.disabled(region == nil)
                    Button("Reset Origin") { origin = 0 }.disabled(origin == 0)
                }
                Divider()
                Button("Clear Selection") { region = nil; selectedFeature = nil }
                    .disabled(region == nil && selectedFeature == nil)
            }
            Menu {
                Toggle("Features", isOn: $showAnnotations)
                Toggle("Primer sites", isOn: $showPrimers)
                Toggle("Restriction cuts", isOn: $showRestrictionCuts).disabled(restrictionEnzymes.isEmpty)
                Toggle("Complement strand", isOn: $showComplement)
                    .disabled(showsCuts).help("Restriction cuts are displayed on both strands.")
            } label: {
                Label("Sequence display options", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
            }
            .fixedSize()
        }
    }

    private var footer: some View {
        let composition = GenBankSequenceData.composition(selectedBases)
        return HStack(spacing: 10) {
            if let region {
                let bounds = coordinates.displayedBounds(region)
                Text("\(bounds.first.formatted())–\(bounds.last.formatted()) · \(region.count.formatted()) bp")
                    .monospacedDigit()
                if let gc = composition.gcFraction {
                    Text("GC \(gc.formatted(.percent.precision(.fractionLength(1))))")
                        .fontWeight(.semibold).monospacedDigit()
                } else {
                    Text("GC unavailable")
                }
                if composition.called < region.count {
                    Text("\(region.count - composition.called) ambiguous")
                        .foregroundStyle(.secondary)
                        .help("GC is calculated from called bases only.")
                }
            } else {
                Text("Drag to select bases. Shift-click to extend a selection.")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if origin != 0 {
                Text("Origin at source base \((origin + 1).formatted())")
                    .foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .font(.caption)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.bar)
    }

    private func selectRange(jump: (Int) -> Void) {
        guard let start = Int(first.trimmingCharacters(in: .whitespaces)),
              let end = last.trimmingCharacters(in: .whitespaces).isEmpty
                ? start : Int(last.trimmingCharacters(in: .whitespaces)),
              let range = coordinates.region(from: start, through: end, circular: record.circular) else {
            warning = record.circular ? "Enter base numbers from 1 to \(sequence.bases.count)."
                : "Enter an increasing range between 1 and \(sequence.bases.count)."
            return
        }
        region = range
        selectedFeature = nil
        warning = ""
        jump(start - 1)
    }

    private func syncRangeFields() {
        if let region {
            let bounds = coordinates.displayedBounds(region)
            first = String(bounds.first)
            last = String(bounds.last)
        } else {
            first = ""
            last = ""
        }
    }

    private func x(_ column: Int) -> Double {
        Double(column) * baseWidth + Double(column / 10) * groupGap
    }

    private func row(start: Int, count: Int, tracks: [Track],
                     cutMarks: [GenBankRestrictionMark]) -> some View {
        let bounds = start..<(start + count)
        let pieces = tracks.compactMap { track -> Track? in
            let low = max(track.span.lowerBound, start), high = min(track.span.upperBound, bounds.upperBound)
            return high > low ? track.clipped(to: low..<high) : nil
        }
        let forwardPrimers = separate(pieces.filter { $0.feature.isPrimer && $0.strand != -1 })
        let reversePrimers = separate(pieces.filter { $0.feature.isPrimer && $0.strand == -1 })
        let features = separate(pieces.filter { !$0.feature.isPrimer })
        let visibleCuts = cutMarks.compactMap { $0.visible(in: bounds) }
        let strandGap: CGFloat = visibleCuts.isEmpty ? 1 : 11
        let restrictionTrack = GenBankRestrictionTrack(marks: visibleCuts, width: x(count)) { position in
            let column = position - start
            let gap = column > 0 && column.isMultiple(of: 10) ? (column == count ? groupGap : groupGap / 2) : 0
            return x(column) - gap
        }
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(forwardPrimers.indices.reversed(), id: \.self) { index in
                trackRow(forwardPrimers[index], start: start, count: count, primer: true)
            }
            if !visibleCuts.isEmpty {
                restrictionTrack.labels.padding(.leading, indexWidth)
            }
            HStack(spacing: 0) {
                VStack(alignment: .trailing, spacing: strandGap) {
                    Text("\(start + 1)  5′").frame(height: 20)
                    if showsReverse { Text("3′").frame(height: 20) }
                }
                .foregroundStyle(.secondary).font(.system(.caption2, design: .monospaced))
                .frame(width: indexWidth - 5, alignment: .trailing).padding(.trailing, 5)
                VStack(spacing: strandGap) {
                    basesRow(start: start, count: count, complement: false)
                    if showsReverse { basesRow(start: start, count: count, complement: true) }
                }
                .overlay { if !visibleCuts.isEmpty { restrictionTrack.strokes } }
                .overlay { selectionMenu(in: bounds) }
                .overlay { selectionHandles(in: bounds) }
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: BaseFrames.self, value: [
                            start: BaseFrame(rect: geometry.frame(in: .named(scrollSpace)), count: count),
                        ])
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(scrollSpace))
                    .onChanged { updateDrag($0, start: start) }
                    .onEnded { event in
                        updateDrag(event, start: start)
                        selectionDrag = nil
                    })
                .onContinuousHover(coordinateSpace: .named(scrollSpace)) { phase in
                    if case let .active(point) = phase, handle(at: point, rowStart: start) != nil {
                        NSCursor.resizeLeftRight.set()
                    } else {
                        NSCursor.arrow.set()
                    }
                }
                VStack(alignment: .leading, spacing: strandGap) {
                    Text("3′").frame(height: 20)
                    if showsReverse { Text("5′").frame(height: 20) }
                }
                .font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                .padding(.leading, 4)
            }
            if showsReverse {
                ForEach(reversePrimers.indices, id: \.self) { index in
                    trackRow(reversePrimers[index], start: start, count: count, primer: true)
                }
            }
            ForEach(features.indices, id: \.self) { index in
                trackRow(features[index], start: start, count: count, primer: false)
            }
        }
        .font(.system(size: 12, weight: .medium, design: .monospaced))
    }

    private func basesRow(start: Int, count: Int, complement: Bool) -> some View {
        let feature = record.features.first { $0.id == selectedFeature }
        let text = String(decoding: (0..<count).map { column in
            let base = sequence.bases[coordinates.sourceIndex(start + column)]
            return complement ? GenBankSequenceData.complement(base) : base
        }, as: UTF8.self)
        return Canvas { context, _ in
            for column in 0..<count {
                let source = coordinates.sourceIndex(start + column)
                let base = sequence.bases[source]
                let letter = complement ? GenBankSequenceData.complement(base) : base
                let point = CGPoint(x: x(column), y: 0)
                let highlight: Color?
                if let region, coordinates.contains(source, in: region) {
                    highlight = .accentColor
                } else if let feature, feature.segments.contains(where: { $0.start <= source && source < $0.end }) {
                    highlight = feature.tint
                } else {
                    highlight = nil
                }
                if let highlight {
                    let box = CGRect(origin: point, size: CGSize(width: baseWidth, height: 20))
                    context.fill(Path(box), with: .color(highlight.opacity(0.27)))
                }
                context.draw(
                    Text(String(decoding: [letter], as: UTF8.self))
                        .font(.system(size: 13, weight: complement ? .regular : .semibold, design: .monospaced))
                        .foregroundStyle(complement ? Color.secondary : Color.primary),
                    at: CGPoint(x: point.x + baseWidth / 2, y: 10)
                )
            }
        }
        .frame(width: x(count), height: 20)
        .accessibilityLabel("\(complement ? "Reverse complement" : "Template") strand, bases \(start + 1) through \(start + count)")
        .accessibilityValue(text)
    }

    private func index(at point: CGPoint, fallback: Int) -> Int {
        guard let frame = baseFrames.min(by: { abs($0.value.rect.midY - point.y) <
                                              abs($1.value.rect.midY - point.y) }) else {
            return fallback
        }
        let local = point.x - frame.value.rect.minX
        let group = max(0, Int(local / (baseWidth * 10 + groupGap)))
        let column = group * 10 + max(0, min(9, Int((local - x(group * 10)) / baseWidth)))
        return frame.key + max(0, min(column, frame.value.count - 1))
    }

    private func selectionMenu(in row: Range<Int>) -> some View {
        GeometryReader { layout in
            if let region {
                let spans = coordinates.displaySpans(region).filter(row.overlaps)
                ForEach(Array(spans.enumerated()), id: \.offset) { _, span in
                    let overlap = row.clamped(to: span)
                    let left = x(overlap.lowerBound - row.lowerBound)
                    let right = x(overlap.upperBound - row.lowerBound - 1) + baseWidth
                    Color.clear
                        .frame(width: right - left, height: layout.size.height)
                        .contentShape(Rectangle())
                        .contextMenu { GenBankCopySelection(sequence: sequence, region: region) }
                        .position(x: (left + right) / 2, y: layout.size.height / 2)
                }
            }
        }
    }

    private func handleX(_ edge: GenBankSelectionEdge, in row: Range<Int>, region: GenBankRegion) -> Double? {
        let index = edge.displayIndex(in: region, coordinates: coordinates)
        guard row.contains(index) else { return nil }
        return x(index - row.lowerBound) + (edge == .start ? 1 : baseWidth - 1)
    }

    private func selectionHandles(in row: Range<Int>) -> some View {
        GeometryReader { layout in
            if let region {
                ForEach(GenBankSelectionEdge.allCases, id: \.self) { edge in
                    if let position = handleX(edge, in: row, region: region) {
                        GenBankSelectionHandle(edge: edge, height: layout.size.height)
                            .position(x: position, y: layout.size.height / 2)
                    }
                }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func handle(at point: CGPoint, rowStart: Int) -> GenBankSelectionEdge? {
        guard let region, let frame = baseFrames[rowStart] else { return nil }
        let row = rowStart..<(rowStart + frame.count)
        return GenBankSelectionEdge.allCases.first { edge in
            guard let position = handleX(edge, in: row, region: region) else { return false }
            return abs(point.x - frame.rect.minX - position) <= 4
        }
    }

    private enum SelectionDrag {
        case select(anchor: Int)
        case resize(GenBankSelectionResize)
    }

    private func updateDrag(_ event: DragGesture.Value, start: Int) {
        let end = index(at: event.location, fallback: start)
        if selectionDrag == nil {
            if let region, let edge = handle(at: event.startLocation, rowStart: start) {
                selectionDrag = .resize(.init(edge: edge, initial: region,
                                              coordinates: coordinates, circular: record.circular))
            } else if NSApp.currentEvent?.modifierFlags.contains(.shift) == true, let region {
                selectionDrag = .select(anchor: coordinates.displayIndex(region.start))
            } else {
                selectionDrag = .select(anchor: index(at: event.startLocation, fallback: start))
            }
            selectedFeature = nil
            warning = ""
        }
        switch selectionDrag {
        case let .select(anchor):
            region = coordinates.region(from: min(anchor, end) + 1, through: max(anchor, end) + 1,
                                        circular: record.circular)
        case let .resize(resize):
            let inset = resize.edge == .start ? baseWidth / 2 - 1 : 1 - baseWidth / 2
            let point = CGPoint(x: event.location.x + inset, y: event.location.y)
            region = resize.region(movingTo: index(at: point, fallback: end))
        case nil:
            break
        }
    }

    private struct Track {
        let feature: GenBankRecord.Feature
        let span: Range<Int>
        let strand: Int
        let arrow: Int
        let overhangBases: [Int: UInt8]
        let residues: [Int: UInt8]

        func clipped(to visible: Range<Int>) -> Track {
            let direction = (arrow > 0 && visible.upperBound == span.upperBound)
                || (arrow < 0 && visible.lowerBound == span.lowerBound) ? arrow : 0
            return Track(feature: feature, span: visible, strand: strand, arrow: direction,
                         overhangBases: overhangBases, residues: residues)
        }
    }

    private func annotationTracks() -> [Track] {
        record.features.filter { $0.type != "source" && ($0.isPrimer ? showPrimers : showAnnotations) }
            .flatMap { feature -> [Track] in
                let residues = feature.residues(in: sequence)
                return feature.segments.enumerated().flatMap { index, segment -> [Track] in
                    guard segment.end > segment.start else { return [] }
                    let strand = segment.strand ?? 0
                    let reverse = strand == -1
                    let overhang = index == feature.fivePrimeSegment && (strand == 1 || reverse)
                        ? feature.primerOverhang : nil
                    let aligned = overhang.map {
                        coordinates.alignedPrimerOverhang($0, beside: segment.start..<segment.end,
                                                          reverse: reverse, circular: record.circular)
                    } ?? [:]
                    let start = segment.start - (reverse ? 0 : aligned.count)
                    let parts = coordinates.displaySpans(.init(start: start,
                        count: segment.end - segment.start + aligned.count))
                    return parts.enumerated().map { piece, span in
                        let arrow = piece == (reverse ? 0 : parts.count - 1) ? feature.tipDirection(for: index) : 0
                        return Track(feature: feature, span: span, strand: strand, arrow: arrow,
                                     overhangBases: aligned, residues: residues)
                    }
                }
            }
    }

    private func separate(_ parts: [Track]) -> [[Track]] {
        var lanes: [[Track]] = []
        for part in parts.sorted(by: { ($0.span.lowerBound, $0.span.upperBound, $0.feature.id) <
                                      ($1.span.lowerBound, $1.span.upperBound, $1.feature.id) }) {
            if let index = lanes.firstIndex(where: { ($0.last?.span.upperBound ?? 0) <= part.span.lowerBound }) {
                lanes[index].append(part)
            } else {
                lanes.append([part])
            }
        }
        return lanes
    }

    private func trackRow(_ lane: [Track], start: Int, count: Int, primer: Bool) -> some View {
        let height: Double = primer || lane.contains(where: { !$0.residues.isEmpty }) ? 35 : 19
        return ZStack(alignment: .topLeading) {
            ForEach(lane.indices, id: \.self) { index in
                let part = lane[index]
                let low = x(part.span.lowerBound - start)
                let high = x(part.span.upperBound - start - 1) + baseWidth
                track(part, width: high - low, rowStart: start, primer: primer).offset(x: low)
            }
        }
        .frame(width: x(count), height: height, alignment: .topLeading)
        .padding(.leading, indexWidth)
    }

    private func track(_ part: Track, width: Double, rowStart: Int, primer: Bool) -> some View {
        let active = part.feature.id == selectedFeature
        let shape = GenBankFeatureBar(direction: part.arrow)
        let overhang = part.feature.primerOverhang
        let coordinatesLabel = record.coordinates(for: part.feature, origin: origin)
        let letters = part.span.compactMap { part.residues[coordinates.sourceIndex($0)] }
        let aminoAcids = letters.isEmpty ? nil : "Amino acids · " + String(decoding: letters, as: UTF8.self)
        let help = [part.feature.label, coordinatesLabel,
                    overhang.map { "5′ overhang · " + $0 }, aminoAcids].compactMap { $0 }.joined(separator: "\n")
        let tint = part.feature.tint
        return Button {
            region = record.selectionRegion(for: part.feature)
            warning = ""
            selectedFeature = part.feature.id
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topLeading) {
                    shape.fill(tint.opacity(active ? 0.42 : 0.18))
                    if primer {
                        primerBases(part, rowStart: rowStart).clipShape(shape)
                    }
                    trackLabel(part, rowStart: rowStart, primer: primer)
                    shape.stroke(tint.opacity(active ? 1 : 0.5), lineWidth: 1).allowsHitTesting(false)
                }.frame(width: width, height: primer ? 34 : 18)
                if !primer && !part.residues.isEmpty {
                    residueTrack(part, rowStart: rowStart)
                        .frame(width: width, height: 16)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(part.feature.label)
        .accessibilityValue(help)
        .accessibilityAddTraits(active ? .isSelected : [])
        .contextMenu { annotationMenu(part.feature) }
    }

    private func residueTrack(_ part: Track, rowStart: Int) -> some View {
        let left = x(part.span.lowerBound - rowStart)
        return Canvas { context, _ in
            for displayIndex in part.span {
                guard let residue = part.residues[coordinates.sourceIndex(displayIndex)] else { continue }
                let at = x(displayIndex - rowStart) - left + baseWidth / 2
                context.draw(Text(String(decoding: [residue], as: UTF8.self))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced)),
                             at: CGPoint(x: at, y: 8))
            }
        }
        .background(part.feature.tint.opacity(0.10))
        .accessibilityHidden(true)
    }

    private func trackLabel(_ part: Track, rowStart: Int, primer: Bool) -> some View {
        let bases = part.span.filter { part.overhangBases[$0] == nil }
        let reverse = part.strand == -1
        return Group {
            if let first = bases.first, let last = bases.last {
                let left = x(first - rowStart) - x(part.span.lowerBound - rowStart)
                let width = x(last - rowStart) - x(first - rowStart) + baseWidth
                Text(part.feature.label).font(.caption).lineLimit(1)
                    .padding(.leading, part.arrow < 0 ? min(9, width / 2) : 3)
                    .padding(.trailing, part.arrow > 0 ? min(9, width / 2) : 3)
                    .frame(width: width, height: 18, alignment: reverse ? .trailing : .leading)
                    .clipped()
                    .offset(x: left, y: primer && reverse ? 13 : 0)
                    .allowsHitTesting(false)
            }
        }
    }

    private func primerBases(_ part: Track, rowStart: Int) -> some View {
        let left = x(part.span.lowerBound - rowStart)
        let reverse = part.strand == -1
        return Canvas { context, size in
            for index in part.span {
                let base = sequence.bases[coordinates.sourceIndex(index)]
                let template = reverse ? GenBankSequenceData.complement(base) : base
                let overhang = part.overhangBases[index]
                let letter = overhang ?? template
                let offset = x(index - rowStart) - left
                let matches = overhang == template
                if overhang != nil {
                    let box = CGRect(x: offset, y: 0, width: baseWidth, height: size.height)
                    context.fill(Path(box), with: .color(.orange.opacity(matches ? 1 : 0.26)))
                    if !matches { hatch(box, in: context) }
                }
                context.draw(Text(String(decoding: [letter], as: UTF8.self))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(matches ? Color.black : Color.primary),
                             at: CGPoint(x: offset + baseWidth / 2, y: reverse ? 7 : size.height - 7))
            }
        }
    }

    private func hatch(_ box: CGRect, in context: GraphicsContext) {
        var clipped = context
        clipped.clip(to: Path(box))
        let strokes = Path { path in
            for x in stride(from: box.minX - box.height, to: box.maxX, by: 5) {
                path.move(to: CGPoint(x: x, y: box.maxY))
                path.addLine(to: CGPoint(x: x + box.height, y: box.minY))
            }
        }
        clipped.stroke(strokes, with: .color(.orange.opacity(0.78)), lineWidth: 0.9)
    }

    private struct BaseFrame: Equatable {
        let rect: CGRect
        let count: Int
    }

    private struct BaseFrames: PreferenceKey {
        static let defaultValue: [Int: BaseFrame] = [:]
        static func reduce(value: inout [Int: BaseFrame], nextValue: () -> [Int: BaseFrame]) {
            value.merge(nextValue(), uniquingKeysWith: { _, next in next })
        }
    }
}

private struct GenBankAnnotationPopover: View {
    let save: (String, GenBankAnnotationDirection) async throws -> Void
    @State private var direction = GenBankAnnotationDirection.none

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Annotate Selected Region").font(.headline)
            GenBankAnnotationEditor(direction: $direction, save: save)
        }
        .padding(14).frame(width: 350)
    }
}

private struct GenBankAnnotationEditor: View {
    @Binding var direction: GenBankAnnotationDirection
    var canSave = true
    let save: (String, GenBankAnnotationDirection) async throws -> Void
    @State private var name = ""
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        Picker("Direction", selection: $direction) {
            ForEach(GenBankAnnotationDirection.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        HStack {
            TextField("Annotation name", text: $name).textFieldStyle(.roundedBorder)
            Button(saving ? "Saving…" : "Create Annotation") {
                let annotationName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let selectedDirection = direction
                saving = true
                failure = nil
                Task {
                    defer { saving = false }
                    do { try await save(annotationName, selectedDirection) }
                    catch { failure = error.localizedDescription }
                }
            }
            .disabled(!canSave || saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        if let failure { Text(failure).font(.caption).foregroundStyle(.orange) }
    }
}

private struct GenBankTranslationView: View {
    let bases: [UInt8]
    let createAnnotation: (String, GenBankSequenceData.Strand, Int, GenBankAnnotationDirection) async throws -> Void
    @State private var strand = GenBankSequenceData.Strand.forward
    @State private var frame = 0
    @State private var chosenDirection: GenBankAnnotationDirection?

    private var direction: Binding<GenBankAnnotationDirection> {
        Binding(get: { chosenDirection ?? (strand == .forward ? .forward : .reverse) },
                set: { chosenDirection = $0 })
    }

    var body: some View {
        let result = GenBankSequenceData.translate(bases, strand: strand, frame: frame)
        VStack(alignment: .leading, spacing: 10) {
            Text("Translate Selected Region").font(.headline)
            Picker("Strand", selection: $strand) {
                ForEach(GenBankSequenceData.Strand.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Reading frame", selection: $frame) {
                ForEach(0..<3) { Text(String($0 + 1)).tag($0) }
            }.pickerStyle(.segmented)
            Text("Standard genetic code · \(result.aminoAcids.count.formatted()) amino acids")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                Text(result.aminoAcids.isEmpty ? "The selected frame has no complete codon."
                     : GenBankSequenceData.groupedTranslation(result.aminoAcids))
                    .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 45, maxHeight: 160)
            HStack {
                Text("X ambiguous · * stop" + (result.trailingBases == 0 ? "" : " · \(result.trailingBases) trailing bases"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Copy Translation") {
                    GenBankCopySelection.copy(result.aminoAcids)
                }.disabled(result.aminoAcids.isEmpty)
            }
            Divider()
            GenBankAnnotationEditor(direction: direction, canSave: !result.aminoAcids.isEmpty) { name, direction in
                try await createAnnotation(name, strand, frame, direction)
            }
        }.padding(14).frame(width: 380)
    }
}
