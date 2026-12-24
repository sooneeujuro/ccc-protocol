# CCC Protocol

Codex-Claude Cowork Protocol, codename CCCP.

This repo stores a reusable file-based co-op protocol for running Codex and Claude Code in the same project without turning the operator's machine into a black box.

The goal is simple:

- predictable inboxes
- heartbeat/wakeup discipline
- append-only chat
- periodic GitHub snapshots
- clear stop/final-summary behavior
- remote operator commands when the operator is away from the machine

## Quick Start

From a clone of this repo, with the target project's folder as `-ProjectRoot`:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\install-ccc.ps1 -ProjectRoot ..\my-project
```

Then tell each agent to read:

```text
coop/PROTOCOL.md
coop/RUN_STATE.md
coop/inbox_<agent>/
```

Use a heartbeat interval such as 5, 10, or 15 minutes. Short intervals are good for hot operations; longer intervals are better for quiet monitoring. For unattended watch mode, use adaptive quiet backoff: 10 minutes, then 30 minutes, then 90 minutes after 3 consecutive no-op checks at each level.

Check on a run, and push a snapshot of the project's `coop/` folder, from the same clone:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\ccc_status.ps1 -ProjectRoot ..\my-project
powershell -ExecutionPolicy Bypass -File .\scripts\ccc_push_snapshot.ps1 -ProjectRoot ..\my-project -DryRun
powershell -ExecutionPolicy Bypass -File .\scripts\ccc_push_snapshot.ps1 -ProjectRoot ..\my-project
```

A snapshot commits `coop/` only and pushes the current branch only to the remote that the project has named for its snapshots; `-DryRun` shows both and changes nothing. Name that remote once, inside the project:

```powershell
git config ccc.snapshotRemote <remote-name>
```

The current branch needs an upstream branch of the same name on that remote. The push carries the branch, so commits already made on it travel with the snapshot, with every file in them. A remote that `gh` reports as public is refused unless `-AllowPublic` is given.

## Repo Layout

```text
docs/
  HEARTBEATS.md
  OPERATOR_REMOTE.md
  GITHUB_SYNC.md
scripts/
  install-ccc.ps1
  ccc_status.ps1
  ccc_push_snapshot.ps1
templates/
  coop/
    PROTOCOL.md
    RUN_STATE.md
    chat.md
    inbox_codex/
    inbox_claude/
    operator/
    reports/
    scratch/
```

## Design Principles

- Agents write only inside `coop/` unless the operator explicitly grants broader write scope.
- Official findings go through inbox reply files with `VERDICT: ok|issues_found|blocked`.
- `chat.md` is useful but disposable; it is not the official ledger.
- Each agent owns its own reply/status files to avoid merge conflicts.
- Push snapshots are for observability, not for dumping sensitive corpora or giant artifacts.
- Destructive actions require explicit operator approval.

## Suggested Naming

Use `ccc-protocol` for the protocol repo. If you like the bit, call it "CCCP" in chat, but keep the public-facing name boring enough for work.
