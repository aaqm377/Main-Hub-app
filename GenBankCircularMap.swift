import AppKit
import SwiftUI

struct GenBankCircularMap: View {
    let title: String
    let coordinates: GenBankCoordinates
    let features: [GenBankRecord.Feature]
    let enzymes: [GenBankRestrictionEnzyme]
    let selection: Int?
    let region: GenBankRegion?
    let sequence: String?
    let labelPrimers: Bool
    let zoom: CGFloat
    let scaleZoom: (CGFloat) -> Void
    let featureCoordinates: (GenBankRecord.Feature) -> String
    let selectFeature: (GenBankRecord.Feature) -> Void
    let selectBase: (CGFloat) -> Void
    let selectCut: (Int) -> Void
    let resizeRegion: (GenBankRegion) -> Void
    let showSequence: () -> Void
    let annotationMenu: (GenBankRecord.Feature) -> GenBankFeatureMenu
    @State private var rotation: CGFloat = 0
    @GestureState private var rotationDelta: CGFloat = 0
    @State private var resize: GenBankSelectionResize?
    @Namespace private var mapSpace

    private let ink = Color(red: 0.17, green: 0.22, blue: 0.25)
    private let paper = Color(red: 0.975, green: 0.977, blue: 0.968)
    private let restrictionInk = Color(red: 0.65, green: 0.27, blue: 0.14)

    var body: some View {
        GeometryReader { area in
            let layout = CircularMapLayout(size: area.size, length: coordinates.length,
                                           zoom: zoom, rotation: rotation + rotationDelta)
            let tracks = featureTracks(layout)
            let cuts = restrictionMarks()
            let labels = labelEntries(tracks, cuts: cuts, layout: layout)
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    Color.clear.contentShape(Rectangle())
                    radiusGuide(layout)
                    ruler(layout)
                    if let region {
                        ForEach(Array(coordinates.displaySpans(region).enumerated()), id: \.offset) { _, span in
                            let shape = arc(span, radius: layout.radius, width: 8, direction: 0, layout: layout)
                            shape.fill(Color.accentColor.opacity(0.8))
                                .contentShape(shape)
                                .gesture(SpatialTapGesture(coordinateSpace: .named(mapSpace)).onEnded {
                                    selectBase(layout.fraction(at: $0.location))
                                })
                                .contextMenu {
                                    if let sequence { GenBankCopySelection(sequence: .init(sequence), region: region) }
                                }
                        }
                    }
                    ForEach(tracks) { track in
                        featureButton(track, layout: layout)
                    }
                    ForEach(cuts) { cut in
                        cutButton(cut, layout: layout)
                    }
                    ForEach(layout.placeLabels(labels)) { label in
                        callout(label, layout: layout)
                    }
                    titleBlock(layout)
                }
                .simultaneousGesture(rotationGesture(layout))
                if let region {
                    ForEach(GenBankSelectionEdge.allCases, id: \.self) { edge in
                        selectionHandle(edge, region: region, layout: layout)
                    }
                }
            }
            .frame(width: area.size.width, height: area.size.height)
            .coordinateSpace(name: mapSpace)
        }
        .background {
            GenBankMapWheelInput(scroll: handleWheel)
        }
        .background(paper)
        .clipped()
    }

    private func handleWheel(_ event: NSEvent) {
        // Ignore inertia so releasing Command at the end of a zoom does not rotate the map.
        guard event.momentumPhase.isEmpty else { return }
        let precise = event.hasPreciseScrollingDeltas
        let vertical = precise ? event.scrollingDeltaY : event.deltaY
        let horizontal = precise ? event.scrollingDeltaX : event.deltaX
        let delta = vertical == 0 ? horizontal : vertical
        guard delta != 0 else { return }
        if event.modifierFlags.contains(.command) {
            scaleZoom(pow(1.35, precise ? delta / 36 : delta))
        } else {
            rotation = (rotation + delta * (precise ? 0.006 : .pi / 18))
                .truncatingRemainder(dividingBy: 2 * .pi)
        }
    }

    private func rotationGesture(_ layout: CircularMapLayout) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(mapSpace))
            .updating($rotationDelta) { event, delta, _ in
                delta = layout.rotationDelta(from: event.startLocation, to: event.location)
            }
            .onEnded { event in
                rotation = (rotation + layout.rotationDelta(from: event.startLocation, to: event.location))
                    .truncatingRemainder(dividingBy: 2 * .pi)
            }
    }

    private func selectionHandle(_ edge: GenBankSelectionEdge, region: GenBankRegion, layout: CircularMapLayout) -> some View {
        let endpoint = edge.displayIndex(in: region, coordinates: coordinates)
        let angle = layout.angle(endpoint + (edge == .start ? 0 : 1))
        let radius = layout.radius + (edge == .start ? -7 : 7)
        return GenBankSelectionHandle(edge: edge, height: 13)
            .rotationEffect(.radians(angle + (edge == .start ? .pi : 0)))
            .frame(width: 15, height: 15).contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named(mapSpace))
                .onChanged { event in
                    let edit = resize ?? .init(edge: edge, initial: region, coordinates: coordinates, circular: true)
                    let original = edit.edge.displayIndex(in: edit.initial, coordinates: coordinates)
                    let offset = layout.fraction(at: event.location) - layout.fraction(at: event.startLocation)
                    let index = coordinates.wrap(original + Int((offset * CGFloat(coordinates.length)).rounded()))
                    resize = edit
                    resizeRegion(edit.region(movingTo: index))
                }
                .onEnded { _ in resize = nil })
            .onHover { ($0 ? NSCursor.openHand : NSCursor.arrow).set() }
            .help(edge.label + " · drag to resize")
            .accessibilityLabel(edge.label)
            .position(layout.point(angle: angle, radius: radius))
            .zIndex(5)
    }

    private func radiusGuide(_ layout: CircularMapLayout) -> some View {
        Circle().strokeBorder(ink.opacity(0.08), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            .frame(width: layout.radius * 1.58, height: layout.radius * 1.58)
            .position(layout.center)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func ruler(_ layout: CircularMapLayout) -> some View {
        let diameter = layout.radius * 2
        return ZStack(alignment: .topLeading) {
            Circle()
                .strokeBorder(ink.opacity(0.65), lineWidth: 2)
                .frame(width: diameter, height: diameter)
                .contentShape(Circle().stroke(lineWidth: 18))
                .gesture(SpatialTapGesture(coordinateSpace: .named(mapSpace)).onEnded { event in
                    selectBase(layout.fraction(at: event.location))
                })
                .position(layout.center)
            Canvas { context, _ in
                for tick in layout.ticks {
                    let angle = layout.angle(tick.position)
                    var tickPath = Path()
                    tickPath.move(to: layout.point(angle: angle, radius: layout.radius))
                    tickPath.addLine(to: layout.point(angle: angle, radius: layout.radius - (tick.major ? 6 : 3)))
                    context.stroke(tickPath, with: .color(ink.opacity(tick.major ? 0.75 : 0.32)), lineWidth: 1)
                    let nearTopLabel = abs(layout.point(angle: angle, radius: layout.radius).x - layout.top.x) < 38
                        && cos(angle) > 0.9
                    if tick.major && layout.radius >= 46 && !nearTopLabel {
                        let label = Text((tick.position + 1).formatted())
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(ink.opacity(0.85))
                        context.draw(label, at: layout.point(angle: angle, radius: layout.radius + 10))
                    }
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
            if coordinates.length > 0 {
                let base = coordinates.wrap(Int(layout.fraction(at: layout.top) * CGFloat(coordinates.length))) + 1
                Text("Top base \(base.formatted())")
                    .font(.caption.monospacedDigit()).foregroundStyle(ink)
                    .position(x: layout.top.x, y: max(9, layout.top.y - 15))
                    .allowsHitTesting(false)
            }
        }
        .help("Click to select a base. Drag or scroll to rotate. Hold ⌘ while scrolling to zoom.")
        .accessibilityLabel("Base pair ruler")
    }

    private func titleBlock(_ layout: CircularMapLayout) -> some View {
        VStack(spacing: 5) {
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(2).minimumScaleFactor(0.72)
            Text("\(coordinates.length.formatted()) bp").font(.system(.caption, design: .monospaced))
                .foregroundStyle(ink.opacity(0.65))
        }
        .foregroundStyle(ink)
        .multilineTextAlignment(.center)
        .frame(width: layout.radius * 0.86)
        .position(layout.center)
        .allowsHitTesting(false)
    }

    private struct FeatureTrack: Identifiable {
        let feature: GenBankRecord.Feature
        let piece: Int
        let span: Range<Int>
        let radius: CGFloat
        let width: CGFloat
        let strand: Int
        let arrow: Int
        let inlineLabel: String?

        var id: String { "\(feature.id):\(piece)" }
        var midpoint: CGFloat { (CGFloat(span.lowerBound) + CGFloat(span.upperBound)) / 2 }
    }

    private func featureTracks(_ layout: CircularMapLayout) -> [FeatureTrack] {
        var occupied: [Int: [Range<Int>]] = [:]
        return features.flatMap { feature -> [FeatureTrack] in
            let category = trackIndex(feature)
            let sourceSpans = feature.segments.enumerated().flatMap { ordinal, segment -> [(Range<Int>, Int, Int)] in
                let strand = segment.strand ?? 0
                let spans = coordinates.displaySpans(.init(start: segment.start, count: segment.end - segment.start))
                return spans.enumerated().map { index, span in
                    (span, strand, index == (strand < 0 ? 0 : spans.count - 1)
                        ? feature.tipDirection(for: ordinal) : 0)
                }
            }
            let displaySpans = sourceSpans.map(\.0)
            let width = min(feature.isPrimer ? 7.0 : 15.0, layout.radius * (feature.isPrimer ? 0.057 : 0.107))
            let overlaps = displaySpans.contains { span in
                occupied[category, default: []].contains { $0.overlaps(span) }
            }
            occupied[category, default: []].append(contentsOf: displaySpans)
            return sourceSpans.enumerated().map { index, item in
                let (span, strand, arrow) = item
                let track = feature.isPrimer && strand < 0 ? category + 1 : category
                let radius = layout.radius - layout.fitRadius * (0.20 + CGFloat(track) * 0.106) - (overlaps ? width * 0.37 : 0)
                let arcLength = CGFloat(span.count) / CGFloat(max(1, coordinates.length)) * 2 * .pi * radius
                let inline = !feature.isPrimer && width >= 12
                    && arcLength > CGFloat(feature.label.count) * 6.1 + 17
                    && index == displaySpans.indices.max(by: { displaySpans[$0].count < displaySpans[$1].count })
                return FeatureTrack(feature: feature, piece: index, span: span, radius: radius, width: width,
                                    strand: strand, arrow: arrow, inlineLabel: inline ? feature.label : nil)
            }
        }
    }

    private func trackIndex(_ feature: GenBankRecord.Feature) -> Int {
        if feature.isPrimer { return 3 }
        switch feature.type {
        case "CDS", "rep_origin", "oriT": return 0
        case "gene", "translation", "misc_feature": return 1
        default: return 2
        }
    }

    private func featureButton(_ track: FeatureTrack, layout: CircularMapLayout) -> some View {
        let shape = arc(track.span, radius: track.radius, width: track.width, direction: track.arrow, layout: layout)
        let feature = track.feature
        let selected = feature.id == selection
        let tint = mapColor(feature, strand: track.strand)
        return Button { selectFeature(feature) } label: {
            shape.fill(tint)
                .overlay(shape.stroke(ink.opacity(selected ? 0.95 : 0.48), lineWidth: selected ? 2 : 0.65))
                .overlay {
                    if let label = track.inlineLabel {
                        inlineLabel(label, track: track, layout: layout)
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(feature.label + " · " + featureCoordinates(feature))
        .accessibilityLabel(feature.label)
        .accessibilityValue(featureCoordinates(feature))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button("Show in Sequence") { selectFeature(feature); showSequence() }
            annotationMenu(feature)
        }
        .zIndex(selected ? 2 : 1)
    }

    private func inlineLabel(_ name: String, track: FeatureTrack, layout: CircularMapLayout) -> some View {
        let angle = layout.angle(track.midpoint)
        let reversed = cos(angle) < 0
        return Text(name).font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.black).lineLimit(1).fixedSize()
            .padding(.horizontal, 2).background(paper.opacity(0.79), in: .rect(cornerRadius: 2))
            .rotationEffect(.radians(angle - (reversed ? .pi : 0)))
            .position(layout.point(angle: angle, radius: track.radius))
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func mapColor(_ feature: GenBankRecord.Feature, strand: Int) -> Color {
        let keys = strand < 0 ? ["ApEinfo_revcolor", "ApEinfo_fwdcolor"] : ["ApEinfo_fwdcolor"]
        for key in keys {
            if let hex = feature.qualifiers[key]?.first?.trimmingCharacters(in: .whitespacesAndNewlines),
               hex.count == 7, hex.first == "#", let rgb = UInt32(hex.dropFirst(), radix: 16) {
                return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                             blue: Double(rgb & 255) / 255)
            }
        }
        if feature.isPrimer {
            return strand < 0 ? Color(red: 0.53, green: 0.73, blue: 0.91) : Color(red: 0.96, green: 0.58, blue: 0.45)
        }
        return feature.tint.opacity(0.45)
    }

    private struct CutMark: Identifiable {
        let enzyme: String
        let base: Int
        var id: String { "\(enzyme):\(base)" }
    }

    private func restrictionMarks() -> [CutMark] {
        enzymes.flatMap { enzyme in
            Set(enzyme.sites.flatMap { $0.cuts.map(\.forward) })
                .map(coordinates.displayIndex).sorted().map { CutMark(enzyme: enzyme.name, base: $0) }
        }
    }

    private func cutButton(_ cut: CutMark, layout: CircularMapLayout) -> some View {
        let angle = layout.angle(cut.base)
        let point = layout.point(angle: angle, radius: layout.radius)
        return Button { selectCut(cut.base) } label: {
            RoundedRectangle(cornerRadius: 1).fill(restrictionInk).frame(width: 3, height: 15)
                .padding(.horizontal, 4).contentShape(Rectangle()).rotationEffect(.radians(angle))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(cut.enzyme + " cut")
        .accessibilityValue(cutPosition(cut))
        .help(cut.enzyme + " · " + cutPosition(cut))
        .position(point)
        .zIndex(3)
    }

    private func cutPosition(_ cut: CutMark) -> String {
        let before = cut.base == 0 ? coordinates.length : cut.base
        return "Base \(before)^\(cut.base + 1)"
    }

    private enum MapLabelContent {
        case feature(GenBankRecord.Feature)
        case cut(CutMark)
    }

    private func labelEntries(_ tracks: [FeatureTrack], cuts: [CutMark],
                              layout: CircularMapLayout) -> [CircularMapLayout.Entry<MapLabelContent>] {
        let grouped = Dictionary(grouping: tracks) { $0.feature.id }
        let entries = features.compactMap { feature -> CircularMapLayout.Entry<MapLabelContent>? in
            let active = feature.id == selection
            guard !feature.isPrimer || labelPrimers || active,
                  let track = grouped[feature.id]?.max(by: { $0.span.count < $1.span.count }),
                  track.inlineLabel == nil || active else { return nil }
            return .init(id: "feature:\(feature.id)", angle: layout.angle(track.midpoint),
                         priority: active ? 0 : feature.isPrimer ? 3 : 2, content: .feature(feature))
        }
        return entries + cuts.map { cut in
            .init(id: "cut:" + cut.id, angle: layout.angle(cut.base), priority: 1, content: .cut(cut))
        }
    }

    private func callout(_ label: CircularMapLayout.Label<MapLabelContent>, layout: CircularMapLayout) -> some View {
        let labelText: String
        let details: String
        let selected: Bool
        let color: Color
        switch label.entry.content {
        case .feature(let feature):
            labelText = shortLabel(feature)
            details = feature.label + " · " + featureCoordinates(feature)
            selected = feature.id == selection
            color = ink
        case .cut(let cut):
            labelText = cut.enzyme
            details = cut.enzyme + " · " + cutPosition(cut)
            selected = false
            color = restrictionInk
        }
        let edge = layout.point(angle: label.entry.angle, radius: layout.radius + 3)
        let elbow = layout.point(angle: label.entry.angle, radius: layout.radius + 15)
        let connectorX = layout.center.x + (label.right ? layout.labelInset : -layout.labelInset)
        let labelX = connectorX + (label.right ? 4 : -4)
        let available = max(16, label.right ? layout.size.width - labelX - 8 : labelX - 8)
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: edge)
                path.addLine(to: elbow)
                path.addLine(to: CGPoint(x: connectorX, y: label.y))
            }
            .stroke(color.opacity(selected ? 0.9 : 0.38), lineWidth: selected ? 1.4 : 0.75)
            .allowsHitTesting(false)
            Button {
                switch label.entry.content {
                case .feature(let feature): selectFeature(feature)
                case .cut(let cut): selectCut(cut.base)
                }
            } label: {
                Text(labelText)
                    .font(.system(size: 10, weight: selected ? .bold : .medium))
                    .foregroundStyle(color).lineLimit(1).truncationMode(.tail)
                    .padding(2)
                    .background(selected ? Color.accentColor.opacity(0.14) : .clear, in: .rect(cornerRadius: 3))
                    .frame(width: available, alignment: label.right ? .leading : .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(labelText)
            .help(details)
            .position(x: labelX + (label.right ? available / 2 : -available / 2), y: label.y)
        }
        .zIndex(4)
    }

    private func shortLabel(_ feature: GenBankRecord.Feature) -> String {
        if let code = feature.oligo?.code { return code }
        if feature.isPrimer, let prefix = feature.label.split(separator: ";", maxSplits: 1).first,
           prefix.range(of: #"^oAQM[0-9]+(\.[0-9]+)?$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return String(prefix)
        }
        return feature.label
    }

    private func arc(_ span: Range<Int>, radius: CGFloat, width: CGFloat, direction: Int,
                     layout: CircularMapLayout) -> CircularFeatureArc {
        CircularFeatureArc(start: layout.angle(span.lowerBound), end: layout.angle(span.upperBound),
                           center: layout.center, radius: radius, width: width, direction: direction)
    }
}

/// Listens only over the visible map, leaving its SwiftUI click and drag targets in place.
private struct GenBankMapWheelInput: NSViewRepresentable {
    let scroll: (NSEvent) -> Void

    func makeNSView(context: Context) -> WheelView { WheelView() }

    func updateNSView(_ view: WheelView, context: Context) {
        view.scroll = scroll
    }

    final class WheelView: NSView {
        var scroll: ((NSEvent) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window, let scroll = self.scroll,
                      !self.isHiddenOrHasHiddenAncestor,
                      self.visibleRect.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                scroll(event)
                return nil
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct CircularMapLayout {
    struct Tick {
        let position: Int
        let major: Bool
    }

    struct Entry<Content>: Identifiable {
        let id: String
        let angle: CGFloat
        let priority: Int
        let content: Content
    }

    struct Label<Content>: Identifiable {
        let entry: Entry<Content>
        let right: Bool
        let y: CGFloat
        var id: String { entry.id }
    }

    let size: CGSize
    let length: Int
    let zoom: CGFloat
    let rotation: CGFloat

    var fitRadius: CGFloat { max(10, min(size.height * 0.385, size.width * 0.29)) }
    var radius: CGFloat { fitRadius * zoom }
    var top: CGPoint { .init(x: size.width / 2, y: size.height / 2 - fitRadius) }
    var center: CGPoint { .init(x: top.x, y: top.y + radius) }
    var labelInset: CGFloat { zoom == 1 ? radius + 26 : min(radius + 26, size.width * 0.35) }

    func angle(_ position: Int) -> CGFloat { angle(CGFloat(position)) }

    func angle(_ position: CGFloat) -> CGFloat {
        position / CGFloat(max(1, length)) * (2 * .pi) + rotation
    }

    func point(angle: CGFloat, radius: CGFloat) -> CGPoint {
        .init(x: center.x + sin(angle) * radius, y: center.y - cos(angle) * radius)
    }

    func fraction(at point: CGPoint) -> CGFloat {
        let turn = ((bearing(at: point) - rotation) / (2 * .pi)).truncatingRemainder(dividingBy: 1)
        return turn < 0 ? turn + 1 : turn
    }

    func rotationDelta(from start: CGPoint, to end: CGPoint) -> CGFloat {
        if hypot(start.x - center.x, start.y - center.y) < 20 {
            return (end.x - start.x) / radius
        }
        return bearing(at: end) - bearing(at: start)
    }

    private func bearing(at point: CGPoint) -> CGFloat {
        atan2(point.x - center.x, center.y - point.y)
    }

    var ticks: [Tick] {
        guard length > 0 else { return [] }
        let target = max(4, min(Int(18 * zoom), Int(2 * .pi * radius / 42)))
        let raw = max(1, Double(length) / Double(target))
        let magnitude = pow(10.0, floor(log10(raw)))
        let multiplier = [1.0, 2.0, 2.5, 5.0, 10.0].first { $0 * magnitude >= raw } ?? 10
        let step = max(1, Int(multiplier * magnitude))
        let minor = step.isMultiple(of: 5) ? step / 5 : step.isMultiple(of: 2) ? step / 2 : step
        let first = minor == 1 ? 2 : minor
        return [Tick(position: 0, major: true)] + stride(from: first, through: length, by: minor).map { value in
            Tick(position: value - 1, major: value.isMultiple(of: step))
        }
    }

    func placeLabels<Content>(_ entries: [Entry<Content>]) -> [Label<Content>] {
        let spacing: CGFloat = 17
        let minY = max(10, center.y - radius - 28)
        let maxY = max(minY, min(size.height - 10, center.y + radius + 28))
        let capacity = size.width < 165 ? 0 : Int((maxY - minY) / spacing) + 1
        return [false, true].flatMap { right in
            let entries = entries.filter {
                guard (sin($0.angle) >= 0) == right else { return false }
                let edge = point(angle: $0.angle, radius: radius)
                return zoom == 1 || CGRect(origin: .zero, size: size).insetBy(dx: -15, dy: -15).contains(edge)
            }
                .sorted { ($0.priority, $0.angle, $0.id) < ($1.priority, $1.angle, $1.id) }.prefix(capacity)
            let ordered = entries.sorted { cos($0.angle) > cos($1.angle) }
            var previous = minY - spacing
            return ordered.enumerated().map { index, entry in
                let target = point(angle: entry.angle, radius: radius + 22).y
                let latest = maxY - CGFloat(ordered.count - 1 - index) * spacing
                let y = max(previous + spacing, min(target, latest))
                previous = y
                return Label(entry: entry, right: right, y: y)
            }
        }
    }
}

private struct CircularFeatureArc: Shape {
    let start: CGFloat
    let end: CGFloat
    let center: CGPoint
    let radius: CGFloat
    let width: CGFloat
    let direction: Int

    func path(in rect: CGRect) -> Path {
        let first = start - .pi / 2
        let span = max(end - start, 3 / max(radius, 1))
        let last = first + span
        let tip = min(span * 0.62, width / max(radius, 1))
        let bodyStart = direction < 0 ? first + tip : first
        let bodyEnd = direction > 0 ? last - tip : last
        let outer = radius + width / 2
        let inner = max(1, radius - width / 2)
        let steps = max(2, Int(ceil(span * 28)))
        func point(_ angle: CGFloat, _ radius: CGFloat) -> CGPoint {
            .init(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
        return Path { path in
            path.move(to: point(bodyStart, outer))
            for step in 1...steps {
                let angle = bodyStart + (bodyEnd - bodyStart) * CGFloat(step) / CGFloat(steps)
                path.addLine(to: point(angle, outer))
            }
            if direction > 0 { path.addLine(to: point(last, radius)) }
            for step in (0...steps).reversed() {
                let angle = bodyStart + (bodyEnd - bodyStart) * CGFloat(step) / CGFloat(steps)
                path.addLine(to: point(angle, inner))
            }
            if direction < 0 { path.addLine(to: point(first, radius)) }
            path.closeSubpath()
        }
    }
}
