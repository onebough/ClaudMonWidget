# ClaudMonWidget 기획서

Claude Code와 OpenAI Codex CLI의 토큰 사용량을 항상 화면 위에 떠 있는 반투명 위젯으로 보여주는 Windows 데스크톱 도구.

## 1. 문제

Claude Code를 쓰는 동안 지금까지 토큰을 얼마나 썼는지, 5시간 세션 한도에서 얼마나 남았는지 알려면 `/usage`를 직접 쳐야 한다. 작업 흐름이 끊기고, 한도에 걸리기 직전을 놓친다. 항상 보이는 곳에 숫자가 떠 있으면 이 두 문제가 같이 사라진다.

## 2. 목표 / 비목표

**목표**
- 현재 5시간 세션 창의 토큰 사용량과 남은 시간을 항상 표시
- 작업을 가리지 않는 반투명 오버레이
- 위젯 자체가 무거우면 안 됨 — idle CPU 0%에 가깝게

**비목표 (1차 범위 밖)**
- 사용량 히스토리 그래프, 통계 대시보드
- 여러 머신 합산, 팀 단위 집계
- Claude Code와 Codex CLI 외 다른 도구(API 직접 호출 등) 사용량 추적

## 3. 데이터 소스

네트워크 호출은 사용률을 묻는 (c) 하나뿐이다. 나머지는 Claude Code와 Codex가 로컬에 남긴 기록을 읽는다.

```
%USERPROFILE%\.claude\projects\<프로젝트-슬러그>\<session-id>.jsonl
```

각 JSONL 파일은 한 줄에 JSON 하나. 두 종류의 줄을 쓴다.

**(a) assistant 메시지 줄** — 요청 단위 사용량과 타임스탬프가 들어 있다.

```json
"usage":{"input_tokens":2,"cache_creation_input_tokens":25110,
         "cache_read_input_tokens":29894,"output_tokens":599,
         "output_tokens_details":{"thinking_tokens":32}}
```

응답 하나가 콘텐츠 블록마다 한 줄씩, 같은 `message.id`와 같은 `usage`로 반복 기록된다. 줄마다 더하면 실제의 몇 배가 나오므로 **id마다 한 번만** 세고, 같은 id는 마지막 줄을 쓴다.

**(b) `cost-state` 줄** — 세션 전체 누적 집계. 파일 끝에 갱신된다.

```json
{"type":"cost-state","sessionId":"...","totalCostUSD":0.1289516,
 "startTime":1788830139849,
 "modelUsage":{"claude-sonnet-5":{"inputTokens":96,"outputTokens":694,
   "cacheReadInputTokens":84898,"cacheCreationInputTokens":...,"costUSD":...}}}
```

**(c) 라이브 — `GET https://api.anthropic.com/api/oauth/usage`** — Claude Code가 `/usage`를 그릴 때 호출하는 엔드포인트. 토큰은 `~/.claude/.credentials.json`의 `claudeAiOauth.accessToken`을 그대로 쓴다(별도 로그인 없음). 헤더는 `Authorization: Bearer <token>`와 `anthropic-beta: oauth-2025-04-20`. 응답은 아래 (d)의 `utilization` 객체와 같은 모양이라 파서 하나로 둘 다 읽는다.

응답은 위젯 폴더의 `usage-cache.json`에 그대로 저장한다. **Claude Code의 파일에는 쓰지 않는다** — 그쪽은 Claude Code가 통째로 다시 쓰는 파일이라 동시 쓰기가 상태를 깨뜨릴 수 있다. 파싱 못 하는 응답이 오면 직전 캐시를 그대로 둔다.

**(d) `~/.claude.json` → `cachedUsageUtilization`** — 같은 숫자지만 Claude Code가 받아올 때만 갱신되는 캐시. (c)를 못 쓸 때의 대비책.

```json
"cachedUsageUtilization": {
  "fetchedAtMs": 1788764898307,
  "utilization": {
    "five_hour": { "utilization": 70, "resets_at": "2026-09-07T09:20:00Z" },
    "seven_day": { "utilization": 60, "resets_at": "2026-09-08T10:00:00Z" }
  }
}
```

**(e) Codex — `~/.codex/sessions/**/rollout-*.jsonl`** (또는 `$CODEX_HOME`) — 턴마다 남는 `token_count` 이벤트의 `rate_limits`에 사용률과 리셋 시각이 있다. 창 길이는 플랜마다 다르다(Plus는 5시간+7일, Free는 30일 하나). 그래서 `primary`/`secondary` 이름이 아니라 `window_minutes`로 정렬해 짧은 쪽을 `Main*`, 긴 쪽을 `Long*`에 넣는다. 호출할 것이 없어 동기화도 없다.

이것 덕분에 플랜별 한도를 사용자에게 물어볼 필요가 없다. 다만 (d)는 이름 그대로 **캐시**라서 Claude Code가 새로 받아올 때만 갱신된다. 실측에서 44시간 묵은 값이 70% / 60%를 가리키고 있었는데, 같은 순간 (c)로 직접 물어본 실제 값은 28% / 3%였다. 라이브 호출을 넣은 이유가 이것이다.

| 표시 항목 | 출처 | 성질 |
|---|---|---|
| 5시간 / 7일 사용률 %, 리셋 시각 | (c) 라이브 호출, 5분마다 | 정확하고 최신 |
| 같은 값, 라이브가 없을 때 | (d) `.claude.json` 캐시 | 정확하지만 며칠 묵을 수 있음 |
| 창 내 토큰 수, 요청 수 | (a) JSONL assistant 줄 | 항상 최신, 우리 자체 집계 |
| 사용자명, 구독 등급 | `.claude.json` → `oauthAccount` | 로컬, 호출 없음 |

값이 오래되면 상태 자리에 나이를 적고(`2시간 전 값`), 아랫줄에 이유나 할 일을 적는다. 숫자만 보여주면 오래된 값과 최신 값을 구분할 방법이 사용자에게 없다.

구독 등급은 `oauthAccount.organizationType`에서 온다: `claude_pro`, `claude_max`, `claude_max_5x`, `claude_max_20x`, `claude_team`, `claude_enterprise`.

`resets_at`이 `null`이면 진행 중인 창이 없다는 뜻이므로 %를 그대로 보여준다.

`resets_at`이 이미 지났으면 그 캐시는 지난 창의 것이므로 **%를 표시하지 않는다**. `--`와 `확인 중`(동기화가 실패하면 `값 없음`과 이유)을 보여준다. 토큰 수로 대신하지 않는다 — 같은 자리에서 단위가 바뀌면 잘못 읽는다. Codex는 턴마다 기록하므로 리셋 뒤 기록이 없으면 쓴 적이 없는 것으로 보고 `0%`, `대기`로 표시한다. 다른 컴퓨터에서 쓴 양은 알 수 없다. 오래된 숫자를 현재 값인 척 보여주지 않는 것이 이 위젯의 기본 원칙이다.

창 시작 시각은 `five_hour.resets_at - 5h`. 캐시가 만료됐으면 `현재 - 5h`로 되돌린다.

**비용은 표시하지 않는다.** `cost-state` 줄은 세션이 끝나거나 주기적으로 flush될 때만 쓰이므로, 진행 중인 세션 파일에는 없다. 라이브 위젯이 못 믿을 값을 보여주느니 빼는 편이 낫다. 모델 가격표를 위젯에 박아 넣는 선택지는 처음부터 없다.

폴링은 5초 간격. mtime이 창 시작보다 이른 파일은 열지 않는다 (그런 파일에는 창 안의 줄이 있을 수 없다). 줄 파싱은 `ConvertFrom-Json` 대신 정규식 — 실측 전체 스캔 267ms.

> `~/.claude.json`을 `ConvertFrom-Json`으로 파싱하면 안 된다. 이 파일에는 절대경로를 키로 쓰는 프로젝트 맵이 들어 있는데, PowerShell 5.1의 JSON 파서는 키를 대소문자 구분 없이 다루기 때문에 `c:\...`와 `C:\...`가 중복 키로 충돌해 파싱 전체가 예외를 던진다. 필요한 값만 정규식으로 뽑는다.

## 4. 화면

크기 3종. `skins\<이름>.xaml` 파일 하나가 크기 하나다. 우클릭 메뉴에서 바꾸면 창을 다시 만든다. 배경은 크기와 별개로 `solid`(기본값, 불투명 패널)와 `clear`(글자만) 중에서 고른다. 폭은 셋 다 같다.

| 이름 | 보여주는 것 |
|---|---|
| `small` | 도구마다 한 줄: %, 막대, 상태. 7일 값은 툴팁 |
| `normal` | 기본값. 5시간·7일 막대, 리셋까지 남은 시간, 소진 예상 |
| `detail` | `normal`에 계정·구독, 토큰·요청 수, 마지막 갱신을 더함 |

**막대는 쓴 양, 흰 눈금은 지나간 시간이다.** 70%라는 숫자만으로는 급한지 알 수 없다. 리셋 10분 전의 70%와 4시간 전의 70%는 다르다. 막대가 눈금을 넘으면 평균 속도로 리셋 전에 소진되고, 아랫줄에 언제인지 적는다.

상태는 색과 단어를 같이 쓴다: 여유, 주의(70% 이상이거나 리셋 전에 소진될 속도), 위험(90% 이상), 소진(100%), 대기(진행 중인 창 없음), `2시간 전 값`(값이 끊김), 확인 중, 값 없음. 색만으로는 색각에 따라 구분이 안 된다. `small`에는 7일 줄이 없으므로, 7일 쪽이 더 급하면 상태가 `7일 위험`처럼 바뀐다.

Claude와 Codex를 둘 다 켜면 같은 스킨을 두 번 읽어 한 창에 쌓는다(위 Claude, 아래 Codex). `small`은 패널 하나에 두 줄이 된다. 두 도구용 스킨 파일은 따로 없다.

높이는 `SizeToContent="Height"`로 내용이 정한다. 고정 높이는 글꼴 배율이 다른 환경에서 아랫줄을 잘라먹는다 — 실제로 `detail`에서 한 번 잘렸다. 그래서 첫 실행 시 우하단 배치도 `ContentRendered`까지 미룬다. 그때가 되어야 실제 높이를 알 수 있다.

남은 시간의 단위는 크기에 맞춰 바뀐다 — 5시간 창은 `2시간 13분`, 7일 창은 `3일 9시간`.

`config.json`이 없는 스킨 이름을 가리키면 기본 스킨으로 되돌아간다. 스킨 이름을 바꿔도 예전 설정 파일 때문에 위젯이 시작을 거부하지 않는다.

인터랙션:
- 드래그로 이동, 위치는 `config.json`에 저장
- 우클릭 메뉴: 지금 동기화(값의 나이 표시), Claude/Codex 체크, 크기, 배경(불투명도 포함), 항상 위에 표시, 자동 동기화, 종료
- 툴팁: 두 창의 사용률과 리셋, 청구 토큰, 캐시 읽기 토큰, 요청 수, 값의 나이, 동기화 실패 이유

로컬 파일은 5초마다 다시 읽으므로 "지금 새로고침" 항목은 두지 않는다.

스킨과 불투명도는 각각 하나만 선택되어야 한다. WPF `MenuItem`에는 라디오 모드가 없고 `IsCheckable`은 토글일 뿐이라, 그대로 두면 불투명도 네 개가 동시에 체크된다. 클릭 시 형제들의 체크를 지우는 것이 라디오를 만드는 유일한 방법이고, `test-menu.ps1`이 이것을 검증한다.

마우스 통과(click-through)는 넣지 않았다. 켜는 순간 우클릭 메뉴에 닿을 수 없어 전역 단축키 등록이 딸려 오는데, 요청에 없던 기능치고 비용이 크다.

## 5. 기술 스택

Windows에 이미 있는 것으로 끝낸다.

**선택: PowerShell 5.1 + WPF (XAML)**

- Windows에 기본 탑재. 설치할 런타임이 없다.
- WPF의 `AllowsTransparency="True"` + `WindowStyle="None"`으로 진짜 알파 반투명이 나온다. 둥근 모서리, 그림자, 그라디언트 전부 XAML 한 파일로 해결.
- `Topmost="True"`로 항상 위.
- 모양은 `skins\*.xaml`, 읽기와 집계는 `usage.ps1`, 창과 메뉴는 `widget.ps1`이, 화면 문구는 `strings.json`이 맡는다.

**검토했지만 안 쓰는 것**

| 후보 | 이유 |
|---|---|
| Electron | 반투명 창은 쉽지만 위젯 하나에 200MB 런타임과 100MB+ 메모리. 과함. |
| Tauri | 결과물은 가볍지만 Rust 툴체인이 이 머신에 없다. 빌드 환경부터 깔아야 함. |
| Node + 시스템 트레이 | Node 24는 있으나 창을 띄우려면 결국 Electron류가 필요. |
| Python/tkinter | 이 머신에 Python이 없다. tkinter 반투명은 `-alpha`뿐이라 모서리 처리가 지저분하다. |

실행은 바탕화면 바로가기 하나(`powershell -WindowStyle Hidden -File widget.ps1`), 자동 시작은 시작프로그램 폴더에 그 바로가기를 넣는 것으로 끝낸다. 서비스 등록이나 설치 프로그램은 만들지 않는다.

## 6. 구조

```
ClaudMonWidget/
  usage.ps1         # 읽기와 집계, 라이브 동기화. UI 없음
  widget.ps1        # 진입점: 창 생성, 타이머 둘, 메뉴, 설정 저장
  skins/
    small.xaml      normal.xaml     detail.xaml
  strings.json      # 메뉴, 상태, 툴팁 문구 (UTF-8)
  test-usage.ps1    # 집계·계정·소스 우선순위 검증
  test-menu.ps1     # 메뉴, 상태 판정, 문구, 겹침, 백그라운드 읽기 검증
  start-hidden.vbs  # 콘솔 창 깜빡임 없이 실행 (기본 실행 방법)
  install-hook.ps1  # Claude Code SessionStart 훅 설치/해제
  build.ps1         # icon.ico 생성 + 런처 exe 컴파일
  icon.ico          # 바로가기 아이콘용
  config.json       # 첫 종료 시 생성 (gitignore)
  usage-cache.json  # 마지막 라이브 응답 (gitignore)
```

**exe는 저장소에 넣지 않는다.** `build.ps1`이 만들 수는 있지만 그것은 런처일 뿐 — 옆에 `widget.ps1`이 있어야 하고 혼자서는 아무 일도 못 한다. 포터블한 단위는 exe가 아니라 폴더다. 단독 실행이 안 되는 바이너리를 커밋해 봐야 SmartScreen 경고만 얻고, `start-hidden.vbs`가 컴파일 없이 같은 일을 한다.

폴더 자체는 포터블이다 — 인스톨러도 레지스트리도 없고 `config.json`이 스크립트 옆에 쓰인다. 예외는 절대 경로를 저장하는 자동 실행 항목(훅, 시작프로그램 바로가기)뿐이라, 폴더를 옮기면 다시 걸어야 한다.

위젯은 명명된 뮤텍스로 단일 인스턴스를 강제한다. Claude Code 훅이 세션마다 뜨기 때문에, 없으면 하루치 작업이 위젯 더미를 남기고 그중 맨 위가 낡은 값을 보여줄 수 있다. `test-menu.ps1`이 dot-source할 때는 잠금을 잡지 않는다 — 안 그러면 위젯이 떠 있을 때 테스트가 아무것도 안 하고 통과한 척한다.

`usage.ps1`의 주요 함수는 `Read-UsageWindows`(텍스트 → 사용률, 라이브 응답과 `.claude.json` 양쪽에 같이 쓰임), `Read-SharedLines`(다른 프로그램이 쓰는 중인 로그 읽기), `Sync-ClaudeUsage`(유일하게 네트워크를 탄다), 그리고 도구별 `Get-ClaudeUsage`·`Get-CodexUsage`, `Get-ClaudeAccount`·`Get-CodexAccount`다. 두 `Get-*Usage`는 같은 모양의 객체를 돌려준다. `Main*`은 짧은 창, `Long*`은 긴 창이고 길이는 `MainMinutes`·`LongMinutes`에 있다.

화면에 무엇을 쓸지는 `widget.ps1`의 `Get-UsageView`가 정한다. WPF를 전혀 만지지 않으므로 상태마다 테스트할 수 있다. `Get-Pace`는 지나간 시간과 소진 예상을 계산한다. 창의 처음 10%에서는 예측하지 않는다. 요청 하나로도 몇 분 뒤 소진된다고 나오기 때문이다.

`Get-ClaudeUsage`는 `-ClaudeDir`, `-ConfigPath`, `-CachePath`, `-Now`를 전부 인자로 받는다. 그래서 `test-usage.ps1`이 TEMP에 가짜 `.claude` 트리를 만들어 놓고 시각까지 고정한 채, 네트워크 없이 검증할 수 있다.

`Sync-ClaudeUsage`는 절대 throw하지 않고 상태 문자열을 돌려준다(`ok`, `token expired - run claude`, `unrecognized response`, `http 429`, `sync failed`). 동기화 실패가 위젯을 멈추면 안 되고, 로컬 소스만으로도 화면은 계속 돌아야 한다.

**타이머는 둘이다.** 로컬 파일 다시 읽기는 5초, Anthropic 호출은 5분. 화면 갱신 주기에 맞춰 API를 두드리면 안 된다. 창이 넘어가면 폴링이 동기화를 앞당기는데, 실패해도 60초 안에는 다시 부르지 않는다. 실패는 캐시를 쓰지 않으므로 캐시 나이만 보면 5초마다 재시도하게 된다.

**읽기와 동기화는 백그라운드 runspace에서 돈다.** 로그 읽기가 1초 가까이, 동기화가 최대 15초 걸려서 UI 스레드에서 하면 드래그와 메뉴가 멈춘다. `Start-UsageWork`가 일을 넘기고, 100ms 타이머가 `Receive-UsageWork`로 결과를 받아 그린다. 한 번에 하나만 돌고, 그 사이 들어온 동기화 요청은 하나만 대기시킨다.

이벤트 핸들러가 공유하는 상태는 `$state` 해시테이블 하나에 모은다. `GetNewClosure()`한 스크립트블록은 복제된 스코프에서 돌기 때문에, 만든 쪽이 나중에 대입한 `$script:` 변수도 감싸는 함수 안에 정의된 함수도 보지 못한다. 해시테이블은 참조로 넘어가므로 통과하고, 핸들러가 부를 헬퍼(`Add-MenuItem`, `Set-OnlyChecked`)는 스크립트 최상위에 둔다.

`widget.ps1`은 ASCII만 쓴다. PowerShell 5.1은 BOM 없는 스크립트를 ANSI로 읽어서 한글 리터럴이 깨지기 때문이다. 한글은 XAML과 `strings.json`에만 두고, 둘 다 UTF-8로 명시해서 읽는다.

## 7. 보정 값 (하드코딩 금지)

실제 환경은 문서와 어긋난다. 아래 값은 `config.json`에 두고 사용자가 고칠 수 있게 한다.

| 값 | 기본 | 왜 조정 가능해야 하나 |
|---|---|---|
| `windowHours` | 5 | Anthropic이 창 길이를 바꿀 수 있다 |
| `pollSeconds` | 5 | 세션 파일이 많아지면 늘려야 한다 |
| `opacity` | 0.92 | 모니터/취향 차이 |
| `warnPct` / `dangerPct` | 70 / 90 | 주의·위험으로 넘어가는 지점 |
| `claude` / `codex` | true / false | 쓰는 도구가 다르다 |
| `background` | solid | 투명(`clear`)은 밝은 배경화면에서 읽기 어렵다 |
| `skin` / `topmost` / `left` / `top` | normal / true / 우하단 | 위젯이 스스로 저장한다. `left`·`top`이 둘 다 -1일 때만 미배치이고, 다른 음수는 왼쪽·위쪽 모니터 좌표다 |

`tokenLimit`은 필요 없어졌다. 서버가 계산한 사용률을 그대로 읽기 때문이다.

## 8. 단계

**1단계 — 숫자가 맞는지부터 · 완료**
`Get-ClaudeUsage` + `test-usage.ps1`. 가짜 로그 트리로 13개 항목 검증, 전부 통과. 전체 스캔 267ms.

**2단계 — 창 띄우기 · 완료**
스킨 3종 렌더 확인, 5초 타이머, 드래그 이동, 위치·스킨·불투명도 저장.

**3단계 — 다듬기 · 완료**
색상 경고 단계, 우클릭 메뉴, 시작프로그램 등록 안내(README).

**4단계 — 실제 Claude 연동 · 완료**
`/api/oauth/usage` 라이브 호출(5분 주기 + `Sync now`), `detail` 스킨에 사용자명·구독 배지, 출처 표시. 우클릭 메뉴의 스킨·불투명도를 라디오로 고침(`test-menu.ps1`로 검증).

**5단계 — 배포 준비 · 완료**
스킨 자동 높이(잘림 제거), 7일 막대를 붙인 스킨 변형 추가, 단일 인스턴스 잠금, Claude Code `SessionStart` 훅 설치 스크립트, `.gitignore`, 아이콘 생성 + 런처 빌드 스크립트, README 5개 언어(영어·한국어·일본어·중국어 간체·스페인어).

이 단계에서 잡은 버그 둘이 남길 만하다.

`SourceInitialized` 핸들러가 중간에 예외로 끊겨서 그 뒤의 폴링 타이머가 시작되지 않았다. 위젯은 멀쩡히 떠 있는데 첫 프레임에서 멈췄다. 죽은 위젯은 눈에 띄지만 멈춘 위젯은 안 띈다. 그래서 폴링 타이머를 가장 먼저, 무조건 시작하도록 순서를 바꿨다.

남은 시간이 Claude 앱·웹보다 정확히 한 시간 많게 나왔다. `[int]$span.TotalHours`가 원인이다 — PowerShell의 `[int]` 캐스트는 버림이 아니라 반올림이라 `[int]3.58`이 `4`가 된다. 분은 그대로 맞으니 `4h 34m`은 전혀 이상해 보이지 않았고, 없는 한 시간의 여유가 있는 것처럼 읽혔다. `[math]::Floor`로 바꿨다. 예산을 보여주는 숫자는 올림 쪽으로 틀리면 안 된다. 처음에 이 증상을 위의 멈춘 타이머 탓으로 진단한 것은 틀렸다 — 두 버그가 같은 증상을 냈다.

**6단계 — 화면 개편 · 완료**
스킨 5종을 크기 3종으로 바꾸고, 막대에 시간 눈금과 소진 예상을 넣고, 메뉴를 18줄에서 8줄로 줄였다.

**7단계 (아직 안 함)**
모델별 상세 펼치기, 트레이 아이콘, 마우스 통과 + 전역 단축키.

## 9. 위험 요소

- **JSONL 스키마 변경**: Claude Code 업데이트로 필드명이 바뀌면 집계가 깨진다. 파싱 실패 시 위젯이 죽지 말고 "—"를 표시하고 계속 돌게 한다.
- **세션 파일 잠금**: Claude Code가 쓰는 중인 파일을 읽는다. 반드시 읽기 공유 모드로 열고, 실패하면 다음 폴링에서 재시도한다.
- **파일 수 증가**: 프로젝트가 쌓이면 스캔 대상이 늘어난다. mtime이 세션 창 밖인 파일은 열지 않고 건너뛴다.
- **문서화되지 않은 엔드포인트**: `/api/oauth/usage`는 공개 API가 아니라 Claude Code가 쓰는 것을 그대로 쓴다. 응답 형태가 바뀌면 동기화가 `unrecognized response`를 남기고 직전 캐시를 유지한다 — 화면이 비지 않는다. 그래도 안 되면 (d) 캐시로 자동 폴백된다.
- **토큰 만료**: 액세스 토큰이 만료되면 호출을 건너뛴다. 갱신은 Claude Code의 OAuth 흐름이 할 일이고, 위젯이 그것을 흉내 내지 않는다.
- **캐시가 오래됨**: (d) `cachedUsageUtilization`은 Claude Code가 받아올 때만 갱신된다. 실측 44시간. `resets_at`이 지났으면 %를 숨기고, 오래된 값에는 나이를 적는다.
- **자체 집계 ≠ 서버 집계**: JSONL 합산은 우리가 세는 값이라 Anthropic의 과금·한도 계산과 일치한다는 보장이 없다. 캐시 읽기 토큰이 청구 토큰의 20배를 넘기 때문에 둘을 따로 센다(`WindowBilled` / `WindowCacheRead`).

## 10. 스킨 계약

스킨은 호스트와 이름으로만 맞물린다. `widget.ps1`은 아래를 `FindName`으로 찾고 **있는 것만** 채운다. 필요 없는 이름은 빼면 된다.

| `x:Name` | 종류 | 채워지는 값 |
|---|---|---|
| `Root` | Border | 배경 설정이 적용되는 패널. `Tag="rows"`면 두 도구가 패널 하나를 나눠 쓴다(안쪽은 StackPanel) |
| `TxtTool` | TextBlock | `Claude` / `Codex` |
| `TxtWindow` | TextBlock | 짧은 창 이름 (`5시간`). `TxtUser`가 없고 필요하면 도구 이름이 앞에 붙는다 |
| `TxtState` | TextBlock | 상태 단어, 상태 색 |
| `TxtMain` | TextBlock | 사용률 %, 모르면 `--` |
| `TxtUsed` | TextBlock | "사용". %가 없으면 숨는다 |
| `TxtReset` | TextBlock | `2시간 13분 뒤 리셋` |
| `TxtNote` | TextBlock | 소진 예상, 또는 값이 없는 이유 |
| `BarTrack` / `BarFill` / `BarTick` | Border | 막대 바탕 / 쓴 양 / 지나간 시간. 한 `Grid`에 겹친다 |
| `LongGroup` | 아무 요소 | 긴 창 전체. 긴 창이 없으면(Codex Free) 숨는다 |
| `TxtLongWindow` / `TxtLong` / `TxtLongReset` | TextBlock | 긴 창 이름 / % / 리셋 |
| `LongTrack` / `LongFill` / `LongTick` | Border | 긴 창 막대 |
| `TxtUser` / `TxtPlan` | TextBlock | 사용자명(툴팁에 이메일) / 구독 등급 |
| `TxtTokens` / `TxtRequests` / `TxtUpdated` | TextBlock | 청구 토큰 / 요청 수 / 값의 나이 |

`Window`에는 `WindowStyle="None"`, `AllowsTransparency="True"`, `Background="Transparent"`가 필요하다. 높이는 `SizeToContent="Height"`. `-Skin <이름>`으로 연다. 메뉴에도 올리려면 `$Skins` 배열과 `strings.json`에 이름을 추가한다.

예전 이름(`simple1`, `simple2`, `border1`, `border2`, `border-both`, `border-both-noweek`, `detail-both`)은 `$RetiredSkins`가 가까운 크기로 바꿔 준다.

예전 요소 이름으로 만든 스킨은 고쳐야 한다. `Dot`과 `StaleBadge`는 `TxtState`가, `TxtSub`는 `TxtTokens`·`TxtRequests`·`TxtUpdated`가, `LongSep`은 `LongGroup`이 대신한다. 더 예전의 `TxtWeek`, `TxtWeekReset`, `WeekTrack`, `WeekFill`은 `TxtLong`, `TxtLongReset`, `LongTrack`, `LongFill`이다.

## 11. PowerShell 5.1에서 밟은 지뢰

전부 오류 없이 조용히 틀린 값을 내놓는 종류다. 그래서 하나하나 테스트로 고정했다.

- **`~/.claude.json`을 `ConvertFrom-Json`으로 파싱하면 안 된다.** 프로젝트 맵이 절대경로를 키로 쓰는데 파서가 키를 대소문자 구분 없이 다뤄서, `c:\...`와 `C:\...`가 중복 키로 충돌해 파싱 전체가 예외를 던진다. 필요한 값만 정규식으로 뽑는다.

- **`.ps1`에 한글을 넣지 않는다.** BOM 없는 스크립트를 ANSI로 읽어서 글자가 깨진다. 한글은 XAML과 `strings.json`에만 두고, 둘 다 UTF-8로 명시해서 읽는다. 같은 이유로 `Get-Content | Set-Content`로 이 파일들을 왕복시키면 안 된다.

- **`GetNewClosure()`한 스크립트블록은 복제된 스코프에서 돈다.** 만든 쪽이 나중에 대입한 `$script:` 변수도, 감싸는 함수 안에 정의된 함수도 보이지 않는다. 공유 상태는 해시테이블 하나에 담아 참조로 넘기고, 핸들러가 부를 함수는 스크립트 최상위에 둔다. 이걸 놓쳤을 때 `SourceInitialized` 핸들러가 중간에 예외로 끊겨서 그 뒤의 폴링 타이머가 시작되지 않았다. 위젯은 멀쩡히 떠 있는데 첫 프레임에서 멈췄다 — 죽은 위젯은 눈에 띄지만 멈춘 위젯은 안 띈다.

- **이벤트에 연결한 스크립트블록은 `(sender, args)`를 위치 인자로 받는다.** 형식 있는 매개변수를 두면 `DispatcherTimer` 같은 sender를 캐스트하려다 핸들러 안에서 예외가 나고, 그 예외는 아무 데도 드러나지 않는다. auto sync와 `Sync now`가 이렇게 죽었는데 위젯은 멀쩡해 보였다 — 캐시가 갱신을 멈추고, 5시간 창이 넘어가고, 재시작할 때까지 %가 회색이었다. 재시작은 직접 호출 경로라 정상으로 보였다. 핸들러는 매개변수를 받지 않게 하고, 실제 인자는 감싸는 스크립트블록이 넘긴다.

- **`[int]` 캐스트는 버림이 아니라 반올림이다.** `[int]3.58`은 `4`다. 남은 시간을 `[int]$span.TotalHours`로 계산하는 바람에 3시간 34분이 `4h 34m`으로 나왔다. 분은 그대로 맞아서 그럴듯해 보였고, 없는 한 시간의 여유가 있는 것처럼 읽혔다. 시간을 자를 때는 `[math]::Floor`. 예산을 보여주는 숫자는 올림 쪽으로 틀리면 안 된다.

- **`return $배열`은 파이프라인에서 낱개로 풀린다.** 호출한 쪽은 `byte[]` 대신 박싱된 원소가 든 `object[]`를 받는다. `.Length`는 그대로 맞아서 아이콘 디렉터리는 멀쩡해 보이는데, `BinaryWriter.Write`가 다른 오버로드를 골라 항목당 1바이트만 쓴다 — 헤더는 완벽하고 이미지는 없는 108바이트짜리 `.ico`가 나온다. `, $배열`로 반환한다.

- **`StrictMode 2.0`에서 파이프라인 결과에 `.Count`를 쓰면 안 된다.** 결과가 하나뿐이면 스칼라가 나와 `.Count`가 없다고 예외가 난다. 인자 계산 중에 터지면 그 검사가 통째로 건너뛰어지므로, 테스트가 조용히 통과한 척한다. `@(...)`로 감싼다.

- **`.ToString('M/d')`의 `/`는 리터럴이 아니라 문화권 날짜 구분자다.** ko-KR에서 `9-15`가 나온다. `[cultureinfo]::InvariantCulture`를 넘긴다.

- **`System.Drawing.Icon`은 PNG 압축 ICO 항목을 못 읽는다.** 셸은 Vista부터 읽지만 GDI+는 못 읽어서 로드하는 순간 터진다. 64px 이하는 DIB로 쓰고 큰 것만 PNG로 둔다.

## 12. 완료 기준

- Claude Code로 작업하는 동안 위젯 숫자가 5초 안에 따라 움직인다.
- `/usage`가 보여주는 값과 세션 창 토큰 합이 일치한다.
- 위젯을 켜 둔 채 1시간 방치했을 때 CPU 점유가 눈에 띄지 않고 메모리가 늘지 않는다.
- Claude Code를 껐다 켜도 위젯이 죽지 않는다.
