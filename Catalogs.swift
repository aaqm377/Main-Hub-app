import AppKit
import SwiftUI

struct CatalogItem: Decodable, Identifiable {
    struct Resource: Decodable, Identifiable {
        let label: String
        let path: String
        var id: String { label + ":" + path }
    }

    let id: String
    let title: String
    let group: String
    let detail: String
    let path: String
    let search: String?
    let body: String?
    let links: [Resource]?
    let runs: [String]?

    var genBankResources: [Resource] {
        (links ?? []).filter { $0.label == "GenBank source" }
    }
}

struct CatalogBrowser<Detail: View>: View {
    let workspace: URL?
    var initialSelection: String? = nil
    var sidebarGroup: String? = nil
    var sidebarMaxWidth: CGFloat = 375
    let load: () async throws -> [CatalogItem]
    @ViewBuilder let detail: (CatalogItem) -> Detail

    @State private var items: [CatalogItem] = []
    @State private var search = ""
    @State private var group = ""
    @State private var selection: String?
    @State private var error = ""
    @State private var busy = false

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                            TextField("Search", text: $search).textFieldStyle(.plain)
                        }
                        .padding(7)
                        .background(.quaternary, in: .rect(cornerRadius: 7))
                        Button { Task { await refresh() } } label: {
                            Label("Refresh Catalog", systemImage: "arrow.clockwise")
                        }.labelStyle(.iconOnly).help("Refresh catalog").disabled(workspace == nil || busy)
                    }
                    if sidebarGroup == nil {
                        Picker("Category", selection: $group) {
                            Text("All categories").tag("")
                            ForEach(Array(Set(items.map(\.group))).sorted(), id: \.self) { Text($0).tag($0) }
                        }
                    }
                    if busy { ProgressView().controlSize(.small) }
                    if !error.isEmpty { Text(error).foregroundStyle(.red) }
                }
                .padding(12)
                .background(.bar)
                Divider()
                List(filtered, selection: $selection) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).fontWeight(.medium)
                        Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .padding(.vertical, 4)
                    .tag(item.id)
                }
                .listStyle(.inset)
            }
            .frame(minWidth: 235, idealWidth: min(285, sidebarMaxWidth), maxWidth: sidebarMaxWidth)

            if let item = filtered.first(where: { $0.id == selection }) {
                detail(item).id(item.id).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    filtered.isEmpty && !search.isEmpty ? "No matches" : "Select an item",
                    systemImage: "rectangle.split.2x1"
                ).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: workspace) { await refresh() }
        .onChange(of: initialSelection) { _, value in
            if let value {
                search = ""
                group = ""
                selection = value
            }
        }
    }

    private var filtered: [CatalogItem] {
        let terms = search.split(whereSeparator: \.isWhitespace)
        let selectedGroup = sidebarGroup ?? group
        return items.filter { item in
            let text = [item.title, item.detail, item.group, item.search ?? ""].joined(separator: " ")
            return (selectedGroup.isEmpty || selectedGroup == item.group)
                && terms.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
    }

    @MainActor private func refresh() async {
        guard workspace != nil else { items = []; return }
        busy = true
        defer { busy = false }
        do {
            let loaded = try await load()
            guard !Task.isCancelled else { return }
            items = loaded
            error = ""
            if selection == nil { selection = initialSelection }
            if !items.contains(where: { $0.group == group }) { group = "" }
        } catch {
            guard !Task.isCancelled else { return }
            items = []
            self.error = error.localizedDescription
        }
    }
}
