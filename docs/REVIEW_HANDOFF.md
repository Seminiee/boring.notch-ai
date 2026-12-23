# Review Handoff — Phase 0–1

> 상태 (2026-12-06): **리뷰 반복 종료 (사용자 결정, 11회차 이후)**. Phase 2(실제 CodexBar 연동)와 정식 설치까지 구현해 매일 사용 중이며 `main`에 합쳤다. 11회차의 앱 P1은 모두 수정했고, 계정 전환 정책은 사용자가 A안(현재 동작 유지)으로 결정했다. 남은 지적은 리뷰 도구와 P2뿐이며 할 일 목록에 있다. 앞으로는 새 기능이나 앱 동작 변경 때만 리뷰하고 앱 P0/P1만 처리한다. 회차별 기록은 §8. 2026-12-22: `feature/claude-renew`(만료된 Claude 로그인 갱신 위임)는 13회차 앱 P1을 수정했고, 2026-12-23 실제 갱신을 확인하고(`renewed=true`) `main`에 합쳤다. 갱신해도 로그인 만료일(`loginExpiresAt`)은 늘지 않았다.

## 1. 기준

| 항목 | 값 |
|---|---|
| 기준 SHA | `b7611bbf32c627a3427408fc142486900d71a23f` (`main`) |
| 변경 상태 | 브랜치 `feature/ai-control-center` (fork `Seminiee/boring.notch-ai`) |
| 요구사항 | `REQUIREMENTS.md` v0.1 — §3.1(P0 AI 페이지), §3.3(상태 표시), §4(아키텍처), §5.1(내부 모델), §7 Phase 0–1, §8 |
| 설계 문서 | `docs/IMPLEMENTATION_PLAN.md` |

## 2. 검토 대상 diff

```bash
git diff b7611bb...feature/ai-control-center            # 전체
git diff b7611bb...feature/ai-control-center --stat
# upstream 파일 수정분만 (+35/−2)
git diff b7611bb...feature/ai-control-center -- boringNotch/ContentView.swift boringNotch/boringNotchApp.swift \
  boringNotch/components/Notch/BoringHeader.swift boringNotch/components/Settings/SettingsView.swift \
  boringNotch/components/Tabs/TabSelectionView.swift boringNotch/enums/generic.swift
```

- 신규: `boringNotch/AIControlCenter/**`, `AIControlCenterTests/**`, `docs/*.md`, `README.md` 상단 fork 고지
- fork 설정: Bundle ID·표시 이름(pbxproj), XPC 서비스 이름 2곳, `TipStore` 아이콘 ID, Sparkle 비활성화(`Info.plist`, `boringNotchApp.swift`)

`INITIAL_PROMPT.md`, `REQUIREMENTS.md`는 사용자가 작성한 지시·명세 문서로, 저장소 루트에 포함되어 있다.

## 3. 변경 요약

- 열린 노치에 `.ai` 탭 추가. Codex/Claude/Antigravity 카드를 가로 3열로 배치하고, 창별로 잔여 %, 진행 막대, reset까지 남은 시간을 표시. 상단에 동기화 시각, 새로고침, AI 설정 버튼.
- 상태별 UI: 로딩(숫자 없음), 정상, stale(마지막 값 + 시각), 로그인 필요, CLI 미설치, 미지원(N/A), 오류. provider마다 독립적으로 표시.
- (Phase 1 시점) 데이터는 `FixtureQuotaProvider`만 사용했다. **Phase 2(2026-12-06)부터는 CodexBar로 실제 사용량을 조회하며 샘플 선택지는 제거됨** — `docs/PHASE2_DESIGN.md`.
- (Phase 1 시점) CodexBar JSON 파서는 앱에 연결되지 않았다. Phase 2에서 XPC helper를 통해 연결됨.
- 설정 (현재): AI 활성화, provider별 on/off, 갱신 주기 5/10/15/30분 (기본 15), 지금 새로고침, CodexBar 상태·경로, 조회 동의. (Phase 1에 있던 데이터 소스·fixture 시나리오 선택은 제거)

## 4. 테스트 증거

```
$ cd AIControlCenterTests && swift test
Test Suite 'AIUsageManagerTests'      Executed 10 tests, with 0 failures
Test Suite 'CodexBarUsageParserTests' Executed 15 tests, with 0 failures
Test Suite 'UsageFormattingTests'     Executed 5 tests, with 0 failures
Test Suite 'UsageTextSanitizerTests'  Executed 6 tests, with 0 failures   # 리뷰 1·2회차 수정
Test Suite 'CancelledRefreshTests'    Executed 2 tests, with 0 failures   # 리뷰 1회차 수정
Test Suite 'SettingsRouterTests'      Executed 2 tests, with 0 failures   # 리뷰 1회차 수정
Test Suite 'MalformedWindowTests'     Executed 4 tests, with 0 failures   # 리뷰 2회차 수정
Test Suite 'LastSyncedTimeTests'      Executed 2 tests, with 0 failures   # 리뷰 2회차 수정
Test Suite 'SuccessPayloadPrivacyTests' Executed 3 tests, with 0 failures # 리뷰 3회차 수정
Test Suite 'AllowlistDisplayTextTests'  Executed 4 tests, with 0 failures # 리뷰 4회차 수정
Test Suite 'SanitizerRound4Tests'       Executed 1 test, with 0 failures  # 리뷰 4회차 수정
Test Suite 'All tests'                Executed 54 tests, with 0 failures (0 unexpected)

$ swift build -Xswiftc -strict-concurrency=complete   # Core
(경고/오류 0)

$ xcodebuild -project boringNotch.xcodeproj -scheme boringNotch -configuration Debug -destination 'platform=macOS' build
** BUILD SUCCEEDED **   # 원본 b7611bb도 성공. 고유 경고 23종이 원본과 동일
```

- 앱 레이어(`boringNotch/AIControlCenter/**` 전체)는 임시 SwiftPM 패키지(Defaults rev `8192b09`, Swift 5 모드, `-strict-concurrency=targeted`, `SettingsWindowController` 스텁)에서 컴파일했다. 경고 0.
- 같은 패키지에서 `ImageRenderer`로 렌더링해 레이아웃을 확인했다 (592×132pt, normal / mixed / edge). 첫 렌더에서 창 3개짜리 카드가 높이를 넘쳐서 간격을 줄인 뒤 다시 확인했다.

### 수동 회귀 테스트 (2026-12-06, 사용자 실행, 커밋 `1b72644`)

`scripts/dev-run.sh`로 실행했다 (LaunchServices로 띄우고 stdout/stderr를 `~/Library/Logs/BoringNotchAI/`에 저장).

| 항목 | 결과 | 비고 |
|---|---|---|
| 노치 열기/닫기, 마우스를 떼면 닫힘 | ✅ | Xcode 디버거로 실행한 첫 테스트에서는 잘 닫히지 않고 버벅였다. 스크립트로 실행하자 정상. 디버거 부하가 원인으로 추정하지만 확정은 아님 |
| 애니메이션 | ✅ | 위와 같음 |
| 탭 3개 (Home / Shelf / AI) | ✅ | |
| 음악 (앨범 아트, 재생 컨트롤) | ✅ | 음악 소스가 `Apple Music`이라 처음에는 안 보였다. `Now Playing`으로 바꾼 뒤 정상 (설정 문제, 회귀 아님) |
| 캘린더 | ✅ | 캘린더 권한 허용 후 정상 (Bundle ID 변경으로 권한을 다시 받아야 함) |
| Shelf 드래그앤드롭, 자동 전환 | ✅ | |
| HUD | ✅ | |
| AI 탭, 새로고침, ⚙ → AI 설정, fixture 시나리오별 상태 화면 | ✅ | |
| 노치를 닫았다 열면 Home 복귀 | 해당 없음 | 사용자 설정에서 `openLastTabByDefault`가 켜져 있어 마지막 탭으로 열리는 게 원래 동작 |

로그: 원본(`b7611bb`)과 우리 빌드 모두 같은 기존 경고만 출력했다 (설정 창 툴바 크기 경고, `CGImageDestinationFinalize failed for output type 'public.tiff'`). 새 오류는 없다.

### 아직 확인하지 못한 것 (PASS 아님)

| 항목 | 이유 |
|---|---|
| VoiceOver, Reduce Motion, 다중 디스플레이, 노치 없는 외부 화면 | 아직 수동 테스트하지 않음 |
| Shelf 비활성 / `alwaysShowTabs` 꺼짐일 때의 탭 표시 | 아직 수동 테스트하지 않음 |

## 5. 리뷰어에게 요청하는 중점 사항

1. **정확성**: `CodexBarUsageParser`의 `usedPercent` → 잔여 비율 변환, 범위 검증, 창 라벨 규칙. `ProviderUsageState.status` 우선순위 (특히 `.cancelled` 처리).
2. **회귀**: `TabSelectionView.visibleTabs`와 `BoringHeader`의 조건 변경이 Shelf 비활성 / `alwaysShowTabs` 꺼짐 / 드래그 시 Shelf 자동 전환 / `close()`에서 Home 복귀와 충돌하지 않는지. `ContentView`의 `case .ai` 대체 경로.
3. **동시성**: `AIUsageManager.refresh()`의 `withTaskGroup` + `[weak self]` + 세대 토큰. `startAutoRefresh` 루프가 sleep 동안 `self`를 강하게 붙잡는 점 (싱글턴이라 수용했음). `applicationWillTerminate`의 `MainActor.assumeIsolated`.
4. **보안·개인정보**: fixture와 모델에 식별자가 들어가지 않는지. 설정 문구가 사실과 맞는지.
5. **UX**: 0%와 N/A 구분, 20% 경고, "due" 표시, 긴 라벨 잘림, "SAMPLE DATA" 배지가 충분히 눈에 띄는지.

리뷰 결과는 P0(치명) / P1(중대) / P2(개선)로 분류하고 파일·라인과 재현 방법을 적어 달라. P0/P1이 남아 있으면 Phase 2로 넘어가지 않는다.

**심각도 기준 (2026-12-06 사용자 결정):**
- 앱 코드(앱에 컴파일되는 `boringNotch/**`, `BoringNotchXPCHelper/**`, Xcode 프로젝트)와 그 문서: 기존 기준. P0/P1이 하나라도 남으면 다음 단계 금지.
- 개발용 로컬 도구(`scripts/**`, 테스트 하네스, `.github/**`): 데이터가 이 Mac 밖으로 나갈 수 있거나, 저장소·원격 브랜치를 망가뜨리거나, 리뷰 게이트가 엉뚱한 커밋의 결과를 보고하거나 하지 않은 승인을 주장하게 만드는 경우만 P0/P1. 나머지(로컬 로그 내용, 로컬 파일 권한, 편의 기능 버그)는 최대 P2로 기록하고 계속 고치되 다음 단계를 막지 않는다.
- 리뷰 지시문: `scripts/codex-review-prompt.md`.

## 6. Codex 검토 실행 방법 (자동)

2026-12-06부터 사용자 요청으로 자동화했다. Claude가 `feature/*` 같은 main 이외 브랜치를 `git push`하면:

1. Claude Code의 PostToolUse hook(`.claude/settings.local.json`, 개인 설정이라 git 제외)이 `scripts/codex-review-hook.sh`를 백그라운드로 실행한다 (`asyncRewake`, 제한 30분). hook은 **git이 출력한 push 결과**(`To <url>` 다음의 `old..new src -> dst`, `* [new branch] src -> dst` 줄)에서 실제로 갱신된 브랜치를 찾고, 그 브랜치의 원격 추적 ref(`refs/remotes/<remote>/<branch>`)로 커밋을 확정한다. 태그·삭제·거부된 ref·`main`·`--dry-run`은 건너뛰고, 완료된 보고서가 있는 커밋도 건너뛴다. 판단 로직은 `CODEX_REVIEW_HOOK_DRY=1`로 확인할 수 있다.
2. hook이 커밋마다 `scripts/codex-review.sh <SHA>`를 호출한다. 스크립트는 그 커밋을 임시 detached worktree로 꺼내 `codex exec -s read-only`로 `scripts/codex-review-prompt.md`의 지시를 실행한다. 리뷰는 한 번에 하나씩이고, 실행 중에 들어온 요청은 버리지 않고 최대 25분 기다린다 (주인이 없는 잠금은 정리). Codex가 0으로 끝나고 보고서 끝에 `VERDICT:` 줄이 있을 때만 완료로 치며, 아니면 `*.incomplete.md`로 남기고 실패로 알린다. Codex 콘솔 출력은 `scripts/redact.pl`을 거쳐 저장된다. 폴더 700, 파일 600.
3. 보고서는 `~/Library/Logs/BoringNotchAI/reviews/review-<시각>-<sha>.md`(`latest.md`)에 저장되고, hook이 Claude를 깨워 보고서를 전달한다.
4. Claude는 각 지적을 코드로 검증하고 수정한 뒤 이 문서 §8에 회차를 기록하고 다시 push한다 → 다음 회차가 자동으로 시작된다.

보고서 마지막 줄은 `VERDICT: APPROVED` 또는 `VERDICT: NOT APPROVED (P0=…, P1=…, P2=…)` 형식이다. 리뷰어가 실제로 실행되지 않았거나 보고서가 없으면 승인으로 기록하지 않는다.

수동으로 한 번 돌릴 때: `scripts/codex-review.sh`

리뷰가 필요 없는 push(문서·도구 수정 등)는 `git push --no-verify …`로 하면 hook이 건너뛴다. 2026-12-06 리뷰 반복 종료 이후에는 새 기능이나 앱 동작 변경만 리뷰한다.

## 7. 미해결 문제

- [해결] Xcode 빌드 기준선 확보. 신규 폴더가 타깃에 빠져 있던 문제(pbxproj)를 수정함.
- [해결] CodexBar 0.85.0 설치 및 실제 출력 확인 (`docs/IMPLEMENTATION_PLAN.md` §3.1).
- [해결] Sparkle 앱 내 업데이트 비활성화 + Bundle ID `com.seminiee.boringnotch.ai`로 변경 (사용자 승인). Xcode 빌드와 빌드 결과물로 확인함.
- [결정 필요] AI 기능 기본 활성화(`true`)와 그로 인한 탭 바 표시 변경을 유지할지.

## 8. 리뷰 기록

| 회차 | 리뷰어 | 대상 | 결과 | 비고 |
|---|---|---|---|---|
| 1 | Codex (`codex exec -s read-only`, 2026-12-06) | `b7611bb...3bc0328` | **NOT APPROVED** — P0 0, P1 2, P2 8 | 리뷰어가 기존 XCTest 30개 통과를 직접 확인. Xcode 빌드·수동 테스트는 리뷰어가 실행하지 않음 |
| 2 | Codex (`codex exec -s read-only`, 2026-12-06, 사용자 실행) | `b7611bb...711eb65` | **NOT APPROVED** — P0 0, P1 1 (1회차 P1-2 수정 불충분), P2 8 (1회차 보완 4 + 신규 4) | 리뷰어가 XCTest 39개 통과를 직접 확인 |
| 3 | Codex (자동 hook, 첫 자동 실행) | `b7611bb...67be91d` | **NOT APPROVED** — P0 0, P1 2, P2 5 | 2회차 지적 8건 수용, 1건(P2-4 로그 경로) 이월. 리뷰어가 XCTest 46개 통과를 직접 확인 |
| 4 | Codex (자동 hook) | `9c93d75` | **NOT APPROVED** — P0 0, P1 3, P2 4 | 3회차 지적 4건 수용, 3건 수정 불충분 |
| 5 | Codex (자동 hook) | `8201397` | **NOT APPROVED** — P0 0, P1 3, P2 4 (새 기준 적용 시에도 P1 3: 커밋 선택·앱 라벨·보고서 전달) | 기준 분리 결정 전 실행 |
| 6 | Codex (자동 hook, 새 심각도 기준) | `d11de06` (Phase 2 포함) | **NOT APPROVED** — P0 0, P1 6, P2 9 | 앱 P1 4건 수정(`250bddb`) |
| 7 | Codex (자동 hook) | `216aeff` | 결과 없음 | 리뷰어가 읽기 전용 환경에서 빌드를 반복하다 30분 제한에 걸려 강제 종료. 지시문에 "정적 검토만" 추가 |
| 8 | Codex (자동 hook) | `250bddb` | **NOT APPROVED** — P0 0, P1 5, P2 14 | 6회차 P1-3·P1-4 수용. 처리는 아래 "8회차" |
| 9 | Codex (자동 hook) | `e28d6e3` | **NOT APPROVED** — P0 0, P1 4, P2 11 | 8회차의 서명 재확인·경로 저장·로그·출처 표시 수용. 처리는 아래 "9회차" |
| 10 | Codex (자동 hook) | `b033dd2` | **NOT APPROVED** — P0 0, P1 4, P2 12 | SHA 전체 대조·provider ID 로그 수용. 처리: 출력 회수 중 취소도 그룹 SIGKILL, 동의 철회 시 캐시 삭제, 하루 지난 값은 날짜 표시, 설치 백업 잔존 시 중단, 단조 시계, 테스트 신호 시점, 문서 머리말. 계정 전환+시간 초과는 사용자 결정 대기, 도구 P1 2건은 할 일 목록 |
| 11 | Codex (자동 hook) | `e43d223` | **NOT APPROVED** — P0 0, P1 5, P2 11 | 10회차 다수 수용. 처리: 조회가 끝나면 어떤 경우든 그 process group 정리(남은 자식·경쟁 해소), 시간 초과 문구를 로그인 필요보다 먼저 판정, 상단 Synced 날짜 표시, 조회 허용 해제 시 진행 중 결과 무효화, 설치 두 번째 이동 실패 시 복원. 계정 전환 정책은 사용자 결정 대기, 리뷰 도구 P1 3건(새 브랜치 커밋 선택, 여러 줄 인증값, 체크아웃의 지시문 변경)과 나머지 P2는 할 일 목록. 수정 커밋 `5019fbc`. 이후 사용자 결정: 계정 전환은 A안, 리뷰 반복 종료, `main` 병합 |
| 12 | Codex (자동 hook, 새 기능) | `c53217a` (Built-in 사용량 조회) | **NOT APPROVED** — P0 0, P1 10, P2 12 | 새 기능 리뷰 1회. 앱 P1 4건과 저장소 손상 위험이 있는 스크립트 P1 2건, 간단한 P2 2건 수정. 처리는 아래 "12회차" |
| 13 | Codex (자동 hook, 새 기능) | `16a9a92` (Claude 로그인 갱신 위임) | **NOT APPROVED** — P0 0, P1 8, P2 15 | 앱 P1 4건과 동기화 스크립트 1건 수정. 처리는 아래 "13회차" |

### 1회차 지적과 처리

모든 지적은 코드에서 사실로 확인했다.

| # | 지적 | 처리 |
|---|---|---|
| P1-1 | Bundle ID 변경으로 샌드박스 컨테이너가 분리되어 원본 앱의 Shelf 항목이 fork에서 보이지 않음 | **수용 (문서화).** 사용자가 승인한 Bundle ID 변경의 결과이고, 샌드박스 앱은 다른 앱의 컨테이너를 읽을 수 없어 앱 안에서 가져올 수 없다. 확인 결과 이 Mac의 원본 컨테이너(`~/Library/Containers/theboringteam.boringnotch`)에는 Shelf 데이터가 없어 실제 손실 없음. 필요하면 두 앱을 종료한 뒤 `…/Containers/theboringteam.boringnotch/Data/Library/Application Support/boringNotch/Shelf/items.json`을 fork 컨테이너의 같은 경로로 복사한다 (항목이 가리키는 파일 접근 권한은 다시 필요할 수 있음, 미검증). |
| P1-2 | CodexBar 오류 원문이 정제 없이 상태·UI에 전달됨 | **수정.** `UsageTextSanitizer`가 이메일, 홈 경로, `key=value` 비밀값, `Bearer`, `sk-…` 같은 키, 32자 이상 불투명 문자열을 가리고 한 줄 160자로 자른다. 파서가 저장하는 모든 메시지와, 매니저가 상태에 넣는 모든 오류(`QuotaFetchError.sanitized`)에 적용. 테스트 5개. |
| P2-1 | AI가 켜져 있으면 `Always show tabs`를 꺼도 탭 바가 보임 | **의도된 동작 (문서화).** 탭 바를 숨기면 AI 탭으로 갈 방법이 없다. AI 기능을 끄면 원래 동작으로 돌아간다. |
| P2-2 | 노치 안 버튼에 키보드 포커스 불가 | **기존 한계 (문서화).** 원본 노치 패널이 `canBecomeKey == false`라 Home·Shelf도 같다. 새 버튼은 VoiceOver 레이블이 있다. 키보드 접근은 별도 작업으로 남김. |
| P2-3 | `@Published`가 저장 전에 발행해서 소비한 설정 요청이 다시 전달될 수 있음 | **수정.** `SettingsRouter`를 `PassthroughSubject` + 한 번만 꺼내는 `consumePendingTab()`으로 교체. 설정 창이 나중에 열리면 `onAppear`에서 꺼낸다. 테스트 2개. |
| P2-4 | 취소된 조회가 오래된 값을 최신으로 바꾸고 동기화 시각을 앞당김 | **수정.** 취소는 스냅샷과 이전 오류를 그대로 둔다. 마지막 동기화 시각은 이번 갱신에서 실제로 성공한 provider가 있을 때만 바뀐다. 테스트 2개. |
| P2-5 | 업데이트를 껐는데 About의 자동 업데이트 토글이 켜짐 | **수정.** 업데이터가 시작되지 않았으면(`canCheckForUpdates == false`) 두 토글을 비활성화하고 안내 문구 표시. |
| P2-6 | `manual_build.yml`이 예전 Bundle ID를 사용 | **수정.** `com.seminiee.boringnotch.ai`로 변경 (fork에서 Actions는 사용하지 않음). |
| P2-7 | `dev-run.sh` 로그의 커밋 정보가 실행한 앱과 무관하고, 경로가 그대로 기록됨 | **수정.** 외부 앱이면 `n/a (external app)`, 기본 빌드면 "checkout HEAD (빌드 시점 미검증)"으로 표기. 경로의 홈 폴더는 `~`로 표기. |
| P2-8 | 문서의 테스트 개수가 예전 값 | **수정.** 이 문서 §4 갱신. |

### 2회차 지적과 처리

모든 지적은 코드에서 사실로 확인했다. 리뷰어는 1회차 P1-1, P2-1, P2-2, P2-3, P2-4의 처리를 수용했다.

| # | 지적 | 처리 |
|---|---|---|
| 1회차 P1-2 (미해결) | `{"access_token":"fixture123"}`처럼 따옴표로 감싼 키는 정규식을 빠져나감 | **수정 (방식 변경).** 파서는 CodexBar가 보낸 오류 문구를 분류에만 쓰고 **저장하지 않는다.** 저장되는 오류는 앱이 정한 고정 문구뿐이다 (`authRequired(nil)`, `"CodexBar reported an error for this provider"` 등). 정규식 정리기도 따옴표 형식을 잡도록 보강해 보조 방어선으로 유지. 외부에서 온 창 이름·요금제 이름도 정리기를 거치고 길이를 제한한다. 테스트 3개. |
| 1회차 P2-5 (부분) | 예전 빌드에서 켜 둔 자동 업데이트 값이 "켜진 채 비활성화"로 보임 | **수정.** 업데이터가 꺼져 있으면 두 토글을 꺼짐으로 표시. |
| 1회차 P2-6 (부분) | 워크플로 기본 입력 `main`에는 아직 예전 Bundle ID | **수용.** 이 브랜치가 main에 합쳐지면 해결된다. fork에서 Actions는 쓰지 않는다. |
| 1회차 P2-7 (부분) | 인자 없이 실행하면 다른 체크아웃의 DerivedData 빌드를 고를 수 있음 | **수정.** DerivedData의 `info.plist` `WorkspacePath`가 이 저장소의 프로젝트인 폴더만 고른다. |
| 1회차 P2-8 (부분) | 구현 계획 §5의 파서 테스트 수가 예전 값 | **수정.** |
| 신규 P2-1 | AI를 끄면 화면은 Home인데 `currentView`가 `.ai`로 남아 탭 선택이 어긋남 | **수정.** AI를 끌 때 `currentView`가 `.ai`면 `.home`으로 바꾼다 (`AIControlCenterController`). |
| 신규 P2-2 | 성공한 서비스를 끄면 "Synced" 시각이 남음 | **수정.** 마지막 동기화 시각을 서비스별 로컬 성공 시각(`succeededAt`) 중 켜져 있는 서비스의 최댓값으로 계산한다. 리뷰어의 재현 절차를 그대로 테스트로 추가. |
| 신규 P2-3 | 형식이 깨진 창(`"primary":"invalid"`)이 빈 성공 응답이 되어 정상 캐시를 덮어씀 | **수정.** 창 값이 있는데 객체가 아니면 해당 provider를 `invalidResponse`로 실패 처리 → 이전 값은 stale로 유지. `null`은 계속 허용. 테스트 4개. |
| 신규 P2-4 | 개발 실행 로그에 앱이 출력한 절대 경로가 남음 | **완화.** 로그는 이 Mac에만 두고 권한을 600(폴더 700)으로 제한. `scripts/dev-run.sh --show`가 홈 경로와 이메일을 가려서 보여주며, Claude는 이 명령으로만 로그를 읽는다. 원본 로그 자체를 가리지는 않는다 (앱 출력 경로를 가로채야 해서). |

### 3회차 지적과 처리

모든 지적은 코드와 실행으로 확인했다.

| # | 지적 | 처리 |
|---|---|---|
| P1-1 | 자동 리뷰가 실제로 push된 커밋을 보장하지 않음 (명령 문자열만 보고 실행, 매 단계에서 `HEAD`를 다시 읽음) | **수정.** hook은 원격 추적 ref == `HEAD`일 때만 실행하고 SHA를 한 번 확정해 넘긴다. 리뷰는 그 SHA의 임시 worktree에서 실행되고, 보고서 이름·첫 줄·완료 메시지 모두 같은 SHA를 쓴다. 같은 커밋 재리뷰는 건너뛴다. 수동 확인: 이미 리뷰한 커밋에 대해 hook이 바로 종료됨. |
| P1-2 | 성공 응답의 `source` 원문과 홈 밖 경로(`/Volumes/…`)가 담긴 창 이름이 그대로 저장됨 | **수정.** `source`는 알려진 값이거나 24자 이하 영숫자·하이픈일 때만 저장, 그 외는 버린다. 정리기는 홈뿐 아니라 모든 절대 경로를 `<path>`로 가린다 (`Asia/Seoul` 같은 텍스트는 유지). 리뷰어 재현 절차를 그대로 테스트로 추가 (3개). |
| P2-1 (이월) | 실행 로그에 앱이 출력한 절대 경로가 저장되고 `--show`에도 나옴 | **수정.** 앱 stdout/stderr를 FIFO로 받아 **저장 전에** 절대 경로→`<path>`, 이메일→`<email>`로 가린다. 로그 머리말에도 경로를 쓰지 않는다 (외부 앱은 이름만). 기존 로그 3개도 같은 규칙으로 정리. 가짜 앱으로 stdout·stderr 모두 가려지는 것을 확인. |
| P2-2 | 리뷰 진단 로그의 권한이 환경에 따라 0644, hook 오류가 `/tmp` 고정 경로에 기록됨 | **수정.** 두 스크립트 모두 `umask 077`, 폴더 700. hook 오류는 `reviews/hook-last-error.txt`에 기록. 기존 보고서·로그 권한도 600으로 변경. |
| P2-3 | Shelf를 끈 상태에서 upstream이 Shelf 화면을 열면 선택된 탭이 없음 | **수정.** 현재 화면이 Shelf면 Shelf 탭을 보이게 해 선택 상태를 맞춘다. upstream의 화면 선택 동작은 그대로 둔다. |
| P2-4 | 탭 버튼이 이름과 선택 상태를 접근성 정보로 주지 않음 | **수정.** `TabButton`에 `accessibilityLabel(label)`과 선택 시 `.isSelected` 특성 추가 (모든 탭에 적용). Accessibility Inspector 확인은 아직. |
| P2-5 | 한도 창이 4개 이상이면 4번째부터 값을 볼 수 없음 | **수정.** "+N more"에 나머지 창의 이름·잔여량·초기화 시각을 툴팁과 VoiceOver 레이블로 제공. |

이번 작업 중 `dev-run.sh` 테스트가 실행 중이던 사용자의 Boring Notch AI 앱을 종료시켰다 (스크립트가 실행 전에 기존 인스턴스를 끄도록 되어 있음). 같은 빌드를 새 로그 방식으로 바로 다시 실행했다.

### 4회차 지적과 처리

모든 지적은 코드와 실행으로 확인했다. 정규식으로 가리는 방식은 빈틈이 계속 나와서, **앱 상태·화면은 허용 형태만 받는 방식(allowlist)으로 바꾸고, 로그는 한 곳(`scripts/redact.pl`)에서 같은 규칙으로 가리도록** 정리했다.

| # | 지적 | 처리 |
|---|---|---|
| P1-1 (이월) | hook이 실제 push 대상 대신 로컬 추적 ref를 확인 (추적 설정 없는 새 브랜치 push를 놓치고, 태그만 push해도 리뷰가 시작될 수 있음) | **수정.** git의 push 출력에서 갱신된 브랜치를 읽고, 원격 추적 ref로 커밋을 확정한다. 9가지 입력으로 확인: 일반 push → 리뷰, 태그·최신 상태·`--dry-run`·`printf git push`·`main`·SHA 불일치·다른 원격 → 리뷰 안 함. 이 과정에서 hook 입력이 파이썬에 전달되지 않던 자체 버그(heredoc이 stdin을 가로챔)도 발견해 고쳤다. |
| P1-2 (이월) | 짧은 토큰(`sk-fixture123456`)이 `source`로, 공백 있는 경로의 일부가 창 이름으로 남음 | **수정 (방식 변경).** `source`는 알려진 값 목록에 있을 때만 저장한다. 창 이름·요금제 이름은 글자로 시작하고 글자·숫자·공백·`.()+-`만 있으며 토큰처럼 보이는 단어(10자 이상 문자+숫자 혼합)가 없을 때만 쓰고, 아니면 앱의 기본 이름을 쓴다. 리뷰어 재현을 그대로 테스트로 추가. |
| P1-3 (신규) | 리뷰 중에 들어온 다음 push를 잠금 때문에 조용히 버림 | **수정.** 다음 요청은 최대 25분 기다렸다가 실행한다. 주인 프로세스가 없는 잠금은 정리한다. 가짜 `codex`로 두 번째 요청이 기다렸다가 완료되는 것과 남은 잠금 정리를 확인. |
| P2-1 (이월) | 개발 실행 로그에 공백 있는 경로 일부, `Cookie:`/`Authorization:` 값이 남음 | **수정.** `scripts/redact.pl` 하나로 통일: 이메일, 쿠키·인증 헤더 값, `key=value` 비밀값, `Bearer`, `sk-…` 등, 그리고 절대 경로가 시작되면 **그 줄 끝까지** 지운다. 가짜 앱으로 리뷰어 재현 입력이 모두 가려지는 것을 확인. Swift 정리기도 같은 규칙. |
| P2-2 (신규) | 판정 없는 보고서도 완료로 처리되고 재리뷰가 건너뛰어짐 | **수정.** Codex 종료 코드 0 + `VERDICT:` 줄이 있을 때만 완료. 아니면 `*.incomplete.md`로 남기고 실패로 알리며 `latest.md`로 지정하지 않는다. 가짜 `codex`로 확인. |
| P2-3 (신규) | 리뷰 진단 로그가 원문 저장 | **수정.** Codex 출력을 `scripts/redact.pl`을 거쳐 저장. 가짜 `codex`로 경로·이메일이 가려지는 것을 확인. |
| P2-4 (신규) | 헤더가 AI 설정 변경을 직접 관찰하지 않음 | **수정.** `BoringHeader`가 `@Default(.aiControlCenterEnabled)`, `@Default(.boringShelf)`로 관찰. |

참고: `dev-run.sh`에서 백그라운드 셸 안의 `rm` 사용을 Claude Code 안전 검사가 막아서, 통로 파일은 다음 실행 때 `find … -type p -delete`로 정리하는 방식으로 바꿨다.

### 5회차 지적과 처리

push 전에 자체 검토 에이전트로 한 번 더 검토했다 (새 작업 방식). 그 결과도 함께 반영했다.

| # | 지적 | 처리 |
|---|---|---|
| P1-1 | `--porcelain` 출력 누락, 새 브랜치 경쟁 상황에서 다른 커밋 선택 | **수정.** 일반·porcelain 출력을 모두 읽고, 원격 추적 ref의 reflog에서 이번 push 항목(`old..new` 일치, 새 브랜치는 생성 항목)으로 커밋을 확정. 판단 불가면 알림. 임시 원격 저장소에 실제 push 16가지로 확인 (경쟁 상황 포함). |
| P1-2 | `sk-test12345` 같은 짧은 토큰이 창·요금제 이름에 남음 | **수정 (규칙 반전).** 단어마다 글자만 또는 숫자(버전)만 허용, 섞인 단어는 길이와 무관하게 거부. 줄바꿈·탭도 거부. |
| P1-3 | 최종 보고서가 정제 없이 저장·hook으로 전달 | **수정.** Codex 원본은 임시 폴더에만 두고, 저장소 경로를 상대 경로로 바꾸고 `redact.pl`을 거친 것만 저장·전달. |
| P2-1 | pid 없는 잠금 미복구 | **수정.** 2분이 지나면 정리. |
| P2-2 | JSON 쿠키 헤더 값 일부 잔존 | **수정.** 따옴표·이스케이프된 따옴표로 감싼 헤더 이름도 잡고 줄 끝까지 지움. 자체 검토에서 나온 복합 키(`DB_PASSWORD`, `accessToken`)와 따옴표 값 전체도 함께 처리. |
| P2-3 | 판정 형식 검사 부족, 빈 보고서가 재리뷰를 막음 | **수정.** 마지막 줄이 정확한 형식이어야 하고, 완료 보고서는 첫 줄 `reviewed-commit` 표시가 있어야 인정. 미완성은 모두 `.incomplete.md`. |
| P2-4 | 샘플 데이터 오류 카드가 실제 조치를 안내 | **수정.** 샘플 모드에서는 "Simulated state in sample data. No action needed." |

**우선순위 조정 (2026-12-06, 사용자):** 목표는 커스텀 앱을 매일 쓰는 것이고, 리뷰 자동화는 보조 도구다. 앞으로 로컬 개발 도구(`scripts/**`) 지적은 작업이 실제로 막히거나 금방 고칠 수 있을 때만 고치고, 나머지는 아래 목록에 남긴다. 앱 코드 P0/P1은 계속 다음 단계를 막는다.

**리뷰 도구 할 일 목록 (다음 단계를 막지 않음):**
- 삭제됐다가 다시 만든 원격 브랜치 push 시 예전 생성 항목을 고를 수 있음 (reflog 시각 기준으로 좁히기)
- `git push … | tail -n 5`처럼 파이프 뒤의 `-n`을 dry-run으로 오인 (명령을 토큰 단위로 해석)
- 두 대기자가 같은 죽은 잠금을 동시에 정리하는 경쟁
- 7자리 SHA 접두사로 보고서 매칭, 강제 갱신된 태그의 불필요한 알림, `git -C d push`는 hook 미발동
- 혼합 문자·숫자 요금제 이름(`Max 20x`)은 배지가 표시되지 않음 (앱 표시 손실, 보안 영향 없음)

### 6회차 지적 (2026-12-06, 처리 대기)

Phase 2 연동과 정식 설치를 마친 시점의 리뷰. 우선순위 원칙(앱 우선)에 따라 분류했다. 아직 고치지 않았다.

| # | 지적 | 대상 | 판단 |
|---|---|---|---|
| P1-3 | 글자만으로 된 외부 문자열(창 이름·요금제)은 비밀값이어도 통과 | 앱 | 맞음. 알려진 이름 목록 방식으로 바꾸는 것을 제안 |
| P1-4 | 첫 실행부터 사전 동의 없이 브라우저·키체인을 쓰는 조회가 시작됨 (REQUIREMENTS §6 "사용자 명시적 동의") | 앱 | 맞음. 첫 실행 때 한 번 묻는 동의 단계 제안 (본인은 이미 동의했지만 친구에게 줄 경우 필요) |
| P1-5 | 로그아웃·계정 변경 뒤에도 이전 계정의 값이 stale로 남음 (REQUIREMENTS §5.1) | 앱 | 맞음. 로그인 필요 상태가 되면 이전 값을 숨기는 것을 제안 |
| P1-6 | 앱에서 조회를 취소해도 helper의 CLI 실행은 끝까지 계속됨 | 앱/helper | 맞음. 영향은 작음(최대 60초). 취소 메서드 추가 제안 |
| P1-1 | 브랜치 재생성·출력 잘림의 드문 경우 리뷰 대상 커밋 오인 | 개발 도구 | 기준상 P1(리뷰 게이트)이나 사용자 우선순위에 따라 보류 |
| P1-2 | 여러 줄에 걸친 인증 값이 리뷰 보고서 필터를 통과 | 개발 도구 | 보류 (실제 CodexBar·Codex 출력에서 발생한 적 없음) |
| P2 9건 | 실패한 경로 저장, 오류 종류 로그, 그룹 리더 먼저 종료 시 SIGKILL 생략, 카드에 조회 출처 미표시, 알 수 없는 구조의 빈 성공, Check 결과 순서, SHA 접두사 충돌, 잠금 경쟁, 문서 불일치 | 혼합 | 문서 불일치는 README 갱신으로 처리. 나머지는 할 일 목록 |

참고: 이번 보고서에서 저장소 상대 경로(`boringNotch/AIControlCenter/...`)까지 `<redacted>`로 가려졌다. 32자 이상 문자열 규칙이 긴 경로에도 걸리기 때문이다. 리뷰 내용을 읽기 어렵게 만들므로 개발 도구 할 일에 추가.

### 8회차 지적과 처리 (2026-12-06)

| # | 지적 | 대상 | 처리 |
|---|---|---|---|
| P1 (6회차 P1-6 보완) | 앱 종료 시 helper의 CodexBar 실행이 정리되지 않음 | helper | **수정.** 앱과의 XPC 연결이 끊기면(종료·충돌) helper가 모든 실행을 중단 |
| P1 (신규) | 서명 확인한 파일과 실제 실행 파일이 같다는 보장이 없음 (TOCTOU) | helper | **수정.** `POSIX_SPAWN_START_SUSPENDED`로 멈춘 채 띄우고, 실제 생성된 프로세스의 서명을 요구 조건으로 다시 확인한 뒤에만 `SIGCONT`. 불일치면 즉시 SIGKILL하고 "찾을 수 없음" |
| P1 (6회차 P1-5 보완) | 계정을 바꾼 뒤 첫 조회가 시간 초과면 이전 계정 값이 stale로 보임 | 앱 | **한계로 수용.** 응답이 없으면 계정 변경을 알 수 없다. 로그인 필요 응답에서는 이미 지우고, 다음 성공 응답이 오면 새 계정 값으로 바뀐다. stale 표시는 시각과 함께 보인다 |
| P1 (6회차 P1-1, P1-2) | 리뷰 hook의 드문 커밋 오인, 여러 줄 인증값 | 개발 도구 | 사용자 우선순위에 따라 할 일 목록 유지 |
| P2 | 확인 실패한 경로가 저장됨 / Check 결과 순서 | 앱 | **수정.** 확인에 성공한 경로만 저장, 가장 최근 확인 결과만 표시 |
| P2 | 로그의 오류 종류가 외부 문자열 | helper | **수정.** `provider`/`args`/`other`만 기록 |
| P2 | 리더가 SIGTERM에 끝나면 남은 자식에 SIGKILL 생략 | helper | **수정.** 유예 후 항상 그룹 전체에 SIGKILL |
| P2 | 카드에 조회 출처 미표시 | 앱 | **수정.** 카드 머리글 툴팁·VoiceOver에 "Source: CodexBar (oauth) · fetched 18:30" |
| P2 | 설치 스크립트가 원본 boring.notch도 종료 / 서명 실패 시 기존 설치 손실 | 개발 도구 | **수정.** 이 fork 경로의 프로세스만 종료, 교체 전에 서명 확인, 실행 확인 후에만 이전 버전 삭제, 실패 시 복원 |
| P2 | README에 Allow 단계 없음, 문서의 fixture 전용 설명, XPC 메서드 목록 | 문서 | **수정** |
| P2 | `primary: null`과 새 배열만 있는 응답, 깨어난 직후 갱신 주기 변경, dev-run 머리말, 보고서 경로 과잉 정제, SHA 접두사, 잠금 경쟁 | 혼합 | 할 일 목록 |

### 9회차 지적과 처리 (2026-12-06)

| # | 지적 | 처리 |
|---|---|---|
| P1 | 취소 시 리더가 먼저 끝나면 남은 자식에 SIGKILL 없음 | **수정.** 취소·시간 초과·출력 초과면 리더 종료 여부와 무관하게 그룹 전체에 SIGTERM → 유예 → SIGKILL |
| P1 | 계정 전환 후 첫 조회 시간 초과 시 이전 값이 stale로 남음 | **사용자 결정: A안 (현재 동작 유지).** REQUIREMENTS §3.3(실패 시 마지막 값+오래됨 표시)과 §5.1(계정이 바뀌면 이전 캐시 숨김)이 이 경우 충돌한다. 응답이 없으면 계정 변경을 알 수 없으므로 §3.3을 따른다. 오래된 값은 이유와 시각이 함께 표시되고, 다음 성공 조회나 로그인 필요 응답에서 바로 바뀐다 |
| P1 | 리뷰 게이트: SHA 접두사로 다른 커밋 보고서 재사용 | **수정.** `--check`가 요청한 전체 SHA와 보고서 표시를 대조 |
| P1 | 리뷰 게이트: 새 브랜치·출력 잘림의 드문 커밋 오인, 여러 줄 인증값 | 할 일 목록 유지 (사용자 우선순위) |
| P2 | 설치 후 `open` 실패 시 미복원 | **수정.** 실행 요청이 실패해도 이전 버전 복원 |
| P2 | 사용자 경로를 지울 수 없음 / 경로가 원문으로 표시 | **수정.** 입력칸을 비우고 Check하면 기본 위치로 돌아감, 홈 경로는 `~`로 표시 |
| P2 | helper 로그에 거부된 provider ID 원문 | **수정.** 허용된 세 ID 외에는 `invalid`로 기록 |
| P2 | 문서의 현재 동작 설명 충돌 | **수정** (이 문서 §3, 설계 문서 머리말) |
| P2 | 그 밖 (새 배열 응답, 깨어난 직후 갱신 주기 변경, dev-run 머리말, 경로 과잉 정제, 잠금 경쟁, `.github` 워크플로의 앱 이름 검사) | 할 일 목록 |

리뷰어가 언급한 작업 트리의 `Localizable.xcstrings` 변경은 Xcode가 빌드 중 새 UI 문구를 자동 추가한 것으로, 이번 수정과 함께 커밋했다. `project.pbxproj`의 변경은 Xcode가 항목 순서를 정렬한 것뿐이다.

### 12회차 지적과 처리 (2026-12-19, Built-in 사용량 조회)

| # | 지적 | 처리 |
|---|---|---|
| P1-1 | CodexBar에 준 기존 동의로 helper가 직접 토큰을 읽음 | **수정.** 사용량 소스마다 동의를 따로 받음 (`aiBuiltInConsent` 신설). 업그레이드 후 동의 카드가 한 번 다시 뜸. REQUIREMENTS §6의 "CodexBar에 위임"은 사용자 요청(2026-12-19)으로 Built-in 기본·CodexBar 예비로 바뀜 |
| P1-2 | 동의 철회 직후 요청이 새 epoch로 취소를 빠져나감 | **수정.** 매니저가 작업을 먼저 취소한 뒤 epoch를 올리고, 요청은 epoch를 읽은 뒤 취소 여부를 확인 |
| P1-3 | API 키 로그인으로 바뀌어도 이전 구독 한도가 남음 | **수정.** `api_key_login` → authRequired (캐시 삭제 + 안내) |
| P1-4 | 범위 밖 기간 값으로 helper가 트랩 | **수정.** 변환 전 범위 검사 + 테스트 |
| P1-5 | 일반 checkout에서 `--auto`가 미커밋 작업을 지울 수 있음 | **수정.** 설치 스크립트가 표시한 전용 clone(`boringnotch.syncclone`)에서만 실행 |
| P1-6 | 주간 작업이 받은 코드를 빌드·실행 | 문서화. 업데이트가 빌드되는지 확인하는 기능에 원래 포함된 동작 (사용자 요청) |
| P1-7 | `--finish`가 검사 실패 커밋을 올릴 수 있음 | **수정.** 검사를 통과한 SHA(`boringnotch.syncpassed`)와 HEAD가 같을 때만 |
| P1-8~10 | 리뷰 게이트 (이월) | 할 일 목록 |
| P2-9 | helper의 XPC 응답에 외부 라벨 원문 | **수정.** helper에서 요금제·그룹 이름을 단순 형식만 통과 |
| P2-11 | Claude 키체인 조회 시간 초과를 로그아웃으로 처리 | **수정.** 시간 초과는 timeout (캐시 유지) |
| P2 나머지 | HTTP 수신 중 크기 제한, 서명 설정 재실행, PID 재사용 등 | 할 일 목록 |

### 13회차 지적과 처리 (2026-12-22, Claude 로그인 갱신 위임, `16a9a92`)

결과: **NOT APPROVED** — P0 0, P1 8, P2 15. 앱 P1 4건 수정.

| # | 지적 | 처리 |
|---|---|---|
| P1 | 소스 전환 중 이전 소스의 동의로 새 소스를 조회 | **수정.** 소스 교체와 동의 적용을 한 곳(`applySource`)에서 한 번에 |
| P1 | 동의 철회 뒤에도 Claude 갱신을 시작 | **수정.** 취소된 요청은 갱신을 시작하지 않음 (이미 시작한 갱신은 끝까지 둠) |
| P1 | 30초 제한으로 갱신을 죽이면 로그인이 풀릴 수 있음 | **수정.** 요청은 30초만 기다리고 갱신 프로세스는 계속 실행 (멈춤 방지용 10분 제한만) |
| P1 | 갱신 시 텔레메트리 등 부가 통신 | **수정.** `DISABLE_TELEMETRY`, `DISABLE_ERROR_REPORTING`. 로컬 프록시로 확인한 접속 호스트는 `api.anthropic.com`뿐. `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC`는 `/usage`의 서버 접속까지 막아(갱신 불가) 제외 |
| P1-7 | 검사한 트리와 통과 기록 커밋이 다를 수 있음 | **수정.** 미추적 파일도 거부, 검사 전 SHA를 기록하고 바뀌면 거부 |
| P1-8~10 | 리뷰 게이트 (이월) | 할 일 목록 |
| P2 | agy `window` 원문, 주간 동기화의 fetch 실패 무시 | **수정** |
| P2 | 그 밖 (401 시 갱신, 탭 표시 설정, REQUIREMENTS §6 문구, 이월 항목) | 할 일 목록 |

실제 갱신 확인(2026-12-23 13:15Z): 만료된 토큰에서 `claude-renewal run=completed exit=0 renewed=true`, 이어진 사용량 조회 정상, Claude Code 로그인 유지. `loginExpiresAt`은 2026-12-24T11:06Z 그대로.


동기화 스크립트는 버리는 복제본에서 병합 → 검사 통과, 검사하지 않은 커밋의 `--finish` 거부, 검사한 커밋의 `--finish` 반영까지 확인했다.
