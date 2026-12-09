import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct AlphaFoldResult: Decodable {
    struct Entity: Decodable {
        let kind: String
        let count: Int
        let sequence: String?
        let identifier: String?

        var label: String {
            switch kind {
            case "proteinChain": "Protein"
            case "dnaSequence": "DNA"
            case "rnaSequence": "RNA"
            case "ligand": "Ligand"
            case "ion": "Ion"
            default: kind
            }
        }
    }

    let title: String
    let ranks: [Int]
    let seeds: [String]
    let entities: [Entity]
}

struct AlphaFoldModel: Decodable {
    let filename: String
    let cif: String
    let confidence: [String: Double]
    let paeJSON: String
}

struct AlphaFoldViewer: View {
    let workspace: URL?
    let send: (LibraryRequest) async throws -> LibraryReply

    private struct ModelSelection: Equatable {
        let archive: URL
        let rank: Int
    }

    @AppStorage("AlphaFoldResultsFolder") private var savedFolder = ""
    @State private var archives: [URL] = []
    @State private var archive: URL?
    @State private var archiveRevision = 0
    @State private var result: AlphaFoldResult?
    @State private var selection: ModelSelection?
    @State private var model: AlphaFoldModel?
    @State private var loading = false
    @State private var error: String?

    private var folder: URL {
        if !savedFolder.isEmpty { return URL(fileURLWithPath: savedFolder, isDirectory: true) }
        return (workspace?.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser)
            .appendingPathComponent("AlphaFold", isDirectory: true)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let result {
                resultBar(result)
                Divider()
            }
            ZStack {
                if let model {
                    AlphaFoldModelWebView(model: model)
                } else if !loading && error == nil {
                    ContentUnavailableView {
                        Label("Open an AlphaFold result", systemImage: "cube.transparent")
                    } description: {
                        Text("Select a result from the folder or drop an AlphaFold Server ZIP here.")
                    } actions: {
                        Button("Open ZIP…") { chooseArchive() }.buttonStyle(.borderedProminent)
                    }
                }
                if loading {
                    ProgressView("Loading AlphaFold result…")
                        .padding(20)
                        .background(.regularMaterial, in: .rect(cornerRadius: 10))
                }
                if let error {
                    ContentUnavailableView("Couldn’t open result", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                        .background(.background)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { $0.isFileURL && $0.pathExtension.lowercased() == "zip" }) else {
                return false
            }
            open(url)
            return true
        }
        .onAppear { refreshFolder() }
        .task(id: archiveRevision) {
            if let archive { await loadArchive(archive) }
        }
        .task(id: selection) {
            if let selection { await loadModel(selection) }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Text("AlphaFold Viewer").font(.headline)
            Spacer()
            Menu {
                ForEach(archives, id: \.self) { url in
                    Button(url.deletingPathExtension().lastPathComponent) { open(url) }
                }
                if archives.isEmpty { Text("No ZIP results in this folder") }
            } label: {
                Label("Results", systemImage: "tray")
            }
            .help(folder.path)
            Button("Refresh Results", systemImage: "arrow.clockwise") { refreshFolder() }
                .labelStyle(.iconOnly).help("Refresh results folder")
            Button("Choose Folder…") { chooseFolder() }
            Button("Open ZIP…") { chooseArchive() }
        }
        .padding(12)
    }

    private func resultBar(_ result: AlphaFoldResult) -> some View {
        HStack(spacing: 12) {
            Text(result.title).font(.headline).lineLimit(1).help(result.title)
            Spacer(minLength: 8)
            if let model, !loading {
                score("pTM", model.confidence["ptm"])
                score("ipTM", model.confidence["iptm"])
            }
            Picker("Model rank", selection: Binding(
                get: { selection?.rank ?? result.ranks[0] },
                set: { rank in
                    guard let archive else { return }
                    error = nil
                    loading = true
                    selection = ModelSelection(archive: archive, rank: rank)
                }
            )) {
                ForEach(result.ranks, id: \.self) { rank in
                    Text(rank == result.ranks.first ? "\(rank + 1) (top)" : "\(rank + 1)").tag(rank)
                }
            }
            .fixedSize()
            JobInputs(result: result)
            Menu("Files") {
                Button("Reveal Original ZIP in Finder") {
                    if let archive { NSWorkspace.shared.activateFileViewerSelecting([archive]) }
                }
                Button("Export Selected mmCIF…") {
                    if let model { exportCIF(model) }
                }
                .disabled(model == nil || loading || error != nil)
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private func score(_ label: String, _ value: Double?) -> some View {
        if let value, value.isFinite {
            Text("\(label) \(value.formatted(.number.precision(.fractionLength(2))))")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func refreshFolder() {
        let options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        archives = ((try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: options
        )) ?? []).filter {
            $0.pathExtension.lowercased() == "zip" && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            savedFolder = url.path
            refreshFolder()
            if archives.count == 1, let only = archives.first { open(only) }
        }
    }

    private func chooseArchive() {
        let panel = NSOpenPanel()
        panel.directoryURL = folder
        panel.allowedContentTypes = [.zip]
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    private func open(_ url: URL) {
        model = nil
        result = nil
        selection = nil
        error = nil
        loading = true
        archive = url
        archiveRevision += 1
    }

    private func loadArchive(_ url: URL) async {
        do {
            let reply = try await send(LibraryRequest(action: "alphafold_result", path: url.path))
            guard !Task.isCancelled else { return }
            guard let result = reply.alphafoldResult, let first = result.ranks.first else {
                throw EngineError(message: "The ZIP does not contain any viewable models.")
            }
            self.result = result
            selection = ModelSelection(archive: url, rank: first)
        } catch {
            show(error)
        }
    }

    private func loadModel(_ selection: ModelSelection) async {
        do {
            let reply = try await send(LibraryRequest(action: "alphafold_result", path: selection.archive.path,
                                                      modelRank: selection.rank))
            guard !Task.isCancelled else { return }
            guard let model = reply.alphafoldModel else {
                throw EngineError(message: "The selected model is unavailable.")
            }
            self.model = model
            loading = false
        } catch {
            show(error)
        }
    }

    private func show(_ error: Error) {
        guard !Task.isCancelled else { return }
        self.error = error.localizedDescription
        loading = false
    }

    private func exportCIF(_ model: AlphaFoldModel) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = model.filename
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.cif.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }
}

private struct JobInputs: View {
    let result: AlphaFoldResult
    @State private var visible = false

    var body: some View {
        Button("Job Inputs") { visible.toggle() }
            .popover(isPresented: $visible) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Job Inputs").font(.headline)
                        if !result.seeds.isEmpty {
                            LabeledContent("Model seeds", value: result.seeds.joined(separator: ", "))
                        }
                        if result.entities.isEmpty { Text("No submitted molecules in this archive.") }
                        ForEach(Array(result.entities.enumerated()), id: \.offset) { _, entity in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(entity.label) ×\(entity.count)").fontWeight(.medium)
                                if let text = entity.sequence ?? entity.identifier {
                                    Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                }
                            }
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(width: 380, height: 290)
            }
    }
}

private struct AlphaFoldModelWebView: NSViewRepresentable {
    let model: AlphaFoldModel

    final class Coordinator: NSObject, WKNavigationDelegate {
        var model: AlphaFoldModel?
        var page: URL?
        private var ready = false
        private var showing: String?
        private var drawing = false

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            display(in: webView)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url == page ? .allow : .cancel)
        }

        func display(in webView: WKWebView) {
            guard ready, !drawing, let model, showing != model.filename else { return }
            drawing = true
            showing = model.filename
            webView.callAsyncJavaScript("await displayModel(cif, pae, label);",
                                       arguments: ["cif": model.cif, "pae": model.paeJSON, "label": model.filename],
                                       in: nil, in: .page) { [weak self, weak webView] _ in
                guard let self, let webView else { return }
                self.drawing = false
                self.display(in: webView)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        if let page = Bundle.main.url(forResource: "viewer", withExtension: "html", subdirectory: "alphafold") {
            context.coordinator.page = page
            view.navigationDelegate = context.coordinator
            view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        } else {
            view.loadHTMLString("<p>The AlphaFold Viewer resources are missing from the app bundle.</p>", baseURL: nil)
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.model = model
        context.coordinator.display(in: view)
    }
}
