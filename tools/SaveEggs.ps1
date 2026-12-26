# Usage: dot-source. Which Spyro 3 eggs and finished flight levels a save (FalconSave.106.sav) holds, and what was won
# between two saves: the proof of a boss or minigame in a mirror-play session (docs/defeat-matrix.md).

if (-not ('SaveEggs' -as [type])) {
    Add-Type -TypeDefinition @'
using System.Collections.Generic;
using System.Text;
using System.Text.RegularExpressions;
public static class SaveEggs {
    static readonly Regex Token = new Regex(
        @"/(?<level>LS\d{3})_\w*/Maps/|EInventoryType::EIT_(?<item>\w+)\0|collected\0.{4}BoolProperty\0.{8}(?<got>.)|paramName\0.{4}StrProperty\0.{13}(?<name>[ -~]+)\0",
        RegexOptions.Singleline | RegexOptions.CultureInvariant);
    // "LS317 Monique" or "LS325 flight" -> in how many save slots it is won.
    public static Dictionary<string, int> Read(byte[] bytes) {
        var won = new Dictionary<string, int>();
        string level = "", item = ""; bool got = false; int rewards = 0, seen = 0;
        foreach (Match m in Token.Matches(Encoding.GetEncoding(28591).GetString(bytes))) {
            if (m.Groups["level"].Success) { level = m.Groups["level"].Value; item = ""; rewards = seen = 0; }
            else if (m.Groups["item"].Success) { item = m.Groups["item"].Value; got = false; }
            else if (m.Groups["got"].Success) {
                got = m.Groups["got"].Value != "\0";
                if (!item.EndsWith("FlightReward")) continue;
                seen++; if (got) rewards++;
                // Four kinds of target and the bonus for all of them.
                if (seen == 5) { if (rewards == 5) Add(won, level + " flight"); rewards = seen = 0; }
            }
            else if (item == "S3Egg" && got) Add(won, level + " " + m.Groups["name"].Value);
        }
        return won;
    }
    static void Add(Dictionary<string, int> won, string key) { int n; won.TryGetValue(key, out n); won[key] = n + 1; }
}
'@
}

# Boss (its class id) or minigame (its name in Get-DefeatMatrix.ps1) -> the eggs it gives, all of them needed.
$EggWins = @(
    @{ Level = 'LS303'; Minigame = 'Sun seed spirits'; Eggs = @('LuLu') }
    @{ Level = 'LS308'; Boss = 'CBS3002'; Eggs = @('Grayson') }
    @{ Level = 'LS309'; Boss = 'CBS3007'; Eggs = @('Nora') }
    @{ Level = 'LS311'; Minigame = 'Egg thief supercharge'; Eggs = @('Betty', 'Scout') }
    @{ Level = 'LS313'; Boss = 'CBS3004'; Eggs = @('Herbi') }
    @{ Level = 'LS317'; Boss = 'CBS3005'; Eggs = @('Monique') }
    @{ Level = 'LS320'; Minigame = 'Skateboard race vs Rhynocs'; Eggs = @('Oliver', 'Aiden') }
    @{ Level = 'LS326'; Boss = 'CBS3003'; Eggs = @('James') }
)

# What $after has won that $before had not (both from [SaveEggs]::Read): Rows, each a matrix row key and its proof, and
# Unknown, the eggs no row names.
function Compare-SaveEggs($before, $after) {
    $new = @($after.Keys | Where-Object { $after[$_] -gt [int]$before[$_] } | Sort-Object)
    $named = @{}
    $rows = @(
        foreach ($w in $EggWins) {
            $keys = @($w.Eggs | ForEach-Object { "$($w.Level) $_" })
            foreach ($k in $keys) { $named[$k] = $true }
            if (@($keys | Where-Object { -not $after[$_] }).Count -or -not @($keys | Where-Object { $_ -in $new }).Count) { continue }
            $kind = if ($w.Boss) { "boss|$($w.Boss)" } else { "minigame|$($w.Minigame)" }
            @{ Row = "$($w.Level)|$kind"; Proof = "egg $($w.Eggs -join ', ')" }
        }
        foreach ($k in $new) {
            if ($k -notmatch '^(LS(\d)\d\d) flight$') { continue }
            $named[$k] = $true
            @{ Row = "$($Matches[1])|minigame|$(if ($Matches[2] -eq '1') { 'Flight time trial' } else { 'Time attack' })"; Proof = 'all flight rewards' }
        }
    )
    @{ Rows = $rows; Unknown = @($new | Where-Object { -not $named[$_] }) }
}
