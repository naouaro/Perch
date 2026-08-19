import SwiftUI

struct TaskRowView: View {
    let task: TaskItem
    /// Show the project chip (true when the board isn't already scoped to one).
    var showProject: Bool = false
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onToggle) {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(task.isDone ? Color.green : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .strikethrough(task.isDone, color: .secondary)
                    .foregroundStyle(task.isDone ? .secondary : .primary)
                    .lineLimit(2)

                if !task.notes.isEmpty {
                    Text(task.notes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 8) {
                    if let due = task.dueDate {
                        Label {
                            Text(due.formatted(date: .abbreviated, time: .shortened))
                        } icon: {
                            Image(systemName: task.hasReminder ? "bell.fill" : "calendar")
                        }
                        .font(.caption)
                        .foregroundStyle(task.isOverdue ? Color.red : .secondary)
                    }

                    if showProject, let project = task.project {
                        Label(project.name, systemImage: project.symbol)
                            .font(.caption)
                            .foregroundStyle(project.color)
                            .lineLimit(1)
                    }

                    if task.autoCreated {
                        Image(systemName: "sparkles")
                            .font(.caption2)
                            .foregroundStyle(.purple)
                            .help("Created automatically from the Slack analysis")
                    }

                    // Who this task connects to, and whether they've been told.
                    if let requester = task.requesterName {
                        Label {
                            Text(requester)
                        } icon: {
                            Image(systemName: task.completionNotifiedAt != nil
                                  ? "checkmark.bubble.fill" : "hand.raised.fill")
                        }
                        .font(.caption)
                        .foregroundStyle(task.completionNotifiedAt != nil ? Color.green : Color.orange)
                        .lineLimit(1)
                        .help(task.completionNotifiedAt != nil
                              ? "\(requester) has been sent the completion update"
                              : "\(requester) is waiting on this")
                    } else if let assignee = task.assigneeName {
                        Label(assignee, systemImage: "person.crop.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 4)

            if task.priority != .normal {
                Image(systemName: task.priority.symbol)
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(task.priority.color, in: Circle())
            }
        }
        .padding(.vertical, 4)
    }
}
