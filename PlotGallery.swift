import AppKit
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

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
    @State private var copying = false
    @State private var copyMessage: String?
    @State private var svgExporter = SVGPreviewExporter()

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
        .onChange(of: plotID) { _, _ in
            copyMessage = nil
            selectVersion()
        }
        .onChange(of: versionID) { _, _ in copyMessage = nil }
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
                VStack(alignment: .trailing, spacing: 6) {
                    HStack {
                        Picker("Version", selection: $versionID) {
                            ForEach(plot.versions) { Text($0.label).lineLimit(1).tag($0.id) }
                        }
                        Spacer(minLength: 8)
                        if version.editable {
                            Button("Edit Plot") { edit(plot.id, version.editSource ? version.id : nil) }
                                .fixedSize()
                        }
                        Button("Copy to Clipboard") {
                            guard let path = version.path else { return }
                            Task { await copyPlot(at: URL(fileURLWithPath: path), page: version.page) }
                        }
                        .fixedSize()
                        .disabled(version.path == nil || copying)
                        .help("Copy the selected plot version as a full-size PNG")
                    }
                    if let copyMessage {
                        Text(copyMessage).font(.caption).foregroundStyle(.secondary)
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
            SVGPreview(svg: svg, exporter: svgExporter).accessibilityLabel("Plot version preview")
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

    @MainActor
    private func copyPlot(at url: URL, page: Int?) async {
        copying = true
        copyMessage = "Copying PNG…"
        defer { copying = false }
        do {
            let png: Data
            if url.pathExtension.lowercased() == "svg" {
                let svg = try String(contentsOf: url, encoding: .utf8)
                let (rendered, size) = try await svgExporter.render(
                    svg, dpi: PlotImageClipboard.dpi, pixelLimit: PlotImageClipboard.pixelLimit)
                png = try await Task.detached(priority: .userInitiated) {
                    try PlotImageClipboard.png(rendered, at: size)
                }.value
            } else {
                png = try await Task.detached(priority: .userInitiated) {
                    try PlotImageClipboard.pdfPNG(at: url, page: page)
                }.value
            }
            try PlotImageClipboard.copy(png, to: .general)
            copyMessage = "PNG copied to clipboard."
        } catch {
            copyMessage = error.localizedDescription
        }
    }

    private func load() async {
        copyMessage = nil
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

enum PlotImageClipboard {
    static let dpi = 300.0
    static let pixelLimit = 6_000

    enum CopyError: LocalizedError {
        case unreadable, renderingFailed, clipboardUnavailable

        var errorDescription: String? {
            switch self {
            case .unreadable: "The selected plot file or page could not be opened."
            case .renderingFailed: "The selected plot could not be rendered as a PNG."
            case .clipboardUnavailable: "The clipboard could not accept the PNG."
            }
        }
    }

    static func pdfPNG(at url: URL, page: Int?) throws -> Data {
        guard url.pathExtension.lowercased() == "pdf",
              let page = CGPDFDocument(url as CFURL)?.page(at: page ?? 1) else {
            throw CopyError.unreadable
        }
        let crop = page.getBoxRect(.cropBox)
        let size = page.rotationAngle % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
        return try rasterize(size: size) { context, bounds in
            context.clip(to: bounds)
            context.concatenate(page.getDrawingTransform(.cropBox, rect: bounds, rotate: 0,
                                                        preserveAspectRatio: true))
            context.drawPDFPage(page)
        }
    }

    static func png(_ data: Data, at size: CGSize) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CopyError.renderingFailed
        }
        return try encodePNG(image, size: size)
    }

    private static func rasterize(size: CGSize, draw: (CGContext, CGRect) -> Void) throws -> Data {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            throw CopyError.renderingFailed
        }
        // Render vector plots at 300 dpi, independent of the window and display.
        // Bound memory for unusually large SVGs or PDF pages.
        let scale = min(dpi / 72, Double(pixelLimit) / max(size.width, size.height))
        let width = max(1, Int((size.width * scale).rounded(.up)))
        let height = max(1, Int((size.height * scale).rounded(.up)))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CopyError.renderingFailed
        }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        draw(context, bounds)
        guard let image = context.makeImage() else { throw CopyError.renderingFailed }
        return try encodePNG(image, size: size)
    }

    private static func encodePNG(_ image: CGImage, size: CGSize) throws -> Data {
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            png, UTType.png.identifier as CFString, 1, nil
        ) else {
            throw CopyError.renderingFailed
        }
        // Both the WebKit canvas and the PDF bitmap supply sRGB pixels.
        // Keep that color space explicit when writing the physical resolution.
        let properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: Double(image.width) * 72 / size.width,
            kCGImagePropertyDPIHeight: Double(image.height) * 72 / size.height,
            kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGsRGBIntent: 0],
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CopyError.renderingFailed }
        return png as Data
    }

    @MainActor
    static func copy(_ png: Data, to pasteboard: NSPasteboard) throws {
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png) else { throw CopyError.clipboardUnavailable }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { throw CopyError.clipboardUnavailable }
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
