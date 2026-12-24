<#
.SYNOPSIS
Commits a project's coop folder and pushes the commit to the remote that the
project has named for its coop records.

.DESCRIPTION
Stages the coop folder only, commits the coop paths only, and pushes the
current branch. Before it stages anything the script works out where the push
would go, and it pushes nowhere else:

  1. The project names the remote that may receive coop records, once, in
     its own git configuration (a global value does not count):

       git config ccc.snapshotRemote <remote-name>

  2. The current branch must have an upstream branch of the same name on that
     remote. The push names both sides,
     "git push <remote> refs/heads/<branch>:refs/heads/<branch>", so push
     defaults configured elsewhere cannot send it to another place.

When one of these does not hold, the script prints what to do and ends with
exit code 1, and nothing is staged, committed or pushed. A failing git commit
or git push ends with exit code 1 as well.

The push sends the snapshot commit together with any earlier commit of the
branch that the remote does not have yet.

.PARAMETER ProjectRoot
The project folder that holds the coop folder. Defaults to the current folder.

.PARAMETER Message
The commit message. Defaults to "ccc: heartbeat snapshot <date and time>".

.PARAMETER DryRun
Shows which coop paths the snapshot would commit and where it would push them,
and changes nothing: the index, the branch and the remote stay as they are.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\scripts\ccc_push_snapshot.ps1 -ProjectRoot ..\my-project -DryRun

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\scripts\ccc_push_snapshot.ps1 -ProjectRoot ..\my-project
#>
param(
  [string]$ProjectRoot = ".",
  [string]$Message = "",
  [switch]$DryRun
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
# "scheme://user:password@host/path" can carry.
function Hide-UrlCredential {
  param([string]$Url)
  return ($Url -replace '^([A-Za-z][A-Za-z0-9+.-]*://)[^/]*@', '$1')
}

$root = Resolve-Path $ProjectRoot
Push-Location $root
try {
  if (-not (Test-Path "coop")) {
    Write-Error "No coop folder found."
  }

  $stamp = Get-Date -Format "yyyy-MM-dd HH:mm"
  if (-not $Message) {
    $Message = "ccc: heartbeat snapshot $stamp"
  }

  # Where the snapshot may go. All of this is settled before anything is
  # staged, so a refused snapshot leaves the project as it was.
  $head = Invoke-Native git @("symbolic-ref", "--quiet", "--short", "HEAD")
  if ($head.ExitCode -ne 0 -or $head.Output.Count -eq 0) {
    Stop-Snapshot (@("Refusing to snapshot: $root is not on a branch of a git repository, so there is no branch to push.") + $head.Lines)
  }
  $branch = $head.Output[0]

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
      "Refusing to snapshot: this project has not named the remote that may receive its coop records.",
      "Name it once. Use the remote of the private repository that is meant to hold them:",
      "",
      "  git config ccc.snapshotRemote <remote-name>",
      "",
      "Remotes of this project: $remoteNames"
    )
  }

  $urls = Invoke-Native git @("remote", "get-url", "--push", "--all", $allowed)
  if ($urls.ExitCode -ne 0 -or $urls.Output.Count -eq 0) {
    Stop-Snapshot @(
      "Refusing to snapshot: ccc.snapshotRemote names '$allowed', but this project has no remote with that name.",
      "Remotes of this project: $remoteNames"
    )
  }

  $upstreamRemote = [string]((Invoke-Native git @("config", "--get", "branch.$branch.remote")).Output | Select-Object -First 1)
  $upstreamRef = [string]((Invoke-Native git @("config", "--get", "branch.$branch.merge")).Output | Select-Object -First 1)
  if ($upstreamRemote -cne $allowed -or $upstreamRef -cne "refs/heads/$branch") {
    if ($upstreamRemote -and $upstreamRef) {
      $found = "has '$upstreamRef' on remote '$upstreamRemote' as its upstream"
    }
    else {
      $found = "has no upstream branch"
    }
    Stop-Snapshot @(
      "Refusing to snapshot: branch '$branch' $found.",
      "A snapshot is pushed to branch '$branch' on remote '$allowed' (ccc.snapshotRemote) and nowhere else.",
      "If this branch belongs there, make that its upstream once:",
      "",
      "  git push --set-upstream $allowed $branch"
    )
  }

  $target = @("remote '$allowed', branch '$branch'")
  foreach ($url in $urls.Output) {
    $target += "  " + (Hide-UrlCredential $url)
  }

  # The coop paths a snapshot takes, found without staging anything.
  # "--no-optional-locks" keeps git from rewriting the index file with
  # refreshed timestamps while it looks.
  $status = Invoke-Native git @("--no-optional-locks", "status", "--porcelain", "--untracked-files=all", "--", "coop")
  if ($status.ExitCode -ne 0) {
    Stop-Snapshot (@("git status failed (exit code $($status.ExitCode)).") + $status.Lines)
  }
  $pending = $status.Output
  if ($pending.Count -eq 0) {
    Write-Host "No coop changes to snapshot."
    exit 0
  }

  if ($DryRun) {
    Write-Host "Dry run. Would commit:"
    foreach ($line in $pending) { Write-Host $line }
    Write-Host ("Would push to: " + $target[0])
    foreach ($line in ($target | Select-Object -Skip 1)) { Write-Host $line }
    Write-Host "The push also sends any earlier commit of '$branch' that '$allowed' does not have yet."
    Write-Host "Nothing was staged, committed or pushed."
    exit 0
  }

  Write-Host "Committing coop changes:"
  foreach ($line in $pending) { Write-Host $line }
  Write-Host ("Pushing to: " + $target[0])
  foreach ($line in ($target | Select-Object -Skip 1)) { Write-Host $line }

  $add = Invoke-Native git @("add", "--", "coop")
  if ($add.ExitCode -ne 0) {
    Stop-Snapshot (@("git add failed (exit code $($add.ExitCode)). Nothing was committed or pushed.") + $add.Lines)
  }

  $staged = Invoke-Native git @("diff", "--cached", "--name-only", "--", "coop")
  if ($staged.ExitCode -ne 0) {
    Stop-Snapshot (@("git diff failed (exit code $($staged.ExitCode)). Nothing was committed or pushed.") + $staged.Lines)
  }
  if ($staged.Output.Count -eq 0) {
    Write-Host "No coop changes to snapshot."
    exit 0
  }

  # Commit the coop paths only. Whatever else is staged stays staged and is
  # not part of the snapshot.
  $commit = Invoke-Native git @("commit", "-m", $Message, "--", "coop")
  foreach ($line in $commit.Lines) { Write-Host $line }
  if ($commit.ExitCode -ne 0) {
    Stop-Snapshot @("git commit failed (exit code $($commit.ExitCode)). Nothing was pushed.")
  }

  $push = Invoke-Native git @("push", $allowed, "refs/heads/${branch}:refs/heads/${branch}")
  foreach ($line in $push.Lines) { Write-Host $line }
  if ($push.ExitCode -ne 0) {
    Stop-Snapshot @(
      "git push failed (exit code $($push.ExitCode)). The snapshot commit is on the local branch '$branch' but not on '$allowed'.",
      "After dealing with the cause shown above, send it with:",
      "",
      "  git push $allowed $branch"
    )
  }
}
finally {
  Pop-Location
}

