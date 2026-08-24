#if os(iOS)
import SwiftUI
import SwiftData

/// Which sidebar entry is selected. Uses `PersistentIdentifier` (Hashable &
/// stable) rather than the model object so selection survives view updates.
enum ProjectSelection: Hashable {
    case all
    case team
    case whatsapp
    case meetings
    case calendar
    case project(PersistentIdentifier)
}

/// iPhone / iPad shell: projects sidebar + board detail.
struct MobileRootView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\Project.sortIndex)]) private var projects: [Project]
    @Query(sort: [SortDescriptor(\Workspace.sortIndex)]) private var workspaces: [Workspace]
    @Query private var allTasks: [TaskItem]
    @Query private var teamMembers: [TeamMember]

    @State private var selection: ProjectSelection? = .all
    @State private var showingNewProject = false
    @State private var showingSettings = false
    @State private var projectToEdit: Project?
    @State private var showingNewWorkspace = false
    @State private var workspaceToEdit: Workspace?
    @State private var newProjectWorkspace: Workspace?

    private var selectedProject: Project? {
        if case .project(let id) = selection {
            return projects.first { $0.persistentModelID == id }
        }
        return nil
    }

    private var allActiveCount: Int { allTasks.lazy.filter { !$0.isDone }.count }

    private var waitingOnMeCount: Int {
        teamMembers.lazy.filter { $0.waitingOnMe && $0.account?.isEnabled == true }.count
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    NavigationLink(value: ProjectSelection.all) {
                        Label("All Tasks", systemImage: "tray.full")
                            .badge(allActiveCount)
                    }
                    NavigationLink(value: ProjectSelection.team) {
                        Label("Team", systemImage: "person.2")
                            .badge(waitingOnMeCount)
                    }
                    // The WhatsApp source lives on the Mac (Baileys can't run on
                    // iOS). App Store builds omit the tab entirely — the phone is
                    // a task/team reflection, not a WhatsApp surface — which keeps
                    // review clear of unofficial-access concerns. Personal iOS
                    // builds (Debug) keep it to view synced WhatsApp status.
                    #if !PERCH_APPSTORE
                    NavigationLink(value: ProjectSelection.whatsapp) {
                        Label("WhatsApp", systemImage: "bubble.left.and.text.bubble.right")
                    }
                    #endif
                    NavigationLink(value: ProjectSelection.meetings) {
                        Label("Meetings", systemImage: "clock")
                    }
                    NavigationLink(value: ProjectSelection.calendar) {
                        Label("Calendar", systemImage: "calendar")
                    }
                }

                // Each workspace and the projects it owns.
                ForEach(workspaces) { workspace in
                    Section {
                        ForEach(workspace.allProjects.sorted { $0.sortIndex < $1.sortIndex }) { project in
                            projectLink(project)
                        }
                        Button {
                            newProjectWorkspace = workspace
                            showingNewProject = true
                        } label: {
                            Label("Add project", systemImage: "plus")
                                .font(.caption)
                        }
                    } header: {
                        HStack {
                            Label(workspace.name, systemImage: workspace.symbol)
                                .foregroundStyle(workspace.color)
                            Spacer()
                            Button {
                                workspaceToEdit = workspace
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                        }
                    }
                }

                // Projects not in any workspace.
                let ungrouped = projects.filter { $0.workspace == nil }
                if !ungrouped.isEmpty {
                    Section(workspaces.isEmpty ? "Projects" : "No workspace") {
                        ForEach(ungrouped) { projectLink($0) }
                    }
                }

                Section {
                    Button {
                        showingNewWorkspace = true
                    } label: {
                        Label("New Workspace", systemImage: "building.2")
                    }
                    Button {
                        newProjectWorkspace = nil
                        showingNewProject = true
                    } label: {
                        Label("New Project", systemImage: "plus.circle")
                    }
                }
            }
            .navigationTitle("My Task Board")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
        } detail: {
            NavigationStack {
                if selection == .team {
                    TeamView()
                        .navigationTitle("Team")
                        .navigationBarTitleDisplayMode(.inline)
                } else if selection == .whatsapp {
                    // Unreachable in App Store builds (the sidebar entry is
                    // compiled out); kept for personal iOS builds.
                    WhatsAppView()
                        .navigationTitle("WhatsApp")
                        .navigationBarTitleDisplayMode(.inline)
                } else if selection == .meetings {
                    MeetingsView()
                        .navigationTitle("Meetings")
                        .navigationBarTitleDisplayMode(.inline)
                } else if selection == .calendar {
                    CalendarView()
                        .navigationTitle("Calendar")
                        .navigationBarTitleDisplayMode(.inline)
                } else {
                    BoardView(project: selectedProject)
                        .navigationTitle(selectedProject?.name ?? "All Tasks")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .sheet(isPresented: $showingSettings) {
            SlackAccountsView()
        }
        .sheet(isPresented: $showingNewProject) {
            ProjectEditView(initialWorkspace: newProjectWorkspace)
        }
        .sheet(item: $projectToEdit) { project in
            ProjectEditView(project: project) { deleteProject(project) }
        }
        .sheet(isPresented: $showingNewWorkspace) {
            WorkspaceEditView()
        }
        .sheet(item: $workspaceToEdit) { workspace in
            WorkspaceEditView(workspace: workspace) { context.delete(workspace) }
        }
    }

    @ViewBuilder
    private func projectLink(_ project: Project) -> some View {
        NavigationLink(value: ProjectSelection.project(project.persistentModelID)) {
            Label {
                Text(project.name)
            } icon: {
                Image(systemName: project.symbol).foregroundStyle(project.color)
            }
            .badge(project.activeCount)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                deleteProject(project)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                projectToEdit = project
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .tint(.orange)
        }
    }

    private func deleteProject(_ project: Project) {
        if selectedProject?.persistentModelID == project.persistentModelID {
            selection = .all
        }
        context.delete(project)
    }
}
#endif
