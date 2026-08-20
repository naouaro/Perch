import SwiftUI
import SwiftData

/// First-run setup, written for someone who has never opened Xcode.
///
/// The settings sheet is a reference surface — everything, in any order. This
/// is the opposite: the shortest path to a working app, one decision per
/// screen, with the fiddly parts (scopes, manifests) reduced to a copy button.
/// Calendar and SQL Server are deliberately absent; they're optional, and
/// putting them here would triple the length of the happy path.
struct WelcomeView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: [SortDescriptor(\SlackAccount.createdAt)]) private var accounts: [SlackAccount]

    @AppStorage(AnthropicAuthMode.defaultsKey) private var authMode = AnthropicAuthMode.apiKey
    @AppStorage("didFinishWelcome") private var didFinishWelcome = false

    enum SlackSetupMode { case automatic, manual }

    @State private var step = 0
    @State private var slackSetupMode = SlackSetupMode.automatic
    @State private var apiKeyField = ""
    @State private var tokenField = ""
    @State private var isWorking = false
    @State private var error: String?
    @State private var copied = false

    private let lastStep = 2

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                Group {
                    switch step {
                    case 0: claudeStep
                    case 1: slackStep
                    default: doneStep
                    }
                }
                .padding(20)
            }
            Divider()
            footer
        }
        .frame(minWidth: 520, minHeight: 560)
    }

    // MARK: - Chrome

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "bird.fill")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text("Welcome to Perch").font(.headline)
                Text("Two things to set up. About five minutes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            ForEach(0...lastStep, id: \.self) { index in
                Circle()
                    .fill(index == step ? Color.accentColor : Color.secondary.opacity(0.25))
                    .frame(width: 6, height: 6)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var footer: some View {
        HStack {
            if step > 0 {
                Button("Back") { step -= 1 }.buttonStyle(.borderless)
            }
            Spacer()
            if let error {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
                Spacer()
            }
            Button(step == lastStep ? "Start using Perch" : "Continue") {
                advance()
            }
            .buttonStyle(.borderedProminent)
            .disabled(isWorking)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - Step 1 — Claude

    private var claudeStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepTitle(
                number: 1,
                title: "Connect Claude",
                blurb: "Perch uses Claude to read your Slack and work out who needs what from you."
            )

            Picker("", selection: $authMode) {
                ForEach(AnthropicAuthMode.allCases.filter(\.isAvailableHere)) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(authMode.billingNote)
                .font(.caption)
                .foregroundStyle(authMode == .claudeSubscription ? .green : .secondary)

            switch authMode {
            case .claudeSubscription:
                #if os(macOS)
                InfoBox(
                    icon: ClaudeCodeClient.locateCLI() != nil ? "checkmark.circle.fill" : "info.circle",
                    tint: ClaudeCodeClient.locateCLI() != nil ? .green : .orange,
                    text: ClaudeCodeClient.locateCLI() != nil
                        ? "Claude Code found. Nothing else to do — Perch will use your Claude plan."
                        : "Install Claude Code and sign in with your Claude account, then come back. This option costs no API credits."
                )
                #endif
            case .account:
                InfoBox(
                    icon: "terminal",
                    tint: .secondary,
                    text: "Run `brew install anthropics/tap/ant` then `ant auth login` in Terminal. Uses your Anthropic API organisation, which needs credit."
                )
            case .apiKey:
                VStack(alignment: .leading, spacing: 8) {
                    SecureField("sk-ant-…", text: $apiKeyField)
                    Link("Get a key at console.anthropic.com",
                         destination: URL(string: "https://console.anthropic.com/settings/keys")!)
                        .font(.caption)
                }
            }
        }
    }

    // MARK: - Step 2 — Slack

    private var slackStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepTitle(
                number: 2,
                title: "Connect Slack",
                blurb: "Perch reads only the conversations you can already see, using your own account."
            )

            Picker("", selection: $slackSetupMode) {
                Text("Automatic").tag(SlackSetupMode.automatic)
                Text("Manual").tag(SlackSetupMode.manual)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if slackSetupMode == .automatic {
                // Perch creates the app itself via Slack's manifest API — the
                // user's only jobs are one config-token paste, one Allow
                // click, and one token paste.
                SlackAppCreatorSection()

                HStack(spacing: 6) {
                    Text("3.").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    SecureField("xoxp-…", text: $tokenField)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    NumberedStep(1, "Open Slack's app builder and choose **From a manifest**.")
                    Link("api.slack.com/apps → Create New App",
                         destination: URL(string: "https://api.slack.com/apps?new_app=1")!)
                        .font(.callout)

                    NumberedStep(2, "Paste this. It sets every permission for you.")
                    HStack {
                        Button {
                            copyManifest()
                        } label: {
                            Label(copied ? "Copied" : "Copy the manifest", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                        Text("no checkboxes to tick")
                            .font(.caption).foregroundStyle(.secondary)
                    }

                    NumberedStep(3, "Click **Install to Workspace**, then open **OAuth & Permissions** and copy the token starting `xoxp-`.")
                    SecureField("xoxp-…", text: $tokenField)
                }
            }

            if !accounts.isEmpty {
                Label("\(accounts.count) workspace(s) connected", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.green)
            }
        }
    }

    // MARK: - Step 3 — done

    private var doneStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepTitle(
                number: 3,
                title: "You're set",
                blurb: "Press Refresh in the Team tab and Perch will tell you who's waiting on you."
            )
            InfoBox(icon: "clock.arrow.circlepath", tint: .secondary,
                    text: "Perch checks Slack in the background every few minutes and notifies you. You never have to press Refresh unless you want to.")
            InfoBox(icon: "calendar", tint: .secondary,
                    text: "Optional: connect Google Calendar in the Calendar tab to book meetings, set your hours in Meetings — and if you want Perch to answer meeting requests by itself, switch that on in settings; it's off until you do.")
            InfoBox(icon: "lock.shield", tint: .secondary,
                    text: "Your tokens stay in the macOS Keychain. Message text is used to build one request and then discarded — it's never saved.")
        }
    }

    // MARK: - Actions

    private func copyManifest() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.slackManifest, forType: .string)
        #else
        UIPasteboard.general.string = Self.slackManifest
        #endif
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
    }

    private func advance() {
        error = nil

        if step == 0 {
            if authMode == .apiKey {
                let key = apiKeyField.trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty {
                    do { try KeychainStore.save(key, account: KeychainStore.anthropicKeyAccount) }
                    catch { self.error = error.localizedDescription; return }
                } else if !KeychainStore.has(account: KeychainStore.anthropicKeyAccount) {
                    error = "Paste a key, or pick a different option."
                    return
                }
            }
            step = 1
            return
        }

        if step == 1 {
            let token = tokenField.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else {
                if !tokenField.isEmpty {
                    // Whitespace-only paste: say so instead of silently staying.
                    error = "That token looks empty — paste the xoxp- token from the install page."
                    return
                }
                // Field untouched: already connected, or they'd rather do it later.
                step = 2
                return
            }
            connect(token: token)
            return
        }

        didFinishWelcome = true
        dismiss()
    }

    private func connect(token: String) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let auth = try await SlackClient(token: token).authTest()
                let tokenKey = "slack.\(auth.teamID)"
                try KeychainStore.save(token, account: tokenKey)

                if let existing = accounts.first(where: { $0.teamID == auth.teamID }) {
                    existing.tokenKey = tokenKey
                    existing.isEnabled = true
                } else {
                    context.insert(SlackAccount(
                        teamID: auth.teamID, teamName: auth.team,
                        authedUserID: auth.userID, authedUserName: auth.user,
                        tokenKey: tokenKey
                    ))
                }
                tokenField = ""
                step = 2
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Kept in sync with setup/slack-app-manifest.yaml.
    static let slackManifest = """
    display_information:
      name: Perch
      description: Tells you who on your team is waiting on you.
    oauth_config:
      scopes:
        user:
          - channels:history
          - channels:read
          - groups:history
          - groups:read
          - im:history
          - im:read
          - mpim:history
          - mpim:read
          - users:read
          - users:read.email
          - chat:write
          - im:write
    settings:
      org_deploy_enabled: false
      socket_mode_enabled: false
      token_rotation_enabled: false
    """
}

// MARK: - Pieces

private struct StepTitle: View {
    let number: Int
    let title: String
    let blurb: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Step \(number)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
            Text(title).font(.title3.weight(.semibold))
            Text(blurb).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct NumberedStep: View {
    let number: Int
    let text: String

    init(_ number: Int, _ text: String) {
        self.number = number
        self.text = text
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.accentColor))
            Text(.init(text))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct InfoBox: View {
    let icon: String
    let tint: Color
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.35)))
    }
}
