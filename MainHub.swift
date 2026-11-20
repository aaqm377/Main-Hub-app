import AppKit
import SwiftUI
import WebKit

private struct Choice: Codable, Identifiable {
    let id: String
    let label: String
}

private struct PlotFields: Codable, Equatable {
    var title = ""
    var xlabel = ""
    var ylabel = ""
    var xlim = "auto"
    var ylim = "auto"
    var grid = false
}

private struct Preview: Decodable {
    let fields: PlotFields
    let versions: [Choice]
    let svg: String
    let token: String?
    let revision: String
}

private struct Request: Encodable {
    let action: String
    var run: String? = nil
    var plot: String? = nil
    var source: String? = nil
    var revision: String? = nil
    var fields: PlotFields? = nil
    var token: String? = nil
}

private struct Reply<Value: Decodable>: Decodable {
    let value: Value?
    let error: String?
}

private struct EngineError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// One process per open workspace. All pipe I/O stays off the UI actor.
private actor PlotEngine {
    private let process: Process
    private let input: FileHandle
    private let output: FileHandle
    private var buffer = Data()

    init(workspace: URL) throws {
        let interpreter = workspace.appendingPathComponent(".pixi/envs/hub/bin/python")
        guard FileManager.default.isExecutableFile(atPath: interpreter.path) else {
            throw EngineError(message: "Select a Main Hub workspace with its Pixi hub environment installed.")
        }
        guard let script = Bundle.main.url(forResource: "plot_engine", withExtension: "py") else {
            throw EngineError(message: "The app bundle is missing its plot engine.")
        }
        let process = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        process.executableURL = interpreter
        process.arguments = [script.path]
        process.currentDirectoryURL = workspace
        process.standardInput = stdin
        process.standardOutput = stdout
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["MPLBACKEND": "Agg", "PYTHONDONTWRITEBYTECODE": "1"]
        ) { _, value in value }
        try process.run()
        self.process = process
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
    }

    deinit {
        try? input.close()
        if process.isRunning { process.terminate() }
    }

    func request<Value: Decodable & Sendable>(_ request: Request) throws -> Value {
        var data = try JSONEncoder().encode(request)
        data.append(10)
        guard process.isRunning else {
            throw EngineError(message: "The plot engine stopped. Reopen the workspace to restart it.")
        }
        try input.write(contentsOf: data)
        while buffer.firstIndex(of: 10) == nil {
            let chunk = output.availableData
            guard !chunk.isEmpty else {
                throw EngineError(message: "The plot engine closed before replying.")
            }
            buffer.append(chunk)
        }
        let end = buffer.firstIndex(of: 10)!
        let reply = try JSONDecoder().decode(Reply<Value>.self, from: buffer.prefix(upTo: end))
        buffer.removeSubrange(...end)
        if let value = reply.value { return value }
        throw EngineError(message: reply.error ?? "The plot engine returned an empty response.")
    }
}

@MainActor
private final class Editor: ObservableObject {
    @Published var runs: [String] = []
    @Published var plots: [Choice] = []
    @Published var versions: [Choice] = []
    @Published var run = ""
    @Published var plot = ""
    @Published var source = ""
    @Published var fields = PlotFields()
    @Published var svg = ""
    @Published var busy = false
    @Published var status = ""
    @Published var workspace: URL?
    private var engine: PlotEngine?
    private var revision = ""
    private var reviewed: Preview?

    var canSave: Bool { reviewed?.token != nil && reviewed?.fields == fields }
    var canPreview: Bool { !revision.isEmpty }

    func chooseWorkspace() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the experiments folder that contains experiment_data."
        if panel.runModal() == .OK, let url = panel.url {
            Task { await connect(url) }
        }
    }

    func connect(_ url: URL) async {
        await perform {
            clearPlot()
            plots = []
            runs = []
            run = ""
            engine = nil
            workspace = nil
            let next = try PlotEngine(workspace: url)
            runs = try await next.request(Request(action: "runs"))
            engine = next
            workspace = url
            UserDefaults.standard.set(url.path, forKey: "MainHubWorkspace")
            if runs.isEmpty { status = "No runs with results were found in this workspace." }
        }
    }

    func restoreWorkspace() async {
        if let path = UserDefaults.standard.string(forKey: "MainHubWorkspace") {
            await connect(URL(fileURLWithPath: path))
        }
    }

    func chooseRun(_ id: String) async {
        await perform {
            guard let engine else { return }
            clearPlot()
            plots = []
            run = id
            guard !id.isEmpty else { return }
            plots = try await engine.request(Request(action: "plots", run: id))
            if plots.isEmpty { status = "This run has no editable plot recipes." }
        }
    }

    func choosePlot(_ id: String) async {
        await perform {
            clearPlot()
            plot = id
            if !id.isEmpty { try await openPlot() }
        }
    }

    func chooseVersion(_ id: String) async {
        await perform {
            reviewed = nil
            revision = ""
            svg = ""
            source = id
            try await openPlot()
        }
    }

    private func openPlot() async throws {
        guard let engine else { return }
        let result: Preview = try await engine.request(
            Request(action: "open", run: run, plot: plot, source: source.isEmpty ? nil : source))
        fields = result.fields
        versions = result.versions
        svg = result.svg
        revision = result.revision
    }

    func updatePreview() async {
        await perform {
            guard let engine, canPreview else { return }
            reviewed = nil
            let result: Preview = try await engine.request(
                Request(action: "preview", run: run, plot: plot, source: source.isEmpty ? nil : source,
                        revision: revision, fields: fields))
            svg = result.svg
            reviewed = result
        }
    }

    func save() async {
        await perform {
            guard let engine, canSave, let token = reviewed?.token else { return }
            let saved: String = try await engine.request(
                Request(action: "save", run: run, plot: plot, token: token))
            reviewed = nil
            status = "Saved \(saved)."
            let result: Preview = try await engine.request(
                Request(action: "open", run: run, plot: plot, source: source.isEmpty ? nil : source))
            versions = result.versions
        }
    }

    private func clearPlot() {
        plot = ""
        source = ""
        versions = []
        fields = PlotFields()
        svg = ""
        revision = ""
        reviewed = nil
    }

    private func perform(_ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        status = ""
        defer { busy = false }
        do { try await work() }
        catch { status = error.localizedDescription }
    }
}

private struct SVGPreview: NSViewRepresentable {
    let svg: String

    final class Coordinator {
        var lastSVG = ""
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        return WKWebView(frame: .zero, configuration: config)
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        guard context.coordinator.lastSVG != svg else { return }
        context.coordinator.lastSVG = svg
        let encoded = Data(svg.utf8).base64EncodedString()
        view.loadHTMLString("""
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
            <style>body{margin:16px;background:white}img{display:block;width:100%;height:auto}</style>
            <img alt="Plot preview" src="data:image/svg+xml;base64,\(encoded)">
            """, baseURL: nil)
    }
}

private struct PlotWindow: View {
    @StateObject private var editor = Editor()
    @State private var confirmSave = false

    var body: some View {
        HSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Button("Open Workspace…", action: editor.chooseWorkspace)
                    if let workspace = editor.workspace {
                        Text(workspace.path)
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Picker("Run", selection: Binding(get: { editor.run }, set: { id in
                        Task { await editor.chooseRun(id) }
                    })) {
                        Text("Choose a run").tag("")
                        ForEach(editor.runs, id: \.self) { Text($0).tag($0) }
                    }.disabled(editor.runs.isEmpty)
                    Picker("Plot", selection: Binding(get: { editor.plot }, set: { id in
                        Task { await editor.choosePlot(id) }
                    })) {
                        Text("Choose a plot").tag("")
                        ForEach(editor.plots) { Text($0.label).tag($0.id) }
                    }.disabled(editor.plots.isEmpty)
                    if editor.canPreview {
                        Picker("Version", selection: Binding(get: { editor.source }, set: { id in
                            Task { await editor.chooseVersion(id) }
                        })) {
                            Text("Canonical plot").tag("")
                            ForEach(editor.versions) { Text($0.label).tag($0.id) }
                        }
                        Divider()
                        Group {
                            LabeledContent("Title") { TextField("Title", text: $editor.fields.title).labelsHidden() }
                            LabeledContent("X label") { TextField("X label", text: $editor.fields.xlabel).labelsHidden() }
                            LabeledContent("Y label") { TextField("Y label", text: $editor.fields.ylabel).labelsHidden() }
                            LabeledContent("X limits") { TextField("X limits", text: $editor.fields.xlim).labelsHidden() }
                            LabeledContent("Y limits") { TextField("Y limits", text: $editor.fields.ylim).labelsHidden() }
                        }.textFieldStyle(.roundedBorder)
                        Text("Enter auto or [minimum, maximum].")
                            .font(.caption).foregroundStyle(.secondary)
                        Toggle("Show grid", isOn: $editor.fields.grid)
                        Button("Update Preview") { Task { await editor.updatePreview() } }
                            .keyboardShortcut(.return, modifiers: [.command])
                        Button("Save Plot Iteration…") { confirmSave = true }
                            .disabled(!editor.canSave)
                    }
                }
                .padding(20)
                .disabled(editor.busy)
                if editor.busy { ProgressView().controlSize(.small).padding() }
                if !editor.status.isEmpty {
                    Text(editor.status).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
                }
            }.frame(minWidth: 300, idealWidth: 350, maxWidth: 450)
            if editor.svg.isEmpty {
                Text("Select a run and plot to see its preview.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SVGPreview(svg: editor.svg)
                    .accessibilityLabel("Plot preview")
                    .frame(minWidth: 400)
            }
        }
        .frame(minWidth: 780, minHeight: 500)
        .task { await editor.restoreWorkspace() }
        .confirmationDialog("Save a new plot iteration?", isPresented: $confirmSave) {
            Button("Save Iteration") { Task { await editor.save() } }
        }
    }
}

@main
struct MainHubDesktop: App {
    var body: some Scene {
        Window("Main Hub · Plot Editor", id: "main") {
            PlotWindow()
        }
        .defaultSize(width: 1150, height: 720)
    }
}
