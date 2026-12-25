<#
.SYNOPSIS
    Records that /simplify and /code-review ran on a commit, and (-Check, from the git hooks) refuses a merge into
    main of a commit without that record.

.DESCRIPTION
    A stamp is a file named after the commit in <git common dir>\review-stamps, shared by every worktree and never
    committed, so stamping does not move the branch. Run it after both reviews and their fixes, on the tip to merge.

.PARAMETER Ref
    The commit that was reviewed (default HEAD).

.PARAMETER Simplify
    /simplify ran on it and its fixes are in.

.PARAMETER CodeReview
    /code-review ran on it and its fixes are in.

.PARAMETER Check
    Hook mode: exit 1 when a merge into main is in progress and a merged commit has no complete stamp.

.EXAMPLE
    .\tools\Set-ReviewStamp.ps1 -Simplify -CodeReview
#>
param([string] $Ref = 'HEAD', [switch] $Simplify, [switch] $CodeReview, [switch] $Check)
$ErrorActionPreference = 'Stop'
$Reviews = 'simplify', 'code-review'

function Get-StampPath([string] $StampDir, [string] $Sha) { Join-Path $StampDir "$Sha.txt" }

# $null when the merge may go ahead, else why not. Only merges into main need the reviews.
function Test-MergeReviewed([string] $Branch, [string[]] $MergeHeads, [string] $StampDir) {
    if ($Branch -ne 'main') { return $null }
    foreach ($sha in $MergeHeads) {
        $path = Get-StampPath $StampDir $sha
        $have = if (Test-Path $path) { @(Get-Content $path) } else { @() }
        $missing = @($Reviews | Where-Object { $have -notcontains $_ })
        if ($missing.Count) {
            return "merge into main refused: $sha has no /$($missing -join ' and /') stamp. Run both on that commit, apply " +
                "what they find, then tools\Set-ReviewStamp.ps1 -Simplify -CodeReview on the new tip."
        }
    }
    return $null
}

$stampDir = Join-Path (Resolve-Path (git rev-parse --git-common-dir)).Path 'review-stamps'
if ($Check) {
    # A merge concluded by hand has MERGE_HEAD. A clean merge has not written it yet when pre-merge-commit runs, and
    # names what it merges in GIT_REFLOG_ACTION ("merge <options and refs>").
    $mergeFile = Join-Path (git rev-parse --git-dir) 'MERGE_HEAD'
    if (Test-Path $mergeFile) {
        $heads = @(Get-Content $mergeFile | Where-Object { $_ -match '^[0-9a-f]{40}' } | ForEach-Object { $_.Substring(0, 40) })
    } elseif ("$env:GIT_REFLOG_ACTION" -match '^merge\s+(.+)$') {
        $heads = @($Matches[1] -split '\s+' | Where-Object { $_ -notlike '-*' } |
            ForEach-Object { git rev-parse -q --verify "$_^{commit}" 2>$null } | Where-Object { $_ })
        if (-not $heads.Count) { $heads = @('(could not tell which commit is merged)') }
    } else { exit 0 }
    $why = Test-MergeReviewed (git symbolic-ref -q --short HEAD) $heads $stampDir
    if ($why) { Write-Host $why; exit 1 }
    exit 0
}

if (-not ($Simplify -and $CodeReview)) { throw 'Pass -Simplify and -CodeReview: a stamp says both ran on this commit.' }
$sha = git rev-parse --verify "$Ref^{commit}"
if ($LASTEXITCODE -ne 0) { throw "no commit $Ref" }
New-Item -ItemType Directory -Force $stampDir | Out-Null
Set-Content (Get-StampPath $stampDir $sha) ($Reviews + "stamped $(Get-Date -Format s)")
Write-Output "stamped $sha (simplify, code-review)"
