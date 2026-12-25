# Shared helpers for the PowerShell regression tests.
#
# Dot-source this file from a test_*.ps1 file and finish that file with
# Complete-Tests. Run the tests through run_tests.ps1, or one file at a time
# with "powershell -File" / "pwsh -File".
#
# Keep this file and the tests ASCII-only: Windows PowerShell 5.1 reads a
# script without a byte-order mark in the ANSI code page.

$ErrorActionPreference = 'Stop'

$script:repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$script:shellPath = (Get-Process -Id $PID).Path
$script:onWindows = ($env:OS -eq 'Windows_NT')
$script:assertCount = 0
$script:caseCount = 0
$script:failedCases = @()
$script:tempRoots = @()
$script:savedEnvironment = @{}

function Assert-True {
  param([bool]$Condition, [string]$Message)
  if (-not $Condition) { throw "ASSERT_TRUE_FAILED: $Message" }
  $script:assertCount++
}

function Assert-Equal {
  param($Expected, $Actual, [string]$Message)
  if ($Expected -ne $Actual) { throw "ASSERT_EQUAL_FAILED: $Message expected=[$Expected] actual=[$Actual]" }
  $script:assertCount++
}

function Assert-Contains {
  param([string]$Text, [string]$Needle, [string]$Message)
  if (-not $Text.Contains($Needle)) { throw "ASSERT_CONTAINS_FAILED: $Message needle=[$Needle] text=[$Text]" }
  $script:assertCount++
}

function Assert-NotContains {
  param([string]$Text, [string]$Needle, [string]$Message)
  if ($Text.Contains($Needle)) { throw "ASSERT_NOT_CONTAINS_FAILED: $Message needle=[$Needle] text=[$Text]" }
  $script:assertCount++
}

# Runs one named case. A failed assertion fails the case, not the whole file.
function Test-Case {
  param([string]$Name, [scriptblock]$Body)
  $script:caseCount++
  try {
    & $Body
    Write-Host "ok   - $Name"
  }
  catch {
    $script:failedCases += $Name
    Write-Host "FAIL - $Name"
    Write-Host ("       " + $_.Exception.Message)
  }
}

# Removes the temporary folders and ends the test file with its exit code.
function Complete-Tests {
  foreach ($name in $script:savedEnvironment.Keys) {
    [Environment]::SetEnvironmentVariable($name, $script:savedEnvironment[$name])
  }
  foreach ($path in $script:tempRoots) {
    if (Test-Path -LiteralPath $path) {
      Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
    }
    # A file whose name is not UTF-8 is out of reach for PowerShell. Windows
    # has no such names.
    if (-not $script:onWindows -and (Test-Path -LiteralPath $path)) {
      & rm -rf -- $path
    }
  }
  if ($script:failedCases.Count -gt 0) {
    Write-Host ("FAILED {0} of {1} case(s): {2}" -f $script:failedCases.Count, $script:caseCount, ($script:failedCases -join '; '))
    exit 1
  }
  Write-Host ("PASS cases={0} assertions={1}" -f $script:caseCount, $script:assertCount)
  exit 0
}

function New-TempRoot {
  $path = Join-Path ([System.IO.Path]::GetTempPath()) ('ccc-tests-' + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $path -Force | Out-Null
  $script:tempRoots += $path
  return $path
}

# Writes UTF-8 without a byte-order mark. $Path must be absolute.
function Write-Utf8File {
  param([string]$Path, [string]$Text)
  $parent = Split-Path -Parent $Path
  if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
  }
  [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-FileSha256 {
  param([string]$Path)
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return 'absent' }
  return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

# One "relative/path|sha256" line per file under $Root, as a single string.
function Get-TreeManifest {
  param([string]$Root)
  $rootPath = (Resolve-Path -LiteralPath $Root).Path
  $rows = @()
  foreach ($file in (Get-ChildItem -LiteralPath $rootPath -Recurse -File -Force)) {
    $relative = $file.FullName.Substring($rootPath.Length).TrimStart('\', '/').Replace('\', '/')
    $rows += ($relative + '|' + (Get-FileSha256 $file.FullName))
  }
  return (@($rows | Sort-Object) -join "`n")
}

# The rows that two tree manifests do not share, as a single string. Empty
# when the trees are identical.
function Get-ManifestDifference {
  param([string]$Before, [string]$After)
  $old = @($Before -split "`n")
  $new = @($After -split "`n")
  $rows = @($old | Where-Object { $new -notcontains $_ } | ForEach-Object { 'before: ' + $_ })
  $rows += @($new | Where-Object { $old -notcontains $_ } | ForEach-Object { 'after: ' + $_ })
  return ($rows -join "`n")
}

# Runs a script the way an operator does: in a new PowerShell process with
# -File. Returns the exit code and stdout plus stderr as one text.
function Invoke-Script {
  param([string]$ScriptPath, [string[]]$Arguments = @())
  # Windows PowerShell turns redirected stderr of a child process into
  # terminating errors under "Stop".
  $ErrorActionPreference = 'Continue'
  $output = @(& $script:shellPath -NoLogo -NoProfile -File $ScriptPath @Arguments 2>&1)
  $code = $LASTEXITCODE
  $text = (@($output | ForEach-Object { [string]$_ }) -join "`n")
  return New-Object PSObject -Property @{ ExitCode = $code; Text = $text }
}

# Sets an environment variable for this process and its children. The old
# value comes back in Complete-Tests.
function Set-TestEnvironment {
  param([string]$Name, [string]$Value)
  if (-not $script:savedEnvironment.ContainsKey($Name)) {
    $script:savedEnvironment[$Name] = [Environment]::GetEnvironmentVariable($Name)
  }
  [Environment]::SetEnvironmentVariable($Name, $Value)
}

# Points git at an empty configuration and allows local transports only, so
# the throwaway repositories ignore the developer's settings (signing, hooks,
# URL rewrites) and can never reach the network or open an editor.
function Use-IsolatedGit {
  $configFile = Join-Path (New-TempRoot) 'gitconfig'
  [System.IO.File]::WriteAllText($configFile, '')
  Set-TestEnvironment 'GIT_CONFIG_GLOBAL' $configFile
  Set-TestEnvironment 'GIT_CONFIG_NOSYSTEM' '1'
  Set-TestEnvironment 'GIT_CONFIG_COUNT' '0'
  Set-TestEnvironment 'GIT_ALLOW_PROTOCOL' 'file'
  Set-TestEnvironment 'GIT_TERMINAL_PROMPT' '0'
  Set-TestEnvironment 'GIT_EDITOR' ':'
}

# Runs git for test setup and inspection. Throws when git fails and returns
# the stdout lines.
function Invoke-Git {
  param([string[]]$Arguments)
  $ErrorActionPreference = 'Continue'
  $output = @(& git @Arguments 2>&1)
  if ($LASTEXITCODE -ne 0) {
    throw ('TEST_GIT_FAILED: git ' + ($Arguments -join ' ') + "`n" + (@($output | ForEach-Object { [string]$_ }) -join "`n"))
  }
  return @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | ForEach-Object { [string]$_ })
}

# Puts a stand-in for the GitHub CLI first on PATH, so that no test asks the
# real gh, or the network, about a repository. The stand-in appends its
# arguments to the file named by CCC_TEST_GH_LOG and prints the text in
# CCC_TEST_GH_ANSWER. With no answer set it fails, like a gh that cannot tell,
# and with CCC_TEST_GH_SILENT set it fails without printing anything.
function Use-FakeGh {
  $bin = New-TempRoot
  $shell = @(
    '#!/bin/sh',
    'printf ''%s\n'' "$*" >> "$CCC_TEST_GH_LOG"',
    'if [ -n "$CCC_TEST_GH_ANSWER" ]; then',
    '  printf ''%s\n'' "$CCC_TEST_GH_ANSWER"',
    '  exit 0',
    'fi',
    'if [ -n "$CCC_TEST_GH_SILENT" ]; then',
    '  exit 1',
    'fi',
    'echo "stand-in gh: cannot tell" 1>&2',
    'exit 1',
    ''
  )
  $batch = @(
    '@echo off',
    '>>"%CCC_TEST_GH_LOG%" echo %*',
    'if not "%CCC_TEST_GH_ANSWER%"=="" (',
    '  echo %CCC_TEST_GH_ANSWER%',
    '  exit /b 0',
    ')',
    'if not "%CCC_TEST_GH_SILENT%"=="" exit /b 1',
    '1>&2 echo stand-in gh: cannot tell',
    'exit /b 1',
    ''
  )
  if ($script:onWindows) {
    Write-Utf8File (Join-Path $bin 'gh.cmd') ($batch -join "`r`n")
  }
  else {
    Write-Utf8File (Join-Path $bin 'gh') ($shell -join "`n")
    & chmod +x (Join-Path $bin 'gh')
  }
  Set-TestEnvironment 'PATH' ($bin + [System.IO.Path]::PathSeparator + $env:PATH)
  Set-TestEnvironment 'CCC_TEST_GH_LOG' (Join-Path $bin 'gh-calls.log')
  Set-FakeGhAnswer ''
}

# Sets what the stand-in gh answers from now on and forgets its earlier calls.
# An empty answer makes it fail, with -Silent without a word.
function Set-FakeGhAnswer {
  param([string]$Answer, [switch]$Silent)
  Set-TestEnvironment 'CCC_TEST_GH_ANSWER' $Answer
  $quiet = ''
  if ($Silent) { $quiet = '1' }
  Set-TestEnvironment 'CCC_TEST_GH_SILENT' $quiet
  if (Test-Path -LiteralPath $env:CCC_TEST_GH_LOG) {
    Remove-Item -LiteralPath $env:CCC_TEST_GH_LOG -Force
  }
}

# The argument lines the stand-in gh has received since the last answer was
# set, as one text.
function Get-FakeGhCalls {
  if (-not (Test-Path -LiteralPath $env:CCC_TEST_GH_LOG)) { return '' }
  return [System.IO.File]::ReadAllText($env:CCC_TEST_GH_LOG, (New-Object System.Text.UTF8Encoding($false)))
}

# A PATH that offers git and nothing else, or an empty string when gh cannot
# be hidden that way on this machine.
function Get-PathWithoutGh {
  $git = @(Get-Command git -CommandType Application)[0].Path
  if ($script:onWindows) {
    $folder = Split-Path -Parent $git
    foreach ($name in @('gh.exe', 'gh.cmd', 'gh.bat')) {
      if (Test-Path -LiteralPath (Join-Path $folder $name)) { return '' }
    }
    return $folder
  }
  $bin = New-TempRoot
  $null = New-Item -ItemType SymbolicLink -Path (Join-Path $bin 'git') -Target $git
  return $bin
}
