import SwiftUI
import SwiftData

/// Create a new project (when `project == nil`) or edit an existing one.
struct ProjectEditView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var projects: [Project]

    let project: Project?
    var onDelete: (() -> Void)?
    /// Called with the freshly inserted project when creating a new one.
    var onCreate: ((Project) -> Void)?

    @State private var name: String
    @State private var colorIndex: Int
    @State private var symbol: String

    init(project: Project? = nil, onDelete: (() -> Void)? = nil, onCreate: ((Project) -> Void)? = nil) {
        self.project = project
        self.onDelete = onDelete
        self.onCreate = onCreate
        _name = State(initialValue: project?.name ?? "")
        _colorIndex = State(initialValue: project?.colorIndex ?? 0)
        _symbol = State(initialValue: project?.symbol ?? "folder")
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Project name", text: $name)
                }

                Section("Color") {
                    LazyVGrid(columns: swatchColumns, spacing: 12) {
                        ForEach(ProjectPalette.colors.indices, id: \.self) { index in
                            Circle()
                                .fill(ProjectPalette.color(at: index))
                                .frame(width: 30, height: 30)
                                .overlay {
                                    if index == colorIndex {
                                        Image(systemName: "checkmark")
                                            .font(.caption.bold())
                                            .foregroundStyle(.white)
                                    }
                                }
                                .overlay {
                                    Circle().strokeBorder(.primary.opacity(index == colorIndex ? 0.4 : 0), lineWidth: 2)
                                }
                                .onTapGesture { colorIndex = index }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Icon") {
                    LazyVGrid(columns: swatchColumns, spacing: 12) {
                        ForEach(ProjectPalette.symbols, id: \.self) { name in
                            Image(systemName: name)
                                .font(.title3)
                                .frame(width: 36, height: 36)
                                .foregroundStyle(symbol == name ? Color.white : .primary)
                                .background(
                                    Circle().fill(symbol == name ? ProjectPalette.color(at: colorIndex) : Color.secondary.opacity(0.12))
                                )
                                .onTapGesture { symbol = name }
                        }
                    }
                    .padding(.vertical, 4)
                }

                if project != nil, let onDelete {
                    Section {
                        Button(role: .destructive) {
                            onDelete()
                            dismiss()
                        } label: {
                            Label("Delete project", systemImage: "trash")
                                .frame(maxWidth: .infinity)
                        }
                    } footer: {
                        Text("Tasks in this project are kept and moved to All Tasks.")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(project == nil ? "New Project" : "Edit Project")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(trimmedName.isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 440)
        #endif
    }

    private var swatchColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 38), spacing: 12)]
    }

    private func save() {
        guard !trimmedName.isEmpty else { return }
        if let project {
            project.name = trimmedName
            project.colorIndex = colorIndex
            project.symbol = symbol
        } else {
            let nextIndex = (projects.map(\.sortIndex).max() ?? 0) + 1
            let newProject = Project(
                name: trimmedName,
                colorIndex: colorIndex,
                symbol: symbol,
                sortIndex: nextIndex
            )
            context.insert(newProject)
            onCreate?(newProject)
        }
        dismiss()
    }
}
