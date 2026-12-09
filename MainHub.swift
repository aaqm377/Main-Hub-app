import AppKit
import SwiftUI

struct Choice: Codable, Identifiable {
    let id: String
    let label: String
}

private enum PlotValue: Codable, Equatable {
    case text(String), number(Double), flag(Bool), array([PlotValue]), object([String: PlotValue]), empty

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .empty }
        else if let flag = try? value.decode(Bool.self) { self = .flag(flag) }
        else if let number = try? value.decode(Double.self) { self = .number(number) }
        else if let text = try? value.decode(String.self) { self = .text(text) }
        else if let array = try? value.decode([PlotValue].self) { self = .array(array) }
        else { self = .object(try value.decode([String: PlotValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .text(let text): try value.encode(text)
        case .number(let number): try value.encode(number)
        case .flag(let flag): try value.encode(flag)
        case .array(let array): try value.encode(array)
        case .object(let object): try value.encode(object)
        case .empty: try value.encodeNil()
        }
    }
}

private typealias PlotFields = [String: PlotValue]

private struct ConditionPreset: Decodable, Identifiable {
    let id: String
    let label: String
    let conditions: [String]
}

private struct PlotCondition: Decodable, Identifiable {
    let id: String
    let label: String
    let hasLine: Bool
}

private struct Preview: Decodable {
    let fields: PlotFields
    let versions: [Choice]
    let svg: String
    let token: String?
    let revision: String
    let sections: [String: [Choice]]
    let conditions: [PlotCondition]
    let conditionStyleChoices: [String: [Choice]]
    let presets: [ConditionPreset]
    let labelOptions: [String: [String]]
    let gradientPalettes: [String: [String]]
    let override: String
    let warnings: [String]
}

private struct Request: Encodable {
    let action: String
    var run: String? = nil
    var plot: String? = nil
    var source: String? = nil
    var revision: String? = nil
    var fields: PlotFields? = nil
    var token: String? = nil
    var changes: [String: String]? = nil
    var batchTargets: [String]? = nil
    var setup: SetupRequest? = nil
    var processing: ProcessingRequest? = nil
    var results: ResultsRequest? = nil
    var record: ExperimentRecordRequest? = nil
    var library: LibraryRequest? = nil
    var query: String? = nil
}

private struct Reply<Value: Decodable>: Decodable {
    let value: Value?
    let error: String?
}

struct EngineError: LocalizedError {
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
        try Task.checkCancellation()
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
    @Published private(set) var fields = PlotFields()
    @Published private(set) var opened: Preview?
    @Published private(set) var overrideText = ""
    @Published private(set) var undoStack: [PlotFields] = []
    @Published private(set) var redoStack: [PlotFields] = []
    @Published var svg = ""
    @Published var busy = false
    @Published private(set) var renderingPreview = false
    @Published var status = ""
    @Published var workspace: URL?
    private var engine: PlotEngine?
    private var revision = ""
    private var reviewed: Preview?
    private var autoPreviewTask: Task<Void, Never>?
    private var previewGeneration = 0
    private var needsPreview = false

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
            if runs.isEmpty { status = "No experiment runs were found in this workspace." }
            if let first = runs.first {
                run = first
                plots = try await next.request(Request(action: "plots", run: first))
            }
        }
    }

    func restoreWorkspace() async {
        if let path = UserDefaults.standard.string(forKey: "MainHubWorkspace") {
            await connect(URL(fileURLWithPath: path))
        }
    }

    func setup(_ request: SetupRequest) async throws -> SetupReply {
        guard let engine else { throw EngineError(message: "Open an experiments workspace first.") }
        return try await engine.request(Request(action: "setup", setup: request))
    }

    func process(_ request: ProcessingRequest) async throws -> ProcessingReply {
        guard let engine else { throw EngineError(message: "Open an experiments workspace first.") }
        return try await engine.request(Request(action: "process", processing: request))
    }

    func results(_ request: ResultsRequest) async throws -> ResultsReply {
        guard let engine else { throw EngineError(message: "Open an experiments workspace first.") }
        return try await engine.request(Request(action: "results", run: request.run, results: request))
    }

    func experimentRecord(_ request: ExperimentRecordRequest) async throws -> ExperimentRecordReply {
        guard let engine else { throw EngineError(message: "Open an experiments workspace first.") }
        return try await engine.request(Request(action: "record", run: request.run, record: request))
    }

    func recordCompletion() async throws -> [ExperimentRecordCompletion] {
        guard let engine else { throw EngineError(message: "Open an experiments workspace first.") }
        return try await engine.request(Request(action: "record_completion"))
    }

    func catalog(_ action: String) async throws -> [CatalogItem] {
        guard let engine else { throw EngineError(message: "Open an experiments workspace first.") }
        return try await engine.request(Request(action: action))
    }

    func library(_ request: LibraryRequest) async throws -> LibraryReply {
        guard let engine else { throw EngineError(message: "Open an experiments workspace first.") }
        return try await engine.request(Request(action: "library", library: request))
    }

    func studyMarkdown(_ path: String) async throws -> String {
        guard let engine else { throw EngineError(message: "Open an experiments workspace first.") }
        return try await engine.request(Request(action: "study_markdown", source: path))
    }

    func lifecycle() async throws -> WorkspaceLifecycle {
        guard let engine else { throw EngineError(message: "Open an experiments workspace first.") }
        return try await engine.request(Request(action: "lifecycle", run: run))
    }

    func search(_ query: String) async throws -> [WorkspaceMatch] {
        guard let engine else { return [] }
        return try await engine.request(Request(action: "workspace_search", query: query))
    }

    func refreshRuns(selecting name: String? = nil) async {
        await perform {
            guard let engine else { return }
            runs = try await engine.request(Request(action: "runs"))
            let selection = name ?? run
            let next = runs.contains(selection) ? selection : (runs.first ?? "")
            if next != run {
                clearPlot()
                run = next
                plots = []
            }
            guard !run.isEmpty else { return }
            plots = try await engine.request(Request(action: "plots", run: run))
            if !plot.isEmpty && !plots.contains(where: { $0.id == plot }) { clearPlot() }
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

    func choosePlot(_ id: String, sourceID: String? = nil) async {
        await perform {
            clearPlot()
            plot = id
            source = sourceID ?? ""
            if !id.isEmpty { try await openPlot() }
        }
    }

    func chooseVersion(_ id: String) async {
        await perform {
            invalidatePreview()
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
        opened = result
        fields = result.fields
        overrideText = result.override
        undoStack = []
        redoStack = []
        versions = result.versions
        svg = result.svg
        revision = result.revision
    }

    func updatePreview(action: String, changes: [String: String]? = nil, batchTargets: [String]? = nil) async {
        await perform {
            guard let engine, canPreview else { return }
            var request = previewRequest(action: action)
            request.changes = changes
            request.batchTargets = batchTargets
            invalidatePreview()
            let result: Preview = try await engine.request(request)
            if action == "apply_batch", fields != request.fields {
                markPreviewOutdated()
                throw EngineError(message: "Plot settings changed while applying the batch. Apply it again.")
            }
            replaceFields(result.fields, render: false)
            acceptPreview(result)
        }
    }

    private func previewRequest(action: String) -> Request {
        Request(action: action, run: run, plot: plot, source: source.isEmpty ? nil : source,
                revision: revision, fields: fields)
    }

    private func acceptPreview(_ result: Preview) {
        fields = result.fields
        svg = result.svg
        overrideText = result.override
        reviewed = result
        status = result.warnings.joined(separator: "\n")
    }

    private func markPreviewOutdated() {
        previewGeneration += 1
        reviewed = nil
        needsPreview = true
        schedulePreview()
    }

    private func invalidatePreview() {
        previewGeneration += 1
        reviewed = nil
        needsPreview = false
        autoPreviewTask?.cancel()
        autoPreviewTask = nil
    }

    private func schedulePreview() {
        autoPreviewTask?.cancel()
        autoPreviewTask = nil
        guard canPreview, needsPreview, !busy, !renderingPreview else { return }
        autoPreviewTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) }
            catch { return }
            guard !Task.isCancelled else { return }
            await self?.renderPendingPreview()
        }
    }

    private func renderPendingPreview() async {
        autoPreviewTask = nil
        guard let engine, canPreview, needsPreview, !busy, !renderingPreview else { return }
        let generation = previewGeneration
        needsPreview = false
        renderingPreview = true
        defer {
            renderingPreview = false
            schedulePreview()
        }
        do {
            let result: Preview = try await engine.request(previewRequest(action: "preview"))
            if generation == previewGeneration { acceptPreview(result) }
        } catch {
            if generation == previewGeneration { status = error.localizedDescription }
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

    func change(_ key: String, to value: PlotValue) {
        var updated = fields
        updated[key] = value
        if key == "gradient_palette", value != fields[key],
           case .text(let previous) = fields[key], case .text(let next) = value,
           let defaults = opened?.gradientPalettes[next], defaults.count == 2,
           case .object(var history) = fields["_history_aux"],
           case .object(var endpoints) = history["endpoints"] {
            for (endpoint, color) in zip(["low", "high"], defaults) {
                endpoints[previous + "_" + endpoint] = fields["gradient_" + endpoint]
                updated["gradient_" + endpoint] = endpoints[next + "_" + endpoint] ?? .text(color)
            }
            history["endpoints"] = .object(endpoints)
            updated["_history_aux"] = .object(history)
        }
        replaceFields(updated)
    }

    func invertGradient() {
        var updated = fields
        updated["gradient_low"] = fields["gradient_high"]
        updated["gradient_high"] = fields["gradient_low"]
        replaceFields(updated)
    }

    private func replaceFields(_ updated: PlotFields, render: Bool = true) {
        guard updated != fields else { return }
        undoStack.append(fields)
        if undoStack.count > 50 { undoStack.removeFirst() }
        redoStack = []
        fields = updated
        if render { markPreviewOutdated() }
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(fields)
        fields = previous
        markPreviewOutdated()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(fields)
        fields = next
        markPreviewOutdated()
    }

    func reset(_ section: String) {
        guard let opened else { return }
        var updated = fields
        for field in opened.sections[section] ?? [] {
            updated[field.id] = opened.fields[field.id]
        }
        if section == "Appearance" {
            updated["_gradient_auto_colors"] = opened.fields["_gradient_auto_colors"]
            updated["_history_aux"] = opened.fields["_history_aux"]
        }
        replaceFields(updated)
    }

    func resetCondition(_ identity: String) {
        guard let opened else { return }
        var updated = fields
        for key in ["condition_styles", "standard_error_colors", "_gradient_auto_colors"] {
            guard case .object(let original) = opened.fields[key], case .object(var current) = fields[key] else { continue }
            current[identity] = original[identity]
            updated[key] = .object(current)
        }
        replaceFields(updated)
    }

    private func clearPlot() {
        invalidatePreview()
        plot = ""
        source = ""
        versions = []
        fields = PlotFields()
        opened = nil
        overrideText = ""
        undoStack = []
        redoStack = []
        svg = ""
        revision = ""
    }

    private func perform(_ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        status = ""
        defer {
            busy = false
            schedulePreview()
        }
        do { try await work() }
        catch { status = error.localizedDescription }
    }
}

private struct PlotOptions: View {
    @ObservedObject var editor: Editor
    let opened: Preview
    let revealOptions: () -> Void
    @State private var section = "Axes"
    @State private var selectedPresets: Set<String> = []
    @State private var inspectedCondition = ""

    private let order = ["Conditions", "Appearance", "Axes", "Title & legend",
                         "Light schedule", "Figure", "Transfer & advanced"]
    private let choices = [
        "xscale": ["linear", "log", "symlog", "logit"],
        "yscale": ["linear", "log", "symlog", "logit"],
        "gradient_palette": ["Blue", "Green", "Red", "Custom"],
        "gradient_parameter": ["order", "parameter_1", "parameter_2"],
        "gradient_control_mode": ["auto", "legacy"],
        "light_schedule_type": ["intervals", "duty_cycle"],
        "light_schedule_unit": ["hours", "minutes"],
        "light_schedule_position": ["top", "bottom"],
        "legend_location": ["best", "upper right", "upper left", "lower left", "lower right",
                            "right", "center left", "center right", "lower center", "upper center", "center"],
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Editor section", selection: $section) {
                ForEach(order, id: \.self) { Text($0).tag($0) }
            }
            HStack {
                Button("Undo", action: editor.undo).disabled(editor.undoStack.isEmpty)
                Button("Redo", action: editor.redo).disabled(editor.redoStack.isEmpty)
                Spacer()
                Button("Reset Section") { editor.reset(section) }
            }
            if section == "Axes" {
                axisControls
            } else if section == "Appearance" {
                appearanceControls
            } else {
                ForEach(opened.sections[section] ?? []) { field in
                    fieldControl(field)
                }
            }
            if section == "Appearance" {
                PlotBatchAppearance(targets: batchTargets, styleChoices: opened.conditionStyleChoices) { targets, property, value in
                    Task {
                        await editor.updatePreview(action: "apply_batch", changes: [property: value], batchTargets: targets)
                    }
                }
                .id([editor.run, editor.plot, editor.source])
                .disabled(editor.busy)
            }
            if section == "Transfer & advanced" {
                HStack {
                    Button("Apply Override") { Task { await editor.updatePreview(action: "apply_override") } }
                    Button("Copy Preview Override") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(editor.overrideText, forType: .string)
                    }
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .onChange(of: displayedConditions.map(\.id), initial: true) { _, ids in
            if !ids.contains(inspectedCondition) { inspectedCondition = ids.first ?? "" }
        }
    }

    private var appearanceControls: some View {
        let fields = opened.sections["Appearance"] ?? []
        return Group {
            conditionInspector
            Divider()
            if let toggle = fields.first(where: { $0.id == "gradient_enabled" }) {
                fieldControl(toggle)
            }
            if editor.fields["gradient_enabled"] == .flag(true) {
                ForEach(fields.filter { $0.id.hasPrefix("gradient_") && $0.id != "gradient_enabled" }) { field in
                    fieldControl(field)
                }
                HStack {
                    Button("Invert Gradient", systemImage: "arrow.up.arrow.down", action: editor.invertGradient)
                        .help("Swap the colors assigned to the lowest and highest values.")
                    Button("Apply Gradient") { Task { await editor.updatePreview(action: "apply_gradient") } }
                        .help("Replace custom colors for the displayed conditions with gradient colors.")
                }
            }
            ForEach(fields.filter {
                !$0.id.hasPrefix("gradient_") && !["condition_styles", "standard_error_colors"].contains($0.id)
            }) { field in
                fieldControl(field)
            }
        }
    }

    private var displayedConditions: [PlotCondition] {
        opened.conditions.filter { selection.contains($0.id) }
    }

    private var batchTargets: [PlotBatchAppearance.Target] {
        let styles = mapping("condition_styles")
        let errors = mapping("standard_error_colors")
        return displayedConditions.map { condition in
            let style: String?
            if case .text(let text) = styles[condition.id] { style = text } else { style = nil }
            let errorColor: String?
            if case .text(let text) = errors[condition.id] { errorColor = text } else { errorColor = nil }
            return PlotBatchAppearance.Target(id: condition.id,
                label: condition.label.split(separator: "\n").joined(separator: " · "),
                hasLine: condition.hasLine, style: style, errorColor: errorColor)
        }
    }

    private var conditionInspector: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Individual Condition Appearance").font(.headline).accessibilityAddTraits(.isHeader)
            if let condition = displayedConditions.first(where: { $0.id == inspectedCondition }) {
                Picker("Inspect Condition Appearance", selection: $inspectedCondition) {
                    ForEach(displayedConditions) { item in
                        Text(item.label.split(separator: "\n").joined(separator: " · ")).tag(item.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(condition.label).font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                conditionStyleFields(condition)
                    .id(condition.id)
            } else {
                Text(opened.conditions.isEmpty ? "This plot has no filterable conditions."
                     : "Include a condition to edit its appearance.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func conditionStyleFields(_ condition: PlotCondition) -> some View {
        let canStyle = mapping("condition_styles")[condition.id] != nil
        let canStyleError = mapping("standard_error_colors")[condition.id] != nil
        if canStyle {
            PlotConditionStyleFields(style: conditionText("condition_styles", id: condition.id),
                                     hasLine: condition.hasLine, choices: opened.conditionStyleChoices)
        } else {
            Text("This condition uses shared artists. Edit their styles under Transfer & advanced.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if canStyleError {
            PlotHexField(title: "StdE color", hex: conditionText("standard_error_colors", id: condition.id))
        }
        if canStyle || canStyleError {
            Button("Reset Condition") { editor.resetCondition(condition.id) }
        }
    }

    private var axisControls: some View {
        let fields = opened.sections["Axes"] ?? []
        let labels = [
            "xlabel": "Label", "ylabel": "Label", "xscale": "Scale", "yscale": "Scale",
            "xlim": "Limits", "ylim": "Limits", "grid": "Show grid",
            "x_tick_fontsize": "Tick font size", "y_tick_fontsize": "Tick font size",
            "x_label_fontsize": "Label font size", "y_label_fontsize": "Label font size",
            "x_tick_rotation": "Tick rotation", "x_label_fields": "Tick label fields",
            "auto_fit_conditions": "Auto-fit conditions",
        ]
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(["x", "y"], id: \.self) { axis in
                Text(axis.uppercased() + " Axis")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                ForEach(fields.filter { $0.id.hasPrefix(axis) }) { field in
                    fieldControl(Choice(id: field.id, label: labels[field.id] ?? field.label))
                }
                Divider()
            }
            ForEach(fields.filter { !$0.id.hasPrefix("x") && !$0.id.hasPrefix("y") }) { field in
                fieldControl(Choice(id: field.id, label: labels[field.id] ?? field.label))
            }
            Text("Limits accept auto or [minimum, maximum].")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func fieldControl(_ field: Choice) -> some View {
        let key = field.id
        switch editor.fields[key] ?? .empty {
        case .text(let text):
            if let options = choices[key] {
                Picker(field.label, selection: textBinding(key, fallback: text)) {
                    ForEach(options.contains(text) ? options : [text] + options, id: \.self) { Text($0).tag($0) }
                }
            } else if ["series", "master_visual_override", "light_schedule_intervals"].contains(key) {
                DisclosureGroup(field.label) {
                    TextEditor(text: textBinding(key)).font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 78).accessibilityLabel(field.label)
                }
            } else {
                LabeledContent(field.label) { TextField(field.label, text: textBinding(key)).labelsHidden() }
            }
        case .flag:
            Toggle(key == "gradient_enabled" ? "Use Gradient" : field.label, isOn: Binding(
                get: { editor.fields[key] == .flag(true) },
                set: { editor.change(key, to: .flag($0)) }))
        case .number:
            numberControl(field)
        case .empty:
            if key == "line_width" { numberControl(field) }
        case .array:
            if key == "included_conditions" { conditionsControl }
        case .object:
            mappingControl(field)
        }
    }

    private func textBinding(_ key: String, fallback: String = "") -> Binding<String> {
        Binding(get: {
            if case .text(let value) = editor.fields[key] { return value }
            return fallback
        }, set: { editor.change(key, to: .text($0)) })
    }

    private func numberControl(_ field: Choice) -> some View {
        LabeledContent(field.label) {
            TextField(field.label, value: Binding<Double?>(
                get: {
                    if case .number(let value) = editor.fields[field.id] { return value }
                    return nil
                },
                set: { value in
                    if let value { editor.change(field.id, to: .number(value)) }
                    else if field.id == "line_width" { editor.change(field.id, to: .empty) }
                }), format: .number.grouping(.never))
                .labelsHidden()
        }
    }

    private var selection: Set<String> {
        guard case .array(let values) = editor.fields["included_conditions"] else { return [] }
        return Set(values.compactMap {
            if case .text(let value) = $0 { return value }
            return nil
        })
    }

    private func select(_ conditions: Set<String>) {
        editor.change("included_conditions", to: .array(opened.conditions
            .filter { conditions.contains($0.id) }.map { .text($0.id) }))
    }

    private var conditionsControl: some View {
        DisclosureGroup("Displayed conditions (\(selection.count))") {
            HStack {
                Button("Select All") { select(Set(opened.conditions.map(\.id))) }
                Button("Clear") { select([]) }
            }
            if !opened.presets.isEmpty {
                DisclosureGroup("Condition presets") {
                    ForEach(opened.presets) { preset in
                        Toggle(preset.label, isOn: Binding(
                            get: { selectedPresets.contains(preset.id) },
                            set: { value in
                                if value { selectedPresets.insert(preset.id) }
                                else { selectedPresets.remove(preset.id) }
                            }))
                    }
                    Button("Apply Presets") {
                        select(Set(opened.presets.filter { selectedPresets.contains($0.id) }.flatMap(\.conditions)))
                    }.disabled(selectedPresets.isEmpty)
                }
            }
            ForEach(opened.conditions) { condition in
                let included = selection.contains(condition.id)
                HStack(alignment: .top) {
                    Toggle(condition.label, isOn: Binding(
                        get: { selection.contains(condition.id) },
                        set: { value in
                            var next = selection
                            if value { next.insert(condition.id) } else { next.remove(condition.id) }
                            select(next)
                        }))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if included {
                        Button {
                            inspectedCondition = condition.id
                            section = "Appearance"
                            revealOptions()
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                        }
                        .help("Edit Appearance")
                        .accessibilityLabel("Edit appearance for " + condition.label)
                    }
                }
            }
        }
    }

    @ViewBuilder private func mappingControl(_ field: Choice) -> some View {
        let key = field.id
        if let options = opened.labelOptions[key] {
            DisclosureGroup(field.label) {
                ForEach(options, id: \.self) { item in
                    Toggle(item.replacingOccurrences(of: "_", with: " "), isOn: Binding(
                        get: { mapping(key)[item] == .flag(true) },
                        set: { setMapped(key, item: item, value: .flag($0)) }))
                }
            }
        }
    }

    private func conditionText(_ key: String, id: String) -> Binding<String> {
        Binding(get: {
            if case .text(let text) = mapping(key)[id] { return text }
            return ""
        }, set: { setMapped(key, item: id, value: .text($0)) })
    }

    private func mapping(_ key: String) -> [String: PlotValue] {
        if case .object(let values) = editor.fields[key] { return values }
        return [:]
    }

    private func setMapped(_ key: String, item: String, value: PlotValue) {
        var values = mapping(key)
        values[item] = value
        editor.change(key, to: .object(values))
    }
}

private struct PlotWindow: View {
    @ObservedObject var editor: Editor
    @State private var confirmSave = false
    @State private var showInspector = true

    var body: some View {
        HSplitView {
            if showInspector {
                inspector.frame(minWidth: 280, idealWidth: 340, maxWidth: 440)
            }
            canvas
                .frame(minWidth: 350, maxWidth: .infinity, maxHeight: .infinity)
        }
        .confirmationDialog("Save a new plot iteration?", isPresented: $confirmSave) {
            Button("Save Iteration") { Task { await editor.save() } }
        }
    }

    private var canvas: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Plot Preview").font(.headline)
                    if let plot = editor.plots.first(where: { $0.id == editor.plot }) {
                        Text(plot.label).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if editor.busy || editor.renderingPreview {
                    ProgressView().controlSize(.small).accessibilityLabel("Updating plot")
                }
                Button {
                    showInspector.toggle()
                } label: {
                    Label(showInspector ? "Hide Plot Settings" : "Show Plot Settings", systemImage: "sidebar.left")
                }
                .labelStyle(.iconOnly)
                .help(showInspector ? "Hide Plot Settings" : "Show Plot Settings")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
            .background(.bar)
            Divider()
            VSplitView {
                plotPreview
                    .frame(minHeight: 140, maxHeight: .infinity)
                if !editor.status.isEmpty {
                    ScrollView {
                        Text(editor.status)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                    }
                    .accessibilityLabel("Plot messages")
                    .frame(minHeight: 36, idealHeight: 110)
                    .background(.bar)
                }
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    @ViewBuilder private var plotPreview: some View {
        if editor.svg.isEmpty {
            ContentUnavailableView(
                "Select a plot",
                systemImage: "chart.xyaxis.line",
                description: Text("Choose an experiment above, then select a plot under Plot settings.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            SVGPreview(svg: editor.svg)
                .accessibilityLabel("Plot preview")
                .clipShape(.rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary) }
                .padding(18)
        }
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 0) {
            HubPaneHeader("Plot settings", icon: "slider.horizontal.3")
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        plotSelection
                        if let opened = editor.opened, editor.canPreview {
                            Divider()
                            PlotOptions(editor: editor, opened: opened) {
                                scroll.scrollTo("plotEditorOptions", anchor: .top)
                            }
                            .id("plotEditorOptions")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
            }
            if editor.canPreview {
                Divider()
                HStack {
                    Text("Preview updates automatically")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button("Save Iteration…") { confirmSave = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(!editor.canSave)
                }
                .controlSize(.regular)
                .padding(12)
            }
        }
        .disabled(editor.busy)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var plotSelection: some View {
        VStack(alignment: .leading, spacing: 10) {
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
                    ForEach(editor.versions) { Text($0.label).tag($0.id) }
                }.pickerStyle(.menu)
            }
        }
    }
}

private struct WorkspaceMatch: Decodable, Identifiable {
    let id: String
    let kind: String
    let target: String
    let title: String
    let detail: String
}

private struct WorkspaceLifecycle: Decodable {
    struct Step: Decodable, Identifiable {
        let key: String
        let label: String
        let state: String
        let detail: String
        var id: String { key }

        var indicator: String {
            switch state {
            case "complete": "checkmark.circle.fill"
            case "current": "arrow.right.circle.fill"
            case "blocked": "exclamationmark.circle.fill"
            default: "circle"
            }
        }

        var color: Color {
            switch state {
            case "complete": .green
            case "current": .accentColor
            case "blocked": .orange
            default: .secondary
            }
        }
    }

    let status: String
    let hasConfig: Bool
    let summary: String
    let steps: [Step]
    let nextAction: String
    let resultsAvailable: Bool
}

private struct DesktopWorkspace: View {
    @StateObject private var editor = Editor()
    @State private var history = WorkspaceHistory()
    @State private var movingThroughHistory = false
    @State private var pendingNavigation: WorkspaceHistory.Move?
    @State private var lastPageByHub: [WorkspaceHub: WorkspacePage] = [:]
    @State private var lifecycle: WorkspaceLifecycle?
    @State private var lifecycleRun = ""
    @State private var lifecycleWorkspace: URL?
    @State private var lifecycleError = ""
    @State private var lifecycleDetails = false
    @State private var searchExpanded = false
    @State private var query = ""
    @State private var matches: [WorkspaceMatch] = []
    @State private var searchMessage = ""
    @State private var catalogRevision = 0
    @State private var libraryRefresh = 0
    @State private var libraryOpened = false
    @State private var libraryTarget: LibraryRecordTarget?
    @State private var recordConditionTarget: RunConditionTarget?
    @State private var recordDraftDirty = false

    var body: some View {
        VStack(spacing: 0) {
            if editor.workspace == nil {
                welcome
            } else {
                workspace
            }
        }
        .navigationTitle("Main Hub")
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                historyButton("Back", symbol: "chevron.left", move: .back)
                    .keyboardShortcut("[", modifiers: .command)
                historyButton("Forward", symbol: "chevron.right", move: .forward)
                    .keyboardShortcut("]", modifiers: .command)
            }
            ToolbarItem(placement: .primaryAction) {
                Button(action: editor.chooseWorkspace) {
                    Label("Open Workspace…", systemImage: "folder")
                }
                .disabled(editor.busy)
                .help("Open another experiments workspace")
            }
        }
        .frame(minWidth: 940, minHeight: 610)
        .task { await editor.restoreWorkspace() }
        .onChange(of: editor.workspace) {
            history = WorkspaceHistory()
            lastPageByHub = [:]
            libraryOpened = false
            libraryTarget = nil
            recordConditionTarget = nil
            pendingNavigation = nil
        }
        .alert("Discard unsaved experiment record edits?", isPresented: Binding(
            get: { pendingNavigation != nil }, set: { if !$0 { pendingNavigation = nil } }),
               presenting: pendingNavigation) { move in
            Button("Cancel", role: .cancel) {}
            Button("Discard and Continue", role: .destructive) { go(move, discardRecordEdits: true) }
        } message: { move in
            if let run = history.destination(for: move)?.run {
                Text("Opening \(run) will switch away from the current experiment record.")
            }
        }
        .task(id: LifecycleKey(workspace: editor.workspace, run: editor.run, revision: catalogRevision, page: page)) {
            lifecycleError = ""
            guard let workspace = editor.workspace else { return }
            if lifecycleWorkspace != workspace || lifecycleRun != editor.run { lifecycle = nil }
            await refreshLifecycle()
            if page == .process && !editor.run.isEmpty {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(5)) }
                    catch { break }
                    await refreshLifecycle()
                }
            }
        }
    }

    private struct LifecycleKey: Equatable {
        let workspace: URL?
        let run: String
        let revision: Int
        let page: WorkspacePage?
    }

    private var hub: WorkspaceHub? { page?.hub }
    private var page: WorkspacePage? { history.current.page }

    private func historyButton(_ title: String, symbol: String, move: WorkspaceHistory.Move) -> some View {
        Button { go(move) } label: { Label(title, systemImage: symbol) }
            .labelStyle(.iconOnly)
            .help(title)
            .disabled(editor.workspace == nil || editor.busy || movingThroughHistory
                      || history.destination(for: move) == nil)
    }
    private var showSetup: Bool { page == .setup }
    private var showRecord: Bool { page == .record }

    private var workspace: some View {
        HStack(spacing: 0) {
            HubSidebar(current: page, select: navigate, openHub: openHub)
            Divider()
            VStack(spacing: 0) {
                workspaceHeader
                Divider()
                if hub == .experiment && (lifecycle != nil || !lifecycleError.isEmpty) { experimentHeader }
                ZStack {
                    // Keep the draft mounted while users visit Home, another hub, or Process.
                    SetupWorkspace(workspace: editor.workspace, selectedRun: editor.run,
                                   revision: catalogRevision, send: editor.setup,
                                   onSaved: { name in updateCatalog(selecting: name, openProcess: true) },
                                   onRenamed: { name in updateCatalog(selecting: name) })
                        .opacity(showSetup ? 1 : 0)
                        .allowsHitTesting(showSetup)
                        .accessibilityHidden(!showSetup)
                    ExperimentRecordWorkspace(run: editor.run, active: showRecord, send: editor.experimentRecord,
                                              onDirtyChanged: { recordDraftDirty = $0 },
                                              conditionTarget: recordConditionTarget, openLibraryRecord: openLibraryRecord)
                        .id(editor.run)
                        .opacity(showRecord ? 1 : 0)
                        .allowsHitTesting(showRecord)
                        .accessibilityHidden(!showRecord)
                    if libraryOpened {
                        LibraryWorkspace(send: editor.library, refresh: libraryRefresh, requestedRecord: libraryTarget,
                                         openCondition: openCondition, recordNavigation: libraryRecordNavigation)
                            .id(editor.workspace)
                            .opacity(page == .libraryRecords ? 1 : 0)
                            .allowsHitTesting(page == .libraryRecords)
                            .accessibilityHidden(page != .libraryRecords)
                    }
                    activeHub
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private var workspaceHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(hub?.rawValue ?? "Main Hub").font(.title.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if let url = editor.workspace {
                    Label(url.lastPathComponent, systemImage: "folder")
                        .foregroundStyle(.secondary).font(.caption).help(url.path)
                }
            }
            DisclosureGroup("Search all workspace records", isExpanded: $searchExpanded) {
                workspaceSearch
            }
            if page != .recordCompletion {
                HStack {
                    Picker("Selected experiment", selection: Binding(get: { editor.run }, set: { id in
                        Task { await editor.chooseRun(id) }
                    })) {
                        Text("Choose an experiment").tag("")
                        ForEach(editor.runs, id: \.self) { Text($0).tag($0) }
                    }.disabled(editor.busy || editor.runs.isEmpty)
                    Button { updateCatalog() } label: {
                        Label("Refresh experiment list", systemImage: "arrow.clockwise")
                    }.labelStyle(.iconOnly).help("Refresh experiment list").disabled(editor.busy)
                }
                if let lifecycle, !lifecycle.status.isEmpty {
                    Text(lifecycle.status + " · " + lifecycle.summary)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }

    private var workspaceSearch: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Search runs, dossiers, and studies", text: $query).textFieldStyle(.roundedBorder)
            if !matches.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(matches) { hit in
                            Button {
                                searchExpanded = false
                                if hit.kind == "Run" {
                                    go(.open(.run(.results, hit.target)))
                                } else {
                                    let isStudy = hit.kind == "Family study"
                                    let id = (isStudy ? "study:" : "dossier:") + hit.target
                                    go(.open(.study(isStudy ? .studies : .dossiers, id)))
                                }
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(hit.kind + " · " + hit.title)
                                    Text(hit.detail).font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.bordered)
                        }
                    }
                }.frame(height: 110)
            } else if !searchMessage.isEmpty {
                Text(searchMessage).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.top, 5)
        .task(id: query) {
            matches = []
            searchMessage = ""
            let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !input.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(300))
                let results = try await editor.search(input)
                guard !Task.isCancelled else { return }
                matches = results
                if results.isEmpty { searchMessage = "No matching records." }
            } catch {
                if !Task.isCancelled { searchMessage = error.localizedDescription }
            }
        }
    }

    private var experimentHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let lifecycle {
                HStack(spacing: 8) {
                    ForEach(lifecycle.steps) { step in
                        Label(step.label, systemImage: step.indicator)
                            .foregroundStyle(step.color).font(.callout.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .help(step.detail)
                            .accessibilityValue(step.state)
                    }
                }
                HStack {
                    Text(lifecycle.nextAction).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if lifecycle.resultsAvailable {
                        Button("Review results in Run Hub", action: openResults)
                    }
                }
                DisclosureGroup("Lifecycle details", isExpanded: $lifecycleDetails) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(lifecycle.steps) { step in
                            Text(step.label + " · " + step.detail).font(.caption)
                        }
                    }.padding(.top, 5)
                }.font(.caption)
            }
            if !lifecycleError.isEmpty {
                Text(lifecycleError).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func navigate(_ destination: WorkspacePage?) {
        if destination == .libraryRecords {
            go(.open(.library(nil)))
        } else if destination == page {
            return
        } else if let destination,
                  destination == .process || (destination.hub == .run && destination != .recordCompletion) {
            go(.open(.run(destination, editor.run)))
        } else {
            go(.open(.page(destination)))
        }
    }

    private func go(_ move: WorkspaceHistory.Move, discardRecordEdits: Bool = false) {
        guard !movingThroughHistory, editor.workspace != nil else { return }
        history.replaceCurrent(history.current.withRun(editor.run))
        guard let destination = history.destination(for: move) else { return }
        if let run = destination.run, run != editor.run, run.isEmpty || editor.runs.contains(run) {
            guard !editor.busy else { return }
            if recordDraftDirty && !discardRecordEdits {
                pendingNavigation = move
                return
            }
            let workspace = editor.workspace
            movingThroughHistory = true
            Task {
                defer { movingThroughHistory = false }
                await editor.chooseRun(run)
                if editor.workspace == workspace && editor.run == run { apply(move) }
            }
        } else {
            apply(move)
        }
    }

    private func apply(_ move: WorkspaceHistory.Move) {
        history.move(move)
        let destination = history.current.withRun(editor.run)
        history.replaceCurrent(destination)
        recordConditionTarget = nil
        if let page = destination.page {
            lastPageByHub[page.hub] = page
            if page.hub == .library { libraryOpened = true }
        }
        switch destination {
        case .library(let record):
            libraryTarget = LibraryRecordTarget(record: record)
        case .run(.record, let run, .some(let condition)):
            recordConditionTarget = RunConditionTarget(run: run, condition: condition)
        default:
            break
        }
    }

    private func libraryRecordNavigation(_ record: LibraryRecordLocation?, _ newVisit: Bool) {
        guard page == .libraryRecords else { return }
        if newVisit {
            history.move(.open(.library(record)))
        } else {
            history.replaceCurrent(.library(record))
        }
    }

    private func openHub(_ hub: WorkspaceHub) {
        navigate(lastPageByHub[hub] ?? hub.pages.first)
    }

    private func refreshLifecycle() async {
        let run = editor.run
        let workspace = editor.workspace
        do {
            let result = try await editor.lifecycle()
            guard !Task.isCancelled, run == editor.run, workspace == editor.workspace else { return }
            lifecycle = result
            lifecycleRun = run
            lifecycleWorkspace = workspace
            lifecycleError = ""
        } catch {
            if !Task.isCancelled { lifecycleError = error.localizedDescription }
        }
    }

    private func updateCatalog(selecting name: String? = nil, openProcess: Bool = false) {
        Task {
            await editor.refreshRuns(selecting: name)
            catalogRevision += 1
            if openProcess && editor.run == name {
                navigate(.process)
            }
        }
    }

    private func openResults() {
        navigate(.results)
    }

    private func openLibraryRecord(_ id: String) {
        go(.open(.library(LibraryRecordLocation(id: id))))
    }

    private func openCondition(_ run: String, _ condition: String) {
        go(.open(.run(.record, run, condition: condition)))
    }

    private var welcome: some View {
        ContentUnavailableView {
            Label("Open a workspace", systemImage: "folder")
        } description: {
            Text("Choose the experiments folder that contains experiment_data.")
        } actions: {
            Button("Open Workspace…", action: editor.chooseWorkspace)
                .buttonStyle(.borderedProminent)
                .disabled(editor.busy)
            if editor.busy {
                ProgressView().controlSize(.small)
            }
            if !editor.status.isEmpty {
                Text(editor.status).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var activeHub: some View {
        switch page {
        case nil:
            HubHome(select: openHub)
        case .setup, .record, .libraryRecords:
            EmptyView()
        case .recordCompletion:
            ExperimentRecordCompletionWorkspace(catalogRevision: catalogRevision, load: editor.recordCompletion,
                                                send: editor.experimentRecord).id(editor.workspace)
        case .process:
            ProcessingWorkspace(workspace: editor.workspace, run: editor.run,
                                configured: lifecycle?.hasConfig == true,
                                send: editor.process, onOutputChanged: { updateCatalog() })
        case .studyOverview, .dossiers, .syntheses, .studies:
            studyBrowser(group: page == .studyOverview ? "" : page?.rawValue ?? "")
        case .maps:
            CatalogBrowser(workspace: editor.workspace, sidebarMaxWidth: 245,
                           load: { try await editor.catalog("plasmids") }) { item in
                PlasmidDetail(item: item, send: editor.library, openLibraryRecord: openLibraryRecord,
                              prefersAnnotatedMap: true)
            }
        case .genBank:
            GenBankFilesPage(send: editor.library, openLibraryRecord: openLibraryRecord)
        case .libraryProtocols, .libraryTools, .meltingTemperature,
             .phusionMix, .taqMix, .dpniMix, .pcr, .touchdownPCR, .dpniDigest, .gibson, .goldenGate:
            if page == .libraryTools {
                LibraryToolsMenu { navigate($0) }
            } else if page == .meltingTemperature {
                PrimerTmCalculator(send: editor.library) { libraryRefresh += 1 }
            } else if let tool = page?.reactionTool {
                LibraryReactionTool(tool: tool, send: editor.library) { libraryRefresh += 1 }
                    .id(tool)
            } else if let page {
                ContentUnavailableView(page.rawValue, systemImage: page.libraryPageIcon)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .results:
            ResultsBrowser(run: editor.run, send: editor.results).id(editor.run)
        case .plotGallery:
            PlotGallery(run: editor.run, revision: catalogRevision, send: editor.results) { plot, version in
                navigate(.plots)
                Task { await editor.choosePlot(plot, sourceID: version) }
            }
        case .plots:
            PlotWindow(editor: editor)
        }
    }

    private func studyBrowser(group: String) -> some View {
        let studyID: String? = if case .study(_, let id) = history.current { id } else { nil }
        return CatalogBrowser(workspace: editor.workspace, initialSelection: studyID, sidebarGroup: group,
                       load: { try await editor.catalog("studies") }) { item in
            VStack(alignment: .leading) {
                HStack {
                    Text(item.title).font(.headline)
                    Spacer()
                    Button("Open Markdown") { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) }
                }
                if let linked = item.runs, !linked.isEmpty {
                    Menu("Open Linked Run") {
                        ForEach(linked, id: \.self) { id in
                            Button(id) {
                                go(.open(.run(.results, id)))
                            }.disabled(!editor.runs.contains(id))
                        }
                    }
                }
                StudyMarkdownPreview(path: item.path, source: item.body, load: editor.studyMarkdown)
            }.padding()
        }
    }
}

@MainActor
private final class MainHubAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let application = notification.object as? NSApplication,
              let filename = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              let url = Bundle.main.url(forResource: filename, withExtension: nil),
              let icon = NSImage(contentsOf: url) else { return }
        application.applicationIconImage = icon
    }
}

@main
struct MainHubDesktop: App {
    @NSApplicationDelegateAdaptor(MainHubAppDelegate.self) private var appDelegate

    var body: some Scene {
        Window(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Main Hub", id: "main") {
            DesktopWorkspace()
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1280, height: 780)
    }
}
