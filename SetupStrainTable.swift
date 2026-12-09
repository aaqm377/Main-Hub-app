import SwiftUI

struct SetupStrainSelection: Codable, Equatable {
    var host: String?
    var conditionPlasmids: [String]?
    var reporterPlasmids: [String]?
    var conditionNone: Bool?
    var reporterNone: Bool?
    var strainID: String?
    var noStrain: Bool?
    var direct: Bool?
}

struct SetupStrainGroup: Decodable, Identifiable {
    struct Plate: Decodable {
        let plate: Int
        let wells: [String]
    }

    let id: String
    let condition: String
    let reporter: String
    let wells: [Plate]
    var previousStrains: [String]? = nil
    var host: String? = nil

    var wellLabel: String {
        wells.map { "Plate \($0.plate) · " + $0.wells.joined(separator: ", ") }.joined(separator: "\n")
    }

    var isBlank: Bool { condition.lowercased() == "blank" && reporter.isEmpty }
}

struct SetupStrainPlasmid: Decodable, Identifiable {
    let id: String
    let name: String
}

struct SetupStrainMatch: Decodable, Identifiable {
    let id: String
    let location: String
}

struct SetupLibraryStrain: Decodable, Identifiable {
    let id: String
    let host: String
    let location: String
    let plasmids: String
    let notes: String
    let search: String
}

struct SetupStrainTable: View {
    private enum Role: String {
        case condition, reporter

        func label(in group: SetupStrainGroup) -> String { self == .condition ? group.condition : group.reporter }
    }

    private struct AddRequest: Identifiable {
        let group: SetupStrainGroup
        let role: Role
        var id: String { group.id + role.rawValue }
    }

    let groups: [SetupStrainGroup]
    @Binding var selections: [String: SetupStrainSelection]
    let send: (SetupRequest) async throws -> SetupReply
    var asForm = false

    @State private var plasmids: [SetupStrainPlasmid] = []
    @State private var hosts: [String] = []
    @State private var matches: [String: [SetupStrainMatch]] = [:]
    @State private var notices: [String: String] = [:]
    @State private var busy: String?
    @State private var add: AddRequest?
    @State private var create: SetupStrainGroup?
    @State private var chooser: SetupStrainGroup?
    @State private var catalogError: String?
    @State private var customHostGroup: SetupStrainGroup?
    @State private var customHost = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Strain associations").font(.headline).accessibilityAddTraits(.isHeader)
            if let catalogError {
                Text(catalogError).foregroundStyle(.orange)
            }
            if groups.isEmpty {
                Text("Assign a condition or reporter to a well to start.").foregroundStyle(.secondary)
            } else {
                Text("Choose a known strain from the Library, or verify by host and plasmids. The match applies to all wells in the row.")
                    .font(.caption).foregroundStyle(.secondary)
                if asForm, let group = groups.first {
                    reviewForm(group).disabled(busy != nil)
                } else {
                    ScrollView(.horizontal) {
                        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 8) {
                            GridRow {
                                ForEach(["Condition / Reporter", "Wells", "Host", "Condition plasmids", "Reporter plasmids", "Strain"],
                                        id: \.self) { Text($0).font(.caption.weight(.semibold)) }
                            }
                            Divider()
                            ForEach(groups) { group in
                                GridRow {
                                    VStack(alignment: .leading) {
                                        Text(group.condition.isEmpty ? "—" : group.condition).fontWeight(.medium)
                                        if !group.reporter.isEmpty { Text(group.reporter).foregroundStyle(.secondary) }
                                    }.frame(width: 150, alignment: .leading)
                                    Text(group.wellLabel).font(.caption).lineLimit(3).help(group.wellLabel)
                                        .frame(width: 125, alignment: .leading)
                                    if group.isBlank {
                                        Text("No strain").foregroundStyle(.secondary).gridCellColumns(4)
                                    } else {
                                        hostPicker(group).frame(width: 145, alignment: .leading)
                                        plasmidControl(group, role: .condition).frame(width: 130, alignment: .leading)
                                        plasmidControl(group, role: .reporter).frame(width: 130, alignment: .leading)
                                        verifyControls(group).frame(width: 175, alignment: .leading)
                                    }
                                }
                                Divider()
                            }
                        }.padding(.vertical, 4)
                    }.disabled(busy != nil)
                }
            }
        }
        .task {
            do {
                let result = try await send(SetupRequest(action: "strain_catalog"))
                plasmids = result.strainPlasmids ?? []
                hosts = result.strainHosts ?? []
            } catch {
                if !Task.isCancelled { catalogError = error.localizedDescription }
            }
        }
        .sheet(item: $add) { request in
            SetupExternalPlasmidSheet(name: request.role.label(in: request.group)) { values in
                let reply = try await send(SetupRequest(action: "strain_add_plasmid", values: values,
                                                        strainGroup: request.group.id))
                plasmids = reply.strainPlasmids ?? plasmids
                hosts = reply.strainHosts ?? hosts
                if let id = reply.createdLibraryID {
                    var updated = Set(ids(request.group, request.role))
                    updated.insert(id)
                    setPlasmids(updated.sorted(), none: false, group: request.group, role: request.role)
                }
            }
        }
        .sheet(item: $chooser) { group in
            SetupStrainChooser(load: {
                try await send(SetupRequest(action: "strain_directory", strainGroup: group.id)).strainDirectory ?? []
            }) { strain in
                selections[group.id] = SetupStrainSelection(host: strain.host, strainID: strain.id, direct: true)
                matches[group.id] = nil
                notices[group.id] = nil
            }
        }
        .confirmationDialog("Create an unsaved Library strain?", isPresented: Binding(
            get: { create != nil }, set: { if !$0 { create = nil } }), presenting: create) { group in
                Button("Create Strain") {
                    Task { await run(group, action: "strain_create") }
                }
        } message: { _ in
            Text("Main Hub will register an sAQM ID ending in U for this host and plasmid set.")
        }
        .alert("Enter a host", isPresented: Binding(
            get: { customHostGroup != nil }, set: { if !$0 { customHostGroup = nil } }),
            presenting: customHostGroup) { group in
                TextField("Host name", text: $customHost)
                Button("Use Host") { setHost(customHost.trimmingCharacters(in: .whitespacesAndNewlines), for: group) }
                    .disabled(customHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel", role: .cancel) {}
            }
    }

    private func current(_ group: SetupStrainGroup) -> SetupStrainSelection {
        if let choice = selections[group.id] { return choice }
        if group.condition == "MG1655 WT" {
            return SetupStrainSelection(host: group.host ?? "MG1655", conditionNone: true)
        }
        return SetupStrainSelection(host: group.host)
    }

    private func reviewForm(_ group: SetupStrainGroup) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(group.condition.isEmpty ? "—" : group.condition).font(.title3.weight(.medium))
                if !group.reporter.isEmpty { Text(group.reporter).foregroundStyle(.secondary) }
                Text(group.wellLabel).font(.callout).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 24, alignment: .topLeading)],
                      alignment: .leading, spacing: 16) {
                reviewField("Host") { hostPicker(group) }
                reviewField("Condition plasmids") { plasmidControl(group, role: .condition) }
                reviewField("Reporter plasmids") { plasmidControl(group, role: .reporter) }
            }
            Divider()
            reviewField("Strain") { verifyControls(group) }
        }.padding(.vertical, 4)
    }

    private func reviewField<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.semibold))
            content()
        }
    }

    private func hostPicker(_ group: SetupStrainGroup) -> some View {
        let selected = current(group).host ?? ""
        return Menu {
            Button("No host selected") { setHost("", for: group) }
            ForEach(hosts, id: \.self) { host in
                Button { setHost(host, for: group) } label: {
                    if selected == host { Label(host, systemImage: "checkmark") } else { Text(host) }
                }
            }
            Divider()
            Button("Other…") {
                customHost = selected
                customHostGroup = group
            }
        } label: {
            Text(selected.isEmpty ? "Choose Host…" : selected).lineLimit(1)
        }
        .accessibilityLabel("Host for " + [group.condition, group.reporter].filter { !$0.isEmpty }.joined(separator: " / "))
        .accessibilityValue(selected.isEmpty ? "No host selected" : selected)
    }

    private func setHost(_ host: String, for group: SetupStrainGroup) {
        guard host != (current(group).host ?? "") else { return }
        edit(group) { $0.host = host }
    }

    private func edit(_ group: SetupStrainGroup, update: (inout SetupStrainSelection) -> Void) {
        var choice = current(group)
        update(&choice)
        choice.strainID = nil
        choice.noStrain = nil
        choice.direct = nil
        selections[group.id] = choice
        matches[group.id] = nil
        notices[group.id] = nil
    }

    private func ids(_ group: SetupStrainGroup, _ role: Role) -> [String] {
        let choice = current(group)
        return (role == .condition ? choice.conditionPlasmids : choice.reporterPlasmids) ?? []
    }

    private func setPlasmids(_ ids: [String], none: Bool, group: SetupStrainGroup, role: Role) {
        edit(group) { choice in
            switch role {
            case .condition: choice.conditionPlasmids = ids; choice.conditionNone = none
            case .reporter: choice.reporterPlasmids = ids; choice.reporterNone = none
            }
        }
    }

    private func plasmidControl(_ group: SetupStrainGroup, role: Role) -> some View {
        let choice = current(group)
        let selected = ids(group, role)
        let none = (role == .condition ? choice.conditionNone : choice.reporterNone) == true
        return SetupPlasmidPicker(plasmids: plasmids, selected: selected, none: none,
                                  missingLabel: role.label(in: group)) { ids, none in
            setPlasmids(ids, none: none, group: group, role: role)
        } add: {
            add = AddRequest(group: group, role: role)
        }
    }

    private func verifyControls(_ group: SetupStrainGroup) -> some View {
        let saved = current(group)
        return VStack(alignment: .leading, spacing: 5) {
            if let strain = saved.strainID {
                Label(strain, systemImage: "checkmark.circle").foregroundStyle(.green)
                if saved.direct == true {
                    Text("Selected from Library").font(.caption).foregroundStyle(.secondary)
                }
            } else if saved.noStrain == true {
                Text("No strain").foregroundStyle(.secondary)
            } else if let options = matches[group.id] {
                if options.isEmpty {
                    Text("No matching strain").font(.caption).foregroundStyle(.secondary)
                    Button("Create Strain…") { create = group }
                } else {
                    ForEach(options) { match in
                        Button {
                            var choice = current(group)
                            choice.strainID = match.id
                            choice.noStrain = nil
                            choice.direct = nil
                            selections[group.id] = choice
                            matches[group.id] = nil
                        } label: {
                            Text(match.id + " · " + match.location).font(.caption)
                        }
                    }
                }
            } else if let previous = group.previousStrains, !previous.isEmpty {
                Text("Previously linked · " + previous.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Choose Strain…") { chooser = group }
            HStack {
                Button("Verify") { Task { await run(group, action: "strain_verify") } }
                Button(saved.noStrain == true ? "Clear" : "No strain") {
                    if saved.noStrain == true {
                        edit(group) { _ in }
                    } else {
                        var choice = saved
                        choice.strainID = nil
                        choice.noStrain = true
                        choice.direct = nil
                        selections[group.id] = choice
                        matches[group.id] = nil
                        notices[group.id] = nil
                    }
                }
            }
            if let notice = notices[group.id] {
                Text(notice).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @MainActor private func run(_ group: SetupStrainGroup, action: String) async {
        guard busy == nil else { return }
        busy = group.id
        defer { busy = nil }
        notices[group.id] = nil
        matches[group.id] = nil
        let selection = current(group)
        do {
            let result = try await send(SetupRequest(action: action, strainGroup: group.id, strainSelection: selection))
            var updated = selection
            updated.strainID = result.createdLibraryID
            updated.noStrain = nil
            updated.direct = nil
            selections[group.id] = updated
            matches[group.id] = result.strainMatches
        } catch {
            notices[group.id] = error.localizedDescription
        }
    }
}

private struct SetupStrainChooser: View {
    let load: () async throws -> [SetupLibraryStrain]
    let choose: (SetupLibraryStrain) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var searchFocused: Bool
    @State private var strains: [SetupLibraryStrain]?
    @State private var query = ""
    @State private var selection: String?
    @State private var error: String?

    var body: some View {
        let visible = strains?.filter { matchesLibrarySearch(query, in: $0.search) } ?? []
        let selected = visible.first { $0.id == selection }
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose Strain").font(.headline).accessibilityAddTraits(.isHeader)
            TextField("Search by strain ID, host, plasmid, or freezer location", text: $query)
                .textFieldStyle(.roundedBorder).focused($searchFocused)
            if let error {
                Text(error).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if strains == nil {
                ProgressView("Loading strains…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visible.isEmpty {
                ContentUnavailableView("No matching strains", systemImage: "magnifyingglass")
            } else {
                List(visible, selection: $selection) { strain in
                    VStack(alignment: .leading, spacing: 4) {
                        Text([strain.id, strain.host, strain.location].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.callout.weight(.semibold))
                        if !strain.plasmids.isEmpty { Text(strain.plasmids).font(.callout) }
                        if !strain.notes.isEmpty {
                            Text(strain.notes).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }.padding(.vertical, 4).tag(strain.id)
                }.listStyle(.inset)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Choose") {
                    guard let selected else { return }
                    choose(selected)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(selected == nil)
            }
        }
        .padding(18)
        .frame(width: 560, height: 430)
        .task {
            searchFocused = true
            do {
                strains = try await load()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct SetupPlasmidPicker: View {
    let plasmids: [SetupStrainPlasmid]
    let selected: [String]
    let none: Bool
    let missingLabel: String
    let change: ([String], Bool) -> Void
    let add: () -> Void
    @State private var showing = false
    @State private var query = ""

    var body: some View {
        Button {
            showing = true
        } label: {
            Text(none ? "No plasmid" : selected.isEmpty ? "Choose…" : selected.joined(separator: ", "))
                .lineLimit(2)
        }
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Find a plasmid by ID or name", text: $query).textFieldStyle(.roundedBorder)
                Button("No plasmid") { change([], true); showing = false }
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(plasmids.filter {
                            query.isEmpty || ($0.id + " " + $0.name).localizedCaseInsensitiveContains(query)
                        }) { item in
                            Toggle(item.id + " · " + item.name, isOn: Binding(
                                get: { selected.contains(item.id) },
                                set: { enabled in
                                    var values = Set(selected)
                                    if enabled { values.insert(item.id) } else { values.remove(item.id) }
                                    change(values.sorted(), false)
                                }))
                        }
                    }
                }.frame(height: 185)
                HStack {
                    if !missingLabel.isEmpty {
                        Button("Add Plasmid…") { showing = false; add() }
                    }
                    Spacer()
                    Button("Done") { showing = false }.keyboardShortcut(.defaultAction)
                }
            }.frame(width: 375).padding(12)
        }
    }
}

private struct SetupExternalPlasmidSheet: View {
    let save: ([String: String]) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var code = ""
    @State private var error: String?
    @State private var busy = false

    init(name: String, save: @escaping ([String: String]) async throws -> Void) {
        _name = State(initialValue: name)
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add External Plasmid").font(.headline)
            TextField("Reviewed pAQM…E code", text: $code)
            TextField("Plasmid name", text: $name)
            if let error { Text(error).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.disabled(busy)
                Button("Add to Library") {
                    Task {
                        busy = true
                        defer { busy = false }
                        do {
                            try await save(["Plasmid Code": code, "Plasmid Name": name])
                            dismiss()
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
            }
        }.textFieldStyle(.roundedBorder).frame(width: 390).padding(18)
    }
}
