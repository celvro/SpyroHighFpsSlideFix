<#
.SYNOPSIS
    Marks a branch (or a checkout folder name) as waiting to merge into main, so the coordinator runs its tests first.
.DESCRIPTION
    Entries live in build\gametest\merge-waiting.txt, one per line. A request matches by its branch, its checkout's
    folder name or its worker name. tools\Update-AfterMerge.ps1 drops each branch once main contains it.
.EXAMPLE
    .\tools\Set-MergeWaiting.ps1 claude/release-prep stickrel-test
.EXAMPLE
    .\tools\Set-MergeWaiting.ps1 -Remove claude/release-prep
.EXAMPLE
    .\tools\Set-MergeWaiting.ps1 -Prune
#>
param([Parameter(Position = 0, ValueFromRemainingArguments)] [string[]] $Names = @(), [switch] $Remove, [switch] $Prune)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Config.ps1"
. "$PSScriptRoot\GameTest.ps1"

$file = Get-GameTestPath 'merge-waiting.txt'
$list = [Collections.Generic.List[string]]::new()
Get-MergeWaiting | ForEach-Object { $list.Add($_) }
foreach ($n in $Names) {
    if ($Remove) { [void]$list.Remove($n) } elseif (-not $list.Contains($n)) { $list.Add($n) }
}
if ($Prune) {
    # A branch main already contains is merged; a name that is no branch (a checkout folder) stays until removed.
    foreach ($n in @($list)) {
        $tip = & git -C $RepoRoot rev-parse --verify --quiet "refs/heads/$n" 2>$null
        if (-not $tip) { continue }
        & git -C $RepoRoot merge-base --is-ancestor $tip main 2>$null
        if ($LASTEXITCODE -eq 0) {
            [void]$list.Remove($n); Write-Output "merged, no longer first: $n"
        }
    }
}
New-Item -ItemType Directory -Force (Split-Path $file) | Out-Null
Set-Content -LiteralPath $file -Value @($list) -Encoding ascii
if ($list.Count) { Write-Output "waiting to merge (tests first): $($list -join ', ')" } else { Write-Output 'nothing waiting to merge' }
