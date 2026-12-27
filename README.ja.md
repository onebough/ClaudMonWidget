# ClaudMonWidget

[English](README.md) · [한국어](README.ko.md) · **日本語** · [简体中文](README.zh-CN.md) · [Español](README.es.md)

Claude Code の使用量を表示する、半透明で常に最前面の Windows ウィジェット。

<img src="docs/detail.png" width="312" alt="detail">

インストールするものはありません。Windows 標準の PowerShell 5.1 と WPF だけで
動き、Claude Code が保存済みの認証情報をそのまま使います。`npm install` も別途の
ログインも不要です。

## インストール

Windows 10/11 に Claude Code が入っていてログイン済みなら、前提はそれだけです
(Codex モードなら OpenAI Codex CLI)。ウィジェットは Claude Code / Codex 自身が
書いたファイルしか読みません — どちらかを実際に使わないと数値は出ませんし、
OAuth トークンも Claude Code をたまに実行しないと更新されません。

```powershell
git clone https://github.com/onebough/ClaudMonWidget.git
```

ZIP をどこかに展開しても構いません。ウィジェットが `config.json` と
`usage-cache.json` を自分のフォルダーに書くため、そこは書き込み可能である必要が
あります（`C:\Program Files` の下は避けてください）。インストーラーもレジストリ
登録もないので、削除はフォルダーごと消すだけです。

## 起動

**`start-hidden.vbs`** をダブルクリックします。コンソールは出ません。または:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File widget.ps1 -Skin detail
```

`-ExecutionPolicy Bypass` はその起動にだけ効き、システムのポリシーは変えません。

ウィジェットは**同時に 1 つだけ**動きます。起動中にもう一度実行しても静かに終了
するので、ウィジェットが重なって古い値を見せることはありません。

**フォルダーはポータブル**です。USB を含めどこへコピーしても設定が一緒に移動します。
ただし使用量の数値は、実行するその PC の Claude Code アカウントから読みます。

## 自動起動

**Windows 起動時** — `Win+R` → `shell:startup` に `start-hidden.vbs` の
ショートカットを置きます。アイコンの変更で `icon.ico` を指定すれば既定のスクリプト
アイコンを避けられます。解除はショートカットの削除だけです。

**Claude Code 起動時** — セッションごとに一緒に立ち上げます:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File install-hook.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File install-hook.ps1 -Uninstall
```

`~/.claude/settings.json` の `hooks.SessionStart` に項目を 1 つ追加します。既存の
フックはそのままで、実行前にタイムスタンプ付きバックアップを残し、複数回実行しても
重複しません。どちらの方法も絶対パスを保存するため、フォルダーを移したら実行し直して
ください。

**Claude Code を終了してもウィジェットは残ります。** 右クリック メニューの `종료`
（終了）で閉じます。

## 操作

ドラッグで移動。ホバーすると両方の枠の使用率、トークンの内訳、値の古さがツール
チップに出ます。画面の言語は韓国語です。文言はすべて `strings.json` と
`skins\*.xaml` にあり、書き換えれば翻訳できます。右クリック メニュー:

- **지금 동기화**（今すぐ同期）— Anthropic へ問い合わせます。横に現在の値の古さが出ます。
- **Claude** / **Codex** — どちらの CLI の使用量を表示するか。両方にチェックすると
  Claude を上、Codex を下に重ねます。最低 1 つは残ります。
- **크기**（サイズ）— 小、標準、詳細。
- **배경**（背景）— 不透明パネル（既定）または文字のみ。不透明度もここで選びます。
- **항상 위에 표시**（常に最前面）、**자동 동기화**（自動同期）— トグル。
- **종료**（終了）。

<img src="docs/menu.png" width="340" alt="menu">

## サイズ

| 名前 | 内容 |
|---|---|
| `small` | ツールごとに 1 行: 使用率、バー、状態。7 日間の値はツールチップにあり、そちらが危ないときは状態の語が 7 日間のものに変わります |
| `normal` | 既定。5 時間と 7 日間のバー、リセットまでの時間、使い切る見込み |
| `detail` | アカウントとプラン、トークン数、リクエスト数、最終更新を追加 |

<img src="docs/small.png" width="312" alt="small"> <img src="docs/normal.png" width="312" alt="normal">

`detail` はこのページ冒頭のものです。

**バーの読み方。** 塗られた部分が使った量、白い目盛りが過ぎた時間です。バーが目盛り
を越えていれば、これまでの平均ペースではリセット前に使い切ります。いつ使い切るかは
下の行に出ます。枠の最初の 10% では予測しません。

| 状態 | 意味 |
|---|---|
| 여유（余裕） | 70% 未満で、リセットまで持つ |
| 주의（注意） | 70% 以上、またはリセット前に使い切るペース |
| 위험（危険）/ 소진（使い切り） | 90% 以上 / 100% |
| 대기（待機） | 進行中の枠がない。最初のリクエストで始まる |
| 2시간 전 값（2 時間前の値） | 新しい値が届いていない。対処は下の行に出る |
| 확인 중（確認中）/ 값 없음（値なし） | 枠が切り替わった直後 / まだ表示する値がない |

以前のスキンは近いサイズで開きます。`simple1` と `simple2` は `small`、`border1` と
`border2` は `normal` です。

自作スキンは `skins\<名前>.xaml` を 1 つ足し、`-Skin <名前>` で開きます（要素の
取り決めは PLAN.md）。

## 数値の取得元

3 つ。新しい順に使います。

**1. Anthropic に直接、5 分ごと。**
`GET https://api.anthropic.com/api/oauth/usage`、ヘッダーは
`Authorization: Bearer <トークン>` と `anthropic-beta: oauth-2025-04-20`。
Claude Code が `/usage` を描くときに呼ぶのと同じエンドポイントなので % は一致します。
トークンは `%USERPROFILE%\.claude\.credentials.json` にあるものを読みます —
ウィジェットはログインを求めず、トークンを他のどこにも送りません。応答は
`usage-cache.json` に保存します。**Claude Code のファイルには一切書きません。**

**2. `%USERPROFILE%\.claude.json` → `cachedUsageUtilization`。**
同じ数値ですが、Claude Code が取得したときにしか更新されないキャッシュです。実測で
44 時間古いまま 70% を示し、同じ瞬間のライブ値は 28% でした。1 が使えないときの備え
にすぎません。

**3. `%USERPROFILE%\.claude\projects\**\*.jsonl`。**
リクエストごとのトークン数。ネットワークなしで 5 秒ごとに読み直します。サーバーの
集計ではなく自前の集計です。`detail` のトークン数は課金トークンで、20 倍を超えるキャッシュ
読み取りはツールチップにだけ出ます。

ユーザー名とプラン バッジは `~/.claude.json` の `oauthAccount` から、ネットワーク
なしで一度だけ読みます。

**Codex。** **Codex** にチェックすると、OpenAI Codex CLI のセッションログ
`~/.codex/sessions/**/rollout-*.jsonl`（または `$CODEX_HOME`）を読みます。Codex は
ターンごとに、使用率とリセット時刻を含む `rate_limits` ブロックを書きます。通常は
`primary` が 5 時間、`secondary` が 7 日間ですが、名前ではなく `window_minutes` で
見分けます。Free プランは 30 日の枠が 1 つだけなので `30일`（30 日）と表示します。ネットワーク
呼び出しも同期もなく、数値は Codex を使ったときに更新されます。トークン数と
リクエスト数は同じログからの自前の集計です。プラン バッジは `plan_type` から取り、
アカウント名はないので `Codex` とだけ表示します。

値の古さは画面に表示し、同期に失敗したときは理由をツールチップに文章で出します。
`resets_at` が過ぎた % は
終わった枠のものなので**表示しません**。古い数値を現在の値のように見せないのがこの
ウィジェットの原則です。ポーリングが枠の切り替わりに気づくとすぐ新しい枠を取りに
行くので、その空白は数秒です。

金額（$）は表示しません。それを記録する `cost-state` 行はセッション終盤に書かれる
ため、進行中のセッションには存在しません。

## 設定

`config.json` は最初の終了時に作られます。ほとんどは右クリック メニューで変わります。

| キー | 既定 | 意味 |
|---|---|---|
| `claude` / `codex` | `true` / `false` | 使用量を表示する CLI。両方オンなら重ねて表示 |
| `background` | `solid` | `solid`（不透明パネル）または `clear`（文字のみ） |
| `skin` | `normal` | 起動時のスキン。存在しない名前なら既定に戻る |
| `opacity` | `0.92` | ウィンドウの不透明度 |
| `left` / `top` | `-1` | 位置。`-1` なら右下 |
| `topmost` | `true` | 常に最前面に表示 |
| `pollSeconds` | `5` | ローカル ファイルを読み直す周期 |
| `syncSeconds` | `300` | Anthropic へ問い合わせる周期 |
| `autoSync` | `true` | オフなら `지금 동기화` のみ |
| `windowHours` | `5` | セッション枠の長さ |
| `warnPct` / `dangerPct` | `70` / `90` | 黄・赤に切り替わる位置 |

`usage-cache.json` は最後の同期応答です。消しても構いません。

## トラブルシューティング

| 症状 | 対処 |
|---|---|
| 画面に見当たらない | `left` / `top` が今はないモニターを指しているかもしれません。`config.json` を削除 |
| `%` でなく `--`、または古い値 | `지금 동기화` を押し、ホバーして理由を確認 |
| Claude Code を実行するよう求められる | トークンの期限切れです。Claude Code を一度起動すれば更新されます |
| 残り時間が Claude アプリと違う | 同じ `resets_at` を読みます。最新版か確認を。秒は切り捨てるので 1 分の差は正常 |
| スクリプトの実行がブロックされる | ここの命令はすべて起動単位で `-ExecutionPolicy Bypass` を使います。それでも止まるなら組織のポリシー |

## 開発

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File test-usage.ps1   # 集計、オフライン
powershell -NoProfile -ExecutionPolicy Bypass -File test-menu.ps1    # メニューとイベント配線
powershell -NoProfile -ExecutionPolicy Bypass -File build.ps1        # icon.ico + ランチャー exe
```

テストは TEMP に偽の `.claude` ツリーを作り基準時刻を固定するので、ネットワークを
使わず、いつ走らせても同じ結果になります。`icon.ico` はコミット済みですが exe は
違います — 自分のフォルダーの `widget.ps1` を起動するだけで単独では意味がなく、
`start-hidden.vbs` がコンパイルなしで同じ仕事をするからです。

設計メモ、スキンの要素の取り決め、踏んだ PowerShell 5.1 の罠は PLAN.md にあります。

## 既知の制限

- 自前のトークン集計が Anthropic の課金と一致する保証はありません。`%` がサーバーの
  値です。
- `/api/oauth/usage` は文書化された API ではありません。形が変われば同期は
  `unrecognized response` を残し、直前のキャッシュを保持します。
- クリック透過はありません。有効にすると右クリック メニューに届かなくなります。
- Windows 専用。WPF に依存しています。
