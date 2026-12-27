# Checks the context-menu mechanics widget.ps1 depends on, using its real
# helpers. Two things here are easy to get wrong and silent when wrong:
#
#   - WPF MenuItem has no radio mode, so an opacity group behaves like
#     checkboxes unless the siblings are cleared on every click.
#   - A scriptblock with GetNewClosure() runs against a cloned scope. It cannot
#     see $script: variables assigned by its creator, nor functions defined
#     inside the enclosing function. Shared state has to travel by reference.
#
# Run:  powershell -File test-menu.ps1

# Without this an error while evaluating a Check argument kills that one line
# and lets the run finish with "all checks passed" having silently skipped it.
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
. (Join-Path $PSScriptRoot 'widget.ps1')

# Dot-sourcing drags in widget.ps1's own -Skin / -Tool parameters, empty and
# still carrying their ValidateSet. GetNewClosure() snapshots every visible
# variable and re-applies that attribute, which then rejects the empty value.
# Drop them.
Remove-Variable Skin, Tool -ErrorAction SilentlyContinue

$state = @{ Items = @(); Chose = $null }
$menu = New-Object System.Windows.Controls.ContextMenu

foreach ($v in @(0.55, 0.75, 0.92, 1.0)) {
    $val = $v
    $mi = Add-MenuItem $menu "Opacity $val" ({
        param($item, $e)
        Set-OnlyChecked $state.Items $item
        $state.Chose = $val
    }.GetNewClosure())
    $mi.IsCheckable = $true
    $mi.IsChecked = ($val -eq 0.92)
    $state.Items += $mi
}

$fail = @()
function Check($n, $a, $e) {
    if ($a -ne $e) { $script:fail += "$n : expected $e, got $a" } else { Write-Host "ok   $n = $a" }
}

function Click($mi) {
    $mi.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.MenuItem]::ClickEvent)))
}

Check 'menu built'    $menu.Items.Count 4
Check 'starts on one' (@($state.Items | Where-Object IsChecked).Count) 1

Click $state.Items[0]
Check 'handler ran, shared state visible' $state.Chose 0.55
Check 'exactly one checked'               (@($state.Items | Where-Object IsChecked).Count) 1
Check 'clicked one is checked'            $state.Items[0].IsChecked $true
Check 'starting one cleared'              $state.Items[2].IsChecked $false

# The real bug this guards: without Set-OnlyChecked a second click leaves two
# opacities selected at once.
Click $state.Items[3]
Check 'still exactly one checked' (@($state.Items | Where-Object IsChecked).Count) 1
Check 'second click wins'         $state.Items[3].IsChecked $true
Check 'first click cleared'       $state.Items[0].IsChecked $false
Check 'value followed the click'  $state.Chose 1.0

Add-Separator $menu
Check 'separator added' $menu.Items.Count 5

# --- event handler argument binding -----------------------------------------
# A scriptblock wired to an event is handed (sender, args) positionally, so a
# typed parameter gets the sender - a DispatcherTimer, say - and the cast throws
# inside the handler, where nothing surfaces it. That is how the widget's
# auto-sync and Sync now both died while the widget went on looking healthy: the
# cache stopped refreshing, the session window rolled over, and the percentage
# went grey until a restart. Handlers take no parameters; a wrapper passes the
# real argument on.
$seen = @{ Typed = 'never ran'; Wrapped = 'never ran' }

$typedHandler = { param([int]$MinAgeSeconds) $seen.Typed = "ran $MinAgeSeconds" }.GetNewClosure()
$innerWork    = { param([int]$MinAgeSeconds) $seen.Wrapped = "ran $MinAgeSeconds" }.GetNewClosure()
$wrapped      = { & $innerWork 60 }.GetNewClosure()

# What an event does to a typed handler, without needing a dispatcher for it.
$timerLike = New-Object System.Windows.Threading.DispatcherTimer
try { $typedHandler.Invoke($timerLike, $null) } catch { }
Check 'typed handler never runs' $seen.Typed 'never ran'

# The wrapper, driven by a real tick.
$t = New-Object System.Windows.Threading.DispatcherTimer
$t.Interval = [timespan]::FromMilliseconds(50)
$t.Add_Tick($wrapped)
$t.Add_Tick({
    $t.Stop()
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown()
}.GetNewClosure())
$t.Start()
try { [System.Windows.Threading.Dispatcher]::Run() } catch { }

Check 'wrapped handler runs on tick' $seen.Wrapped 'ran 60'

# --- saved position ----------------------------------------------------------
# A monitor left of the main one has negative coordinates; only -1/-1 is unset.
Check 'left monitor is a position' (Test-Placed @{ left = -1200; top = 300 }) $true
Check 'upper monitor is a position' (Test-Placed @{ left = 40; top = -900 })  $true
Check '-1/-1 is not placed'        (Test-Placed @{ left = -1; top = -1 })     $false

# --- former skins ------------------------------------------------------------
$c = @{ skin = ''; claude = $true; codex = $false }
Set-Skin $c 'simple2'
Check 'old skin opens a size'       $c.skin 'small'
Check 'old skin keeps the ticks'    $c.codex $false
Set-Skin $c 'border-both'
Check 'old both-skin ticks both'    "$($c.skin) $($c.codex)" 'normal True'
Set-Skin $c 'mine'
Check 'own skin name kept'          $c.skin 'mine'

# --- wording -----------------------------------------------------------------
# Expected text is built from strings.json, since this file is ASCII too.
function T($key, $value) { return $Text.$key -f $value }
Check 'span floors hours'   (Format-Span 214.6) "$(T hour 3) $(T minute 34)"
Check 'span floors at .5'   (Format-Span 90)    "$(T hour 1) $(T minute 30)"
Check 'span 59m'            (Format-Span 59.8)  (T minute 59)
Check 'span whole hour'     (Format-Span 300)   (T hour 5)
Check 'span days'           (Format-Span (6 * 1440 + 300)) "$(T day 6) $(T hour 5)"
Check 'span whole days'     (Format-Span 43200) (T day 30)
Check 'span just under 1d'  (Format-Span 1439)  "$(T hour 23) $(T minute 59)"
Check 'span under a minute' (Format-Span 0.4)   $Text.underMinute
Check 'ago short'           (Format-Ago 2649)   (T ago (T day 1))
Check 'ago now'             (Format-Ago 0.2)    $Text.justNow
Check 'sync ok says nothing' (Get-SyncText 'ok') ''
Check 'sync expired token'  (Get-SyncText 'token expired - run claude') $Text.syncExpired
Check 'sync http 500'       (Get-SyncText 'http 500') $Text.syncFailed

# --- pace and state ------------------------------------------------------------
$now = Get-Date '2026-09-09T12:00:00'
function U($Pct, $LeftMin, $LongPct = 10, $LongLeftMin = 5000, $Age = 1, $Source = 'live') {
    return [pscustomobject]@{
        MainPct = $Pct; MainResets = $(if ($null -ne $LeftMin) { $now.AddMinutes($LeftMin) }); MainMinutes = 300
        LongPct = $LongPct; LongResets = $now.AddMinutes($LongLeftMin); LongMinutes = 10080
        Source = $Source; FetchedAgeMin = $Age; WindowBilled = 0; WindowCacheRead = 0; WindowRequests = 0 }
}
function View($usage, $tool = 'claude', $sync = '') { return Get-UsageView $tool $usage $sync $now }
$config.warnPct = 70; $config.dangerPct = 90; $config.syncSeconds = 300; $config.autoSync = $true

$v = View (U 78 112)      # 188 of 300 minutes gone: 188 * 22 / 78 = 53 left
Check 'runs out in 53m'     $v.Note (T noteRunsOut (T minute 53))
Check 'tick at time gone'   ([math]::Round($v.Tick, 2)) 0.63
Check 'over 70 warns'       $v.Word $Text.warn
$v = View (U 42 134)
Check 'slower than time'    "$($v.Word) $($v.Note)" "$($Text.ok) $($Text.noteSlow)"
Check 'under 70 but too fast warns' (View (U 50 240)).Word $Text.warn
Check 'first tenth: no guess' (View (U 5 295)).Note $Text.noteEarly
Check 'over 90 is danger'   (View (U 94 40)).Level 2
Check 'limit reached'       (View (U 100 40)).Word $Text.full
$v = View (U 0 $null)
Check 'no window is idle'   "$($v.Word) $($v.Main)" "$($Text.idle) 0%"
$v = View (U 42 134 -Age 120)
Check 'stale says its age'  $v.Word (T staleValue (T hour 2))
Check 'stale has no tick'   $v.Tick $null
Check 'stale gives the reason' (View (U 42 134 -Age 120) 'claude' 'http 429').Note $Text.syncBusy
$v = View (U $null -5)
Check 'rolled over: no number' "$($v.Main) $($v.Word)" "-- $($Text.checking)"
Check 'rolled over, sync failing' (View (U $null -5) 'claude' 'http 500').Word $Text.none
Check 'codex rolled over is idle' (View (U $null -5 -Source codex -Age 900) 'codex').Word $Text.idle
Check 'codex never stale'   (View (U 42 134 -Source codex -Age 900) 'codex').Word $Text.ok
Check 'nothing read yet'    (View (U $null $null -Age $null -Source none)).Word $Text.none
Check 'long window judged too' (View (U 10 134 95 5000)).LongLevel 2

# --- nothing clips -----------------------------------------------------------
# Every size at its widest: three-digit percentages, longest status and times.
$inf = New-Object System.Windows.Size ([double]::PositiveInfinity), ([double]::PositiveInfinity)
foreach ($s in $Skins) {
    $w = Read-Skin (Join-Path $PSScriptRoot "skins\$s.xaml")
    $root = $w.FindName('Root')
    Set-Text $w.FindName('TxtTool') 'Claude'
    Set-Text $w.FindName('TxtWindow') "Claude $(T day 30)"
    Set-Text $w.FindName('TxtMain') '100%'
    Set-Text $w.FindName('TxtState') (T staleValue (T hour 23))
    Set-Text $w.FindName('TxtReset') (T resetsIn (Format-Span 299))
    Set-Text $w.FindName('TxtNote') (T noteRunsOut (Format-Span 299))
    Set-Text $w.FindName('TxtLongWindow') (T day 30)
    Set-Text $w.FindName('TxtLong') '100%'
    Set-Text $w.FindName('TxtLongReset') (T resetsIn (Format-Span 42000))
    $root.Measure($inf)
    Check "$s fits at its widest" ($root.DesiredSize.Width -le $w.Width) $true
    # A left and a right text share one cell, so overlap needs its own check.
    $overlap = 0
    $queue = New-Object System.Collections.Queue; $queue.Enqueue($root)
    while ($queue.Count) {
        $node = $queue.Dequeue()
        foreach ($ch in [System.Windows.LogicalTreeHelper]::GetChildren($node)) { if ($ch -is [System.Windows.UIElement]) { $queue.Enqueue($ch) } }
        if ($node -isnot [System.Windows.Controls.Grid] -or $node.ColumnDefinitions.Count -or $node.Children[0] -is [System.Windows.Controls.Border]) { continue }
        $sum = 0; foreach ($ch in $node.Children) { $sum += $ch.DesiredSize.Width }
        if ($sum + 8 -gt $w.Width - 12 - 32) { $overlap++ }   # less outer margin and padding
    }
    Check "$s texts do not overlap" $overlap 0
}

# --- background reading ------------------------------------------------------
# Handing work over must return at once, and a sync asked for while busy waits
# its turn. An empty home keeps this offline: no credentials, so no call.
$home0 = $env:USERPROFILE
$env:USERPROFILE = Join-Path $env:TEMP ('claudmon-menu-' + [guid]::NewGuid().ToString('N'))
try {
    $worker = @{ Shell = $null; Async = $null; Last = @{}; PendingSync = -1 }
    Start-UsageWork $worker @('claude') 5
    Check 'work runs in background' ($null -ne $worker.Async) $true
    Start-UsageWork $worker @('claude') 5 300
    Start-UsageWork $worker @('claude') 5 0
    Check 'busy: soonest sync queued' $worker.PendingSync 0
    $reply = $null
    $until = (Get-Date).AddSeconds(20)
    while (-not $reply -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 50; $reply = Receive-UsageWork $worker }
    Check 'reply arrives'        ($null -ne $reply) $true
    Check 'plain read never syncs' $reply.Status $null
    Check 'usage kept for redraw' $worker.Last['claude'].MainMinutes 300
    Check 'worker free again'    $worker.Async $null
} finally { $env:USERPROFILE = $home0 }

if ($fail.Count) {
    Write-Host ''
    $fail | ForEach-Object { Write-Host "FAIL $_" -ForegroundColor Red }
    exit 1
}
Write-Host "`nall checks passed" -ForegroundColor Green
