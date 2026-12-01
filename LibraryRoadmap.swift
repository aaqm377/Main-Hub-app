import AppKit
import SwiftUI

enum LibraryRoadmapLayout: String, CaseIterable, Identifiable {
    case stages = "Stage columns"
    case focus = "Focus view"
    case branches = "Branch lanes"

    var id: Self { self }
}

private struct RoadmapGraph {
    struct Pair: Hashable {
        let source: String
        let target: String
    }

    struct Edge: Identifiable {
        let id: Pair
        let labels: [String]
    }

    struct Node: Identifiable {
        let id: String
        let code: String
        let kind: String
        let title: String

        var plasmidName: String? {
            guard kind == "plasmid", !title.isEmpty, title != code else { return nil }
            return title
        }

        var category: String {
            switch kind {
            case "oligo": "Oligo primer"
            case "pcr": "PCR fragment"
            case "assembly": "Assembly"
            case "plasmid": "Plasmid"
            case "strain": "Strain"
            default: "Record"
            }
        }

        var color: Color {
            switch kind {
            case "oligo": .teal
            case "pcr": .blue
            case "assembly": .orange
            case "plasmid": .purple
            case "strain": .green
            default: .secondary
            }
        }
    }

    struct Group {
        let title: String
        let ids: [String]
    }

    let center: String
    let current: Node
    let nodes: [String: Node]
    let edges: [Edge]
    let adjacent: [String: [Edge]]
    let groups: [Group]

    init(record: LibraryDetail, items: [LibraryItem], layout: LibraryRoadmapLayout) {
        center = record.id
        current = Node(id: record.id, code: record.code, kind: record.kind, title: record.title)
        var links = (record.upstream + record.downstream).flatMap(\.links)
        if layout == .focus {
            links = links.filter { $0.source == record.id || $0.target == record.id }
        }
        var pairOrder: [Pair] = []
        var labels: [Pair: Set<String>] = [:]
        for link in links {
            let pair = Pair(source: link.source, target: link.target)
            if labels[pair] == nil { pairOrder.append(pair) }
            labels[pair, default: []].insert(link.label)
        }
        edges = pairOrder.map { Edge(id: $0, labels: (labels[$0] ?? []).sorted()) }
        var adjacent: [String: [Edge]] = [:]
        for edge in edges {
            adjacent[edge.id.source, default: []].append(edge)
            if edge.id.source != edge.id.target { adjacent[edge.id.target, default: []].append(edge) }
        }
        self.adjacent = adjacent

        let ids = Set(pairOrder.flatMap { [$0.source, $0.target] }).union([record.id])
        let relatedIDs = Set(record.related.flatMap { [$0.source, $0.target] })
        let visibleIDs = ids.union(relatedIDs)
        var nodeIndex = Dictionary(uniqueKeysWithValues: items.lazy.filter { visibleIDs.contains($0.id) }.map {
            ($0.id, Node(id: $0.id, code: $0.code, kind: $0.kind, title: $0.title))
        })
        nodeIndex[record.id] = current
        nodes = nodeIndex
        let ordered = nodeIndex.values.filter { ids.contains($0.id) }.sorted {
            $0.code.localizedStandardCompare($1.code) == .orderedAscending
        }.map(\.id)

        switch layout {
        case .stages:
            let templates = Set(links.lazy.filter { $0.label == "PCR template" }.map(\.source))
            let registered = Set(links.lazy.filter { $0.label == "Registered plasmid" }.map(\.target))
            let inputs = Set(ordered.filter { id in
                nodeIndex[id]?.kind == "oligo"
                    || (id != record.id && templates.contains(id) && !registered.contains(id)
                        && nodeIndex[id]?.kind == "plasmid")
            })
            let stages = [("pcr", "PCR fragments"), ("assembly", "Assemblies"), ("plasmid", "Plasmids"),
                          ("strain", "Strains")]
            let stageKinds = Set(stages.map(\.0))
            let grouped = [Group(title: "Inputs", ids: ordered.filter { inputs.contains($0) })]
                + stages.map { kind, title in
                    Group(title: title, ids: ordered.filter { !inputs.contains($0) && nodeIndex[$0]?.kind == kind })
                }
                + [Group(title: "Records", ids: ordered.filter { id in
                    !inputs.contains(id) && !stageKinds.contains(nodeIndex[id]?.kind ?? "")
                })]
            groups = grouped.filter { !$0.ids.isEmpty }.map { group in
                guard group.ids.contains(record.id) else { return group }
                return Group(title: group.title, ids: [record.id] + group.ids.filter { $0 != record.id })
            }
        case .focus:
            let inputs = Set(links.lazy.filter { $0.target == record.id }.map(\.source))
            groups = [
                Group(title: "Upstream", ids: ordered.filter { $0 != record.id && inputs.contains($0) }),
                Group(title: "Current record", ids: [record.id]),
                Group(title: "Downstream", ids: ordered.filter { $0 != record.id && !inputs.contains($0) }),
            ]
        case .branches:
            groups = Self.branchGroups(record: record, ordered: ordered, edges: edges)
        }
    }

    private static func branchGroups(record: LibraryDetail, ordered: [String], edges: [Edge]) -> [Group] {
        var levels = [record.id: 0]
        // Visit the closest tiers first; a shared record belongs to just one row.
        for tier in record.upstream {
            for link in tier.links where levels[link.source] == nil {
                levels[link.source] = -tier.depth
            }
        }
        for tier in record.downstream {
            for link in tier.links {
                let id = link.target
                if levels[id].map({ tier.depth < abs($0) }) ?? true { levels[id] = tier.depth }
            }
        }
        let rows = Dictionary(grouping: ordered) { levels[$0] ?? 0 }
        var arranged = rows
        let linksBySource = Dictionary(grouping: edges, by: \.id.source)
        let linksByTarget = Dictionary(grouping: edges, by: \.id.target)
        var positions = [record.id: 0.5]
        // Arrange each row near the records it reaches (or comes from) on the path to the center.
        let rowOrder = rows.keys.filter { $0 != 0 }.sorted { abs($0) == abs($1) ? $0 < $1 : abs($0) < abs($1) }
        for level in rowOrder {
            let ids = rows[level] ?? []
            let indices = ids.enumerated().map { offset, id in
                let peers = level < 0
                    ? (linksBySource[id] ?? []).map(\.id.target)
                    : (linksByTarget[id] ?? []).map(\.id.source)
                let anchors = peers.compactMap { positions[$0] }
                let natural = (Double(offset) + 0.5) / Double(ids.count)
                let preferred = anchors.isEmpty ? natural : anchors.reduce(0, +) / Double(anchors.count)
                return (id: id, preferred: preferred, natural: natural)
            }.sorted { ($0.preferred, $0.natural) < ($1.preferred, $1.natural) }
            arranged[level] = indices.map(\.id)
            for (offset, node) in indices.enumerated() {
                positions[node.id] = (Double(offset) + 0.5) / Double(ids.count)
            }
        }
        return arranged.keys.sorted().map { level in
            Group(title: "", ids: arranged[level] ?? [])
        }
    }
}

struct LibraryRoadmap: View {
    private enum ScrollTarget { case stageHeading }

    let record: LibraryDetail
    let items: [LibraryItem]
    @Binding var layout: LibraryRoadmapLayout
    let back: (() -> Void)?
    let open: (String) -> Void

    @State private var relatedExpanded = false

    var body: some View {
        let graph = RoadmapGraph(record: record, items: items, layout: layout)
        let hasPlasmidNames = graph.groups.contains { group in
            group.ids.contains { graph.nodes[$0]?.plasmidName != nil }
        }
        let cardSize = hasPlasmidNames ? RoadmapDiagram.namedCard : RoadmapDiagram.compactCard
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { back?() } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .disabled(back == nil)
                .help("Return to the previous roadmap record")

                Picker("Roadmap layout", selection: $layout) {
                    ForEach(LibraryRoadmapLayout.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .pickerStyle(.segmented).labelsHidden()
                .frame(maxWidth: 365)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            GeometryReader { bounds in
                ScrollViewReader { reader in
                    ScrollView(graph.edges.isEmpty ? .vertical : [.horizontal, .vertical]) {
                        if graph.edges.isEmpty {
                            VStack(spacing: 14) {
                                nodeCard(graph.current, current: true, size: cardSize)
                                    .help(graph.current.title)
                                Text("No recorded lineage for this record.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            .frame(width: bounds.size.width, height: max(150, bounds.size.height))
                        } else {
                            diagram(graph, cardSize: cardSize, minimum: bounds.size)
                        }
                    }
                    .onChange(of: layout, initial: true) { _, selection in
                        guard !graph.edges.isEmpty else { return }
                        if selection == .stages {
                            reader.scrollTo(ScrollTarget.stageHeading, anchor: .top)
                        } else {
                            reader.scrollTo(record.id, anchor: .center)
                        }
                    }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor))
            if !record.related.isEmpty || !record.issues.isEmpty {
                Divider()
                footer(graph)
            }
        }
        .onChange(of: record.id, initial: true) { _, _ in
            relatedExpanded = record.upstream.isEmpty && record.downstream.isEmpty
        }
    }

    private func diagram(_ graph: RoadmapGraph, cardSize: CGSize, minimum: CGSize) -> some View {
        let diagram = RoadmapDiagram(groups: graph.groups, layout: layout, cardSize: cardSize, minimum: minimum)
        return ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                diagram.draw(graph.edges, center: graph.center, in: context)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            if layout == .stages, let current = diagram.points.first(where: { $0.id == graph.center }) {
                Color.clear.frame(width: 1, height: 1)
                    .id(ScrollTarget.stageHeading)
                    .position(x: current.position.x, y: 0.5)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            ForEach(diagram.headings) { heading in
                Text(heading.title)
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 4))
                    .position(heading.position)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(diagram.points) { point in
                if let node = graph.nodes[point.id] {
                    let current = node.id == graph.center
                    Group {
                        if current {
                            nodeCard(node, current: true, size: cardSize)
                                .accessibilityAddTraits(.isSelected)
                        } else {
                            Button { open(node.id) } label: { nodeCard(node, current: false, size: cardSize) }
                                .buttonStyle(.plain)
                                .accessibilityHint("Open this record")
                        }
                    }
                    .help(tooltip(node, in: graph))
                    .id(point.id)
                    .position(point.position)
                }
            }
        }
        .frame(width: diagram.size.width, height: diagram.size.height)
    }

    private func nodeCard(_ node: RoadmapGraph.Node, current: Bool, size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(node.color).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(node.code).font(.callout.monospaced().weight(.semibold)).lineLimit(1)
                Spacer(minLength: 2)
                if !current {
                    Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            Text(node.plasmidName ?? node.category)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(node.plasmidName == nil ? 1 : 2)
        }
        .padding(.horizontal, 10)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor))
            RoundedRectangle(cornerRadius: 8).fill(node.color.opacity(current ? 0.18 : 0.07))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(node.color.opacity(current ? 0.9 : 0.44),
                                                          lineWidth: current ? 2 : 1)
        }
        .contentShape(.rect(cornerRadius: 8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(node.code)
        .accessibilityValue(node.title == node.code ? node.category : node.category + ", " + node.title)
    }

    private func tooltip(_ node: RoadmapGraph.Node, in graph: RoadmapGraph) -> String {
        let adjacent = (graph.adjacent[node.id] ?? []).prefix(8).compactMap { edge -> String? in
            let incoming = edge.id.target == node.id
            let other = incoming ? edge.id.source : edge.id.target
            guard let peer = graph.nodes[other] else { return nil }
            let arrow = incoming ? "←" : "→"
            return "\(arrow) \(peer.code) · \(edge.labels.joined(separator: ", "))"
        }
        return ([node.title] + adjacent).joined(separator: "\n")
    }

    private func footer(_ graph: RoadmapGraph) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !record.related.isEmpty {
                DisclosureGroup("Related records (\(record.related.count))", isExpanded: $relatedExpanded) {
                    ViewThatFits(in: .vertical) {
                        relatedLinks(graph)
                        ScrollView { relatedLinks(graph) }.frame(height: 110)
                    }
                    .frame(maxHeight: 112)
                }
            }
            if !record.issues.isEmpty {
                Label("\(record.issues.count) unresolved references in Details", systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.bar)
    }

    private func relatedLinks(_ graph: RoadmapGraph) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(record.related) { link in
                let incoming = link.target == record.id
                let id = incoming ? link.source : link.target
                let title = incoming ? link.sourceTitle : link.targetTitle
                HStack(spacing: 8) {
                    Button { open(id) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.callout.monospaced())
                            if let name = graph.nodes[id]?.plasmidName {
                                Text(name).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.link)
                    Text(link.label).font(.caption).foregroundStyle(.secondary)
                }
                .help(link.origin + " · " + link.field)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct RoadmapDiagram {
    struct Point: Identifiable {
        let id: String
        let group: Int
        let position: CGPoint
    }

    struct Heading: Identifiable {
        let id: Int
        let title: String
        let position: CGPoint
    }

    static let compactCard = CGSize(width: 144, height: 47)
    static let namedCard = CGSize(width: 164, height: 60)

    let size: CGSize
    let points: [Point]
    let headings: [Heading]
    let vertical: Bool
    private let cardSize: CGSize
    private let pointsByID: [String: Point]

    init(groups: [RoadmapGraph.Group], layout: LibraryRoadmapLayout, cardSize: CGSize, minimum: CGSize) {
        let vertical = layout == .branches
        self.vertical = vertical
        self.cardSize = cardSize
        let longest = groups.map { $0.ids.count }.max() ?? 1
        let positions = Self.positions(groupCount: groups.count, longest: longest, layout: layout,
                                       cardSize: cardSize, minimum: minimum)
        size = positions.size
        var points: [Point] = []
        var headings: [Heading] = []
        for (index, group) in groups.enumerated() {
            let main = positions.start + CGFloat(index) * positions.step
            if !group.title.isEmpty && !vertical {
                headings.append(Heading(id: index, title: group.title, position: CGPoint(x: main, y: 23)))
            }
            let inset = layout == .stages ? 0 : CGFloat(longest - group.ids.count) * positions.crossStep / 2
            let first = positions.crossStart + inset
            for (offset, id) in group.ids.enumerated() {
                let cross = first + CGFloat(offset) * positions.crossStep
                points.append(Point(id: id, group: index, position: Self.point(main, cross, vertical: vertical)))
            }
        }
        self.points = points
        self.headings = headings
        self.pointsByID = Dictionary(uniqueKeysWithValues: points.map { ($0.id, $0) })
    }

    private static func positions(groupCount: Int, longest: Int, layout: LibraryRoadmapLayout,
                                  cardSize: CGSize, minimum: CGSize)
        -> (size: CGSize, start: CGFloat, step: CGFloat, crossStart: CGFloat, crossStep: CGFloat) {
        let vertical = layout == .branches
        let mainCard = vertical ? cardSize.height : cardSize.width
        let crossCard = vertical ? cardSize.width : cardSize.height
        let mainMinimum = vertical ? minimum.height : minimum.width
        let crossMinimum = vertical ? minimum.width : minimum.height
        let step = mainCard + (vertical ? 42 : 57)
        let crossStep = crossCard + (vertical ? 30 : 17)
        let mainLength = mainCard + CGFloat(max(0, groupCount - 1)) * step
        let crossLength = crossCard + CGFloat(max(0, longest - 1)) * crossStep
        let routeMargin: CGFloat = vertical ? 50 : 67
        let mainExtent = max(mainMinimum, mainLength + 54)
        let crossExtent = max(crossMinimum, routeMargin + crossLength + 20)
        let start = (mainExtent - mainLength + mainCard) / 2
        let extra = layout == .stages ? 0 : (crossExtent - routeMargin - 20 - crossLength) / 2
        let crossStart = routeMargin + crossCard / 2 + extra
        let size = vertical ? CGSize(width: crossExtent, height: mainExtent)
                            : CGSize(width: mainExtent, height: crossExtent)
        return (size, start, step, crossStart, crossStep)
    }

    func draw(_ edges: [RoadmapGraph.Edge], center: String, in context: GraphicsContext) {
        let half = (vertical ? cardSize.height : cardSize.width) / 2
        for (index, edge) in edges.enumerated() {
            guard let source = pointsByID[edge.id.source], let target = pointsByID[edge.id.target] else { continue }
            let from = vertical ? source.position.y : source.position.x
            let to = vertical ? target.position.y : target.position.x
            let sourceCross = vertical ? source.position.x : source.position.y
            let targetCross = vertical ? target.position.x : target.position.y
            let start = point(from + half + 1, sourceCross)
            let end = point(to - half - 2, targetCross)
            let highlighted = source.id == center || target.id == center
            let direct = target.group == source.group + 1
            let color = highlighted ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.65)

            var line = Path()
            line.move(to: start)
            if direct {
                let middle = (from + to) / 2
                line.addCurve(to: end, control1: point(middle, sourceCross), control2: point(middle, targetCross))
            } else {
                // Route cross-stage and feedback edges around the cards between their endpoints.
                let track = CGFloat(vertical ? 13 : 37) + CGFloat(index % 6) * 4
                let exit = from + half + 13 + CGFloat(index % 3) * 3
                let entrance = to - half - 13 - CGFloat(index % 3) * 3
                line.addLines([start, point(exit, sourceCross), point(exit, track),
                               point(entrance, track), point(entrance, targetCross), end])
            }
            let feedback = target.group <= source.group
            context.stroke(line, with: .color(color),
                           style: StrokeStyle(lineWidth: highlighted ? 1.6 : 1.15, lineCap: .round,
                                              lineJoin: .round, dash: feedback ? [4, 3] : []))

            var arrow = Path()
            arrow.move(to: point(to - half - 9, targetCross - 3.3))
            arrow.addLine(to: end)
            arrow.addLine(to: point(to - half - 9, targetCross + 3.3))
            context.stroke(arrow, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
    }

    private func point(_ main: CGFloat, _ cross: CGFloat) -> CGPoint {
        Self.point(main, cross, vertical: vertical)
    }

    private static func point(_ main: CGFloat, _ cross: CGFloat, vertical: Bool) -> CGPoint {
        vertical ? CGPoint(x: cross, y: main) : CGPoint(x: main, y: cross)
    }
}
