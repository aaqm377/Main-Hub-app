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
    var changes: [String: [String: String]]?
    var deletedRows: [String]?
    var tm: PrimerTmInput?
    var sequenceKey: String?
    var translation: GenBankTranslationInput?
    var annotation: GenBankAnnotationInput?
    var annotationID: Int?
    var annotationKey: String?
    var annotationName: String?
    var oauthConfiguration: String?
    var googleCredentials: LibraryGoogleCredentials?
    var insertCount: Int?
    var modelRank: Int?
}

struct LibraryReply: Decodable {
    let items: [LibraryItem]?
    let schemas: [LibrarySchema]?
    let revision: Int?
    let table: LibraryTableData?
    let tables: [LibraryTableGroup]?
    let detail: LibraryDetail?
    let strainExperiments: StrainExperiments?
    let importReview: LibraryImportReview?
    let lastImport: LibraryImport?
    let suggestedWorkbook: String?
    let mapWarning: String?
    let export: LibraryExport?
    let workbookExport: LibraryWorkbookExport?
    let selectedID: String?
    let message: String?
    let tmResult: PrimerTmResult?
    let tmFragment: PrimerTmFragment?
    let tmCatalog: PrimerTmCatalog?
    let genbankDocument: GenBankDocument?
    let genbankFeature: GenBankRecord.Feature?
    let genbankRestrictions: [GenBankRestrictionEnzyme]?
    let authorizationURL: URL?
    let googleCredentials: LibraryGoogleCredentials?
    let syncReview: LibrarySyncReview?
    let reactionTable: ReactionTable?
    let reactionCatalog: ReactionCatalog?
    let alphafoldResult: AlphaFoldResult?
    let alphafoldModel: AlphaFoldModel?
}

func matchesLibrarySearch(_ query: String, in haystack: String) -> Bool {
    query.split { $0 == ";" || $0.isWhitespace }
        .allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
}

struct LibraryItem: Decodable, Identifiable {
    let id: String
    let code: String
    let kind: String
    let title: String
    let displayTitle: String?
    let search: String
    let issueCount: Int
    let hasDiagram: Bool

    func matches(_ query: String) -> Bool {
        let haystack = [code, displayTitle ?? title, search].joined(separator: " ")
        return matchesLibrarySearch(query, in: haystack)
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

struct LibraryWorkbookExport: Decodable {
    let filename: String
    let data: Data
    let templatePath: String
    let rowCount: Int
    let sheetCount: Int
}

struct LibraryDetail: Decodable, Identifiable {
    struct Field: Decodable, Identifiable {
        let id: String
        let value: String
        let displayValue: String?
        let readOnly: Bool?
        let boldSuffix: String?

        var formattedValue: Text {
            guard let boldSuffix, value.hasSuffix(boldSuffix) else { return Text(displayValue ?? value) }
            var sequence = AttributedString(String(value.dropLast(boldSuffix.count)))
            var annealing = AttributedString(boldSuffix)
            annealing.inlinePresentationIntent = .stronglyEmphasized
            sequence.append(annealing)
            return Text(sequence)
        }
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
    let displayTitle: String?
    let fields: [Field]
    let origin: String
    let sheet: String?
    let row: Int?
    let issues: [Issue]
    let diagram: CatalogItem?
    let genbankPath: String?
    let relations: [Relation]
    let upstream: [Tier]
    let downstream: [Tier]
    let related: [Link]
    let revision: Int
    let editable: Bool

    var genBankResources: [CatalogItem.Resource] {
        let indexed = diagram?.genBankResources ?? []
        guard let genbankPath else { return indexed }
        let attached = CatalogItem.Resource(label: "Attached GenBank file", path: genbankPath)
        return [attached] + indexed.filter { $0.path != genbankPath }
    }

    var showsGenBank: Bool { kind == "plasmid" || !genBankResources.isEmpty }
}

struct LibraryRecordLocation: Equatable {
    enum Tab: String {
        case details = "Details", roadmap = "Roadmap", experiments = "Experiments", svg = "SVG", sequence = "GenBank"
    }

    let id: String
    var tab: Tab = .details
    var pageOrigin: String? = nil
}

struct LibraryRecordTarget: Equatable {
    let record: LibraryRecordLocation?
    private let visit = UUID()
}

struct LibraryWorkspace: View {
    private typealias RecordTab = LibraryRecordLocation.Tab

    let send: (LibraryRequest) async throws -> LibraryReply
    let refresh: Int
    let requestedRecord: LibraryRecordTarget?
    let openCondition: (String, String) -> Void
    let recordNavigation: (LibraryRecordLocation?, Bool) -> Void

    @State private var catalog: LibraryReply?
    @State private var handledRecord: LibraryRecordTarget?
    @State private var detail: LibraryDetail?
    @State private var selection: String?
    @State private var recordPageOrigin: String?
    @State private var query = ""
    @State private var category = ""
    @State private var unresolvedOnly = false
    @State private var mode = RecordTab.details
    @AppStorage("MainHubLibraryInventoryLayout") private var inventoryLayout = InventoryLayout.list
    @AppStorage("MainHubLibraryRoadmapLayout") private var roadmapLayout = LibraryRoadmapLayout.stages
    @State private var tables: [LibraryTableGroup] = []
    @State private var expandedTableGroups: [String: Bool] = [:]
    @State private var loadedTableKey: TableKey?
    @State private var tableError = ""
    @State private var tableDraft: TableDraft?
    @State private var confirmTableSave = false
    @State private var roadmapHistory: [RoadmapVisit] = []
    @State private var modal: Modal?
    @State private var notice = ""
    @State private var error = ""
    @State private var detailError = ""
    @State private var busy = false

    private enum InventoryLayout: String {
        case list = "List", table = "Table"
    }

    private enum Modal: Identifiable {
        case edit(LibraryDetail), link(LibraryDetail), importWorkbook(LibraryImportReview), sync

        var id: String {
            switch self {
            case .edit(let detail): "edit:" + detail.id
            case .link(let detail): "link:" + detail.id
            case .importWorkbook(let review): review.token
            case .sync: "sheets-sync"
            }
        }
    }

    private struct SelectionKey: Equatable {
        let id: String?
        let revision: Int?
    }

    private struct TableKey: Equatable {
        let category: String
        let revision: Int?
    }

    private struct TableDraft {
        let category: String
        let revision: Int
        var newRow: LibraryTable.NewRow?
        var changes: [String: [String: String]] = [:]
        var selectedRows: Set<String> = []
        var deletedRows: Set<String> = []
        var pasteStatus = ""

        var newFields: [String: String] { newRow.flatMap { changes[$0.id] } ?? [:] }
        var newCode: String {
            guard let newRow else { return "" }
            return newFields[newRow.idField, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var canSave: Bool { newRow == nil ? !changes.isEmpty || !deletedRows.isEmpty : !newCode.isEmpty }
        var cellCount: Int { changes.values.reduce(0) { $0 + $1.count } }
        var changedRecords: String { changes.count == 1 ? "1 record" : "\(changes.count) records" }
    }

    private struct RoadmapVisit {
        let id: String
        let query: String
        let category: String
        let unresolvedOnly: Bool
    }

    var body: some View {
        ZStack {
            // Keep the inventory and its scroll position alive behind the record page.
            inventoryPage
                .opacity(showingRecordPage ? 0 : 1)
                .allowsHitTesting(!showingRecordPage)
                .accessibilityHidden(showingRecordPage)
            if showingRecordPage {
                recordPage
            }
        }
        .task(id: refresh) { await perform { try await reload() } }
        .onChange(of: requestedRecord) { _, _ in followRequestedRecord() }
        .task(id: SelectionKey(id: selection, revision: catalog?.revision)) { await loadDetail() }
        .sheet(item: $modal, content: sheet)
        .alert(tableDraft?.newRow == nil ? "Save table changes?" : "Save new record?",
               isPresented: $confirmTableSave, presenting: tableDraft) { draft in
            Button("Cancel", role: .cancel) {}
            Button(draft.newRow == nil ? "Save Changes" : "Add Record") { Task { await saveTable(draft) } }
        } message: { draft in
            if draft.newRow != nil {
                Text("Add \(draft.newCode) to \(categoryName(draft.category)).")
            } else if !draft.deletedRows.isEmpty {
                let records = draft.deletedRows.count == 1 ? "1 record" : "\(draft.deletedRows.count) records"
                Text("Delete \(records) from this workspace." + (draft.cellCount == 0 ? "" : " Save the other table edits."))
            } else {
                let cells = draft.cellCount == 1 ? "1 cell" : "\(draft.cellCount) cells"
                Text("Save \(cells) in \(draft.changedRecords) to Library Hub.")
            }
        }
    }

    private var showingRecordPage: Bool {
        recordPageOrigin != nil && selection != nil && tableDraft == nil
    }

    private var inventoryPage: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            inventoryControls
            Divider()
            if inventoryLayout == .table {
                VSplitView {
                    inventoryTable.frame(minHeight: 120, idealHeight: 250, maxHeight: .infinity)
                    if selection != nil && tableDraft == nil && !showingRecordPage {
                        recordContent.frame(minHeight: 195, maxHeight: .infinity)
                    }
                }
            } else {
                HSplitView {
                    inventory.frame(minWidth: 225, idealWidth: 280, maxWidth: 355)
                    if !showingRecordPage {
                        recordContent.frame(minWidth: 410, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
    }

    private var recordPage: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Button { returnToInventory() } label: {
                    Label(inventoryLayout == .table ? "Back to Table" : "Back to List",
                          systemImage: "chevron.left")
                }
                messages
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.bar)
            Divider()
            recordContent.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var recordContent: some View {
        if let detail, detail.id == selection, detail.revision == catalog?.revision {
            detailPane(detail)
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

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Button { modal = .sync } label: {
                    Label("Sync…", systemImage: "arrow.triangle.2.circlepath")
                }.help("Sync Records with the Freezer Strain List in Google Sheets")
                Button("Import Workbook…", action: chooseWorkbook)
                Button("Export Workbook…", action: exportWorkbook)
                if catalog?.lastImport == nil, let path = catalog?.suggestedWorkbook {
                    Button("Import freezer workbook") { reviewWorkbook(path) }
                }
                newRecordAction
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button { Task { await perform { try await reload() } } } label: {
                    Label("Refresh Library", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }.help("Refresh Library")
            }.disabled(busy || tableDraft != nil)
            if let last = catalog?.lastImport {
                Text("Last import · " + last.name + " · " + String(last.records) + " rows")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let warning = catalog?.mapWarning { Text(warning).font(.caption).foregroundStyle(.orange) }
            messages
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }

    @ViewBuilder private var messages: some View {
        if !notice.isEmpty { Text(notice).font(.callout).textSelection(.enabled) }
        if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
    }

    @ViewBuilder private var newRecordAction: some View {
        if category.isEmpty {
            Menu("New Record…") {
                ForEach(catalog?.schemas ?? []) { schema in
                    Button(schema.label) { startNewRecord(in: schema.id) }
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(catalog?.schemas?.isEmpty != false)
        } else {
            Button("New Record") { startNewRecord(in: category) }
                .buttonStyle(.borderedProminent)
        }
    }

    private func startNewRecord(in kind: String) {
        guard let schema = catalog?.schemas?.first(where: { $0.id == kind }),
              let revision = catalog?.revision else { return }
        category = kind
        inventoryLayout = .table
        tableDraft = TableDraft(category: kind, revision: revision, newRow: .init(idField: schema.idField))
        if !tableError.isEmpty { loadedTableKey = nil }
        error = ""
        notice = ""
    }

    private var visibleItems: [LibraryItem] {
        (catalog?.items ?? []).filter {
            (category.isEmpty || $0.kind == category)
                && (!unresolvedOnly || $0.issueCount > 0)
                && $0.matches(query)
        }
    }

    private var inventoryControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollViewReader { tabs in
                ScrollView(.horizontal) {
                    HStack(spacing: 5) {
                        categoryTab("", title: "All")
                        ForEach(catalog?.schemas ?? []) { schema in categoryTab(schema.id, title: schema.label) }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: category) { _, value in tabs.scrollTo(value) }
            }
            .disabled(tableDraft != nil)
            HStack(spacing: 12) {
                TextField("Search all columns", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 125, maxWidth: 310)
                    .help("Separate terms with semicolons to find rows that contain every term.")
                Toggle("Unresolved links only", isOn: $unresolvedOnly).toggleStyle(.checkbox)
                Text("\(visibleItems.count) records").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Picker("Inventory view", selection: $inventoryLayout) {
                    Text(InventoryLayout.list.rawValue).tag(InventoryLayout.list)
                    Text(InventoryLayout.table.rawValue).tag(InventoryLayout.table)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 120).disabled(tableDraft != nil)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
    }

    private func categoryTab(_ id: String, title: String) -> some View {
        Button {
            guard category != id else { return }
            category = id
            roadmapHistory.removeAll()
            if selection != nil && !visibleItems.contains(where: { $0.id == selection }) { returnToInventory() }
        } label: {
            Text(title).font(.callout.weight(category == id ? .semibold : .regular))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .foregroundStyle(category == id ? Color.accentColor : Color.primary)
                .background(Color.accentColor.opacity(category == id ? 0.14 : 0), in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(category == id ? .isSelected : [])
        .id(id)
    }

    private var inventory: some View {
        List(visibleItems, selection: inventorySelection) { item in
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.displayTitle ?? item.code).fontWeight(.semibold)
                    if item.hasDiagram {
                        Image(systemName: "photo").foregroundStyle(.secondary).help("Indexed SVG")
                    }
                    if item.issueCount > 0 {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                            .help("\(item.issueCount) unresolved references")
                    }
                }
                if item.displayTitle == nil && item.title != item.code {
                    Text(item.title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .padding(.vertical, 3).tag(item.id)
        }
        .listStyle(.inset)
    }

    private var inventoryTable: some View {
        let key = TableKey(category: category, revision: catalog?.revision)
        return Group {
            if key == loadedTableKey, tableError.isEmpty {
                let visible = Set(visibleItems.map(\.id))
                if category.isEmpty {
                    groupedTables(visible: visible)
                } else if let group = tables.first(where: { $0.id == category }) {
                    VStack(spacing: 0) {
                        if !group.table.rows.isEmpty || tableDraft != nil {
                            tableActions(kind: category)
                            Divider()
                        }
                        libraryTable(group, rows: group.table.rows.filter { visible.contains($0.id) })
                    }
                }
            } else if key == loadedTableKey {
                VStack(spacing: 0) {
                    if tableDraft != nil {
                        tableActions(kind: category)
                        Divider()
                    }
                    ContentUnavailableView("Table unavailable", systemImage: "exclamationmark.circle",
                                           description: Text(tableError))
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: key) { await loadTable(key) }
    }

    private func groupedTables(visible: Set<String>) -> some View {
        let groups = tables.compactMap { group -> (group: LibraryTableGroup, rows: [LibraryTableData.Row])? in
            let rows = group.table.rows.filter { visible.contains($0.id) }
            return rows.isEmpty ? nil : (group, rows)
        }
        let selectedKind = catalog?.items?.first { $0.id == (recordPageOrigin ?? selection) }?.kind
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.group.id) { group, rows in
                        let kind = group.id
                        let title = categoryName(kind)
                        let expanded = Binding {
                            expandedTableGroups[kind] ?? (kind == selectedKind || kind == groups.first?.group.id)
                        } set: { newValue in
                            if tableDraft == nil { expandedTableGroups[kind] = newValue }
                        }
                        DisclosureGroup(isExpanded: expanded) {
                            if !group.table.rows.isEmpty {
                                tableActions(kind: kind)
                                Divider()
                            }
                            libraryTable(group, rows: rows)
                                .frame(height: min(300, max(158, CGFloat(rows.count) * 27 + 32)))
                        } label: {
                            HStack(spacing: 10) {
                                Text(title).font(.headline)
                                Text("\(rows.count)").font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 7)
                        }
                        .padding(.horizontal, 14)
                        .id(kind)
                        Divider()
                    }
                }
            }
            .overlay {
                if groups.isEmpty {
                    ContentUnavailableView("No matching records", systemImage: "tablecells")
                }
            }
            .onChange(of: selectedKind) { _, kind in
                if let kind, expandedTableGroups[kind] != true {
                    expandedTableGroups[kind] = true
                    reader.scrollTo(kind)
                }
            }
        }
    }

    private func libraryTable(_ group: LibraryTableGroup, rows: [LibraryTableData.Row]) -> some View {
        let editingHere = tableDraft?.category == group.id
        let newRow = editingHere ? tableDraft?.newRow : nil
        let draftRows = newRow.map {
            [LibraryTableData.Row(id: $0.id, editable: true, cells: Array(repeating: "", count: group.table.columns.count),
                                  displayValues: nil,
                                  boldSequenceSuffix: nil)]
        } ?? []
        let deleted = editingHere ? tableDraft?.deletedRows ?? [] : []
        return LibraryTable(columns: group.table.columns, editors: group.table.editors,
                     rows: draftRows + rows.filter { !deleted.contains($0.id) },
                     editableColumns: newRow == nil ? group.table.editableColumns : group.table.newRecordColumns,
                     newRow: newRow,
                     editing: editingHere, changes: editingHere ? tableDraft?.changes ?? [:] : [:],
                     selection: inventorySelection, onEdit: updateTableCells,
                     onSelectRows: { ids in
                         if tableDraft?.category == group.id { tableDraft?.selectedRows = ids }
                     },
                     onPasteStatus: { message in
                         if tableDraft?.category == group.id { tableDraft?.pasteStatus = message }
                     })
            .id(group.id)
            .disabled(busy || (tableDraft != nil && !editingHere))
    }

    private func tableActions(kind: String) -> some View {
        HStack(spacing: 10) {
            if let draft = tableDraft, draft.category == kind {
                if let newRow = draft.newRow {
                    Text(draft.pasteStatus.isEmpty ? "New record · \(newRow.idField) required" : draft.pasteStatus)
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(draft.pasteStatus.isEmpty ? "Select cells to paste · Double-click to edit" : draft.pasteStatus)
                        if !draft.changes.isEmpty || !draft.deletedRows.isEmpty {
                            Text("\(draft.changedRecords) edited · \(draft.deletedRows.count) marked for deletion")
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if draft.newRow == nil {
                    Button(draft.selectedRows.count > 1 ? "Delete Rows" : "Delete Row", role: .destructive) {
                        guard var pending = tableDraft else { return }
                        pending.deletedRows.formUnion(pending.selectedRows)
                        for id in pending.selectedRows { pending.changes[id] = nil }
                        pending.selectedRows.removeAll()
                        pending.pasteStatus = ""
                        tableDraft = pending
                    }.disabled(draft.selectedRows.isEmpty)
                }
                Button(draft.newRow == nil ? "Discard Edits" : "Discard Record") { tableDraft = nil }
                Button("Save…") { confirmTableSave = true }
                    .buttonStyle(.borderedProminent).disabled(!draft.canSave)
            } else {
                Spacer()
                Button("Edit Table") {
                    if let revision = loadedTableKey?.revision {
                        tableDraft = TableDraft(category: kind, revision: revision)
                        error = ""
                        notice = ""
                    }
                }
                .accessibilityLabel(category.isEmpty ? "Edit \(categoryName(kind)) table" : "Edit Table")
                .disabled(tableDraft != nil)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .disabled(busy)
    }

    private func updateTableCells(_ edits: [LibraryTable.Edit]) {
        guard !busy, !edits.isEmpty, var draft = tableDraft else { return }
        for edit in edits {
            if edit.value == edit.original {
                draft.changes[edit.recordID]?[edit.column] = nil
                if draft.changes[edit.recordID]?.isEmpty == true { draft.changes[edit.recordID] = nil }
            } else {
                draft.changes[edit.recordID, default: [:]][edit.column] = edit.value
            }
        }
        draft.pasteStatus = ""
        tableDraft = draft
    }

    private var inventorySelection: Binding<String?> {
        Binding {
            recordPageOrigin ?? selection
        } set: { id in
            guard !showingRecordPage, id != selection else { return }
            roadmapHistory.removeAll()
            if let id {
                selectRecord(id)
            } else {
                returnToInventory()
            }
        }
    }

    private func returnToInventory(newVisit: Bool = true) {
        recordPageOrigin = nil
        selection = nil
        roadmapHistory.removeAll()
        recordNavigation(nil, newVisit)
    }

    private func detailPane(_ record: LibraryDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(record.displayTitle ?? record.code).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text(categoryName(record.kind)).font(.callout).foregroundStyle(.secondary)
                    if inventoryLayout == .table && !showingRecordPage {
                        Spacer()
                        Button { inventorySelection.wrappedValue = nil } label: {
                            Label("Close Record", systemImage: "xmark").labelStyle(.iconOnly)
                        }
                        .help("Close Record")
                    }
                }
                if record.displayTitle == nil && record.title != record.code {
                    Text(record.title).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack {
                    Picker("Record view", selection: Binding(get: { mode }, set: { tab in
                        mode = tab
                        publishLocation(newVisit: false)
                    })) {
                        Text(RecordTab.details.rawValue).tag(RecordTab.details)
                        Text(RecordTab.roadmap.rawValue).tag(RecordTab.roadmap)
                        if record.kind == "strain" {
                            Text(RecordTab.experiments.rawValue).tag(RecordTab.experiments)
                        }
                        if record.diagram != nil {
                            Text(RecordTab.svg.rawValue).tag(RecordTab.svg)
                        }
                        if record.showsGenBank {
                            Text(RecordTab.sequence.rawValue).tag(RecordTab.sequence)
                        }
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
                LibraryRoadmap(record: record, items: catalog?.items ?? [], layout: $roadmapLayout,
                               back: roadmapHistory.isEmpty ? nil : goBackInRoadmap,
                               open: openFromRoadmap)
            case .experiments:
                if record.kind == "strain" {
                    StrainExperimentTable(strain: record.id, send: send, openCondition: openCondition)
                } else {
                    fields(record)
                }
            case .svg:
                if let diagram = record.diagram {
                    PlasmidDetail(item: diagram, send: send, openLibraryRecord: openFromSequence).id(diagram.id)
                } else {
                    fields(record)
                }
            case .sequence:
                genBank(record)
            }
        }
        .onChange(of: record.diagram?.id, initial: true) { _, diagram in
            if diagram == nil && mode == .svg { mode = .details }
        }
        .onChange(of: record.showsGenBank, initial: true) { _, available in
            if !available && mode == .sequence { mode = .details }
        }
        .onChange(of: record.kind, initial: true) { _, kind in
            if kind != "strain" && mode == .experiments { mode = .details }
        }
    }

    private func genBank(_ record: LibraryDetail) -> some View {
        let sources = record.genBankResources
        return VStack(spacing: 0) {
            if record.kind == "plasmid" {
                HStack {
                    Button(record.genbankPath == nil ? "Attach GenBank File…" : "Replace GenBank File…") {
                        attachGenBank(to: record)
                    }.disabled(busy)
                    Spacer()
                }.padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
            }
            if sources.isEmpty {
                ContentUnavailableView("No GenBank file attached", systemImage: "doc.magnifyingglass",
                                       description: Text("Attach a .gb, .gbk, or .genbank file to view its sequence and annotations."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GenBankSourcesView(code: record.code, name: record.title, sources: sources,
                                   send: send, openLibraryRecord: openFromSequence)
                    .id(record.id)
            }
        }
    }

    private func attachGenBank(to record: LibraryDetail) {
        let panel = NSOpenPanel()
        panel.title = "Choose a GenBank file for \(record.code)"
        panel.allowedContentTypes = ["gb", "gbk", "genbank"].compactMap {
            UTType(filenameExtension: $0, conformingTo: .data)
        }
        guard panel.runModal() == .OK, let path = panel.url?.path else { return }
        Task {
            await perform {
                let reply = try await send(LibraryRequest(action: "genbank_attach_source", id: record.id,
                                                          path: path, revision: record.revision))
                try await reload()
                notice = reply.message ?? ""
            }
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
                        field.formattedValue.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }

    @ViewBuilder private func sheet(_ modal: Modal) -> some View {
        switch modal {
        case .edit(let existing):
            let idField = catalog?.schemas?.first { $0.id == existing.kind }?.idField
            LibraryRecordSheet(record: existing, idField: idField) { fields in
                try await applyEdit(LibraryRequest(action: "save", id: existing.id, kind: existing.kind,
                                                   fields: fields, revision: existing.revision))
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
        case .sync:
            LibrarySyncSheet(send: send) { message in
                notice = message
                modalDismiss()
                await perform { try await reload() }
                notice = message
            }
        }
    }

    private func categoryName(_ key: String) -> String {
        catalog?.schemas?.first { $0.id == key }?.label ?? ""
    }

    private func selectRecord(_ id: String, publish: Bool = true) {
        guard let item = catalog?.items?.first(where: { $0.id == id }) else { return }
        if item.kind == "plasmid" && recordPageOrigin == nil && tableDraft == nil {
            recordPageOrigin = id
        }
        if recordPageOrigin == nil && !visibleItems.contains(where: { $0.id == id }) {
            query = ""
            unresolvedOnly = false
            if !category.isEmpty { category = item.kind }
        }
        selection = id
        if publish { publishLocation(newVisit: true) }
    }

    private func publishLocation(newVisit: Bool) {
        guard let selection else { return }
        recordNavigation(LibraryRecordLocation(id: selection, tab: mode, pageOrigin: recordPageOrigin), newVisit)
    }

    private func openFromSequence(_ id: String) {
        mode = .details
        selectRecord(id)
    }

    private func followRequestedRecord() {
        guard let requestedRecord, handledRecord != requestedRecord, let catalog else { return }
        handledRecord = requestedRecord
        guard let record = requestedRecord.record,
              catalog.items?.contains(where: { $0.id == record.id }) == true else {
            returnToInventory(newVisit: false)
            return
        }
        roadmapHistory.removeAll()
        mode = record.tab
        recordPageOrigin = record.pageOrigin
        selectRecord(record.id, publish: false)
    }

    private func openFromRoadmap(_ id: String) {
        guard let selection, selection != id, catalog?.items?.contains(where: { $0.id == id }) == true else {
            return
        }
        roadmapHistory.append(RoadmapVisit(id: selection, query: query, category: category,
                                            unresolvedOnly: unresolvedOnly))
        selectRecord(id)
    }

    private func goBackInRoadmap() {
        while let visit = roadmapHistory.popLast() {
            if catalog?.items?.contains(where: { $0.id == visit.id }) == true {
                query = visit.query
                category = visit.category
                unresolvedOnly = visit.unresolvedOnly
                selectRecord(visit.id)
                return
            }
        }
    }

    @MainActor private func reload() async throws {
        catalog = try await send(LibraryRequest(action: "catalog"))
        if let id = selection, catalog?.items?.contains(where: { $0.id == id }) != true {
            returnToInventory(newVisit: false)
        }
        followRequestedRecord()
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

    @MainActor private func loadTable(_ key: TableKey) async {
        guard key.revision != nil, key != loadedTableKey else { return }
        do {
            let result = try await send(LibraryRequest(action: "table", kind: key.category))
            guard !Task.isCancelled else { return }
            if result.revision != key.revision {
                try await reload()
                return
            }
            tables = result.tables ?? result.table.map { [LibraryTableGroup(id: key.category, table: $0)] } ?? []
            tableError = ""
            loadedTableKey = key
        } catch {
            if !Task.isCancelled {
                tables = []
                tableError = error.localizedDescription
                loadedTableKey = key
            }
        }
    }

    @MainActor private func saveTable(_ draft: TableDraft) async {
        await perform {
            let request = draft.newRow != nil
                ? LibraryRequest(action: "create_table", kind: draft.category, fields: draft.newFields,
                                 revision: draft.revision)
                : LibraryRequest(action: "save_table", kind: draft.category,
                                 revision: draft.revision, changes: draft.changes, deletedRows: draft.deletedRows.sorted())
            let reply = try await send(request)
            tableDraft = nil
            notice = reply.message ?? "Saved table changes."
            try await reload()
            if let id = reply.selectedID {
                mode = .details
                roadmapHistory.removeAll()
                selectRecord(id)
            }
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

    private func exportWorkbook() {
        Task {
            await perform {
                guard let type = UTType(filenameExtension: "xlsx") else { return }
                var template = catalog?.suggestedWorkbook
                if template.map({ FileManager.default.fileExists(atPath: $0) }) != true {
                    let choose = NSOpenPanel()
                    choose.title = "Choose the freezer workbook template"
                    choose.allowedContentTypes = [type]
                    guard choose.runModal() == .OK else { return }
                    template = choose.url?.path
                }
                let reply = try await send(LibraryRequest(action: "export_workbook", path: template))
                guard let output = reply.workbookExport else { return }
                let panel = NSSavePanel()
                panel.allowedContentTypes = [type]
                panel.nameFieldStringValue = output.filename
                guard panel.runModal() == .OK, let url = panel.url else { return }
                if url.resolvingSymlinksInPath().standardizedFileURL ==
                    URL(fileURLWithPath: output.templatePath).resolvingSymlinksInPath().standardizedFileURL {
                    error = "Choose a new filename for the workbook export."
                    return
                }
                try output.data.write(to: url, options: .atomic)
                notice = "Exported \(output.rowCount) Library records across \(output.sheetCount) catalog tabs."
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
