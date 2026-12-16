import AppKit
import SwiftUI
import WebKit

@MainActor
final class SVGPreviewExporter {
    fileprivate weak var webView: WKWebView?

    fileprivate static func source(_ svg: String) -> String {
        "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
    }

    func render(_ svg: String, dpi: Double, pixelLimit: Int) async throws -> (Data, CGSize) {
        guard let webView else { throw PlotImageClipboard.CopyError.renderingFailed }
        // Draw the browser's decoded SVG into a larger canvas so font selection
        // and text layout come from the same renderer as the visible preview.
        let rendered = try await webView.callAsyncJavaScript("""
            const preview = document.querySelector('img');
            let image = preview;
            if (preview?.getAttribute('src') !== source) {
                image = new Image();
                image.src = source;
            }
            await image.decode();
            const width = image.naturalWidth;
            const height = image.naturalHeight;
            if (!width || !height) throw new Error('The SVG has no intrinsic size.');
            const scale = Math.min(dpi / 96, pixelLimit / Math.max(width, height));
            const canvas = document.createElement('canvas');
            canvas.width = Math.max(1, Math.ceil(width * scale));
            canvas.height = Math.max(1, Math.ceil(height * scale));
            const drawing = canvas.getContext('2d', { alpha: false, colorSpace: 'srgb' });
            drawing.fillStyle = 'white';
            drawing.fillRect(0, 0, canvas.width, canvas.height);
            drawing.drawImage(image, 0, 0, canvas.width, canvas.height);
            return { png: canvas.toDataURL('image/png').split(',')[1], width, height };
            """, arguments: ["source": Self.source(svg), "dpi": dpi, "pixelLimit": pixelLimit],
            contentWorld: .defaultClient)
        guard let result = rendered as? [String: Any],
              let encoded = result["png"] as? String, let png = Data(base64Encoded: encoded),
              let width = result["width"] as? Double, let height = result["height"] as? Double else {
            throw PlotImageClipboard.CopyError.renderingFailed
        }
        return (png, CGSize(width: width * 72 / 96, height: height * 72 / 96))
    }
}

struct SVGPreview: NSViewRepresentable {
    let svg: String
    var fillsViewport = false
    var zoom = 1.0
    var exporter: SVGPreviewExporter? = nil

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastSVG = ""
        var lastZoom: Double?
        var requestedZoom = 1.0

        func applyZoom(to view: WKWebView) {
            guard lastZoom != requestedZoom else { return }
            lastZoom = requestedZoom
            view.setMagnification(requestedZoom, centeredAt: NSPoint(x: view.bounds.midX, y: view.bounds.midY))
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            lastZoom = nil
            applyZoom(to: webView)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        exporter?.webView = view
        if fillsViewport { view.navigationDelegate = context.coordinator }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.requestedZoom = zoom
        if coordinator.lastSVG != svg {
            coordinator.lastSVG = svg
            let source = SVGPreviewExporter.source(svg)
            let extra = fillsViewport ? """
                body{padding:0;background:white}
                img{width:100%;height:100%;object-fit:contain;border-radius:0;box-shadow:none}
                """ : ""
            view.loadHTMLString("""
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
                <style>
                body{display:grid;place-items:center;grid-template:minmax(0,1fr) / minmax(0,1fr);
                     margin:0;padding:16px;box-sizing:border-box;height:100vh;background:#f1f2f5}
                img{display:block;width:auto;height:auto;max-width:100%;max-height:100%;
                    background:white;border-radius:6px;box-shadow:0 1px 6px rgb(0 0 0 / 18%)}
                @media(prefers-color-scheme:dark){body{background:#252629}}
                \(extra)
                </style>
                <img alt="\(fillsViewport ? "Plasmid map" : "Plot preview")" src="\(source)">
                """, baseURL: nil)
        } else if fillsViewport {
            coordinator.applyZoom(to: view)
        }
    }
}

struct PlasmidDetail: View {
    let item: CatalogItem
    let send: GenBankRequest
    let openLibraryRecord: (String) -> Void
    @State private var zoom = 1.0
    @State private var showGenBank = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title).font(.headline)
                Text(item.detail).foregroundStyle(.secondary).lineLimit(2)
                HStack {
                    Button("Open SVG") { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) }
                    Menu("Resources") {
                        ForEach(item.links ?? []) { resource in
                            Button(resource.label + " · " + URL(fileURLWithPath: resource.path).lastPathComponent) {
                                NSWorkspace.shared.open(URL(fileURLWithPath: resource.path))
                            }
                        }
                    }.disabled(item.links?.isEmpty != false)
                    if !item.genBankResources.isEmpty {
                        Button(showGenBank ? "Original SVG" : "Annotated Map") { showGenBank.toggle() }
                    }
                    Spacer()
                    if !showGenBank {
                        Button { zoom = max(1, zoom / 1.25) } label: {
                            Label("Zoom out", systemImage: "minus.magnifyingglass").labelStyle(.iconOnly)
                        }.help("Zoom out").disabled(zoom == 1)
                        Text(zoom, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit().accessibilityLabel("Zoom").accessibilityValue("\(Int((zoom * 100).rounded())) percent")
                        Button { zoom = min(5, zoom * 1.25) } label: {
                            Label("Zoom in", systemImage: "plus.magnifyingglass").labelStyle(.iconOnly)
                        }.help("Zoom in").disabled(zoom == 5)
                        Button("Fit") { zoom = 1 }.help("Fit plasmid to preview").disabled(zoom == 1)
                    }
                }
            }
            .padding(12)
            .background(.bar)
            Divider()
            if showGenBank {
                GenBankSourcesView(code: item.title, name: item.detail, sources: item.genBankResources,
                                   send: send, openLibraryRecord: openLibraryRecord)
            } else if let svg = try? String(contentsOfFile: item.path, encoding: .utf8) {
                SVGPreview(svg: svg, fillsViewport: true, zoom: zoom)
                    .accessibilityLabel("Plasmid map")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Plasmid SVG unavailable", systemImage: "photo")
            }
        }
        .frame(minWidth: 315, maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct StudyMarkdownPreview: View {
    let path: String
    let source: String?
    let load: (String) async throws -> String
    @State private var html: String?
    @State private var error: String?

    var body: some View {
        Group {
            if let html {
                MarkdownPreview(html: html)
            } else if let error {
                Text(error).foregroundStyle(.secondary).padding()
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: source) {
            do {
                let rendered = try await load(path)
                if !Task.isCancelled { html = rendered }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

struct MarkdownPreview: NSViewRepresentable {
    let html: String
    var section: String?

    final class Coordinator: NSObject, WKNavigationDelegate {
        var html = ""
        var section: String?
        private var renderedHTML: String?
        private var renderedSection: String?
        private var ready = false

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            display(in: webView)
        }

        func display(in webView: WKWebView) {
            guard ready else { return }
            let replace = html != renderedHTML
            let jump = renderedSection != nil && section != renderedSection
            guard replace || jump else { return }
            renderedHTML = html
            renderedSection = section
            webView.callAsyncJavaScript("""
                if (replace) document.querySelector('main').innerHTML = html;
                if (jump) {
                    const headings = document.querySelectorAll('h2, h3');
                    for (const heading of headings) {
                        if (heading.textContent.trim() === section) {
                            heading.scrollIntoView({block: 'start'});
                            break;
                        }
                    }
                }
                """, arguments: ["html": replace ? html : "", "section": section ?? "", "replace": replace, "jump": jump],
                 in: nil, in: .defaultClient, completionHandler: nil)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url
            if action.navigationType == .linkActivated, let url, url.scheme != "about" {
                if ["file", "https", "http", "mailto"].contains(url.scheme ?? "") {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel)
            } else {
                decisionHandler(url?.scheme == "about" || url == nil ? .allow : .cancel)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.loadHTMLString("""
            <!doctype html><html><head>
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
            <style>
            :root{color-scheme:light dark;font:14px/1.55 -apple-system,BlinkMacSystemFont,sans-serif}
            body{margin:0;background:Canvas;color:CanvasText}
            main{box-sizing:border-box;max-width:900px;margin:0 auto;padding:20px 24px;overflow-wrap:anywhere}
            h1,h2,h3{line-height:1.25;scroll-margin-top:14px}h1{margin-top:0}h2{border-bottom:1px solid GrayText;padding-bottom:6px}
            a{color:LinkText}img{max-width:100%;height:auto}img[src^="data:image/svg"]{background:white;border-radius:4px}
            blockquote{margin-left:0;border-left:3px solid GrayText;padding-left:12px}
            pre,code{font-family:ui-monospace,monospace;background:color-mix(in srgb,CanvasText 7%,Canvas);border-radius:4px}
            code{padding:2px 4px}pre{padding:8px;overflow:auto}pre code{padding:0;background:none}
            table{display:block;border-collapse:collapse;overflow:auto}td,th{border:1px solid GrayText;padding:5px 8px}
            th{background:color-mix(in srgb,CanvasText 8%,Canvas)}
            </style></head><body><main></main></body></html>
            """, baseURL: nil)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.html = html
        context.coordinator.section = section
        context.coordinator.display(in: view)
    }
}
