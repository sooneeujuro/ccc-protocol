param(
  [string]$ProjectRoot = ".",
  [string]$Message = "",
  [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$root = Resolve-Path $ProjectRoot
Push-Location $root
try {
  if (-not (Test-Path "coop")) {
    Write-Error "No coop folder found."
  }

  $stamp = Get-Date -Format "yyyy-MM-dd HH:mm"
  if (-not $Message) {
    $Message = "ccc: heartbeat snapshot $stamp"
  }

  # The coop paths a snapshot takes, found without staging anything.
  # "--no-optional-locks" keeps git from rewriting the index file with
  # refreshed timestamps while it looks.
  $pending = @(git --no-optional-locks status --porcelain --untracked-files=all -- coop)
  if ($pending.Count -eq 0) {
    Write-Host "No coop changes to snapshot."
    exit 0
  }

  if ($DryRun) {
    Write-Host "Dry run. Would commit:"
    foreach ($line in $pending) { Write-Host $line }
    Write-Host "Nothing was staged, committed or pushed."
    exit 0
  }

  Write-Host "Committing coop changes:"
  foreach ($line in $pending) { Write-Host $line }
  git add -- coop

  $staged = git diff --cached --name-only -- coop
  if (-not $staged) {
    Write-Host "No coop changes to snapshot."
    exit 0
  }

  # Commit the coop paths only. Whatever else is staged stays staged and is
  # not part of the snapshot.
  git commit -m $Message -- coop
  git push
}
finally {
  Pop-Location
}

