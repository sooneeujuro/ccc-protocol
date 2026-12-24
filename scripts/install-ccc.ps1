<#
.SYNOPSIS
Installs the CCC coop template into a project as <ProjectRoot>\coop.

.DESCRIPTION
Copies templates\coop from the protocol checkout into the project.

A file that already exists in the project's coop folder is never overwritten
or deleted. When coop already exists the script changes nothing unless -Force
is given, and -Force only adds what is missing.

.PARAMETER ProjectRoot
The project folder that receives the coop folder. The name is taken as it is
written: wildcard characters are not expanded.

.PARAMETER ProtocolRoot
The ccc-protocol checkout to copy the template from. Defaults to the checkout
this script belongs to.

.PARAMETER Force
Merge the template into an existing coop folder: template files that are
missing there are added, and every file that already exists is kept exactly
as it is, even when it differs from the template. Chat, run state, status,
inbox, operator and report records are never replaced, so no backup is made.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\scripts\install-ccc.ps1 -ProjectRoot ..\my-project

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\scripts\install-ccc.ps1 -ProjectRoot ..\my-project -Force
#>
param(
  [Parameter(Mandatory=$true)]
  [string]$ProjectRoot,

  [string]$ProtocolRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).Path,
  [switch]$Force
)

$ErrorActionPreference = "Stop"

# Paths are taken literally throughout: as wildcard patterns, names with
# square brackets match nothing.
$project = Resolve-Path -LiteralPath $ProjectRoot
$template = Join-Path $ProtocolRoot "templates\coop"
$target = Join-Path $project "coop"
$existed = Test-Path -LiteralPath $target

if ($existed -and -not $Force) {
  Write-Host "coop already exists: $target"
  Write-Host "Use -Force to merge template files (adds missing files, never overwrites existing ones)."
  exit 0
}

# Copy file by file and only where the project has nothing at that path, so
# records that already live in coop survive a repeated install.
$templateRoot = (Resolve-Path -LiteralPath $template).ProviderPath
$added = @()
$kept = @()
foreach ($source in (Get-ChildItem -LiteralPath $templateRoot -Recurse -File -Force)) {
  $relative = $source.FullName.Substring($templateRoot.Length).TrimStart('\', '/')
  $destination = Join-Path $target $relative
  if (Test-Path -LiteralPath $destination) {
    $kept += $relative
    continue
  }
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
  Copy-Item -LiteralPath $source.FullName -Destination $destination
  $added += $relative
}

if ($existed) {
  Write-Host "Merged CCC coop template into existing folder:"
  Write-Host "  $target"
  Write-Host ("  added {0} missing template file(s), kept {1} existing file(s) unchanged" -f $added.Count, $kept.Count)
  foreach ($relative in $added) {
    Write-Host "  + $relative"
  }
  exit 0
}

Write-Host "Installed CCC coop template:"
Write-Host "  $target"
Write-Host ""
Write-Host "Next:"
Write-Host "  1. Edit coop/RUN_STATE.md"
Write-Host "  2. Tell both agents to read coop/PROTOCOL.md"
Write-Host "  3. Configure heartbeats"

