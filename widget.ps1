# ClaudMonWidget - translucent always-on-top Claude Code usage widget.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File widget.ps1
#   powershell ... -File widget.ps1 -Skin detail
#
# Drag to move. Right-click for the menu. Position, size and opacity are saved
# to config.json next to this script.
#
# Kept ASCII on purpose: PowerShell 5.1 reads a BOM-less script as ANSI, so any
# non-ASCII string here would come out mangled. Korean lives in the XAML and in
# strings.json, both read as UTF-8 explicitly.

param(
    [string]$Skin,   # small, normal, detail, or the name of your own skins\*.xaml
    [ValidateSet('claude','codex','both')]
    [string]$Tool
)

Set-StrictMode -Version 2.0
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

# test-menu.ps1 dot-sources this file for its helpers. It must not take the
# single-instance lock and must not open a window.
$Standalone = ($MyInvocation.InvocationName -ne '.')

# One widget per user. The Claude Code hook fires on every session start, so
# without this a day's work leaves a stack of widgets on top of each other, and
# the one on top may be an old instance showing an old reset time.
if ($Standalone) {
    $mutex = New-Object System.Threading.Mutex($false, 'Local\ClaudMonWidget')
    if (-not $mutex.WaitOne(0)) { exit 0 }
}

. (Join-Path $PSScriptRoot 'usage.ps1')

$ConfigPath = Join-Path $PSScriptRoot 'config.json'

$Text = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'strings.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json

# The sizes in the right-click menu, in order. Each is skins\<name>.xaml.
$Skins = @('small','normal','detail')

# Former skins and the size that replaced each. A config.json or a shortcut
# naming one still opens the nearest thing.
$RetiredSkins = @{
    'simple1'            = 'small'
    'simple2'            = 'small'
    'border1'            = 'normal'
    'border2'            = 'normal'
    'border-both'        = 'normal'
    'border-both-noweek' = 'normal'
    'detail-both'        = 'detail'
}

$DefaultConfig = @{
    claude      = $true     # show Claude's usage
    codex       = $false    # show Codex's usage (both ticked: stacked)
    background  = 'solid'   # solid | clear - the skin's panel, or text only
    skin        = 'normal'
    opacity     = 0.92
    left        = -1        # both -1 means "not placed yet"; negatives are
    top         = -1        # otherwise real: a monitor left of or above the main one
    topmost     = $true
    pollSeconds = 5         # re-read local files
    syncSeconds = 300       # ask Anthropic for fresh utilization
    autoSync    = $true
    windowHours = 5
    warnPct     = 70
    dangerPct   = 90
}

function Set-Skin($c, [string]$name) {
    if ($RetiredSkins.ContainsKey($name)) {
        if ($name -like '*-both*') { $c.claude = $true; $c.codex = $true }
        $name = $RetiredSkins[$name]
    }
    $c.skin = $name
}

function Read-Config {
    $c = $DefaultConfig.Clone()
    if (Test-Path -LiteralPath $ConfigPath) {
        try {
            $json = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($k in @($c.Keys)) {
                $p = $json.PSObject.Properties[$k]
                if ($p -and $null -ne $p.Value) { $c[$k] = $p.Value }
            }
            # Older configs had one "tool" choice instead of two ticks.
            $old = $json.PSObject.Properties['tool']
            if ($old -and -not $json.PSObject.Properties['claude']) {
                $c.claude = ($old.Value -ne 'codex')
                $c.codex  = ($old.Value -eq 'codex')
            }
        } catch { }   # a corrupt config should not stop the widget starting
        Set-Skin $c $c.skin
    }
    return $c
}

function Write-Config($c) {
    try {
        [pscustomobject]$c | ConvertTo-Json | Set-Content -LiteralPath $ConfigPath -Encoding UTF8
    } catch { }
}

$config = Read-Config
if ($Skin) { Set-Skin $config $Skin }
if ($Tool) {
    $config.claude = ($Tool -ne 'codex')
    $config.codex  = ($Tool -ne 'claude')
}
if ($config.background -ne 'solid') { $config.background = 'clear' }
$config.claude = [bool]$config.claude
$config.codex  = [bool]$config.codex
if (-not $config.claude -and -not $config.codex) { $config.claude = $true }   # never show nothing

function Test-Placed($c) { return -not ($c.left -eq -1 -and $c.top -eq -1) }

# Reading the logs takes the best part of a second and a sync can wait 15 on the
# network, so both run in a background runspace. On the UI thread they froze
# dragging and the menu. One job at a time; Last keeps the latest usage per
# tool, so a skin switch has something to draw at once.
$UsageWorker = @{ Shell = $null; Async = $null; Last = @{}; PendingSync = -1 }

# $SyncMinAge: -1 only reads local files, 0 or more syncs first (see
# Sync-ClaudeUsage -MinAgeSeconds). While busy, a sync is queued and a plain
# read is dropped - the next poll does the same thing.
function Start-UsageWork($worker, [string[]]$tools, [double]$windowHours, [int]$syncMinAge = -1) {
    if ($worker.Async) {
        if ($syncMinAge -ge 0 -and ($worker.PendingSync -lt 0 -or $syncMinAge -lt $worker.PendingSync)) {
            $worker.PendingSync = $syncMinAge
        }
        return
    }
    if (-not $worker.Shell) {
        $worker.Shell = [powershell]::Create()
        $worker.Shell.Runspace = [runspacefactory]::CreateRunspace()
        $worker.Shell.Runspace.Open()
    }
    $worker.Shell.Commands.Clear()
    $worker.Shell.AddScript({
        param($path, $tools, $windowHours, $syncMinAge)
        if (-not (Test-Path function:Get-ClaudeUsage)) { . $path }   # Get-Command would scan every module
        $out = @{ Status = $null; Usage = @{} }
        if ($syncMinAge -ge 0) { $out.Status = Sync-ClaudeUsage -MinAgeSeconds $syncMinAge }
        foreach ($t in $tools) {
            try {
                if ($t -eq 'codex') { $out.Usage[$t] = Get-CodexUsage -WindowHours $windowHours }
                else                { $out.Usage[$t] = Get-ClaudeUsage -WindowHours $windowHours }
            } catch { $out.Usage[$t] = $null }
        }
        $out
    }.ToString()).AddArgument((Join-Path $PSScriptRoot 'usage.ps1')).AddArgument($tools).AddArgument($windowHours).AddArgument($syncMinAge) | Out-Null
    $worker.Async = $worker.Shell.BeginInvoke()
}

# The finished job's @{ Status; Usage }, or $null while there is none.
function Receive-UsageWork($worker) {
    if (-not $worker.Async -or -not $worker.Async.IsCompleted) { return $null }
    $out = $null
    try { $out = @($worker.Shell.EndInvoke($worker.Async))[-1] } catch { }
    $worker.Async = $null
    if ($out -isnot [hashtable]) { $out = @{ Status = 'read failed'; Usage = @{} } }
    foreach ($t in $out.Usage.Keys) { $worker.Last[$t] = $out.Usage[$t] }
    return $out
}

function Get-Account([string]$Name) {
    if ($Name -eq 'codex') { return Get-CodexAccount }
    return Get-ClaudeAccount
}

function Read-Skin([string]$path) {
    [xml]$xaml = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
    return [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
}

# Panel behind the numbers. "solid" is the skin's own panel. "clear" drops it:
# the text floats on the wallpaper and a tight shadow carries legibility.
# #01 alpha rather than transparent: a fully transparent element stops
# receiving the mouse, and with it dragging and the right-click menu.
function Set-PanelBackground($root, [string]$mode) {
    if (-not $root) { return }
    if (-not $root.PSObject.Properties['SkinBackground']) {
        $root | Add-Member -NotePropertyName SkinBackground -NotePropertyValue $root.Background
    }

    # Grey secondary text is tuned for a dark panel. Without one it disappears
    # on a light wallpaper, so clear mode turns every neutral grey text white;
    # coloured text is left alone.
    $white = [System.Windows.Media.Brushes]::White
    $queue = New-Object System.Collections.Queue
    $queue.Enqueue($root)
    while ($queue.Count) {
        $node = $queue.Dequeue()
        if ($node -is [System.Windows.Controls.TextBlock]) {
            if (-not $node.PSObject.Properties['SkinForeground']) {
                $node | Add-Member -NotePropertyName SkinForeground -NotePropertyValue $node.Foreground
            }
            $fg = $node.SkinForeground
            $grey = ($fg -is [System.Windows.Media.SolidColorBrush]) -and
                    ([math]::Max([math]::Abs([int]$fg.Color.R - $fg.Color.G), [math]::Abs([int]$fg.Color.G - $fg.Color.B)) -lt 24)
            if ($mode -ne 'solid' -and $grey) { $node.Foreground = $white } else { $node.Foreground = $fg }
        }
        foreach ($ch in [System.Windows.LogicalTreeHelper]::GetChildren($node)) {
            if ($ch -is [System.Windows.DependencyObject]) { $queue.Enqueue($ch) }
        }
    }

    $inner = $null
    if ($root -is [System.Windows.Controls.Border]) { $inner = $root.Child }
    if ($mode -eq 'solid') {
        $root.Background = $root.SkinBackground
        $root.Effect = $null
        if ($inner) { $inner.Effect = $null }
        return
    }
    $root.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#01000000')
    # One soft shadow is too faint to hold white text up on a white
    # wallpaper. Two stacked ones - a tight dark outline on the content,
    # then a wider glow over that - give every glyph a solid dark rim.
    $root.Effect = New-Object System.Windows.Media.Effects.DropShadowEffect -Property @{
        Color = [System.Windows.Media.Colors]::Black; BlurRadius = 9; ShadowDepth = 0; Opacity = 1.0 }
    if ($inner) {
        $inner.Effect = New-Object System.Windows.Media.Effects.DropShadowEffect -Property @{
            Color = [System.Windows.Media.Colors]::Black; BlurRadius = 4; ShadowDepth = 0; Opacity = 1.0 }
    }
}

# --- wording ------------------------------------------------------------------
# A length of time as Korean text, at whatever scale reads best: "2h 13m" for a
# 5-hour window, "3d 9h" for a 7-day one. -Short keeps the biggest unit only.
# Floor, not [int]: PowerShell's [int] cast rounds, so 3h34m came out as 4h34m -
# an hour more budget than you have.
function Format-Span($Minutes, [switch]$Short) {
    $m = [int][math]::Floor([double]$Minutes)
    if ($m -lt 1) { return $Text.underMinute }
    if ($m -ge 1440) {
        $big = $Text.day -f [int][math]::Floor($m / 1440)
        $rest = [int][math]::Floor(($m % 1440) / 60); $small = $Text.hour -f $rest
    } elseif ($m -ge 60) {
        $big = $Text.hour -f [int][math]::Floor($m / 60)
        $rest = $m % 60; $small = $Text.minute -f $rest
    } else { return $Text.minute -f $m }
    if ($Short -or $rest -eq 0) { return $big }
    return "$big $small"
}

function Format-Ago($Minutes) {
    if ($null -eq $Minutes) { return $Text.none }
    if ($Minutes -lt 1)     { return $Text.justNow }
    return $Text.ago -f (Format-Span $Minutes -Short)
}

# Sync-ClaudeUsage's status codes as something a person can act on.
function Get-SyncText([string]$Status) {
    switch -Wildcard ($Status) {
        ''              { return '' }
        'ok'            { return '' }
        'token expired*' { return $Text.syncExpired }
        'http 401'      { return $Text.syncExpired }
        'no *'          { return $Text.syncSignIn }
        'http 429'      { return $Text.syncBusy }
        'unrecognized*' { return $Text.syncUnreadable }
        'read failed'   { return $Text.readFailed }
    }
    return $Text.syncFailed
}

# Fill a skin's name/plan elements from an account object.
function Set-AccountText([string]$tool, $acct, $userEl, $planEl) {
    if ($userEl) {
        $who = $acct.Name
        if (-not $who) { $who = $acct.Email }
        if (-not $who) { $who = $Text.notSignedIn }
        $userEl.Text = $who
        if ($acct.Email) { $userEl.ToolTip = $acct.Email }
    }
    if ($planEl) {
        # Codex has no account name, so its name line already says "Codex".
        $planEl.Text = $(if ($tool -eq 'claude') { "Claude $($acct.Plan)".Trim() } else { [string]$acct.Plan })
    }
}

# --- what to show ---------------------------------------------------------------
# Levels: -1 nothing current to judge, 0 fine, 1 warn, 2 danger.
$LevelColors = @{ -1 = '#A3AEBD'; 0 = '#5CC8B0'; 1 = '#F2B84B'; 2 = '#FF8A75' }

# How far into its window we are (0-1), and how many minutes until the limit at
# the average speed so far - $null when it lasts until the reset. Withheld for
# the first tenth of a window: one early request would "run out" in minutes.
function Get-Pace($pct, $resets, $minutes, [datetime]$now) {
    $pace = @{ Elapsed = $null; RunsOut = $null }
    if (-not $resets -or -not $minutes) { return $pace }
    $left = (([datetime]$resets) - $now).TotalMinutes
    if ($left -le 0) { return $pace }
    $pace.Elapsed = [math]::Max(0.0, 1 - $left / $minutes)
    if ($null -ne $pct -and $pct -gt 0 -and $pct -lt 100 -and $pace.Elapsed -ge 0.1) {
        $until = $pace.Elapsed * $minutes * (100 - $pct) / $pct
        if ($until -lt $left) { $pace.RunsOut = $until }
    }
    return $pace
}

function Get-Level($pct, $pace) {
    if ($null -eq $pct)             { return -1 }
    if ($pct -ge $config.dangerPct) { return 2 }
    if ($pct -ge $config.warnPct -or $null -ne $pace.RunsOut) { return 1 }
    return 0
}

function Get-LevelWord($pct, [int]$level) {
    if ($pct -ge 100) { return $Text.full }
    return @($Text.ok, $Text.warn, $Text.danger)[$level]
}

# One tool's usage turned into everything a skin can show. No WPF in here, so
# test-menu.ps1 can check each state. $sync is the last failed sync's status,
# '' when it worked.
function Get-UsageView([string]$tool, $usage, [string]$sync, [datetime]$now = (Get-Date)) {
    $v = @{
        Name = $(if ($tool -eq 'codex') { 'Codex' } else { 'Claude' })
        Window = Format-Span $usage.MainMinutes
        Main = '--'; Pct = $null; Tick = $null; Level = -1; Word = ''; Reset = ''; Note = ''
        LongWindow = $null; LongPct = $null; LongTick = $null; LongLevel = -1; LongWord = ''
        LongReset = ''; LongNote = ''
    }
    $pct = $usage.MainPct
    $pace = Get-Pace $pct $usage.MainResets $usage.MainMinutes $now
    if ($null -ne $pace.Elapsed) {
        $v.Reset = $Text.resetsIn -f (Format-Span (([datetime]$usage.MainResets) - $now).TotalMinutes)
    }

    # Stale = the server numbers stopped arriving (expired token, no network).
    # Codex is left out: its numbers only move when you use it, so an old
    # snapshot is still the current one.
    $stale = ($tool -ne 'codex') -and
             (($null -eq $usage.FetchedAgeMin) -or ($usage.FetchedAgeMin -gt [math]::Max(15, 3 * [double]$config.syncSeconds / 60)))
    $waiting = Get-SyncText $sync
    if (-not $waiting) { $waiting = $(if ($config.autoSync) { $Text.noteChecking } else { $Text.noteStaleManual }) }

    if ($usage.Source -eq 'none' -or ($null -eq $pct -and -not $usage.MainResets)) {
        $v.Word = $Text.none
        $v.Note = Get-SyncText $sync
        if (-not $v.Note) { $v.Note = $Text.noteNone -f $(if ($tool -eq 'codex') { 'Codex' } else { 'Claude Code' }) }
    } elseif ($null -eq $pct -and $tool -ne 'codex') {
        # The window rolled over and the new one's number has not arrived. An
        # old percentage must never pass for a current one, so show none.
        $v.Word = $(if (Get-SyncText $sync) { $Text.none } else { $Text.checking })
        $v.Note = $waiting
    } elseif ($null -eq $pct -or (-not $usage.MainResets -and -not $stale)) {
        # No window running. Codex logs every turn, so nothing logged since its
        # reset means the same thing.
        $v.Pct = [double]$pct
        $v.Word = $Text.idle
        $v.Reset = $Text.noSession
        $v.Note = $Text.noteIdle -f $v.Window
    } elseif ($stale) {
        $v.Pct = $pct
        $v.Word = $(if ($null -eq $usage.FetchedAgeMin) { $Text.oldValue }
                    else { $Text.staleValue -f (Format-Span $usage.FetchedAgeMin -Short) })
        $v.Note = $waiting
    } else {
        $v.Pct = $pct
        $v.Tick = $pace.Elapsed
        $v.Level = Get-Level $pct $pace
        $v.Word = Get-LevelWord $pct $v.Level
        $v.Note = $(if ($pct -ge 100) { $Text.noteFull }
                    elseif ($null -ne $pace.RunsOut) { $Text.noteRunsOut -f (Format-Span $pace.RunsOut) }
                    elseif ($pace.Elapsed -lt 0.1) { $Text.noteEarly }
                    else { $Text.noteSlow })
    }
    if ($null -ne $v.Pct) { $v.Main = '{0:0}%' -f $v.Pct }

    if ($usage.LongMinutes) {
        $v.LongWindow = Format-Span $usage.LongMinutes
        $v.LongPct = $usage.LongPct
        if ($null -ne $v.LongPct) {
            $pace = Get-Pace $v.LongPct $usage.LongResets $usage.LongMinutes $now
            if ($null -ne $pace.Elapsed) {
                $v.LongReset = $Text.resetsIn -f (Format-Span (([datetime]$usage.LongResets) - $now).TotalMinutes)
            }
            if (-not $stale) {
                $v.LongTick = $pace.Elapsed
                $v.LongLevel = Get-Level $v.LongPct $pace
                $v.LongWord = Get-LevelWord $v.LongPct $v.LongLevel
                if ($null -ne $pace.RunsOut) { $v.LongNote = $Text.noteRunsOut -f (Format-Span $pace.RunsOut) }
            }
        }
    }
    return $v
}

function Get-UsageTip($v, $usage) {
    $lines = @((@("$($v.Name)  $($Text.tipUsed -f $v.Window, $v.Main)", $v.Reset, $v.Note) | Where-Object { $_ }) -join ', ')
    if ($v.LongWindow) {
        $long = $(if ($null -ne $v.LongPct) { '{0:0}%' -f $v.LongPct } else { '--' })
        $lines += (@(($Text.tipUsed -f $v.LongWindow, $long), $v.LongReset, $v.LongNote) | Where-Object { $_ }) -join ', '
    }
    $lines += $Text.tipTokens -f (Format-Tokens $usage.WindowBilled), (Format-Tokens $usage.WindowCacheRead), $usage.WindowRequests
    if ($null -ne $usage.FetchedAgeMin) { $lines += $Text.tipUpdated -f (Format-Ago $usage.FetchedAgeMin) }
    return $lines -join "`n"
}

# --- putting it into elements; a skin may leave any of them out ---
function Set-Text($element, [string]$value) { if ($element) { $element.Text = $value } }

function Set-Bar($track, $fill, $tick, $pct, $elapsed, [string]$hex) {
    if (-not $track) { return }
    $w = $track.ActualWidth   # 0 until the first layout; drawn again after it
    if ($fill) {
        $fill.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString($hex)
        $fill.Width = $w * [math]::Min(1.0, [double]$pct / 100)
    }
    if ($tick) {
        $tick.Visibility = $(if ($null -eq $elapsed) { 'Collapsed' } else { 'Visible' })
        $tick.Margin = New-Object System.Windows.Thickness ([math]::Max(0, $w * [double]$elapsed - 1)), 0, 0, 0
    }
}

# These live at script level rather than inside Show-Widget: a scriptblock
# with GetNewClosure() runs against a cloned scope that cannot see functions
# defined inside the enclosing function, but does see script-level ones.
function Add-MenuItem($menu, $header, $action) {
    $mi = New-Object System.Windows.Controls.MenuItem
    $mi.Header = $header
    $mi.Add_Click($action)
    $menu.Items.Add($mi) | Out-Null
    return $mi
}

function Add-Separator($menu) {
    $menu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
}

# WPF MenuItem has no radio mode: IsCheckable only toggles, so a group of them
# behaves like independent checkboxes. Clearing the siblings on click is what
# makes a set mutually exclusive.
function Set-OnlyChecked($group, $chosen) {
    foreach ($mi in $group) { $mi.IsChecked = [bool]($mi -eq $chosen) }
}

# --- build one window from a skin file -------------------------------------
# Returns $true to keep running (skin switch), $false to exit for good.
function Show-Widget([string]$skinName) {

    $xamlPath = Join-Path $PSScriptRoot ("skins\$skinName.xaml")
    if (-not (Test-Path -LiteralPath $xamlPath)) {
        # A config.json written by an older version names a skin that no longer
        # exists. Falling back beats refusing to start over a cosmetic setting.
        $skinName = $DefaultConfig.skin
        $config.skin = $skinName
        $xamlPath = Join-Path $PSScriptRoot ("skins\$skinName.xaml")
        if (-not (Test-Path -LiteralPath $xamlPath)) { throw "skin not found: $xamlPath" }
    }

    $win = Read-Skin $xamlPath

    $win.Opacity = [double]$config.opacity
    $win.WindowStartupLocation = 'Manual'
    $win.Topmost = [bool]$config.topmost
    if (Test-Placed $config) {
        $win.Left = $config.left
        $win.Top  = $config.top
    } else {
        # Off-screen until ContentRendered can measure the skin and place it in
        # the bottom-right corner, so the first frame does not flash mid-screen.
        $win.Left = -10000
        $win.Top  = -10000
    }

    # Skins are free to omit any of these; every use is null-guarded.
    $usageNames = @('TxtTool','TxtWindow','TxtState','TxtMain','TxtUsed','TxtReset','TxtNote',
                    'BarTrack','BarFill','BarTick',
                    'LongGroup','TxtLongWindow','TxtLong','TxtLongReset','LongTrack','LongFill','LongTick',
                    'TxtUser','TxtPlan','TxtTokens','TxtRequests','TxtUpdated')
    function Get-SkinUi($w) {
        $h = @{ Root = $w.FindName('Root') }
        foreach ($n in $usageNames) { $h[$n] = $w.FindName($n) }
        return $h
    }

    $tools = @()
    if ($config.claude) { $tools += 'claude' }
    if ($config.codex)  { $tools += 'codex' }

    # One block per ticked tool. With two, the skin is loaded a second time and
    # both copies' content moves into one stack in the first window. Element
    # lookups happen before the move, against each copy's own name scope.
    $blocks = @()
    $first = $true
    foreach ($t in $tools) {
        $w = $win
        if (-not $first) { $w = Read-Skin $xamlPath }
        $blocks += @{ Tool = $t; Ui = (Get-SkinUi $w); Win = $w }
        $first = $false
    }
    if ($blocks.Count -gt 1) {
        $first = $blocks[0].Ui.Root
        if ($first.Tag -eq 'rows') {
            # One shared panel, one row per tool.
            foreach ($blk in $blocks[1..($blocks.Count - 1)]) {
                $content = $blk.Ui.Root.Child
                $blk.Ui.Root.Child = $null
                $blk.Ui.Root = $null
                $content.Margin = '0'
                $first.Child.Children.Add($content) | Out-Null
            }
        } else {
            $stack = New-Object System.Windows.Controls.StackPanel
            foreach ($blk in $blocks) {
                $content = $blk.Win.Content
                $blk.Win.Content = $null
                $stack.Children.Add($content) | Out-Null
            }
            $win.Content = $stack
        }
    }
    foreach ($blk in $blocks) {
        Set-PanelBackground $blk.Ui.Root $config.background
        # The account does not change while the widget runs, so read it once.
        Set-AccountText $blk.Tool (Get-Account $blk.Tool) $blk.Ui.TxtUser $blk.Ui.TxtPlan
    }
    $hasClaude = [bool]$config.claude

    # Everything the event handlers below have to share and mutate lives here.
    # A closure captures the hashtable reference, so writes through it are seen
    # by everyone; $script: variables are not, because GetNewClosure() runs the
    # handler against a cloned scope with its own script-level storage.
    $state = @{
        Relaunch      = $false
        SyncNote      = ''
        SyncTimer     = $null
        ReplyTimer    = $null    # runs while the background read is out
        BgItems       = @()
        SizeItems     = @()
        OpacityItems  = @()
        WindowExpired = $false   # the cached window has rolled over; re-sync
    }

    # --- drag ---
    # DragMove throws if the button is already released by the time it runs.
    $win.Add_MouseLeftButtonDown({ try { $win.DragMove() } catch { } }.GetNewClosure())

    # --- put one view into one block of elements ---------------------------
    $renderUsage = {
        param($v, $usage, $ui)

        # Off-state grey needs a panel behind it, like any other grey text.
        $colors = $LevelColors.Clone()
        if ($config.background -ne 'solid') { $colors[-1] = '#FFFFFF' }

        $word = $v.Word
        $level = $v.Level
        # A skin with no long row still has to say when that is the limit in trouble.
        if (-not $ui.TxtLong -and $v.LongLevel -ge 1 -and $v.LongLevel -gt $level) {
            $word = "$($v.LongWindow) $($v.LongWord)"
            $level = $v.LongLevel
        }
        Set-Text $ui.TxtState $word
        if ($ui.TxtState) { $ui.TxtState.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($colors[$level]) }

        # Name the tool where nothing else on the panel does, unless it is Claude alone.
        $window = $v.Window
        if (-not $ui.TxtUser -and ($tools.Count -gt 1 -or $v.Name -eq 'Codex')) { $window = "$($v.Name) $window" }
        Set-Text $ui.TxtTool $v.Name
        Set-Text $ui.TxtWindow $window
        Set-Text $ui.TxtMain $v.Main
        if ($ui.TxtUsed) { $ui.TxtUsed.Visibility = $(if ($null -eq $v.Pct) { 'Collapsed' } else { 'Visible' }) }
        Set-Text $ui.TxtReset $v.Reset
        Set-Text $ui.TxtNote $v.Note
        Set-Bar $ui.BarTrack $ui.BarFill $ui.BarTick $v.Pct $v.Tick $colors[$v.Level]

        # No second window at all (Codex Free) - hide the row, not "--" it.
        if ($ui.LongGroup) { $ui.LongGroup.Visibility = $(if ($v.LongWindow) { 'Visible' } else { 'Collapsed' }) }
        Set-Text $ui.TxtLongWindow $v.LongWindow
        Set-Text $ui.TxtLong $(if ($null -ne $v.LongPct) { '{0:0}%' -f $v.LongPct } else { '--' })
        Set-Text $ui.TxtLongReset $v.LongReset
        Set-Bar $ui.LongTrack $ui.LongFill $ui.LongTick $v.LongPct $v.LongTick $colors[$v.LongLevel]

        Set-Text $ui.TxtTokens (Format-Tokens $usage.WindowBilled)
        Set-Text $ui.TxtRequests ($Text.requests -f $usage.WindowRequests)
        Set-Text $ui.TxtUpdated (Format-Ago $usage.FetchedAgeMin)
    }.GetNewClosure()

    $worker = $UsageWorker

    # --- draw the latest usage; no reading, so it is safe at any time ---
    $draw = {
        $tips = @()
        foreach ($blk in $blocks) {
            if (-not $worker.Last.ContainsKey($blk.Tool)) { continue }   # first read still out
            $usage = $worker.Last[$blk.Tool]
            if ($null -eq $usage) {
                Set-Text $blk.Ui.TxtMain '--'
                Set-Text $blk.Ui.TxtState $Text.none
                Set-Text $blk.Ui.TxtNote $Text.readFailed
                continue
            }
            # The sync is Claude's alone, so its status belongs only there.
            $status = ''
            if ($blk.Tool -eq 'claude') {
                $status = $state.SyncNote
                $state.WindowExpired = ($null -eq $usage.MainPct)
            }
            $view = Get-UsageView $blk.Tool $usage $status
            & $renderUsage $view $usage $blk.Ui
            $tips += Get-UsageTip $view $usage
        }
        if (-not $hasClaude) { $state.WindowExpired = $false }
        $failed = Get-SyncText $state.SyncNote
        if ($failed) { $tips += $failed }
        if ($tips) { $win.ToolTip = ($tips -join "`n`n") }
    }.GetNewClosure()

    # --- ask the background runspace; ReplyTimer picks the answer up ---
    $request = {
        param([int]$SyncMinAge)
        Start-UsageWork $worker $tools ([double]$config.windowHours) $SyncMinAge
        $state.ReplyTimer.Start()
    }.GetNewClosure()

    # Re-read local files. Also runs every pollSeconds.
    $refresh = { & $request -1 }.GetNewClosure()

    $state.ReplyTimer = New-Object System.Windows.Threading.DispatcherTimer
    $state.ReplyTimer.Interval = [timespan]::FromMilliseconds(100)
    $state.ReplyTimer.Add_Tick({
        $reply = Receive-UsageWork $worker
        if (-not $reply) { return }
        $state.ReplyTimer.Stop()
        if ($reply.Status) { $state.SyncNote = $(if ($reply.Status -eq 'ok') { '' } else { $reply.Status }) }
        & $draw
        if ($worker.PendingSync -ge 0) {
            $next = $worker.PendingSync
            $worker.PendingSync = -1
            & $request $next
        }
    }.GetNewClosure())

    # --- talk to Anthropic ---
    # A failed sync is not fatal: the note goes on the widget and the local
    # sources still drive the display.
    #
    # Called directly only. A scriptblock wired to an event is handed
    # (sender, args) positionally, so a typed parameter like this one would
    # try to cast a DispatcherTimer to [int] and throw inside the handler -
    # silently, since nothing surfaces an exception raised in a tick. That is
    # how auto-sync and Sync now both stopped working while the widget went on
    # looking healthy.
    $doSync = {
        param([int]$MinAgeSeconds)
        # Codex writes its rate limits to the session log every turn, so there
        # is nothing to fetch - just redraw from the files. With both
        # tools ticked Claude still needs the sync.
        if (-not $hasClaude) { $state.SyncNote = ''; & $refresh; return }
        & $request $MinAgeSeconds
    }.GetNewClosure()

    # Event-facing wrapper: takes no parameters, so the arguments an event
    # supplies land harmlessly in $args.
    $sync = { & $doSync 0 }.GetNewClosure()

    # --- keep the window on screen ---
    # Bottom-right of the work area on first run, and whenever the saved spot
    # is off the desktop. A position saved on a monitor that is no longer
    # attached otherwise leaves the widget running unseen - and holding the
    # single-instance lock, so launching it again silently does nothing.
    # At startup any part outside counts; on the poll tick (a monitor
    # unplugged or the resolution changed while running) only a window wholly
    # outside does, so one dragged half past an edge on purpose stays put.
    $ensureOnScreen = {
        param([bool]$Startup)
        $vl = [System.Windows.SystemParameters]::VirtualScreenLeft
        $vt = [System.Windows.SystemParameters]::VirtualScreenTop
        $vr = $vl + [System.Windows.SystemParameters]::VirtualScreenWidth
        $vb = $vt + [System.Windows.SystemParameters]::VirtualScreenHeight
        $l = $win.Left; $t = $win.Top
        $r = $l + $win.ActualWidth; $b = $t + $win.ActualHeight
        if ($Startup) {
            $off = (-not (Test-Placed $config) -or
                    $l -lt $vl -or $t -lt $vt -or $r -gt $vr -or $b -gt $vb)
        } else {
            $off = ($r -le $vl -or $b -le $vt -or $l -ge $vr -or $t -ge $vb)
        }
        if ($off) {
            $wa = [System.Windows.SystemParameters]::WorkArea
            $win.Left = $wa.Right  - $win.ActualWidth  - 24
            $win.Top  = $wa.Bottom - $win.ActualHeight - 24
        }
    }.GetNewClosure()

    # --- timers ---
    # The poll tick also closes the gap at a window rollover. Without it the
    # widget sits without a percentage until the next scheduled sync -
    # up to syncSeconds of looking broken right when the number matters.
    # MinAgeSeconds 60 is what stops that from turning into a retry storm:
    # within a minute of a sync, failed or not, the next ticks make no call.
    $tick = {
        & $ensureOnScreen $false
        & $draw   # keeps the countdown moving while a slow sync is out
        if ($state.WindowExpired) { & $doSync 60 } else { & $refresh }
    }.GetNewClosure()

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [timespan]::FromSeconds([double]$config.pollSeconds)
    $timer.Add_Tick($tick)

    $state.SyncTimer = New-Object System.Windows.Threading.DispatcherTimer
    $state.SyncTimer.Interval = [timespan]::FromSeconds([double]$config.syncSeconds)
    $state.SyncTimer.Add_Tick($sync)

    # --- context menu ---
    $menu = New-Object System.Windows.Controls.ContextMenu

    # First, with the age of the numbers beside it: this is what you come for
    # when they look wrong.
    $miSync = Add-MenuItem $menu $Text.menuSync $sync
    $menu.Add_Opened({
        $usage = $worker.Last[$tools[0]]
        $miSync.InputGestureText = $(if ($usage) { Format-Ago $usage.FetchedAgeMin } else { '' })
    }.GetNewClosure())
    Add-Separator $menu

    # Claude and Codex are independent ticks; with both on, the skin is drawn
    # twice and stacked. Changing either rebuilds the window, like a size
    # change. Unticking the last one is refused - an empty widget helps no one.
    foreach ($t in @('claude','codex')) {
        $name = $t
        $label = $(if ($t -eq 'codex') { 'Codex' } else { 'Claude' })
        $mi = Add-MenuItem $menu $label ({
            param($item, $e)
            $on = [bool]$item.IsChecked
            $other = $(if ($name -eq 'claude') { $config.codex } else { $config.claude })
            if (-not $on -and -not $other) { $item.IsChecked = $true; return }
            $config[$name] = $on
            $state.Relaunch = $true
            $win.Close()
        }.GetNewClosure())
        $mi.IsCheckable = $true
        $mi.IsChecked = [bool]$config[$name]
    }
    Add-Separator $menu

    $sizeMenu = Add-MenuItem $menu $Text.menuSize { }
    foreach ($s in $Skins) {
        $name = $s
        $mi = Add-MenuItem $sizeMenu $Text.$name ({
            param($item, $e)
            Set-OnlyChecked $state.SizeItems $item
            if ($config.skin -ne $name) {
                $config.skin = $name
                $state.Relaunch = $true
                $win.Close()
            }
        }.GetNewClosure())
        $mi.IsCheckable = $true
        $mi.IsChecked = ($config.skin -eq $name)
        $state.SizeItems += $mi
    }

    $bgMenu = Add-MenuItem $menu $Text.menuBackground { }
    foreach ($bg in @('solid','clear')) {
        $mode = $bg
        $mi = Add-MenuItem $bgMenu $Text.$mode ({
            param($item, $e)
            Set-OnlyChecked $state.BgItems $item
            $config.background = $mode
            foreach ($blk in $blocks) { Set-PanelBackground $blk.Ui.Root $mode }
            & $draw   # puts the state colours back
        }.GetNewClosure())
        $mi.IsCheckable = $true
        $mi.IsChecked = ($config.background -eq $mode)
        $state.BgItems += $mi
    }
    Add-Separator $bgMenu
    foreach ($o in @(1.0, 0.92, 0.75, 0.55)) {
        $val = $o
        $mi = Add-MenuItem $bgMenu ($Text.opacity -f [int]($o * 100)) ({
            param($item, $e)
            Set-OnlyChecked $state.OpacityItems $item
            $config.opacity = $val
            $win.Opacity = $val
        }.GetNewClosure())
        $mi.IsCheckable = $true
        $mi.IsChecked = ([math]::Abs([double]$config.opacity - $val) -lt 0.01)
        $state.OpacityItems += $mi
    }

    $miTop = Add-MenuItem $menu $Text.menuTopmost ({
        param($item, $e)
        $config.topmost = [bool]$item.IsChecked
        $win.Topmost = $config.topmost
    }.GetNewClosure())
    $miTop.IsCheckable = $true
    $miTop.IsChecked = $win.Topmost

    $miAuto = Add-MenuItem $menu $Text.menuAutoSync ({
        param($item, $e)
        $config.autoSync = [bool]$item.IsChecked
        if ($config.autoSync) { $state.SyncTimer.Start() } else { $state.SyncTimer.Stop() }
    }.GetNewClosure())
    $miAuto.IsCheckable = $true
    $miAuto.IsChecked = [bool]$config.autoSync
    Add-Separator $menu

    Add-MenuItem $menu $Text.menuExit ({ $state.Relaunch = $false; $win.Close() }.GetNewClosure()) | Out-Null

    # On the window, so it covers every stacked block.
    $win.ContextMenu = $menu

    # The local poll starts first and unconditionally. It is what keeps the
    # countdown moving, so nothing that happens during a sync may prevent it:
    # a widget frozen on its first frame still looks alive while showing a
    # reset time that quietly drifts an hour out of date.
    $win.Add_SourceInitialized({
        $timer.Start()
        & $draw
        & $refresh
        if ($config.autoSync) {
            try {
                # Reuse a cache younger than one sync interval instead of
                # refetching it just because the widget restarted.
                & $doSync ([int]$config.syncSeconds)
                $state.SyncTimer.Start()
            } catch { $state.SyncNote = 'sync start failed' }
        }
    }.GetNewClosure())

    # Width and height come from the skin's own layout, so placement has to
    # wait until that layout has actually happened.
    $win.Add_ContentRendered({ & $ensureOnScreen $true; & $draw }.GetNewClosure())

    $win.Add_Closing({
        $timer.Stop()
        $state.SyncTimer.Stop()
        $state.ReplyTimer.Stop()
        $config.left = [int]$win.Left
        $config.top  = [int]$win.Top
        Write-Config $config
    }.GetNewClosure())

    $win.ShowDialog() | Out-Null
    return $state.Relaunch
}

# Switching skins rebuilds the window, so the whole thing runs in a loop.
if ($Standalone) {
    while (Show-Widget $config.skin) { }
}
