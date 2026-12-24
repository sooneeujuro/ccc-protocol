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
  Write-Utf8File (Join-Path $coop 'STATUS_codex.md') "# STATUS codex`n`nNow: $wordTwo synthetic`n"
  Write-Utf8File (Join-Path $coop 'chat.md') "# CCC Chat`n`n2026-12-24 09:00 agent-a: $wordThree synthetic`n"

  $text = (Get-StatusLines $project) -join "`n"
  Assert-Contains $text "Project: $wordOne synthetic" 'the head of RUN_STATE.md is shown as written'
  Assert-Contains $text "Now: $wordTwo synthetic" 'the head of a status file is shown as written'
  Assert-Contains $text "2026-12-24 09:00 agent-a: $wordThree synthetic" 'the tail of chat.md is shown as written'
}

Complete-Tests
