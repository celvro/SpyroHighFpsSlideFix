# Usage: dot-source after Config.ps1. The names of the takes worth keeping (tools\takes\names.txt) and what each file belongs to.

$TakeNamesFile = Join-Path $PSScriptRoot 'takes\names.txt'
$TakeIdPattern = '(?:LS\d{3}|S)_\d{8}_\d{6}|S_[A-Z]+'

# name -> @{ id; what }
function Read-TakeNames([string] $path = $TakeNamesFile) {
    $names = [ordered]@{}
    foreach ($line in [IO.File]::ReadAllLines($path)) {
        if ($line -notmatch "^([a-z][a-z0-9-]+)\s+($TakeIdPattern)\s+(\S.*)$") { continue }
        $names[$Matches[1]] = @{ id = $Matches[2]; what = $Matches[3] }
    }
    $names
}

# A name from the list becomes its id; an id, or anything else, stays as it is.
function Resolve-Take([string] $take, $names = (Read-TakeNames)) {
    if ($names.Contains($take)) { $names[$take].id } else { $take }
}

# Which take a file in the probe folder belongs to, and which run; $null for other files.
function Get-TakeFile([string] $name) {
    if ($name -notmatch "^(?:replay|pad)_($TakeIdPattern)(?:_run(\d+)_(\d{8}_\d{6}))?(?=[_.])") { return $null }
    @{ id = $Matches[1]; cap = $Matches[2]; stamp = $Matches[3] }
}

# The runs of one take at one cap to delete: all but the newest $keep. Stamps sort by time.
function Select-OldRuns([string[]] $stamps, [int] $keep) {
    @($stamps | Sort-Object -Unique -Descending | Select-Object -Skip $keep)
}
