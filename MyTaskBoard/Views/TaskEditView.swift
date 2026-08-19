import SwiftUI
import SwiftData

/// Edit sheet for a single task: title, project, priority, due date, reminder,
/// delete. Scheduling of the local notification is refreshed when the sheet
/// closes so the pending reminder always matches the saved state.
struct TaskEditView: View {
    @Bindable var task: TaskItem
    var onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Query(sort: [SortDescriptor(\Project.sortIndex)]) private var projects: [Project]

    @State private var hasDueDate: Bool
    @State private var showingNewProject = false

    init(task: TaskItem, onDelete: @escaping () -> Void) {
        self.task = task
        self.onDelete = onDelete
        _hasDueDate = State(initialValue: task.dueDate != nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Task") {
                    TextField("What needs doing?", text: $task.title, axis: .vertical)
                        .font(.title3)
                        .lineLimit(2...5)
                }

                Section("Notes") {
                    ZStack(alignment: .topLeading) {
                        if task.notes.isEmpty {
                            Text("Add details, links, sub-steps…")
                                .foregroundStyle(.secondary)
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $task.notes)
                            .font(.body)
                            .frame(minHeight: 120)
                            .scrollContentBackground(.hidden)
                    }
                }

                Section("Project") {
                    Picker("Project", selection: projectBinding) {
                        Label("None", systemImage: "tray").tag(Optional<Project>.none)
                        ForEach(projects) { project in
                            Label(project.name, systemImage: project.symbol)
                                .tag(Optional(project))
                        }
                    }
                    Button {
                        showingNewProject = true
                    } label: {
                        Label("New Project…", systemImage: "plus.circle")
                    }
                }

                Section("Priority") {
                    Picker("Priority", selection: priorityBinding) {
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
                        .onChange(of: hasDueDate) { _, on in
                            task.dueDate = on ? (task.dueDate ?? defaultDueDate) : nil
                            if !on { task.hasReminder = false }
                        }

                    if hasDueDate {
                        DatePicker(
                            "Due",
                            selection: dueDateBinding,
                            displayedComponents: [.date, .hourAndMinute]
                        )

                        Toggle("Remind me", isOn: $task.hasReminder)
                            .onChange(of: task.hasReminder) { _, on in
                                if on { ReminderCenter.shared.requestAuthorizationIfNeeded() }
                            }

                        if task.hasReminder, let due = task.dueDate, due <= .now {
                            Label("Pick a future time to get a reminder.",
                                  systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Section {
                    Button(role: .destructive) {
                        onDelete()
                        dismiss()
                    } label: {
                        Label("Delete task", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                }
                if let report = task.completionReport, !report.isEmpty {
                    Section {
                        Text(report)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } header: {
                        Text("Completion report")
                    } footer: {
                        if let sent = task.completionNotifiedAt {
                            Text("Sent to \(task.requesterName ?? "them") on \(sent.formatted(date: .abbreviated, time: .shortened)).")
                        } else {
                            Text("Not sent on Slack.")
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Edit Task")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showingNewProject) {
                ProjectEditView(onCreate: { task.project = $0 })
            }
        }
        // Keep the scheduled notification in sync with the final saved state.
        .onDisappear { ReminderCenter.shared.refresh(for: task) }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 480, minHeight: 620, idealHeight: 680)
        #endif
    }

    private var defaultDueDate: Date {
        Calendar.current.date(byAdding: .hour, value: 1, to: .now) ?? .now
    }

    private var priorityBinding: Binding<Priority> {
        Binding(get: { task.priority }, set: { task.priority = $0 })
    }

    private var projectBinding: Binding<Project?> {
        Binding(get: { task.project }, set: { task.project = $0 })
    }

    private var dueDateBinding: Binding<Date> {
        Binding(get: { task.dueDate ?? defaultDueDate }, set: { task.dueDate = $0 })
    }
}
