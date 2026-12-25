# GitHub Sync

GitHub snapshots make a local co-op run visible from another machine.

## Snapshot Rule

During active unattended work, push a lightweight snapshot every 10-30 minutes or at important milestones.

Commit only operational files:

```text
coop/
```

Avoid committing raw data, PDFs, model outputs, secrets, or large generated directories.

## Snapshot Script

`scripts/ccc_push_snapshot.ps1` takes the snapshot. The README shows the commands.

- It commits `coop/` only. Other changes in the project, staged or not, stay as they are.
- It does not check what the files are. Everything under `coop/` that git does not ignore is committed. Keep raw data, PDFs and large files out of `coop/`, or ignore them with a rule that names the files, such as `coop/scratch/*.pdf`. A rule that covers `coop/` itself makes the script refuse.
- It pushes the current branch to one remote. The operator names that remote once, inside the project, with `git config ccc.snapshotRemote <remote-name>`. The branch needs an upstream branch of the same name there. Otherwise the script refuses.
- The push carries the branch. Commits made on it earlier go along, with every file in them. The script lists them before it pushes.
- A remote that `gh` reports as public is refused unless the operator passes `-AllowPublic`. When `gh` cannot tell, the script says so and goes on.
- `-DryRun` shows the commit and the push and changes nothing.
- Exit code 0: the snapshot is pushed, or there was nothing to snapshot. Exit code 1: it is not pushed, because the script refused, the commit or the push failed, or the script could not find out whether an earlier snapshot is still missing on the remote. Report that; do not work around it.
- A snapshot commit whose push failed stays on the local branch. The next run sends it, also when nothing new has changed under `coop/`. A run without new changes does not put back a branch that was deleted on the remote, once the clone knows of it (`git fetch --prune`).
- The script does not pull. After an edit on GitHub, such as a command in `coop/operator/commands.md`, the push is rejected until the local branch is up to date. When the pull leaves conflicts, resolve them, also those outside `coop/`, and stage the files (`git status` lists them). Stage all of coop as well (`git add coop`), then finish the merge (`git merge --continue`) or the rebase (`git rebase --continue`); until then the script refuses to commit coop changes. It has to be all of coop, not only the resolved files: agents may have written to other records in the meantime, and `git rebase --continue` then refuses as if conflicts were left. A tracked file outside `coop/` that has changed in the meantime stops the rebase in the same way. Stage it too, or put its change aside (`git stash push -- <file>`) and take it back after the rebase (`git stash pop`).

## Suggested Commit Messages

```text
ccc: heartbeat snapshot 2026-06-12 13:00
ccc: report task 008 gold tranche
ccc: final summary
```

## Conflict Avoidance

- Agents append to `chat.md`.
- Codex owns `STATUS_codex.md`.
- Claude owns `STATUS_claude.md`.
- Shared state is generated or edited by only one designated owner.

## Private Repos

Use private repos for operator visibility. Private does not mean safe for secrets. Never commit credentials.

Do not use a clone of this protocol repo as the project folder, and do not name this repo as the snapshot remote. A project folder inside the clone belongs to the clone's git repository: its commits and its snapshots go wherever the protocol repo is pushed.
