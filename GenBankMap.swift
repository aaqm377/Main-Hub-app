import AppKit
import SwiftUI

struct GenBankMap: View {
    let record: GenBankRecord
    let title: String
    let origin: Int
    let showPrimers: Bool
    let showAnnotations: Bool
    let restrictionEnzymes: [GenBankRestrictionEnzyme]
    @Binding var selection: Int?
    @Binding var region: GenBankRegion?
    let showSequence: () -> Void
    let annotationMenu: (GenBankRecord.Feature) -> GenBankFeatureMenu
    @State private var zoom = 1.0
    @State private var filter = ""
    @State private var showList = false
    @State private var labelPrimers = true
    @State private var resize: GenBankSelectionResize?
    @Namespace private var linearSpace

    private var coordinates: GenBankCoordinates { .init(length: record.length, origin: origin) }

    private var placed: [GenBankRecord.Feature] {
        record.features.filter { !$0.segments.isEmpty && $0.type != "source"
            && ($0.isPrimer ? showPrimers : showAnnotations) }
    }

    private var visibleFeatures: [GenBankRecord.Feature] {
        placed.filter { filter.isEmpty || $0.label.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Button { scaleZoom(by: 1 / 1.35) } label: {
                    Label("Zoom out", systemImage: "minus.magnifyingglass").labelStyle(.iconOnly)
                }
                .disabled(zoom == 1)
                Button { scaleZoom(by: 1.35) } label: {
                    Label("Zoom in", systemImage: "plus.magnifyingglass").labelStyle(.iconOnly)
                }
                .disabled(zoom == 4)
                .help(record.circular ? "Zoom in around the top base" : "Zoom in")
                Button("Fit") { zoom = 1 }.disabled(zoom == 1)
                if record.circular {
                    Toggle("Primer labels", isOn: $labelPrimers).toggleStyle(.checkbox)
                        .disabled(!showPrimers)
                }
                Spacer()
                if origin != 0 {
                    Text("Origin at source base \((origin + 1).formatted())")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Toggle("Annotation list", isOn: $showList)
                    .toggleStyle(.button)
                    .onChange(of: showList) { _, visible in
                        if !visible { filter = "" }
                    }
            }
            .controlSize(.small).padding(.horizontal, 12)
            GeometryReader { area in
                let side = showList ? min(176, area.size.width * 0.38) : 0
                let width = max(40, area.size.width - (side > 0 ? side + 8 : 0))
                let height = max(40, area.size.height)
                HStack(spacing: 8) {
                    if record.circular {
                        GenBankCircularMap(title: title, coordinates: coordinates,
                                           features: visibleFeatures,
                                           enzymes: restrictionEnzymes, selection: selection,
                                           region: region, sequence: record.sequence, labelPrimers: labelPrimers,
                                           zoom: zoom, scaleZoom: scaleZoom,
                                           featureCoordinates: { record.coordinates(for: $0, origin: origin) },
                                           selectFeature: select, selectBase: selectBase,
                                           selectCut: selectDisplayedBase,
                                           resizeRegion: { region = $0; selection = nil },
                                           showSequence: showSequence, annotationMenu: annotationMenu)
                            .frame(width: width, height: height)
                    } else {
                        ScrollView([.horizontal, .vertical]) {
                            linearMap.frame(width: width * zoom, height: height)
                        }
                        .defaultScrollAnchor(.topLeading)
                    }
                    if side > 0 { featureList.frame(width: side) }
                }
            }
        }
    }

    private func scaleZoom(by factor: CGFloat) {
        zoom = min(4, max(1, zoom * factor))
    }

    private var featureList: some View {
        VStack(alignment: .leading, spacing: 3) {
            TextField("Find an annotation", text: $filter).textFieldStyle(.roundedBorder)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(visibleFeatures) { feature in
                            Button { select(feature) } label: {
                                HStack(spacing: 6) {
                                    Circle().fill(feature.tint).frame(width: 7, height: 7)
                                    Text(feature.label).lineLimit(1)
                                    Spacer(minLength: 0)
                                }.padding(4)
                                    .background(selection == feature.id ? feature.tint.opacity(0.18) : .clear,
                                                in: .rect(cornerRadius: 5))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selection == feature.id ? .isSelected : [])
                            .contextMenu {
                                Button("Show in Sequence") { select(feature); showSequence() }
                                annotationMenu(feature)
                            }
                            .id(feature.id)
                        }
                    }
                }
                .onChange(of: selection) { _, selected in
                    if let selected { scroll.scrollTo(selected, anchor: .center) }
                }
            }
        }.padding(.trailing, 8)
    }

    private func mapLabel(_ text: String, width: CGFloat) -> some View {
        Text(text).font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white).shadow(color: .black.opacity(0.8), radius: 1)
            .lineLimit(1).frame(width: width)
    }

    private var linearMap: some View {
        GeometryReader { area in
            let trackWidth = max(1, area.size.width - 24)
            let baseline = max(58, area.size.height * 0.45)
            ZStack(alignment: .topLeading) {
                Capsule().fill(.quaternary).frame(width: trackWidth, height: 2)
                    .offset(x: 12, y: baseline)
                Color.clear.frame(width: trackWidth, height: 14)
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { selectBase($0.location.x / trackWidth) })
                    .offset(x: 12, y: baseline - 6)
                    .help("Click the ruler to select a base")
                ForEach(Array(selectionSpans.enumerated()), id: \.offset) { _, span in
                    let width = max(3, CGFloat(span.count) / CGFloat(max(1, record.length)) * trackWidth)
                    Color.clear.frame(width: width, height: 16)
                        .overlay { Capsule().fill(Color.accentColor).frame(height: 4) }
                        .contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded {
                            selectBase(fraction(span.lowerBound) + $0.location.x / trackWidth)
                        })
                        .contextMenu {
                            if let region, let bases = record.sequence {
                                GenBankCopySelection(sequence: .init(bases), region: region)
                            }
                        }
                        .offset(x: fraction(span.lowerBound) * trackWidth + 12, y: baseline - 7)
                }
                ForEach(visibleFeatures) { feature in
                    ForEach(Array(feature.segments.enumerated()), id: \.offset) { index, segment in
                        let start = fraction(segment.start) * trackWidth + 12
                        let width = max(4, (fraction(segment.end) - fraction(segment.start)) * trackWidth)
                        Button { select(feature) } label: {
                            GenBankFeatureBar(direction: feature.tipDirection(for: index))
                                .fill(feature.tint.opacity(selection == feature.id ? 1 : 0.63))
                                .frame(width: width, height: zoom > 1 ? 15 : 10)
                                .overlay {
                                    if zoom > 1, width >= 28 || selection == feature.id {
                                        mapLabel(feature.label, width: max(selection == feature.id ? 78 : 28, width - 4))
                                            .allowsHitTesting(false).accessibilityHidden(true)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .offset(x: start, y: linearTrack(feature, baseline: baseline))
                        .help(feature.label + " · " + record.coordinates(for: feature, origin: origin))
                        .accessibilityLabel(feature.label)
                        .accessibilityValue(record.coordinates(for: feature, origin: origin))
                        .contextMenu {
                            Button("Show in Sequence") { select(feature); showSequence() }
                            annotationMenu(feature)
                        }
                        .zIndex(selection == feature.id ? 1 : 0)
                    }
                }
                HStack {
                    Text("1")
                    Spacer()
                    Text("\(record.length.formatted()) bp")
                }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: trackWidth).offset(x: 12, y: baseline + 58)
                if let region {
                    ForEach(GenBankSelectionEdge.allCases, id: \.self) { edge in
                        linearHandle(edge, region: region, trackWidth: trackWidth, baseline: baseline)
                    }
                }
            }
            .coordinateSpace(name: linearSpace)
        }
    }

    private func linearHandle(_ edge: GenBankSelectionEdge, region: GenBankRegion,
                              trackWidth: CGFloat, baseline: CGFloat) -> some View {
        let endpoint = edge.displayIndex(in: region, coordinates: coordinates)
        let boundary = endpoint + (edge == .start ? 0 : 1)
        return GenBankSelectionHandle(edge: edge, height: 13)
            .frame(width: 16, height: 15)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named(linearSpace))
                .onChanged { event in
                    let edit = resize ?? .init(edge: edge, initial: region, coordinates: coordinates, circular: false)
                    let original = edit.edge.displayIndex(in: edit.initial, coordinates: coordinates)
                    let delta = Int((event.translation.width / trackWidth * CGFloat(coordinates.length)).rounded())
                    resize = edit
                    self.region = edit.region(movingTo: min(coordinates.length - 1, max(0, original + delta)))
                    selection = nil
                }
                .onEnded { _ in resize = nil })
            .onHover { ($0 ? NSCursor.resizeLeftRight : NSCursor.arrow).set() }
            .help(edge.label + " · drag to resize")
            .accessibilityLabel(edge.label)
            .position(x: fraction(boundary) * trackWidth + 12, y: baseline + (edge == .start ? -7 : 8))
    }

    private func linearTrack(_ feature: GenBankRecord.Feature, baseline: CGFloat) -> CGFloat {
        if feature.isPrimer { return baseline + 27 }
        switch feature.type {
        case "CDS": return baseline - 37
        case "gene": return baseline - 20
        case "promoter", "regulatory", "terminator": return baseline + 10
        default: return baseline + 44
        }
    }

    private var selectionSpans: [Range<Int>] { region.map(coordinates.displaySpans) ?? [] }

    private func select(_ feature: GenBankRecord.Feature) {
        region = record.selectionRegion(for: feature)
        selection = feature.id
    }

    private func selectBase(_ fraction: CGFloat) {
        guard record.length > 0 else { return }
        let offset = max(0, min(record.length - 1, Int(fraction * CGFloat(record.length))))
        selectDisplayedBase(offset)
    }

    private func selectDisplayedBase(_ offset: Int) {
        let source = coordinates.sourceIndex(offset)
        let extending = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        if extending, let region, record.circular {
            self.region = .init(start: region.start, count: coordinates.wrap(source - region.start) + 1)
        } else if extending, let region {
            self.region = .init(start: min(region.start, source), count: abs(source - region.start) + 1)
        } else {
            region = .init(start: source, count: 1)
        }
        selection = nil
    }

    private func fraction(_ base: Int) -> CGFloat {
        CGFloat(base) / CGFloat(max(record.length, 1))
    }
}
