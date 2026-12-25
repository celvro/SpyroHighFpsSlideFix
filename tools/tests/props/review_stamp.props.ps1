# A branch reaches main only with a stamp that /simplify and /code-review ran on the merged commit.
. "$PSScriptRoot\Harness.ps1"

$setup = {
    $Reviews = 'simplify', 'code-review'
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("review-stamps-test-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $dir | Out-Null
    function New-Sha($r) { -join (1..40 | ForEach-Object { '0123456789abcdef'[$r.Next(16)] }) }
}

Property 'a merge into main is refused unless every merged commit has both review stamps' `
    -Script 'tools\Set-ReviewStamp.ps1' -Functions 'Get-StampPath', 'Test-MergeReviewed' -Cases 30 -Setup $setup `
    -Gen { param($r) @{ seed = $r.Next(); heads = $r.Next(1, 3); stamped = $r.Next(0, 4); branch = @('main', 'claude/x')[$r.Next(2)] } } `
    -Check {
        param($c)
        try {
            $r = [Random]::new($c.seed)
            $heads = @(1..$c.heads | ForEach-Object { New-Sha $r })
            # stamped: 0 none, 1 both on every head but the last (simplify only), 2 another commit's stamp, 3 both on every head
            $complete = $c.stamped -eq 3
            switch ($c.stamped) {
                1 { foreach ($h in $heads) { Set-Content (Get-StampPath $dir $h) $Reviews }; Set-Content (Get-StampPath $dir $heads[-1]) 'simplify' }
                2 { Set-Content (Get-StampPath $dir (New-Sha $r)) $Reviews }
                3 { foreach ($h in $heads) { Set-Content (Get-StampPath $dir $h) $Reviews } }
            }
            $why = Test-MergeReviewed $c.branch $heads $dir
            $wantRefused = $c.branch -eq 'main' -and -not $complete
            if ($wantRefused -and -not $why) { throw 'an unreviewed merge into main went through' }
            if (-not $wantRefused -and $why) { throw "refused a merge that may go ahead: $why" }
        } finally { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
    } `
    -Breaks @(
        @{ Old = '$missing = @($Reviews | Where-Object { $have -notcontains $_ })'; New = '$missing = @($Reviews | Where-Object { -not $have.Count })' },
        @{ Old = 'foreach ($sha in $MergeHeads) {'; New = 'foreach ($sha in @($MergeHeads)[0]) {' }
    )

Complete-Properties
