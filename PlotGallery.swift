import AppKit
import PDFKit
import SwiftUI

struct GalleryPlot: Decodable, Identifiable {
    struct Version: Decodable, Identifiable {
        let id: String
        let label: String
        let path: String?
        let page: Int?
        let editable: Bool
        let editSource: Bool
        let active: Bool
        let unavailable: String?
    }

    let id: String
    let title: String
    let group: String
    let number: Int?
    let numberPrefix: String?
    let versions: [Version]

    var label: String { number.map { "(\(numberPrefix ?? "")\($0)) \(title)" } ?? title }
}

struct PlotGallery: View {
    let run: String
    let revision: Int
    let send: (ResultsRequest) async throws -> ResultsReply
    let edit: (String, String?) -> Void

    @State private var plots: [GalleryPlot] = []
    @State private var plotID: String?
    @State private var versionID = ""
    @State private var warnings: [String] = []
    @State private var loading = false

    private var plot: GalleryPlot? { plots.first { $0.id == plotID } }
    private var version: GalleryPlot.Version? { plot?.versions.first { $0.id == versionID } }

    var body: some View {
        VStack(spacing: 0) {
            if !warnings.isEmpty {
                Text(warnings.joined(separator: "\n")).font(.callout).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                Divider()
            }
            if loading {
                ProgressView("Loading plots…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if plots.isEmpty {
                ContentUnavailableView(run.isEmpty ? "Select an experiment" : "No plots available",
                                       systemImage: "chart.xyaxis.line")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    plotList.frame(minWidth: 220, idealWidth: 275, maxWidth: 400)
                    detail.frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: LoadKey(run: run, revision: revision)) { await load() }
        .onChange(of: plotID) { _, _ in selectVersion() }
    }

    private struct LoadKey: Equatable {
        let run: String
        let revision: Int
    }

    private var plotList: some View {
        VStack(spacing: 0) {
            HubPaneHeader("Plots", icon: "chart.xyaxis.line")
            Divider()
            List(plots, selection: $plotID) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.label)
                    Text(item.group).font(.caption).foregroundStyle(.secondary)
                }
                .tag(item.id)
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let plot, let version {
            VStack(spacing: 0) {
                HStack {
                    Picker("Version", selection: $versionID) {
                        ForEach(plot.versions) { Text($0.label).tag($0.id) }
                    }.fixedSize(horizontal: true, vertical: false)
                    Spacer()
                    if version.editable {
                        Button("Edit Plot") { edit(plot.id, version.editSource ? version.id : nil) }
                    }
                }
                .padding(12)
                .background(.bar)
                Divider()
                artifact(version)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ContentUnavailableView("Select a plot", systemImage: "chart.xyaxis.line")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func artifact(_ version: GalleryPlot.Version) -> some View {
        if let path = version.path, URL(fileURLWithPath: path).pathExtension.lowercased() == "pdf" {
            PlotPDFPreview(url: URL(fileURLWithPath: path), page: version.page)
                .id("\(path):\(version.page ?? 0)")
                .accessibilityLabel("Generated plot")
        } else if let path = version.path, let svg = try? String(contentsOfFile: path, encoding: .utf8) {
            SVGPreview(svg: svg).accessibilityLabel("Plot version preview")
        } else {
            ContentUnavailableView("Plot file unavailable", systemImage: "doc.questionmark",
                                   description: Text(version.unavailable ?? "The plot file could not be opened."))
        }
    }

    private func selectVersion() {
        guard let versions = plot?.versions else { versionID = ""; return }
        versionID = (versions.first { $0.active && $0.path != nil } ??
                     versions.first { $0.path != nil } ?? versions.first)?.id ?? ""
    }

    private func load() async {
        guard !run.isEmpty else {
            plots = []
            plotID = nil
            versionID = ""
            warnings = []
            loading = false
            return
        }
        loading = true
        warnings = []
        do {
            let reply = try await send(ResultsRequest(action: "plot_gallery", run: run))
            guard !Task.isCancelled else { return }
            plots = reply.plots ?? []
            warnings = reply.warnings ?? []
            if !plots.contains(where: { $0.id == plotID }) { plotID = plots.first?.id }
            if version == nil { selectVersion() }
        } catch {
            guard !Task.isCancelled else { return }
            plots = []
            plotID = nil
            versionID = ""
            warnings = [error.localizedDescription]
        }
        loading = false
    }
}

private struct PlotPDFPreview: NSViewRepresentable {
    let url: URL
    let page: Int?

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        if let document = PDFDocument(url: url) {
            if let page, let data = document.page(at: page - 1)?.dataRepresentation {
                view.document = PDFDocument(data: data)
            } else if page == nil {
                view.document = document
            }
        }
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {}
}
