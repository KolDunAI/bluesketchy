# Removes the working copy worktrees/<name>. The branch stays. Uncommitted work stops the removal.
# Usage: powershell -ExecutionPolicy Bypass -File tools/remove-worktree.ps1 <name>
param([Parameter(Mandatory = $true)][ValidatePattern('^[a-z0-9][a-z0-9-]*$')][string]$Name)
$ErrorActionPreference = 'Stop'

$common = git -C $PSScriptRoot rev-parse --path-format=absolute --git-common-dir
if ($LASTEXITCODE -ne 0) { throw 'Not a git repository.' }
$root = Split-Path -Parent $common
$copy = Join-Path $root "worktrees\$Name"
if (-not (Test-Path (Join-Path $copy '.git'))) { throw "$copy is not a working copy." }

$dirty = git -C $copy status --porcelain
if ($LASTEXITCODE -ne 0) { throw 'git status failed.' }
if ($dirty) { throw "Uncommitted changes in ${copy}:`n$($dirty -join "`n")" }

# Unlink OpenCASCADE first, so that deleting the copy can never reach the shared folder.
$link = Join-Path $copy 'core\third_party\occt'
if (Test-Path $link) {
  $item = Get-Item $link -Force
  if ($item.LinkType -ne 'Junction') { throw "$link is a real folder, not a link. Check it by hand." }
  $item.Delete()
}
# Build output is ignored by git, so --force is needed; tracked and new files were checked above.
git -C $root worktree remove --force $copy
if ($LASTEXITCODE -ne 0) { throw 'git worktree remove failed. Close programs that use the folder and retry.' }
