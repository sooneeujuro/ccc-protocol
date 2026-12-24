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

Complete-Tests
