import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct LibraryRequest: Encodable {
    let action: String
    var id: String?
    var path: String?
    var token: String?
    var kind: String?
    var fields: [String: String]?
    var revision: Int?
    var relation: String?
    var relatedID: String?
    var includeSheet: Bool?
}

struct LibraryReply: Decodable {
    let items: [LibraryItem]?
    let schemas: [LibrarySchema]?
    let revision: Int?
    let detail: LibraryDetail?
    let importReview: LibraryImportReview?
    let lastImport: LibraryImport?
    let suggestedWorkbook: String?
    let mapWarning: String?
    let export: LibraryExport?
    let selectedID: String?
    let message: String?
}

struct LibraryItem: Decodable, Identifiable {
    let id: String
    let code: String
    let kind: String
    let title: String
    let search: String
    let issueCount: Int
    let hasDiagram: Bool

    func matches(_ query: String) -> Bool {
        let haystack = [code, title, search].joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
    }
}

struct LibrarySchema: Decodable, Identifiable {
    let id: String
    let label: String
    let fields: [String]
    let idField: String
}

struct LibraryImport: Decodable {
    let name: String
    let records: Int
}

struct LibraryImportReview: Decodable {
    let token: String
    let filename: String
    let newRecords: Int
    let updatedRecords: Int
    let keptLocalEdits: Int
    let unchanged: Int
    let notices: [String]
}

struct LibraryExport: Decodable {
    let csv: String
    let tsv: String
    let sheet: String
    let filename: String
    let rowCount: Int
}

struct LibraryDetail: Decodable, Identifiable {
    struct Field: Decodable, Identifiable {
        let id: String
        let value: String
    }

    struct Issue: Decodable, Identifiable {
        let field: String
        let reference: String
        let reason: String
        var id: String { field + "\u{1F}" + reference }
    }

    struct Relation: Decodable, Identifiable {
        let id: String
        let label: String
        let field: String
        let allowed: [String]
    }

    struct Link: Decodable, Identifiable {
        let id: String
        let source: String
        let target: String
        let sourceTitle: String
        let targetTitle: String
        let label: String
        let field: String
        let origin: String
    }

    struct Tier: Decodable, Identifiable {
        let depth: Int
        let links: [Link]
        var id: Int { depth }
    }

    let id: String
    let code: String
    let kind: String
    let title: String
    let fields: [Field]
    let origin: String
    let sheet: String?
    let row: Int?
    let issues: [Issue]
    let diagram: CatalogItem?
    let relations: [Relation]
    let upstream: [Tier]
    let downstream: [Tier]
    let related: [Link]
    let revision: Int
    let editable: Bool
}

struct LibraryWorkspace: View {
    let send: (LibraryRequest) async throws -> LibraryReply

    @State private var catalog: LibraryReply?
    @State private var detail: LibraryDetail?
    @State private var selection: String?
    @State private var query = ""
    @State private var category = ""
    @State private var unresolvedOnly = false
    @State private var mode = Page.details
    @State private var modal: Modal?
    @State private var notice = ""
    @State private var error = ""
    @State private var detailError = ""
    @State private var busy = false

    private enum Page: String {
        case details = "Details", roadmap = "Roadmap", svg = "SVG"
    }

    private enum Modal: Identifiable {
        case create, edit(LibraryDetail), link(LibraryDetail), importWorkbook(LibraryImportReview)

        var id: String {
            switch self {
            case .create: "new"
            case .edit(let detail): "edit:" + detail.id
            case .link(let detail): "link:" + detail.id
            case .importWorkbook(let review): review.token
            }
        }
    }

    private struct SelectionKey: Equatable {
        let id: String?
        let revision: Int?
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HSplitView {
                inventory.frame(minWidth: 225, idealWidth: 280, maxWidth: 355)
                if let detail, detail.id == selection, detail.revision == catalog?.revision {
                    detailPane(detail)
                        .frame(minWidth: 410, maxWidth: .infinity, maxHeight: .infinity)
                } else if !detailError.isEmpty {
                    ContentUnavailableView("Record unavailable", systemImage: "exclamationmark.circle",
                                           description: Text(detailError))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if selection != nil {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("Select a library record", systemImage: "tray.full")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task { await perform { try await reload() } }
        .task(id: SelectionKey(id: selection, revision: catalog?.revision)) { await loadDetail() }
        .sheet(item: $modal, content: sheet)
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Button("Import Workbook…", action: chooseWorkbook)
                if catalog?.lastImport == nil, let path = catalog?.suggestedWorkbook {
                    Button("Import freezer workbook") { reviewWorkbook(path) }
                }
                Button("New Record…") { modal = .create }.buttonStyle(.borderedProminent)
                    .disabled(catalog?.schemas?.isEmpty != false)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button { Task { await perform { try await reload() } } } label: {
                    Label("Refresh Library", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }.help("Refresh Library")
            }.disabled(busy)
            if let last = catalog?.lastImport {
                Text("Last import · " + last.name + " · " + String(last.records) + " rows")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let warning = catalog?.mapWarning { Text(warning).font(.caption).foregroundStyle(.orange) }
            if !notice.isEmpty { Text(notice).font(.callout).textSelection(.enabled) }
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }

    private var visibleItems: [LibraryItem] {
        (catalog?.items ?? []).filter {
            (category.isEmpty || $0.kind == category)
                && (!unresolvedOnly || $0.issueCount > 0)
                && $0.matches(query)
        }
    }

    private var inventory: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Search IDs, names, and projects", text: $query).textFieldStyle(.roundedBorder)
                Picker("Category", selection: $category) {
                    Text("All categories").tag("")
                    ForEach(catalog?.schemas ?? []) { schema in Text(schema.label).tag(schema.id) }
                }
                Toggle("Unresolved links only", isOn: $unresolvedOnly).toggleStyle(.checkbox)
                Text("\(visibleItems.count) records").font(.caption).foregroundStyle(.secondary)
            }
            .padding(12)
            Divider()
            List(visibleItems, selection: $selection) { item in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.code).fontWeight(.semibold)
                        if item.hasDiagram {
                            Image(systemName: "photo").foregroundStyle(.secondary).help("Indexed SVG")
                        }
                        if item.issueCount > 0 {
                            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                                .help("\(item.issueCount) unresolved references")
                        }
                    }
                    if item.title != item.code {
                        Text(item.title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .padding(.vertical, 3).tag(item.id)
            }.listStyle(.inset)
        }
    }

    private func detailPane(_ record: LibraryDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(record.code).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text(categoryName(record.kind)).font(.callout).foregroundStyle(.secondary)
                }
                if record.title != record.code {
                    Text(record.title).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack {
                    Picker("Record view", selection: $mode) {
                        Text(Page.details.rawValue).tag(Page.details)
                        Text(Page.roadmap.rawValue).tag(Page.roadmap)
                        if record.diagram != nil { Text(Page.svg.rawValue).tag(Page.svg) }
                    }.pickerStyle(.segmented).labelsHidden()
                    Spacer(minLength: 6)
                    Menu("Actions") {
                        Button("Edit Record…") { modal = .edit(record) }.disabled(!record.editable)
                        Button("Link Record…") { modal = .link(record) }
                            .disabled(!record.editable || record.relations.isEmpty)
                        Divider()
                        Button("Copy Excel Row") { export(record, copy: true) }
                        Button("Export Record as CSV…") { export(record) }
                        Button("Export Catalog Sheet as CSV…") { export(record, includeSheet: true) }
                    }.disabled(busy)
                }
            }
            .padding(14).background(.bar)
            Divider()
            switch mode {
            case .details: fields(record)
            case .roadmap:
                LibraryRoadmap(record: record, open: selectRecord)
            case .svg:
                if let diagram = record.diagram {
                    PlasmidDetail(item: diagram).id(diagram.id)
                } else {
                    fields(record)
                }
            }
        }
        .onChange(of: record.diagram?.id, initial: true) { _, diagram in
            if diagram == nil && mode == .svg { mode = .details }
        }
    }

    private func fields(_ record: LibraryDetail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                let source = [record.origin, record.sheet, record.row.map { "row " + String($0) }]
                    .compactMap { $0 }.joined(separator: " · ")
                Text(source).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if !record.issues.isEmpty {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(record.issues) { issue in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(issue.field + " · " + issue.reference).font(.callout.weight(.medium))
                                    Text(issue.reason).font(.caption).foregroundStyle(.secondary)
                                }.textSelection(.enabled)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(5)
                    } label: {
                        Label("Unresolved references", systemImage: "exclamationmark.circle")
                    }
                }
                ForEach(record.fields.filter { !$0.value.isEmpty }) { field in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(field.id).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        Text(field.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }

    @ViewBuilder private func sheet(_ modal: Modal) -> some View {
        switch modal {
        case .create:
            LibraryRecordSheet(schemas: catalog?.schemas ?? [], existing: nil, defaultKind: category) { kind, fields in
                try await saveRecord(kind: kind, fields: fields, existing: nil)
            }
        case .edit(let existing):
            LibraryRecordSheet(schemas: catalog?.schemas ?? [], existing: existing, defaultKind: existing.kind) { kind, fields in
                try await saveRecord(kind: kind, fields: fields, existing: existing)
            }
        case .link(let record):
            LibraryLinkSheet(record: record, items: catalog?.items ?? []) { relation, peer in
                try await applyEdit(LibraryRequest(action: "link", id: record.id, revision: record.revision,
                                                   relation: relation, relatedID: peer))
            }
        case .importWorkbook(let review):
            LibraryImportSheet(review: review) {
                let result = try await send(LibraryRequest(action: "import", token: review.token))
                try await reload()
                notice = result.message ?? ""
                modalDismiss()
            }
        }
    }

    private func categoryName(_ key: String) -> String {
        catalog?.schemas?.first { $0.id == key }?.label ?? ""
    }

    private func selectRecord(_ id: String) {
        guard let item = catalog?.items?.first(where: { $0.id == id }) else { return }
        if !visibleItems.contains(where: { $0.id == id }) {
            query = ""
            unresolvedOnly = false
            if !category.isEmpty { category = item.kind }
        }
        selection = id
    }

    @MainActor private func reload() async throws {
        catalog = try await send(LibraryRequest(action: "catalog"))
        if let id = selection, catalog?.items?.contains(where: { $0.id == id }) != true { selection = nil }
    }

    @MainActor private func loadDetail() async {
        detailError = ""
        guard let selection else { detail = nil; return }
        do {
            let result = try await send(LibraryRequest(action: "detail", id: selection))
            if !Task.isCancelled { detail = result.detail }
        } catch {
            if !Task.isCancelled { detailError = error.localizedDescription }
        }
    }

    private func chooseWorkbook() {
        let panel = NSOpenPanel()
        if let type = UTType(filenameExtension: "xlsx") { panel.allowedContentTypes = [type] }
        if panel.runModal() == .OK, let path = panel.url?.path { reviewWorkbook(path) }
    }

    private func reviewWorkbook(_ path: String) {
        Task {
            await perform {
                let response = try await send(LibraryRequest(action: "review_import", path: path))
                if let review = response.importReview { modal = .importWorkbook(review) }
            }
        }
    }

    private func saveRecord(kind: String, fields: [String: String], existing: LibraryDetail?) async throws {
        try await applyEdit(LibraryRequest(action: "save", id: existing?.id, kind: kind, fields: fields,
                                           revision: existing?.revision ?? catalog?.revision))
    }

    @MainActor private func applyEdit(_ input: LibraryRequest) async throws {
        let result = try await send(input)
        try await reload()
        if let id = result.selectedID { selectRecord(id) }
        notice = result.message ?? ""
        modalDismiss()
    }

    private func modalDismiss() { modal = nil }

    private func export(_ record: LibraryDetail, copy: Bool = false, includeSheet: Bool = false) {
        Task {
            await perform {
                guard let output = try await send(LibraryRequest(action: "export", id: record.id,
                                                                 includeSheet: includeSheet)).export else { return }
                if copy {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(output.tsv, forType: .string)
                    notice = "Copied a row for \(output.sheet)."
                } else {
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.commaSeparatedText]
                    panel.nameFieldStringValue = output.filename
                    if panel.runModal() == .OK, let url = panel.url {
                        try ("\u{FEFF}" + output.csv).write(to: url, atomically: true, encoding: .utf8)
                        notice = "Exported \(output.rowCount) rows for \(output.sheet)."
                    }
                }
            }
        }
    }

    @MainActor private func perform(_ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        error = ""
        notice = ""
        defer { busy = false }
        do { try await work() }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct LibraryRoadmap: View {
    let record: LibraryDetail
    let open: (String) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    direction("Upstream", icon: "arrow.up", tiers: record.upstream)
                    direction("Downstream", icon: "arrow.down", tiers: record.downstream)
                }
                if !record.related.isEmpty {
                    Text("Related records").font(.headline)
                    ForEach(record.related) { link in linkRow(link) }
                }
                if !record.issues.isEmpty {
                    Label("\(record.issues.count) unresolved references in Details", systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }

    private func direction(_ title: String, icon: String, tiers: [LibraryDetail.Tier]) -> some View {
        LazyVStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: icon).font(.headline)
            if tiers.isEmpty {
                Text("No recorded lineage").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(tiers) { tier in
                if tier.depth > 1 {
                    Text("\(tier.depth) links away").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
                ForEach(tier.links) { link in linkRow(link) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func linkRow(_ link: LibraryDetail.Link) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { endpoint(link.source, title: link.sourceTitle)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    endpoint(link.target, title: link.targetTitle)
                }
                VStack(alignment: .leading, spacing: 3) {
                    endpoint(link.source, title: link.sourceTitle)
                    Image(systemName: "arrow.down").foregroundStyle(.secondary)
                    endpoint(link.target, title: link.targetTitle)
                }
            }.font(.callout.monospaced())
            Text(link.label).font(.caption).foregroundStyle(.secondary)
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 6))
        .help(link.origin + " · " + link.field)
    }

    @ViewBuilder private func endpoint(_ id: String, title: String) -> some View {
        if id == record.id {
            Text(title).fontWeight(.semibold)
        } else {
            Button(title) { open(id) }.buttonStyle(.link)
        }
    }
}
