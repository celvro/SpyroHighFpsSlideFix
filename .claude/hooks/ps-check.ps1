# PostToolUse hook: after an Edit or Write of a .ps1, report parse errors and functions named like a built-in alias
# (exit 2 shows them to Claude). The same checks run in tools/tests/props/rules_ps_parse.props.ps1.
$in = [Console]::In.ReadToEnd() | ConvertFrom-Json
$f = $in.tool_input.file_path
if (-not $f -or $f -notmatch '\.psm?1$' -or -not (Test-Path -LiteralPath $f)) { exit 0 }
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($f, [ref]$null, [ref]$errors)
$problems = @(foreach ($e in @($errors)) { "line $($e.Extent.StartLineNumber): $($e.Message)" })
$aliases = @{}; foreach ($a in Get-Alias) { $aliases[$a.Name] = $a.Definition }
foreach ($fn in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
    if ($aliases.ContainsKey($fn.Name)) { $problems += "line $($fn.Extent.StartLineNumber): function $($fn.Name) is shadowed by the alias for $($aliases[$fn.Name]); rename it Verb-Noun" }
}
if ($problems) { [Console]::Error.WriteLine("${f}:`n" + ($problems -join "`n")); exit 2 }
