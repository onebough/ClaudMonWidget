# ClaudMonWidget

**English** · [한국어](README.ko.md) · [日本語](README.ja.md) · [简体中文](README.zh-CN.md) · [Español](README.es.md)

A translucent, always-on-top Windows widget showing your Claude Code — or
OpenAI Codex CLI — usage.

<img src="docs/detail.png" width="312" alt="detail">

Nothing to install: it runs on the PowerShell 5.1 and WPF that ship with
Windows, and reuses the credentials Claude Code already stored. No `npm
install`, no separate sign-in.

## Install

Windows 10/11 with Claude Code installed and signed in is the whole
prerequisite (OpenAI Codex CLI instead, for Codex mode). The widget only
reads files Claude Code/Codex write themselves — it shows nothing new until
you actually use one, and its OAuth token needs Claude Code to run once in a
while to stay refreshed.

```powershell
git clone https://github.com/onebough/ClaudMonWidget.git
```

A ZIP unpacked anywhere works too. The widget writes `config.json` and
`usage-cache.json` into its own folder, so that folder must be writable — avoid
`C:\Program Files`. There is no installer and nothing goes in the registry; to
remove it, delete the folder.

## Run

Double-click **`start-hidden.vbs`**. No console window appears. Or:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File widget.ps1 -Skin detail
```

`-ExecutionPolicy Bypass` applies to that one launch and does not change your
system policy.

**Only one widget runs at a time.** Launching another while one is up exits
silently, so widgets never stack up with a stale one on top.

The **folder** is portable — copy it anywhere, including a USB stick, and your
settings come along. Usage numbers still come from the Claude Code account on
whichever machine runs it.

## Start automatically

**With Windows** — `Win+R` → `shell:startup`, then put a shortcut to
`start-hidden.vbs` in that folder. Point its Change Icon at `icon.ico` for a
proper icon. Delete the shortcut to undo.

**With Claude Code** — start it alongside every Claude session:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File install-hook.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File install-hook.ps1 -Uninstall
```

This adds one `hooks.SessionStart` entry to `~/.claude/settings.json`, leaving
your other hooks alone and writing a timestamped backup first. Running it twice
does not duplicate. Both autostart routes store an absolute path, so re-run this
after moving the folder.

The widget outlives Claude Code — close it with `종료` (exit) in its own menu.

## Controls

Drag to move. Hover for a tooltip with both windows, the token breakdown and how
old the numbers are. Right-click for the menu. The interface is in Korean; every
word is in `strings.json` and `skins\*.xaml`, so translating it means editing
those files.

- **지금 동기화** (sync now) — ask Anthropic immediately. The age of the current
  numbers is shown beside it.
- **Claude** / **Codex** — which CLI's usage to show. Tick both and they are
  stacked, Claude on top. At least one stays ticked.
- **크기** (size) — small, normal or detail.
- **배경** (background) — a solid panel (default) or text only, plus opacity.
- **항상 위에 표시** (always on top), **자동 동기화** (auto sync) — toggles.
- **종료** (exit).

<img src="docs/menu.png" width="340" alt="menu">

## Sizes

| Name | Shows |
|---|---|
| `small` | One line per tool: percentage, bar, status. The 7-day window is in the tooltip, and takes over the status word when it is the one in trouble |
| `normal` | Default. 5-hour and 7-day bars, time to reset, and when you will run out |
| `detail` | Adds the account and plan, tokens, requests, and when the numbers were updated |

<img src="docs/small.png" width="312" alt="small"> <img src="docs/normal.png" width="312" alt="normal">

`detail` is the one at the top of this page.

**Reading the bar.** The filled part is what you have used; the white tick is how
much of the window has gone by. A bar past the tick means that at the average
speed so far you run out before the reset, and the line below says when. Nothing
is predicted in the first tenth of a window, where one request would skew it.

| Status | Meaning |
|---|---|
| 여유 (fine) | Below 70% and lasting until the reset |
| 주의 (warning) | 70% or more, or on course to run out before the reset |
| 위험 (danger) / 소진 (used up) | 90% or more / 100% |
| 대기 (idle) | No window is running; your first request starts one |
| 2시간 전 값 (value from 2 hours ago) | Fresh numbers stopped arriving; the line below says what to do |
| 확인 중 (checking) / 값 없음 (no value) | The window has just reset / there is nothing to show yet |

The older skins open the nearest size: `simple1` and `simple2` open `small`,
`border1` and `border2` open `normal`.

Adding a skin of your own is one `skins\<name>.xaml` file, started with
`-Skin <name>` — see PLAN.md for the element contract.

## Where the numbers come from

Three sources, freshest first.

**1. Anthropic, every 5 minutes.**
`GET https://api.anthropic.com/api/oauth/usage` with
`Authorization: Bearer <token>` and `anthropic-beta: oauth-2025-04-20` — the
same endpoint Claude Code calls to draw `/usage`, so the percentages match. The
token is the one already in `%USERPROFILE%\.claude\.credentials.json`; the
widget never asks you to sign in and never sends it anywhere else. The reply is
cached in `usage-cache.json`. **Claude Code's own files are never written to.**

**2. `%USERPROFILE%\.claude.json` → `cachedUsageUtilization`.**
The same numbers, but only refreshed when Claude Code fetches them — it was
found 44 hours stale reading 70% while a live call returned 28%. Fallback only.

**3. `%USERPROFILE%\.claude\projects\**\*.jsonl`.**
Per-request token counts, re-read every 5 seconds with no network. Our own
tally, not the server's. The token figure in `detail` is billed tokens; cache reads run 20×
higher and appear only in the tooltip.

The account name and plan badge come from the `oauthAccount` block of
`~/.claude.json`, read once with no network call.

**Codex.** With **Codex** ticked the widget reads OpenAI Codex CLI's session
logs instead — `~/.codex/sessions/**/rollout-*.jsonl` (or `$CODEX_HOME`). Codex
writes a `rate_limits` block on every turn with the same shape of numbers:
usually `primary` is the 5-hour window and `secondary` the 7-day one, each with
a percentage and a reset time. Windows are matched by their `window_minutes`,
not their slot: the Free plan has a single 30-day window, shown as `30일` (30 days). The freshest one is the last such line in the most
recently written session file, so there is no network call and nothing to
sync — the numbers are current whenever Codex is running. The token and request
counts are our own tally from the same logs. Plan badge comes from `plan_type`
in that block; there is no account name, so it just reads `Codex`.

The widget says how old its numbers are, and when a sync fails the tooltip gives
the reason as a sentence. A percentage whose `resets_at` has passed belongs to an expired window and is
**not shown**: never presenting a stale number as a current one is the rule this
widget is built around. The poll notices that rollover and fetches the new
window at once, so the gap lasts seconds.

Cost in dollars is not shown: the `cost-state` line recording it is written near
the end of a session, so a session in progress has none.

## Settings

`config.json` is created on first exit; the menu changes most of it.

| Key | Default | Meaning |
|---|---|---|
| `claude` / `codex` | `true` / `false` | Which CLIs' usage to show; both stacks them |
| `background` | `solid` | `solid` (opaque panel) or `clear` (text only) |
| `skin` | `normal` | `small`, `normal`, `detail` or your own skin; an unknown name falls back to the default |
| `opacity` | `0.92` | Window opacity |
| `left` / `top` | `-1` | Position; `-1` places it bottom-right |
| `topmost` | `true` | Always on top |
| `pollSeconds` | `5` | How often local files are re-read |
| `syncSeconds` | `300` | How often Anthropic is asked |
| `autoSync` | `true` | Off means `지금 동기화` only |
| `windowHours` | `5` | Session window length |
| `warnPct` / `dangerPct` | `70` / `90` | Warning and danger thresholds |

`usage-cache.json` is the last sync response; deleting it is safe.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Nowhere on screen | `left` / `top` may name a monitor you no longer have. Delete `config.json` |
| `--` instead of a percentage, or an old value | Press `지금 동기화`, then hover to read the reason |
| It asks you to run Claude Code | Its sign-in token has expired; running Claude Code once refreshes it |
| Time remaining differs from the Claude app | Both read the same `resets_at`; check for a newer version. Seconds are dropped, so a minute of drift is normal |
| Script execution blocked | Everything here applies `-ExecutionPolicy Bypass` per launch; if it persists, suspect an organisation policy |

## Development

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File test-usage.ps1   # aggregation, offline
powershell -NoProfile -ExecutionPolicy Bypass -File test-menu.ps1    # menu and event wiring
powershell -NoProfile -ExecutionPolicy Bypass -File build.ps1        # icon.ico + launcher exe
```

The tests build a fake `.claude` tree in TEMP with a pinned clock, so they touch
no network and give the same result whenever they run. `icon.ico` is committed;
the exe is not, since it only launches `widget.ps1` and `start-hidden.vbs`
already does that without compiling. PLAN.md holds the design notes, the skin
element contract, and the PowerShell 5.1 traps this was built around.

## Known limits

- The token tally is ours and may not match how Anthropic bills. The `%` is the
  server's number.
- `/api/oauth/usage` is not a documented API. If its shape changes, the sync
  records `unrecognized response` and keeps the last good cache.
- No click-through: it would put the right-click menu out of reach.
- Windows only, tied to WPF.
