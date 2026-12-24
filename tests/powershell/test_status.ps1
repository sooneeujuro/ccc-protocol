# Regression tests for scripts/ccc_status.ps1.

. (Join-Path $PSScriptRoot 'helpers.ps1')

$installScript = Join-Path $repoRoot 'scripts\install-ccc.ps1'
$statusScript = Join-Path $repoRoot 'scripts\ccc_status.ps1'

# Korean words, built from code points so that this file stays ASCII.
$wordOne = -join [char[]](0xD55C, 0xAE00)
$wordTwo = -join [char[]](0xC0C1, 0xD0DC)
$wordThree = -join [char[]](0xC810, 0xAC80)

# Runs the status script inside this process and returns what it reads from
# the coop files, one string per line. The headings, which the script writes
# to the host, are left out.
#
# PowerShell 6 and later read a file without a byte-order mark as UTF-8
# unless told otherwise, so a missing -Encoding would go unnoticed there. For
# the length of the call Get-Content therefore gets a legacy single-byte code
# page as its default, which is what Windows PowerShell uses on its own.
# Under Windows PowerShell nothing is changed.
function Get-StatusLines {
  param([string]$Project)
  $legacy = ($PSVersionTable.PSVersion.Major -ge 6)
  if ($legacy) {
    $PSDefaultParameterValues['Get-Content:Encoding'] = [System.Text.Encoding]::GetEncoding(28591)
  }
  try {
    return @(& $statusScript -ProjectRoot $Project 6>$null | ForEach-Object { [string]$_ })
  }
  finally {
    if ($legacy) { $PSDefaultParameterValues.Remove('Get-Content:Encoding') }
  }
}

Test-Case 'status shows UTF-8 text of the coop files as it was written' {
  $project = New-TempRoot
  $install = Invoke-Script $installScript @('-ProjectRoot', $project)
  Assert-Equal 0 $install.ExitCode ('fixture install exits zero: ' + $install.Text)
  $coop = Join-Path $project 'coop'
  Write-Utf8File (Join-Path $coop 'RUN_STATE.md') "# RUN_STATE`n`nProject: $wordOne synthetic`n"
  Write-Utf8File (Join-Path $coop 'STATUS_codex.md') "# Status`n`nNow: $wordTwo synthetic`n"
  Write-Utf8File (Join-Path $coop 'chat.md') "# CCC Chat`n`n2026-12-24 09:00 agent-a: $wordThree synthetic`n"

  $text = (Get-StatusLines $project) -join "`n"
  Assert-Contains $text "Project: $wordOne synthetic" 'the head of RUN_STATE.md is shown as written'
  Assert-Contains $text "Now: $wordTwo synthetic" 'the head of a status file is shown as written'
  Assert-Contains $text "2026-12-24 09:00 agent-a: $wordThree synthetic" 'the tail of chat.md is shown as written'
}

Test-Case 'status reads a project folder with square brackets in its name' {
  $parent = New-TempRoot
  $plain = Join-Path $parent 'project'
  $null = [System.IO.Directory]::CreateDirectory($plain)
  $install = Invoke-Script $installScript @('-ProjectRoot', $plain)
  Assert-Equal 0 $install.ExitCode ('fixture install exits zero: ' + $install.Text)
  Write-Utf8File (Join-Path (Join-Path $plain 'coop') 'RUN_STATE.md') "# RUN_STATE`n`nProject: synthetic bracket project`n"
  Write-Utf8File (Join-Path (Join-Path $plain 'coop') 'chat.md') "# CCC Chat`n`n2026-12-24 09:00 agent-a: synthetic chat line`n"
  Write-Utf8File (Join-Path (Join-Path (Join-Path $plain 'coop') 'inbox_codex') '001_task.md') "synthetic task`n"
  Write-Utf8File (Join-Path (Join-Path $plain 'coop') 'STOP.md') "synthetic stop`n"
  $project = Join-Path $parent 'project [v2]'
  [System.IO.Directory]::Move($plain, $project)

  $result = Invoke-Script $statusScript @('-ProjectRoot', $project)
  Assert-Equal 0 $result.ExitCode ('status exits zero: ' + $result.Text)
  Assert-Contains $result.Text 'STOP: True' 'the stop file is seen'
  Assert-Contains $result.Text 'Project: synthetic bracket project' 'the head of RUN_STATE.md is shown'
  Assert-Contains $result.Text '2026-12-24 09:00 agent-a: synthetic chat line' 'the tail of chat.md is shown'
  # The inbox files come out as a table whose rows depend on the width of
  # the console, so they are read inside this process, as objects.
  Assert-Contains ((Get-StatusLines $project) -join "`n") '001_task.md' 'the inbox file is listed'

  Push-Location -LiteralPath $parent
  try {
    $relative = Invoke-Script $statusScript @('-ProjectRoot', 'project [v2]')
  }
  finally {
    Pop-Location
  }
  Assert-Equal 0 $relative.ExitCode ('status exits zero for a relative path: ' + $relative.Text)
  Assert-Contains $relative.Text 'Project: synthetic bracket project' 'the head of RUN_STATE.md is shown for a relative path'
}

Complete-Tests
