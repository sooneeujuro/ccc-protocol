# Regression tests for scripts/install-ccc.ps1.

. (Join-Path $PSScriptRoot 'helpers.ps1')

$installScript = Join-Path $repoRoot 'scripts\install-ccc.ps1'
$templateRoot = Join-Path $repoRoot 'templates\coop'

# Non-ASCII record text, built from code points so this file stays ASCII.
$korean = -join [char[]](0xD55C, 0xAE00, 0x20, 0xAE30, 0xB85D)

function New-EmptyProject {
  $project = Join-Path (New-TempRoot) 'project'
  New-Item -ItemType Directory -Path $project -Force | Out-Null
  return $project
}

# A project with an installed coop folder that already holds run records.
function New-ProjectWithRecords {
  $project = New-EmptyProject
  $install = Invoke-Script $installScript @('-ProjectRoot', $project)
  Assert-Equal 0 $install.ExitCode ('fixture install exits zero: ' + $install.Text)
  $coop = Join-Path $project 'coop'
  Write-Utf8File (Join-Path $coop 'chat.md') "# CCC Chat`n`n2026-12-24 09:00 agent-a: synthetic chat record $korean`n"
  Write-Utf8File (Join-Path $coop 'RUN_STATE.md') "# RUN_STATE`n`nStatus: active`nProject: synthetic-project`n"
  Write-Utf8File (Join-Path (Join-Path $coop 'operator') 'commands.md') "# Operator Commands`n`n## Pending`n`n- CMD-1 synthetic command`n"
  Write-Utf8File (Join-Path (Join-Path $coop 'reports') '001_report.md') "VERDICT: ok`nsynthetic report`n"
  return $project
}

Test-Case 'fresh install copies the whole template' {
  $project = New-EmptyProject
  $result = Invoke-Script $installScript @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('install exits zero: ' + $result.Text)
  Assert-Contains $result.Text 'Installed CCC coop template' 'install reports what it did'
  Assert-Equal (Get-TreeManifest $templateRoot) (Get-TreeManifest (Join-Path $project 'coop')) 'coop equals the template'
}

Test-Case 'existing coop is left alone without -Force' {
  $project = New-ProjectWithRecords
  $coop = Join-Path $project 'coop'
  Remove-Item -LiteralPath (Join-Path $coop 'PROTOCOL.md') -Force
  $before = Get-TreeManifest $coop
  $result = Invoke-Script $installScript @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('second install exits zero: ' + $result.Text)
  Assert-Contains $result.Text 'coop already exists' 'second install says coop exists'
  Assert-Contains $result.Text '-Force' 'second install names the switch'
  Assert-Equal $before (Get-TreeManifest $coop) 'nothing changes without -Force'
}

Test-Case '-Force keeps every existing record' {
  $project = New-ProjectWithRecords
  $coop = Join-Path $project 'coop'
  $before = Get-TreeManifest $coop
  $result = Invoke-Script $installScript @('-ProjectRoot', $project, '-Force')
  Assert-Equal 0 $result.ExitCode ('-Force install exits zero: ' + $result.Text)
  Assert-Equal $before (Get-TreeManifest $coop) 'records are byte-identical after -Force'
  $entries = @(Get-ChildItem -LiteralPath $project -Force | ForEach-Object { $_.Name })
  Assert-Equal 'coop' ($entries -join ',') 'project holds only the coop folder'
}

Test-Case '-Force adds only the template files that are missing' {
  $project = New-ProjectWithRecords
  $coop = Join-Path $project 'coop'
  $protocol = Join-Path $coop 'PROTOCOL.md'
  $scratchKeep = Join-Path (Join-Path $coop 'scratch') '.gitkeep'
  Remove-Item -LiteralPath $protocol -Force
  Remove-Item -LiteralPath $scratchKeep -Force
  $before = Get-TreeManifest $coop
  $result = Invoke-Script $installScript @('-ProjectRoot', $project, '-Force')
  Assert-Equal 0 $result.ExitCode ('-Force install exits zero: ' + $result.Text)
  Assert-Equal (Get-FileSha256 (Join-Path $templateRoot 'PROTOCOL.md')) (Get-FileSha256 $protocol) 'missing protocol file restored from the template'
  Assert-Equal (Get-FileSha256 (Join-Path (Join-Path $templateRoot 'scratch') '.gitkeep')) (Get-FileSha256 $scratchKeep) 'missing scratch marker restored from the template'
  Remove-Item -LiteralPath $protocol -Force
  Remove-Item -LiteralPath $scratchKeep -Force
  Assert-Equal $before (Get-TreeManifest $coop) 'every other file is byte-identical after -Force'
  Assert-Contains $result.Text 'added 2 missing template file(s), kept 8 existing file(s) unchanged' '-Force reports the merge'
}

Test-Case '-Force on a project without coop installs the template' {
  $project = New-EmptyProject
  $result = Invoke-Script $installScript @('-ProjectRoot', $project, '-Force')
  Assert-Equal 0 $result.ExitCode ('-Force install exits zero: ' + $result.Text)
  Assert-Equal (Get-TreeManifest $templateRoot) (Get-TreeManifest (Join-Path $project 'coop')) 'coop equals the template'
}

Test-Case 'installs into a project folder with square brackets in its name' {
  $parent = New-TempRoot
  $project = Join-Path $parent 'project [v2]'
  $null = [System.IO.Directory]::CreateDirectory($project)
  $coop = Join-Path $project 'coop'

  $result = Invoke-Script $installScript @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('install exits zero: ' + $result.Text)
  Assert-Equal (Get-TreeManifest $templateRoot) (Get-TreeManifest $coop) 'coop equals the template'

  # The same folder named by a relative path, with records in it.
  Write-Utf8File (Join-Path $coop 'chat.md') "# CCC Chat`n`n2026-12-24 09:00 agent-a: synthetic chat record`n"
  Remove-Item -LiteralPath (Join-Path $coop 'PROTOCOL.md') -Force
  $before = Get-TreeManifest $coop
  Push-Location -LiteralPath $parent
  try {
    $again = Invoke-Script $installScript @('-ProjectRoot', 'project [v2]')
    $merge = Invoke-Script $installScript @('-ProjectRoot', 'project [v2]', '-Force')
  }
  finally {
    Pop-Location
  }
  Assert-Equal 0 $again.ExitCode ('second install exits zero: ' + $again.Text)
  Assert-Contains $again.Text 'coop already exists' 'second install says coop exists'
  Assert-Equal 0 $merge.ExitCode ('-Force install exits zero: ' + $merge.Text)
  Assert-Contains $merge.Text 'added 1 missing template file(s), kept 9 existing file(s) unchanged' '-Force reports the merge'
  Assert-Equal (Get-FileSha256 (Join-Path $templateRoot 'PROTOCOL.md')) (Get-FileSha256 (Join-Path $coop 'PROTOCOL.md')) 'the missing protocol file is restored'
  Remove-Item -LiteralPath (Join-Path $coop 'PROTOCOL.md') -Force
  Assert-Equal $before (Get-TreeManifest $coop) 'every other file is byte-identical after -Force'
}

Test-Case 'installs from a clone whose folder has square brackets in its name' {
  $root = New-TempRoot
  $clone = Join-Path $root 'ccc-protocol [fork]'
  $project = Join-Path $root 'project'
  $null = [System.IO.Directory]::CreateDirectory($clone)
  $null = [System.IO.Directory]::CreateDirectory($project)
  foreach ($folder in @('scripts', 'templates')) {
    Copy-Item -LiteralPath (Join-Path $repoRoot $folder) -Destination $clone -Recurse
  }
  $result = Invoke-Script (Join-Path (Join-Path $clone 'scripts') 'install-ccc.ps1') @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('install exits zero: ' + $result.Text)
  Assert-Equal (Get-TreeManifest $templateRoot) (Get-TreeManifest (Join-Path $project 'coop')) 'coop equals the template'
}

Complete-Tests
