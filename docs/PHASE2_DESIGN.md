# Phase 2 설계 — 실제 CodexBar 연동

- 작성: 2026-12-06 · 기준 커밋 `484ff25`
- 목표: 노치 AI 탭에 Codex / Claude / Antigravity의 **실제 남은 한도**를 표시한다. (구현 후: 샘플 선택지는 설정에서 제거, 미리보기·테스트 전용)
- 범위 밖: 축소 노치 표시(Phase 3), 알림(Phase 4), 다중 계정.

## 1. 확인된 사실 (설계의 전제)

| 사실 | 근거 |
|---|---|
| 앱은 샌드박스(`com.apple.security.app-sandbox = true`). 앱이 실행한 자식 프로세스도 샌드박스를 물려받아 `~/.codex` 등 로그인 정보를 읽을 수 없다 | `boringNotch/boringNotch.entitlements` |
| 앱에 포함된 XPC helper는 샌드박스가 꺼져 있고, 같은 앱만 연결할 수 있다 (앱 번들 내 XPC 서비스) | `BoringNotchXPCHelper/BoringNotchXPCHelper.entitlements` |
| CodexBar 0.85.0은 launchd와 비슷한 최소 환경(`HOME`, `USER`, `PATH=/usr/bin:/bin:/usr/sbin:/sbin`)에서도 세 서비스 모두 정상 조회. 소요: codex 4초, claude 13초, antigravity 8초 | 2026-12-06 실측 |
| `CodexBarCLI`는 팀 ID `Y5PE65HELJ`로 서명됨. `anchor apple generic and certificate leaf[subject.OU] = "Y5PE65HELJ"` 조건 통과 | `codesign -v -R` 실측 |
| 출력 형식: 항상 배열, 성공은 `usage`, 실패는 `error{kind,code,message}`. `--provider`는 하나씩 | `docs/IMPLEMENTATION_PLAN.md` §3.1 |

## 2. 구조

```
AIUsageView ─ AIUsageManager ─ HelperQuotaProvider (앱, 샌드박스; 2026-12-19부터 Built-in/CodexBar 선택)
                                   │  XPC: runCodexBarUsage(providerID, executablePath)
                                   ▼
                           BoringNotchXPCHelper (샌드박스 없음)
                                   │  CodexBarProcessRunner: 서명 확인 → Process 실행
                                   ▼
                       /Applications/CodexBar.app/Contents/Helpers/CodexBarCLI
                         usage --provider <id> --format json --json-only
```

- **앱**은 CodexBar를 직접 실행하지 않는다. helper가 돌려준 `stdout`(바이트)과 종료 코드를 `CodexBarResultInterpreter`(Core, 순수 로직)가 해석한다.
- **helper**는 해석하지 않는다. 검증된 실행 파일을 정해진 인자로 실행하고 결과만 돌려준다.

## 3. 지켜야 할 규칙 (불변 조건)

**실행 (helper)**
1. 실행 파일은 서명 조건(팀 `Y5PE65HELJ`)을 통과해야 한다. 통과하지 못하면 실행하지 않고 "찾을 수 없음"으로 응답한다. 사용자가 경로를 직접 지정해도 같은 검사를 거친다.
2. 인자는 고정 배열이다: `["usage", "--provider", <id>, "--format", "json", "--json-only"]`. `<id>`는 `codex`, `claude`, `antigravity` 중 하나만 허용한다 (helper에서도 다시 검사). shell을 쓰지 않는다.
3. 환경 변수는 최소한만 넘긴다: `HOME`, `USER`, `LOGNAME`, `TMPDIR`, `PATH`(`/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin`), `NO_COLOR=1`. 그 밖의 앱 환경은 넘기지 않는다.
4. 제한시간 60초 (처음 45초로 잡았으나 앱 실행 중 한 번 40초 이상 걸린 사례가 있어 늘림; 앱 쪽 상한 75초). 넘으면 SIGTERM, 2초 뒤에도 살아 있으면 SIGKILL. 결과는 "시간 초과".
5. stdout은 최대 1 MiB까지만 읽는다. 넘으면 프로세스를 종료하고 "응답 오류"로 처리한다. stderr는 읽어서 버린다 (64 KiB 상한, 파이프가 막히지 않게). **stderr 내용은 앱으로 보내지도, 기록하지도 않는다.**
6. helper는 CodexBar 출력 내용을 디스크나 로그에 쓰지 않는다. 진단용으로 **실행 정보만** `~/Library/Logs/BoringNotchAI/helper-runs.log`(폴더 700, 파일 600, 최근 2000줄)에 남긴다: 시각, 서비스, 상태, 종료 코드, 걸린 시간, 출력 크기, 오류 분류 단어(예: `cookie`). 오류 문구 원문과 계정 정보는 남기지 않는다.
7a. helper Info.plist에 `XPCService.JoinExistingSession = true`. 없으면 helper와 그 아래 CodexBar가 사용자 로그인 세션 밖에서 돌아 키체인을 못 쓴다 (2026-12-06 실측: Claude는 쿠키 오류, Antigravity는 60초 시간 초과, Codex만 성공 → 추가 후 셋 다 성공).

**해석 (앱, Core)**
7. 종료 코드와 무관하게 stdout이 JSON이면 먼저 해석한다 (`--json-only`는 오류도 JSON으로 준다). 해석 결과에 요청한 provider가 없으면 응답 오류.
8. stdout이 비었거나 JSON이 아니면 종료 코드로 판단: 2 → CLI 없음(provider 쪽 도구 미설치), 4 → 시간 초과, 그 외 → 응답 오류.
9. 외부 문자열 처리 규칙은 Phase 1과 같다 (오류 문구는 저장하지 않음, 라벨은 허용 형태만, `source`는 허용 목록).

**갱신 (앱, Manager)**
10. 자동 갱신은 `로그인 필요`·`CLI 없음` 상태인 provider를 **60분 동안 건너뛴다**. 로그인 창이 반복해서 뜨는 것을 막기 위함이다. 수동 새로고침(↻)은 항상 실행한다.
11. 잠자기 직전(`NSWorkspace.willSleepNotification`)에 자동 갱신을 멈추고 진행 중인 조회 결과는 버린다. 깨어나면(`didWakeNotification`) 10초 뒤 자동 갱신을 다시 시작한다 (네트워크 복구 대기).
12. 데이터 소스나 실행 파일 경로를 바꾸면 이전 캐시를 버린다 (Phase 1 규칙 유지).

## 4. 실패했을 때 화면

| 상황 | 카드 표시 |
|---|---|
| CodexBar를 찾지 못함 / 서명 불일치 | "CodexBar not found" + 설정에서 경로 확인 안내 |
| 서비스 로그인 필요 (`error.kind=provider` + 로그인 문구) | "Sign-in required" + "Sign in to <서비스> on this Mac; CodexBar reuses that login." |
| provider 쪽 도구 없음 (exit 2) | "Not available" |
| 시간 초과 | "Timed out" (이전 값이 있으면 stale로 계속 표시) |
| 응답 오류 | "Couldn't read usage" (이전 값이 있으면 stale) |

## 5. 설정

- 데이터 소스: CodexBar만 사용 (2026-12-06 사용자 요청으로 Sample data 선택지 제거; 샘플은 미리보기·테스트 전용)
- CodexBar 상태 줄: "CodexBar 0.85.0 · verified" 또는 "Not found" (helper가 서명 확인 후 `--version` 실행)
- 고급: CodexBar 실행 파일 경로 (비우면 `/Applications/CodexBar.app/…`, 그다음 `~/Applications/CodexBar.app/…` 순서로 찾음)

## 6. 파일

| 파일 | 내용 |
|---|---|
| `BoringNotchXPCHelper/CodexBarProcessRunner.swift` (신규) | 서명 확인, 경로 탐색, Process 실행(규칙 1–6) |
| `BoringNotchXPCHelper/BoringNotchXPCHelperProtocol.swift`, `boringNotch/XPCHelperClient/BoringNotchXPCHelperProtocol.swift` | XPC 메서드 3개 추가 (두 사본 동일하게): `runCodexBarUsage(_:executablePath:epoch:)`, `codexBarVersion(_:)`, `cancelCodexBarRuns(before:)` |
| `BoringNotchXPCHelper/BoringNotchXPCHelper.swift` | 메서드 구현 (runner 호출) |
| `boringNotch/XPCHelperClient/XPCHelperClient.swift` | async 래퍼 2개 |
| `boringNotch/AIControlCenter/Core/CodexBarResultInterpreter.swift` (신규) | 규칙 7–9 |
| `boringNotch/AIControlCenter/HelperQuotaProvider.swift` (구 CodexBarQuotaProvider) | `QuotaProvider` 구현 (XPC 호출 + 해석) |
| `boringNotch/AIControlCenter/Core/AIUsageManager.swift` | 규칙 10 (수동/자동 구분, 60분 건너뛰기) |
| `boringNotch/AIControlCenter/AIControlCenterSettings.swift` | 데이터 소스 기본값, 경로 설정, 잠자기/깨어남 처리(규칙 11) |
| `boringNotch/AIControlCenter/Settings/AISettingsView.swift`, `Views/AIProviderCard.swift` | 설정 UI, 실패 문구 |

## 7. 테스트

| 대상 | 방법 |
|---|---|
| 해석 규칙 7–9 | XCTest: cb085 fixture × 종료 코드 0/1/2/3/4, 빈 출력, JSON 아님, 다른 provider만 있는 응답 |
| Runner 규칙 2–5 | XCTest (runner 파일을 테스트 패키지에 심볼릭 링크): 가짜 실행 파일로 인자 배열, 환경 변수, 제한시간+SIGKILL, 1 MiB 초과, 종료 코드, 서명 조건 주입 |
| 서명 확인 | 실제 CodexBarCLI 통과, 서명 안 된 가짜 실행 파일 거부 |
| Manager 규칙 10 | XCTest: 로그인 필요 상태에서 자동 갱신은 건너뛰고 수동은 실행 |
| 전체 | Xcode 빌드 → `scripts/dev-run.sh` 실행 → AI 탭에 실제 값이 나오는지, 같은 시각 `CodexBarCLI` 텍스트 출력과 비교 |

## 8. 위험

- CodexBar 업데이트로 출력 형식이 바뀌면 "Couldn't read usage"로 보인다. 앱이 멈추거나 잘못된 값을 보여주지는 않는다.
- CodexBar 메뉴바 앱도 자체적으로 조회하므로 두 앱이 비슷한 시점에 서비스에 요청할 수 있다. 기본 갱신 주기는 15분이라 부담은 작다.
- XPC helper가 처음 실행될 때 macOS가 권한 창을 띄우는지는 실제 실행으로 확인해야 한다.

## 9. 구현 결과 (2026-12-06)

- 위 설계대로 구현. 테스트 83개 통과 (runner: 인자·환경·시간 초과·SIGKILL·출력 상한·stderr·서명·`~` 경로·신호 종료 / 해석기 / 1시간 쉬기), Xcode 빌드 성공.
- 실제 앱에서 helper가 서비스별로 CodexBarCLI를 실행하고 모두 종료되는 것을 확인. 같은 시각 CodexBar 텍스트 출력과 비교할 값은 사용자 화면 확인으로 남김.
- push 전 자체 검토(별도 검토 에이전트): P0/P1 없음. 반영한 P2:
  - 신호로 끝난 프로세스는 종료 코드 -1로 처리
  - 출력 통로를 직접 닫지 않음 (helper 비정상 종료 방지)
  - 서명 조건 강화: `identifier "CodexBarCLI"` + Developer ID 조건
  - 경로 `~` 처리
  - 취소에 반응하는 대기, 타이머 정리
  - 종료 코드 2를 "Not available"로 표시하고 1시간 쉬기에 포함
  - 이전 값을 보여주는 카드 배지에 이유 표시 ("Sign-in needed · 14:30" 등)
  - 설정의 Check 버튼이 입력 중인 경로 사용
- 남긴 한계: 취소된 시도도 1시간 쉬기 시작 시각을 갱신함 (영향 작음). (손자 프로세스 종료 문제는 §9.1의 process group 처리로 해소)

### 9.1 실제 앱 문제와 해결 (2026-12-06)

| 증상 (사용자 보고) | 원인 | 해결 |
|---|---|---|
| Claude, Antigravity 값을 못 가져옴 | helper가 사용자 로그인 세션에 참여하지 않아 키체인 접근 불가 → Claude는 브라우저 쿠키 복호화 실패(`kind:provider,cookie`), Antigravity는 60초 시간 초과. Codex는 파일만 읽어서 성공 | helper Info.plist에 `JoinExistingSession = true`. 실측: codex 3.5초, antigravity 7.9초, claude 10.6초 모두 성공 |
| 설정에 Sample data가 보임 | 데이터 소스 선택지에 샘플이 남아 있었음 | 선택지 제거, 항상 CodexBar |

진단 과정에서 실행 방식을 `Process`에서 `posix_spawn`으로 바꿨다. CodexBar를 자기 프로세스 그룹에서 실행하므로, 시간 초과 때 CodexBar가 띄운 하위 프로세스까지 함께 종료된다(§9의 남긴 한계 해소). 함께 시도한 responsibility disclaim(비공개 API)은 원인이 아니어서 제거했다.

## 부록: Built-in 사용량 조회 (2026-12-19)

CodexBar 없이 helper가 직접 조회하는 기본 방식. CodexBar는 설정에서 고를 수 있는 예비 수단으로 남김.

- `BoringNotchXPCHelper/NativeUsageFetcher.swift`: 서비스별 로그인 정보를 **읽기만** 하고 사용량을 조회한 뒤, CodexBar와 같은 JSON 형식(숫자, 고정 라벨, 고정 오류 코드만)으로 앱에 넘긴다. 앱은 기존 `CodexBarUsageParser`와 허용 목록을 그대로 쓴다.
  - Codex: `~/.codex/auth.json` → `GET https://chatgpt.com/backend-api/wham/usage`
  - Claude: `/usr/bin/security find-generic-password -s "Claude Code-credentials" -w` (Apple 서명 확인) 또는 `~/.claude/.credentials.json` → `GET https://api.anthropic.com/api/oauth/usage`
  - Antigravity: `agy usage --json` (Google 팀 `EQHXZ8M8AV` 서명 확인, 빈 임시 작업 폴더, 자동 업데이트 끔)
- helper는 토큰 endpoint를 호출하지 않고 토큰을 저장·기록·전달하지 않는다 (직접 갱신하면 CLI의 refresh token이 바뀌어 로그인이 풀린다).
- Claude 만료 시에는 서명 확인한 Claude Code로 `claude -p /usage --safe-mode --no-session-persistence`(모델 호출 없음)를 실행해 **Claude Code가 스스로** 갱신·저장하게 한 뒤 키체인을 다시 읽는다 (CodexBar의 위임 방식). 갱신 프로세스는 취소로 죽이지 않고, 실패 후 5분간 재시도하지 않는다. 갱신 실패는 캐시를 유지(`renew_failed`), refresh token까지 만료면 `sign_in_expired`.
- 요청은 고정 호스트로만, 리다이렉트를 따르지 않고(Authorization 유출 방지), 쿠키·캐시 없음, 응답 1 MiB 제한.
- 취소는 CodexBar 실행과 같은 epoch 방식 (`cancelCodexBarRuns(before:)`가 둘 다 멈춤).
- 오류 코드 → 앱 문구: `CodexBarUsageParser.nativeError(code:provider:)`. 알 수 없는 코드는 일반 문구.
- 참고 구현: CodexBar (MIT, Peter Steinberger) `Sources/CodexBarCore/Providers/{Codex,Claude,Antigravity}`.
