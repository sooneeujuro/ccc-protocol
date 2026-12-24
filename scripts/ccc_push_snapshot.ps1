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

  git status --short
  git add coop

  $pending = git diff --cached --name-only -- coop
  if (-not $pending) {
    Write-Host "No coop changes to snapshot."
    exit 0
  }

  if ($DryRun) {
    Write-Host "Dry run. Would commit:"
    $pending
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

