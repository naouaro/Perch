import SwiftUI
import SwiftData
#if os(macOS)
import AppKit
#endif

/// Connect Slack workspaces and store the Anthropic API key.
///
/// Neither credential is written to SwiftData — both live in the Keychain, and
/// the account record only keeps the lookup key.
struct SlackAccountsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: [SortDescriptor(\SlackAccount.createdAt)]) private var accounts: [SlackAccount]

    @AppStorage(AnthropicAuthMode.defaultsKey) private var authMode = AnthropicAuthMode.apiKey
    @AppStorage(TeamAnalyzer.saveTranscriptsKey) private var saveTranscripts = false
    @AppStorage(PerchApp.iCloudSyncKey) private var iCloudSync = true
    @AppStorage(TeamView.doneMessageKey) private var doneMessage = TeamView.defaultDoneMessage
    @AppStorage(TeamView.checkInMessageKey) private var checkInMessage = TeamView.defaultCheckInMessage
    @AppStorage(TeamView.etaMessageKey) private var etaMessage = TeamView.defaultEtaMessage
    @AppStorage(TeamAnalyzer.autoCreateTasksKey) private var autoCreateTasks = true
    @AppStorage(TeamAnalyzer.incrementalKey) private var incrementalSync = true
    #if os(macOS)
    @AppStorage(MeetingBooker.autoBookKey) private var autoBookMeetings = false
    #endif
    @ObservedObject private var analyzer = TeamAnalyzer.shared
    @ObservedObject private var watcher = SlackWatcher.shared
    @AppStorage(SlackWatcher.enabledKey) private var watchEnabled = true
    @AppStorage(SlackWatcher.intervalKey) private var watchInterval = 5
    @AppStorage(SlackWatcher.autoAnalyzeKey) private var watchAutoAnalyze = true
    @AppStorage(SlackWatcher.cooldownKey) private var watchCooldown = 15

    @State private var apiKeyField = ""
    @State private var apiKeySaved = KeychainStore.has(account: KeychainStore.anthropicKeyAccount)
    @State private var apiKeyError: String?

    @State private var isCheckingSubscription = false
    @State private var subscriptionStatus: String?
    @State private var subscriptionError: String?

    @State private var isCheckingAccount = false
    @State private var accountStatus: String?
    @State private var accountError: String?

    @State private var tokenField = ""
    @State private var sql = SQLServerSettings.current
    @State private var sqlPassword = ""
    @State private var sqlPasswordSaved = KeychainStore.has(account: SQLServerSettings.passwordAccount)
    @State private var isTestingSQL = false
    @State private var sqlStatus: String?
    @State private var sqlError: String?
    @State private var isConnecting = false
    @State private var connectError: String?

    var body: some View {
        NavigationStack {
            Form {
                anthropicSection
                integrationsSection
                if !accounts.isEmpty { workspacesSection }
                connectSection
                syncSection
                watchSection
                quickActionsSection
                diagnosticsSection
                #if os(macOS)
                sqlServerSection
                #endif
                helpSection
            }
            .formStyle(.grouped)
            .navigationTitle("Settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
    }

    // MARK: - Integrations & meetings (everything else lives here now)

    private var integrationsSection: some View {
        Section {
            #if os(macOS)
            NavigationLink {
                GoogleAccountsView()
            } label: {
                Label("Google Calendar", systemImage: "calendar")
            }
            #endif
            NavigationLink {
                MeetingsView()
            } label: {
                Label("Meetings — availability & recaps", systemImage: "clock")
            }
            NavigationLink {
                WhatsAppSettingsView()
            } label: {
                Label("WhatsApp", systemImage: "bubble.left.and.text.bubble.right")
            }
        } header: {
            Text("Integrations & meetings")
        } footer: {
            Text("Everything Perch connects to, in one place: Slack and Claude above, Google Calendar, your meeting hours and Fireflies recaps, and WhatsApp here.")
        }
    }

    // MARK: - Anthropic key

    private var anthropicSection: some View {
        Section {
            Picker("Sign in with", selection: $authMode) {
                ForEach(AnthropicAuthMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }

            switch authMode {
            case .claudeSubscription: subscriptionControls
            case .account:            accountControls
            case .apiKey:             apiKeyControls
            }
        } header: {
            Text("Claude access")
        } footer: {
            Text(footerText)
        }
    }

    private var footerText: String {
        switch authMode {
        case .claudeSubscription:
            return "Runs each read through the Claude Code CLI in headless mode, so it draws on your Claude plan and spends no API credits. Needs Claude Code installed and signed in; macOS only, so iPhone and iPad still need an API key."
        case .account:
            return "Uses the account you signed into with `ant auth login`, so no key is stored here. This authenticates your Anthropic API organisation and spends API credits — it is not your Claude subscription. macOS only."
        case .apiKey:
            return "Stored in your Keychain and used to call \(ClaudeClient.model) directly. Spends API credits. Get a key at console.anthropic.com."
        }
    }

    @ViewBuilder
    private var subscriptionControls: some View {
        #if os(macOS)
        Button {
            checkSubscription()
        } label: {
            HStack(spacing: 6) {
                if isCheckingSubscription { ProgressView().controlSize(.small) }
                Text(isCheckingSubscription ? "Checking…" : "Check Claude Code")
            }
        }
        .disabled(isCheckingSubscription)

        if let subscriptionStatus {
            Label(subscriptionStatus, systemImage: "checkmark.seal.fill")
                .foregroundStyle(.green)
                .font(.callout)
        }
        if let subscriptionError {
            Text(subscriptionError)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        #else
        Label("Only available on Mac — use an API key here.", systemImage: "exclamationmark.triangle")
            .font(.callout)
            .foregroundStyle(.secondary)
        #endif
    }

    @ViewBuilder
    private var accountControls: some View {
        #if os(macOS)
        Button {
            checkAccount()
        } label: {
            HStack(spacing: 6) {
                if isCheckingAccount { ProgressView().controlSize(.small) }
                Text(isCheckingAccount ? "Checking…" : "Check sign-in")
            }
        }
        .disabled(isCheckingAccount)

        if let accountStatus {
            Label(accountStatus, systemImage: "checkmark.seal.fill")
                .foregroundStyle(.green)
                .font(.callout)
        }
        if let accountError {
            Text(accountError)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        #else
        Label("Only available on Mac — use an API key here.", systemImage: "exclamationmark.triangle")
            .font(.callout)
            .foregroundStyle(.secondary)
        #endif
    }

    @ViewBuilder
    private var apiKeyControls: some View {
        if apiKeySaved {
            HStack {
                Label("API key saved", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                Spacer()
                Button("Replace") { apiKeySaved = false }
                    .buttonStyle(.borderless)
            }
        } else {
            SecureField("sk-ant-…", text: $apiKeyField)
            Button("Save key", action: saveAPIKey)
                .disabled(apiKeyField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        if let apiKeyError {
            Text(apiKeyError).font(.caption).foregroundStyle(.red)
        }
    }

    // MARK: - Sync

    private var syncSection: some View {
        Section {
            Toggle("Sync with iCloud", isOn: $iCloudSync)
            if PerchApp.syncActive {
                Label("iCloud sync is active on this device", systemImage: "checkmark.icloud")
                    .foregroundStyle(.green)
            } else if let reason = PerchApp.syncStartupError {
                Label {
                    Text("Running locally — iCloud said: \(reason) Check that this device is signed into the same iCloud account as your others (Settings ▸ Apple ID) and that Perch is allowed under iCloud ▸ Saved to iCloud, then relaunch.")
                } icon: {
                    Image(systemName: "exclamationmark.icloud")
                }
                .foregroundStyle(.orange)
                .font(.caption)
            } else if iCloudSync {
                Label("Sync starts on next launch", systemImage: "icloud")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Devices")
        } footer: {
            Text("Syncs tasks, projects, and team statuses across your Mac, iPhone, and iPad through your private iCloud — nothing goes through anyone else's servers. If iCloud isn't reachable (signed out, or a build without the CloudKit capability), Perch simply stays local. Tokens and keys never sync — reconnect Slack on each device. Takes effect next launch.")
        }
    }

    // MARK: - Background watching

    private var watchSection: some View {
        Section {
            Toggle("Watch Slack in the background", isOn: $watchEnabled)

            if watchEnabled {
                Picker("Check every", selection: $watchInterval) {
                    ForEach(SlackWatcher.intervalOptions, id: \.self) { minutes in
                        Text(minutes >= 60 ? "\(minutes / 60) hr" : "\(minutes) min").tag(minutes)
                    }
                }

                Toggle("Analyse new messages automatically", isOn: $watchAutoAnalyze)

                if watchAutoAnalyze {
                    Picker("At most once every", selection: $watchCooldown) {
                        ForEach(SlackWatcher.cooldownOptions, id: \.self) { minutes in
                            Text(minutes >= 60 ? "\(minutes / 60) hr" : "\(minutes) min").tag(minutes)
                        }
                    }
                }

                Text(watcher.statusLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Watching")
        } footer: {
            Text("Slack has no push channel for personal tokens — a bot can't see your DMs — so Perch polls. Checking is free: it only asks whether anything is new and notifies you. Analysis costs money, so it's rate limited separately. Refresh always works on demand.")
        }
        .onChange(of: watchEnabled) { _, _ in restartWatcher() }
        .onChange(of: watchInterval) { _, _ in restartWatcher() }
    }

    private func restartWatcher() {
        SlackWatcher.shared.restart(accounts: accounts, context: context)
    }

    // MARK: - Quick actions

    private var quickActionsSection: some View {
        Section {
            Toggle("Read only what changed", isOn: $incrementalSync)
            Toggle("Create tasks from the analysis", isOn: $autoCreateTasks)
            #if os(macOS)
            Toggle("Book meetings automatically", isOn: $autoBookMeetings)
            #endif
            TextField("Done message", text: $doneMessage, axis: .vertical)
                .lineLimit(1...3)
            TextField("Check-in message", text: $checkInMessage, axis: .vertical)
                .lineLimit(2...4)
            TextField("ETA message", text: $etaMessage, axis: .vertical)
                .lineLimit(2...4)
            if doneMessage != TeamView.defaultDoneMessage
                || checkInMessage != TeamView.defaultCheckInMessage
                || etaMessage != TeamView.defaultEtaMessage {
                Button("Reset messages to default") {
                    doneMessage = TeamView.defaultDoneMessage
                    checkInMessage = TeamView.defaultCheckInMessage
                    etaMessage = TeamView.defaultEtaMessage
                }
                .buttonStyle(.borderless)
            }
        } header: {
            Text("Quick actions")
        } footer: {
            Text("Reading only what changed skips conversations with nothing new since the last read — most refreshes then cost a fraction of a full one, because the transcript sent to Claude shrinks to the parts that actually moved. Statuses for untouched conversations are kept as they were. Use Full re-read in the look-back menu to ignore the cursors and re-derive everyone.\n\nWhen on, a refresh adds a task for each request the analysis judges needs real work — replies it thinks you can answer on the spot are left alone. Tasks appear with a ✨ and never duplicate: nothing new is added for someone who already has an open one.\n\nThe Done message is sent the moment you press Done on someone who's waiting on you — there's no confirmation step, so keep it something you'd always be happy to send.")
        }
    }

    // MARK: - Diagnostics

    private var diagnosticsSection: some View {
        Section {
            Toggle("Save each refresh's transcript", isOn: $saveTranscripts)

            if let path = analyzer.lastTranscriptPath {
                Text(path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(3)
                #if os(macOS)
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
                #endif
            }
        } header: {
            Text("Diagnostics")
        } footer: {
            Text("Writes the exact system prompt and transcript sent to Claude, plus a per-conversation summary of what was read and kept. Use it to tell a bad judgement apart from a message that never reached the model. Files land in Documents/Perch-Transcripts and contain real Slack text — delete them when you're done.")
        }
    }

    // MARK: - SQL Server

    #if os(macOS)
    private var sqlServerSection: some View {
        Section {
            Toggle("Store results in SQL Server", isOn: $sql.isEnabled)

            if sql.isEnabled {
                TextField("Host", text: $sql.host, prompt: Text("db.example.com"))
                TextField("Port", value: $sql.port, format: .number.grouping(.never))
                TextField("Database", text: $sql.database, prompt: Text("Perch"))
                TextField("User", text: $sql.username, prompt: Text("sa"))

                if sqlPasswordSaved {
                    HStack {
                        Label("Password saved", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Spacer()
                        Button("Replace") { sqlPasswordSaved = false }
                            .buttonStyle(.borderless)
                    }
                } else {
                    SecureField("Password", text: $sqlPassword)
                }

                Toggle("Trust server certificate", isOn: $sql.trustServerCertificate)
                if sql.trustServerCertificate {
                    Text("Accepts self-signed certificates: traffic is encrypted but the server isn't verified. Turn this off if your host has a CA-issued certificate.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Button(action: saveSQL) { Text("Save") }
                    Button(action: testSQL) {
                        HStack(spacing: 6) {
                            if isTestingSQL { ProgressView().controlSize(.small) }
                            Text(isTestingSQL ? "Connecting…" : "Test & create tables")
                        }
                    }
                    .disabled(isTestingSQL || !sql.isComplete)
                }

                if let sqlStatus {
                    Text(sqlStatus)
                        .font(.caption)
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let sqlError {
                    Text(sqlError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("SQL Server")
        } footer: {
            Text(ODBC.isAvailable
                 ? "Every refresh mirrors statuses to dbo.TeamMemberCurrent and appends to dbo.TeamStatusHistory. The local store stays the fast path, so the Team tab still works when the server is unreachable. Driver: \(ODBC.loadedPath ?? "loaded")."
                 : "unixODBC isn't installed, so SQL Server can't be reached. Run `brew install unixodbc microsoft/mssql-release/msodbcsql18`.")
        }
    }

    private func saveSQL() {
        sqlError = nil
        let trimmed = sqlPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            do {
                try KeychainStore.save(trimmed, account: SQLServerSettings.passwordAccount)
                sqlPassword = ""
                sqlPasswordSaved = true
            } catch {
                sqlError = error.localizedDescription
                return
            }
        }
        sql.save()
        sqlStatus = "Saved."
    }

    private func testSQL() {
        saveSQL()
        guard sqlError == nil else { return }
        isTestingSQL = true
        sqlStatus = nil

        Task {
            defer { isTestingSQL = false }
            do {
                let version = try await SQLServerStore.verify()
                sqlStatus = "Connected · tables ready · \(version)"
            } catch {
                sqlError = error.localizedDescription
            }
        }
    }
    #endif

    // MARK: - Connected workspaces

    private var workspacesSection: some View {
        Section("Connected workspaces") {
            ForEach(accounts) { account in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.teamName).font(.headline)
                            Text("Reading as @\(account.authedUserName)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("Enabled", isOn: Binding(
                            get: { account.isEnabled },
                            set: { account.isEnabled = $0 }
                        ))
                        .labelsHidden()
                    }

                    Picker("Read", selection: Binding(
                        get: { account.scope },
                        set: { account.scope = $0 }
                    )) {
                        ForEach(SlackChannelScope.allCases) { scope in
                            Text(scope.title).tag(scope)
                        }
                    }

                    if let error = account.lastSyncError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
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

    // MARK: - Connect

    private var connectSection: some View {
        Section {
            DisclosureGroup("No token yet? Let Perch create the Slack app") {
                SlackAppCreatorSection()
                    .padding(.vertical, 6)
            }
            SecureField("xoxp-…", text: $tokenField)
            Button(action: connect) {
                HStack(spacing: 6) {
                    if isConnecting { ProgressView().controlSize(.small) }
                    Text(isConnecting ? "Checking…" : "Connect workspace")
                }
            }
            .disabled(isConnecting || tokenField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if let connectError {
                Text(connectError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Add a workspace")
        } footer: {
            Text("Paste a User OAuth Token. Connect one per workspace — reconnecting an existing one replaces its token.")
        }
    }

    private var helpSection: some View {
        Section("Getting a token") {
            VStack(alignment: .leading, spacing: 6) {
                stepText(1, "Go to api.slack.com/apps and create an app from scratch in your workspace.")
                stepText(2, "Under OAuth & Permissions, add these User Token Scopes:")
                Text(Self.requiredScopes.joined(separator: ", "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.leading, 18)
                stepText(3, "Install to Workspace, then copy the User OAuth Token (starts with xoxp-).")
                stepText(4, "Paste it above. chat:write and im:write are used for the send actions you press — and for automatic meeting replies only if you switch that on in Quick actions.")
            }
            .padding(.vertical, 2)
        }
    }

    private func stepText(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("\(number).")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static let requiredScopes = [
        "channels:history", "channels:read",
        "groups:history", "groups:read",
        "im:history", "im:read",
        "mpim:history", "mpim:read",
        "users:read", "users:read.email",
        "chat:write", "im:write"
    ]

    // MARK: - Actions

    #if os(macOS)
    /// Confirms the CLI is present. A full end-to-end probe would cost a real
    /// model call, so this deliberately stops at detection.
    private func checkSubscription() {
        isCheckingSubscription = true
        subscriptionStatus = nil
        subscriptionError = nil

        Task {
            defer { isCheckingSubscription = false }
            if let path = ClaudeCodeClient.locateCLI() {
                subscriptionStatus = "Found Claude Code at \(path)"
            } else {
                subscriptionError = ClaudeCodeError.cliNotFound.localizedDescription
            }
        }
    }

    private func checkAccount() {
        isCheckingAccount = true
        accountStatus = nil
        accountError = nil

        Task {
            defer { isCheckingAccount = false }
            switch await AnthropicCredentials.verifyAccount() {
            case .success(let note): accountStatus = note
            case .failure(let error): accountError = error.localizedDescription
            }
        }
    }
    #endif

    private func saveAPIKey() {
        let trimmed = apiKeyField.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try KeychainStore.save(trimmed, account: KeychainStore.anthropicKeyAccount)
            apiKeyField = ""
            apiKeySaved = true
            apiKeyError = nil
        } catch {
            apiKeyError = error.localizedDescription
        }
    }

    private func connect() {
        let trimmed = tokenField.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        isConnecting = true
        connectError = nil

        Task {
            defer { isConnecting = false }
            do {
                let auth = try await SlackClient(token: trimmed).authTest()
                let tokenKey = "slack.\(auth.teamID)"
                try KeychainStore.save(trimmed, account: tokenKey)

                if let existing = accounts.first(where: { $0.teamID == auth.teamID }) {
                    existing.teamName = auth.team
                    existing.authedUserID = auth.userID
                    existing.authedUserName = auth.user
                    existing.tokenKey = tokenKey
                    existing.lastSyncError = nil
                    existing.isEnabled = true
                } else {
                    context.insert(SlackAccount(
                        teamID: auth.teamID,
                        teamName: auth.team,
                        authedUserID: auth.userID,
                        authedUserName: auth.user,
                        tokenKey: tokenKey
                    ))
                }
                tokenField = ""
            } catch {
                connectError = error.localizedDescription
            }
        }
    }

    /// Removes the workspace, its cached statuses (via the cascade rule), and
    /// the token itself.
    private func disconnect(_ account: SlackAccount) {
        KeychainStore.delete(account: account.tokenKey)
        context.delete(account)
    }
}
