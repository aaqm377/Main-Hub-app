import SwiftUI

enum WorkspaceDestination: Equatable {
    case page(WorkspacePage?)
    case run(WorkspacePage, String, condition: String? = nil)
    case study(WorkspacePage, String)
    case library(LibraryRecordLocation?)

    var page: WorkspacePage? {
        switch self {
        case .page(let page): page
        case .run(let page, _, _), .study(let page, _): page
        case .library: .libraryRecords
        }
    }

    var run: String? {
        if case .run(_, let run, _) = self { return run }
        return nil
    }

    func withRun(_ run: String) -> Self {
        if case .run(let page, let previous, _) = self, previous != run { return .run(page, run) }
        return self
    }
}

struct WorkspaceHistory {
    enum Move {
        case open(WorkspaceDestination), back, forward
    }

    private(set) var current = WorkspaceDestination.page(nil)
    private var back: [WorkspaceDestination] = []
    private var forward: [WorkspaceDestination] = []

    func destination(for move: Move) -> WorkspaceDestination? {
        switch move {
        case .open(let destination): destination == current ? nil : destination
        case .back: back.last
        case .forward: forward.last
        }
    }

    mutating func replaceCurrent(_ destination: WorkspaceDestination) {
        current = destination
    }

    mutating func move(_ move: Move) {
        guard let destination = destination(for: move) else { return }
        switch move {
        case .open:
            back.append(current)
            forward.removeAll()
        case .back:
            back.removeLast()
            forward.append(current)
        case .forward:
            forward.removeLast()
            back.append(current)
        }
        current = destination
    }
}

enum WorkspaceHub: String, CaseIterable {
    case experiment = "Experiment Hub"
    case run = "Run Hub"
    case study = "Study Hub"
    case plasmid = "Plasmid Hub"
    case library = "Library Hub"

    var pages: [WorkspacePage] {
        WorkspacePage.allCases.filter { $0.hub == self && $0.parent == nil }
    }

    var icon: String {
        switch self {
        case .experiment: "square.grid.3x3"
        case .run: "chart.xyaxis.line"
        case .study: "books.vertical"
        case .plasmid: "circle.hexagongrid"
        case .library: "tray.full"
        }
    }

    var description: String {
        switch self {
        case .experiment: "Set up and process experiment runs"
        case .run: "Browse run results and edit plots"
        case .study: "Read family dossiers and syntheses"
        case .plasmid: "Browse plasmid maps and resources"
        case .library: "Track catalog records and trace their lineage"
        }
    }

    var tint: Color {
        switch self {
        case .experiment: .blue
        case .run: .teal
        case .study: .indigo
        case .plasmid: .green
        case .library: .orange
        }
    }
}

enum WorkspacePage: String, CaseIterable {
    case setup = "Set up"
    case process = "Process"
    case results = "Results"
    case plotGallery = "Plots"
    case plots = "Edit a plot"
    case record = "Experiment Record"
    case recordCompletion = "Record Completion"
    case studyOverview = "All studies"
    case dossiers = "Family dossiers"
    case syntheses = "Family syntheses"
    case studies = "Family studies"
    case maps = "Plasmid maps"
    case genBank = "Sequence Viewer"
    case libraryRecords = "Records"
    case libraryProtocols = "Protocols"
    case libraryTools = "Tools"
    case phusionMix = "Master Mix (Phusion)"
    case taqMix = "Master Mix (Taq)"
    case dpniMix = "DpnI Mix"
    case pcr = "PCR"
    case touchdownPCR = "TD-PCR"
    case dpniDigest = "DpnI Digest"
    case gibson = "Gibson Assembly"
    case goldenGate = "Golden Gate Assembly"
    case meltingTemperature = "Melting Temperature (Tₘ) Calculator"

    var hub: WorkspaceHub {
        switch self {
        case .setup, .process: .experiment
        case .results, .plotGallery, .plots, .record, .recordCompletion: .run
        case .studyOverview, .dossiers, .syntheses, .studies: .study
        case .maps, .genBank: .plasmid
        case .libraryRecords, .libraryProtocols, .libraryTools, .meltingTemperature,
             .phusionMix, .taqMix, .dpniMix, .pcr, .touchdownPCR, .dpniDigest, .gibson, .goldenGate: .library
        }
    }

    var parent: Self? {
        switch self {
        case .meltingTemperature: .libraryTools
        default: reactionTool == nil ? nil : .libraryTools
        }
    }

    var reactionTool: ReactionTool? {
        switch self {
        case .phusionMix: .phusion
        case .taqMix: .taq
        case .dpniMix: .dpniMix
        case .pcr: .pcr
        case .touchdownPCR: .touchdown
        case .dpniDigest: .dpniDigest
        case .gibson: .gibson
        case .goldenGate: .goldenGate
        default: nil
        }
    }

    var children: [Self] { Self.allCases.filter { $0.parent == self } }

    var sidebarTitle: String { self == .meltingTemperature ? "Tₘ Calculator" : rawValue }

    var libraryPageIcon: String {
        switch self {
        case .libraryProtocols: "book.closed"
        case .pcr, .touchdownPCR, .dpniDigest: "thermometer.medium"
        case .phusionMix, .taqMix, .dpniMix, .gibson, .goldenGate: "wrench.and.screwdriver"
        case .meltingTemperature: "thermometer.medium"
        default: "tray.full"
        }
    }
}

struct LibraryToolsMenu: View {
    let select: (WorkspacePage) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Tools").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                ForEach(WorkspacePage.libraryTools.children, id: \.self) { page in
                    Button { select(page) } label: {
                        HStack {
                            Label(page.rawValue, systemImage: page.libraryPageIcon)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: 540)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct HubHome: View {
    let select: (WorkspaceHub) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], spacing: 16) {
                ForEach(WorkspaceHub.allCases, id: \.self) { hub in
                    Button { select(hub) } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Image(systemName: hub.icon)
                                    .font(.title2)
                                    .foregroundStyle(hub.tint)
                                    .frame(width: 42, height: 42)
                                    .background(hub.tint.opacity(0.14), in: .rect(cornerRadius: 10))
                                Spacer()
                                Image(systemName: "chevron.right").font(.callout.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.bottom, 5)
                            Text(hub.rawValue).font(.title3.weight(.semibold))
                            Text(hub.description).font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 105, alignment: .leading)
                        .padding(20)
                    }
                    .buttonStyle(HubCardStyle(tint: hub.tint))
                    .accessibilityLabel(hub.rawValue)
                    .accessibilityHint(hub.description)
                }
            }
            .frame(maxWidth: 880)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct HubCardStyle: ButtonStyle {
    let tint: Color
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        configuration.label
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay {
                shape.strokeBorder(hovered ? tint.opacity(0.55) : Color.primary.opacity(0.12))
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .onHover { hovered = $0 }
    }
}

struct HubSidebar: View {
    let current: WorkspacePage?
    let select: (WorkspacePage?) -> Void
    let openHub: (WorkspaceHub) -> Void

    @State private var expanded: Set<WorkspaceHub> = []
    @State private var toolsExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row(selected: current == nil, action: { select(nil) }) {
                Label("Home", systemImage: "house")
            }
            Divider().padding(.vertical, 5)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(WorkspaceHub.allCases, id: \.self) { hub in
                            section(hub).id(hub)
                        }
                    }
                }
                .onChange(of: current, initial: true) { _, page in
                    guard let page else { return }
                    if page == .libraryTools || page.parent == .libraryTools { toolsExpanded = true }
                    if expanded.insert(page.hub).inserted {
                        reader.scrollTo(page.hub)
                    } else {
                        reader.scrollTo(page)
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 194)
        .frame(maxHeight: .infinity)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Hub navigation")
    }

    private func section(_ hub: WorkspaceHub) -> some View {
        let isExpanded = expanded.contains(hub)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                chevron(hub.rawValue, expanded: isExpanded) {
                    if isExpanded { expanded.remove(hub) } else { expanded.insert(hub) }
                }

                row(selected: current?.hub == hub, action: {
                    expanded.insert(hub)
                    openHub(hub)
                }) {
                    Label(hub.rawValue, systemImage: hub.icon)
                }
            }
            if isExpanded {
                ForEach(hub.pages, id: \.self) { page in
                    if page == .libraryTools {
                        toolsSection
                    } else {
                        pageRow(page, indent: 28)
                    }
                }
            }
        }
    }

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                chevron("Library Tools", expanded: toolsExpanded) { toolsExpanded.toggle() }
                pageRow(.libraryTools, indent: 0)
            }
            .padding(.leading, 16)
            if toolsExpanded {
                ForEach(WorkspacePage.libraryTools.children, id: \.self) { page in
                    pageRow(page, indent: 50)
                }
            }
        }
    }

    private func pageRow(_ page: WorkspacePage, indent: CGFloat) -> some View {
        row(selected: current == page, action: { select(page) }) {
            Text(page.sidebarTitle).font(.callout)
        }
        .padding(.leading, indent)
        .id(page)
    }

    private func chevron(_ title: String, expanded: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 30)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel((expanded ? "Collapse " : "Expand ") + title)
    }

    private func row<LabelContent: View>(selected: Bool, action: @escaping () -> Void,
                                         @ViewBuilder label: () -> LabelContent) -> some View {
        Button(action: action) {
            label()
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(selected ? Color.accentColor.opacity(0.13) : .clear, in: .rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
