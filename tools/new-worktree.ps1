# Creates a branch and its own working copy: worktrees/<name>, branch work/<name> from origin/main.
# Usage: powershell -ExecutionPolicy Bypass -File tools/new-worktree.ps1 <name> [-Base <ref>]
param(
  [Parameter(Mandatory = $true)][ValidatePattern('^[a-z0-9][a-z0-9-]*$')][string]$Name,
  [string]$Base = 'origin/main'
)
$ErrorActionPreference = 'Stop'

# The main checkout is the parent of the shared .git folder, also when run from another copy.
$common = git -C $PSScriptRoot rev-parse --path-format=absolute --git-common-dir
if ($LASTEXITCODE -ne 0) { throw 'Not a git repository.' }
$root = Split-Path -Parent $common
$copy = Join-Path $root "worktrees\$Name"
if (Test-Path $copy) { throw "$copy already exists." }

if ($Base -like 'origin/*') {
  git -C $root fetch origin
  if ($LASTEXITCODE -ne 0) { throw 'git fetch failed.' }
}
git -C $root worktree add --no-track -b "work/$Name" $copy $Base
if ($LASTEXITCODE -ne 0) { throw 'git worktree add failed.' }

# OpenCASCADE takes up to an hour to build, so every copy links to the one in the main checkout.
$occt = Join-Path $root 'core\third_party\occt'
if (Test-Path $occt) {
  New-Item -ItemType Junction -Path (Join-Path $copy 'core\third_party\occt') -Target $occt | Out-Null
} else {
  Write-Warning 'No core/third_party/occt in the main checkout: 3D will be off.'
}
Write-Output "Ready: $copy (branch work/$Name)"
