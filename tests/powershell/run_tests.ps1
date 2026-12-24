<#
.SYNOPSIS
Runs the PowerShell regression tests and exits non-zero when any of them fails.

.DESCRIPTION
Every test_*.ps1 file next to this script runs in its own PowerShell process,
started with the executable that runs this script, so the same command works
under Windows PowerShell and PowerShell 7. A test file passes when it exits 0
and prints its "PASS cases=" line.

.PARAMETER Filter
Wildcard for the test files to run. Defaults to test_*.ps1.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\tests\powershell\run_tests.ps1

.EXAMPLE
pwsh -File ./tests/powershell/run_tests.ps1 -Filter test_install.ps1
#>
param(
  [string]$Filter = "test_*.ps1"
)

$ErrorActionPreference = "Stop"

$shell = (Get-Process -Id $PID).Path
$tests = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter $Filter -File | Sort-Object Name)
if ($tests.Count -eq 0) {
  Write-Host "No test files match '$Filter' in $PSScriptRoot"
  exit 1
}

$failed = @()
foreach ($test in $tests) {
  Write-Host "== $($test.Name)"
  # Windows PowerShell turns redirected stderr of a child process into
  # terminating errors under "Stop".
  $ErrorActionPreference = "Continue"
  $output = @(& $shell -NoLogo -NoProfile -File $test.FullName 2>&1 | ForEach-Object { [string]$_ })
  $code = $LASTEXITCODE
  $ErrorActionPreference = "Stop"
  foreach ($line in $output) {
    Write-Host $line
  }
  $passed = ($code -eq 0) -and (@($output | Where-Object { $_ -like "PASS cases=*" }).Count -gt 0)
  if (-not $passed) {
    Write-Host "-- $($test.Name) failed (exit code $code)"
    $failed += $test.Name
  }
}

Write-Host ""
if ($failed.Count -gt 0) {
  Write-Host ("FAILED {0} of {1} test file(s): {2}" -f $failed.Count, $tests.Count, ($failed -join ", "))
  exit 1
}
Write-Host ("ALL PASSED: {0} test file(s)" -f $tests.Count)
exit 0
