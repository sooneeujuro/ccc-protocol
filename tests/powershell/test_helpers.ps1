# Regression tests for helpers.ps1 itself.

. (Join-Path $PSScriptRoot 'helpers.ps1')

Test-Case 'a finished test file leaves no temporary folder behind' {
  if ($onWindows) {
    Write-Host '       not checked here: Windows has no file names that are not Unicode'
    return
  }
  # A test file that makes a file whose name is not UTF-8, as one of the
  # snapshot tests does. PowerShell cannot delete such a file.
  $temp = New-TempRoot
  $file = Join-Path (New-TempRoot) 'finished.ps1'
  $lines = @(
    (". '{0}'" -f (Join-Path $PSScriptRoot 'helpers.ps1').Replace("'", "''")),
    '$root = New-TempRoot',
    '& sh -c ''printf "synthetic\n" > "$1/$(printf "bad\377name.md")"'' sh $root',
    'Assert-Equal 1 @([System.IO.Directory]::GetFileSystemEntries($root)).Count ''the file was written''',
    'Complete-Tests'
  )
  Write-Utf8File $file (($lines -join "`n") + "`n")
  Set-TestEnvironment 'TMPDIR' $temp
  $result = Invoke-Script $file
  Assert-Equal 0 $result.ExitCode ('the test file exits zero: ' + $result.Text)
  Assert-Equal 'PASS cases=0 assertions=1' $result.Text 'the test file ran to its end'
  Assert-Equal '' (@([System.IO.Directory]::GetFileSystemEntries($temp, 'ccc-tests-*')) -join ',') 'the temporary folder is empty again'
}

Complete-Tests
