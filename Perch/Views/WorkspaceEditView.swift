import SwiftUI
import SwiftData

/// Create or edit a workspace — the top-level container that owns projects,
/// tied to the Slack account that owns it.
struct WorkspaceEditView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var workspaces: [Workspace]
    @Query(sort: [SortDescriptor(\SlackAccount.teamName)]) private var slackAccounts: [SlackAccount]

    let workspace: Workspace?
    var onDelete: (() -> Void)?
    var onCreate: ((Workspace) -> Void)?

    @State private var name: String
    @State private var slackTeamID: String?
    @State private var colorIndex: Int
    @State private var symbol: String

    private static let workspaceSymbols = [
        "building.2", "briefcase", "person.3", "flag", "cube", "shippingbox",
        "chart.bar", "globe", "graduationcap", "cart", "hammer", "leaf"
    ]

    init(workspace: Workspace? = nil, onDelete: (() -> Void)? = nil, onCreate: ((Workspace) -> Void)? = nil) {
        self.workspace = workspace
        self.onDelete = onDelete
        self.onCreate = onCreate
        _name = State(initialValue: workspace?.name ?? "")
        _slackTeamID = State(initialValue: workspace?.slackTeamID)
        _colorIndex = State(initialValue: workspace?.colorIndex ?? 0)
        _symbol = State(initialValue: workspace?.symbol ?? "building.2")
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Workspace name", text: $name)
                }

                Section {
                    Picker("Owner", selection: $slackTeamID) {
                        Text("None").tag(String?.none)
                        ForEach(slackAccounts) { account in
                            Text(account.teamName).tag(String?.some(account.teamID))
                        }
                    }
                } header: {
                    Text("Slack account (owner)")
                } footer: {
                    Text(slackAccounts.isEmpty
                         ? "Connect a Slack workspace in Settings to tie this workspace to it."
                         : "The Slack account that owns this workspace.")
                }

                Section("Color") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 38), spacing: 12)], spacing: 12) {
                        ForEach(ProjectPalette.colors.indices, id: \.self) { index in
                            Circle()
                                .fill(ProjectPalette.color(at: index))
                                .frame(width: 30, height: 30)
                                .overlay {
                                    if index == colorIndex {
                                        Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
                                    }
                                }
                                .onTapGesture { colorIndex = index }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Icon") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 12)], spacing: 12) {
                        ForEach(Self.workspaceSymbols, id: \.self) { name in
                            Image(systemName: name)
                                .font(.title3)
                                .frame(width: 36, height: 36)
                                .foregroundStyle(symbol == name ? Color.white : .primary)
                                .background(Circle().fill(symbol == name ? ProjectPalette.color(at: colorIndex) : Color.secondary.opacity(0.12)))
                                .onTapGesture { symbol = name }
                        }
                    }
                    .padding(.vertical, 4)
                }

                if workspace != nil, let onDelete {
                    Section {
                        Button(role: .destructive) {
                            onDelete()
                            dismiss()
                        } label: {
                            Label("Delete workspace", systemImage: "trash").frame(maxWidth: .infinity)
                        }
                    } footer: {
                        Text("Projects in this workspace are kept and moved to “No workspace”.")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(workspace == nil ? "New Workspace" : "Edit Workspace")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(trimmedName.isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 460)
        #endif
    }

    private func save() {
        guard !trimmedName.isEmpty else { return }
        if let workspace {
            workspace.name = trimmedName
            workspace.slackTeamID = slackTeamID
            workspace.colorIndex = colorIndex
            workspace.symbol = symbol
        } else {
            let nextIndex = (workspaces.map(\.sortIndex).max() ?? 0) + 1
            let new = Workspace(name: trimmedName, slackTeamID: slackTeamID, colorIndex: colorIndex, symbol: symbol, sortIndex: nextIndex)
            context.insert(new)
            onCreate?(new)
        }
        dismiss()
    }
}
