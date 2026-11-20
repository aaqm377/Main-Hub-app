import SwiftUI

struct ProcessingRequest: Encodable {
    let action: String
    var run: String? = nil
    var mode: String? = nil
    var stage: String? = nil
    var primary: String? = nil
    var secondary: String? = nil
    var token: String? = nil
    var notify: Bool? = nil
    var job: String? = nil
    var query: String? = nil
}

struct ProcessingReply: Decodable {
    struct Source: Decodable, Identifiable {
        let path: String
        let label: String
        var id: String { path }
    }
    struct Job: Decodable, Identifiable {
        let id: String
        let run: String
        let status: String
        let progress: Int
        let stage: String?
    }
    var runs: [String]?
    var sources: [Source]?
    var twoSources: Bool?
    var token: String?
    var reason: String?
    var stages: [String]?
    var jobs: [Job]?
    var log: String?
}

struct ProcessingWorkspace: View {
    let workspace: URL?
    let send: (ProcessingRequest) async throws -> ProcessingReply
    @State private var runs: [String] = []
    @State private var inputs = ProcessingReply()
    @State private var plan = ProcessingReply()
    @State private var jobs: [ProcessingReply.Job] = []
    @State private var run = ""
    @State private var mode = "recommended"
    @State private var stage = "plotting"
    @State private var primary = ""
    @State private var secondary = ""
    @State private var query = ""
    @State private var job = ""
    @State private var log = ""
    @State private var notify = true
    @State private var confirm = false
    @State private var busy = false
    @State private var status = ""

    var body: some View {
        HSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Execution Plan").font(.title2.weight(.semibold))
                        Spacer()
                        Button { Task { await perform { try await refreshRuns() } } } label: {
                            Label("Refresh Runs", systemImage: "arrow.clockwise")
                        }.labelStyle(.iconOnly).help("Refresh runs")
                    }
                    Picker("Run", selection: $run) {
                        Text("Choose a run").tag("")
                        ForEach(runs, id: \.self) { Text($0).tag($0) }
                    }
                    Picker("Execution", selection: $mode) {
                        Text("Recommended rerun").tag("recommended")
                        Text("Selected stage + downstream").tag("downstream")
                        Text("Selected stage only").tag("selected")
                    }
                    if mode != "recommended" {
                        Picker("Stage", selection: $stage) {
                            ForEach(["data_import", "df_transform", "data_analysis", "plotting", "reporting"], id: \.self) {
                                Text($0.replacingOccurrences(of: "_", with: " ")).tag($0)
                            }
                        }
                    }
                    sourcePicker("Primary workbook", selection: $primary)
                    if inputs.twoSources == true { sourcePicker("Secondary workbook", selection: $secondary) }
                    Toggle("Notify when a long job finishes", isOn: $notify)
                    Button("Review Plan") {
                        Task { await perform { plan = try await send(request("plan")) } }
                    }.disabled(run.isEmpty)
                    if let stages = plan.stages, !stages.isEmpty {
                        Text(stages.joined(separator: " → ")).font(.caption)
                    }
                    if let reason = plan.reason { Text(reason) }
                    Button("Queue Run…") { confirm = true }
                        .buttonStyle(.borderedProminent).disabled(plan.token == nil)
                }
                .padding(20)
                .disabled(busy || workspace == nil)
                if busy { ProgressView().controlSize(.small) }
                if !status.isEmpty { Text(status).padding(.horizontal) }
            }.frame(minWidth: 320, idealWidth: 375)
            VStack(alignment: .leading, spacing: 0) {
                HubPaneHeader("Attempt History", icon: "clock.arrow.circlepath")
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        TextField("Search attempts", text: $query).onSubmit { Task { await perform { try await refreshJobs() } } }
                        Button { Task { await perform { try await refreshJobs() } } } label: {
                            Label("Refresh Attempts", systemImage: "arrow.clockwise")
                        }.labelStyle(.iconOnly).help("Refresh attempts")
                    }.disabled(busy || workspace == nil)
                    Picker("Attempt", selection: $job) {
                        Text("Choose an attempt").tag("")
                        ForEach(jobs) { attempt in
                            Text("\(attempt.id) · \(attempt.run) · \(attempt.status)").tag(attempt.id)
                        }
                    }
                    if let selected = jobs.first(where: { $0.id == job }) {
                        ProgressView(value: Double(selected.progress), total: 100)
                        Text(selected.stage.map { "\(selected.status) · \($0)" } ?? selected.status)
                        Button("Cancel Job") {
                            Task {
                                await perform {
                                    _ = try await send(ProcessingRequest(action: "cancel", job: job))
                                    try await refreshJobs()
                                }
                            }
                        }.disabled(busy || ["succeeded", "failed", "canceled"].contains(selected.status))
                    }
                    ScrollView {
                        Text(log).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
                }
                .padding(16)
            }.frame(minWidth: 330)
        }
        .task(id: workspace) {
            runs = []
            run = ""
            jobs = []
            job = ""
            log = ""
            guard workspace != nil else { return }
            await perform { try await refreshRuns(); try await refreshJobs() }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) }
                catch { break }
                if !busy && jobs.contains(where: { !["succeeded", "failed", "canceled"].contains($0.status) }) {
                    await perform { try await refreshJobs() }
                }
            }
        }
        .task(id: job) {
            let id = job
            log = ""
            guard !id.isEmpty else { return }
            do {
                let result = try await send(ProcessingRequest(action: "log", job: id))
                if !Task.isCancelled { log = result.log ?? "" }
            } catch {
                if !Task.isCancelled { log = error.localizedDescription }
            }
        }
        .onChange(of: run) { _, id in
            inputs = ProcessingReply()
            primary = ""
            secondary = ""
            plan = ProcessingReply()
            if !id.isEmpty {
                Task {
                    do {
                        let result = try await send(ProcessingRequest(action: "inputs", run: id))
                        if run == id { inputs = result }
                    } catch { if run == id { status = error.localizedDescription } }
                }
            }
        }
        .onChange(of: mode) { _, _ in plan = ProcessingReply() }
        .onChange(of: stage) { _, _ in plan = ProcessingReply() }
        .onChange(of: primary) { _, _ in plan = ProcessingReply() }
        .onChange(of: secondary) { _, _ in plan = ProcessingReply() }
        .confirmationDialog("Queue the reviewed pipeline plan?", isPresented: $confirm) {
            Button("Queue Run") {
                Task {
                    await perform {
                        let result = try await send(request("enqueue"))
                        plan = ProcessingReply()
                        try await refreshJobs()
                        job = result.jobs?.first?.id ?? ""
                        status = "Pipeline queued."
                    }
                }
            }
        }
    }

    private func request(_ action: String) -> ProcessingRequest {
        ProcessingRequest(action: action, run: run, mode: mode, stage: stage,
                          primary: primary.isEmpty ? nil : primary, secondary: secondary.isEmpty ? nil : secondary,
                          token: plan.token, notify: notify)
    }

    private func sourcePicker(_ label: String, selection: Binding<String>) -> some View {
        Picker(label, selection: selection) {
            Text("Use configured or existing input").tag("")
            ForEach(inputs.sources ?? []) { Text($0.label).tag($0.path) }
        }
    }

    private func refreshRuns() async throws {
        runs = try await send(ProcessingRequest(action: "runs")).runs ?? []
        if !runs.contains(run) { run = "" }
    }

    private func refreshJobs() async throws {
        jobs = try await send(ProcessingRequest(action: "jobs", query: query)).jobs ?? []
        if !job.isEmpty { log = try await send(ProcessingRequest(action: "log", job: job)).log ?? "" }
    }

    @MainActor private func perform(_ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        status = ""
        defer { busy = false }
        do { try await work() }
        catch { status = error.localizedDescription }
    }
}
