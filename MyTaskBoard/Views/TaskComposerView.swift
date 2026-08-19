import SwiftUI
import SwiftData

/// Compose a brand-new task with all of its details up front — a large, legible
/// title + notes writing area, plus project, priority, due date and reminder —
/// and only insert it when you tap **Add**. A **New Project…** button lets you
/// create a project without leaving the form.
struct TaskComposerView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: [SortDescriptor(\Project.sortIndex)]) private var projects: [Project]
    @Query(sort: [SortDescriptor(\TaskItem.sortIndex)]) private var allTasks: [TaskItem]

    /// Pre-selected project (e.g. when adding from within a project's board).
    let defaultProject: Project?

    @State private var title = ""
    @State private var notes = ""
    @State private var project: Project?
    @State private var priority: Priority = .normal
    @State private var hasDueDate = false
    @State private var dueDate: Date
    @State private var hasReminder = false
    @State private var showingNewProject = false
    @FocusState private var titleFocused: Bool

    init(defaultProject: Project? = nil) {
        self.defaultProject = defaultProject
        _project = State(initialValue: defaultProject)
        _dueDate = State(initialValue: Calendar.current.date(byAdding: .hour, value: 1, to: .now) ?? .now)
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Task") {
                    TextField("What needs doing?", text: $title, axis: .vertical)
                        .font(.title3)
                        .lineLimit(2...5)
                        .focused($titleFocused)
                        .onSubmit(add)
                }

                Section("Notes") {
                    ZStack(alignment: .topLeading) {
                        if notes.isEmpty {
                            Text("Add details, links, sub-steps…")
                                .foregroundStyle(.secondary)
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $notes)
                            .font(.body)
                            .frame(minHeight: 120)
                            .scrollContentBackground(.hidden)
                    }
                }

                Section("Project") {
                    Picker("Project", selection: $project) {
                        Label("None", systemImage: "tray").tag(Optional<Project>.none)
                        ForEach(projects) { p in
                            Label(p.name, systemImage: p.symbol).tag(Optional(p))
                        }
                    }
                    Button {
                        showingNewProject = true
                    } label: {
                        Label("New Project…", systemImage: "plus.circle")
                    }
                }

                Section("Priority") {
                    Picker("Priority", selection: $priority) {
                        ForEach(Priority.allCases) { p in
                            Label(p.title, systemImage: p.symbol).tag(p)
                        }
                    }
                    #if os(iOS)
                    .pickerStyle(.segmented)
                    #endif
                }

                Section("Due date & reminder") {
                    Toggle("Set a due date", isOn: $hasDueDate.animation())
                    if hasDueDate {
                        DatePicker("Due", selection: $dueDate,
                                   displayedComponents: [.date, .hourAndMinute])
                        Toggle("Remind me", isOn: $hasReminder)
                            .onChange(of: hasReminder) { _, on in
                                if on { ReminderCenter.shared.requestAuthorizationIfNeeded() }
                            }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("New Task")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", action: add)
                        .buttonStyle(.borderedProminent)
                        .disabled(trimmedTitle.isEmpty)
                }
            }
            .sheet(isPresented: $showingNewProject) {
                ProjectEditView(onCreate: { project = $0 })
            }
        }
        .onAppear { titleFocused = true }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 480, minHeight: 620, idealHeight: 680)
        #endif
    }

    private func add() {
        guard !trimmedTitle.isEmpty else { return }
        let nextIndex = (allTasks.map(\.sortIndex).max() ?? 0) + 1
        let task = TaskItem(
            title: trimmedTitle,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            dueDate: hasDueDate ? dueDate : nil,
            priority: priority,
            sortIndex: nextIndex,
            project: project,
            hasReminder: hasDueDate && hasReminder
        )
        context.insert(task)
        ReminderCenter.shared.refresh(for: task)
        dismiss()
    }
}
