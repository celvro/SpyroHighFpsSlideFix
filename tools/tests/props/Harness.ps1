# Usage: property tests for the PowerShell tools: the same contract as harness.lua (see there). Dot-source this, declare
# properties with Property, end with Complete-Properties.
#   Property 'what must always hold' -Script 'tools\X.ps1' -Functions 'Get-A','Get-B' -Cases 50 `
#       -Gen { param($r) @{ n = $r.Next(1, 9) } } -Check { param($c) if ((Get-A $c.n) -ne 1) { throw "..." } } `
#       -Breaks @{ Old = 'exact source text'; New = 'the broken version' }
$script:Repo = Split-Path (Split-Path (Split-Path $PSScriptRoot))
$script:Ran = 0
$script:Failed = 0

# The named functions of a script as source text, without running the script.
function Get-FunctionSource([string]$Script, [string[]]$Functions, $Patch) {
    $text = [IO.File]::ReadAllText((Join-Path $script:Repo $Script)).Replace("`r`n", "`n")
    if ($Patch) {
        $old = $Patch.Old.Replace("`r`n", "`n")
        $at = $text.IndexOf($old, [StringComparison]::Ordinal)
        if ($at -lt 0) { throw "PATCH: text not found in ${Script}: $old" }
        if ($text.IndexOf($old, $at + 1, [StringComparison]::Ordinal) -ge 0) { throw "PATCH: text not unique in ${Script}: $old" }
        $text = $text.Remove($at, $old.Length).Insert($at, $Patch.New)
    }
    $ast = [Management.Automation.Language.Parser]::ParseInput($text, [ref]$null, [ref]$null)
    $found = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)
    foreach ($name in $Functions) {
        $f = @($found | Where-Object { $_.Name -eq $name })[0]
        if (-not $f) { throw "PATCH: no function $name in $Script" }
        $f.Extent.Text
    }
}

# $null when every case passes, else the first failure. Setup runs in the same scope, after the functions.
function Find-Failure([string]$Source, $Setup, $Gen, $Check, [int]$Cases) {
    for ($i = 1; $i -le $Cases; $i++) {
        $case = if ($Gen) { & $Gen ([Random]::new($i)) } else { @{} }
        try {
            & { . ([scriptblock]::Create($Source)); if ($Setup) { . $Setup }; . $Check $case } | Out-Null
        } catch { return "case $i $($case | ConvertTo-Json -Compress -Depth 4): $_" }
    }
}

function Property([string]$Name, [string]$Script, [string[]]$Functions, [int]$Cases = 50, $Setup, $Gen, $Check, $Breaks) {
    $script:Ran++
    if (-not $Breaks) { throw "${Name}: a property needs a break that it catches" }
    $failure = Find-Failure ((Get-FunctionSource $Script $Functions) -join "`n") $Setup $Gen $Check $Cases
    if ($failure) { $script:Failed++; Write-Host "FAIL $Name`n     $failure"; return }
    foreach ($b in @($Breaks)) {
        try {
            $broken = (Get-FunctionSource $Script $Functions $b) -join "`n"
            if (-not (Find-Failure $broken $Setup $Gen $Check $Cases)) { throw "passes even with the bug put back: $($b.New)" }
        } catch { $script:Failed++; Write-Host "FAIL $Name`n     $_" }
    }
}

function Complete-Properties {
    Write-Host "$script:Ran properties, $script:Failed failed"
    exit [Math]::Min($script:Failed, 1)
}
