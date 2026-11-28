[CmdletBinding(DefaultParameterSetName = 'Live')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Live')]
    [string]$LogDirectory,
    [Parameter(Mandatory, ParameterSetName = 'Replay')]
    [string]$Replay
)

$ErrorActionPreference = 'Stop'
$echoIds = @('1311701', '1311703', '1311704', '1311705', '1328198', '1328206')
$counts = @{}
$culture = [Globalization.CultureInfo]::InvariantCulture

function Read-EchoTransition([string]$Line) {
    if ($Line -notmatch '^(?<time>.+?)  (?<event>SPELL_AURA_(?:APPLIED_DOSE|REMOVED_DOSE|APPLIED|REMOVED)),(?<fields>.*)$') { return }
    $event = $Matches.event
    $stamp = $Matches.time
    $fields = $Matches.fields -split ',(?=(?:[^"]*"[^"]*")*[^"]*$)'
    # Source and destination must be the same player, with COMBATLOG_OBJECT_AFFILIATION_MINE.
    if ($fields.Count -lt 12 -or $fields[8] -notin $echoIds -or $fields[11] -ne 'BUFF' -or
        $fields[0] -notlike 'Player-*' -or $fields[0] -ne $fields[4] -or $fields[2] -notmatch '^0x[0-9a-f]+$' -or
        ([Convert]::ToUInt32($fields[2].Substring(2), 16) -band 1) -eq 0) { return }

    $key = "$($fields[0]):$($fields[8])"
    if ($event -eq 'SPELL_AURA_REMOVED') { $counts.Remove($key); return }
    if ($event -eq 'SPELL_AURA_APPLIED') { $counts[$key] = 1; return }
    $count = 0
    if ($fields.Count -lt 13 -or -not [int]::TryParse($fields[12], [ref]$count)) { return }
    $previous = $counts[$key]
    $counts[$key] = $count
    if ($event -ne 'SPELL_AURA_APPLIED_DOSE' -or $previous -ne 2 -or $count -ne 3) { return }
    [pscustomobject]@{
        At = [datetime]::ParseExact($stamp, 'M/d/yyyy HH:mm:ss.FFFFFFF', $culture, 'AssumeLocal')
        Spell = $fields[9].Trim('"')
        SpellId = $fields[8]
    }
}

if ($PSCmdlet.ParameterSetName -eq 'Replay') {
    $stream = [IO.File]::Open((Resolve-Path -LiteralPath $Replay).Path, 'Open', 'Read', 'ReadWrite, Delete')
    $reader = [IO.StreamReader]::new($stream)
    try {
        while ($null -ne ($line = $reader.ReadLine())) { Read-EchoTransition $line }
    } finally {
        $reader.Dispose()
    }
    return
}

function Find-CombatLog {
    Get-ChildItem -LiteralPath $LogDirectory -Filter 'WoWCombatLog*.txt' -File |
        Sort-Object LastWriteTimeUtc, Name -Descending | Select-Object -First 1
}

Add-Type -AssemblyName System.Speech
$synth = [System.Speech.Synthesis.SpeechSynthesizer]::new()
$wave = [IO.MemoryStream]::new()
try {
    foreach ($voice in $synth.GetInstalledVoices()) {
        if (-not $voice.Enabled -or $voice.VoiceInfo.Culture.Name -notlike 'en-*') { continue }
        try { $synth.SelectVoice($voice.VoiceInfo.Name); break } catch { continue }
    }
    $synth.SetOutputToWaveStream($wave)
    $synth.Speak('Switch Seals')
    $synth.SetOutputToNull()
} finally { $synth.Dispose() }
$wave.Position = 0
$sound = [System.Media.SoundPlayer]::new($wave)
$sound.Load()

$current = Find-CombatLog
$offset = if ($current) { $current.Length } else { 0 }
$started = Get-Date
$partial = ''
$lastScan = [datetime]::MinValue
[Console]::WriteLine("READY {0:HH:mm:ss.fff} Monitoring new combat log lines", $started)
try {
    while ($true) {
        $now = Get-Date
        if (($now - $lastScan).TotalMilliseconds -ge 250) {
            $lastScan = $now
            $candidate = Find-CombatLog
            if ($candidate -and $candidate.FullName -ne $current.FullName) {
                $current = $candidate
                $offset = 0
                $partial = ''
                $counts.Clear()
            }
        }
        if ($current -and [IO.File]::Exists($current.FullName)) {
            $stream = [IO.File]::Open($current.FullName, 'Open', 'Read', 'ReadWrite, Delete')
            try {
                if ($stream.Length -lt $offset) { $offset = 0; $partial = ''; $counts.Clear() }
                if ($stream.Length -gt $offset) {
                    $stream.Position = $offset
                    $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, ($offset -eq 0), 4096, $true)
                    try { $chunk = $reader.ReadToEnd(); $offset = $stream.Position } finally { $reader.Dispose() }
                    $received = Get-Date
                    $lines = ($partial + $chunk) -split "`n"
                    $partial = $lines[-1]
                    for ($i = 0; $i -lt $lines.Count - 1; $i++) {
                        $transition = Read-EchoTransition ($lines[$i].TrimEnd("`r"))
                        if (-not $transition -or $transition.At -lt $started) { continue }
                        $arrivalMs = ($received - $transition.At).TotalMilliseconds
                        if ($arrivalMs -gt 3000) {
                            [Console]::WriteLine("STALE {0:HH:mm:ss.ffff} spell={1} log_ms={2:F0}", $transition.At, $transition.SpellId, $arrivalMs)
                            continue
                        }
                        $sound.Play()
                        $queued = Get-Date
                        [Console]::WriteLine("CUE {0:HH:mm:ss.ffff} spell={1} log_ms={2:F0} audio_request_ms={3:F0}",
                            $transition.At, $transition.SpellId, $arrivalMs, ($queued - $transition.At).TotalMilliseconds)
                    }
                }
            } finally { $stream.Dispose() }
        }
        Start-Sleep -Milliseconds 30
    }
} finally {
    $sound.Dispose()
    $wave.Dispose()
}
