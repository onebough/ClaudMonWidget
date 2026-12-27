# Reads Claude Code's local files, and optionally asks Anthropic directly, to
# return current usage.
#
# Three sources, in order of freshness:
#   1. usage-cache.json (ours)  - written by Sync-ClaudeUsage from a live
#      GET https://api.anthropic.com/api/oauth/usage, using the OAuth token
#      Claude Code already stored. Exactly what /usage shows, as of the sync.
#   2. ~/.claude.json -> cachedUsageUtilization
#      The same numbers, but only refreshed when Claude Code itself fetches
#      them. Can be days old. Used when we have no live cache.
#   3. ~/.claude/projects/**/*.jsonl -> assistant lines
#      Token counts per request with a timestamp. Always current, but it is our
#      own tally, not the server's.
#
# Sources 2 and 3 need no network. Only Sync-ClaudeUsage goes out.

Set-StrictMode -Version 2.0

$script:ClaudeUsageUrl = 'https://api.anthropic.com/api/oauth/usage'
$script:LastSyncTry    = $null   # [datetime] of the last network call that failed
$script:LastSyncStatus = 'ok'

# Both ~/.claude.json and the live response carry the same window objects, so
# one regex reader serves both. Regex rather than ConvertFrom-Json because
# ~/.claude.json also holds a project map keyed by absolute path, and
# PowerShell 5.1's JSON parser is case-insensitive about keys: "c:\..." and
# "C:\..." collide as duplicates and the whole parse throws.
function Read-UsageWindows {
    param([string]$Text)
    $out = @{}
    foreach ($name in @('five_hour','seven_day')) {
        # These window objects have no nested braces, so [^}]* is enough.
        # resets_at is null when no window is running; the percentage still holds.
        $pat = '"' + $name + '":\s*\{[^}]*?"utilization":\s*([\d.]+)[^}]*?"resets_at":\s*(?:"([^"]+)"|null)'
        if ($Text -match $pat) {
            $resets = $null
            if ($Matches.ContainsKey(2)) { $resets = ([datetime]$Matches[2]).ToLocalTime() }
            $out[$name] = @{ Pct = [double]$Matches[1]; Resets = $resets }
        }
    }
    return $out
}

function Get-ClaudeAccount {
    param([string]$ConfigPath = (Join-Path $env:USERPROFILE '.claude.json'))

    $a = [pscustomobject]@{ Name = $null; Email = $null; Plan = $null }
    try {
        if (-not (Test-Path -LiteralPath $ConfigPath)) { return $a }
        $raw = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8

        # Scope to the oauthAccount object; displayName and the like also occur
        # elsewhere in this file.
        # (?s) so . spans lines; non-greedy stops at the block's own closing brace.
        if ($raw -match '(?s)"oauthAccount":\s*\{(.*?)\n\s*\}') { $raw = $Matches[1] }

        if ($raw -match '"displayName":\s*"([^"]*)"')      { $a.Name  = $Matches[1] }
        if ($raw -match '"emailAddress":\s*"([^"]*)"')     { $a.Email = $Matches[1] }
        if ($raw -match '"organizationType":\s*"([^"]*)"') {
            $a.Plan = switch ($Matches[1]) {
                'claude_pro'        { 'Pro' }
                'claude_max'        { 'Max' }
                'claude_max_5x'     { 'Max 5x' }
                'claude_max_20x'    { 'Max 20x' }
                'claude_team'       { 'Team' }
                'claude_enterprise' { 'Enterprise' }
                default             { $Matches[1] -replace '^claude_', '' }
            }
        }
    } catch { }
    return $a
}

# Asks Anthropic for the current utilization and caches the reply next to this
# script. Uses the OAuth token Claude Code already stored; it never writes to
# Claude Code's own files, so a failure here cannot corrupt anything of theirs.
# Returns a status string, never throws.
function Sync-ClaudeUsage {
    param(
        [string]$CachePath       = (Join-Path $PSScriptRoot 'usage-cache.json'),
        [string]$OAuthFilePath = (Join-Path $env:USERPROFILE '.claude\.credentials.json'),
        [int]$TimeoutSec = 15,
        # Skip the call when the cache is younger than this. Startup passes the
        # sync interval so that restarting the widget repeatedly - which the
        # Claude Code hook makes easy - does not hammer the endpoint into a 429.
        [int]$MinAgeSeconds = 0
    )

    try {
        if ($MinAgeSeconds -gt 0 -and (Test-Path -LiteralPath $CachePath)) {
            $age = (Get-Date) - (Get-Item -LiteralPath $CachePath).LastWriteTime
            if ($age.TotalSeconds -lt $MinAgeSeconds) { return 'ok' }
        }
        # A failed call writes no cache, so its age alone would let every poll
        # retry - and hammer an endpoint that is already answering 429.
        if ($MinAgeSeconds -gt 0 -and $script:LastSyncTry -and
            ((Get-Date) - $script:LastSyncTry).TotalSeconds -lt $MinAgeSeconds) { return $script:LastSyncStatus }

        if (-not (Test-Path -LiteralPath $OAuthFilePath)) { return 'no credentials' }

        $cred = Get-Content -LiteralPath $OAuthFilePath -Raw -Encoding UTF8 | ConvertFrom-Json
        $oauth = $cred.PSObject.Properties['claudeAiOauth']
        if (-not $oauth) { return 'no oauth' }
        $token = $oauth.Value.accessToken
        if (-not $token) { return 'no token' }

        # Refreshing an expired token means running the OAuth dance, which is
        # Claude Code's job. Skip the call and let it refresh on its next run.
        $exp = $oauth.Value.PSObject.Properties['expiresAt']
        if ($exp -and [double]$exp.Value -lt ([datetime]::UtcNow - [datetime]'1970-01-01').TotalMilliseconds) {
            return 'token expired - run claude'
        }

        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $script:LastSyncTry    = Get-Date
        $script:LastSyncStatus = 'sync failed'

        $body = Invoke-WebRequest -Uri $script:ClaudeUsageUrl -Method Get -TimeoutSec $TimeoutSec `
                    -UseBasicParsing -Headers @{
                        Authorization    = "Bearer $token"
                        'anthropic-beta' = 'oauth-2025-04-20'
                        'Content-Type'   = 'application/json'
                    } | Select-Object -ExpandProperty Content

        # Only overwrite the cache with something we can actually read, so a
        # changed response shape leaves the last good copy in place.
        if ((Read-UsageWindows $body).Count -eq 0) {
            $script:LastSyncStatus = 'unrecognized response'
            return $script:LastSyncStatus
        }

        [System.IO.File]::WriteAllText($CachePath, $body, (New-Object System.Text.UTF8Encoding $false))
        $script:LastSyncTry = $null   # from here the cache's own age is the throttle
        return 'ok'
    } catch {
        # The framework's message is a localized sentence that overruns the
        # widget's one line. The status code is the part worth showing.
        $resp = $_.Exception.PSObject.Properties['Response']
        if ($resp -and $resp.Value) {
            $script:LastSyncStatus = 'http {0}' -f [int]$resp.Value.StatusCode
            return $script:LastSyncStatus
        }
        return 'sync failed'
    }
}

function Get-ClaudeUsage {
    param(
        [string]$ClaudeDir = (Join-Path $env:USERPROFILE '.claude'),
        [string]$ConfigPath = (Join-Path $env:USERPROFILE '.claude.json'),
        [string]$CachePath = (Join-Path $PSScriptRoot 'usage-cache.json'),
        [double]$WindowHours = 5,
        [datetime]$Now = (Get-Date)
    )

    $nowUtc = $Now.ToUniversalTime()

    $result = [pscustomobject]@{
        MainPct     = $null   # 0-100; $null when we have nothing current
        MainResets  = $null   # [datetime] local
        LongPct     = $null
        LongResets  = $null
        MainMinutes     = $WindowHours * 60   # length of the Main* window
        LongMinutes     = 10080   # length of the Long* window; $null if none
        Source          = 'none'  # live | claude-code | none
        FetchedAgeMin   = $null   # how old the numbers above are
        WindowStart     = $null   # [datetime] local
        WindowTokens    = 0       # our own tally, always current: all four kinds
        WindowBilled    = 0       # input + output + cache writes
        WindowCacheRead = 0       # dwarfs the rest, so it is kept separate
        WindowRequests  = 0
    }

    # --- utilization: whichever of our cache and Claude Code's is fresher -----
    # Our cache used to win whenever it parsed, so once syncing stopped (an
    # expired token) the widget showed a months-old copy forever while Claude
    # Code kept refreshing its own.
    $resetsAtUtc = $null
    try {
        $win = @{}
        $bestAge = [double]::MaxValue

        if (Test-Path -LiteralPath $CachePath) {
            $w = Read-UsageWindows (Get-Content -LiteralPath $CachePath -Raw -Encoding UTF8)
            if ($w.Count) {
                $age = ($nowUtc - (Get-Item -LiteralPath $CachePath).LastWriteTimeUtc).TotalMinutes
                $win = $w; $bestAge = $age; $result.Source = 'live'
            }
        }

        if (Test-Path -LiteralPath $ConfigPath) {
            $raw = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8
            $w = Read-UsageWindows $raw
            if ($w.Count) {
                $age = [double]::MaxValue - 1   # no timestamp: only beats nothing
                if ($raw -match '"fetchedAtMs":\s*(\d+)') {
                    $fetchedUtc = [datetime]::new(1970,1,1,0,0,0,[DateTimeKind]::Utc).AddMilliseconds([double]$Matches[1])
                    $age = ($nowUtc - $fetchedUtc).TotalMinutes
                }
                if ($age -lt $bestAge) { $win = $w; $bestAge = $age; $result.Source = 'claude-code' }
            }
        }

        if ($win.Count -and $bestAge -lt ([double]::MaxValue - 1)) {
            $result.FetchedAgeMin = [math]::Round($bestAge, 1)
        }

        if ($win.ContainsKey('five_hour')) {
            $result.MainPct    = $win['five_hour'].Pct
            $result.MainResets = $win['five_hour'].Resets
            if ($result.MainResets) { $resetsAtUtc = $result.MainResets.ToUniversalTime() }
        }
        # A 7-day figure whose reset has passed belongs to an old week.
        if ($win.ContainsKey('seven_day') -and
            (-not $win['seven_day'].Resets -or $win['seven_day'].Resets.ToUniversalTime() -gt $nowUtc)) {
            $result.LongPct    = $win['seven_day'].Pct
            $result.LongResets = $win['seven_day'].Resets
        }
    } catch {
        # Unreadable numbers show as missing; the tally below still works.
    }

    # Window start: trust the reset time while it is still in the future. Once
    # it has passed, the numbers are from an old window, so fall back to a
    # rolling window ending now and withhold the percentage. No reset time at
    # all means no window is running, and the percentage stands.
    if ($resetsAtUtc -and $resetsAtUtc -gt $nowUtc) {
        $startUtc = $resetsAtUtc.AddHours(-$WindowHours)
    } else {
        $startUtc = $nowUtc.AddHours(-$WindowHours)
        if ($resetsAtUtc) { $result.MainPct = $null }
    }
    $result.WindowStart = $startUtc.ToLocalTime()

    # --- our own tally from the session logs --------------------------------
    # Regex instead of ConvertFrom-Json per line: these files run to hundreds of
    # KB and we re-read them every few seconds.
    # A reply is logged once per content block, each line repeating the same
    # message id and usage, so count each id once; the last line is the final one.
    $seen = @{}
    $projects = Join-Path $ClaudeDir 'projects'
    if (Test-Path -LiteralPath $projects) {
        $startLocal = $startUtc.ToLocalTime()
        $files = Get-ChildItem -LiteralPath $projects -Recurse -Filter *.jsonl -File -ErrorAction SilentlyContinue |
                 Where-Object { $_.LastWriteTime -ge $startLocal }

        foreach ($f in $files) {
            foreach ($line in (Read-SharedLines $f.FullName)) {
                if ($line -notmatch '"type":"assistant"') { continue }
                if ($line -notmatch '"usage":') { continue }
                if ($line -notmatch '"timestamp":"([^"]+)"') { continue }

                $ts = ([datetime]$Matches[1]).ToUniversalTime()
                if ($ts -lt $startUtc) { continue }

                # The [,{] guard keeps "input_tokens" from also matching
                # "cache_creation_input_tokens" and "ephemeral_1h_input_tokens".
                $billed = 0
                foreach ($pat in @('[,{]"input_tokens":(\d+)',
                                   '[,{]"output_tokens":(\d+)',
                                   '"cache_creation_input_tokens":(\d+)')) {
                    if ($line -match $pat) { $billed += [int]$Matches[1] }
                }
                $cacheRead = 0
                if ($line -match '"cache_read_input_tokens":(\d+)') { $cacheRead = [int]$Matches[1] }

                $id = "line $($seen.Count)"
                if ($line -match '"id":"(msg_[^"]+)"') { $id = $Matches[1] }
                $seen[$id] = @($billed, $cacheRead)
            }
        }
    }
    foreach ($t in $seen.Values) {
        $result.WindowBilled    += $t[0]
        $result.WindowCacheRead += $t[1]
        $result.WindowTokens    += ($t[0] + $t[1])
        $result.WindowRequests++
    }

    return $result
}

# --- Codex ----------------------------------------------------------------
# OpenAI's Codex CLI writes an append-only rollout log per session under
# ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl. Every turn it records a
# "token_count" event whose "rate_limits" block carries the same shape of
# numbers Claude's /api/oauth/usage returns:
#   primary   -> the 5-hour window  (window_minutes 300)
#   secondary -> the 7-day window   (window_minutes 10080)
# with used_percent and a unix-seconds resets_at. It is account-global and
# refreshed on every turn, so no network call is needed - the freshest copy
# is simply the last such line in the most recently written session file.

function Get-CodexHome {
    if ($env:CODEX_HOME) { return $env:CODEX_HOME }
    return (Join-Path $env:USERPROFILE '.codex')
}

# Reads a log another process may have open for writing - Codex's or Claude's.
# File.ReadAllLines refuses such a file ("being used by another process"), and
# while it reads it blocks the writer; FileShare.ReadWrite does neither. Returns
# an empty array on any failure, so a locked file is skipped until the next poll.
function Read-SharedLines {
    param([string]$Path)
    try {
        $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open,
                  [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            $sr = New-Object System.IO.StreamReader($fs)
            try { return $sr.ReadToEnd().Split("`n") } finally { $sr.Dispose() }
        } finally { $fs.Dispose() }
    } catch { return @() }
}

function Get-CodexAccount {
    param([string]$CodexDir = (Get-CodexHome))

    $a = [pscustomobject]@{ Name = 'Codex'; Email = $null; Plan = $null }
    try {
        $sessions = Join-Path $CodexDir 'sessions'
        if (-not (Test-Path -LiteralPath $sessions)) { return $a }
        # A freshly started session has no turns yet and so no plan_type line;
        # walk back from the newest until one does.
        $recent = Get-ChildItem -LiteralPath $sessions -Recurse -Filter 'rollout-*.jsonl' -File -ErrorAction SilentlyContinue |
                  Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 5
        $p = $null
        foreach ($f in $recent) {
            $m = [regex]::Matches(((Read-SharedLines $f.FullName) -join "`n"), '"plan_type":\s*"([^"]+)"')
            if ($m.Count) { $p = $m[$m.Count - 1].Groups[1].Value; break }
        }
        if ($p) {
            $a.Plan = switch ($p) {
                'free'       { 'Free' }
                'plus'       { 'Plus' }
                'pro'        { 'Pro' }
                'team'       { 'Team' }
                'business'   { 'Business' }
                'enterprise' { 'Enterprise' }
                'edu'        { 'Edu' }
                default      { (Get-Culture).TextInfo.ToTitleCase($p) }
            }
        }
    } catch { }
    return $a
}

function Get-CodexUsage {
    param(
        [string]$CodexDir = (Get-CodexHome),
        [double]$WindowHours = 5,
        [datetime]$Now = (Get-Date)
    )

    $nowUtc = $Now.ToUniversalTime()

    $result = [pscustomobject]@{
        MainPct     = $null
        MainResets  = $null
        LongPct     = $null
        LongResets  = $null
        MainMinutes     = $WindowHours * 60   # vary by plan: free has one of 30 days
        LongMinutes     = 10080
        Source          = 'none'   # codex | none
        FetchedAgeMin   = $null
        WindowStart     = $null
        WindowTokens    = 0
        WindowBilled    = 0
        WindowCacheRead = 0
        WindowRequests  = 0
    }

    # Default to a rolling window ending now; a live snapshot below replaces it
    # with the real reset time while that time is still in the future.
    $startUtc = $nowUtc.AddHours(-$WindowHours)

    $sessions = Join-Path $CodexDir 'sessions'
    if (-not (Test-Path -LiteralPath $sessions)) {
        $result.WindowStart = $startUtc.ToLocalTime()
        return $result
    }

    $files = Get-ChildItem -LiteralPath $sessions -Recurse -Filter 'rollout-*.jsonl' -File -ErrorAction SilentlyContinue

    # --- newest rate-limit snapshot ---------------------------------------
    # Account-global, so only the last such line matters. Check the few most
    # recently written files and, in each, scan up from the end to its first
    # rate_limits line - that is the file's newest.
    $bestTs = [datetime]::MinValue
    foreach ($f in ($files | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 5)) {
        $lines = @(Read-SharedLines $f.FullName)   # a one-line file comes back as a bare string
        for ($i = $lines.Count - 1; $i -ge 0; $i--) {
            if ($lines[$i] -notmatch '"rate_limits"') { continue }
            $line = $lines[$i]
            if ($line -notmatch '"timestamp":\s*"([^"]+)"') { break }
            $ts = ([datetime]$Matches[1]).ToUniversalTime()
            if ($ts -gt $bestTs) {
                # Which window is which depends on the plan: Plus has a 5h
                # primary and a 7d secondary, Free has a single 30d primary.
                # So sort by window_minutes rather than trusting the slot name:
                # shortest goes in the main (Main*) slot, next in the long.
                $wins = @()
                foreach ($slot in @('primary','secondary')) {
                    $m = [regex]::Match($line, '"' + $slot + '":\s*\{([^}]*)\}')
                    if (-not $m.Success) { continue }
                    $blk = $m.Groups[1].Value
                    if ($blk -notmatch '"used_percent":\s*([\d.]+)') { continue }
                    $pct = [double]$Matches[1]
                    if ($blk -notmatch '"resets_at":\s*(\d+)') { continue }
                    $rst = [datetimeoffset]::FromUnixTimeSeconds([long]$Matches[1]).LocalDateTime
                    $min = 300
                    if ($blk -match '"window_minutes":\s*(\d+)') { $min = [int]$Matches[1] }
                    $wins += [pscustomobject]@{ Pct = $pct; Resets = $rst; Min = $min }
                }
                if ($wins.Count) {
                    $wins = @($wins | Sort-Object Min)
                    $bestTs = $ts
                    $result.Source = 'codex'
                    $result.FetchedAgeMin  = [math]::Round(($nowUtc - $ts).TotalMinutes, 1)
                    $result.MainPct    = $wins[0].Pct
                    $result.MainResets = $wins[0].Resets
                    $result.MainMinutes = $wins[0].Min
                    $result.LongPct = $null; $result.LongResets = $null; $result.LongMinutes = $null
                    if ($wins.Count -gt 1) {
                        $result.LongPct    = $wins[1].Pct
                        $result.LongResets = $wins[1].Resets
                        $result.LongMinutes = $wins[1].Min
                    }
                }
            }
            break   # only the newest rate_limits line in this file
        }
    }

    # Same rule as Claude: trust the reset time while it is in the future;
    # once it has passed the percentage is from an old window, so withhold it
    # and fall back to a rolling window.
    if ($result.MainResets) {
        $rUtc = ([datetime]$result.MainResets).ToUniversalTime()
        if ($rUtc -gt $nowUtc) { $startUtc = $rUtc.AddMinutes(-$result.MainMinutes) }
        else                   { $result.MainPct = $null }
    }
    if ($result.LongResets -and ([datetime]$result.LongResets).ToUniversalTime() -le $nowUtc) {
        $result.LongPct = $null
    }
    $result.WindowStart = $startUtc.ToLocalTime()

    # --- our own token tally from the same logs --------------------------
    # ponytail: sums per-turn last_token_usage deltas; a repeated token_count
    # event would double-count. The percentage above is the authoritative
    # number - this is only the tooltip/detail figure, same caveat as Claude.
    $startLocal = $startUtc.ToLocalTime()
    foreach ($f in ($files | Where-Object { $_.LastWriteTime -ge $startLocal })) {
        $lines = Read-SharedLines $f.FullName
        foreach ($line in $lines) {
            if ($line -notmatch '"type":"token_count"') { continue }
            if ($line -notmatch '"timestamp":\s*"([^"]+)"') { continue }
            $ts = ([datetime]$Matches[1]).ToUniversalTime()
            if ($ts -lt $startUtc) { continue }

            $lu = [regex]::Match($line, '"last_token_usage":\s*\{([^}]*)\}')
            if (-not $lu.Success) { continue }
            $blk = $lu.Groups[1].Value

            $in = 0; $cin = 0; $cw = 0; $out = 0
            if ($blk -match '"input_tokens":\s*(\d+)')              { $in  = [int]$Matches[1] }
            if ($blk -match '"cached_input_tokens":\s*(\d+)')       { $cin = [int]$Matches[1] }
            if ($blk -match '"cache_write_input_tokens":\s*(\d+)')  { $cw  = [int]$Matches[1] }
            if ($blk -match '"output_tokens":\s*(\d+)')             { $out = [int]$Matches[1] }

            # Codex's input_tokens includes the cached part; subtract it so
            # "billed" lines up with Claude's (input + output + cache writes).
            $billed = [math]::Max(0, $in - $cin) + $cw + $out
            $result.WindowBilled    += $billed
            $result.WindowCacheRead += $cin
            $result.WindowTokens    += ($billed + $cin)
            $result.WindowRequests++
        }
    }

    return $result
}

function Format-Tokens {
    param([double]$N)
    if ($N -ge 1000000) { return ('{0:0.0}M' -f ($N / 1000000)) }
    if ($N -ge 1000)    { return ('{0:0.0}k' -f ($N / 1000)) }
    return [string][int]$N
}

if ($MyInvocation.InvocationName -ne '.') {
    Get-ClaudeAccount | Format-List
    Get-ClaudeUsage | Format-List
    Get-CodexAccount | Format-List
    Get-CodexUsage | Format-List
}
