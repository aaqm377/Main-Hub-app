import SwiftUI

struct ProcessingRequest: Encodable, Equatable {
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
    var status: String? = nil
}

struct ProcessingReply: Decodable {
    struct Source: Decodable, Identifiable {
        let path: String
        let label: String
        var id: String { path }
    }
    struct Stage: Decodable, Identifiable {
        let id: String
        let label: String
        let state: String
        let ready: Bool
        let detail: String
        let completedAt: String?
    }
    struct Job: Decodable, Identifiable {
        let id: String
        let run: String
        let status: String
        let progress: Int
        let stage: String?
        let completedAt: String?
        let error: String?

        var finished: Bool { ["succeeded", "failed", "canceled"].contains(status) }
    }

    var flowCount: Int?
    var sources: [Source]?
    var twoSources: Bool?
    var primary: String?
    var secondary: String?
    var token: String?
    var reason: String?
    var stages: [String]?
    var readiness: [Stage]?
    var jobs: [Job]?
    var log: String?
}

struct ProcessingWorkspace: View {
    let workspace: URL?
    let run: String
    let configured: Bool
    let send: (ProcessingRequest) async throws -> ProcessingReply
    let onOutputChanged: () -> Void

    @State private var inputs = ProcessingReply()
    @State private var plan = ProcessingReply()
    @State private var jobs: [ProcessingReply.Job] = []
    @State private var mode = "recommended"
    @State private var stage = "plotting"
    @State private var primary = ""
    @State private var secondary = ""
    @State private var query = ""
    @State private var statusFilter = "all"
    @State private var job = ""
    @State private var log = ""
    @State private var notify = true
    @State private var confirm = false
    @State private var busy = false
    @State private var status = ""
    @State private var attemptError = ""
    @State private var optionsExpanded = false
    @State private var historyExpanded = false
    @State private var logExpanded = false
    @State private var loadedRun = ""
    @State private var inputRefresh = 0

    private let stages = [
        ("data_import", "Import"), ("df_transform", "Transform"), ("data_analysis", "Analysis"),
        ("plotting", "Plotting"), ("reporting", "Reporting")
    ]
    private var selectedJob: ProcessingReply.Job? { jobs.first { $0.id == job } }
    private var planRequest: ProcessingRequest { request("plan") }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if run.isEmpty {
                    Text("Select an experiment to plan processing.").foregroundStyle(.secondary)
                } else if !configured {
                    Text("A master configuration is required to process the selected run.")
                        .foregroundStyle(.secondary)
                } else {
                    execution
                }
                Divider()
                attemptHistory
                if busy { ProgressView().controlSize(.small) }
                if !status.isEmpty { Text(status).textSelection(.enabled) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .task(id: ProcessingRequest(action: "inputs", run: configured ? run : nil, job: String(inputRefresh))) {
            let currentRun = run
            loadedRun = ""
            plan = ProcessingReply()
            inputs = ProcessingReply()
            primary = ""
            secondary = ""
            status = ""
            guard configured, !currentRun.isEmpty else { return }
            do {
                let result = try await send(ProcessingRequest(action: "inputs", run: currentRun))
                guard !Task.isCancelled else { return }
                inputs = result
                primary = result.primary ?? ""
                secondary = result.secondary ?? ""
                loadedRun = currentRun
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
        .task(id: loadedRun == run && configured ? planRequest : nil) {
            plan = ProcessingReply()
            guard !run.isEmpty, loadedRun == run, configured else { return }
            do {
                let result = try await send(planRequest)
                if !Task.isCancelled { plan = result }
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
        .task(id: historyRequest) {
            while !Task.isCancelled {
                do {
                    try await refreshJobs()
                    try await Task.sleep(for: .seconds(3))
                } catch {
                    if !Task.isCancelled {
                        attemptError = error.localizedDescription
                        do { try await Task.sleep(for: .seconds(8)) } catch { break }
                    }
                }
            }
        }
        .task(id: logExpanded ? job : "") {
            let id = job
            log = ""
            guard logExpanded, !id.isEmpty else { return }
            do {
                let result = try await send(ProcessingRequest(action: "log", job: id))
                if !Task.isCancelled { log = result.log ?? "" }
            } catch {
                if !Task.isCancelled { log = error.localizedDescription }
            }
        }
        .confirmationDialog("Queue the reviewed pipeline plan?", isPresented: $confirm) {
            Button("Queue Run") {
                let submission = request("enqueue")
                Task {
                    await perform {
                        let result = try await send(submission)
                        plan.token = nil
                        if statusFilter != "all" { statusFilter = "all" }
                        if !query.isEmpty { query = "" }
                        job = result.jobs?.first?.id ?? ""
                        try await refreshJobs()
                        status = "Pipeline queued."
                    }
                }
            }
        } message: {
            Text(inputs.flowCount != nil ? "Import uses all flow files under raw_data." : "If Import runs, selected Drive workbooks can replace files with the same names in raw_data.")
        }
    }

    private var execution: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Execution plan").font(.headline)
            if let planned = plan.stages, !planned.isEmpty {
                Text(planned.map { key in stages.first { $0.0 == key }?.1 ?? key }.joined(separator: " → "))
                    .font(.callout.weight(.medium))
            }
            if let reason = plan.reason { Text(reason).font(.callout).foregroundStyle(.secondary) }
            if let count = inputs.flowCount {
                Text("Flow · \(count) acquisitions in raw_data")
                Text("Import reads all .fcs and .facs files, including subfolders.").font(.callout)
            } else {
                sourcePicker("Primary source · OD/reference or snapshot", selection: $primary)
            }
            if inputs.twoSources == true {
                sourcePicker("Secondary source · wavelength or time series", selection: $secondary)
            }
            DisclosureGroup("Execution options and stage readiness", isExpanded: $optionsExpanded) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Execution", selection: $mode) {
                        Text("Recommended rerun").tag("recommended")
                        Text("Selected stage + downstream").tag("downstream")
                        Text("Selected stage only").tag("selected")
                    }
                    if mode != "recommended" {
                        Picker("Stage", selection: $stage) {
                            ForEach(stages, id: \.0) { Text($0.1).tag($0.0) }
                        }
                    }
                    ForEach(plan.readiness ?? inputs.readiness ?? []) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.label + " · " + entry.state).font(.callout.weight(.medium))
                            Text(entry.detail).font(.caption).foregroundStyle(.secondary)
                            if let date = entry.completedAt {
                                Text("Last successful run " + date).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityValue(entry.ready ? "Ready" : "Pending")
                    }
                }.padding(.top, 8)
            }
            Toggle("Notify when a long job finishes", isOn: $notify)
            HStack {
                Button("Queue Run…") { confirm = true }
                    .buttonStyle(.borderedProminent).disabled(plan.token == nil)
                Button("Refresh execution plan") { inputRefresh += 1 }
            }
        }.disabled(busy || workspace == nil)
    }

    private var attemptHistory: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Attempt History").font(.headline)
            if let selected = selectedJob {
                Text(selected.id + " · " + selected.status)
                    .font(.callout.weight(.medium)).textSelection(.enabled)
                if let stage = selected.stage { Text(stage).font(.caption) }
                if let error = selected.error { Text(error).font(.callout).textSelection(.enabled) }
                ProgressView(value: Double(selected.progress), total: 100)
                if !selected.finished {
                    Button("Cancel Job") {
                        Task {
                            await perform {
                                _ = try await send(ProcessingRequest(action: "cancel", job: selected.id))
                                try await refreshJobs()
                            }
                        }
                    }.disabled(busy || selected.status == "cancelling")
                }
            }
            if let active = jobs.first(where: { $0.run == run && !$0.finished && $0.id != job }) {
                Button("View active attempt · " + active.id) { job = active.id }
            }
            DisclosureGroup("Filter and browse attempts", isExpanded: $historyExpanded) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Search attempts", text: $query).textFieldStyle(.roundedBorder)
                    Picker("Status", selection: $statusFilter) {
                        Text("All statuses").tag("all")
                        ForEach(["queued", "starting", "running", "cancelling", "succeeded", "failed", "canceled"], id: \.self) {
                            Text($0.capitalized).tag($0)
                        }
                    }
                    Picker("Attempt", selection: $job) {
                        Text("Choose an attempt").tag("")
                        ForEach(jobs) { attempt in
                            Text("\(attempt.id) · \(attempt.run) · \(attempt.status)").tag(attempt.id)
                        }
                    }
                    if !attemptError.isEmpty { Text(attemptError).font(.caption).textSelection(.enabled) }
                }.padding(.top, 8)
            }
            if selectedJob != nil {
                DisclosureGroup("Attempt log", isExpanded: $logExpanded) {
                    ScrollView {
                        Text(log).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    }
                    .frame(minHeight: 130, maxHeight: 250)
                    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
                }
            }
        }
    }

    private var historyRequest: ProcessingRequest { ProcessingRequest(action: "jobs", query: query, status: statusFilter) }

    private func request(_ action: String) -> ProcessingRequest {
        ProcessingRequest(action: action, run: run, mode: mode, stage: stage,
                          primary: primary.isEmpty ? nil : primary, secondary: secondary.isEmpty ? nil : secondary,
                          token: action == "enqueue" ? plan.token : nil, notify: action == "enqueue" ? notify : nil)
    }

    private func sourcePicker(_ label: String, selection: Binding<String>) -> some View {
        Picker(label, selection: selection) {
            Text("Use configured or existing input").tag("")
            ForEach(inputs.sources ?? []) { Text($0.label).tag($0.path) }
        }.disabled(inputs.sources?.isEmpty != false)
    }

    private func refreshJobs() async throws {
        let filters = historyRequest
        let updated = try await send(filters).jobs ?? []
        guard !Task.isCancelled, filters == historyRequest else { return }
        let previouslyActive = Set(jobs.filter { !$0.finished }.map(\.id))
        if updated.contains(where: { previouslyActive.contains($0.id) && $0.finished && $0.run == run }) {
            inputRefresh += 1
            onOutputChanged()
        }
        jobs = updated
        attemptError = ""
        if !job.isEmpty && !jobs.contains(where: { $0.id == job }) { job = "" }
        if logExpanded, let selected = selectedJob, !selected.finished || previouslyActive.contains(selected.id) {
            let latest = try await send(ProcessingRequest(action: "log", job: selected.id))
            if !Task.isCancelled, job == selected.id { log = latest.log ?? "" }
        }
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
