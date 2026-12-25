# Regression tests for scripts/ccc_push_snapshot.ps1.
#
# Every case builds a throwaway project with a local bare repository as its
# remote, and a stand-in answers for the GitHub CLI, so nothing here talks to
# a network.

. (Join-Path $PSScriptRoot 'helpers.ps1')

$installScript = Join-Path $repoRoot 'scripts\install-ccc.ps1'
$snapshotScript = Join-Path $repoRoot 'scripts\ccc_push_snapshot.ps1'

Use-IsolatedGit
Use-FakeGh

# A project on branch "work" with coop installed, one commit, that commit
# pushed to the bare repository "origin", and "origin" named as the remote
# for coop records. The stand-in gh starts out unable to tell anything.
function New-TestProject {
  Set-FakeGhAnswer ''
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
  $null = Invoke-Git @('-C', $project, 'config', 'ccc.snapshotRemote', 'origin')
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

# The branch names of a bare repository, comma separated.
function Get-RemoteBranches {
  param([string]$Remote)
  return (@(Invoke-Git @('--git-dir', $Remote, 'for-each-ref', '--format=%(refname:short)', 'refs/heads')) -join ',')
}

# A second bare repository next to the project, added as remote "elsewhere".
function Add-OtherRemote {
  param($Fixture)
  $other = Join-Path $Fixture.Root 'elsewhere.git'
  $null = Invoke-Git @('init', '--quiet', '--bare', $other)
  $null = Invoke-Git @('-C', $Fixture.Project, 'remote', 'add', 'elsewhere', $other)
  return $other
}

# Gives the project a submodule "library" with a bare repository of its own,
# one commit in the submodule that this repository does not have yet, and a
# project commit that points at it. Returns the submodule's bare repository.
function Add-SubmoduleWithUnpushedCommit {
  param($Fixture)
  $project = $Fixture.Project
  $library = Join-Path $Fixture.Root 'library.git'
  $null = Invoke-Git @('clone', '--quiet', '--bare', $Fixture.Remote, $library)
  $null = Invoke-Git @('-C', $project, 'submodule', '--quiet', 'add', '-b', 'work', $library, 'library')
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'add the library')
  $null = Invoke-Git @('-C', $project, 'push', '--quiet', 'origin', 'work')
  $checkout = Join-Path $project 'library'
  $null = Invoke-Git @('-C', $checkout, 'config', 'user.name', 'CCC Test')
  $null = Invoke-Git @('-C', $checkout, 'config', 'user.email', 'ccc-test@example.invalid')
  Write-Utf8File (Join-Path $checkout 'lib.txt') "synthetic library work`n"
  $null = Invoke-Git @('-C', $checkout, 'add', 'lib.txt')
  $null = Invoke-Git @('-C', $checkout, 'commit', '--quiet', '-m', 'synthetic library commit')
  $null = Invoke-Git @('-C', $project, 'add', 'library')
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'move the library pointer')
  return $library
}

# Gives "origin" the file:// URL of the same bare repository. The snapshot
# script asks gh about an address of that form, while git keeps pushing to
# the local folder. Returns the URL.
function Set-OriginFileUrl {
  param($Fixture)
  $path = $Fixture.Remote.Replace('\', '/')
  if (-not $path.StartsWith('/')) { $path = '/' + $path }
  $url = 'file://' + $path
  $null = Invoke-Git @('-C', $Fixture.Project, 'remote', 'set-url', 'origin', $url)
  return $url
}

# Another clone of the remote commits an edit of the operator's command file
# and pushes it, so that the remote branch is ahead of the project.
function Push-EditFromOtherClone {
  param($Fixture)
  $other = Join-Path $Fixture.Root 'other-clone'
  $null = Invoke-Git @('clone', '--quiet', '--branch', 'work', $Fixture.Remote, $other)
  $null = Invoke-Git @('-C', $other, 'config', 'user.name', 'CCC Test')
  $null = Invoke-Git @('-C', $other, 'config', 'user.email', 'ccc-test@example.invalid')
  Write-Utf8File (Join-Path (Join-Path (Join-Path $other 'coop') 'operator') 'commands.md') "# Operator Commands`n`n- CMD-1 synthetic command`n"
  $null = Invoke-Git @('-C', $other, 'commit', '--quiet', '--all', '-m', 'operator edit')
  $null = Invoke-Git @('-C', $other, 'push', '--quiet', 'origin', 'work')
}

# A project on branch "work" that is a clone made with --depth, of a
# repository that has branch "main". "work" was made in the clone and pushed
# with the command that the script prints. Such a clone fetches "main" only,
# so it keeps no remote-tracking branch for "work".
function New-ShallowProject {
  $fixture = New-TestProject
  $null = Invoke-Git @('--git-dir', $fixture.Remote, 'branch', '--move', 'work', 'main')
  $project = Join-Path $fixture.Root 'shallow-clone'
  $null = Invoke-Git @('clone', '--quiet', '--no-local', '--depth', '1', '--branch', 'main', $fixture.Remote, $project)
  $null = Invoke-Git @('-C', $project, 'config', 'user.name', 'CCC Test')
  $null = Invoke-Git @('-C', $project, 'config', 'user.email', 'ccc-test@example.invalid')
  $null = Invoke-Git @('-C', $project, 'checkout', '--quiet', '-b', 'work')
  $null = Invoke-Git @('-C', $project, 'push', '--quiet', '--set-upstream', 'origin', 'work')
  $null = Invoke-Git @('-C', $project, 'config', 'ccc.snapshotRemote', 'origin')
  $fixture.Project = $project
  return $fixture
}

# The names of all refs of a repository, comma separated.
function Get-RefNames {
  param([string]$Project)
  return (@(Invoke-Git @('-C', $Project, 'for-each-ref', '--format=%(refname)')) -join ',')
}

# Whether this host lets a script make $Encoding the output encoding of the
# console. Windows refuses without a console, or when it lacks the code page.
function Test-ConsoleEncoding {
  param([System.Text.Encoding]$Encoding)
  $saved = [Console]::OutputEncoding
  try {
    [Console]::OutputEncoding = $Encoding
    [Console]::OutputEncoding = $saved
    return $true
  }
  catch {
    return $false
  }
}

# Runs a dry run of the snapshot script inside this process while $Encoding
# is the output encoding of the console, and returns what the script writes
# to the host as one text. Unlike in Invoke-Script, no console code page sits
# between the script and that text.
function Get-DryRunText {
  param([string]$Project, [System.Text.Encoding]$Encoding)
  $saved = [Console]::OutputEncoding
  [Console]::OutputEncoding = $Encoding
  try {
    return (@(& $snapshotScript -ProjectRoot $Project -DryRun 6>&1 | ForEach-Object { [string]$_ }) -join "`n")
  }
  finally {
    [Console]::OutputEncoding = $saved
  }
}

# Runs the snapshot script and checks that it refused: exit code 1, the
# explanation, none of the texts in $Absent, and not one changed file in the
# project, its .git folder or the remotes.
function Assert-Refusal {
  param($Fixture, [string[]]$Expected, [string[]]$Arguments = @(), [string[]]$Absent = @())
  $before = Get-TreeManifest $Fixture.Root
  $result = Invoke-Script $snapshotScript (@('-ProjectRoot', $Fixture.Project) + $Arguments)
  $after = Get-TreeManifest $Fixture.Root
  Assert-Equal 1 $result.ExitCode ('a refused snapshot exits with code 1: ' + $result.Text)
  Assert-Contains $result.Text 'Refusing to snapshot' 'the script says that it refuses'
  foreach ($needle in $Expected) {
    Assert-Contains $result.Text $needle 'the refusal explains itself'
  }
  foreach ($needle in $Absent) {
    Assert-NotContains $result.Text $needle 'the refusal leaves this out'
  }
  Assert-Equal '' (Get-ManifestDifference $before $after) 'a refused snapshot changes no file'
}

Test-Case 'snapshots the project that -ProjectRoot names when the name has square brackets' {
  # Two projects with coop changes. The script is started inside one and
  # asked for the other, whose folder has square brackets in its name.
  $here = New-TestProject
  $asked = New-TestProject
  $project = Join-Path $asked.Root 'records [v2]'
  [System.IO.Directory]::Move($asked.Project, $project)
  Add-CoopChanges $here.Project
  Add-CoopChanges $project
  $hereBefore = Get-TreeManifest $here.Root
  $before = Get-Head $project

  Push-Location -LiteralPath $here.Project
  try {
    $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  }
  finally {
    Pop-Location
  }
  Assert-Equal '' (Get-ManifestDifference $hereBefore (Get-TreeManifest $here.Root)) 'the project the script was started in, and its remote, are untouched'
  Assert-Equal 0 $result.ExitCode ('snapshot exits zero: ' + $result.Text)
  $committed = @(Invoke-Git @('-C', $project, 'diff', '--name-only', $before, 'HEAD')) -join ','
  Assert-Equal 'coop/chat.md,coop/reports/001_report.md' $committed 'the snapshot commit is in the project that was asked for'
  Assert-Equal (Get-Head $project) (Get-RemoteHead $asked.Remote) 'the snapshot commit is on the remote of that project'

  # The same folder named by a relative path.
  Add-CoopChanges $project
  Push-Location -LiteralPath $asked.Root
  try {
    $dry = Invoke-Script $snapshotScript @('-ProjectRoot', 'records [v2]', '-DryRun')
  }
  finally {
    Pop-Location
  }
  Assert-Equal 0 $dry.ExitCode ('dry run exits zero for a relative path: ' + $dry.Text)
  Assert-Contains $dry.Text 'coop/chat.md' 'the dry run lists the change of the project that was asked for'
  Assert-Contains $dry.Text $asked.Remote 'the dry run names the remote of that project'
}

Test-Case 'a -ProjectRoot that does not exist ends the script before anything else' {
  $here = New-TestProject
  Add-CoopChanges $here.Project
  $hereBefore = Get-TreeManifest $here.Root
  Push-Location -LiteralPath $here.Project
  try {
    $result = Invoke-Script $snapshotScript @('-ProjectRoot', (Join-Path $here.Root 'no such [folder]'))
  }
  finally {
    Pop-Location
  }
  Assert-Equal 1 $result.ExitCode ('a missing project folder exits with code 1: ' + $result.Text)
  Assert-Equal '' (Get-ManifestDifference $hereBefore (Get-TreeManifest $here.Root)) 'the project the script was started in, and its remote, are untouched'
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

Test-Case 'a file name outside ASCII is listed as git writes it, with the plain text below' {
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  if (-not (Test-ConsoleEncoding $utf8)) {
    Write-Host '       not checked here: this host does not let the output encoding of the console be set'
    return
  }
  $fixture = New-TestProject
  $project = $fixture.Project
  $reports = Join-Path (Join-Path $project 'coop') 'reports'
  # A Korean word, built from code points so that this file stays ASCII.
  $word = -join [char[]](0xBCF4, 0xACE0, 0xC11C)
  Write-Utf8File (Join-Path $reports "$word 1.md") "synthetic report`n"
  Write-Utf8File (Join-Path $reports 'plain name.md') "synthetic report`n"
  $escaped = '"coop/reports/\353\263\264\352\263\240\354\204\234 1.md"'
  $plain = '     = "coop/reports/' + $word + ' 1.md"'

  $text = Get-DryRunText $project $utf8
  Assert-Contains $text "?? $escaped`n$plain`n" 'under the line of git the same path follows in plain text'
  Assert-Contains $text "?? `"coop/reports/plain name.md`"`n" 'a path within ASCII is listed as before'
  $second = @($text -split "`n" | Where-Object { $_.StartsWith('     = ') })
  Assert-Equal 1 $second.Count 'only the path outside ASCII gets a second line'

  # Code page 949, the console of a Korean Windows system, holds the word. A
  # console window shows it. Output that a program captures is bytes in that
  # code page, which a reader that expects UTF-8 cannot make out, so there
  # the list stays ASCII. Which of the two this run is depends on how the
  # test file was started: run_tests.ps1 captures its output.
  $korean = [System.Text.Encoding]::GetEncoding(949)
  if (Test-ConsoleEncoding $korean) {
    $text = Get-DryRunText $project $korean
    Assert-Contains $text "?? $escaped`n" 'the line of git is there under code page 949'
    if ([Console]::IsOutputRedirected) {
      Assert-NotContains $text '     = ' 'no second line in captured output under code page 949'
    }
    else {
      Assert-Contains $text "?? $escaped`n$plain`n" 'the plain text is shown in a console window under code page 949'
    }
  }
  else {
    Write-Host '       not checked here: code page 949 cannot be set on this console'
  }

  # Code page 437 cannot, so there the list stays as git wrote it.
  $western = [System.Text.Encoding]::GetEncoding(437)
  if (Test-ConsoleEncoding $western) {
    $text = Get-DryRunText $project $western
    Assert-Contains $text "?? $escaped`n" 'the line of git is there under code page 437'
    Assert-NotContains $text '     = ' 'no second line when the console cannot show the name'
  }
  else {
    Write-Host '       not checked here: code page 437 cannot be set on this console'
  }

  # The snapshot itself, run the way an operator runs it.
  $before = Get-Head $project
  $real = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $real.ExitCode ('snapshot exits zero: ' + $real.Text)
  Assert-Contains $real.Text "?? $escaped" 'the snapshot lists the path as git writes it'
  $committed = @(Invoke-Git @('-C', $project, 'diff', '--name-only', $before, 'HEAD')) -join ','
  Assert-Equal "coop/reports/plain name.md,$escaped" $committed 'the snapshot commit holds both files'

  # A renamed file: both names of the line are shown.
  $null = Invoke-Git @('-C', $project, 'mv', "coop/reports/$word 1.md", "coop/reports/$word 2.md")
  $renamed = $escaped.Replace(' 1.md', ' 2.md')
  $text = Get-DryRunText $project $utf8
  Assert-Contains $text "R  $escaped -> $renamed`n$plain -> `"coop/reports/$word 2.md`"`n" 'both names of a renamed file follow in plain text'
}

Test-Case 'file names are listed alike when git is set to write them unescaped' {
  # core.quotePath=false, a common setting where file names are not ASCII. git
  # then writes the bytes of a name as they are. PowerShell reads them in the
  # console code page, which can turn them into another name, and a character
  # that turns the writing direction would reach the console.
  $fixture = New-TestProject
  $project = $fixture.Project
  $reports = Join-Path (Join-Path $project 'coop') 'reports'
  $word = -join [char[]](0xBCF4, 0xACE0, 0xC11C)
  Write-Utf8File (Join-Path $reports "$word 1.md") "synthetic report`n"
  Write-Utf8File (Join-Path $reports ('dir' + [char]0x202E + 'dm.txt')) "synthetic report`n"
  $usual = Invoke-Script $snapshotScript @('-ProjectRoot', $project, '-DryRun')
  Assert-Equal 0 $usual.ExitCode ('dry run exits zero: ' + $usual.Text)

  $null = Invoke-Git @('-C', $project, 'config', 'core.quotePath', 'false')
  $unescaped = Invoke-Script $snapshotScript @('-ProjectRoot', $project, '-DryRun')
  Assert-Equal 0 $unescaped.ExitCode ('dry run exits zero with core.quotePath=false: ' + $unescaped.Text)
  Assert-Contains $unescaped.Text '?? "coop/reports/\353\263\264\352\263\240\354\204\234 1.md"' 'the list has the escaped name, which every code page carries'
  Assert-Contains $unescaped.Text '?? "coop/reports/dir\342\200\256dm.txt"' 'the name with a direction mark is escaped as well'
  Assert-Equal $usual.Text $unescaped.Text 'the setting makes no difference to the dry run'
}

Test-Case 'a name that could mislead in plain text gets no second line' {
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  if (-not (Test-ConsoleEncoding $utf8)) {
    Write-Host '       not checked here: this host does not let the output encoding of the console be set'
    return
  }
  $fixture = New-TestProject
  $project = $fixture.Project
  $reports = Join-Path (Join-Path $project 'coop') 'reports'
  # A control character of the upper range, which some terminals take as the
  # start of a command; a line separator; a character that turns the writing
  # direction of what follows it.
  Write-Utf8File (Join-Path $reports ('ctl' + [char]0x9B + '2Kname.md')) "synthetic report`n"
  Write-Utf8File (Join-Path $reports ('sep' + [char]0x2028 + 'name.md')) "synthetic report`n"
  Write-Utf8File (Join-Path $reports ('dir' + [char]0x202E + 'dm.txt')) "synthetic report`n"

  $text = Get-DryRunText $project $utf8
  Assert-Contains $text "?? `"coop/reports/ctl\302\2332Kname.md`"`n" 'the name with a control character is listed as git writes it'
  Assert-Contains $text "?? `"coop/reports/sep\342\200\250name.md`"`n" 'the name with a line separator is listed as git writes it'
  Assert-Contains $text "?? `"coop/reports/dir\342\200\256dm.txt`"`n" 'the name with a direction mark is listed as git writes it'
  Assert-NotContains $text '     = ' 'none of the three lines is followed by a second one'

  if ($onWindows) {
    Write-Host '       not checked here: Windows has no file names that are not Unicode'
    return
  }
  # One name with a byte that is no UTF-8. One with a backslash and three
  # digits in front of such a byte: read as two escaped bytes, they would be
  # the UTF-8 form of a letter that is not in the name.
  $maker = Join-Path $fixture.Root 'make-names.sh'
  Write-Utf8File $maker ('cd "$1" || exit 1' + "`n" + 'printf "synthetic\n" > "$(printf "bad\377name.md")"' + "`n" + 'printf "synthetic\n" > "$(printf "odd\\\\303\251.md")"' + "`n")
  & sh $maker $reports
  Assert-Equal 0 $LASTEXITCODE 'the fixture files were written'

  $text = Get-DryRunText $project $utf8
  Assert-Contains $text "?? `"coop/reports/bad\377name.md`"`n" 'the name that is not UTF-8 is listed as git writes it'
  Assert-Contains $text "?? `"coop/reports/odd\\303\251.md`"`n" 'the name with a backslash is listed as git writes it'
  Assert-NotContains $text '     = ' 'still no line is followed by a second one'
}

Test-Case 'refuses until the project names a remote for its coop records' {
  $fixture = New-TestProject
  $null = Invoke-Git @('-C', $fixture.Project, 'config', '--unset', 'ccc.snapshotRemote')
  Add-CoopChanges $fixture.Project
  Assert-Refusal $fixture @('git config ccc.snapshotRemote <remote-name>', 'Remotes of this project: origin', 'every file committed on the branch, not only coop', 'The operator names the remote')
  Assert-Refusal $fixture @('git config ccc.snapshotRemote <remote-name>') @('-DryRun')
}

Test-Case 'a remote named only in the global git configuration does not count' {
  $fixture = New-TestProject
  $null = Invoke-Git @('-C', $fixture.Project, 'config', '--unset', 'ccc.snapshotRemote')
  Add-CoopChanges $fixture.Project
  $null = Invoke-Git @('config', '--file', $env:GIT_CONFIG_GLOBAL, 'ccc.snapshotRemote', 'origin')
  try {
    Assert-Refusal $fixture @('git config ccc.snapshotRemote <remote-name>')
  }
  finally {
    $null = Invoke-Git @('config', '--file', $env:GIT_CONFIG_GLOBAL, '--unset', 'ccc.snapshotRemote')
  }
}

Test-Case 'refuses when the named remote does not exist' {
  $fixture = New-TestProject
  $null = Invoke-Git @('-C', $fixture.Project, 'config', 'ccc.snapshotRemote', 'records')
  Add-CoopChanges $fixture.Project
  Assert-Refusal $fixture @("ccc.snapshotRemote names 'records'", 'Remotes of this project: origin')
}

Test-Case 'refuses a branch without an upstream and says how to set one' {
  $fixture = New-TestProject
  $null = Invoke-Git @('-C', $fixture.Project, 'checkout', '--quiet', '-b', 'side')
  Add-CoopChanges $fixture.Project
  Assert-Refusal $fixture @("branch 'side' has no upstream branch", 'git push --set-upstream origin side', 'sends the whole branch with every file committed on it, not only coop', 'If the operator wants this branch there')
  Assert-Equal 'work' (Get-RemoteBranches $fixture.Remote) 'the remote has no new branch'
}

Test-Case 'refuses when the upstream is on another remote' {
  $fixture = New-TestProject
  $other = Add-OtherRemote $fixture
  $null = Invoke-Git @('-C', $fixture.Project, 'config', 'branch.work.remote', 'elsewhere')
  Add-CoopChanges $fixture.Project
  Assert-Refusal $fixture @("on remote 'elsewhere'", 'git push --set-upstream origin work')
  Assert-Equal '' (Get-RemoteBranches $other) 'nothing reached the other remote'
}

Test-Case 'refuses when the upstream branch has another name' {
  $fixture = New-TestProject
  $null = Invoke-Git @('-C', $fixture.Project, 'checkout', '--quiet', '-b', 'feature', '--track', 'origin/work')
  Add-CoopChanges $fixture.Project
  Assert-Refusal $fixture @("branch 'feature' has 'refs/heads/work' on remote 'origin' as its upstream", 'git push --set-upstream origin feature')
  Assert-Equal 'work' (Get-RemoteBranches $fixture.Remote) 'the remote has no new branch'
}

Test-Case 'refuses on a detached HEAD' {
  $fixture = New-TestProject
  $project = $fixture.Project
  $null = Invoke-Git @('-C', $project, 'checkout', '--quiet', '--detach')
  Add-CoopChanges $project
  Assert-Refusal $fixture @('is not on a branch') -Absent @('rebase')

  # git am, stopped at a patch that is in the project already, keeps a folder
  # that a rebase uses as well. git rebase --continue refuses then.
  $patch = [string](Invoke-Git @('-C', $project, 'format-patch', '-1', '--output-directory', $fixture.Root))
  try { $null = Invoke-Git @('-C', $project, 'am', $patch) } catch { }
  Assert-True (Test-Path -LiteralPath (Join-Path (Join-Path (Join-Path $project '.git') 'rebase-apply') 'applying')) 'git am has stopped'
  Assert-Refusal $fixture @('is not on a branch') -Absent @('rebase')
}

Test-Case 'finds the rebase of a linked worktree below a folder with a Korean name' {
  $korean = [System.Text.Encoding]::GetEncoding(949)
  if (-not (Test-ConsoleEncoding $korean)) {
    Write-Host '       not checked here: code page 949 cannot be set on this console'
    return
  }
  $fixture = New-TestProject
  $folder = Join-Path $fixture.Root (-join [char[]](0xD55C, 0xAE00, 0xC2E4))
  $null = [System.IO.Directory]::CreateDirectory($folder)
  $project = Join-Path $folder 'project'
  $linked = Join-Path $folder 'linked'
  [System.IO.Directory]::Move($fixture.Project, $project)
  $null = Invoke-Git @('-C', $project, 'worktree', 'add', '--quiet', '-b', 'side', $linked)
  foreach ($checkout in @($project, $linked)) {
    Write-Utf8File (Join-Path (Join-Path $checkout 'src') 'app.txt') "synthetic project source, $(Split-Path -Leaf $checkout)`n"
    $null = Invoke-Git @('-C', $checkout, 'commit', '--quiet', '--all', '-m', 'source edit')
  }
  try { $null = Invoke-Git @('-C', $linked, 'rebase', '--quiet', 'work') } catch { }
  Assert-Contains (Get-DryRunText $linked $korean) 'has a rebase in progress' 'the rebase is found under code page 949'
}

Test-Case 'names a rebase that is not finished, and the way out of it works' {
  # The operator pulls with a rebase, both sides have changed the same coop
  # file, and an agent writes to another record before the rebase goes on.
  $fixture = New-TestProject
  $project = $fixture.Project
  $coop = Join-Path $project 'coop'
  $commands = Join-Path (Join-Path $coop 'operator') 'commands.md'
  Push-EditFromOtherClone $fixture
  [System.IO.File]::AppendAllText($commands, "- CMD-1 handled`n")
  $rejected = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 1 $rejected.ExitCode ('a rejected push exits with code 1: ' + $rejected.Text)
  try { $null = Invoke-Git @('-C', $project, 'pull', '--quiet', '--rebase', 'origin', 'work') } catch { }
  $expected = @('has a rebase in progress', 'git add coop', 'git rebase --continue')
  Assert-Refusal $fixture $expected -Absent @('is not on a branch of a git repository')

  Write-Utf8File $commands "# Operator Commands`n`n- CMD-1 synthetic command, handled`n"
  $null = Invoke-Git @('-C', $project, 'add', '--', 'coop/operator/commands.md')
  [System.IO.File]::AppendAllText((Join-Path $coop 'chat.md'), "2026-12-25 09:00 agent-a: synthetic line written meanwhile`n")
  Assert-Refusal $fixture $expected
  $null = Invoke-Git @('-C', $project, 'add', 'coop')
  $null = Invoke-Git @('-C', $project, '-c', 'core.editor=true', 'rebase', '--continue')
  $sent = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $sent.ExitCode ('the run after the rebase exits zero: ' + $sent.Text)
  Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote) 'the rebased snapshot is on the remote'
  Assert-Contains ([string](Invoke-Git @('-C', $project, 'show', 'HEAD:coop/chat.md'))) 'written meanwhile' 'the line written meanwhile is in it'
}

Test-Case 'the way out of a rebase works for a conflict outside coop' {
  # The branch is rebased as a whole. "git add coop" alone left src/app.txt
  # unresolved, and git refused to go on. It also refuses while another tracked
  # file has changed, and does not name that file.
  $fixture = New-TestProject
  $project = $fixture.Project
  $source = Join-Path (Join-Path $project 'src') 'app.txt'
  $notes = Join-Path $project 'notes.txt'
  $null = Invoke-Git @('-C', $project, 'config', 'rebase.backend', 'apply')
  $null = Invoke-Git @('-C', $project, 'checkout', '--quiet', '-b', 'side')
  Write-Utf8File $source "synthetic project source, side branch`n"
  Write-Utf8File $notes "synthetic notes`n"
  $null = Invoke-Git @('-C', $project, 'add', '--', 'src/app.txt', 'notes.txt')
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'source edit on the side branch')
  $null = Invoke-Git @('-C', $project, 'checkout', '--quiet', 'work')
  Write-Utf8File $source "synthetic project source, work branch`n"
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '--all', '-m', 'source edit on the work branch')
  try { $null = Invoke-Git @('-C', $project, 'rebase', '--quiet', 'side') } catch { }
  [System.IO.File]::AppendAllText($notes, "a line written meanwhile`n")
  Assert-Refusal $fixture @('has a rebase in progress', 'also those outside coop, and stage the files (git status lists them)', 'git add coop', 'git stash push -- <file>', 'git rebase --continue')

  Write-Utf8File $source "synthetic project source, both branches`n"
  Assert-Equal ' M notes.txt,UU src/app.txt' (@(Invoke-Git @('-C', $project, 'status', '--porcelain')) -join ',') 'git status lists both files'
  $null = Invoke-Git @('-C', $project, 'add', '--', 'src/app.txt')
  $null = Invoke-Git @('-C', $project, 'add', 'coop')
  $null = Invoke-Git @('-C', $project, 'stash', 'push', '--quiet', '--', 'notes.txt')
  $null = Invoke-Git @('-C', $project, '-c', 'core.editor=true', 'rebase', '--continue')
  Assert-Equal 'work' ([string](Invoke-Git @('-C', $project, 'symbolic-ref', '--short', 'HEAD'))) 'the rebase is finished and the project is on its branch'
  $null = Invoke-Git @('-C', $project, 'stash', 'pop', '--quiet')
  Assert-Contains ([System.IO.File]::ReadAllText($notes)) 'written meanwhile' 'the change put aside is back'
}

Test-Case 'a tag with the name of the branch does not stop the snapshot' {
  # git shortens "refs/heads/work" to "heads/work" while a tag "work" exists.
  $fixture = New-TestProject
  $project = $fixture.Project
  $null = Invoke-Git @('-C', $project, 'tag', 'work')
  Add-CoopChanges $project

  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('snapshot exits zero: ' + $result.Text)
  Assert-Contains $result.Text "Pushing to: remote 'origin', branch 'work'" 'the snapshot names the branch'
  Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote) 'the snapshot commit is on the remote branch'

  # A new branch, also with a tag of its name: the command that the refusal
  # prints works as it stands, and the next snapshot goes out.
  $null = Invoke-Git @('-C', $project, 'checkout', '--quiet', '-b', 'side')
  $null = Invoke-Git @('-C', $project, 'tag', 'side')
  Add-CoopChanges $project
  Assert-Refusal $fixture @("branch 'side' has no upstream branch", "`n  git push --set-upstream origin heads/side`n")
  $null = Invoke-Git @('-C', $project, 'push', '--quiet', '--set-upstream', 'origin', 'heads/side')
  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('snapshot exits zero after that command: ' + $result.Text)
  Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote 'side') 'the snapshot commit is on the new branch of the remote'

  # The command that the script prints after a failed push works as well.
  $null = Invoke-Git @('-C', $project, 'checkout', '--quiet', 'work')
  Push-EditFromOtherClone $fixture
  Add-CoopChanges $project
  $rejected = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 1 $rejected.ExitCode ('a rejected push exits with code 1: ' + $rejected.Text)
  Assert-Contains $rejected.Text "`n  git push origin heads/work" 'the command tells the branch from the tag'
  $null = Invoke-Git @('-C', $project, 'pull', '--quiet', '--rebase', 'origin', 'work')
  $null = Invoke-Git @('-C', $project, 'push', '--quiet', 'origin', 'heads/work')
  Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote) 'the snapshot commit is on the remote branch after that command'

  $remoteTags = @(Invoke-Git @('--git-dir', $fixture.Remote, 'for-each-ref', '--format=%(refname:short)', 'refs/tags')) -join ','
  Assert-Equal '' $remoteTags 'no tag reached the remote'
}

Test-Case 'refuses when an ignore rule of the project covers coop' {
  # coop ignored and no longer tracked: no change under it ever shows up.
  $fixture = New-TestProject
  $project = $fixture.Project
  Write-Utf8File (Join-Path $project '.gitignore') "coop/`n"
  $null = Invoke-Git @('-C', $project, 'rm', '-r', '--quiet', '--cached', 'coop')
  $null = Invoke-Git @('-C', $project, 'add', '.gitignore')
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'ignore coop')
  $null = Invoke-Git @('-C', $project, 'push', '--quiet', 'origin', 'work')
  Add-CoopChanges $project
  Assert-Refusal $fixture @('an ignore rule of this project covers the coop folder', "The rule (file:line:pattern):`n  .gitignore:1:coop/`n", 'is for the operator to decide') -Absent @('No coop changes to snapshot.')
  Assert-Refusal $fixture @('  .gitignore:1:coop/') @('-DryRun') -Absent @('No coop changes to snapshot.')
}

Test-Case 'refuses an ignored coop folder even when its files are tracked' {
  $fixture = New-TestProject
  $project = $fixture.Project
  Write-Utf8File (Join-Path (Join-Path (Join-Path $project '.git') 'info') 'exclude') "/coop`n"
  Add-CoopChanges $project
  Assert-Refusal $fixture @('an ignore rule of this project covers the coop folder', 'info/exclude:1:/coop')
}

Test-Case 'an ignore rule that re-includes coop does not stop the snapshot' {
  $fixture = New-TestProject
  $project = $fixture.Project
  Write-Utf8File (Join-Path (Join-Path (Join-Path $project '.git') 'info') 'exclude') "/*`n!/coop/`n"
  Add-CoopChanges $project
  $before = Get-Head $project

  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('snapshot exits zero: ' + $result.Text)
  $committed = @(Invoke-Git @('-C', $project, 'diff', '--name-only', $before, 'HEAD')) -join ','
  Assert-Equal 'coop/chat.md,coop/reports/001_report.md' $committed 'the snapshot commit holds the coop changes'
  Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote) 'the snapshot commit is on the remote'
}

Test-Case 'pushes to the named remote even when push defaults point elsewhere' {
  $fixture = New-TestProject
  $project = $fixture.Project
  $other = Add-OtherRemote $fixture
  $null = Invoke-Git @('-C', $project, 'config', 'remote.pushDefault', 'elsewhere')
  Add-CoopChanges $project

  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('snapshot exits zero: ' + $result.Text)
  Assert-Contains $result.Text "Pushing to: remote 'origin', branch 'work'" 'the snapshot names its target'
  Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote) 'the snapshot commit is on the named remote'
  Assert-Equal '' (Get-RemoteBranches $other) 'nothing reached the other remote'
}

Test-Case 'pushes no tag when push.followTags is set' {
  $fixture = New-TestProject
  $project = $fixture.Project
  $null = Invoke-Git @('-C', $project, 'config', 'push.followTags', 'true')
  $null = Invoke-Git @('-C', $project, 'tag', '--annotate', '-m', 'synthetic annotated tag', 'synthetic-tag')
  Add-CoopChanges $project

  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('snapshot exits zero: ' + $result.Text)
  Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote) 'the snapshot commit is on the remote'
  $remoteTags = @(Invoke-Git @('--git-dir', $fixture.Remote, 'for-each-ref', '--format=%(refname:short)', 'refs/tags')) -join ','
  Assert-Equal '' $remoteTags 'no tag reached the remote'
}

Test-Case 'pushes no submodule when push settings ask for it' {
  foreach ($setting in @('push.recurseSubmodules=on-demand', 'push.recurseSubmodules=only', 'submodule.recurse=true')) {
    $fixture = New-TestProject
    $project = $fixture.Project
    $library = Add-SubmoduleWithUnpushedCommit $fixture
    $libraryBefore = Get-RemoteHead $library
    $name, $value = $setting -split '='
    $null = Invoke-Git @('-C', $project, 'config', $name, $value)
    Add-CoopChanges $project

    $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
    Assert-Equal 0 $result.ExitCode ("snapshot exits zero with ${setting}: " + $result.Text)
    Assert-Equal $libraryBefore (Get-RemoteHead $library) "the repository of the submodule received nothing with $setting"
    Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote) "the snapshot commit is on the named remote with $setting"
  }
}

Test-Case 'a submodule check that the project asked git for still stops the push' {
  $fixture = New-TestProject
  $project = $fixture.Project
  $library = Add-SubmoduleWithUnpushedCommit $fixture
  $libraryBefore = Get-RemoteHead $library
  $remoteBefore = Get-RemoteHead $fixture.Remote
  $null = Invoke-Git @('-C', $project, 'config', 'push.recurseSubmodules', 'check')
  Add-CoopChanges $project

  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 1 $result.ExitCode ('a push that git refuses exits with code 1: ' + $result.Text)
  Assert-Contains $result.Text 'git push failed' 'the script says what failed'
  Assert-Equal $libraryBefore (Get-RemoteHead $library) 'the repository of the submodule received nothing'
  Assert-Equal $remoteBefore (Get-RemoteHead $fixture.Remote) 'the named remote received nothing'
}

Test-Case '-DryRun names the remote, the branch and the URL it would push to' {
  $fixture = New-TestProject
  Add-CoopChanges $fixture.Project
  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $fixture.Project, '-DryRun')
  Assert-Equal 0 $result.ExitCode ('dry run exits zero: ' + $result.Text)
  Assert-Contains $result.Text "Would push to: remote 'origin', branch 'work'" 'the dry run names remote and branch'
  Assert-Contains $result.Text $fixture.Remote 'the dry run shows the push URL'
}

Test-Case 'names the earlier commits that travel with the push' {
  $fixture = New-TestProject
  $project = $fixture.Project
  Add-CoopChanges $project
  $none = Invoke-Script $snapshotScript @('-ProjectRoot', $project, '-DryRun')
  Assert-Equal 0 $none.ExitCode ('dry run exits zero: ' + $none.Text)
  Assert-Contains $none.Text "No earlier commit of 'work' travels with the push" 'the dry run says that only the snapshot would be pushed'

  Write-Utf8File (Join-Path (Join-Path $project 'src') 'app.txt') "synthetic project source v2`n"
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'synthetic project commit', '--', 'src/app.txt')
  $earlier = [string](@(Invoke-Git @('-C', $project, 'rev-parse', '--short', 'HEAD'))[0])
  $dry = Invoke-Script $snapshotScript @('-ProjectRoot', $project, '-DryRun')
  Assert-Equal 0 $dry.ExitCode ('dry run exits zero: ' + $dry.Text)
  Assert-Contains $dry.Text "Earlier commits of 'work' that travel with the push" 'the dry run announces the earlier commits'
  Assert-Contains $dry.Text "  $earlier synthetic project commit" 'the dry run names the earlier commit'

  $real = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $real.ExitCode ('snapshot exits zero: ' + $real.Text)
  Assert-Contains $real.Text "  $earlier synthetic project commit" 'the snapshot names the earlier commit before it pushes'
  $after = Invoke-Script $snapshotScript @('-ProjectRoot', $project, '-DryRun')
  Assert-Contains $after.Text 'No coop changes to snapshot.' 'nothing is left to snapshot'
}

Test-Case 'a user name and password in the push URL are not printed' {
  $fixture = New-TestProject
  $project = $fixture.Project
  Add-CoopChanges $project
  $null = Invoke-Git @('-C', $project, 'remote', 'set-url', '--push', 'origin', 'https://synthetic-user:synthetic-secret@example.invalid/owner/records.git')
  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project, '-DryRun')
  Assert-Equal 0 $result.ExitCode ('dry run exits zero: ' + $result.Text)
  Assert-Contains $result.Text 'https://example.invalid/owner/records.git' 'the dry run shows the push URL'
  Assert-NotContains $result.Text 'synthetic-secret' 'the password stays out of the output'
  Assert-NotContains $result.Text 'synthetic-user' 'the user name stays out of the output'
  $calls = Get-FakeGhCalls
  Assert-Contains $calls 'repo view https://example.invalid/owner/records.git ' 'gh is asked about the URL without the credentials'
  Assert-NotContains $calls 'synthetic' 'the credentials are not handed to gh'

  # Without new coop changes and without a remote-tracking branch, the script
  # asks that URL what it holds. git may not use the network here.
  $null = Invoke-Git @('-C', $project, 'add', '--', 'coop')
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'synthetic coop commit')
  $null = Invoke-Git @('-C', $project, 'update-ref', '-d', 'refs/remotes/origin/work')
  $asked = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 1 $asked.ExitCode ('a run that cannot ask the remote exits with code 1: ' + $asked.Text)
  Assert-Contains $asked.Text 'are missing at https://example.invalid/owner/records.git: git ls-remote failed' 'the run names the URL that it could not ask'
  Assert-NotContains $asked.Text 'synthetic-secret' 'the password stays out of that message'
  Assert-NotContains $asked.Text 'synthetic-user' 'the user name stays out of that message'
}

Test-Case 'a user name and password in the upstream of a branch are not printed' {
  # "git push -u <url>" stores the URL as the upstream remote of the branch.
  $fixture = New-TestProject
  $null = Invoke-Git @('-C', $fixture.Project, 'config', 'branch.work.remote', 'https://synthetic-user:synthetic-secret@example.invalid/owner/records.git')
  Add-CoopChanges $fixture.Project
  Assert-Refusal $fixture @("branch 'work' has 'refs/heads/work' on remote 'https://example.invalid/owner/records.git' as its upstream") -Absent @('synthetic-secret', 'synthetic-user')
}

Test-Case 'a user name and password in ccc.snapshotRemote are not printed' {
  # A URL where the setting expects the name of a remote.
  $fixture = New-TestProject
  $null = Invoke-Git @('-C', $fixture.Project, 'config', 'ccc.snapshotRemote', 'https://synthetic-user:synthetic-secret@example.invalid/owner/records.git')
  Add-CoopChanges $fixture.Project
  Assert-Refusal $fixture @("ccc.snapshotRemote names 'https://example.invalid/owner/records.git', but this project has no remote with that name") -Absent @('synthetic-secret', 'synthetic-user')
  Assert-Equal '' (Get-FakeGhCalls) 'gh was not asked'
}

Test-Case 'a failing commit ends the snapshot before the push' {
  $fixture = New-TestProject
  $project = $fixture.Project
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '--allow-empty', '-m', 'earlier local commit')
  $hook = Join-Path (Join-Path (Join-Path $project '.git') 'hooks') 'pre-commit'
  Write-Utf8File $hook "#!/bin/sh`necho 'synthetic hook: commit refused' 1>&2`necho '' 1>&2`necho 'synthetic hook: second line' 1>&2`nexit 1`n"
  if (-not $onWindows) { & chmod +x $hook }
  Add-CoopChanges $project
  $remoteBefore = Get-RemoteHead $fixture.Remote
  $before = Get-Head $project

  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 1 $result.ExitCode ('a failed commit exits with code 1: ' + $result.Text)
  Assert-Contains $result.Text "synthetic hook: commit refused`n`nsynthetic hook: second line" 'the message of git is shown as it was written, blank line included'
  Assert-Contains $result.Text 'git commit failed' 'the script says what failed'
  Assert-Equal $before (Get-Head $project) 'no commit was created'
  Assert-Equal $remoteBefore (Get-RemoteHead $fixture.Remote) 'nothing was pushed, not even the earlier commit'
}

Test-Case 'a rejected push ends with a failure and keeps the commit' {
  $fixture = New-TestProject
  $project = $fixture.Project
  # Another clone pushes to the remote branch first.
  $other = Join-Path $fixture.Root 'other-clone'
  $null = Invoke-Git @('clone', '--quiet', '--branch', 'work', $fixture.Remote, $other)
  $null = Invoke-Git @('-C', $other, 'config', 'user.name', 'CCC Test')
  $null = Invoke-Git @('-C', $other, 'config', 'user.email', 'ccc-test@example.invalid')
  Write-Utf8File (Join-Path (Join-Path (Join-Path $other 'coop') 'operator') 'commands.md') "# Operator Commands`n`n- CMD-1 synthetic command`n"
  $null = Invoke-Git @('-C', $other, 'commit', '--quiet', '--all', '-m', 'operator edit')
  $null = Invoke-Git @('-C', $other, 'push', '--quiet', 'origin', 'work')
  $remoteHead = Get-RemoteHead $fixture.Remote
  Add-CoopChanges $project
  $before = Get-Head $project

  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 1 $result.ExitCode ('a rejected push exits with code 1: ' + $result.Text)
  Assert-Contains $result.Text 'git push failed' 'the script says what failed'
  Assert-Contains $result.Text 'git push origin work' 'the script says how to send the commit later'
  Assert-Equal $remoteHead (Get-RemoteHead $fixture.Remote) 'the remote branch is as the other clone left it'
  Assert-True ((Get-Head $project) -ne $before) 'the snapshot commit exists on the local branch'
}

Test-Case 'a run without coop changes sends a snapshot commit that stayed behind' {
  $fixture = New-TestProject
  $project = $fixture.Project
  Push-EditFromOtherClone $fixture
  Add-CoopChanges $project
  $rejected = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 1 $rejected.ExitCode ('a rejected push exits with code 1: ' + $rejected.Text)
  $stayed = Get-Head $project

  # Nothing new under coop and the remote still ahead: the push is tried
  # again and fails again, so the run does not look like a quiet one.
  $again = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 1 $again.ExitCode ('as long as the commit cannot be sent the next run exits with code 1: ' + $again.Text)
  Assert-Contains $again.Text 'git push failed' 'the script says what failed'
  Assert-NotContains $again.Text 'No coop changes to snapshot.' 'the run does not report that there is nothing to do'
  Assert-Equal $stayed (Get-Head $project) 'the run created no commit'

  # The operator takes the edit from the remote. After that the commit can go.
  $null = Invoke-Git @('-C', $project, 'pull', '--quiet', '--rebase', 'origin', 'work')
  $head = Get-Head $project
  $short = [string](@(Invoke-Git @('-C', $project, 'rev-parse', '--short', 'HEAD'))[0])
  $before = Get-TreeManifest $fixture.Root
  $dry = Invoke-Script $snapshotScript @('-ProjectRoot', $project, '-DryRun')
  Assert-Equal 0 $dry.ExitCode ('dry run exits zero: ' + $dry.Text)
  Assert-Contains $dry.Text 'Dry run. No coop changes to commit.' 'the dry run says that there is nothing to commit'
  Assert-Contains $dry.Text "are not known to be on 'origin'" 'the dry run says why it would push'
  Assert-Contains $dry.Text "Would push to: remote 'origin', branch 'work'" 'the dry run names remote and branch'
  Assert-Contains $dry.Text "  $short ccc: heartbeat snapshot" 'the dry run names the commit that stayed behind'
  Assert-Contains $dry.Text 'Nothing was staged, committed or pushed.' 'the dry run says that it changed nothing'
  Assert-Equal '' (Get-ManifestDifference $before (Get-TreeManifest $fixture.Root)) 'the dry run changed no file of the project, its .git folder or the remote'

  $sent = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $sent.ExitCode ('the run that sends the commit exits zero: ' + $sent.Text)
  Assert-Contains $sent.Text 'No coop changes to commit.' 'the run says that there is nothing to commit'
  Assert-Contains $sent.Text "Pushing to: remote 'origin', branch 'work'" 'the run names its target'
  Assert-Equal $head (Get-Head $project) 'the run created no commit'
  Assert-Equal $head (Get-RemoteHead $fixture.Remote) 'the commit that stayed behind is on the remote'

  $idle = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $idle.ExitCode ('the run after that exits zero: ' + $idle.Text)
  Assert-Contains $idle.Text 'No coop changes to snapshot.' 'nothing is left to send'
}

Test-Case 'refuses while a conflict under coop is not resolved' {
  # The way there after a rejected push: the operator pulls, and both sides
  # have changed the same coop file. "git add" would mark it as resolved.
  $fixture = New-TestProject
  $project = $fixture.Project
  $commands = Join-Path (Join-Path (Join-Path $project 'coop') 'operator') 'commands.md'
  Push-EditFromOtherClone $fixture
  [System.IO.File]::AppendAllText($commands, "- CMD-1 handled`n")
  $rejected = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 1 $rejected.ExitCode ('a rejected push exits with code 1: ' + $rejected.Text)
  try { $null = Invoke-Git @('-C', $project, 'pull', '--quiet', '--no-rebase', 'origin', 'work') } catch { }
  Assert-True (@(Invoke-Git @('-C', $project, 'ls-files', '--unmerged')).Count -gt 0) 'the pull left a conflict'
  Assert-Refusal $fixture @('conflicts under coop that are not resolved', 'UU coop/operator/commands.md', 'Resolve them and any conflicts outside coop, stage the files (git status lists them), finish the merge (git merge --continue), then run the snapshot again.')
  Assert-Refusal $fixture @('UU coop/operator/commands.md') @('-DryRun') -Absent @('Would commit')

  # Resolved and staged is not yet all that the text asks for.
  Write-Utf8File $commands "# Operator Commands`n`n- CMD-1 synthetic command, handled`n"
  $null = Invoke-Git @('-C', $project, 'add', '--', 'coop/operator/commands.md')
  $expected = @('this project has a merge in progress', 'finish the merge (git merge --continue), then run the snapshot again.')
  Assert-Refusal $fixture $expected
  Assert-Refusal $fixture $expected @('-DryRun') -Absent @('Would commit')

  # Once the operator has finished the merge as well, it can go.
  $null = Invoke-Git @('-C', $project, 'merge', '--continue')
  $sent = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $sent.ExitCode ('the run after the merge exits zero: ' + $sent.Text)
  Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote) 'the merge is on the remote'

  # A conflict without a merge in progress, where git would commit the file
  # with the conflict markers in it.
  $chat = Join-Path (Join-Path $project 'coop') 'chat.md'
  [System.IO.File]::AppendAllText($chat, "2026-12-24 09:00 agent-a: synthetic line in the stash`n")
  $null = Invoke-Git @('-C', $project, 'stash', '--quiet')
  [System.IO.File]::AppendAllText($chat, "2026-12-24 09:05 agent-a: synthetic line committed since`n")
  $between = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $between.ExitCode ('the snapshot in between exits zero: ' + $between.Text)
  try { $null = Invoke-Git @('-C', $project, 'stash', 'pop') } catch { }
  Assert-True ([System.IO.File]::ReadAllText($chat).Contains('<<<<<<<')) 'the file holds conflict markers'
  Assert-Refusal $fixture @('conflicts under coop that are not resolved', 'UU coop/chat.md', 'Resolve them and stage the files, then run the snapshot again.')
  Write-Utf8File $chat "# CCC Chat`n`n2026-12-24 09:05 agent-a: synthetic lines, resolved`n"
  $null = Invoke-Git @('-C', $project, 'add', '--', 'coop/chat.md')
  $resolved = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $resolved.ExitCode ('there is no merge to finish, so the next run exits zero: ' + $resolved.Text)
  Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote) 'the resolved file is on the remote'
}

Test-Case 'the way out of a merge works for a conflict outside coop' {
  # The texts named only "git merge --continue", which git refused: src/app.txt
  # had a conflict as well.
  $fixture = New-TestProject
  $project = $fixture.Project
  $source = Join-Path (Join-Path $project 'src') 'app.txt'
  $chat = Join-Path (Join-Path $project 'coop') 'chat.md'
  foreach ($branch in @('side', 'work')) {
    $null = Invoke-Git @('-C', $project, 'checkout', '--quiet', '-B', $branch, 'origin/work')
    Write-Utf8File $source "synthetic project source, $branch branch`n"
    [System.IO.File]::AppendAllText($chat, "2026-12-25 09:00 agent-a: synthetic line on the $branch branch`n")
    $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '--all', '-m', "edits on the $branch branch")
  }
  try { $null = Invoke-Git @('-C', $project, 'merge', '--quiet', 'side') } catch { }
  $wayOut = 'stage the files (git status lists them), finish the merge (git merge --continue), then run the snapshot again.'
  Assert-Refusal $fixture @('UU coop/chat.md', "Resolve them and any conflicts outside coop, $wayOut")

  Write-Utf8File $chat "# CCC Chat`n`n2026-12-25 09:00 agent-a: synthetic lines, resolved`n"
  $null = Invoke-Git @('-C', $project, 'add', '--', 'coop/chat.md')
  Assert-Refusal $fixture @('has a merge in progress', "Resolve its conflicts, also those outside coop, and $wayOut")
  Assert-True (@(Invoke-Git @('-C', $project, 'status', '--porcelain')) -ccontains 'UU src/app.txt') 'git status lists the file'
  Write-Utf8File $source "synthetic project source, both branches`n"
  $null = Invoke-Git @('-C', $project, 'add', '--', 'src/app.txt')
  $null = Invoke-Git @('-C', $project, 'merge', '--continue')
  $sent = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $sent.ExitCode ('the run after the merge exits zero: ' + $sent.Text)
  Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote) 'the merge is on the remote'
}

Test-Case 'refuses coop changes while a merge, a cherry-pick or a revert is not finished' {
  $fixture = New-TestProject
  $project = $fixture.Project
  $source = Join-Path (Join-Path $project 'src') 'app.txt'
  $chat = Join-Path (Join-Path $project 'coop') 'chat.md'
  $null = Invoke-Git @('-C', $project, 'checkout', '--quiet', '-b', 'side')
  Write-Utf8File $source "synthetic project source, side branch`n"
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '--all', '-m', 'source edit on the side branch')
  [System.IO.File]::AppendAllText($chat, "2026-12-24 09:00 agent-a: synthetic line on the side branch`n")
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '--all', '-m', 'chat line on the side branch')
  $null = Invoke-Git @('-C', $project, 'checkout', '--quiet', 'work')
  Write-Utf8File $source "synthetic project source, work branch`n"
  [System.IO.File]::AppendAllText($chat, "2026-12-24 09:05 agent-a: synthetic line on the work branch`n")
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '--all', '-m', 'edits on the work branch')
  $null = Invoke-Git @('-C', $project, 'push', '--quiet', 'origin', 'work')

  # A merge whose conflict lies outside coop, resolved and staged but not
  # committed. A new coop line must not end up in the merge.
  try { $null = Invoke-Git @('-C', $project, 'merge', '--quiet', 'side~1') } catch { }
  Assert-Equal 'src/app.txt' (@(Invoke-Git @('-C', $project, 'diff', '--name-only', '--diff-filter=U')) -join ',') 'the merge left a conflict outside coop only'
  Write-Utf8File $source "synthetic project source, both branches`n"
  $null = Invoke-Git @('-C', $project, 'add', '--', 'src/app.txt')
  $idle = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $idle.ExitCode ('without coop changes the run exits zero: ' + $idle.Text)
  Assert-Contains $idle.Text 'No coop changes to snapshot.' 'the run says there is nothing to do'
  [System.IO.File]::AppendAllText($chat, "2026-12-24 09:10 agent-a: synthetic line during the merge`n")
  $expected = @('this project has a merge in progress', 'git merge --continue')
  Assert-Refusal $fixture $expected
  Assert-Refusal $fixture $expected @('-DryRun') -Absent @('Would commit')
  $null = Invoke-Git @('-C', $project, 'merge', '--continue')
  $sent = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $sent.ExitCode ('the run after the merge exits zero: ' + $sent.Text)
  Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote) 'the snapshot is on the remote'

  # A cherry-pick that stops with a conflict under coop.
  try { $null = Invoke-Git @('-C', $project, 'cherry-pick', 'side') } catch { }
  Assert-Refusal $fixture @('UU coop/chat.md', 'finish the cherry-pick (git cherry-pick --continue), then run the snapshot again.')
  Write-Utf8File $chat "# CCC Chat`n`n2026-12-24 09:10 agent-a: synthetic lines, resolved`n"
  $null = Invoke-Git @('-C', $project, 'add', '--', 'coop/chat.md')
  $expected = @('this project has a cherry-pick in progress', 'git cherry-pick --continue')
  Assert-Refusal $fixture $expected
  Assert-Refusal $fixture $expected @('-DryRun') -Absent @('Would commit')
  $null = Invoke-Git @('-C', $project, 'cherry-pick', '--continue')
  $sent = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $sent.ExitCode ('the run after the cherry-pick exits zero: ' + $sent.Text)
  Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote) 'the picked commit is on the remote'

  # A revert that stops with a conflict outside coop. git would commit coop
  # now and drop the revert.
  foreach ($edit in @('first', 'second')) {
    Write-Utf8File $source "synthetic project source, $edit edit`n"
    $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '--all', '-m', "$edit source edit")
  }
  try { $null = Invoke-Git @('-C', $project, 'revert', '--no-edit', 'HEAD~1') } catch { }
  [System.IO.File]::AppendAllText($chat, "2026-12-24 09:20 agent-a: synthetic line during the revert`n")
  $expected = @('this project has a revert in progress', 'git revert --continue')
  Assert-Refusal $fixture $expected
  Assert-Refusal $fixture $expected @('-DryRun') -Absent @('Would commit')
  $null = Invoke-Git @('-C', $project, 'revert', '--abort')
  $sent = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $sent.ExitCode ('the run after the revert exits zero: ' + $sent.Text)
}

Test-Case 'refuses conflicts that leave no conflict markers as well' {
  # Of a file that one side deleted and the other changed, git keeps the
  # changed version, without markers. Of one that both sides added it keeps
  # both versions, between markers.
  $fixture = New-TestProject
  $project = $fixture.Project
  $state = Join-Path (Join-Path $project 'coop') 'RUN_STATE.md'
  $report = Join-Path (Join-Path (Join-Path $project 'coop') 'reports') 'synthetic.md'
  $null = Invoke-Git @('-C', $project, 'checkout', '--quiet', '-b', 'side')
  $null = Invoke-Git @('-C', $project, 'rm', '--quiet', '--', 'coop/RUN_STATE.md')
  Write-Utf8File $report "synthetic report, version of the side branch`n"
  $null = Invoke-Git @('-C', $project, 'add', '--', 'coop')
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'edits on the side branch')
  $null = Invoke-Git @('-C', $project, 'checkout', '--quiet', 'work')
  [System.IO.File]::AppendAllText($state, "synthetic line on the work branch`n")
  Write-Utf8File $report "synthetic report, version of the work branch`n"
  $null = Invoke-Git @('-C', $project, 'add', '--', 'coop')
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'edits on the work branch')
  try { $null = Invoke-Git @('-C', $project, 'merge', '--quiet', 'side') } catch { }
  Assert-True (-not [System.IO.File]::ReadAllText($state).Contains('<<<<<<<')) 'the changed file holds no conflict markers'
  Assert-Refusal $fixture @('UD coop/RUN_STATE.md', 'AA coop/reports/synthetic.md', 'just as they are, with any conflict markers in them')
  Assert-Refusal $fixture @('UD coop/RUN_STATE.md', 'AA coop/reports/synthetic.md') @('-DryRun') -Absent @('Would commit')
}

Test-Case 'a first push that failed is sent by the next run' {
  # A branch whose upstream is configured but was never pushed: the project
  # has no remote-tracking branch that tells what the remote holds.
  Set-FakeGhAnswer ''
  $root = New-TempRoot
  $remote = Join-Path $root 'remote.git'
  $away = Join-Path $root 'remote-away.git'
  $project = Join-Path $root 'project'
  $null = Invoke-Git @('init', '--quiet', '--bare', $remote)
  $null = Invoke-Git @('init', '--quiet', $project)
  $null = Invoke-Git @('-C', $project, 'checkout', '--quiet', '-b', 'work')
  $null = Invoke-Git @('-C', $project, 'config', 'user.name', 'CCC Test')
  $null = Invoke-Git @('-C', $project, 'config', 'user.email', 'ccc-test@example.invalid')
  $null = Invoke-Git @('-C', $project, 'remote', 'add', 'origin', $remote)
  $null = Invoke-Git @('-C', $project, 'config', 'branch.work.remote', 'origin')
  $null = Invoke-Git @('-C', $project, 'config', 'branch.work.merge', 'refs/heads/work')
  $null = Invoke-Git @('-C', $project, 'config', 'ccc.snapshotRemote', 'origin')

  # No commit yet and nothing under coop: there is nothing to send either.
  $coop = Join-Path $project 'coop'
  $null = [System.IO.Directory]::CreateDirectory($coop)
  $nothing = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $nothing.ExitCode ('the run without any commit exits zero: ' + $nothing.Text)
  Assert-Contains $nothing.Text 'No coop changes to snapshot.' 'the run says there is nothing to do'
  [System.IO.Directory]::Delete($coop)

  $install = Invoke-Script $installScript @('-ProjectRoot', $project)
  Assert-Equal 0 $install.ExitCode ('fixture install exits zero: ' + $install.Text)

  # The remote is out of reach while the first snapshot is made, and still
  # when the next run finds nothing new under coop.
  [System.IO.Directory]::Move($remote, $away)
  try {
    $failed = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
    $still = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  }
  finally {
    [System.IO.Directory]::Move($away, $remote)
  }
  Assert-Equal 1 $failed.ExitCode ('a push that cannot reach the remote exits with code 1: ' + $failed.Text)
  Assert-Contains $failed.Text 'git push failed' 'the script says what failed'
  Assert-Equal 1 $still.ExitCode ('a run that cannot ask the remote exits with code 1: ' + $still.Text)
  Assert-Contains $still.Text "Could not find out whether coop records committed earlier on 'work' are missing at ${remote}: git ls-remote failed" 'the script says what it could not find out'
  Assert-NotContains $still.Text 'No coop changes to snapshot.' 'the run does not report that there is nothing to do'
  Assert-Equal '' (Get-RemoteBranches $remote) 'the remote has no branch yet'
  $head = Get-Head $project

  $sent = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $sent.ExitCode ('the next run exits zero: ' + $sent.Text)
  Assert-Contains $sent.Text 'No coop changes to commit.' 'the run says that there is nothing to commit'
  Assert-Equal $head (Get-Head $project) 'the run created no commit'
  Assert-Equal $head (Get-RemoteHead $remote) 'the first snapshot commit is on the remote'

  $idle = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $idle.ExitCode ('the run after that exits zero: ' + $idle.Text)
  Assert-Contains $idle.Text 'No coop changes to snapshot.' 'nothing is left to send'
}

Test-Case 'a commit that stayed behind is not sent to a remote that gh reports as public' {
  $fixture = New-TestProject
  $project = $fixture.Project
  $url = Set-OriginFileUrl $fixture
  # A commit with a coop record that is on the local branch only.
  [System.IO.File]::AppendAllText((Join-Path (Join-Path $project 'coop') 'chat.md'), "2026-12-24 09:00 agent-a: synthetic chat line`n")
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'synthetic coop commit made by hand', '--', 'coop/chat.md')
  Set-FakeGhAnswer 'PUBLIC'
  Assert-Refusal $fixture @("gh reports $url as a PUBLIC repository", 'If the operator means to publish them, pass -AllowPublic')
  Assert-Refusal $fixture @("gh reports $url as a PUBLIC repository") @('-DryRun')

  Set-FakeGhAnswer 'PRIVATE'
  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('the run exits zero: ' + $result.Text)
  Assert-Contains $result.Text "$url (PRIVATE, reported by gh)" 'the run reports the visibility'
  Assert-Equal (Get-Head $project) (Get-RemoteHead $fixture.Remote) 'the commit is on the remote'
}

Test-Case 'a coop change that was staged and then taken back does not hide a commit that stayed behind' {
  # git status lists such a path, but after "git add" nothing is staged.
  $fixture = New-TestProject
  $project = $fixture.Project
  $chat = Join-Path (Join-Path $project 'coop') 'chat.md'
  $committed = [System.IO.File]::ReadAllText($chat)
  [System.IO.File]::AppendAllText($chat, "2026-12-24 09:00 agent-a: synthetic chat line`n")
  $null = Invoke-Git @('-C', $project, 'add', 'coop/chat.md')
  [System.IO.File]::WriteAllText($chat, $committed)
  $before = Get-Head $project

  $nothing = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $nothing.ExitCode ('the run exits zero: ' + $nothing.Text)
  Assert-Contains $nothing.Text 'No coop changes to snapshot.' 'with every commit on the remote there is nothing to do'
  Assert-Equal $before (Get-Head $project) 'the run created no commit'

  # The same state of the files, with one coop commit on the local branch only.
  [System.IO.File]::AppendAllText($chat, "2026-12-24 09:05 agent-a: synthetic chat line`n")
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'synthetic coop commit made by hand', '--', 'coop/chat.md')
  $committed = [System.IO.File]::ReadAllText($chat)
  [System.IO.File]::AppendAllText($chat, "2026-12-24 09:10 agent-a: synthetic chat line`n")
  $null = Invoke-Git @('-C', $project, 'add', 'coop/chat.md')
  [System.IO.File]::WriteAllText($chat, $committed)
  $head = Get-Head $project

  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('the run exits zero: ' + $result.Text)
  Assert-Contains $result.Text 'Nothing under coop was left to commit.' 'the run says that it commits nothing'
  Assert-NotContains $result.Text 'No coop changes to snapshot.' 'the run does not report that there is nothing to do'
  Assert-Equal $head (Get-Head $project) 'the run created no commit'
  Assert-Equal $head (Get-RemoteHead $fixture.Remote) 'the commit that stayed behind is on the remote'
}

Test-Case 'a run without coop changes does not send commits that leave coop alone' {
  $fixture = New-TestProject
  $project = $fixture.Project
  $null = Set-OriginFileUrl $fixture
  Write-Utf8File (Join-Path (Join-Path $project 'src') 'app.txt') "synthetic project source v2`n"
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'synthetic project commit', '--', 'src/app.txt')
  $remoteBefore = Get-RemoteHead $fixture.Remote
  Set-FakeGhAnswer 'PRIVATE'

  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('the run exits zero: ' + $result.Text)
  Assert-Contains $result.Text 'No coop changes to snapshot.' 'the run says there is nothing to do'
  Assert-Equal $remoteBefore (Get-RemoteHead $fixture.Remote) 'the project commit was not pushed'
  Assert-Equal '' (Get-FakeGhCalls) 'gh was not asked'
}

Test-Case 'a clone without a record of the branch on the remote asks the remote and does not guess' {
  $fixture = New-ShallowProject
  $project = $fixture.Project
  $null = Set-OriginFileUrl $fixture
  Set-FakeGhAnswer 'PRIVATE'
  $refs = Get-RefNames $project
  Assert-NotContains $refs 'refs/remotes/origin/work' 'the clone has no remote-tracking branch for the pushed branch'

  # Everything is on the remote.
  $before = Get-TreeManifest $fixture.Root
  $idle = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $idle.ExitCode ('the run exits zero: ' + $idle.Text)
  Assert-Contains $idle.Text 'No coop changes to snapshot.' 'the run says there is nothing to do'
  Assert-Equal '' (Get-ManifestDifference $before (Get-TreeManifest $fixture.Root)) 'the run changed no file of the project, its .git folder or the remote'

  # A project commit that leaves coop alone and was not pushed.
  Write-Utf8File (Join-Path (Join-Path $project 'src') 'app.txt') "synthetic project source v2`n"
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'synthetic project commit', '--', 'src/app.txt')
  $remoteBefore = Get-RemoteHead $fixture.Remote
  $unpushed = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $unpushed.ExitCode ('the run exits zero: ' + $unpushed.Text)
  Assert-Contains $unpushed.Text 'No coop changes to snapshot.' 'the run says there is nothing to do'
  Assert-Equal $remoteBefore (Get-RemoteHead $fixture.Remote) 'the project commit was not pushed'

  # An edit made on the remote, and nothing here that is missing there. git
  # cannot tell that before it has the commit of the edit.
  $null = Invoke-Git @('-C', $project, 'push', '--quiet', 'origin', 'work')
  Push-EditFromOtherClone $fixture
  $before = Get-TreeManifest $fixture.Root
  $dry = Invoke-Script $snapshotScript @('-ProjectRoot', $project, '-DryRun')
  Assert-Equal 0 $dry.ExitCode ('dry run exits zero: ' + $dry.Text)
  Assert-Contains $dry.Text 'Left open by this dry run' 'the dry run says that it could not tell'
  Assert-Equal '' (Get-ManifestDifference $before (Get-TreeManifest $fixture.Root)) 'the dry run changed no file of the project, its .git folder or the remote'
  $behind = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $behind.ExitCode ('a remote that is merely ahead is no failure: ' + $behind.Text)
  Assert-Contains $behind.Text 'No coop changes to snapshot.' 'the run says there is nothing to do'
  Assert-Equal $refs (Get-RefNames $project) 'the run made no branch and no remote-tracking branch'
  Assert-True (-not (Test-Path -LiteralPath (Join-Path (Join-Path $project '.git') 'FETCH_HEAD'))) 'the run left FETCH_HEAD alone'
  Assert-Equal '' (Get-FakeGhCalls) 'gh was not asked, because nothing was to be sent'
}

Test-Case 'a clone without a record of the branch on the remote still sends a commit that stayed behind' {
  $fixture = New-ShallowProject
  $project = $fixture.Project
  Push-EditFromOtherClone $fixture
  Write-Utf8File (Join-Path (Join-Path $project 'src') 'app.txt') "synthetic project source v2`n"
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'synthetic project commit', '--', 'src/app.txt')
  Add-CoopChanges $project
  $rejected = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 1 $rejected.ExitCode ('a rejected push exits with code 1: ' + $rejected.Text)

  # Nothing new under coop, and the remote is at a commit that this clone
  # does not have. That does not hide what is missing there.
  $again = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 1 $again.ExitCode ('as long as the commit cannot be sent the next run exits with code 1: ' + $again.Text)
  Assert-Contains $again.Text 'git push failed' 'the script says what failed'
  Assert-NotContains $again.Text 'No coop changes to snapshot.' 'the run does not report that there is nothing to do'

  $null = Invoke-Git @('-C', $project, 'pull', '--quiet', '--rebase', 'origin', 'work')
  $head = Get-Head $project
  $sent = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $sent.ExitCode ('the run that sends the commit exits zero: ' + $sent.Text)
  Assert-Contains $sent.Text "are not known to be on 'origin' (as of now), so the branch is pushed." 'the run says why it pushes'
  foreach ($commit in @(Invoke-Git @('-C', $project, 'log', '--max-count=2', '--format=%h %s'))) {
    Assert-Contains $sent.Text "  $commit" 'the run names each commit that travels with the push'
  }
  Assert-Equal $head (Get-Head $project) 'the run created no commit'
  Assert-Equal $head (Get-RemoteHead $fixture.Remote) 'the commit that stayed behind is on the remote'
}

Test-Case 'a run without coop changes does not put back a branch that was deleted on the remote' {
  $fixture = New-TestProject
  $project = $fixture.Project
  $null = Invoke-Git @('--git-dir', $fixture.Remote, 'branch', '--move', 'work', 'main')
  $null = Invoke-Git @('-C', $project, 'fetch', '--quiet', '--prune', 'origin')
  $expected = @("branch 'work' is not at $($fixture.Remote), which has other branches: it was deleted there, or never pushed.", "`n  git push --set-upstream origin work`n")
  Assert-Refusal $fixture $expected
  Assert-Refusal $fixture $expected @('-DryRun')
  Assert-Equal 'main' (Get-RemoteBranches $fixture.Remote) 'the branch is still gone from the remote'

  # The command publishes the branch, so a public remote is refused first.
  $url = Set-OriginFileUrl $fixture
  Set-FakeGhAnswer 'PUBLIC'
  Assert-Refusal $fixture @("gh reports $url as a PUBLIC repository") -Absent @('git push', '--set-upstream')

  # The operator puts the branch back.
  Set-FakeGhAnswer 'PRIVATE'
  $null = Invoke-Git @('-C', $project, 'push', '--quiet', '--set-upstream', 'origin', 'work')
  $idle = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $idle.ExitCode ('the run after that exits zero: ' + $idle.Text)
  Assert-Contains $idle.Text 'No coop changes to snapshot.' 'nothing is left to send'
}

Test-Case 'a run without coop changes sends a commit that one of two push URLs did not get' {
  $fixture = New-TestProject
  $project = $fixture.Project
  $mirror = Join-Path $fixture.Root 'mirror.git'
  $away = Join-Path $fixture.Root 'mirror-away.git'
  $null = Invoke-Git @('init', '--quiet', '--bare', $mirror)
  $null = Invoke-Git @('-C', $project, 'remote', 'set-url', '--add', '--push', 'origin', $fixture.Remote)
  $null = Invoke-Git @('-C', $project, 'remote', 'set-url', '--add', '--push', 'origin', $mirror)
  $null = Invoke-Git @('-C', $project, 'push', '--quiet', 'origin', 'work')
  $before = Get-Head $project

  # The second one is out of reach during a snapshot, and still when the next
  # run finds nothing new under coop. git has moved the remote-tracking branch
  # by then, because the first one has the commit.
  Add-CoopChanges $project
  [System.IO.Directory]::Move($mirror, $away)
  try {
    $partial = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
    $still = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  }
  finally {
    [System.IO.Directory]::Move($away, $mirror)
  }
  $head = Get-Head $project
  Assert-Equal 1 $partial.ExitCode ('a push that reaches one of two push URLs exits with code 1: ' + $partial.Text)
  Assert-Equal $head (Get-RemoteHead $fixture.Remote) 'the first push URL has the snapshot commit'
  Assert-Equal $before (Get-RemoteHead $mirror) 'the second push URL does not have it'
  Assert-Equal '' (@(Invoke-Git @('-C', $project, 'log', '--format=%h', 'work@{upstream}..work')) -join ',') 'the remote-tracking branch does not show that'
  Assert-Equal 1 $still.ExitCode ('a run that cannot ask a push URL exits with code 1: ' + $still.Text)
  Assert-Contains $still.Text "are missing at ${mirror}: git ls-remote failed" 'the script names the push URL that it could not ask'
  Assert-Contains $partial.Text "on the local branch 'work' but not at every push URL of 'origin'" 'the script says where the commit is missing'

  # A run with a new change lists the earlier commits without asking. It does
  # not claim more than the one record of git can tell.
  Write-Utf8File (Join-Path (Join-Path $project 'coop') 'later.md') "synthetic later note`n"
  $dry = Invoke-Script $snapshotScript @('-ProjectRoot', $project, '-DryRun')
  Assert-Contains $dry.Text "travels with the push (as of the last fetch or push, of which git keeps one record for all push URLs)." 'the dry run says how far its list goes'
  [System.IO.File]::Delete((Join-Path (Join-Path $project 'coop') 'later.md'))

  # Both are in reach again.
  $short = [string](@(Invoke-Git @('-C', $project, 'rev-parse', '--short', 'HEAD'))[0])
  $sent = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $sent.ExitCode ('the run that sends the commit exits zero: ' + $sent.Text)
  Assert-Contains $sent.Text "No coop changes to commit. Coop records committed earlier on 'work' are not known to be at every push URL of 'origin'" 'the run says why it pushes'
  Assert-Contains $sent.Text "that travel with the push (not at every push URL of 'origin' as of now):`n  $short ccc: heartbeat snapshot" 'the run names the commit that stayed behind'
  Assert-Equal $head (Get-RemoteHead $mirror) 'the second push URL has the commit now'
  $idle = Invoke-Script $snapshotScript @('-ProjectRoot', $project)
  Assert-Equal 0 $idle.ExitCode ('the run after that exits zero: ' + $idle.Text)
  Assert-Contains $idle.Text 'No coop changes to snapshot.' 'nothing is left to send'
}

Test-Case 'refuses a remote that gh reports as public' {
  $fixture = New-TestProject
  $url = Set-OriginFileUrl $fixture
  Add-CoopChanges $fixture.Project
  Set-FakeGhAnswer 'PUBLIC'
  Assert-Refusal $fixture @("gh reports $url as a PUBLIC repository", 'If the operator means to publish them, pass -AllowPublic')
  $calls = Get-FakeGhCalls
  Assert-Contains $calls 'repo view ' 'gh was asked to view a repository'
  Assert-Contains $calls $url 'gh was asked about the push URL'
  Assert-Contains $calls '--json visibility --jq .visibility' 'gh was asked for the visibility only'
  Assert-Refusal $fixture @("gh reports $url as a PUBLIC repository") @('-DryRun')
  Assert-Equal 'work' (Get-RemoteBranches $fixture.Remote) 'the remote is as it was'
}

Test-Case 'a branch without an upstream gets no push command for a public remote' {
  $fixture = New-TestProject
  $url = Set-OriginFileUrl $fixture
  $null = Invoke-Git @('-C', $fixture.Project, 'checkout', '--quiet', '-b', 'side')
  Add-CoopChanges $fixture.Project
  Set-FakeGhAnswer 'PUBLIC'
  Assert-Refusal $fixture @("gh reports $url as a PUBLIC repository", 'If the operator means to publish them, pass -AllowPublic') -Absent @('git push', '--set-upstream')
  Assert-Contains (Get-FakeGhCalls) $url 'gh was asked about the push URL'
  Assert-Refusal $fixture @("gh reports $url as a PUBLIC repository") @('-DryRun') -Absent @('git push', '--set-upstream')
  Assert-Equal 'work' (Get-RemoteBranches $fixture.Remote) 'the remote has no new branch'

  # The same when the branch has its upstream somewhere else.
  $fixture = New-TestProject
  $url = Set-OriginFileUrl $fixture
  $null = Add-OtherRemote $fixture
  $null = Invoke-Git @('-C', $fixture.Project, 'config', 'branch.work.remote', 'elsewhere')
  Set-FakeGhAnswer 'PUBLIC'
  Assert-Refusal $fixture @("gh reports $url as a PUBLIC repository") -Absent @('git push', '--set-upstream')
}

Test-Case 'the upstream refusal says what gh reports about the remote' {
  $fixture = New-TestProject
  $url = Set-OriginFileUrl $fixture
  $null = Invoke-Git @('-C', $fixture.Project, 'checkout', '--quiet', '-b', 'side')
  Add-CoopChanges $fixture.Project
  $command = "If the operator wants this branch there, this makes it the upstream, once:`n`n  git push --set-upstream origin side"
  Assert-Refusal $fixture @("That remote is:`n  $url (visibility could not be determined: gh answered: stand-in gh: cannot tell; the public check was skipped)`n$command")
  Set-FakeGhAnswer 'PRIVATE'
  Assert-Refusal $fixture @("That remote is:`n  $url (PRIVATE, reported by gh)`n$command")
  Set-FakeGhAnswer 'PUBLIC'
  Assert-Refusal $fixture @("That remote is:`n  $url (PUBLIC, allowed by -AllowPublic)`n$command") @('-AllowPublic')
  Assert-Equal 'work' (Get-RemoteBranches $fixture.Remote) 'the remote has no new branch'
}

Test-Case '-AllowPublic lets the snapshot go to a public remote' {
  $fixture = New-TestProject
  $url = Set-OriginFileUrl $fixture
  Add-CoopChanges $fixture.Project
  Set-FakeGhAnswer 'PUBLIC'
  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $fixture.Project, '-AllowPublic')
  Assert-Equal 0 $result.ExitCode ('snapshot exits zero: ' + $result.Text)
  Assert-Contains $result.Text "$url (PUBLIC, allowed by -AllowPublic)" 'the snapshot says that the remote is public'
  Assert-Equal (Get-Head $fixture.Project) (Get-RemoteHead $fixture.Remote) 'the snapshot commit is on the remote'
}

Test-Case 'a remote that gh reports as private or internal passes' {
  $fixture = New-TestProject
  $url = Set-OriginFileUrl $fixture
  Add-CoopChanges $fixture.Project
  Set-FakeGhAnswer 'INTERNAL'
  $dry = Invoke-Script $snapshotScript @('-ProjectRoot', $fixture.Project, '-DryRun')
  Assert-Equal 0 $dry.ExitCode ('dry run exits zero: ' + $dry.Text)
  Assert-Contains $dry.Text "$url (INTERNAL, reported by gh)" 'the dry run reports the visibility'
  Set-FakeGhAnswer 'PRIVATE'
  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $fixture.Project)
  Assert-Equal 0 $result.ExitCode ('snapshot exits zero: ' + $result.Text)
  Assert-Contains $result.Text "$url (PRIVATE, reported by gh)" 'the snapshot reports the visibility'
  Assert-Equal (Get-Head $fixture.Project) (Get-RemoteHead $fixture.Remote) 'the snapshot commit is on the remote'
}

Test-Case 'asks gh about every push URL of the remote' {
  $fixture = New-TestProject
  $url = Set-OriginFileUrl $fixture
  $mirror = 'https://example.invalid/owner/mirror.git'
  $null = Invoke-Git @('-C', $fixture.Project, 'remote', 'set-url', '--add', '--push', 'origin', $url)
  $null = Invoke-Git @('-C', $fixture.Project, 'remote', 'set-url', '--add', '--push', 'origin', $mirror)
  Add-CoopChanges $fixture.Project
  Set-FakeGhAnswer 'PRIVATE'
  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $fixture.Project, '-DryRun')
  Assert-Equal 0 $result.ExitCode ('dry run exits zero: ' + $result.Text)
  Assert-Contains $result.Text "$url (PRIVATE, reported by gh)" 'the dry run shows the first push URL'
  Assert-Contains $result.Text "$mirror (PRIVATE, reported by gh)" 'the dry run shows the second push URL'
  $calls = Get-FakeGhCalls
  Assert-Contains $calls $url 'gh was asked about the first push URL'
  Assert-Contains $calls $mirror 'gh was asked about the second push URL'
}

Test-Case 'says so and goes on when gh cannot tell the visibility' {
  $fixture = New-TestProject
  $url = Set-OriginFileUrl $fixture
  Add-CoopChanges $fixture.Project
  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $fixture.Project)
  Assert-Equal 0 $result.ExitCode ('snapshot exits zero: ' + $result.Text)
  Assert-Contains $result.Text "$url (visibility could not be determined: gh answered: stand-in gh: cannot tell; the public check was skipped)" 'the snapshot says that the check was skipped and why'
  Assert-Equal (Get-Head $fixture.Project) (Get-RemoteHead $fixture.Remote) 'the snapshot commit is on the remote'
}

Test-Case 'says so and goes on when gh fails without a word' {
  $fixture = New-TestProject
  $url = Set-OriginFileUrl $fixture
  Add-CoopChanges $fixture.Project
  Set-FakeGhAnswer '' -Silent
  $dry = Invoke-Script $snapshotScript @('-ProjectRoot', $fixture.Project, '-DryRun')
  Assert-Equal 0 $dry.ExitCode ('dry run exits zero: ' + $dry.Text)
  Assert-Contains $dry.Text "$url (visibility could not be determined: gh ended with exit code 1 and said nothing; the public check was skipped)" 'the dry run says that gh gave no answer'
  Assert-Contains (Get-FakeGhCalls) $url 'gh was asked about the push URL'
  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $fixture.Project)
  Assert-Equal 0 $result.ExitCode ('snapshot exits zero: ' + $result.Text)
  Assert-Contains $result.Text 'gh ended with exit code 1 and said nothing; the public check was skipped' 'the snapshot says that gh gave no answer'
  Assert-Equal (Get-Head $fixture.Project) (Get-RemoteHead $fixture.Remote) 'the snapshot commit is on the remote'
}

Test-Case 'says so and goes on when gh answers something unexpected' {
  $fixture = New-TestProject
  $null = Set-OriginFileUrl $fixture
  Add-CoopChanges $fixture.Project
  Set-FakeGhAnswer 'maybe'
  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $fixture.Project, '-DryRun')
  Assert-Equal 0 $result.ExitCode ('dry run exits zero: ' + $result.Text)
  Assert-Contains $result.Text 'visibility could not be determined: gh answered: maybe; the public check was skipped' 'an unknown answer is not taken for a visibility'
}

Test-Case 'says so and goes on when gh is not installed' {
  $fixture = New-TestProject
  $null = Set-OriginFileUrl $fixture
  Add-CoopChanges $fixture.Project
  $pathWithoutGh = Get-PathWithoutGh
  if (-not $pathWithoutGh) {
    Write-Host '       not checked here: gh sits in the same folder as git'
    return
  }
  $pathBefore = $env:PATH
  $env:PATH = $pathWithoutGh
  try {
    $result = Invoke-Script $snapshotScript @('-ProjectRoot', $fixture.Project, '-DryRun')
  }
  finally {
    $env:PATH = $pathBefore
  }
  Assert-Equal 0 $result.ExitCode ('dry run exits zero: ' + $result.Text)
  Assert-Contains $result.Text 'visibility could not be determined: the gh tool is not installed; the public check was skipped' 'the dry run says that gh is missing'
  Assert-Equal '' (Get-FakeGhCalls) 'the stand-in gh was out of reach as well'
}

Test-Case 'does not ask gh about a remote that is a local path' {
  $fixture = New-TestProject
  Add-CoopChanges $fixture.Project
  Set-FakeGhAnswer 'PUBLIC'
  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $fixture.Project, '-DryRun')
  Assert-Equal 0 $result.ExitCode ('dry run exits zero: ' + $result.Text)
  Assert-Contains $result.Text 'visibility could not be determined: gh cannot look up this kind of address; the public check was skipped' 'the dry run says that the check was skipped'
  Assert-Equal '' (Get-FakeGhCalls) 'gh was not asked'
}

Test-Case 'does not ask gh when there is nothing to snapshot' {
  $fixture = New-TestProject
  $null = Set-OriginFileUrl $fixture
  Set-FakeGhAnswer 'PUBLIC'
  $result = Invoke-Script $snapshotScript @('-ProjectRoot', $fixture.Project)
  Assert-Equal 0 $result.ExitCode ('snapshot exits zero: ' + $result.Text)
  Assert-Contains $result.Text 'No coop changes to snapshot.' 'the snapshot says there is nothing to do'
  Assert-Equal '' (Get-FakeGhCalls) 'gh was not asked'
}

Complete-Tests
