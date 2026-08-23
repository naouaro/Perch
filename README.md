# Perch

**A quiet panel that perches above your work, reads your Slack, and tells you
who's waiting on you.**

It started as a to-do list. It ended up as an assistant: every refresh reads the
Slack conversations you can see, works out what each teammate is doing, decides
which requests need real work versus a quick reply versus a meeting — then
creates the tasks, books the Google Meet, and messages people back on your
behalf.

Four pillars: **Tasks · Team · Meetings · Calendar**.

<!--
Add screenshots here once you have redacted ones:
![Team tab](docs/screenshots/team-tab.png)
Real screenshots contain colleagues' names and message content — see PRIVACY below.
-->

---

## Install

**Just want to use it** — download `Perch.dmg` from the
[latest release](https://github.com/naouaro/Perch/releases/latest),
drag Perch to Applications, open it. Signed and notarized — it opens with a
double-click. A 5-minute setup wizard does the rest — no code, no config
files.

**Homebrew**:

```sh
brew install --cask naouaro/tap/perch
```

**Want to hack on it** — you need Xcode, nothing else:

```sh
git clone https://github.com/naouaro/Perch.git
cd Perch
./scripts/dev-build.sh     # builds and launches; no signing setup needed
```

The wizard walks through connecting Claude (it auto-detects Claude Code) and
creating your Slack app. Google Calendar and SQL Server are optional and can be
added later from settings.

**iPhone / iPad:** there is no download for the mobile app, and that's an Apple
rule, not a missing feature — iOS apps can only install through the App Store,
TestFlight, or a build you make yourself. Perch isn't on the App Store yet, so
for now you build it from this repo (you need a Mac with Xcode):

1. Open `Perch.xcodeproj` in Xcode. First time only: **Xcode ▸ Settings ▸
   Accounts ▸ +** and sign in with your Apple ID.
2. Plug in your iPhone/iPad and pick it as the run destination (top bar).
3. Select the **Perch** target ▸ **Signing & Capabilities**, set **Team** to
   your Apple ID, and change the bundle identifier to something of yours
   (e.g. `com.yourname.perch`) so it's unique.
4. Press ⌘R. Xcode builds and installs it.
5. **On the device, first run only** — two steps iOS requires for any
   self-built app, or it won't open:
   - **Enable Developer Mode:** Settings ▸ Privacy & Security ▸ Developer Mode
     ▸ on, then restart the device.
   - **Trust the certificate:** Settings ▸ General ▸ VPN & Device Management ▸
     tap your Apple ID ▸ Trust. (Skip this and you get "Untrusted Developer".)

A free Apple ID works, but the app stops opening after 7 days (just rebuild to
renew); a paid Apple Developer account ($99/yr) keeps it for a year and enables
iCloud sync on a real device. The mobile build carries Tasks and the Team board
(analysis uses API-key mode on iOS); see *Sync between your devices* below to
share one board with your Mac.

> **No Xcode?** Then you can't install the iPhone app yet — a one-tap
> TestFlight/App Store build for non-technical people is the planned next step,
> and it needs an Apple Developer submission. Until then the phone app is a
> build-it-yourself companion to the Mac app.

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

**It runs itself.** A background watcher polls Slack every few minutes (checking
is free — it only asks what's new), notifies you by name when messages arrive,
and analyses on a separate, rate-limited cadence. Refreshes are **incremental**:
a conversation with nothing new is skipped entirely, so a quiet refresh costs
$0 and a typical one costs a fraction of a full read. **Commitments become
follow-ups**: when a teammate answers "how long do you need?" with a time — in
either language, "tomorrow at 3" or "بكرة الساعة ٣" — the analysis resolves it,
dates a task, and reminds you when it comes due. The **Waiting** filter on the
Tasks board is where everything parked on a date lives.

**Meetings** — set your weekly hours and slot length; Perch generates the
concrete bookable slots that fall out of them.

**Calendar** — connect one or more Google accounts. A month view with your real
meetings, and free slots computed as *availability minus what's actually on your
calendar* (declined meetings and events marked free don't block you).

### Meeting requests handle themselves

When the analysis spots someone asking for time rather than an answer:

- **A slot is free this week** → it books the earliest one, creates a **Google
  Meet**, invites them by their Slack email, and sends the time and link.
- **Nothing is free** → it tells them so and asks what the meeting is actually
  for, pushing toward a question or a task instead of a held half-hour.

Because that acts in your name while you aren't looking, it ships **off by
default** — one switch in settings turns it on — and it is bounded: one action
per person per 24h, a 60-minute minimum notice, never double-booking against a
real event, and silence rather than apology if no calendar is connected. Every
action is recorded with the exact message sent, raises a local notification,
and badges the floating pill.

**Where it's going.** Slack is the first channel, not the point — **email** is
next on the same pipeline.

---

## How the analysis works

One model call per workspace per refresh. No agent loop, no tool use — the
intelligence is in what gets *fed* to the model, not in letting it roam.

1. **Select conversations** — `users.conversations`, budgeted separately for DMs
   (120) and channels (30) so a chatty DM list can't starve your channels.
2. **Read** — `conversations.history` reaching back **30 days beyond your
   window**, though only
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
6. **One call**, returning schema-constrained JSON (API-enforced on the
   key/account paths; the Claude Code path requests the same shape in the
   prompt and validates it on parse). Each teammate comes back
   with a status, whether they're blocked on you, whether clearing it needs
   scheduled work (`needs_task`) or synchronous time (`meeting_request`), and a
   suggested title for whichever it is.

Two design decisions worth stealing:

**Give the model facts, not inference.** "Have I already answered?" was
unreliable until each roster line carried *"you last wrote to them at 16:40"*.
Comparing two timestamps beats inferring answeredness from prose.

**Make the boundary explicit.** `waiting_on_you` is decided by an ordering test —
find their ask, find your last message in that conversation, and if yours came
after and engaged with it, it's answered. *Silence after your answer is not them
waiting on you.* Vague instructions like "err toward surfacing asks" swing
wildly between missing real requests and flagging answered ones.

Slack text is untrusted input: the system prompt declares it so explicitly, and
the two highest-consequence outputs — meeting requests and captured commitments
— must quote the transcript verbatim, with the quote verified in code before
anything acts on it.

---

## Requirements

- macOS 14+ (the floating panel, background watching, Google Calendar, and
  automatic meeting handling are macOS-only), iOS 17+ for the mobile build
- Xcode 16+
- A Slack workspace where you can create an app
- A Google Cloud project, if you want Meetings and Calendar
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
`ai.squadcode.perch` to something of yours. Then ⌘R.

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

The wizard's **Automatic** mode does this for you: paste one app configuration
token (generated at [api.slack.com/apps](https://api.slack.com/apps) under
*Your App Configuration Tokens*) and Perch creates the Slack app itself — right
name, every scope, nothing to configure — then opens the page where you click
**Install to Workspace** and copy the token it produces.

The manual path, if you prefer to see exactly what you're installing: create an
app **from a manifest** using `setup/slack-app-manifest.yaml`, install it, and
paste the `xoxp-` token. The scopes, either way:

```
channels:history  channels:read
groups:history    groups:read
im:history        im:read
mpim:history      mpim:read
users:read        users:read.email
chat:write        im:write      ← only for sending
```

The read scopes are read-only. `users:read.email` is what lets Perch put a
teammate on a calendar invite. `chat:write` / `im:write` are used when you press
Done, Assign & notify, or Complete & notify — **and** by automatic meeting
handling if you leave that on.

Set the **Read** scope per workspace. Note the default excludes public channels;
switch to *Everything I'm in* if people ask you things there.

### 4. Google Calendar (for Meetings and Calendar)

Google requires **your own OAuth client** — a shared client secret in a public
repo would be neither secret nor safe, and Google's verification is per-project.
In Calendar ▸ ⚙︎:

1. At [console.cloud.google.com](https://console.cloud.google.com) create a project
2. **APIs & Services ▸ Library** → enable **Google Calendar API**
3. **OAuth consent screen** → External → add yourself as a test user
4. **Credentials ▸ OAuth client ID ▸ Desktop app** → paste the ID and secret

Then **Connect a Google account** — as many as you like. Perch matches a
teammate's Slack email domain to the right calendar when booking.

Sign-in uses the installed-app flow: authorization code with **PKCE**,
redirected to a loopback port the app opens only for the exchange. Refresh
tokens go to the Keychain; access tokens are cached in memory.

> While the consent screen stays in **Testing**, Google shows an "unverified
> app" warning and allows 100 users — fine for personal use. Going beyond that
> needs Google's review, because Calendar is a sensitive scope.

### 5. Optional: SQL Server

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

### 6. Sync between your devices

Sync is **on by default** for builds that carry the iCloud → CloudKit
capability — the project ships with it wired, and the container ID tracks the
bundle identifier (`iCloud.$(CFBundleIdentifier)`), so signed builds sync out
of the box:

- **Building it yourself?** In Xcode, set **Signing & Capabilities ▸ Team**
  to your own team and change the bundle identifier to something of yours —
  Xcode registers your container automatically on first build. Build to each
  device, done. (Real-device iCloud needs a paid Apple Developer account;
  without one, or with `dev-build.sh`'s ad-hoc fallback, Perch simply stays
  local.)
- **Installed the DMG?** The notarized download doesn't carry the iCloud
  entitlement yet (Developer ID + CloudKit needs an extra provisioning step),
  so it stays local for now.

What syncs: tasks, projects, team statuses, availability, bookings — through
your **private iCloud database**, end-to-end under your Apple ID; nothing
passes through anyone else's servers. What deliberately doesn't: Slack tokens,
API keys, and passwords stay in each device's Keychain, so connect Slack once
per device (two pastes). Changes land when the app is opened or comes to the
foreground. The toggle lives in **Settings ▸ Devices**; any CloudKit failure
falls back to local storage — sync is an upgrade, never a requirement.

---

## Privacy

This app reads your colleagues' messages. Take that seriously.

- **Credentials** — Slack tokens, API keys, and the SQL password live in the
  **Keychain**, never in the database or `UserDefaults`.
- **Full transcripts are never stored.** Messages are assembled into one
  prompt, sent, and discarded. What persists is each person's derived status
  plus up to three short verbatim evidence quotes (and the exact quoted words
  behind any captured commitment or booking — that quote is the audit trail
  for anything Perch did in your name). If you enable the optional SQL mirror,
  those statuses and quotes go to your own server too.
- **Diagnostics writes real messages to disk.** Team ▸ ⚙︎ ▸ *Save transcripts*
  dumps the exact prompt to `~/Documents/Perch-Transcripts/` for debugging.
  It contains real Slack content — it's gitignored, but delete it when you're
  done and don't leave the toggle on.
- **Screenshots leak your team.** Any screenshot of the Team tab shows real
  colleagues' names and what they're working on. Redact before publishing.
- **Automatic meeting handling writes to other people**, so it is off by
  default. If you turn it on, a refresh can create a calendar event, invite a
  colleague, and DM them without asking first — bounded (once per person per
  day, 60-minute notice, never double-booked) and logged with the exact
  message sent.
- Slack access is read-only except the explicit send actions above.

---

## Architecture

```
Perch/
  Models/          TaskItem, Project, TeamMember, SlackAccount, MemberStatus,
                   AvailabilityRule, GoogleAccount, MeetingBooking…
  Services/
    SlackClient        Web API reads + the three write calls, paging, 429 backoff
    TeamAnalyzer       the pipeline: Slack → transcript → model → SwiftData
    ClaudeClient       Messages API over URLSession, structured outputs
    ClaudeCodeClient   headless `claude -p`, for subscription billing
    AnthropicCredentials  picks an engine from the chosen auth mode
    KeychainStore      secrets, with an in-memory cache
    ODBC / SQLServerStore  runtime-loaded unixODBC, schema + MERGE
    SlotPlanner        weekly availability → concrete bookable slots
    GoogleAuth         OAuth 2.0 + PKCE over a loopback redirect
    GoogleCalendarClient  events, and Meet creation via conferenceData
    MeetingBooker      request → slot → Meet → Slack reply → notification
    ReminderCenter     local notifications
  Views/           BoardView, TeamView, TeamTableView, MeetingsView,
                   CalendarView, composers…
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
**source available** now and genuinely open source later, on a fixed date.

Copyright © 2026 Nurettin Yasin. See [LICENSE](LICENSE); for commercial terms
before the Change Date, open an issue.

---

## Contributing

Issues and pull requests welcome. Useful areas: wiring the hosted OAuth bounce
page (`setup/slack-oauth-bounce.html`) into the wizard for zero-copy Slack
setup, email as a second channel on the same pipeline, EventKit so Apple
Calendar counts as busy time, and a REST layer so iOS can reach SQL Server and
Google.

If you file a bug about analysis quality, the single most useful attachment is a
**redacted** transcript from Team ▸ ⚙︎ ▸ *Save transcripts* — it distinguishes
"the model judged badly" from "the message never reached the model", which need
opposite fixes.
