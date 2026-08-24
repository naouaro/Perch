#if os(macOS)
import SwiftUI
import AppKit
import SwiftData

// MARK: - Window manager

/// Owns the AppKit `NSWindow` behind the SwiftUI panel and implements the two
/// signature behaviors:
///
/// 1. **Always on top** — the window floats above every other app (including
///    full-screen apps) while "pinned".
/// 2. **Minimize in place** — shrinks to a small pill *at its current position*
///    instead of flying down to the Dock. Toggling back restores the exact
///    previous frame.
final class FloatingWindowManager: ObservableObject {
    @Published var isPinned = true
    @Published var isMinimized = false

    private weak var window: NSWindow?
    private var expandedFrame: NSRect?

    private let boardMinSize = NSSize(width: 320, height: 420)
    private let pillSize = NSSize(width: 260, height: 54)

    /// Called from the SwiftUI view once the backing window exists.
    func attach(_ window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        configure(window)
    }

    private func configure(_ w: NSWindow) {
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.styleMask.insert(.fullSizeContentView)

        // The system yellow "minimize" sends windows to the Dock — exactly what
        // we're replacing — so hide it (and zoom). Keep the red close button.
        w.standardWindowButton(.miniaturizeButton)?.isHidden = true
        w.standardWindowButton(.zoomButton)?.isHidden = true

        w.minSize = boardMinSize
        applyPinLevel(w)
    }

    private func applyPinLevel(_ w: NSWindow) {
        if isPinned {
            w.level = .floating
            // Show on every Space and stay above full-screen apps.
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            w.level = .normal
            w.collectionBehavior = [.fullScreenAuxiliary]
        }
    }

    func togglePin() {
        isPinned.toggle()
        if let w = window { applyPinLevel(w) }
    }

    /// Grow the panel (never shrink it) so a wide view like the team table has
    /// room. Keeps the top-left corner fixed, same as the minimize behavior.
    func grow(toAtLeast size: NSSize) {
        guard let window, !isMinimized else { return }
        var frame = window.frame
        guard frame.width < size.width || frame.height < size.height else { return }

        let newSize = NSSize(
            width: max(frame.width, size.width),
            height: max(frame.height, size.height)
        )
        frame.origin.y -= newSize.height - frame.height
        frame.size = newSize

        // Don't push the window off the right edge of its screen.
        if let visible = window.screen?.visibleFrame, frame.maxX > visible.maxX {
            frame.origin.x = max(visible.minX, visible.maxX - frame.width)
        }
        window.setFrame(frame, display: true, animate: true)
    }

    /// Shrink to a pill in place, or restore to the previous frame.
    func toggleMinimize() {
        guard let w = window else { return }
        if isMinimized {
            restore(w)
        } else {
            minimizeInPlace(w)
        }
    }

    private func minimizeInPlace(_ w: NSWindow) {
        expandedFrame = w.frame

        // Keep the window's top-left corner fixed. AppKit's origin is the
        // bottom-left, so the top edge is `maxY`.
        let topLeft = NSPoint(x: w.frame.minX, y: w.frame.maxY)
        let newOrigin = NSPoint(x: topLeft.x, y: topLeft.y - pillSize.height)
        let newFrame = NSRect(origin: newOrigin, size: pillSize)

        isMinimized = true
        // Lock the pill to a fixed size so it can't be resized while collapsed.
        w.minSize = pillSize
        w.maxSize = pillSize
        w.setFrame(newFrame, display: true, animate: true)
    }

    private func restore(_ w: NSWindow) {
        isMinimized = false
        w.minSize = boardMinSize
        w.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                           height: CGFloat.greatestFiniteMagnitude)
        if let frame = expandedFrame {
            w.setFrame(frame, display: true, animate: true)
        }
    }
}

// MARK: - Window accessor

/// Grabs the `NSWindow` hosting this SwiftUI content and hands it to the manager.
struct WindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window { onResolve(window) }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window { onResolve(window) }
    }
}

// MARK: - macOS shell

struct MacFloatingRoot: View {
    /// Enough room for the team table's five columns.
    private static let teamSize = NSSize(width: 860, height: 560)
    private static let meetingsSize = NSSize(width: 620, height: 640)
    private static let calendarSize = NSSize(width: 660, height: 720)

    @Environment(\.modelContext) private var context
    @StateObject private var manager = FloatingWindowManager()
    @Query(sort: [SortDescriptor(\Project.sortIndex)]) private var projects: [Project]
    @Query(sort: [SortDescriptor(\Workspace.sortIndex)]) private var workspaces: [Workspace]

    @State private var selectedProjectID: PersistentIdentifier?
    @State private var showingNewProject = false
    @State private var projectToEdit: Project?
    @State private var showingSettings = false
    @State private var showingNewWorkspace = false
    @State private var workspaceToEdit: Workspace?
    @State private var newProjectWorkspace: Workspace?
    @AppStorage("appSection") private var section: AppSection = .tasks

    private var selectedProject: Project? {
        guard let id = selectedProjectID else { return nil }
        return projects.first { $0.persistentModelID == id }
    }

    var body: some View {
        Group {
            if manager.isMinimized {
                MinimizedPill(manager: manager)
            } else {
                VStack(spacing: 0) {
                    FloatingTopBar(
                        manager: manager,
                        section: $section,
                        projects: projects,
                        workspaces: workspaces,
                        selectedProject: selectedProject,
                        onSelect: { selectedProjectID = $0?.persistentModelID },
                        onNewProject: { newProjectWorkspace = $0; showingNewProject = true },
                        onEditProject: { projectToEdit = $0 },
                        onDeleteProject: deleteProject,
                        onNewWorkspace: { showingNewWorkspace = true },
                        onEditWorkspace: { workspaceToEdit = $0 },
                        onSettings: { showingSettings = true }
                    )
                    switch section {
                    case .tasks:    BoardView(project: selectedProject)
                    case .team:     TeamView()
                    case .whatsapp: WhatsAppView()
                    case .meetings: MeetingsView()
                    case .calendar: CalendarView()
                    }
                }
                .onAppear { grow(for: section) }
                .onChange(of: section) { _, new in grow(for: new) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .background(WindowAccessor { manager.attach($0) })
        .sheet(isPresented: $showingNewProject) { ProjectEditView(initialWorkspace: newProjectWorkspace) }
        .sheet(item: $projectToEdit) { project in
            ProjectEditView(project: project) { deleteProject(project) }
        }
        .sheet(isPresented: $showingNewWorkspace) { WorkspaceEditView() }
        .sheet(item: $workspaceToEdit) { workspace in
            WorkspaceEditView(workspace: workspace) { context.delete(workspace) }
        }
        .sheet(isPresented: $showingSettings) { SlackAccountsView() }
    }

    /// Both wide tabs need more room than the task pill; meetings needs less
    /// width than the team table but more height for the week.
    private func grow(for section: AppSection) {
        switch section {
        case .tasks:    break
        case .team:     manager.grow(toAtLeast: Self.teamSize)
        case .whatsapp: manager.grow(toAtLeast: Self.teamSize)
        case .meetings: manager.grow(toAtLeast: Self.meetingsSize)
        case .calendar: manager.grow(toAtLeast: Self.calendarSize)
        }
    }

    private func deleteProject(_ project: Project) {
        if selectedProjectID == project.persistentModelID { selectedProjectID = nil }
        context.delete(project)
    }
}

/// Slim custom title bar (the standard one is hidden). Doubles as a drag handle;
/// hosts the project picker and the pin + minimize controls.
private struct FloatingTopBar: View {
    @ObservedObject var manager: FloatingWindowManager
    @Binding var section: AppSection
    let projects: [Project]
    let workspaces: [Workspace]
    let selectedProject: Project?
    let onSelect: (Project?) -> Void
    let onNewProject: (Workspace?) -> Void
    let onEditProject: (Project) -> Void
    let onDeleteProject: (Project) -> Void
    let onNewWorkspace: () -> Void
    let onEditWorkspace: (Workspace) -> Void
    let onSettings: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            // Leave room for the red close button on the left.
            Spacer().frame(width: 64)

            sectionPicker

            if section == .tasks {
                projectMenu
            } else {
                Text(section.title)
                    .font(.headline)
                    .lineLimit(1)
            }

            Spacer()

            Button(action: onSettings) {
                Image(systemName: "gearshape").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Settings — all connections and preferences")

            Button(action: manager.togglePin) {
                Image(systemName: manager.isPinned ? "pin.fill" : "pin")
                    .foregroundStyle(manager.isPinned ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .help(manager.isPinned ? "Floating on top — click to unpin" : "Pin on top of all apps")

            Button(action: manager.toggleMinimize) {
                Image(systemName: "minus.circle")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Minimize in place")
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(.bar)
    }

    /// Icon-only so the two tabs cost as little width as possible in the
    /// floating panel.
    private var sectionPicker: some View {
        Picker("Section", selection: $section) {
            ForEach(AppSection.allCases) { item in
                Image(systemName: item.symbol)
                    .help(item.title)
                    .tag(item)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    private var projectMenu: some View {
        Menu {
            Button { onSelect(nil) } label: {
                Label("All Tasks", systemImage: "tray.full")
            }

            // Each workspace is a submenu of its projects.
            ForEach(workspaces) { workspace in
                Menu {
                    ForEach(workspace.allProjects.sorted { $0.sortIndex < $1.sortIndex }) { project in
                        Button { onSelect(project) } label: {
                            Label(project.name, systemImage: project.symbol)
                        }
                    }
                    Divider()
                    Button { onNewProject(workspace) } label: {
                        Label("Add project…", systemImage: "plus")
                    }
                    Button { onEditWorkspace(workspace) } label: {
                        Label("Edit workspace…", systemImage: "pencil")
                    }
                } label: {
                    Label(workspace.name, systemImage: workspace.symbol)
                }
            }

            // Projects with no workspace.
            let ungrouped = projects.filter { $0.workspace == nil }
            if !ungrouped.isEmpty {
                Divider()
                ForEach(ungrouped) { project in
                    Button { onSelect(project) } label: {
                        Label(project.name, systemImage: project.symbol)
                    }
                }
            }

            Divider()
            Button { onNewProject(nil) } label: {
                Label("New Project…", systemImage: "plus")
            }
            Button { onNewWorkspace() } label: {
                Label("New Workspace…", systemImage: "building.2")
            }
            if let selected = selectedProject {
                Divider()
                Button { onEditProject(selected) } label: {
                    Label("Edit “\(selected.name)”…", systemImage: "pencil")
                }
                Button(role: .destructive) { onDeleteProject(selected) } label: {
                    Label("Delete “\(selected.name)”", systemImage: "trash")
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: selectedProject?.symbol ?? "tray.full")
                    .foregroundStyle(selectedProject?.color ?? Color.secondary)
                Text(selectedProject?.name ?? "All Tasks")
                    .font(.headline)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// The collapsed pill shown while minimized in place.
private struct MinimizedPill: View {
    @ObservedObject var manager: FloatingWindowManager
    @Query private var tasks: [TaskItem]
    @Query private var members: [TeamMember]
    @Query private var bookings: [MeetingBooking]
    @ObservedObject private var watcher = SlackWatcher.shared

    private var activeCount: Int { tasks.lazy.filter { !$0.isDone }.count }
    /// Parked work whose date has arrived.
    private var dueCount: Int { tasks.lazy.filter { $0.isOverdue }.count }
    private var unseenBookings: Int {
        bookings.lazy.filter(\.isUnseen).count
    }

    private var waitingCount: Int {
        members.lazy.filter { $0.waitingOnMe && $0.account?.isEnabled == true }.count
    }

    var body: some View {
        HStack(spacing: 10) {
            Spacer().frame(width: 56)   // room for close button

            Image(systemName: "checklist")
                .foregroundStyle(.tint)
            Text(activeCount == 0 ? "All clear" : "\(activeCount) active")
                .font(.callout.weight(.medium))
                .lineLimit(1)

            if waitingCount > 0 {
                Label("\(waitingCount)", systemImage: "hand.raised.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .help("\(waitingCount) teammate(s) waiting on you")
            }

            if dueCount > 0 {
                Label("\(dueCount)", systemImage: "hourglass.bottomhalf.filled")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red)
                    .help("\(dueCount) parked task(s) now due")
            }

            if watcher.pendingMessageCount > 0 {
                Label("\(watcher.pendingMessageCount)", systemImage: "bell.badge.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .help("\(watcher.pendingMessageCount) new Slack message(s) since the last read")
            }

            if unseenBookings > 0 {
                Label("\(unseenBookings)", systemImage: "calendar.badge.checkmark")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                    .help("\(unseenBookings) meeting request(s) handled for you")
            }

            Spacer()

            Button(action: manager.togglePin) {
                Image(systemName: manager.isPinned ? "pin.fill" : "pin")
                    .foregroundStyle(manager.isPinned ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .help("Pin on top")

            Button(action: manager.toggleMinimize) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Expand")
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.bar)
    }
}
#endif
