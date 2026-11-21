import SwiftUI

enum WorkspaceHub: String, CaseIterable {
    case experiment = "Experiment Hub"
    case run = "Run Hub"
    case study = "Study Hub"
    case plasmid = "Plasmid Hub"
    case library = "Library Hub"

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
    let current: WorkspaceHub
    let select: (WorkspaceHub?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row("Home", icon: "house", destination: nil)
            Divider().padding(.vertical, 5)
            ForEach(WorkspaceHub.allCases, id: \.self) { hub in
                row(hub.rawValue, icon: hub.icon, destination: hub)
            }
            Spacer()
        }
        .padding(10)
        .frame(width: 168)
        .frame(maxHeight: .infinity)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Hub navigation")
    }

    private func row(_ title: String, icon: String, destination: WorkspaceHub?) -> some View {
        let selected = current == destination
        return Button { select(destination) } label: {
            Label(title, systemImage: icon)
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
