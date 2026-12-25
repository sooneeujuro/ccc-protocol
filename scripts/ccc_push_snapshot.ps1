<#
.SYNOPSIS
Commits a project's coop folder and pushes the current branch to the remote
that the project has named for its snapshots.

.DESCRIPTION
Stages the coop folder only, commits the coop paths only, and pushes the
current branch. Before it stages anything the script works out where the push
would go, and it pushes nowhere else:

  1. The project names the remote that may receive snapshots, once, in its
     own git configuration (a global value does not count):

       git config ccc.snapshotRemote <remote-name>

  2. The current branch must have an upstream branch of the same name on that
     remote. The push names both sides and sends the branch alone,
     "git push --no-follow-tags --recurse-submodules=no <remote>
     refs/heads/<branch>:refs/heads/<branch>", so push settings configured
     elsewhere cannot send it to another place, and no tag and no submodule
     is pushed along. A project that has git check its submodules before a
     push (push.recurseSubmodules set to "check") keeps that check.

  3. When there is something to snapshot, and before the script tells how to
     give a branch its upstream on that remote, each push URL of the remote
     that names a host (https://..., ssh://... or user@host:...) is looked up
     with the GitHub CLI ("gh repo view <url> --json visibility"). A
     repository that gh reports as PUBLIC is refused unless -AllowPublic is
     given. When gh is not installed or cannot tell, the script says so and
     goes on: then only the first two checks stand between the records and
     the wrong place.

When one of these does not hold, the script prints what to do and ends with
exit code 1, and nothing is staged, committed or pushed. The same goes for a
project whose ignore rules cover the coop folder, because git would leave new
coop records out of every snapshot, and for conflicts under coop that are not
resolved, because staging the files would mark them as resolved just as they
are, with any conflict markers in them. Coop changes also have to wait until
a merge, a cherry-pick or a revert in progress is finished: git does not commit
coop alone during the first two, and would drop the revert. A failing git
commit or git push ends with exit code 1 as well.

A snapshot commit whose push failed stays on the local branch, and the next
run sends it. That run needs no new change under coop: when there is nothing
to commit, the script still pushes the branch if it holds commits with coop
records that the remote does not have yet, and it ends with exit code 1 as
long as that push fails. Commits that leave coop alone are no reason to push.
The script does not pull: when the remote branch has moved on, the push is
rejected until the operator has brought the local branch up to date.

What the remote has is taken from the last fetch or push. git does not keep a
record of that for every branch: a clone made with --depth or --single-branch
has it for the branch that was cloned but not for one made later, and
"git fetch --prune" removes it once the branch is deleted on the remote. And
for a remote with several push URLs git keeps one record, which a push to the
first of them already moves. In these cases a run that finds nothing to
commit asks the repository behind each push URL. It pushes when coop records
are missing there, also when the repository is still empty, and it ends with
exit code 1 when one of them cannot be asked. When one has other branches but
not this one, the run refuses: it does not put back a branch that was deleted
there. A run with new coop changes pushes without asking, and that creates
the branch again.

A push sends a branch, not a folder. The remote receives the snapshot commit
and every earlier commit of the branch that it does not have yet, with all the
files in them, so name a remote that may hold the whole project. The script
lists those earlier commits before it pushes, as far as it knows what the
remote has.

The coop paths of a snapshot are listed as git names them. git writes a path
with characters outside ASCII, a Korean file name for one, as octal escapes,
here also when core.quotePath is off; under such a line the script repeats
the path in plain text, after "=". That second line is left out when the
output encoding of the console cannot show the name, when another program
captures the output and that encoding is not UTF-8, and when the name holds
control or formatting characters.

Naming the remote, giving a branch its upstream and allowing a public
repository are left to the operator: the script changes none of them, and an
agent that is refused has something to report, not something to configure.

.PARAMETER ProjectRoot
The project folder that holds the coop folder. Defaults to the current folder.
The name is taken as it is written: wildcard characters are not expanded.

.PARAMETER Message
The commit message. Defaults to "ccc: heartbeat snapshot <date and time>".

.PARAMETER DryRun
Shows which coop paths the snapshot would commit, where it would push them and
which earlier commits of the branch would travel along, and changes nothing:
the index, the branch and the remote stay as they are. When a run would have
to fetch a commit to tell whether an earlier snapshot is missing on the
remote, the dry run leaves that open and says so.

.PARAMETER AllowPublic
Lets the snapshot go to a repository that gh reports as PUBLIC. For a project
whose operator means to publish its coop records and its branch.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\scripts\ccc_push_snapshot.ps1 -ProjectRoot ..\my-project -DryRun

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\scripts\ccc_push_snapshot.ps1 -ProjectRoot ..\my-project
#>
param(
  [string]$ProjectRoot = ".",
  [string]$Message = "",
  [switch]$DryRun,
  [switch]$AllowPublic
)

$ErrorActionPreference = "Stop"

# Runs a native program. Returns its exit code, its stdout lines (Output) and
# stdout plus stderr (Lines). Only the exit code tells success from failure:
# Windows PowerShell turns the stderr lines of a native program into error
# records, and "Stop" would end the script on the first one although git
# reports ordinary progress there.
function Invoke-Native {
  param([string]$Program, [string[]]$Arguments)
  $ErrorActionPreference = "Continue"
  $all = @(& $Program @Arguments 2>&1)
  $code = $LASTEXITCODE
  $output = @($all | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | ForEach-Object { [string]$_ })
  $lines = @($all | ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { [string]$_ } })
  return New-Object PSObject -Property @{ ExitCode = $code; Output = $output; Lines = $lines }
}

# Says why the snapshot stops and ends the script with exit code 1.
function Stop-Snapshot {
  param([string[]]$Lines)
  foreach ($line in $Lines) {
    Write-Host $line
  }
  exit 1
}

# A URL as it may be printed: without the user name and password that
# "scheme://user:password@host/path" can carry. Git configuration can hold
# such a URL where a remote name is expected ("git push -u <url>" stores one
# as the upstream of a branch), so those values pass through here as well.
function Hide-UrlCredential {
  param([string]$Url)
  return ($Url -replace '^([A-Za-z][A-Za-z0-9+.-]*://)[^/]*@', '$1')
}

# Asks the GitHub CLI for the visibility of the repository behind a push URL.
# Value is PUBLIC, PRIVATE or INTERNAL, or empty with the reason in Detail
# when that cannot be determined. Only addresses that name a host are looked
# up: gh would read a local path such as ../records as HOST/OWNER/REPO.
function Get-RepositoryVisibility {
  param([string]$Url)
  $value = ""
  $detail = ""
  if ($Url -notmatch '^[A-Za-z][A-Za-z0-9+.-]*://' -and $Url -notmatch '^[^/\\:@]+@[^/\\:]+:') {
    $detail = "gh cannot look up this kind of address"
  }
  elseif (-not (Get-Command gh -CommandType Application -ErrorAction SilentlyContinue)) {
    $detail = "the gh tool is not installed"
  }
  else {
    $view = Invoke-Native gh @("repo", "view", $Url, "--json", "visibility", "--jq", ".visibility")
    if ($view.ExitCode -eq 0 -and $view.Output.Count -gt 0) {
      $value = $view.Output[0].Trim().ToUpperInvariant()
    }
    if (@("PUBLIC", "PRIVATE", "INTERNAL") -notcontains $value) {
      $value = ""
      $said = @($view.Lines | Where-Object { $_.Trim() })
      if ($said.Count -gt 0) {
        $detail = "gh answered: $($said[0].Trim())"
      }
      else {
        $detail = "gh ended with exit code $($view.ExitCode) and said nothing"
      }
    }
  }
  return New-Object PSObject -Property @{ Value = $value; Detail = $detail }
}

# One line per push URL of the snapshot remote, with what gh says about the
# repository behind it. Ends the script when gh reports one of them as PUBLIC
# and -AllowPublic was not given.
function Get-DestinationLines {
  param([string[]]$Urls, [string]$Branch, [bool]$AllowPublic)
  $lines = @()
  foreach ($url in $Urls) {
    $shown = Hide-UrlCredential $url
    $visibility = Get-RepositoryVisibility $shown
    if ($visibility.Value -ceq "PUBLIC" -and -not $AllowPublic) {
      Stop-Snapshot @(
        "Refusing to snapshot: gh reports $shown as a PUBLIC repository.",
        "The coop records, and every commit of branch '$Branch' that is not there yet, would become public.",
        "Point ccc.snapshotRemote at the remote of a private repository. If the operator means to publish them, pass -AllowPublic."
      )
    }
    if ($visibility.Value -ceq "PUBLIC") {
      $lines += "  $shown (PUBLIC, allowed by -AllowPublic)"
    }
    elseif ($visibility.Value) {
      $lines += "  $shown ($($visibility.Value), reported by gh)"
    }
    else {
      $lines += "  $shown (visibility could not be determined: $($visibility.Detail); the public check was skipped)"
    }
  }
  return $lines
}

# Ends the script with exit code 1 because the branch is not where its
# snapshots go, and shows the operator the command that puts it there. That
# command publishes the whole branch, so the remote is looked up before the
# command is shown: a PUBLIC one is refused here, not after the operator has
# pushed to it.
function Stop-MissingBranch {
  param([string]$Found, [string[]]$Urls, [string]$Remote, [string]$Branch, [string]$BranchArgument, [bool]$AllowPublic)
  $destination = @(Get-DestinationLines $Urls $Branch $AllowPublic)
  Stop-Snapshot (@(
    "Refusing to snapshot: branch '$Branch' $Found.",
    "A snapshot is pushed to branch '$Branch' on remote '$Remote' (ccc.snapshotRemote) and nowhere else.",
    "That remote is:"
  ) + $destination + @(
    "If the operator wants this branch there, this makes it the upstream, once:",
    "",
    "  git push --set-upstream $Remote $BranchArgument",
    "",
    "That push, like every snapshot after it, sends the whole branch with every file committed on it, not only coop."
  ))
}

# Runs a git command that has to tell what a push URL holds. When it fails,
# nobody knows whether coop records are missing there. The script says so and
# ends with exit code 1. "No coop changes to snapshot." would make a run look
# quiet although a snapshot commit may have stayed behind.
function Invoke-GitQuestion {
  param([string[]]$Arguments, [string]$Branch, [string]$ShownUrl)
  $answer = Invoke-Native git $Arguments
  if ($answer.ExitCode -ne 0) {
    Stop-Snapshot (@("Could not find out whether coop records committed earlier on '$Branch' are missing at ${ShownUrl}: git $($Arguments[0]) failed (exit code $($answer.ExitCode)). Nothing was pushed.") + $answer.Lines)
  }
  return $answer
}

# Looks for commits with coop records that the remote does not have yet: a
# snapshot commit whose push failed, for one. Unsent tells whether there are
# any. Range names all the commits that a push would carry and is empty when
# they are not known. AsOf says how recent this is, and Note what a dry run
# leaves open. Commits that leave coop alone are no reason to push.
#
# The remote-tracking branch of this clone answers without the network. A
# missing one does not mean that the branch was never pushed: a clone made
# with --depth or --single-branch keeps none for a branch that was made
# later, and "git fetch --prune" removes that of a branch deleted on the
# remote. A push on that guess would publish project commits that nobody
# asked for, or put a deleted branch back. Nor does the remote-tracking
# branch speak for more than one push URL: git moves it when the first of them
# has taken a push, whatever happens at the next. So the repositories behind
# the push URLs are asked then, which changes nothing there.
function Get-UnsentRecords {
  param([string[]]$Urls, [string]$Remote, [string]$Branch, [string]$BranchArgument, [bool]$AllowPublic, [bool]$DryRun)
  $newest = @("log", "--max-count=1", "--format=%h")
  if ($Urls.Count -eq 1) {
    $range = "$Branch@{upstream}..HEAD"
    $found = Invoke-Native git ($newest + @($range, "--", "coop"))
    if ($found.ExitCode -eq 0) {
      return New-Object PSObject -Property @{ Unsent = ($found.Output.Count -gt 0); Range = $range; AsOf = "the last fetch or push"; Note = "" }
    }
  }

  $unsent = $false
  $range = ""
  $note = ""
  $found = Invoke-Native git ($newest + @("HEAD", "--", "coop"))
  if ($found.ExitCode -eq 0 -and $found.Output.Count -gt 0) {
    $known = @()
    foreach ($url in $Urls) {
      $shown = Hide-UrlCredential $url
      $heads = Invoke-GitQuestion @("ls-remote", "--heads", $url) $Branch $shown
      $there = ""
      foreach ($line in $heads.Output) {
        $commit, $name = $line -split "`t"
        if ($name -ceq "refs/heads/$Branch") { $there = $commit }
      }
      if (-not $there) {
        if ($heads.Output.Count -gt 0) {
          Stop-MissingBranch "is not at $shown, which has other branches: it was deleted there, or never pushed" $Urls $Remote $Branch $BranchArgument $AllowPublic
        }
        # An empty repository: no push has reached it yet, not even the first.
        $unsent = $true
        continue
      }
      $found = Invoke-Native git ($newest + @("$there..HEAD", "--", "coop"))
      if ($found.ExitCode -ne 0) {
        # The branch has moved on there, to a commit that this clone does not
        # have, and git cannot compare without it. The fetch stores that
        # commit and moves no branch, no remote-tracking branch and no
        # FETCH_HEAD. It is more than a dry run may do.
        if ($DryRun) {
          $note = "Left open by this dry run: '$Branch' at $shown is at a commit that this clone does not have. A snapshot run fetches it, to see whether coop records committed earlier are missing there."
          continue
        }
        $null = Invoke-GitQuestion @("fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--recurse-submodules=no", $url, "refs/heads/$Branch") $Branch $shown
        $found = Invoke-GitQuestion ($newest + @("$there..HEAD", "--", "coop")) $Branch $shown
      }
      $known += $there
      if ($found.Output.Count -gt 0) { $unsent = $true }
    }
    if ($known.Count -eq $Urls.Count) {
      # What every push URL has: with one of them, the commit of the branch.
      $base = Invoke-Native git (@("merge-base", "--octopus") + $known)
      if ($base.Output.Count -gt 0) { $range = "$($base.Output[0])..HEAD" }
    }
  }
  return New-Object PSObject -Property @{ Unsent = $unsent; Range = $range; AsOf = "now"; Note = $note }
}

# Prints the pending coop paths as git lists them. git puts a path with
# characters outside ASCII in quotes and writes each byte of its UTF-8 form
# as a backslash and three octal digits, which nobody reads at a glance, so
# under such a line goes the same path in plain text.
#
# The line of git stays, and the bytes are decoded here, on purpose. The
# escaped form is plain ASCII and reaches this script unharmed under every
# console code page; the raw bytes that git writes with core.quotePath=false
# would be decoded through that code page and can come out as another name.
# The plain line is left out when the bytes are not UTF-8, when the output
# encoding of the console cannot carry the text, or when anything else goes
# wrong: the list then looks as it did before. It is also left out when the
# name holds a character that is not meant to be seen: a control character
# of the upper range, which some terminals obey, a line separator, a change
# of writing direction and the like. Whoever writes into coop picks the file
# names, and such a name could redraw or reorder the list in front of the
# operator. Characters beyond the basic plane go the same way.
#
# Output that another program captures leaves this process as bytes in the
# console code page, and the reader, an agent's shell for one, often takes
# them for UTF-8: a name in code page 949 arrives there as garbage. Captured
# output therefore gets the plain line only when the console encoding is
# UTF-8. A console window shows it under any code page that holds the
# characters.
function Write-PendingPaths {
  param([string[]]$Lines)
  foreach ($line in $Lines) {
    Write-Host $line
    $plain = ""
    try {
      # A run of escaped bytes from 0x80 up, or any other escape, which is
      # passed over so that an escaped backslash does not start a run. The
      # decoder throws on bytes that are not UTF-8.
      $text = [regex]::Replace($line, '((?:\\[23][0-7]{2})+)|\\.', [System.Text.RegularExpressions.MatchEvaluator]{
        param($match)
        if (-not $match.Groups[1].Success) { return $match.Value }
        $bytes = [byte[]]@($match.Value.Substring(1) -split '\\' | ForEach-Object { [Convert]::ToByte($_, 8) })
        return (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes)
      })
      $console = [Console]::OutputEncoding
      $arrives = ($console.CodePage -eq 65001 -or -not [Console]::IsOutputRedirected)
      if ($text -cne $line -and $text -notmatch '[\p{C}\p{Zl}\p{Zp}]' -and $arrives -and $console.GetString($console.GetBytes($text)) -ceq $text) {
        # Without the two status letters and the blank that start the line.
        $plain = $text.Substring(3)
      }
    }
    catch {
      $plain = ""
    }
    if ($plain) {
      Write-Host "     = $plain"
    }
  }
}

# -ProjectRoot names one folder and is not a wildcard pattern. As a pattern,
# a name with square brackets matched nothing, and the script went on in the
# folder it was started from: it snapshotted another project.
$root = Resolve-Path -LiteralPath $ProjectRoot
Push-Location -LiteralPath $root
try {
  if (-not (Test-Path -LiteralPath "coop")) {
    Write-Error "No coop folder found."
  }

  $stamp = Get-Date -Format "yyyy-MM-dd HH:mm"
  if (-not $Message) {
    $Message = "ccc: heartbeat snapshot $stamp"
  }

  # Where the snapshot may go. All of this is settled before anything is
  # staged, so a refused snapshot leaves the project as it was.
  $head = Invoke-Native git @("symbolic-ref", "--quiet", "HEAD")
  if ($head.ExitCode -ne 0 -or $head.Output.Count -eq 0) {
    # git leaves the branch while a rebase is under way, and keeps a folder for
    # it. "git am" stays where it is; it uses rebase-apply too and marks it with
    # a file "applying". In a linked worktree git answers with a full path, and
    # a Korean folder name in it arrives garbled unless the console is set to
    # UTF-8. The relative path leaves out the folders above both checkouts.
    foreach ($name in @("rebase-merge", "rebase-apply")) {
      $paths = (Invoke-Native git @("rev-parse", "--git-path", $name, "--path-format=relative", "--git-path", $name)).Output
      $folder = $paths | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
      if ($folder -and -not (Test-Path -LiteralPath "$folder/applying")) {
        Stop-Snapshot @(
          "Refusing to snapshot: this project has a rebase in progress, and until it is finished it is not on a branch.",
          "Resolve its conflicts, also those outside coop, and stage the files (git status lists them). Stage all of coop as well (git add coop). Any other tracked file that has changed has to be staged too, or put aside (git stash push -- <file>). Then finish the rebase (git rebase --continue) and run the snapshot again."
        )
      }
    }
    Stop-Snapshot (@("Refusing to snapshot: $root is not on a branch of a git repository, so there is no branch to push.") + $head.Lines)
  }
  $branch = $head.Output[0] -replace '^refs/heads/', ''
  # The branch as git shortens it for the command line. While a tag has the
  # same name that is "heads/<name>". The commands printed for the operator
  # need this form; the settings of the branch are filed under its name.
  $branchArgument = (Invoke-Native git @("symbolic-ref", "--short", "HEAD")).Output[0]

  $remoteNames = (Invoke-Native git @("remote")).Output -join ", "
  if (-not $remoteNames) {
    $remoteNames = "(none)"
  }

  $setting = Invoke-Native git @("config", "--local", "--get", "ccc.snapshotRemote")
  $allowed = ""
  if ($setting.ExitCode -eq 0 -and $setting.Output.Count -gt 0) {
    $allowed = $setting.Output[0].Trim()
  }
  if (-not $allowed) {
    Stop-Snapshot @(
      "Refusing to snapshot: this project has not named the remote that may receive its snapshots.",
      "A snapshot pushes the current branch, so that remote receives every file committed on the branch, not only coop.",
      "The operator names the remote of a private repository that may hold all of it, once:",
      "",
      "  git config ccc.snapshotRemote <remote-name>",
      "",
      "Remotes of this project: $remoteNames"
    )
  }

  $urls = Invoke-Native git @("remote", "get-url", "--push", "--all", $allowed)
  if ($urls.ExitCode -ne 0 -or $urls.Output.Count -eq 0) {
    Stop-Snapshot @(
      "Refusing to snapshot: ccc.snapshotRemote names '$(Hide-UrlCredential $allowed)', but this project has no remote with that name.",
      "Remotes of this project: $remoteNames"
    )
  }

  $upstreamRemote = [string]((Invoke-Native git @("config", "--get", "branch.$branch.remote")).Output | Select-Object -First 1)
  $upstreamRef = [string]((Invoke-Native git @("config", "--get", "branch.$branch.merge")).Output | Select-Object -First 1)
  if ($upstreamRemote -cne $allowed -or $upstreamRef -cne "refs/heads/$branch") {
    if ($upstreamRemote -and $upstreamRef) {
      $found = "has '$upstreamRef' on remote '$(Hide-UrlCredential $upstreamRemote)' as its upstream"
    }
    else {
      $found = "has no upstream branch"
    }
    Stop-MissingBranch $found $urls.Output $allowed $branch $branchArgument $AllowPublic
  }

  # An ignore rule that covers the coop folder makes git leave new coop files
  # out without a word, and the script would report that there is nothing to
  # snapshot, run after run. "--no-index" asks about the rules alone, whether
  # or not files under coop are tracked already. The quiet call decides:
  # with "--verbose" a rule that re-includes coop counts as a match as well.
  $ignored = Invoke-Native git @("check-ignore", "--quiet", "--no-index", "--", "coop")
  if ($ignored.ExitCode -eq 0) {
    $rules = @((Invoke-Native git @("check-ignore", "--verbose", "--no-index", "--", "coop")).Output | ForEach-Object { "  " + ($_ -split "`t")[0] })
    Stop-Snapshot (@(
      "Refusing to snapshot: an ignore rule of this project covers the coop folder, so git would leave new coop records out of every snapshot.",
      "The rule (file:line:pattern):"
    ) + $rules + @(
      "A snapshot of coop needs that rule gone. Whether to change the project's ignore rules is for the operator to decide."
    ))
  }

  # The coop paths a snapshot takes, found without staging anything.
  # "--no-optional-locks" keeps git from rewriting the index file with
  # refreshed timestamps while it looks. "core.quotePath=true" gets names
  # outside ASCII in the escaped form that Write-PendingPaths relies on, also
  # where the operator's git is set to write them raw.
  $status = Invoke-Native git @("--no-optional-locks", "-c", "core.quotePath=true", "status", "--porcelain", "--untracked-files=all", "--", "coop")
  if ($status.ExitCode -ne 0) {
    Stop-Snapshot (@("git status failed (exit code $($status.ExitCode)).") + $status.Lines)
  }
  $pending = $status.Output

  # git refuses to commit coop alone during a merge or a cherry-pick, also
  # when every conflict is resolved and staged. The coop changes would stay
  # behind in the index then, as part of the merge. During a revert git does
  # commit, and the revert can be neither finished nor aborted after that.
  $unfinished = ""
  if ($pending.Count -gt 0) {
    if ((Invoke-Native git @("rev-parse", "--quiet", "--verify", "MERGE_HEAD")).ExitCode -eq 0) { $unfinished = "merge" }
    elseif ((Invoke-Native git @("rev-parse", "--quiet", "--verify", "CHERRY_PICK_HEAD")).ExitCode -eq 0) { $unfinished = "cherry-pick" }
    elseif ((Invoke-Native git @("rev-parse", "--quiet", "--verify", "REVERT_HEAD")).ExitCode -eq 0) { $unfinished = "revert" }
  }

  # Paths with an unresolved conflict, by the letters that git gives them.
  # "git add" marks such a path as resolved whatever the file holds: both
  # versions between conflict markers, or the changed version of a file that
  # the other side deleted. In a merge the commit then fails and the conflict
  # is gone from the status all the same; after a "git stash pop" the file
  # would be committed and pushed as it is.
  $conflicts = @($pending | Where-Object { $_ -cmatch '^(DD|AU|UD|UA|DU|AA|UU) ' })
  if ($conflicts.Count -gt 0) {
    Write-Host "Refusing to snapshot: this project has conflicts under coop that are not resolved:"
    Write-PendingPaths $conflicts
    $resolve = "Resolve them and stage the files"
    if ($unfinished) { $resolve = "Resolve them and any conflicts outside coop, stage the files (git status lists them), finish the $unfinished (git $unfinished --continue)" }
    Stop-Snapshot @("Staging these files would mark them as resolved just as they are, with any conflict markers in them. $resolve, then run the snapshot again.")
  }
  if ($unfinished) {
    Stop-Snapshot @(
      "Refusing to snapshot: this project has a $unfinished in progress, and coop changes have to wait until that is finished.",
      "Resolve its conflicts, also those outside coop, and stage the files (git status lists them), finish the $unfinished (git $unfinished --continue), then run the snapshot again."
    )
  }

  # A run that finds nothing to commit may still have coop records to send
  # that were committed earlier. Otherwise they would wait for the next change
  # under coop, while every run in between reports that there is nothing to
  # snapshot.
  $range = "$branch@{upstream}..HEAD"
  $asOf = "the last fetch or push"
  $where = "on '$allowed'"
  if ($urls.Output.Count -gt 1) {
    $where = "at every push URL of '$allowed'"
    $asOf += ", of which git keeps one record for all push URLs"
  }
  $earlier = "Coop records committed earlier on '$branch' are not known to be $where"
  if ($pending.Count -eq 0) {
    $records = Get-UnsentRecords $urls.Output $allowed $branch $branchArgument $AllowPublic $DryRun
    if (-not $records.Unsent) {
      Write-Host "No coop changes to snapshot."
      if ($records.Note) { Write-Host $records.Note }
      exit 0
    }
    $range = $records.Range
    $asOf = $records.AsOf
  }

  $target = @("remote '$allowed', branch '$branch'") + @(Get-DestinationLines $urls.Output $branch $AllowPublic)

  # The earlier commits of the branch that the push carries as well, as far
  # as they are known by now. The remote is not asked for this list.
  if ($range) {
    $unpushed = Invoke-Native git @("log", "--oneline", "--no-decorate", $range)
  }
  if (-not $range -or $unpushed.ExitCode -ne 0) {
    $target += "Earlier commits of '$branch' that '$allowed' does not have yet travel with the push; they could not be listed."
  }
  elseif ($unpushed.Output.Count -eq 0) {
    $target += "No earlier commit of '$branch' travels with the push (as of $asOf)."
  }
  else {
    $target += "Earlier commits of '$branch' that travel with the push (not $where as of $asOf):"
    foreach ($line in $unpushed.Output) { $target += "  $line" }
  }

  if ($DryRun) {
    if ($pending.Count -eq 0) {
      Write-Host "Dry run. No coop changes to commit. $earlier (as of $asOf), so the branch would be pushed."
    }
    else {
      Write-Host "Dry run. Would commit:"
      Write-PendingPaths $pending
    }
    Write-Host ("Would push to: " + $target[0])
    foreach ($line in ($target | Select-Object -Skip 1)) { Write-Host $line }
    Write-Host "Nothing was staged, committed or pushed."
    exit 0
  }

  if ($pending.Count -eq 0) {
    Write-Host "No coop changes to commit. $earlier (as of $asOf), so the branch is pushed."
  }
  else {
    Write-Host "Committing coop changes:"
    Write-PendingPaths $pending
  }
  Write-Host ("Pushing to: " + $target[0])
  foreach ($line in ($target | Select-Object -Skip 1)) { Write-Host $line }

  if ($pending.Count -gt 0) {
    $add = Invoke-Native git @("add", "--", "coop")
    if ($add.ExitCode -ne 0) {
      Stop-Snapshot (@("git add failed (exit code $($add.ExitCode)). Nothing was committed or pushed.") + $add.Lines)
    }

    $staged = Invoke-Native git @("diff", "--cached", "--name-only", "--", "coop")
    if ($staged.ExitCode -ne 0) {
      Stop-Snapshot (@("git diff failed (exit code $($staged.ExitCode)). Nothing was committed or pushed.") + $staged.Lines)
    }
    if ($staged.Output.Count -gt 0) {
      # Commit the coop paths only. Whatever else is staged stays staged and
      # is not part of the snapshot.
      $commit = Invoke-Native git @("commit", "-m", $Message, "--", "coop")
      foreach ($line in $commit.Lines) { Write-Host $line }
      if ($commit.ExitCode -ne 0) {
        Stop-Snapshot @("git commit failed (exit code $($commit.ExitCode)). Nothing was pushed.")
      }
    }
    else {
      $records = Get-UnsentRecords $urls.Output $allowed $branch $branchArgument $AllowPublic $false
      if (-not $records.Unsent) {
        Write-Host "No coop changes to snapshot."
        exit 0
      }
      Write-Host "Nothing under coop was left to commit. $earlier (as of $($records.AsOf)), so the branch is pushed."
    }
  }

  # The branch alone: push settings can add annotated tags (push.followTags)
  # and push submodules to remotes of their own (push.recurseSubmodules,
  # submodule.recurse), which nobody named or checked. Only "check", which
  # pushes nothing and can stop a push, is kept when the project asked for it.
  $submodules = "no"
  $configured = (Invoke-Native git @("config", "--get", "push.recurseSubmodules")).Output
  if ($configured.Count -gt 0 -and $configured[0] -ceq "check") {
    $submodules = "check"
  }
  $push = Invoke-Native git @("push", "--no-follow-tags", "--recurse-submodules=$submodules", $allowed, "refs/heads/${branch}:refs/heads/${branch}")
  foreach ($line in $push.Lines) { Write-Host $line }
  if ($push.ExitCode -ne 0) {
    Stop-Snapshot @(
      "git push failed (exit code $($push.ExitCode)). The snapshot commit is on the local branch '$branch' but not $where.",
      "After dealing with the cause shown above, run the snapshot again or send it with:",
      "",
      "  git push $allowed $branchArgument"
    )
  }
}
finally {
  Pop-Location
}

