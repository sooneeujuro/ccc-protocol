param(
  [string]$ProjectRoot = "."
)

$ErrorActionPreference = "Stop"
# Paths are taken literally throughout: as wildcard patterns, names with
# square brackets match nothing.
$root = Resolve-Path -LiteralPath $ProjectRoot
$coop = Join-Path $root "coop"

if (-not (Test-Path -LiteralPath $coop)) {
  Write-Error "No coop folder found at $coop"
}

Write-Host "CCC status for $root"
Write-Host ""

$stop = Join-Path $coop "STOP.md"
Write-Host ("STOP: " + (Test-Path -LiteralPath $stop))

foreach ($name in @("RUN_STATE.md", "STATUS_codex.md", "STATUS_claude.md")) {
  $path = Join-Path $coop $name
  if (Test-Path -LiteralPath $path) {
    Write-Host ""
    Write-Host "== $name =="
    Get-Content -LiteralPath $path -TotalCount 80 -Encoding UTF8
  }
}

Write-Host ""
Write-Host "== Recent chat =="
$chat = Join-Path $coop "chat.md"
if (Test-Path -LiteralPath $chat) {
  Get-Content -LiteralPath $chat -Tail 20 -Encoding UTF8
}

Write-Host ""
Write-Host "== Pending inbox files =="
foreach ($dir in @("inbox_codex", "inbox_claude", "operator")) {
  $path = Join-Path $coop $dir
  if (Test-Path -LiteralPath $path) {
    Write-Host "-- $dir"
    Get-ChildItem -LiteralPath $path -File | Sort-Object LastWriteTime -Descending | Select-Object -First 20 Name,LastWriteTime
  }
}

