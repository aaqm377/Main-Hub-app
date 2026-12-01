import AppKit
import Security
import SwiftUI
import UniformTypeIdentifiers

struct LibraryGoogleCredentials: Codable {
    let clientID: String
    let clientSecret: String
    let refreshToken: String

    private static let key: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "MainHub") + ".LibrarySheets",
        kSecAttrAccount as String: "Google Sheets"
    ]

    static func load() throws -> Self? {
        var result: CFTypeRef?
        let query = key.merging([kSecReturnData as String: true,
                                 kSecMatchLimit as String: kSecMatchLimitOne]) { _, value in value }
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw keychainError }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func save() throws {
        let data = try JSONEncoder().encode(self)
        let attributes = [kSecValueData as String: data]
        var status = SecItemUpdate(Self.key as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = Self.key.merging(attributes) { _, value in value }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Self.keychainError }
    }

    private static var keychainError: EngineError {
        EngineError(message: "Main Hub could not access the Google connection in macOS Keychain.")
    }
}

struct LibrarySyncReview: Decodable {
    struct Conflict: Decodable, Identifiable {
        let id: String
        let record: String
        let field: String
        let mainHub: String
        let google: String
    }

    let token: String
    let toMainHub: Int
    let toGoogle: Int
    let conflicts: [Conflict]
    let notices: [String]
}

struct LibrarySyncSheet: View {
    let send: (LibraryRequest) async throws -> LibraryReply
    let complete: (String) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var credentials: LibraryGoogleCredentials?
    @State private var review: LibrarySyncReview?
    @State private var choices: [String: String] = [:]
    @State private var progress: String?
    @State private var error: String?
    @State private var authorization: Task<Void, Never>?
    @State private var applying = false


    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sync Library Records").font(.title2.weight(.semibold))
            Text("Records match by ID. Blank fields are filled from the other copy when a value is available.")
                .foregroundStyle(.secondary)
            if let progress {
                HStack { ProgressView().controlSize(.small); Text(progress) }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).textSelection(.enabled)
            }
            if let review {
                reviewContent(review)
            } else if credentials == nil && progress == nil {
                Text("Choose a Google OAuth Desktop client JSON, then sign in with an account that can edit the freezer sheet. Main Hub stores the connection in macOS Keychain.")
                Link("Google Desktop OAuth setup", destination: URL(string: "https://developers.google.com/workspace/guides/create-credentials#desktop-app")!)
            }
            Divider()
            HStack {
                if progress == nil {
                    Button(credentials == nil ? "Connect Google…" : "Change Google Connection…", action: connect)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.disabled(applying)
                if let review {
                    Button("Apply Sync") { Task { await apply(review) } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(progress != nil || review.conflicts.count != choices.count)
                } else if let credentials, progress == nil {
                    Button("Review Sync") { Task { await preview(credentials) } }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 650)
        .task {
            do {
                credentials = try LibraryGoogleCredentials.load()
                if let credentials { await preview(credentials) }
            } catch {
                self.error = error.localizedDescription
            }
        }
        .onDisappear { authorization?.cancel() }
    }

    @ViewBuilder private func reviewContent(_ review: LibrarySyncReview) -> some View {
        if review.conflicts.isEmpty {
            Text("\(review.toMainHub) records to Main Hub · \(review.toGoogle) records to Google Sheets")
        } else {
            Text("Choose which value to keep for each of the \(review.conflicts.count) conflicting fields.")
                .fontWeight(.medium)
        }
        if !review.conflicts.isEmpty || !review.notices.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(review.conflicts) { conflict in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(conflict.record) · \(conflict.field)").font(.headline)
                            Text("Main Hub").font(.caption.weight(.semibold))
                            Text(conflict.mainHub).textSelection(.enabled)
                            Text("Google Sheets").font(.caption.weight(.semibold))
                            Text(conflict.google).textSelection(.enabled)
                            Picker("Keep", selection: Binding(
                                get: { choices[conflict.id] ?? "" },
                                set: { choices[conflict.id] = $0.isEmpty ? nil : $0 }
                            )) {
                                Text("Choose a value").tag("")
                                Text("Main Hub").tag("mainHub")
                                Text("Google Sheets").tag("google")
                            }
                            Divider()
                        }
                    }
                    ForEach(Array(review.notices.enumerated()), id: \.offset) { _, note in
                        Text(note).font(.callout).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 285)
        }
    }

    private func connect() {
        let panel = NSOpenPanel()
        panel.title = "Choose Google Desktop OAuth Client JSON"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let file = panel.url else { return }
        review = nil
        choices = [:]
        error = nil
        progress = "Waiting for Google sign-in in your browser…"
        authorization = Task {
            defer { progress = nil }
            do {
                let configuration = try String(contentsOf: file, encoding: .utf8)
                let response = try await send(LibraryRequest(action: "sheets_auth_start",
                                                             oauthConfiguration: configuration))
                guard let url = response.authorizationURL, NSWorkspace.shared.open(url) else {
                    throw EngineError(message: "Main Hub could not open Google sign-in in your browser.")
                }
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(1))
                    let response = try await send(LibraryRequest(action: "sheets_auth_finish"))
                    if let connection = response.googleCredentials {
                        try connection.save()
                        credentials = connection
                        await preview(connection)
                        return
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func preview(_ connection: LibraryGoogleCredentials) async {
        error = nil
        choices = [:]
        progress = "Checking Main Hub and Google Sheets…"
        defer { progress = nil }
        do {
            let response = try await send(LibraryRequest(action: "sheets_sync_review",
                                                         googleCredentials: connection))
            review = response.syncReview
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func apply(_ review: LibrarySyncReview) async {
        guard let credentials else { return }
        progress = "Syncing records…"
        error = nil
        applying = true
        defer { progress = nil; applying = false }
        do {
            let response = try await send(LibraryRequest(action: "sheets_sync_apply", token: review.token,
                                                         fields: choices, googleCredentials: credentials))
            await complete(response.message ?? "Synced Library Records.")
        } catch {
            self.review = nil
            self.error = error.localizedDescription
        }
    }
}
