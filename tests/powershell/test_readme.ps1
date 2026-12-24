# Regression tests for the commands that README.md tells an operator to run.

. (Join-Path $PSScriptRoot 'helpers.ps1')

Use-IsolatedGit
Use-FakeGh

$readme = [System.IO.File]::ReadAllText((Join-Path $repoRoot 'README.md'), (New-Object System.Text.UTF8Encoding($false)))

# The "powershell -ExecutionPolicy Bypass -File <script> <arguments>" lines of
# the README, in order, with the script path and the arguments as written.
function Get-ReadmeCommands {
  $commands = @()
  foreach ($line in ($readme -split "`r?`n")) {
    if ($line -match '^powershell -ExecutionPolicy Bypass -File (\S+)(.*)$') {
      $commands += New-Object PSObject -Property @{
        Line = $line
        Script = $Matches[1]
        Arguments = @($Matches[2] -split ' +' | Where-Object { $_ })
      }
    }
  }
  return $commands
}

Test-Case 'the README holds no path of one particular machine' {
  $lines = @($readme -split "`r?`n" | Where-Object { $_ -match '[A-Za-z]:\\' -or $_ -match '\\Users\\' })
  Assert-Equal '' ($lines -join "`n") 'no line names a drive or a user folder'
}

Test-Case 'the README runs every script by a path relative to the clone' {
  $commands = @(Get-ReadmeCommands)
  foreach ($command in $commands) {
    Assert-True ($command.Script.StartsWith('.\scripts\')) ('the script path is relative to the clone: ' + $command.Line)
    Assert-True (Test-Path -LiteralPath (Join-Path $repoRoot $command.Script.Substring(2)) -PathType Leaf) ('the script exists: ' + $command.Line)
  }
  $documented = @($commands | ForEach-Object { $_.Script.Substring('.\scripts\'.Length) } | Sort-Object -Unique) -join ','
  $present = @(Get-ChildItem -LiteralPath (Join-Path $repoRoot 'scripts') -Filter '*.ps1' -File | ForEach-Object { $_.Name } | Sort-Object) -join ','
  Assert-Equal $present $documented 'every script under scripts has a command in the README'
}

Test-Case 'the README commands work as written from a clone' {
  # A copy of this clone next to a project folder named as in the README.
  # The project is a git repository on branch "work" with one commit pushed
  # to a local bare repository.
  $root = New-TempRoot
  $clone = Join-Path $root 'ccc-protocol'
  $project = Join-Path $root 'my-project'
  $remote = Join-Path $root 'remote.git'
  New-Item -ItemType Directory -Path $clone | Out-Null
  foreach ($folder in @('scripts', 'templates')) {
    Copy-Item -LiteralPath (Join-Path $repoRoot $folder) -Destination $clone -Recurse
  }
  $null = Invoke-Git @('init', '--quiet', '--bare', $remote)
  $null = Invoke-Git @('init', '--quiet', $project)
  $null = Invoke-Git @('-C', $project, 'checkout', '--quiet', '-b', 'work')
  $null = Invoke-Git @('-C', $project, 'config', 'user.name', 'CCC Test')
  $null = Invoke-Git @('-C', $project, 'config', 'user.email', 'ccc-test@example.invalid')
  Write-Utf8File (Join-Path (Join-Path $project 'src') 'app.txt') "synthetic project source`n"
  $null = Invoke-Git @('-C', $project, 'add', '--all')
  $null = Invoke-Git @('-C', $project, 'commit', '--quiet', '-m', 'base')
  $null = Invoke-Git @('-C', $project, 'remote', 'add', 'origin', $remote)
  $null = Invoke-Git @('-C', $project, 'push', '--quiet', '--set-upstream', 'origin', 'work')

  # The one command of the README that needs a name filled in.
  Assert-True ($readme.Contains('git config ccc.snapshotRemote <remote-name>')) 'the README tells how to name the remote for snapshots'
  $null = Invoke-Git @('-C', $project, 'config', 'ccc.snapshotRemote', 'origin')

  $ran = @()
  Push-Location -LiteralPath $clone
  try {
    foreach ($command in @(Get-ReadmeCommands)) {
      $result = Invoke-Script $command.Script $command.Arguments
      Assert-Equal 0 $result.ExitCode ($command.Line + ' exits zero: ' + $result.Text)
      $ran += $command.Line
    }
  }
  finally {
    Pop-Location
  }

  Assert-True ($ran.Count -ge 4) ('install, status, snapshot preview and snapshot ran: ' + ($ran -join ' | '))
  Assert-True (Test-Path -LiteralPath (Join-Path (Join-Path $project 'coop') 'PROTOCOL.md') -PathType Leaf) 'the install command put coop into the project'
  $remoteFiles = @(Invoke-Git @('--git-dir', $remote, 'ls-tree', '-r', '--name-only', 'refs/heads/work')) -join ','
  Assert-Contains $remoteFiles 'coop/PROTOCOL.md' 'the snapshot command pushed coop to the named remote'
  Assert-Contains $remoteFiles 'coop/chat.md' 'the snapshot command pushed coop to the named remote'
}

Complete-Tests
