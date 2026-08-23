import SwiftUI
import SwiftData

/// The team read-out as a real table: one row per teammate, sortable columns,
/// and a per-row action so a status can be turned into work.
///
/// Hand-built rather than SwiftUI's `Table` so the same code runs on iPhone,
/// and so columns can drop out gracefully when the panel is narrow.
struct TeamTableView: View {
    let members: [TeamMember]
    /// Open (not done) tasks assigned *to* each teammate.
    let openTasks: [String: Int]
    /// Open follow-up tasks *you* own on each teammate's behalf.
    let openFollowUps: [String: Int]
    /// Upcoming booked meetings, by Slack user ID.
    let scheduled: [String: MeetingBooking]
    /// Slack user IDs with a "done" message currently in flight.
    let sendingDone: Set<String>
    let onSelect: (TeamMember) -> Void
    let onFollowUp: (TeamMember) -> Void
    let onAssign: (TeamMember) -> Void
    let onMarkDone: (TeamMember) -> Void
    let onSchedule: (TeamMember) -> Void
    /// Slack user IDs with a check-in message in flight.
    let sendingCheckIn: Set<String>
    let onCheckIn: (TeamMember) -> Void
    let sendingEta: Set<String>
    let onAskEta: (TeamMember) -> Void

    @State private var sort: SortColumn = .status
    @State private var ascending = true
    @State private var hovered: PersistentIdentifier?

    enum SortColumn: String, CaseIterable {
        case name, lastActive, task, status, workload

        var title: String {
            switch self {
            case .name:       return "Name"
            case .lastActive: return "Last active"
            case .task:       return "Task"
            case .status:     return "Status"
            case .workload:   return "Load"
            }
        }
    }

    private var sorted: [TeamMember] {
        let rows = members.sorted { lhs, rhs in
            switch sort {
            case .name:
                return lhs.bestName.localizedCaseInsensitiveCompare(rhs.bestName) == .orderedAscending
            case .lastActive:
                return (lhs.lastMessageAt ?? .distantPast) > (rhs.lastMessageAt ?? .distantPast)
            case .task:
                return lhs.headline.localizedCaseInsensitiveCompare(rhs.headline) == .orderedAscending
            case .status:
                return lhs.status.sortRank != rhs.status.sortRank
                    ? lhs.status.sortRank < rhs.status.sortRank
                    : lhs.bestName.localizedCaseInsensitiveCompare(rhs.bestName) == .orderedAscending
            case .workload:
                let left = openTasks[lhs.slackUserID] ?? 0
                let right = openTasks[rhs.slackUserID] ?? 0
                return left != right
                    ? left < right
                    : lhs.bestName.localizedCaseInsensitiveCompare(rhs.bestName) == .orderedAscending
            }
        }
        return ascending ? rows : rows.reversed()
    }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 640
            VStack(spacing: 0) {
                header(compact: compact)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(sorted.enumerated()), id: \.element.id) { index, member in
                            row(member, compact: compact, isEven: index.isMultiple(of: 2))
                            Divider().opacity(0.4)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Header

    private func header(compact: Bool) -> some View {
        HStack(spacing: Layout.gutter) {
            headerCell(.name).frame(minWidth: Layout.nameMin, alignment: .leading)
            if !compact {
                headerCell(.lastActive).frame(width: Layout.date, alignment: .leading)
            }
            headerCell(.task)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
            headerCell(.status).frame(width: compact ? Layout.statusCompact : Layout.status, alignment: .leading)
            if !compact {
                headerCell(.workload).frame(width: Layout.load, alignment: .leading)
            }
            Text("Action")
                .frame(width: compact ? Layout.actionCompact : Layout.action, alignment: .trailing)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
        .textCase(.uppercase)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func headerCell(_ column: SortColumn) -> some View {
        Button {
            if sort == column { ascending.toggle() } else { sort = column; ascending = true }
        } label: {
            HStack(spacing: 3) {
                Text(column.title)
                if sort == column {
                    Image(systemName: ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Row

    private func row(_ member: TeamMember, compact: Bool, isEven: Bool) -> some View {
        HStack(spacing: Layout.gutter) {
            // Name
            HStack(spacing: 8) {
                MemberAvatarView(member: member, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(member.bestName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if !compact, let promised = member.promisedAt {
                        Label(
                            promised.formatted(.dateTime.weekday(.abbreviated).hour().minute()),
                            systemImage: member.promisedKind.symbol
                        )
                        .font(.caption2)
                        .foregroundStyle(promised < .now ? Color.red : Color.purple)
                        .help(member.promisedQuote.isEmpty
                              ? "They said they'd \(member.promisedKind.verb) then"
                              : "They \(member.promisedKind.verb) then — \"\(member.promisedQuote)\"")
                    } else if !compact, let asked = member.lastCheckInAt,
                       Date().timeIntervalSince(asked) < 48 * 3600 {
                        Text("asked \(Self.relative.localizedString(for: asked, relativeTo: .now))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    } else if compact, let date = member.lastMessageAt {
                        Text(Self.relative.localizedString(for: date, relativeTo: .now))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(minWidth: Layout.nameMin, alignment: .leading)

            // Last active — plus whether you've written since, which is the
            // single fact that decides "am I still on the hook?".
            if !compact {
                VStack(alignment: .leading, spacing: 1) {
                    Text(member.lastMessageAt.map { Self.relative.localizedString(for: $0, relativeTo: .now) } ?? "—")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if let mine = member.lastReplyFromMeAt,
                       member.lastMessageAt.map({ mine > $0 }) ?? true {
                        Label {
                            Text(Self.relative.localizedString(for: mine, relativeTo: .now))
                                .monospacedDigit()
                        } icon: {
                            Image(systemName: "arrowshape.turn.up.left.fill")
                        }
                        .font(.caption2)
                        .foregroundStyle(.green)
                        .help("You replied after their last message")
                    }
                }
                .frame(width: Layout.date, alignment: .leading)
            }

            // Task
            VStack(alignment: .leading, spacing: 1) {
                Text(member.headline.isEmpty ? "—" : member.headline)
                    .font(.subheadline)
                    .lineLimit(1)
                if !compact, let booking = scheduled[member.slackUserID], let start = booking.start {
                    Label(
                        start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()),
                        systemImage: "calendar"
                    )
                    .font(.caption)
                    .foregroundStyle(Color.indigo)
                    .lineLimit(1)
                } else if !compact, !member.detail.isEmpty {
                    Text(member.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            // The status column always shows the member's real status — the
            // same one the detail view shows — so the two never disagree. A
            // booked meeting is the one thing that genuinely overrides it
            // ("Scheduled"). "On it" is about *your* action, not their status,
            // so it rides alongside as a small marker rather than masking it.
            Group {
                if let booking = scheduled[member.slackUserID] {
                    ScheduledPill(booking: booking, compact: compact)
                } else {
                    HStack(spacing: 5) {
                        StatusPill(status: member.status, compact: compact)
                        if !compact, member.waitingOnMe, (openFollowUps[member.slackUserID] ?? 0) > 0 {
                            OnItPill(count: openFollowUps[member.slackUserID] ?? 0, compact: true)
                        }
                    }
                }
            }
            .frame(width: compact ? Layout.statusCompact : Layout.status, alignment: .leading)

            // Workload
            if !compact {
                WorkloadBadge(openCount: openTasks[member.slackUserID] ?? 0)
                    .frame(width: Layout.load, alignment: .leading)
            }

            // Action
            actionCell(member, compact: compact)
                .frame(width: compact ? Layout.actionCompact : Layout.action, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(rowBackground(member, isEven: isEven))
        .contentShape(Rectangle())
        .onTapGesture { onSelect(member) }
        #if os(macOS)
        .onHover { hovering in hovered = hovering ? member.id : (hovered == member.id ? nil : hovered) }
        #endif
    }

    private func rowBackground(_ member: TeamMember, isEven: Bool) -> some View {
        ZStack {
            if isEven { Color.primary.opacity(0.025) }
            if hovered == member.id { Color.accentColor.opacity(0.07) }
            // A thin leading rule makes the rows that need you scannable at a
            // glance without shouting.
            if member.waitingOnMe {
                HStack {
                    Rectangle()
                        .fill(MemberStatus.waitingOnYou.color)
                        .frame(width: 2.5)
                    Spacer()
                }
            }
        }
    }

    /// The primary button follows what the row actually needs: close it out,
    /// pick it up, or hand something over.
    @ViewBuilder
    private func actionCell(_ member: TeamMember, compact: Bool) -> some View {
        let isSending = sendingDone.contains(member.slackUserID)
        let isFree = (openTasks[member.slackUserID] ?? 0) == 0 && member.status == .available

        HStack(spacing: 4) {
            if !compact {
                if let booking = scheduled[member.slackUserID],
                   let link = booking.meetLink, let url = URL(string: link) {
                    Link(destination: url) {
                        Label("Join", systemImage: "video.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(booking.start.map {
                        "Meeting at " + $0.formatted(date: .abbreviated, time: .shortened)
                    } ?? "Join the meeting")
                } else if member.status == .unknown && !member.waitingOnMe {
                    Button {
                        onCheckIn(member)
                    } label: {
                        HStack(spacing: 4) {
                            if sendingCheckIn.contains(member.slackUserID) {
                                ProgressView().controlSize(.small)
                            }
                            Text(sendingCheckIn.contains(member.slackUserID) ? "Asking" : "Ask")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(sendingCheckIn.contains(member.slackUserID))
                    .help("Ask what they're working on and whether they have capacity")
                } else if member.wantsMeeting {
                    // They asked for time — offering it is the useful move.
                    Button("Schedule") { onSchedule(member) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .help("Find the first free slot and send them the invite")
                } else if member.waitingOnMe {
                    Button {
                        onMarkDone(member)
                    } label: {
                        HStack(spacing: 4) {
                            if isSending {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "checkmark")
                            }
                            Text(isSending ? "Sending" : "Done")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isSending)
                    .help("Tell them it's done and clear the request — no task created")
                } else {
                    Button(isFree ? "Assign" : "Follow up") {
                        isFree ? onAssign(member) : onFollowUp(member)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            Menu {
                Button {
                    onAskEta(member)
                } label: {
                    Label(
                        member.lastEtaAskAt == nil ? "Ask how long it'll take…" : "Ask for an ETA again…",
                        systemImage: "hourglass"
                    )
                }
                .disabled(sendingEta.contains(member.slackUserID))
                Button {
                    onCheckIn(member)
                } label: {
                    Label(
                        checkInLabel(for: member),
                        systemImage: "questionmark.bubble"
                    )
                }
                .disabled(sendingCheckIn.contains(member.slackUserID))
                Button {
                    onSchedule(member)
                } label: {
                    Label("Schedule a meeting…", systemImage: "calendar.badge.plus")
                }
                if member.waitingOnMe {
                    Button {
                        onMarkDone(member)
                    } label: {
                        Label("Mark done & tell them", systemImage: "checkmark.circle")
                    }
                }
                Button {
                    onAssign(member)
                } label: {
                    Label("Assign work…", systemImage: "person.badge.plus")
                }
                Button {
                    onFollowUp(member)
                } label: {
                    Label("Follow up…", systemImage: "arrowshape.turn.up.left")
                }
                Button {
                    onSelect(member)
                } label: {
                    Label("View details", systemImage: "info.circle")
                }
                if let url = member.slackURL {
                    Link(destination: url) {
                        Label("Open in Slack", systemImage: "arrow.up.forward.app")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    /// Names the last check-in in the menu so you don't ask twice by accident.
    private func checkInLabel(for member: TeamMember) -> String {
        guard let asked = member.lastCheckInAt,
              Date().timeIntervalSince(asked) < 48 * 3600 else {
            return "Ask what they're on…"
        }
        return "Ask again (asked \(Self.relative.localizedString(for: asked, relativeTo: .now)))"
    }

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private enum Layout {
        static let gutter: CGFloat = 12
        static let nameMin: CGFloat = 150
        static let date: CGFloat = 92
        static let status: CGFloat = 164
        static let statusCompact: CGFloat = 34
        static let load: CGFloat = 74
        static let action: CGFloat = 122
        static let actionCompact: CGFloat = 28
    }
}

/// Shown once a meeting is on the calendar. Outranks every other state: the
/// question of what they need from you has been answered with a time.
struct ScheduledPill: View {
    let booking: MeetingBooking
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "calendar.badge.checkmark")
                .font(.system(size: 9, weight: .semibold))
            if !compact {
                Text("Scheduled")
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.indigo.opacity(0.15)))
        .overlay(Capsule().strokeBorder(Color.indigo.opacity(0.3), lineWidth: 0.5))
        .foregroundStyle(Color.indigo)
        .help(booking.start.map {
            "Meeting " + $0.formatted(date: .abbreviated, time: .shortened)
        } ?? "Meeting scheduled")
    }
}

/// Shown in place of "Waiting on you" once you've created a task for it, so a
/// handled request stops reading like an outstanding one.
struct OnItPill: View {
    let count: Int
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "figure.walk.motion")
                .font(.system(size: 9, weight: .semibold))
            if !compact {
                Text(count > 1 ? "On it (\(count))" : "On it")
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.indigo.opacity(0.15)))
        .overlay(Capsule().strokeBorder(Color.indigo.opacity(0.3), lineWidth: 0.5))
        .foregroundStyle(Color.indigo)
        .help("You have \(count) open task(s) for this person")
    }
}

/// How much is already on someone's plate — the thing that decides whether
/// they can take more.
struct WorkloadBadge: View {
    let openCount: Int

    var body: some View {
        if openCount == 0 {
            Text("Free")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.mint)
        } else {
            HStack(spacing: 3) {
                Image(systemName: "checklist")
                    .font(.system(size: 9))
                Text("\(openCount)")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
            }
            .foregroundStyle(.secondary)
            .help("\(openCount) open task(s) assigned")
        }
    }
}

/// Status as a tinted capsule — icon-only when there's no room for the label.
struct StatusPill: View {
    let status: MemberStatus
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: status.symbol)
                .font(.system(size: 9, weight: .semibold))
            if !compact {
                Text(status.title)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(status.color.opacity(0.15)))
        .overlay(Capsule().strokeBorder(status.color.opacity(0.28), lineWidth: 0.5))
        .foregroundStyle(status.color)
        .help(status.title)
    }
}
