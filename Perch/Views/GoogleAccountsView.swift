#if os(macOS)
import SwiftUI
import SwiftData

/// Connect Google accounts and hold the OAuth client credentials.
///
/// Each user brings their own Google Cloud client: a shared one in a public
/// repo would be neither secret nor safe, and Google's verification is
/// per-project anyway.
struct GoogleAccountsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: [SortDescriptor(\GoogleAccount.createdAt)]) private var accounts: [GoogleAccount]

    @AppStorage(GoogleAuth.clientIDKey) private var clientID = ""
    @State private var clientSecret = ""
    @State private var secretSaved = KeychainStore.has(account: GoogleAuth.clientSecretAccount)
    @State private var isConnecting = false
    @State private var connectError: String?

    var body: some View {
        NavigationStack {
            Form {
                credentialsSection
                if !accounts.isEmpty { accountsSection }
                connectSection
                helpSection
            }
            .formStyle(.grouped)
            .navigationTitle("Google Calendar")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(minWidth: 480, minHeight: 560)
    }

    private var credentialsSection: some View {
        Section {
            TextField("Client ID", text: $clientID, prompt: Text("…apps.googleusercontent.com"))
            if secretSaved {
                HStack {
                    Label("Client secret saved", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Spacer()
                    Button("Replace") { secretSaved = false }.buttonStyle(.borderless)
                }
            } else {
                SecureField("Client secret", text: $clientSecret)
                Button("Save secret") { saveSecret() }
                    .disabled(clientSecret.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("OAuth client")
        } footer: {
            Text("From your own Google Cloud project — APIs & Services ▸ Credentials ▸ Create credentials ▸ OAuth client ID ▸ Desktop app. Enable the Google Calendar API for the same project. The secret is kept in your Keychain.")
        }
    }

    private var accountsSection: some View {
        Section("Connected accounts") {
            ForEach(accounts) { account in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.email).font(.headline)
                            Text(account.displayName)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("Enabled", isOn: Binding(
                            get: { account.isEnabled },
                            set: { account.isEnabled = $0 }
                        ))
                        .labelsHidden()
                    }
                    if let error = account.lastError {
                        Text(error).font(.caption).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button(role: .destructive) {
                        disconnect(account)
                    } label: {
                        Label("Disconnect", systemImage: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var connectSection: some View {
        Section {
            Button(action: connect) {
                HStack(spacing: 6) {
                    if isConnecting { ProgressView().controlSize(.small) }
                    Text(isConnecting ? "Waiting for Google…" : "Connect a Google account")
                }
            }
            .disabled(isConnecting || clientID.isEmpty || !secretSaved)

            if let connectError {
                Text(connectError).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } footer: {
            Text("Opens your browser to sign in. Connect one account per Google identity — Perch matches a teammate's Slack email to the right calendar when booking.")
        }
    }

    private var helpSection: some View {
        Section("Setting up the Google project") {
            VStack(alignment: .leading, spacing: 6) {
                step(1, "At console.cloud.google.com create a project.")
                step(2, "APIs & Services ▸ Library ▸ enable Google Calendar API.")
                step(3, "OAuth consent screen: External, add yourself as a test user.")
                step(4, "Credentials ▸ OAuth client ID ▸ Desktop app. Paste the ID and secret above.")
                Text("While the consent screen stays in Testing, Google shows an \"unverified app\" warning and allows up to 100 test users — fine for personal use. Publishing to more requires Google's review because Calendar is a sensitive scope.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
            .padding(.vertical, 2)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("\(number).").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Actions

    private func saveSecret() {
        do {
            try KeychainStore.save(
                clientSecret.trimmingCharacters(in: .whitespaces),
                account: GoogleAuth.clientSecretAccount
            )
            clientSecret = ""
            secretSaved = true
            connectError = nil
        } catch {
            connectError = error.localizedDescription
        }
    }

    private func connect() {
        isConnecting = true
        connectError = nil

        Task {
            defer { isConnecting = false }
            do {
                let result = try await GoogleAuth.signIn()
                let tokenKey = "google.\(result.subject)"
                try KeychainStore.save(result.refreshToken, account: tokenKey)

                if let existing = accounts.first(where: { $0.subject == result.subject }) {
                    existing.email = result.email
                    existing.displayName = result.name
                    existing.tokenKey = tokenKey
                    existing.isEnabled = true
                    existing.lastError = nil
                    GoogleAuth.forgetCachedToken(for: existing)
                } else {
                    context.insert(GoogleAccount(
                        subject: result.subject,
                        email: result.email,
                        displayName: result.name,
                        tokenKey: tokenKey
                    ))
                }
            } catch {
                connectError = error.localizedDescription
            }
        }
    }

    private func disconnect(_ account: GoogleAccount) {
        GoogleAuth.forgetCachedToken(for: account)
        KeychainStore.delete(account: account.tokenKey)
        context.delete(account)
    }
}
#endif
