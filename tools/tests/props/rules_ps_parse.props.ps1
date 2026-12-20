# Every PowerShell script in the repo parses, and no function shares a built-in alias's name (the alias runs instead,
# silently): both show only when the script runs.
$ErrorActionPreference = 'Stop'
$root = Resolve-Path "$PSScriptRoot\..\..\.."
$aliases = @{}; foreach ($a in Get-Alias) { $aliases[$a.Name] = $a.Definition }
$isFunction = { param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }

# Functions in $Ast named like a built-in alias, as "name -> alias target".
function Get-ShadowedFunction($Ast) {
    foreach ($fn in $Ast.FindAll($isFunction, $true)) { if ($aliases.ContainsKey($fn.Name)) { "$($fn.Name) -> $($aliases[$fn.Name])" } }
}

$sample = [Management.Automation.Language.Parser]::ParseInput('function sc { 1 }; function Set-Doc { 2 }', [ref]$null, [ref]$null)
if (@(Get-ShadowedFunction $sample).Count -ne 1) { Write-Host 'FAIL the alias check misses a function named sc'; exit 1 }

$bad = 0
foreach ($f in Get-ChildItem -Path "$root\tools", "$root\ue4ss", "$root\.githooks" -Recurse -Include *.ps1 -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch '\\(bin|build|node_modules)\\' }) {
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errors)
    $rel = $f.FullName.Substring($root.Path.Length + 1)
    foreach ($e in @($errors)) { Write-Host "FAIL ${rel}:$($e.Extent.StartLineNumber): $($e.Message)"; $bad++ }
    foreach ($s in @(Get-ShadowedFunction $ast)) { Write-Host "FAIL ${rel}: function $s (built-in alias wins; rename it Verb-Noun)"; $bad++ }
}
if ($bad) { Write-Host "$bad problem(s)"; exit 1 }
Write-Host 'every PowerShell script parses, no function shadows an alias'
