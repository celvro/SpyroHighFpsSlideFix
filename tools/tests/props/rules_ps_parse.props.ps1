# Every PowerShell script in the repo parses: a syntax error otherwise shows only when the script runs.
$ErrorActionPreference = 'Stop'
$root = Resolve-Path "$PSScriptRoot\..\..\.."
$bad = 0
foreach ($f in Get-ChildItem -Path "$root\tools", "$root\ue4ss", "$root\.githooks" -Recurse -Include *.ps1 -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch '\\(bin|build|node_modules)\\' }) {
    $errors = $null
    [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errors)
    foreach ($e in @($errors)) { Write-Host "FAIL $($f.FullName.Substring($root.Path.Length + 1)):$($e.Extent.StartLineNumber): $($e.Message)"; $bad++ }
}
if ($bad) { Write-Host "$bad parse error(s)"; exit 1 }
Write-Host 'every PowerShell script parses'
