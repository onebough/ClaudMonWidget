# Self-check for Get-ClaudeUsage. Builds a fake .claude tree in TEMP so the
# assertions do not depend on whatever the real logs happen to contain.
# Run:  powershell -File test-usage.ps1

# Without this an error while evaluating a Check argument - a renamed function,
# a .Count on a scalar - kills that one line and lets the run finish with
# "all checks passed" having silently skipped it.
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'usage.ps1')

$root = Join-Path $env:TEMP ("claudmon-test-" + [guid]::NewGuid().ToString('N').Substring(0,8))
$proj = Join-Path $root '.claude\projects\demo'
New-Item -ItemType Directory -Path $proj -Force | Out-Null

$now      = Get-Date '2026-09-09T12:00:00Z'
$resetsAt = $now.AddHours(2)          # 2h left, so window started 3h ago
$inside   = $now.AddHours(-1)         # counts
$outside  = $now.AddHours(-4)         # older than the window, ignored

$cfg = @"
{
  "someProject": { "a": 1, "displayName": "wrong project field" },
  "oauthAccount": {
    "emailAddress": "tester@example.com",
    "displayName": "TESTER",
    "organizationType": "claude_max_20x"
  },
  "cachedUsageUtilization": {
    "fetchedAtMs": $([int64](($now.AddMinutes(-30)).ToUniversalTime() - [datetime]'1970-01-01').TotalMilliseconds),
    "utilization": {
      "five_hour": { "utilization": 42, "resets_at": "$($resetsAt.ToUniversalTime().ToString('o'))", "limit_dollars": null },
      "seven_day": { "utilization": 61, "resets_at": "$($now.AddDays(2).ToUniversalTime().ToString('o'))", "limit_dollars": null }
    }
  }
}
"@
$cfgPath = Join-Path $root 'claude.json'
Set-Content -LiteralPath $cfgPath -Value $cfg -Encoding UTF8

function New-AssistantLine {
    param($Timestamp, $In, $Out, $CacheWrite, $CacheRead)
    $ts = $Timestamp.ToUniversalTime().ToString('o')
    # ephemeral_1h_input_tokens is present in real logs and must not be counted.
    return '{"type":"assistant","message":{"usage":{"input_tokens":' + $In +
           ',"cache_creation_input_tokens":' + $CacheWrite +
           ',"cache_read_input_tokens":' + $CacheRead +
           ',"output_tokens":' + $Out +
           ',"cache_creation":{"ephemeral_1h_input_tokens":999}}},"timestamp":"' + $ts + '"}'
}

$lines = @(
    '{"type":"mode","mode":"normal"}'
    New-AssistantLine $inside  10 20 30 1000
    New-AssistantLine $inside   1  2  3  500
    New-AssistantLine $outside 99 99 99 9999   # before the window
    '{"type":"user","message":{"content":"no usage here"}}'
)
$logPath = Join-Path $proj 'a.jsonl'
Set-Content -LiteralPath $logPath -Value $lines -Encoding UTF8
# Get-ClaudeUsage skips files last written before the window, so the fixture
# needs a matching timestamp, not the real clock's.
(Get-Item -LiteralPath $logPath).LastWriteTime = $inside

$noCache = Join-Path $root 'no-such-cache.json'
$u = Get-ClaudeUsage -ClaudeDir (Join-Path $root '.claude') -ConfigPath $cfgPath -CachePath $noCache -Now $now

$fail = @()
function Check($name, $actual, $expected) {
    if ($actual -ne $expected) { $script:fail += "$name : expected $expected, got $actual" }
    else { Write-Host "ok   $name = $actual" }
}

Check 'MainPct'     $u.MainPct     42
Check 'LongPct'     $u.LongPct     61
Check 'Source'          $u.Source          'claude-code'
Check 'WindowRequests'  $u.WindowRequests  2
Check 'WindowBilled'    $u.WindowBilled    66      # (10+20+30) + (1+2+3)
Check 'WindowCacheRead' $u.WindowCacheRead 1500
Check 'WindowTokens'    $u.WindowTokens    1566
Check 'FetchedAgeMin'   $u.FetchedAgeMin   30
Check 'WindowStart'     $u.WindowStart.ToUniversalTime() $now.AddHours(-3).ToUniversalTime()

Check 'Format-Tokens k'  (Format-Tokens 1566)    '1.6k'
Check 'Format-Tokens M'  (Format-Tokens 2500000) '2.5M'

# A reset time already in the past means the cached percentage belongs to an
# old window, so it must be withheld rather than shown as current.
$stale = Get-ClaudeUsage -ClaudeDir (Join-Path $root '.claude') -ConfigPath $cfgPath -CachePath $noCache -Now $now.AddHours(5)
Check 'stale MainPct withheld' $stale.MainPct $null

# Account details come out of the oauthAccount block only. "someProject" above
# also has a displayName, and picking that one up would show the wrong name.
$a = Get-ClaudeAccount -ConfigPath $cfgPath
Check 'account name'  $a.Name  'TESTER'
Check 'account email' $a.Email 'tester@example.com'
Check 'account plan'  $a.Plan  'Max 20x'

# A live cache written by Sync-ClaudeUsage must win over Claude Code's older
# copy, which is the whole point of syncing.
$live = @"
{"five_hour":{"utilization":8,"resets_at":"$($resetsAt.ToUniversalTime().ToString('o'))"},
 "seven_day":{"utilization":9,"resets_at":"$($now.AddDays(2).ToUniversalTime().ToString('o'))"}}
"@
$livePath = Join-Path $root 'usage-cache.json'
Set-Content -LiteralPath $livePath -Value $live -Encoding UTF8
$lu = Get-ClaudeUsage -ClaudeDir (Join-Path $root '.claude') -ConfigPath $cfgPath -CachePath $livePath -Now $now
Check 'live wins Source'      $lu.Source      'live'
Check 'live wins MainPct' $lu.MainPct 8
Check 'live wins LongPct' $lu.LongPct 9

# A live cache left behind when syncing stopped (expired token) must lose to
# Claude Code's fresher copy, not mask it for months.
(Get-Item -LiteralPath $livePath).LastWriteTime = $now.AddDays(-60)
$old = Get-ClaudeUsage -ClaudeDir (Join-Path $root '.claude') -ConfigPath $cfgPath -CachePath $livePath -Now $now
Check 'stale live loses Source' $old.Source      'claude-code'
Check 'stale live loses pct'    $old.MainPct 42

# A 7-day figure past its reset belongs to an old week.
$wk = Get-ClaudeUsage -ClaudeDir (Join-Path $root '.claude') -ConfigPath $cfgPath -CachePath $noCache -Now $now.AddDays(3)
Check '7d past reset withheld' $wk.LongPct $null
Check 'claude windows'         ('{0}/{1}' -f $lu.MainMinutes, $lu.LongMinutes) '300/10080'

# An unreadable cache must fall back rather than blank the widget.
Set-Content -LiteralPath $livePath -Value 'garbage, not json' -Encoding UTF8
$fb = Get-ClaudeUsage -ClaudeDir (Join-Path $root '.claude') -ConfigPath $cfgPath -CachePath $livePath -Now $now
Check 'bad cache falls back'  $fb.Source      'claude-code'
Check 'bad cache keeps pct'   $fb.MainPct 42

# A fresh cache must short-circuit before any network call. If this ever tries
# to reach the endpoint the test suite stops being offline.
Set-Content -LiteralPath $livePath -Value $live -Encoding UTF8
Check 'sync skips fresh cache' (Sync-ClaudeUsage -CachePath $livePath -MinAgeSeconds 3600) 'ok'
(Get-Item -LiteralPath $livePath).LastWriteTime = (Get-Date).AddHours(-2)
Check 'sync no credentials'    (Sync-ClaudeUsage -CachePath $livePath -MinAgeSeconds 3600 -OAuthFilePath (Join-Path $root 'nope.json')) 'no credentials'

# A failed call writes no cache, so the failure itself has to hold off the next
# try. Port 9 on this machine refuses at once; nothing leaves the PC. Removing
# the credentials proves the second call stopped before even looking at them.
$realUrl = $script:ClaudeUsageUrl
$script:ClaudeUsageUrl = 'http://127.0.0.1:9/'
$credPath = Join-Path $root 'cred.json'
Set-Content -LiteralPath $credPath -Value '{"claudeAiOauth":{"accessToken":"fake"}}' -Encoding UTF8
Check 'sync failure reported'  (Sync-ClaudeUsage -CachePath $livePath -MinAgeSeconds 60 -OAuthFilePath $credPath) 'sync failed'
Remove-Item -LiteralPath $credPath
Check 'sync failure throttled' (Sync-ClaudeUsage -CachePath $livePath -MinAgeSeconds 60 -OAuthFilePath $credPath) 'sync failed'
Check 'Sync now not throttled' (Sync-ClaudeUsage -CachePath $livePath -MinAgeSeconds 0  -OAuthFilePath $credPath) 'no credentials'
$script:ClaudeUsageUrl = $realUrl

# No window running: resets_at is null, and 0% is a real reading, not a gap.
$idlePath = Join-Path $root 'idle-cache.json'
Set-Content -LiteralPath $idlePath -Value '{"five_hour":{"utilization":0.0,"resets_at":null},"seven_day":{"utilization":7.0,"resets_at":null}}' -Encoding UTF8
(Get-Item -LiteralPath $idlePath).LastWriteTime = $now
$idle = Get-ClaudeUsage -ClaudeDir (Join-Path $root '.claude') -ConfigPath $cfgPath -CachePath $idlePath -Now $now
Check 'null reset keeps 0%'      ($null -ne $idle.MainPct -and $idle.MainPct -eq 0) $true
Check 'null reset keeps 7d'      $idle.LongPct 7
Check 'null reset has no resets' $idle.MainResets $null

# One reply is logged once per content block, same id and usage each time.
# The log is held open for writing meanwhile, as a running session may do.
$dupDir = Join-Path $root '.claude-dup\projects\demo'
New-Item -ItemType Directory -Path $dupDir -Force | Out-Null
$dupLog = Join-Path $dupDir 'a.jsonl'
$one = (New-AssistantLine $inside 10 20 30 1000) -replace '"message":\{', '"message":{"id":"msg_A",'
$two = $one -replace 'msg_A', 'msg_B'
Set-Content -LiteralPath $dupLog -Value @($one, $one, $one, $two) -Encoding UTF8
(Get-Item -LiteralPath $dupLog).LastWriteTime = $inside
$writer = [System.IO.File]::Open($dupLog, 'Open', 'Write', 'ReadWrite')
try { $dup = Get-ClaudeUsage -ClaudeDir (Join-Path $root '.claude-dup') -ConfigPath $cfgPath -CachePath $noCache -Now $now }
finally { $writer.Dispose() }
Check 'repeated id counted once' $dup.WindowRequests 2
Check 'repeated id billed once'  $dup.WindowBilled   120
Check 'repeated id cache once'   $dup.WindowCacheRead 2000


# --- Codex --------------------------------------------------------------
# Codex CLI writes an append-only rollout log; the newest rate_limits block
# in the most recently touched file is the live snapshot, and last_token_usage
# deltas are our own tally.
$cxDay = Join-Path $root '.codex\sessions\2026\09\09'
New-Item -ItemType Directory -Path $cxDay -Force | Out-Null

$primReset = [int64]($resetsAt.ToUniversalTime() - [datetime]'1970-01-01').TotalSeconds
$secReset  = [int64]($now.AddDays(6).ToUniversalTime() - [datetime]'1970-01-01').TotalSeconds

function New-CodexLine {
    param($Timestamp, $In, $Cached, $CacheWrite, $Out, $Pct)
    $ts = $Timestamp.ToUniversalTime().ToString('o')
    '{"timestamp":"' + $ts + '","type":"event_msg","payload":{"type":"token_count",' +
    '"info":{"last_token_usage":{"input_tokens":' + $In + ',"cached_input_tokens":' + $Cached +
    ',"cache_write_input_tokens":' + $CacheWrite + ',"output_tokens":' + $Out + ',"total_tokens":0}},' +
    '"rate_limits":{"primary":{"used_percent":' + $Pct + ',"window_minutes":300,"resets_at":' + $primReset + '},' +
    '"secondary":{"used_percent":14.0,"window_minutes":10080,"resets_at":' + $secReset + '},' +
    '"plan_type":"plus"}}}'
}

# Written in append (chronological) order: the oldest is before the window.
$cxLines = @(
    '{"type":"session_meta","payload":{"cli_version":"0.154.0"}}'
    New-CodexLine $outside 999 0 0 999 90.0
    New-CodexLine $inside  100 40 5 20  30.0
    New-CodexLine $now.AddMinutes(-30) 200 100 0 10 36.0   # newest -> the snapshot
)
$cxLog = Join-Path $cxDay 'rollout-2026-09-09T09-00-00-test.jsonl'
Set-Content -LiteralPath $cxLog -Value $cxLines -Encoding UTF8
(Get-Item -LiteralPath $cxLog).LastWriteTime = $now

$cx = Get-CodexUsage -CodexDir (Join-Path $root '.codex') -Now $now
Check 'codex Source'          $cx.Source          'codex'
Check 'codex MainPct'     $cx.MainPct     36      # newest line wins
Check 'codex LongPct'     $cx.LongPct     14
Check 'codex FetchedAgeMin'   $cx.FetchedAgeMin   30
Check 'codex MainResets'  $cx.MainResets.ToUniversalTime() $resetsAt.ToUniversalTime()
Check 'codex WindowStart'     $cx.WindowStart.ToUniversalTime()    $now.AddHours(-3).ToUniversalTime()
Check 'codex WindowRequests'  $cx.WindowRequests  2       # the pre-window line is excluded
Check 'codex WindowBilled'    $cx.WindowBilled    195     # (100-40+5+20) + (200-100+0+10)
Check 'codex WindowCacheRead' $cx.WindowCacheRead 140     # 40 + 100
Check 'codex WindowTokens'    $cx.WindowTokens    335

# Once the reset time has passed the percentage is from an old window.
$cxStale = Get-CodexUsage -CodexDir (Join-Path $root '.codex') -Now $now.AddHours(3)
Check 'codex stale pct withheld' $cxStale.MainPct $null

$cxa = Get-CodexAccount -CodexDir (Join-Path $root '.codex')
Check 'codex account name' $cxa.Name 'Codex'
Check 'codex account plan' $cxa.Plan 'Plus'

# No ~/.codex at all is not an error worth blanking on - just no numbers.
$cxNone = Get-CodexUsage -CodexDir (Join-Path $root 'no-codex-here') -Now $now
Check 'codex missing dir Source' $cxNone.Source 'none'

# Codex Free: a single 30-day primary, no secondary. It must be labelled 30d
# and its window must start 30 days before the reset, not 5 hours.
$freeDay = Join-Path $root '.codex-free\sessions\2026\09\09'
New-Item -ItemType Directory -Path $freeDay -Force | Out-Null
$freeReset = [int64]($now.AddDays(20).ToUniversalTime() - [datetime]'1970-01-01').TotalSeconds
$freeLine = '{"timestamp":"' + $now.AddMinutes(-5).ToUniversalTime().ToString('o') + '","type":"event_msg","payload":{"type":"token_count",' +
    '"info":{"last_token_usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":5}},' +
    '"rate_limits":{"limit_id":"codex","primary":{"used_percent":2.0,"window_minutes":43200,"resets_at":' + $freeReset + '},' +
    '"secondary":null,"plan_type":"free"}}}'
$freeLog = Join-Path $freeDay 'rollout-free.jsonl'
# No trailing newline: a one-line file used to come back as a bare string.
[System.IO.File]::WriteAllText($freeLog, $freeLine)
(Get-Item -LiteralPath $freeLog).LastWriteTime = $now
$cf = Get-CodexUsage -CodexDir (Join-Path $root '.codex-free') -Now $now
Check 'codex free pct'         $cf.MainPct 2
Check 'codex free main window' $cf.MainMinutes 43200
Check 'codex free no long'     $cf.LongMinutes $null
Check 'codex free no 7d pct'   $cf.LongPct $null
Check 'codex free WindowStart' $cf.WindowStart.ToUniversalTime() $now.AddDays(-10).ToUniversalTime()
Check 'codex free counts turn' $cf.WindowRequests 1
Check 'codex plus windows'     ('{0}/{1}' -f $cx.MainMinutes, $cx.LongMinutes) '300/10080'

Remove-Item -LiteralPath $root -Recurse -Force

if ($fail.Count) {
    Write-Host ''
    $fail | ForEach-Object { Write-Host "FAIL $_" -ForegroundColor Red }
    exit 1
}
Write-Host "`nall checks passed" -ForegroundColor Green
