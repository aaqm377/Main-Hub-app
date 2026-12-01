import SwiftUI

struct GenBankRestrictionEnzyme: Decodable, Identifiable {
    struct Site: Decodable, Identifiable {
        struct Cut: Decodable {
            let forward: Int
            let reverse: Int
            let stagger: Int
        }

        let start: Int
        let count: Int
        let strand: Int
        let cuts: [Cut]

        var id: Int { start }
    }

    let name: String
    let motif: String
    let sites: [Site]

    var id: String { name }
    var hasCuts: Bool { sites.contains { !$0.cuts.isEmpty } }
}

struct GenBankRestrictionList: View {
    enum Frequency: String, CaseIterable {
        case all = "Any site count"
        case single = "One site"
        case double = "Two sites"
        case multiple = "Three or more sites"

        func includes(_ count: Int) -> Bool {
            switch self {
            case .all: true
            case .single: count == 1
            case .double: count == 2
            case .multiple: count >= 3
            }
        }
    }

    let record: GenBankRecord
    let origin: Int
    @Binding var enzymes: [GenBankRestrictionEnzyme]?
    @Binding var annotatedEnzymes: Set<String>
    let load: () async throws -> [GenBankRestrictionEnzyme]
    let show: (GenBankRestrictionEnzyme, GenBankRestrictionEnzyme.Site, Bool) -> Void
    @State private var search = ""
    @State private var frequency = Frequency.all
    @State private var expanded: Set<String> = []
    @State private var failure: String?
    @State private var retry = 0

    private var coordinates: GenBankCoordinates { .init(length: record.length, origin: origin) }
    private var filtered: [GenBankRestrictionEnzyme] {
        let words = search.split(whereSeparator: \.isWhitespace)
        return (enzymes ?? []).filter { enzyme in
            frequency.includes(enzyme.sites.count) && words.allSatisfy { word in
                enzyme.name.localizedCaseInsensitiveContains(word) || enzyme.motif.localizedCaseInsensitiveContains(word)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Find an enzyme or recognition motif", text: $search)
                    .textFieldStyle(.roundedBorder)
                Picker("Site count", selection: $frequency) {
                    ForEach(Frequency.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().accessibilityLabel("Site count").fixedSize()
            }.padding(10).background(.bar)
            Divider()
            if let failure {
                ContentUnavailableView {
                    Label("Restriction sites unavailable", systemImage: "scissors")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try Again") { retry += 1 }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if enzymes == nil {
                ProgressView("Finding restriction sites…")
                    .controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filtered.isEmpty {
                ContentUnavailableView("No matching sites", systemImage: "scissors")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filtered) { enzyme in enzymeRow(enzyme) }.listStyle(.inset)
            }
        }
        .task(id: retry) {
            guard enzymes == nil else { return }
            failure = nil
            do {
                let result = try await load()
                if !Task.isCancelled { enzymes = result }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private func enzymeRow(_ enzyme: GenBankRestrictionEnzyme) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { expanded.contains(enzyme.id) }, set: { open in
            if open { expanded.insert(enzyme.id) } else { expanded.remove(enzyme.id) }
        })) {
            ForEach(enzyme.sites.sorted { coordinates.displayIndex($0.start) < coordinates.displayIndex($1.start) }) { site in
                siteRow(site, enzyme: enzyme)
            }
        } label: {
            HStack {
                Text(enzyme.name).fontWeight(.medium)
                Text(enzyme.motif).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                Text(enzyme.sites.count.formatted() + (enzyme.sites.count == 1 ? " site" : " sites"))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Annotate Sequence", isOn: Binding(
                    get: { annotatedEnzymes.contains(enzyme.name) },
                    set: { enabled in
                        if enabled { annotatedEnzymes.insert(enzyme.name) }
                        else { annotatedEnzymes.remove(enzyme.name) }
                    }
                ))
                .toggleStyle(.checkbox)
                .disabled(!enzyme.hasCuts)
                .accessibilityLabel("Annotate \(enzyme.name) in Sequence")
                .help(enzyme.hasCuts ? "Show all \(enzyme.name) cuts in Map, Sequence, and Split."
                      : "Cut coordinates are unavailable for the sites on this record.")
            }
        }.padding(.vertical, 3)
    }

    private func siteRow(_ site: GenBankRestrictionEnzyme.Site, enzyme: GenBankRestrictionEnzyme) -> some View {
        let bounds = coordinates.displayedBounds(.init(start: site.start, count: site.count))
        let position = "\(bounds.first.formatted())–\(bounds.last.formatted())"
        let direction = site.strand == -1 ? "Reverse" : "Forward"
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(position + " · " + direction).font(.callout.monospacedDigit())
                Text(site.cuts.isEmpty ? "Cut coordinates unavailable" : site.cuts.map {
                    "Forward " + boundary($0.forward) + " · Reverse " + boundary($0.reverse)
                }.joined(separator: "  /  "))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .help("Numbers on either side of ^ flank a cut.")
            }
            Spacer()
            Button("Show on Map") { show(enzyme, site, true) }
            Button("Show in Sequence") { show(enzyme, site, false) }
        }.buttonStyle(.bordered).controlSize(.small).padding(.vertical, 3)
            .accessibilityElement(children: .contain)
    }

    private func boundary(_ source: Int) -> String {
        let displayed = coordinates.displayIndex(source)
        let left = displayed == 0 ? record.length : displayed
        return "\(left.formatted())^\((displayed + 1).formatted())"
    }
}
