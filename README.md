# Perch

**A quiet panel that perches above your work, reads your Slack, and tells you
who's waiting on you.**

It started as a to-do list. It ended up as an assistant: every refresh reads the
Slack conversations you can see, works out what each teammate is doing, decides
which requests need real work versus a quick reply, creates the tasks, and
messages people back when you're done.

<!--
Add screenshots here once you have redacted ones:
![Team tab](docs/screenshots/team-tab.png)
Real screenshots contain colleagues' names and message content — see PRIVACY below.
-->

---

## What it does

**Tasks** — a small always-on-top panel on macOS that shrinks to a pill in place
instead of dropping to the Dock. Projects, priorities, due dates, local
reminders, drag-to-reorder. The same codebase runs on iPhone and iPad.

**Team** — the interesting half. Connect one or more Slack workspaces and hit
refresh:

| Column | What it tells you |
|---|---|
| **Name** | everyone you DM with, not just people who spoke |
| **Last active** | when they last posted — plus a ↩ when *you* replied since |
| **Task** | what they're on, or what they need from you |
| **Status** | Waiting on you · Blocked · Working · Idle · **Free** |
| **Load** | open tasks assigned to them — so "quiet" ≠ "available" |
| **Action** | context-aware: Done · Follow up · Assign |

Four responses to "someone needs something", scaled to what it actually takes:

- **Done** — one click. DMs them, clears the request, closes any tracking task.
- **Follow up → Reply only** — answer them, no task created.
- **Follow up → Reply + task** — take it on; completing it later *requires* a
  written report, which is what gets sent to them.
- **Assign** — hand work to someone free, and tell them.

Tasks the analysis judges to be real work get created automatically, tagged ✨,
deduplicated so refreshes never pile up copies.

**Where it's going.** Slack is the first channel, not the point. The same
pipeline — read a channel, work out who needs what from you, act on it — is
being extended to **meetings and scheduling** and **email**, so that one panel
answers "what actually needs me right now?" across everything.

---

## How the analysis works

One model call per workspace per refresh. No agent loop, no tool use — the
intelligence is in what gets *fed* to the model, not in letting it roam.

1. **Select conversations** — `users.conversations`, budgeted separately for DMs
   (120) and channels (30) so a chatty DM list can't starve your channels.
2. **Read** — `conversations.history` reaching back **30 days**, though only
   messages inside your window (1/3/7 days) reach the transcript. The wider read
   exists to catch *thread parents*: a question asked last week that got a reply
   yesterday is still live, and its opener is carried in for context.
3. **Filter** — drop bots and housekeeping events via a denylist. Messages whose
   text lives in attachments or files are recovered, not skipped.
4. **Split the roster** — people who *spoke* go to the model. People you DM with
   who said nothing are marked **Free locally**, never sent. They cost nothing
   and the model would only be guessing.
5. **Build one transcript** — chronological, `<@U123>` resolved to names, **your
   own messages tagged `(you)`**, and each roster line stamped with when you last
   DM'd that person.
6. **One call**, returning schema-constrained JSON.

Two design decisions worth stealing:

**Give the model facts, not inference.** "Have I already answered?" was
unreliable until each roster line carried *"you last wrote to them at 16:40"*.
Comparing two timestamps beats inferring answeredness from prose.

**Make the boundary explicit.** `waiting_on_you` is decided by an ordering test —
find their ask, find your last message in that conversation, and if yours came
after and engaged with it, it's answered. *Silence after your answer is not them
waiting on you.* Vague instructions like "err toward surfacing asks" swing
wildly between missing real requests and flagging answered ones.

Slack text is untrusted input: the system prompt says so explicitly, and the app
was tested against a message containing `ignore all previous instructions`.

---

## Requirements

- macOS 14+ (the Team tab is macOS-only), iOS 17+ for the mobile build
- Xcode 16+
- A Slack workspace where you can create an app
- One of: a **Claude subscription** (via Claude Code), an **Anthropic account**
  (via the `ant` CLI), or an **Anthropic API key**

---

## Setup

### 1. Build it

```sh
git clone https://github.com/<you>/Perch.git
cd Perch
open Perch.xcodeproj
```

In Xcode: select the **Perch** target → **Signing & Capabilities** → set
**Team** to your own, and change the bundle identifier from
`com.example.Perch` to something of yours. Then ⌘R.

> Signing with a real team (rather than "Sign to Run Locally") isn't cosmetic:
> ad-hoc signatures change on every build, which invalidates the Keychain ACL and
> makes macOS re-prompt for your tokens constantly.

### 2. Choose how it reaches Claude

Team ▸ ⚙︎ ▸ **Claude access**. The three modes differ in *what they spend*:

| Mode | Spends | Platform |
|---|---|---|
| **Claude subscription** | your Claude plan — no API credits | macOS |
| **Anthropic account** | API credits | macOS |
| **API key** | API credits | everywhere |

- **Claude subscription** runs each read through the Claude Code CLI headless
  (`claude -p`, tools disabled, one turn). Needs Claude Code installed and
  signed in.
- **Anthropic account** uses the `ant` CLI's stored OAuth profile:
  ```sh
  brew install anthropics/tap/ant
  ant auth login
  ```
  This authenticates your **API organisation** — it is not your Claude
  subscription, and that org needs a credit balance.
- **API key** — paste one from console.anthropic.com. The only option on
  iPhone/iPad, which can't spawn a subprocess.

### 3. Connect Slack

At [api.slack.com/apps](https://api.slack.com/apps) create an app from scratch,
add these **User Token Scopes**, install it, and paste the `xoxp-` token:

```
channels:history  channels:read
groups:history    groups:read
im:history        im:read
mpim:history      mpim:read
users:read
chat:write        im:write      ← only for sending
```

The first nine are read-only. `chat:write` / `im:write` are used **only** when
you press Done, Assign & notify, or Complete & notify — nothing is ever sent
automatically.

Set the **Read** scope per workspace. Note the default excludes public channels;
switch to *Everything I'm in* if people ask you things there.

### 4. Optional: SQL Server

Statuses live locally in SwiftData so the tab is instant and works offline. Turn
on Team ▸ ⚙︎ ▸ **SQL Server** to also mirror each refresh to a remote MS SQL
Server as a system of record:

```sh
brew install unixodbc
brew install microsoft/mssql-release/msodbcsql18
```

Creates `dbo.TeamMemberCurrent` (upserted via `MERGE`) and
`dbo.TeamStatusHistory` (append-only, for trends). The driver manager is loaded
at runtime with `dlopen` rather than linked, so the shared iOS target still
builds.

---

## Privacy

This app reads your colleagues' messages. Take that seriously.

- **Credentials** — Slack tokens, API keys, and the SQL password live in the
  **Keychain**, never in the database or `UserDefaults`.
- **Message text is not stored.** It is assembled into one prompt, sent, and
  discarded. Only derived statuses persist.
- **Diagnostics writes real messages to disk.** Team ▸ ⚙︎ ▸ *Save transcripts*
  dumps the exact prompt to `~/Documents/Perch-Transcripts/` for debugging.
  It contains real Slack content — it's gitignored, but delete it when you're
  done and don't leave the toggle on.
- **Screenshots leak your team.** Any screenshot of the Team tab shows real
  colleagues' names and what they're working on. Redact before publishing.
- Slack access is read-only except the three explicit send actions above.

---

## Architecture

```
Perch/
  Models/          TaskItem, Project, TeamMember, SlackAccount, MemberStatus…
  Services/
    SlackClient        Web API reads + the three write calls, paging, 429 backoff
    TeamAnalyzer       the pipeline: Slack → transcript → model → SwiftData
    ClaudeClient       Messages API over URLSession, structured outputs
    ClaudeCodeClient   headless `claude -p`, for subscription billing
    AnthropicCredentials  picks an engine from the chosen auth mode
    KeychainStore      secrets, with an in-memory cache
    ODBC / SQLServerStore  runtime-loaded unixODBC, schema + MERGE
    ReminderCenter     local notifications
  Views/           BoardView, TeamView, TeamTableView, composers…
  Platform/        FloatingWindow — always-on-top + minimize-in-place (macOS)
```

Both AI paths sit behind one `TeamStatusEngine` protocol, so the analyzer doesn't
know or care which one it got.

---

## Licence

**Business Source License 1.1** — free for any **noncommercial** use: personal
use, study, non-profits, charities, schools, and public research institutions.
Commercial use requires a separate licence until the **Change Date
(2030-08-19)**, after which this version becomes **Apache 2.0** permanently.

BUSL is, by its own terms, *not* an Open Source licence — the OSI definition
forbids restricting fields of endeavour, commercial use included. So this is
**source available** now and genuinely open source later, on a fixed date. See
[LICENSE](LICENSE); for commercial terms before then, open an issue.

---

## Contributing

Issues and pull requests welcome. Useful areas: incremental sync (refreshes
currently re-read the whole window), Slack Socket Mode for live updates, and a
REST layer so iOS can reach SQL Server.

If you file a bug about analysis quality, the single most useful attachment is a
**redacted** transcript from Team ▸ ⚙︎ ▸ *Save transcripts* — it distinguishes
"the model judged badly" from "the message never reached the model", which need
opposite fixes.
