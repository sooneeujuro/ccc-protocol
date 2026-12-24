# Regression tests for scripts/ccc_push_snapshot.ps1.
#
# Every case builds a throwaway project with a local bare repository as its
# remote, so nothing here talks to a network.

. (Join-Path $PSScriptRoot 'helpers.ps1')

$installScript = Join-Path $repoRoot 'scripts\install-ccc.ps1'
$snapshotScript = Join-Path $repoRoot 'scripts\ccc_push_snapshot.ps1'

Use-IsolatedGit

# A project on branch "work" with coop installed, one commit, and that commit
# pushed to the bare repository "origin".
function New-TestProject {
  $root = New-TempRoot
  $remote = Join-Path $root 'remote.git'
  $project = Join-Path $root 'project'
  $null = Invoke-Git @('init', '--quiet', '--bare', $remote)
  $null = Invoke-Git @('init', '--quiet', $project)
  $null = Invoke-Git @('-C', $project, 'checkout', '--quiet', '-b', 'work')
  $null = Invoke-Git @('-C', $project, 'config', 'user.name', 'CCC Test')
  $null = Invoke-Git @('-C', $project, 'config', 'user.email', 'ccc-test@example.invalid')
  Write-Utf8File (Join-Path (Join-Path $project 'src') 'app.txt') "synthetic project source v1`n"
  $install = Invoke-Script $installScript @('-ProjectRoot', $project)
  if ($install.ExitCode -ne 0) { throw ('fixture install failed: ' + $install.Text) }
  $null = Invoke-Git @('-C', $project, 'add', '--all')
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'base')
  $null = Invoke-Git @('-C', $project, 'remote', 'add', 'origin', $remote)
  $null = Invoke-Git @('-C', $project, 'push', '--quiet', '--set-upstream', 'origin', 'work')
  return New-Object PSObject -Property @{ Root = $root; Project = $project; Remote = $remote }
}

# Two coop changes: one tracked file modified, one new file.
function Add-CoopChanges {
  param([string]$Project)
  $coop = Join-Path $Project 'coop'
  [System.IO.File]::AppendAllText((Join-Path $coop 'chat.md'), "2026-12-24 09:00 agent-a: synthetic chat line`n")
  Write-Utf8File (Join-Path (Join-Path $coop 'reports') '001_report.md') "VERDICT: ok`nsynthetic report`n"
}

# Project work that is not part of coop: one staged new file, one unstaged
# edit of a tracked file, one untracked file.
function Add-UnrelatedWork {
  param([string]$Project)
  Write-Utf8File (Join-Path $Project 'notes.txt') "unrelated staged working file`n"
  $null = Invoke-Git @('-C', $Project, 'add', 'notes.txt')
  Write-Utf8File (Join-Path (Join-Path $Project 'src') 'app.txt') "synthetic project source v2, unstaged edit`n"
  Write-Utf8File (Join-Path $Project 'draft.txt') "unrelated untracked draft`n"
}

# Every way a coop path can differ from the last commit: modified, new,
# deleted, staged by hand, ignored, and touched without a change of content.
function Add-MixedCoopChanges {
  param([string]$Project)
  $coop = Join-Path $Project 'coop'
  Add-CoopChanges $Project
  Remove-Item -LiteralPath (Join-Path (Join-Path $coop 'inbox_codex') '.gitkeep') -Force
  Write-Utf8File (Join-Path (Join-Path $coop 'inbox_claude') '002_task.md') "synthetic task`n"
  $null = Invoke-Git @('-C', $Project, 'add', 'coop/inbox_claude/002_task.md')
  Write-Utf8File (Join-Path (Join-Path (Join-Path $Project '.git') 'info') 'exclude') "coop/scratch/ignored.tmp`n"
  Write-Utf8File (Join-Path (Join-Path $coop 'scratch') 'ignored.tmp') "ignored scratch file`n"
  (Get-Item -LiteralPath (Join-Path $coop 'PROTOCOL.md')).LastWriteTime = (Get-Date '2030-01-01T00:00:00')
}

# The coop paths named in a snapshot listing, sorted. A listing line is a
# path, with or without a two-letter git status in front of it.
function Get-ListedCoopPaths {
  param([string]$Text)
  $paths = @()
  foreach ($line in ($Text -split "`n")) {
    if ($line -match '^(?:[ MADRCU?]{2} )?(coop/\S+)$') { $paths += $Matches[1] }
  }
  [Array]::Sort($paths, [System.StringComparer]::Ordinal)
  return $paths
}

function Get-Head {
  param([string]$Project)
  return [string](@(Invoke-Git @('-C', $Project, 'rev-parse', 'HEAD'))[0])
}

function Get-RemoteHead {
  param([string]$Remote, [string]$Branch = 'work')
  return [string](@(Invoke-Git @('--git-dir', $Remote, 'rev-parse', "refs/heads/$Branch"))[0])
}

Test-Case 'snapshot commits coop paths only' {
  $fixture = New-TestProject
  $project = $fixture.Project
  Add-CoopChanges $project
  Add-UnrelatedWork $project
  $before = Get-Head $project

  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('snapshot exits zero: ' + $result.Text)

  $committed = @(Invoke-Git @('-C', $project, 'diff', '--name-only', $before, 'HEAD')) -join ','
  Assert-Equal 'coop/chat.md,coop/reports/001_report.md' $committed 'snapshot commit holds the coop changes and nothing else'
  $left = @(Invoke-Git @('-C', $project, 'status', '--porcelain', '--untracked-files=all')) -join ','
  Assert-Equal 'A  notes.txt, M src/app.txt,?? draft.txt' $left 'unrelated work is left exactly as it was'
  Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote) 'snapshot commit is on the remote'
  $remoteFiles = @(Invoke-Git @('--git-dir', $fixture.Remote, 'ls-tree', '-r', '--name-only', 'refs/heads/work')) -join ','
  Assert-NotContains $remoteFiles 'notes.txt' 'unrelated staged file did not reach the remote'
  Assert-NotContains $remoteFiles 'draft.txt' 'unrelated untracked file did not reach the remote'
}

Test-Case 'files staged outside coop are not a snapshot on their own' {
  $fixture = New-TestProject
  $project = $fixture.Project
  Add-UnrelatedWork $project
  $before = Get-Head $project

  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('snapshot exits zero: ' + $result.Text)
  Assert-Contains $result.Text 'No coop changes to snapshot.' 'snapshot says there is nothing to do'
  Assert-Equal $before (Get-Head $project) 'no commit is created'
  Assert-Equal $before (Get-RemoteHead $fixture.Remote) 'nothing is pushed'
  $staged = @(Invoke-Git @('-C', $project, 'diff', '--cached', '--name-only')) -join ','
  Assert-Equal 'notes.txt' $staged 'the unrelated file is still staged'
}

Test-Case '-DryRun leaves the project, its index and the remote untouched' {
  $fixture = New-TestProject
  $project = $fixture.Project
  Add-MixedCoopChanges $project
  Add-UnrelatedWork $project
  $stagedBefore = @(Invoke-Git @('-C', $project, 'diff', '--cached', '--name-only')) -join ','
  $indexFile = Join-Path (Join-Path $project '.git') 'index'
  $indexBefore = Get-FileSha256 $indexFile
  $before = Get-TreeManifest $fixture.Root

  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project, '-DryRun')
  $after = Get-TreeManifest $fixture.Root
  Assert-Equal 0 $result.ExitCode ('dry run exits zero: ' + $result.Text)
  Assert-Contains $result.Text 'Dry run.' 'dry run announces itself'
  Assert-Equal $indexBefore (Get-FileSha256 $indexFile) 'the index file is byte-identical'
  Assert-Equal '' (Get-ManifestDifference $before $after) 'no file of the project, its .git folder or the remote changed'
  $stagedAfter = @(Invoke-Git @('-C', $project, 'diff', '--cached', '--name-only')) -join ','
  Assert-Equal 'coop/inbox_claude/002_task.md,notes.txt' $stagedBefore 'fixture has one coop file and one other file staged'
  Assert-Equal $stagedBefore $stagedAfter 'the dry run staged nothing'
}

Test-Case '-DryRun lists exactly the coop paths the snapshot then commits' {
  $fixture = New-TestProject
  $project = $fixture.Project
  Add-MixedCoopChanges $project
  Add-UnrelatedWork $project
  $before = Get-Head $project

  $dry = Invoke-Script $snapshotScript @('-ProjectRoot', $project, '-DryRun')
  Assert-Equal 0 $dry.ExitCode ('dry run exits zero: ' + $dry.Text)
  $listed = @(Get-ListedCoopPaths $dry.Text) -join ','
  Assert-Equal 'coop/chat.md,coop/inbox_claude/002_task.md,coop/inbox_codex/.gitkeep,coop/reports/001_report.md' $listed 'dry run lists the changed coop paths and nothing else'
  foreach ($other in @('notes.txt', 'draft.txt', 'app.txt', 'ignored.tmp', 'PROTOCOL.md')) {
    Assert-NotContains $dry.Text $other "dry run does not mention $other"
  }
  Assert-Equal $before (Get-Head $project) 'the dry run created no commit'

  $real = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $real.ExitCode ('snapshot exits zero: ' + $real.Text)
  $committed = @(Invoke-Git @('-C', $project, 'diff', '--name-only', $before, 'HEAD'))
  [Array]::Sort($committed, [System.StringComparer]::Ordinal)
  Assert-Equal $listed ($committed -join ',') 'the snapshot commits exactly what the dry run listed'
}

Complete-Tests
