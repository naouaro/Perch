# Contributing to Perch

## Run it

```sh
./scripts/dev-build.sh          # macOS: builds and launches, no signing setup
```

iOS: open `Perch.xcodeproj`, pick a simulator or device, ⌘R. Both platforms
must build for a PR to merge — the project is one target, and most files are
shared.

## Where help is wanted

- Wiring `setup/slack-oauth-bounce.html` into the wizard for zero-copy Slack
  setup (the manifest API groundwork is done in `SlackAppCreator`)
- Email as a second channel on the same analysis pipeline
- EventKit, so Apple Calendar events count as busy time
- A REST layer so iOS can reach SQL Server and Google

## Reporting analysis bugs

The single most useful attachment is a **redacted** transcript from
Team ▸ ⚙︎ ▸ *Save transcripts* — it distinguishes "the model judged badly"
from "the message never reached the model", which need opposite fixes.
Redact names and content before attaching; the file contains real messages.

## Ground rules

- Both builds green, no new warnings.
- Prompts are specifications: if you change the system prompt, say which
  failure you observed and how you probed both directions (see the README's
  "How the analysis works").
- Anything that sends a message or books time on someone's calendar needs a
  guard, a log entry, and a way to turn it off.
