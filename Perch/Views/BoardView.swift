import SwiftUI
import SwiftData

/// The shared task board. Scoped to a `project` (or nil = All Tasks). Used
/// full-screen on iPhone/iPad and inside the floating panel on macOS.
struct BoardView: View {
    /// The project this board is showing, or nil for "All Tasks".
    var project: Project?

    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\TaskItem.sortIndex, order: .forward)])
    private var allTasks: [TaskItem]
    @Query(sort: [SortDescriptor(\Project.sortIndex)]) private var projects: [Project]

    @State private var filter: TaskFilter = .all
    @State private var editingTask: TaskItem?
    @State private var showingComposer = false
    @State private var completingTask: TaskItem?
    @AppStorage("sortMode") private var sortMode: SortMode = .manual

    // MARK: - Derived task lists

    /// Tasks that belong to the current scope (a project, or everything).
    private var scopedTasks: [TaskItem] {
        guard let project else { return allTasks }
        let id = project.persistentModelID
        return allTasks.filter { $0.project?.persistentModelID == id }
    }

    private var statusFiltered: [TaskItem] {
        switch filter {
        case .all:    return scopedTasks
        case .active: return scopedTasks.filter { !$0.isDone }
        case .done:   return scopedTasks.filter { $0.isDone }
        case .waiting:
            return scopedTasks.filter { !$0.isDone && $0.dueDate != nil }
        }
    }

    private var visibleTasks: [TaskItem] {
        // A dated list only makes sense in date order, so Waiting overrides
        // whatever sort is otherwise selected.
        if filter == .waiting {
            return statusFiltered.sorted {
                ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture)
            }
        }
        switch sortMode {
        case .manual:
            return statusFiltered   // already sorted by sortIndex via @Query
        case .priority:
            return statusFiltered.sorted {
                $0.priorityRaw != $1.priorityRaw
                    ? $0.priorityRaw > $1.priorityRaw
                    : $0.sortIndex < $1.sortIndex
            }
        case .dueDate:
            return statusFiltered.sorted { lhs, rhs in
                switch (lhs.dueDate, rhs.dueDate) {
                case let (l?, r?): return l < r
                case (_?, nil):    return true
                case (nil, _?):    return false
                case (nil, nil):   return lhs.sortIndex < rhs.sortIndex
                }
            }
        }
    }

    private var canReorder: Bool { sortMode == .manual && filter == .all }

    /// Overdue items in the Waiting list — the ones that have come back round.
    private var overdueWaiting: Int {
        scopedTasks.filter { !$0.isDone && $0.isOverdue }.count
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            addBar
            filterBar
            Divider()
            listOrEmpty
        }
        .background(platformBackground)
        .sheet(item: $editingTask) { task in
            TaskEditView(task: task) { delete(task) }
        }
        .sheet(isPresented: $showingComposer) {
            TaskComposerView(defaultProject: project)
        }
        .sheet(item: $completingTask) { task in
            CompleteTaskView(task: task)
        }
    }

    // MARK: - Add

    /// Opens the compose form so all details are chosen before the task exists.
    private var addBar: some View {
        Button {
            showingComposer = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill")
                    .foregroundStyle(.tint)
                    .font(.title3)
                Text("New Task")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Filter + sort

    private var filterBar: some View {
        HStack(spacing: 8) {
            Picker("Filter", selection: $filter) {
                ForEach(TaskFilter.allCases) { f in
                    Text(f.rawValue).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if overdueWaiting > 0 {
                Button {
                    filter = .waiting
                } label: {
                    Label("\(overdueWaiting)", systemImage: "exclamationmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                .help("\(overdueWaiting) parked task(s) now due")
            }

            Menu {
                Picker("Sort by", selection: $sortMode) {
                    ForEach(SortMode.allCases) { mode in
                        Label(mode.rawValue, systemImage: mode.symbol).tag(mode)
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Sort tasks")
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    // MARK: - List

    @ViewBuilder
    private var listOrEmpty: some View {
        if visibleTasks.isEmpty {
            emptyState
        } else {
            List {
                ForEach(visibleTasks) { task in
                    TaskRowView(task: task, showProject: project == nil, onToggle: { toggle(task) })
                        .contentShape(Rectangle())
                        .onTapGesture { editingTask = task }
                        .contextMenu { rowMenu(for: task) }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                delete(task)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
                .onDelete(perform: deleteAt)
                .if(canReorder) { $0.onMove(perform: move) }
            }
            .listStyle(.plain)
            #if os(iOS)
            .toolbar { EditButton() }
            #endif
        }
    }

    @ViewBuilder
    private func rowMenu(for task: TaskItem) -> some View {
        Menu("Priority") {
            ForEach(Priority.allCases.reversed()) { p in
                Button {
                    task.priority = p
                } label: {
                    Label(p.title, systemImage: p.symbol)
                }
            }
        }
        Menu("Move to Project") {
            Button {
                task.project = nil
            } label: {
                Label("None", systemImage: "tray")
            }
            ForEach(projects) { p in
                Button {
                    task.project = p
                } label: {
                    Label(p.name, systemImage: p.symbol)
                }
            }
        }
        Button {
            editingTask = task
        } label: {
            Label("Edit…", systemImage: "pencil")
        }
        Divider()
        Button(role: .destructive) {
            delete(task)
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: filter == .done ? "checklist.checked" : "checklist")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(emptyMessage)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var emptyMessage: String {
        switch filter {
        case .all:    return "No tasks yet.\nAdd one above to get started."
        case .active: return "Nothing active.\nEnjoy the calm 🌤"
        case .done:   return "No completed tasks yet."
        case .waiting:
            return "Nothing parked on a date.\nWhen a teammate commits to a time, it lands here."
        }
    }

    private var platformBackground: some ShapeStyle {
        #if os(macOS)
        return AnyShapeStyle(.background)
        #else
        return AnyShapeStyle(Color(.systemGroupedBackground))
        #endif
    }

    // MARK: - Actions

    private func toggle(_ task: TaskItem) {
        // Closing a task someone is waiting on owes them an update, so collect
        // the report first rather than silently ticking it off.
        if !task.isDone, task.hasRequester, task.completionNotifiedAt == nil {
            completingTask = task
            return
        }
        withAnimation { task.isDone.toggle() }
        ReminderCenter.shared.refresh(for: task)
    }

    private func delete(_ task: TaskItem) {
        ReminderCenter.shared.cancel(for: task)
        withAnimation { context.delete(task) }
    }

    private func deleteAt(_ offsets: IndexSet) {
        withAnimation {
            for index in offsets {
                let task = visibleTasks[index]
                ReminderCenter.shared.cancel(for: task)
                context.delete(task)
            }
        }
    }

    private func move(from source: IndexSet, to destination: Int) {
        var reordered = visibleTasks
        reordered.move(fromOffsets: source, toOffset: destination)
        for (index, task) in reordered.enumerated() {
            task.sortIndex = Double(index)
        }
    }
}

/// Conditionally apply a modifier (used so `.onMove` only exists when reordering
/// is valid — manual sort, unfiltered view).
extension View {
    @ViewBuilder
    func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
        if condition { transform(self) } else { self }
    }
}
