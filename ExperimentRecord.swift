import AppKit
import SwiftUI

struct ExperimentRecordRequest: Encodable {
    let action: String
    let run: String
    var revision: String?
    var section: String?
    var existingIDs: [String]?
    var changes: ExperimentRecordChanges?
    var token: String?
    var confirmed: Bool?
    var source: String?
    var caption: String?
    var conditionID: String?
    var strainSetup: SetupRequest?
}

struct ExperimentRecordChanges: Encodable, Equatable {
    var texts: [String: String] = [:]
    var entries: [String: [ExperimentRecordEntry]] = [:]

    var isEmpty: Bool { texts.isEmpty && entries.isEmpty }
}

struct ExperimentRecordEntry: Codable, Equatable {
    struct Field: Codable, Equatable {
        let name: String
        var value: String
    }

    struct Evidence: Codable, Equatable {
        var details: String
        var figureIDs: [String]
    }

    var id: String
    var title: String
    var notes: String
    var fields: [Field]
    var evidence: Evidence?
}

struct ExperimentRecordDocument: Decodable {
    struct Narrative: Decodable, Identifiable {
        let name: String
        let text: String
        var id: String { name }
    }

    struct Section: Decodable, Identifiable {
        let name: String
        let entries: [ExperimentRecordEntry]
        var id: String { name }
    }

    struct Figure: Decodable, Identifiable {
        let id: String
        let caption: String
        let path: String
        let supports: [String]
    }

    struct Source: Decodable, Identifiable {
        let id: String
        let title: String
        let kind: String
        let path: String
    }

    let canonicalPath: String
    let canonicalRun: String
    let isMirror: Bool
    let revision: String
    let narrative: [Narrative]
    let sections: [Section]
    let figures: [Figure]
    let sources: [Source]
    let sourceError: String?
    let warnings: [String]
}

struct ExperimentRecordReview: Decodable, Identifiable {
    let changed: Bool
    let token: String?
    let diff: String
    let issues: [String]
    var id: String { token ?? diff }
}

struct ExperimentRecordReply: Decodable {
    let document: ExperimentRecordDocument?
    let entry: ExperimentRecordEntry?
    let review: ExperimentRecordReview?
    let message: String?
    let html: String?
    let strainAssociations: RecordStrainAssociations?
    let conditions: RunConditions?
    let strainSetup: SetupReply?
}

private enum RecordPage: String, CaseIterable {
    case narrative = "Narrative"
    case entries = "Research entries"
    case evidence = "Curated evidence"
    case conditions = "Conditions"
}

struct ExperimentRecordWorkspace: View {
    let run: String
    let active: Bool
    let send: (ExperimentRecordRequest) async throws -> ExperimentRecordReply
    var focus: ExperimentRecordFocus? = nil
    var onSaved: () -> Void = {}
    var onDirtyChanged: (Bool) -> Void = { _ in }
    var conditionTarget: RunConditionTarget? = nil
    var openLibraryRecord: ((String) -> Void)? = nil

    @State private var document: ExperimentRecordDocument?
    @State private var texts: [String: String] = [:]
    @State private var entries: [String: [ExperimentRecordEntry]] = [:]
    @State private var page = RecordPage.narrative
    @State private var narrativeSection = ""
    @State private var entrySection = ""
    @State private var entryIndex = 0
    @State private var sourceID = ""
    @State private var caption = ""
    @State private var review: ExperimentRecordReview?
    @State private var confirmReload = false
    @State private var confirmCurate = false
    @State private var busy = false
    @State private var error = ""
    @State private var message = ""
    @State private var previewHTML: String?
    @State private var previewError: String?
    @State private var conditionsRefresh = 0

    private struct MarkdownDraft: Equatable {
        let revision: String
        let changes: ExperimentRecordChanges
    }

    private var markdownDraft: MarkdownDraft? {
        guard active, page != .conditions, let document else { return nil }
        return MarkdownDraft(revision: document.revision, changes: changes)
    }

    private var previewSection: String {
        switch page {
        case .narrative: narrativeSection
        case .entries: entrySection
        case .evidence: "Curated evidence"
        case .conditions: ""
        }
    }

    private var changes: ExperimentRecordChanges {
        guard let document else { return ExperimentRecordChanges() }
        var changes = ExperimentRecordChanges()
        for section in document.narrative where texts[section.name] != section.text {
            changes.texts[section.name] = texts[section.name]
        }
        for section in document.sections where entries[section.name] != section.entries {
            changes.entries[section.name] = entries[section.name]
        }
        return changes
    }

    var body: some View {
        VStack(spacing: 0) {
            if run.isEmpty {
                ContentUnavailableView("Select an experiment", systemImage: "doc.text",
                                       description: Text("Choose a run to open its experiment record."))
            } else {
                if document != nil || openLibraryRecord != nil {
                    header(document)
                    Divider()
                }
                if page == .conditions, let openLibraryRecord {
                    RunConditionTable(run: run, target: conditionTarget, refresh: conditionsRefresh,
                                      send: send, openLibraryRecord: openLibraryRecord)
                } else if let document {
                    recordEditor(document)
                } else if busy {
                    ProgressView("Loading experiment record…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("Experiment record unavailable", systemImage: "doc.text")
                    } description: {
                        if !error.isEmpty { Text(error).textSelection(.enabled) }
                    } actions: {
                        Button("Reload Record") { load() }
                    }
                }
            }
        }
        .task(id: active) {
            if active && !run.isEmpty && changes.isEmpty {
                await perform { installReply(try await send(request("load"))) }
            }
        }
        .onChange(of: changes.isEmpty, initial: true) { _, clean in onDirtyChanged(!clean) }
        .onChange(of: conditionTarget, initial: true) { _, target in
            if target?.run == run && openLibraryRecord != nil { page = .conditions }
        }
        .task(id: markdownDraft) {
            if let draft = markdownDraft { await updateMarkdownPreview(draft) }
        }
        .sheet(item: $review) { report in
            ExperimentRecordReviewSheet(report: report, busy: busy, error: error) {
                save(token: report.token)
            }
        }
    }

    private func recordEditor(_ document: ExperimentRecordDocument) -> some View {
        VStack(spacing: 0) {
            HSplitView {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch page {
                        case .narrative: narrativeEditor(document)
                        case .entries: entryEditor(document)
                        case .evidence: evidenceEditor(document)
                        case .conditions: EmptyView()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                    .disabled(busy)
                }
                .frame(minWidth: 310, idealWidth: 410)
                previewPane.frame(minWidth: 330, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            saveBar(document)
        }
    }

    private var previewPane: some View {
        VStack(spacing: 0) {
            HubPaneHeader("Live Record Preview", icon: "doc.richtext")
            Divider()
            if let previewError {
                Text(previewError).font(.caption).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            if let previewHTML {
                MarkdownPreview(html: previewHTML, section: previewSection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if previewError == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
    }

    private func updateMarkdownPreview(_ draft: MarkdownDraft) async {
        do {
            try await Task.sleep(for: .milliseconds(250))
            try Task.checkCancellation()
            let input = ExperimentRecordRequest(action: "markdown_preview", run: run,
                                                revision: draft.revision, changes: draft.changes)
            let result = try await send(input)
            guard !Task.isCancelled else { return }
            previewHTML = result.html
            previewError = nil
        } catch {
            if !Task.isCancelled { previewError = error.localizedDescription }
        }
    }

    private func header(_ document: ExperimentRecordDocument?) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Experiment Record").font(.headline).accessibilityAddTraits(.isHeader)
                    Text(page == .conditions ? run : recordLabel(document))
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if page == .conditions {
                    Button("Refresh Conditions") { conditionsRefresh += 1 }
                } else {
                    if let document {
                        Button("Open Markdown") { NSWorkspace.shared.open(URL(fileURLWithPath: document.canonicalPath)) }
                    }
                    Button("Reload Record") {
                        if changes.isEmpty { load() } else { confirmReload = true }
                    }.disabled(busy)
                    .confirmationDialog("Discard unsaved record changes and reload?", isPresented: $confirmReload) {
                        Button("Reload Record", role: .destructive) { load() }
                    }
                }
            }
            Picker("Record section", selection: $page) {
                ForEach(RecordPage.allCases.filter { $0 != .conditions || openLibraryRecord != nil }, id: \.self) {
                    Text($0.rawValue).tag($0)
                }
            }.pickerStyle(.segmented).labelsHidden()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func recordLabel(_ document: ExperimentRecordDocument?) -> String {
        guard let document else { return run }
        return document.isMirror ? "Editing canonical record for " + document.canonicalRun : document.canonicalRun
    }

    private func narrativeEditor(_ document: ExperimentRecordDocument) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Narrative section", selection: $narrativeSection) {
                ForEach(document.narrative) { Text($0.name).tag($0.name) }
            }
            if case let .gap(gap) = focus, gap.section == narrativeSection {
                if !gap.guidance.isEmpty { Text(gap.guidance).font(.callout).foregroundStyle(.secondary) }
                if narrativeSection == "Success criteria" && !gap.fields.isEmpty {
                    ForEach(gap.fields, id: \.self) { field in
                        labeledField(field, text: criteriaBinding(field), highlighted: true)
                    }
                    .textFieldStyle(.roundedBorder)
                    DisclosureGroup("Edit Markdown") { narrativeTextEditor }
                } else {
                    narrativeTextEditor
                }
            } else {
                narrativeTextEditor
            }
        }
    }

    private var narrativeTextEditor: some View {
        TextEditor(text: Binding(get: { texts[narrativeSection, default: ""] },
                                 set: { texts[narrativeSection] = $0 }))
            .id(narrativeSection)
            .font(.system(.body, design: .monospaced))
            .frame(height: 235)
            .frame(maxWidth: .infinity)
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary).allowsHitTesting(false) }
            .accessibilityLabel("Narrative Markdown")
    }

    private func criteriaBinding(_ field: String) -> Binding<String> {
        let section = "Success criteria"
        let prefix = "- **\(field):**"
        func lineIndex(_ lines: [String]) -> Int? {
            lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix(prefix) }
        }
        return Binding(
            get: {
                let lines = texts[section, default: ""].components(separatedBy: "\n")
                guard let index = lineIndex(lines) else { return "" }
                let value = lines[index].trimmingCharacters(in: .whitespaces).dropFirst(prefix.count)
                    .trimmingCharacters(in: .whitespaces)
                return value == "_Not recorded._" ? "" : value
            },
            set: { value in
                let text = texts[section, default: ""]
                var lines = text.components(separatedBy: "\n")
                let updated = prefix + " " + value
                if let index = lineIndex(lines) {
                    lines[index] = updated
                    texts[section] = lines.joined(separator: "\n")
                } else if ["", "_Not recorded._"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    texts[section] = updated
                } else {
                    let separator = lines.last?.hasPrefix("- **") == true ? "\n" : "\n\n"
                    texts[section] = text + separator + updated
                }
            }
        )
    }

    private func entryEditor(_ document: ExperimentRecordDocument) -> some View {
        let section = entrySection
        let currentEntries = entries[section, default: []]
        return VStack(alignment: .leading, spacing: 10) {
            Picker("Structured section", selection: Binding(
                get: { entrySection }, set: { entrySection = $0; entryIndex = 0 }
            )) {
                ForEach(document.sections) { Text($0.name).tag($0.name) }
            }
            if case let .gap(gap) = focus, gap.section == section, !gap.guidance.isEmpty {
                Text(gap.guidance).font(.callout).foregroundStyle(.secondary)
            }
            if !currentEntries.isEmpty {
                Picker("Entry", selection: $entryIndex) {
                    ForEach(currentEntries.indices, id: \.self) { index in
                        let entry = currentEntries[index]
                        Text(entry.id + " — " + entry.title).lineLimit(1).tag(index)
                    }
                }
            }
            HStack {
                Button("Add Entry") { addEntry(in: section) }.disabled(section.isEmpty)
                Button("Remove Entry", role: .destructive) {
                    entries[section]?.remove(at: entryIndex)
                    entryIndex = min(entryIndex, max(0, currentEntries.count - 2))
                }.disabled(!currentEntries.indices.contains(entryIndex))
            }
            if currentEntries.indices.contains(entryIndex) {
                let index = entryIndex
                let entry = currentEntries[index]
                entryFields(entry, section: section, index: index, figures: document.figures)
                    .id(EntrySelection(section: section, index: index))
            } else {
                Text("Add an entry to this section.").foregroundStyle(.secondary)
            }
        }
    }

    private struct EntrySelection: Hashable {
        let section: String
        let index: Int
    }

    private func entryFields(_ entry: ExperimentRecordEntry, section: String, index: Int,
                             figures: [ExperimentRecordDocument.Figure]) -> some View {
        let missing = missingFields(section: section, entry: entry.id)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 12) {
                labeledField("ID", text: entryBinding(section, index, fallback: entry.id, \.id))
                    .frame(width: 95)
                labeledField("Title", text: entryBinding(section, index, fallback: entry.title, \.title),
                             highlighted: missing.contains("Title"))
            }
            ForEach(entry.fields.indices, id: \.self) { fieldIndex in
                let field = entry.fields[fieldIndex]
                if field.name == "Evidence", let evidence = entry.evidence {
                    conclusionEvidence(evidence, section: section, index: index, figures: figures,
                                       highlighted: missing.contains("Evidence"))
                } else {
                    labeledField(field.name, text: Binding(
                        get: { entries[section]?[safe: index]?.fields[safe: fieldIndex]?.value ?? field.value },
                        set: { value in
                            guard let current = entries[section]?[safe: index],
                                  current.fields.indices.contains(fieldIndex) else { return }
                            entries[section]?[index].fields[fieldIndex].value = value
                        }), highlighted: missing.contains(field.name))
                }
            }
            Text("Optional notes").font(.callout)
            TextEditor(text: entryBinding(section, index, fallback: entry.notes, \.notes))
                .frame(height: 110)
                .frame(maxWidth: .infinity)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary).allowsHitTesting(false) }
                .accessibilityLabel("Optional notes")
        }
        .textFieldStyle(.roundedBorder)
    }

    private func missingFields(section: String, entry: String) -> [String] {
        guard case let .gap(gap) = focus, gap.section == section,
              gap.entryID == nil || gap.entryID == entry else { return [] }
        return gap.fields
    }

    private func labeledField(_ label: String, text: Binding<String>, highlighted: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout).foregroundStyle(highlighted ? Color.orange : Color.primary)
                .accessibilityHidden(true)
            TextField("", text: text).accessibilityLabel(label)
        }
    }

    private func entryBinding<Value>(_ section: String, _ index: Int, fallback: Value,
                                     _ field: WritableKeyPath<ExperimentRecordEntry, Value>) -> Binding<Value> {
        Binding(
            get: { entries[section]?[safe: index]?[keyPath: field] ?? fallback },
            set: { value in
                if entries[section]?.indices.contains(index) == true {
                    entries[section]?[index][keyPath: field] = value
                }
            }
        )
    }

    private func conclusionEvidence(_ evidence: ExperimentRecordEntry.Evidence, section: String, index: Int,
                                    figures: [ExperimentRecordDocument.Figure], highlighted: Bool) -> some View {
        let link = entryBinding(section, index, fallback: Optional(evidence), \.evidence)
        return VStack(alignment: .leading, spacing: 8) {
            labeledField("Evidence details", text: Binding(
                get: { link.wrappedValue?.details ?? "" },
                set: { link.wrappedValue?.details = $0 }), highlighted: highlighted)
            if !figures.isEmpty {
                DisclosureGroup("Evidence figures for this conclusion") {
                    ForEach(figures) { figure in
                        Toggle(figure.id + " — " + figure.caption, isOn: Binding(
                            get: { link.wrappedValue?.figureIDs.contains(figure.id) ?? false },
                            set: { selected in
                                guard var value = link.wrappedValue else { return }
                                if selected {
                                    if !value.figureIDs.contains(figure.id) { value.figureIDs.append(figure.id) }
                                } else {
                                    value.figureIDs.removeAll { $0 == figure.id }
                                }
                                link.wrappedValue = value
                            }))
                    }
                    .padding(.top, 3)
                }
            } else {
                Text("Curate a figure to cite it here.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func evidenceEditor(_ document: ExperimentRecordDocument) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create a curated figure").font(.headline)
            if let error = document.sourceError {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            } else if document.sources.isEmpty {
                Text("Downloaded SVGs, saved plot iterations, and exported fit SVGs appear here.")
                    .foregroundStyle(.secondary)
            } else {
                EvidenceSourcePicker(sources: document.sources, selection: $sourceID)
                    .onChange(of: sourceID) { _, value in
                        caption = document.sources.first { $0.id == value }?.title ?? ""
                    }
                labeledField("Figure caption", text: $caption)
                    .textFieldStyle(.roundedBorder).disabled(sourceID.isEmpty)
                Button("Create Curated Figure…") { confirmCurate = true }
                    .disabled(sourceID.isEmpty || caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .confirmationDialog("Create a curated figure snapshot?", isPresented: $confirmCurate) {
                        Button("Create Curated Figure") { curate() }
                    }
            }
            if !document.figures.isEmpty {
                Divider()
                Text("Curated figures").font(.headline)
                ForEach(document.figures) { figure in
                    HStack(alignment: .top, spacing: 10) {
                        Text(figure.id).font(.callout.monospaced().bold())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(figure.caption).fixedSize(horizontal: false, vertical: true)
                            if !figure.supports.isEmpty {
                                Text("Supports " + figure.supports.joined(separator: ", "))
                                    .foregroundStyle(.secondary).font(.caption)
                            }
                        }
                        Spacer(minLength: 8)
                        Button("Open SVG") { NSWorkspace.shared.open(URL(fileURLWithPath: figure.path)) }
                            .accessibilityLabel("Open " + figure.id + " SVG")
                    }
                }
            }
        }
    }

    private func saveBar(_ document: ExperimentRecordDocument) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            HStack {
                if !document.warnings.isEmpty {
                    Button("Record Warnings (\(document.warnings.count))", action: showWarnings)
                }
                Text(changes.isEmpty ? "No unsaved record changes" : "Unsaved record changes")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Review Changes…") { reviewChanges() }
                    .buttonStyle(.borderedProminent).disabled(changes.isEmpty || busy)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(.bar)
    }

    private func showWarnings() {
        guard let document else { return }
        review = ExperimentRecordReview(changed: false, token: nil, diff: "", issues: document.warnings)
    }

    private func request(_ action: String) -> ExperimentRecordRequest {
        ExperimentRecordRequest(action: action, run: run, revision: document?.revision)
    }

    private func load() {
        Task { await perform { installReply(try await send(request("load"))) } }
    }

    private func addEntry(in section: String) {
        Task {
            await perform {
                var input = request("new_entry")
                input.section = section
                input.existingIDs = entries.values.flatMap { $0.map(\.id) }
                if let entry = try await send(input).entry {
                    entries[section, default: []].append(entry)
                    entryIndex = (entries[section]?.count ?? 1) - 1
                }
            }
        }
    }

    private func reviewChanges() {
        Task {
            await perform {
                var input = request("review")
                input.changes = changes
                guard let result = try await send(input).review else { return }
                if result.changed || !result.issues.isEmpty { review = result }
                else { message = "No changes to save." }
            }
        }
    }

    private func save(token: String?) {
        Task {
            await perform {
                var input = request("save")
                input.token = token
                input.confirmed = true
                installReply(try await send(input))
                onSaved()
                review = nil
            }
        }
    }

    private func curate() {
        Task {
            await perform {
                let pending = changes
                var input = request("curate")
                input.source = sourceID
                input.caption = caption
                installReply(try await send(input), keeping: pending)
                onSaved()
            }
        }
    }

    @MainActor private func installReply(_ reply: ExperimentRecordReply,
                                         keeping pending: ExperimentRecordChanges = ExperimentRecordChanges()) {
        guard let newDocument = reply.document else { return }
        let isFirstLoad = document == nil
        document = newDocument
        texts = newDocument.narrative.reduce(into: [:]) { $0[$1.name] = pending.texts[$1.name] ?? $1.text }
        entries = newDocument.sections.reduce(into: [:]) { $0[$1.name] = pending.entries[$1.name] ?? $1.entries }
        if texts[narrativeSection] == nil { narrativeSection = newDocument.narrative.first?.name ?? "" }
        if entries[entrySection] == nil { entrySection = newDocument.sections.first?.name ?? "" }
        entryIndex = min(entryIndex, max(0, (entries[entrySection]?.count ?? 0) - 1))
        if isFirstLoad { applyInitialFocus() }
        sourceID = ""
        caption = ""
        message = reply.message ?? ""
    }

    private func applyInitialFocus() {
        switch focus {
        case let .gap(gap) where gap.kind == "entry":
            page = .entries
            entrySection = gap.section
            entryIndex = entries[gap.section]?.firstIndex(where: { $0.id == gap.entryID }) ?? 0
        case let .gap(gap):
            page = .narrative
            narrativeSection = gap.section
        case .figures:
            page = .evidence
        case nil:
            break
        }
    }

    @MainActor private func perform(_ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        error = ""
        message = ""
        defer { busy = false }
        do { try await work() }
        catch { self.error = error.localizedDescription }
    }
}

private struct ExperimentRecordReviewSheet: View {
    let report: ExperimentRecordReview
    let busy: Bool
    let error: String
    let save: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(report.changed ? "Review Markdown Changes" : "Record Warnings")
                .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(report.issues.enumerated()), id: \.offset) { _, issue in
                        Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    if !report.diff.isEmpty {
                        Text(report.diff).font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("experiment-record-diff")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if report.token != nil {
                Toggle("I reviewed the Markdown diff", isOn: $confirmed)
            }
            HStack {
                Spacer()
                Button(report.token == nil ? "Close" : "Cancel") { dismiss() }.disabled(busy)
                if report.token != nil {
                    Button("Save Experiment Record", action: save)
                        .buttonStyle(.borderedProminent).disabled(!confirmed || busy)
                }
            }
        }.padding(20).frame(minWidth: 610, minHeight: 390)
    }
}

private struct EvidenceSourcePicker: View {
    let sources: [ExperimentRecordDocument.Source]
    @Binding var selection: String
    @State private var expanded = false
    @State private var query = ""

    var body: some View {
        let selected = sources.first { $0.id == selection }
        VStack(alignment: .leading, spacing: 5) {
            Text("Evidence source").font(.callout)
            Button { expanded = true } label: {
                HStack {
                    Text(selected.map { $0.kind + " · " + $0.title } ?? "Choose a source")
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.down")
                }
            }
            .accessibilityLabel("Evidence source")
            .accessibilityValue(selected?.title ?? "Choose a source")
            .help(selected?.path ?? "Choose an existing SVG")
            .popover(isPresented: $expanded, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Search evidence sources", text: $query).textFieldStyle(.roundedBorder)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(filtered) { source in
                                Button {
                                    selection = source.id
                                    expanded = false
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(source.title).fontWeight(.medium).lineLimit(1)
                                        Text(source.kind + " · " + source.path).font(.caption)
                                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(5).contentShape(.rect)
                                }.buttonStyle(.plain).help(source.path)
                            }
                            if filtered.isEmpty { Text("No matching sources").foregroundStyle(.secondary) }
                        }
                    }
                }.padding(12).frame(width: 430, height: 280)
            }
        }
    }

    private var filtered: [ExperimentRecordDocument.Source] {
        sources.filter { query.isEmpty || ($0.kind + " " + $0.title + " " + $0.path).localizedCaseInsensitiveContains(query) }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
