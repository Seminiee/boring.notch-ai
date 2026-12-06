# AI Control Center — Implementation Plan

- 기준: `REQUIREMENTS.md` v0.1, `INITIAL_PROMPT.md`
- 작성일: 2026-12-05
- 기준 커밋: `b7611bbf32c627a3427408fc142486900d71a23f` (`main`, origin = `git@github.com:TheBoredTeam/boring.notch.git`)
- 범위: Phase 0(조사·기준선)과 Phase 1(fixture 기반 AI UI). Phase 2(실제 CodexBar 연동)는 검토 통과 후 진행.

## 1. 환경 및 기준선 (Phase 0)

| 항목 | 확인 결과 | 근거 |
|---|---|---|
| macOS | 27.2.1 (26B131), arm64 | `sw_vers` |
| Xcode | 27.2 (27B52) | `xcodebuild -version` |
| Swift | 6.4.2 | `swift --version` |
| 앱 배포 대상 | macOS 14.0, Swift 5 모드, `SWIFT_STRICT_CONCURRENCY = targeted` | `boringNotch.xcodeproj/project.pbxproj` |
| Bundle ID | 원본 `theboringteam.boringnotch` → fork에서 `com.seminiee.boringnotch.ai`로 변경 (XPC helper: `com.seminiee.boringnotch.ai.BoringNotchXPCHelper`), 표시 이름 "Boring Notch AI" | pbxproj, §6-3 |
| 프로젝트 구조 | `objectVersion = 70`. `boringNotch/` 본체는 파일을 하나씩 등록하는 일반 `PBXGroup`이고, `private`·`BoringNotchXPCHelper`만 `PBXFileSystemSynchronizedRootGroup`. → `boringNotch/AIControlCenter`를 동기화 그룹으로 등록함 (최초 조사에서 잘못 판단했다가 Xcode 빌드 실패로 발견, §1 참조) | pbxproj |
| 테스트 타깃 | 없음 (앱 + XPC helper 타깃만 존재) | pbxproj `productType` |
| Scheme | `*.xcscheme`이 `.gitignore`에 포함되어 저장소에 없음 | `.gitignore` |
| 라이선스 | GPL-3.0 (`LICENSE`), `THIRD_PARTY_LICENSES` 존재. 둘 다 수정하지 않음 | 저장소 루트 |
| 자동 업데이트 | 원본은 Sparkle + 원본 appcast. fork에서는 비활성화 (§6-3) | `Info.plist`, `boringNotchApp.swift` |
| CLAUDE.md / AGENTS.md | 없음 | 저장소 루트 |
| `codexbar` | **미설치** (PATH, `/Applications`, `~/Applications`, Homebrew 모두 없음) | `which`, `ls`, `brew list` |
| `codex` CLI | 0.169.0 설치됨 (`review`, `exec` 하위 명령 있음) | `codex --version` |

### 빌드 기준선 (2026-12-05)

처음에는 Xcode 최초 실행 구성 요소(`DVTDownloads.framework`)가 없어 `xcodebuild`가 실패했다. 사용자가 `sudo xcodebuild -runFirstLaunch`를 실행한 뒤 아래 명령으로 빌드했다.

```
xcodebuild -project boringNotch.xcodeproj -scheme boringNotch -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath <scratch> build
```

| 대상 | 결과 | 경고 (중복 제거 후) |
|---|---|---|
| 원본 `b7611bb` (별도 worktree) | ✅ BUILD SUCCEEDED (약 40초) | 23종 |
| `feature/ai-control-center` 첫 시도 | ❌ `TabSelectionView.swift:30: type 'Defaults.Key<Value>' has no member 'aiControlCenterEnabled'` — 신규 파일이 타깃에 포함되지 않음 | — |
| 동기화 그룹 등록 후 | ✅ BUILD SUCCEEDED, AI 파일 10개 컴파일 | 23종, 원본과 **완전히 동일** (새 경고 0) |

빌드된 앱 확인: `CFBundleIdentifier = com.seminiee.boringnotch.ai`, `CFBundleDisplayName = Boring Notch AI`, `SUFeedURL` 없음, `SUEnableAutomaticChecks = false`, XPC helper `com.seminiee.boringnotch.ai.BoringNotchXPCHelper`, ad-hoc 서명. (`CFBundleName`은 `Info.plist`의 `$(PRODUCT_NAME)` 값인 "Boring Notch"가 그대로 남음 — 표시에는 영향 없음)

기존 기능 회귀(음악, 캘린더, Shelf, HUD, 설정, 열기/닫기)는 2026-12-06 사용자 수동 테스트로 확인했다 (`docs/REVIEW_HANDOFF.md` §4).

## 2. 실제 소스 조사 결과

| 관심사 | 위치 (파일:심볼) | 메모 |
|---|---|---|
| 페이지 열거형 | `boringNotch/enums/generic.swift` `NotchViews { home, shelf }` | AI는 `.ai` 케이스로 추가 |
| 탭 목록·UI | `boringNotch/components/Tabs/TabSelectionView.swift` 전역 `tabs`, `TabSelectionView` | 아이콘 Capsule 탭, `matchedGeometryEffect` |
| 탭 표시 조건 | `boringNotch/components/Notch/BoringHeader.swift` `(!tvm.isEmpty \|\| coordinator.alwaysShowTabs) && Defaults[.boringShelf]` | 원본은 Shelf가 꺼지면 탭 전체가 숨겨짐 |
| 페이지 전환 | `boringNotch/ContentView.swift` `NotchLayout()` 안의 `switch coordinator.currentView` | 유일한 `NotchViews` switch |
| 현재 페이지 상태 | `boringNotch/BoringViewCoordinator.swift` `@Published currentView` (싱글턴, `@MainActor`) | |
| 노치 열기/닫기 | `boringNotch/models/BoringViewModel.swift` `open()`, `close()` | `close()`에서 `openLastTabByDefault`가 꺼져 있으면 `.home`으로 복귀, Shelf에 항목이 있으면 `.shelf` |
| 드래그 시 Shelf 강제 전환 | `ContentView.onChange(vm.anyDropZoneTargeting)`, `boringNotchApp.swift` `handleDragEntersNotchRegion` | AI 탭이 이 흐름을 방해하지 않음 |
| 크기 | `boringNotch/sizing/matters.swift` `openNotchSize = 640×190` (고정), `getClosedNotchSize()`는 `auxiliaryTopLeft/RightArea`, `safeAreaInsets` 사용 | 열린 노치 콘텐츠 영역은 약 616×130pt |
| 축소 노치 우선순위 | `ContentView.NotchLayout()`의 if 체인: hello → 배터리 알림 → inline HUD → 음악 Live Activity → 얼굴 → (open) 헤더 → 빈 영역 | Phase 3에서 이 체인의 맨 끝에만 끼워 넣어야 함 |
| HUD | `BoringViewCoordinator.toggleSneakPeek`, `sneakPeek`, `OpenNotchHUD`, `InlineHUD` | 수정 없음 |
| 설정 저장 | `Defaults` 패키지 (`boringNotch/models/Constants.swift` `extension Defaults.Keys`) + 일부 `@AppStorage` | AI 키도 `Defaults` 사용 |
| 설정 UI | `boringNotch/components/Settings/SettingsView.swift` 문자열 기반 `selectedTab` + `NavigationLink(value:)` | `SettingsWindowController.shared.showWindow()` |
| 앱 생명주기 | `boringNotch/boringNotchApp.swift` `AppDelegate.applicationDidFinishLaunching`, `applicationWillTerminate` | |
| 테스트 진입점 | 없음 | §5 참조 |

## 3. CodexBar 연동 검증 상태

- 확인한 문서 (2026-12-05, main 브랜치, 커밋 SHA는 페이지에 표시되지 않음): `docs/cli.md`, `Sources/CodexBarCLI/CLIHelp.swift`, `docs/providers.md`.
- **설치된 버전 없음.** `--help` 출력과 실제 JSON은 확인하지 못함. 아래 내용은 모두 문서 기준.

| 항목 | 문서 내용 | 구현 반영 |
|---|---|---|
| 실행 파일 | `/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI`, 심볼릭 링크 `codexbar` (`/usr/local/bin`, `/opt/homebrew/bin`) | Phase 2: 사용자가 지정하거나 검증한 절대 경로만 사용. PATH 검색 안 함 |
| 명령 | `codexbar usage --provider <id> --format json [--source auto\|web\|cli\|oauth\|api]` | Phase 2 |
| JSON | 단일 provider면 최상위 객체. `usage.primary/secondary/tertiary` = `{usedPercent (0–100), windowMinutes, resetsAt (ISO-8601)}`, `usage.updatedAt`, `usage.identity{accountEmail, loginMethod…}`, `source`, `rateWindowLabels`(선택) | `CodexBarUsageParser`가 이 형태를 처리. `remaining = (100 − usedPercent)/100` |
| `--provider all` 출력 | 배열인지 **문서에 없음** | 파서가 객체와 배열을 모두 허용 (미검증) |
| 오류 JSON | 형태 **문서에 없음** (`--json-only`이면 오류도 JSON) | 문자열 또는 `{kind/code/message}`를 허용하고 보수적으로 분류 (미검증) |
| 종료 코드 | 0 성공, 1 인자·예상치 못한 오류, 2 provider 실행 파일 없음, 3 파싱 오류, 4 타임아웃. 인증 만료 전용 코드는 없음 | Phase 2 매핑 예정 |
| Codex | primary = 세션(300분), secondary = 주간(10080분). OAuth → CLI RPC 순서. 웹 대시보드는 opt-in | "Session/Weekly"로 표시. ChatGPT 모델별 한도로 표기하지 않음 |
| Claude | 세션(5h), 주간, 모델별 창(문서 예시에는 "Sonnet"). OAuth → CLI PTY → Web | 세 번째 창의 라벨은 `rateWindowLabels`가 있으면 그것을 쓰고, 없으면 기간 기반 라벨 |
| Gemini | 기본: Gemini CLI OAuth 쿼터(`retrieveUserQuota`). opt-in: 웹 5시간·주간 한도(쿠키) | **사용하지 않음** — 개인용 Gemini CLI가 2026년 6월 종료되어 Antigravity로 대체 (§3.1) |
| Keychain/쿠키 | `CODEXBAR_DISABLE_KEYCHAIN_ACCESS=1`, `cookie refresh --allow-keychain-prompt`, 거부 후 6시간 쿨다운 | Phase 2: 자동 갱신이 프롬프트를 반복 띄우지 않도록 기본값은 프롬프트 없는 경로. 사용자 동의 필요 |

**요구사항과의 차이점:** REQUIREMENTS §5.1의 `remainingFraction`은 CLI에서 직접 오지 않고 `usedPercent`에서 계산한다. 단위(0–100)는 문서 예시(28 → "72% left")로 확인했지만 실제 출력으로는 아직 확인하지 못했다.

### 3.1 설치 버전 실측 (CodexBar 0.85.0, build 178, 2026-12-05)

`/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI usage --provider <id> --format json --json-only`를 provider별로 실행했다. 원본 출력은 세션 임시 폴더에만 두었고, 저장소에는 값을 모두 합성으로 바꾼 `cb085_*` fixture만 넣었다.

| provider | 결과 | 응답 시간 |
|---|---|---|
| codex | ✅ `source: oauth`, Session(300분)/Weekly(10080분), plan `plus`, `dataConfidence: exact` | 약 4초 |
| claude | ✅ `source: claude`, Session/Weekly, plan `Pro`, `dataConfidence: percentOnly`. 모델별 창 없음 | 약 10초 |
| antigravity | ✅ `source: cli`, primary "Gemini Models"(주간) + `extraRateWindows[0]` "Gemini weekly" | 약 7초 |
| gemini | ❌ exit 1, `error.kind = provider`, "Not logged in to Gemini…" | 즉시 |

문서와 다른 점 (파서에 반영함):
- 최상위가 항상 **배열**이다.
- `rateWindowLabels`가 `usage` 안이 아니라 entry 최상위에 있다.
- 오류 형태는 `{kind, code, message}`. 인자 오류는 `"provider": "cli"`, `kind: "args"`로 온다. 예전에는 조용히 무시했지만 이제 오류로 표시한다.
- Antigravity는 `extraRateWindows`가 따로 있다. 원본 `id`는 계정별 값일 수 있어서 저장하지 않는다.
- 최상위 `version`은 CodexBar가 아니라 Codex CLI 버전이다.
- `--provider`는 하나만 받는다 (쉼표 목록은 인자 오류). Phase 2는 provider별로 따로 호출한다.
- 오류 메시지 표시 버그 수정: 예전에는 `kind`("provider")를 메시지로 보여줬다.

**결정 (2026-12-05, 사용자 승인):** Gemini 카드를 **Antigravity 카드로 교체**했다. Google이 개인 사용자용 Gemini CLI를 2026년 6월 18일 종료하고 Antigravity CLI로 옮겼다고 여러 매체가 보도했다 (Google 공식 공지 원문은 확인하지 못함). 사용자는 Antigravity에 로그인했고 조회도 성공했다. `AIProvider.gemini`를 `.antigravity`로 바꾸고, 카드 제목은 "Antigravity", 창 라벨은 CodexBar가 준 그대로("Gemini Models", "Gemini weekly") 표시한다. 설정 키는 `aiProviderAntigravityEnabled`. CodexBar의 `gemini` 응답은 이제 무시한다. gemini.google.com 웹 쿠키로 읽는 Gemini 앱(채팅) 한도는 성격이 다른 지표라 범위 밖이며, 필요하면 나중에 별도 provider로 추가한다.

## 4. 설계

### 모듈 배치

```
boringNotch/AIControlCenter/
  Core/                         # Foundation + Combine만 사용 → SwiftPM으로 테스트
    UsageModels.swift           # AIProvider, QuotaWindow, UsageSnapshot, QuotaFetchError, ProviderStatus, ProviderUsageState
    CodexBarUsageParser.swift   # 문서 기반 JSON → UsageSnapshot (Phase 2 어댑터가 사용)
    QuotaProvider.swift         # QuotaProvider 프로토콜, FixtureQuotaProvider, FixtureScenario
    AIUsageManager.swift        # @MainActor ObservableObject: 동시 조회, 중복 합치기, 세대 토큰, 자동 갱신
    UsageFormatting.swift       # %, 경고 기준, 카운트다운, VoiceOver 문구
  AIControlCenterSettings.swift # Defaults 키, AIControlCenterController(설정 → 매니저), SettingsRouter
  Views/AITheme.swift, AIUsageView.swift, AIProviderCard.swift
  Settings/AISettingsView.swift
AIControlCenterTests/           # SwiftPM 테스트 하네스 (Sources/AIControlCenterCore → ../../boringNotch/AIControlCenter/Core 심볼릭 링크)
```

### upstream 변경 (6개 파일, +35/−2)

| 파일 | 변경 |
|---|---|
| `enums/generic.swift` | `NotchViews.ai` 추가 |
| `components/Tabs/TabSelectionView.swift` | `aiTab`, `visibleTabs` (Shelf가 꺼져 있으면 Shelf 탭 제외, AI가 켜져 있으면 AI 탭 추가). `import Defaults` |
| `components/Notch/BoringHeader.swift` | 탭 표시 조건에 `\|\| Defaults[.aiControlCenterEnabled]` 추가 |
| `ContentView.swift` | `case .ai`: 활성화 상태면 `AIUsageView`, 아니면 Home으로 대체 |
| `components/Settings/SettingsView.swift` | 사이드바 "AI" 항목, `case "AI"`, `SettingsRouter` 구독 (노치의 ⚙ 버튼이 AI 설정 탭을 엶) |
| `boringNotchApp.swift` | 실행 시 `AIControlCenterController.shared.start()`, 종료 시 `stop()` |

### 설계 근거

- **가로 3열 카드**: 열린 노치 높이가 190pt로 고정이고 다른 모든 페이지가 이 크기를 공유한다. 명세 개념도처럼 세로로 쌓으면 넘치고, `openNotchSize`를 바꾸면 기존 페이지와 애니메이션에 회귀가 생긴다. 창 3개짜리 최악의 경우를 592×132pt에서 렌더링해 확인했다. 카드당 최대 3개 창을 표시하고 나머지는 "+N more"로 표시한다.
- **상태 모델**: 마지막 성공 스냅샷과 마지막 오류를 따로 저장한다. 둘 다 있으면 `stale`(값 + "Stale · 시각"), 스냅샷 없이 오류만 있으면 오류 종류별 안내를 표시한다. 실패해도 값을 만들어 내지 않는다.
- **경쟁 방지**: 데이터 소스나 provider 집합이 바뀌면 세대(generation)가 증가하고, 이전 세대의 늦은 결과는 버린다. 소스가 바뀌면 캐시를 비운다 (다른 소스·계정의 값을 보여주지 않음).
- **중복 갱신**: 진행 중인 `refresh()`가 있으면 같은 Task를 반환한다.
- **표시 규칙**: %는 내림 (19.9% → 19%, 남은 양을 과대 표시하지 않음). 20% 미만이면 빨간색 + ⚠ 아이콘 + VoiceOver "low". 미조회(nil)는 점선 트랙과 "N/A"로 표시해 0%(빈 실선 트랙, 빨간 "0%")와 구분한다. reset 시각이 지나면 "due"로 표시하고 100%로 가정하지 않는다.
- **fixture 표시**: fixture 소스일 때는 상단에 노란 "SAMPLE DATA" 배지를 항상 표시한다. Phase 1에서 선택할 수 있는 데이터 소스는 fixture 하나뿐이다.
- **기본값**: `aiControlCenterEnabled = true`. 개인 포크에서 바로 보이도록 한 선택이다. 부작용: AI가 켜져 있으면 `alwaysShowTabs`가 꺼져 있거나 Shelf가 비활성이어도 탭 바가 보인다. 갱신 주기 기본값 15분(5/10/15/30).
- **보안**: 파서는 `accountEmail`/`accountOrganization`을 모델에 넣지 않는다 (테스트로 확인). Phase 1에는 프로세스 실행과 네트워크 접근이 없고, 디스크 쓰기는 `Defaults`(UserDefaults) 설정 값뿐이다.

## 5. 테스트 계획과 현재 결과

| 범위 | 방법 | 상태 |
|---|---|---|
| 파서: 0/18/20/72/100%, nil, 범위 밖 값·NaN·bool, 여러 창, 서로 다른 reset 시각, 잘못된 timestamp, 잘린 JSON, usage 누락, 배열 + 부분 오류, 알 수 없는 provider, CodexBar 0.85.0 실측 형태 | `AIControlCenterTests` XCTest | ✅ 15 tests |
| 포맷: %, 내림, 경고 기준, 카운트다운, 접근성 문구 | XCTest | ✅ 5 tests |
| 매니저: 전체 성공, provider별 독립 실패, stale 유지, 중복 갱신 합치기, 소스 변경 중 늦은 응답 폐기, provider 비활성화, provider 불일치 거부, shutdown, 자동 갱신 시작·중지, fixture 시나리오 | XCTest | ✅ 10 tests |
| Codex 리뷰 회귀 테스트 (1·2회차 지적 재현) | `ReviewR1FixTests`, `ReviewR2FixTests` | ✅ 16 tests (전체 46개는 `docs/REVIEW_HANDOFF.md` §4) |
| 앱 레이어 컴파일 | 임시 SwiftPM + Defaults `8192b09`, `-strict-concurrency=targeted` | ✅ 경고 0 |
| 시각 확인 | `ImageRenderer` PNG (normal / mixed / edge, 592×132pt) | ✅ 레이아웃 확인 (실제 노치 아님) |
| 전체 Xcode 빌드 | `xcodebuild -scheme boringNotch build` | ✅ 성공, 경고가 원본과 동일 (§1) |
| 기존 기능 회귀 (음악, 캘린더, Shelf 드롭, HUD, 설정, 열기/닫기) | 실제 Mac에서 수동 확인 | ✅ 2026-12-06 사용자 확인 |
| 실제 노치 잘림, 클릭 영역, VoiceOver, Reduce Motion, 다중 디스플레이 | 수동 | ❌ 미실행 |
| CLI 미설치/종료 실패/타임아웃/인증 만료 | Phase 2 (프로세스 러너 + fixture stdout/stderr) | 대기 |

실행 명령: `cd AIControlCenterTests && swift test`

## 6. 위험과 미확인 사항

1. **[해결] Xcode 빌드**: 사용자가 `xcodebuild -runFirstLaunch`를 실행한 뒤 원본과 브랜치 모두 빌드에 성공했다. 기존 기능 회귀도 수동 테스트로 확인했다.
2. **[해결] CodexBar 실측**: 0.85.0을 설치해 실제 출력을 확인했다 (§3.1). 남은 미확인 사항: `--provider all` 출력 형태, Claude 모델별 창(현재 계정에서는 오지 않음).
3. **Sparkle 자동 업데이트 — 해결 (2026-12-05, 사용자 승인 A안)**: 원본 appcast로 업데이트하면 fork가 원본 앱으로 교체되므로 앱 내 업데이트를 껐다. `SPUStandardUpdaterController(startingUpdater: false)`라서 `canCheckForUpdates`가 false로 유지되고, "Check for Updates…"는 비활성화되며 자동 확인 주기도 실행되지 않는다 (Sparkle 2.x `SPUUpdater.startUpdater:` 소스로 확인). `SUFeedURL`은 제거하고 `SUEnableAutomaticChecks = false`를 추가했다. 원본 변경은 `git fetch upstream`으로 가져온다. Bundle ID도 바꿔서 원본 앱과 설정이 섞이지 않는다. 대신 기존 설정은 초기화되고, Accessibility·캘린더 권한을 다시 허용해야 한다. `.github/workflows/release.yml`, `manual_build.yml`에는 원본 ID가 남아 있지만 fork에서는 사용하지 않는다.
4. **탭 표시 변경**: AI가 켜져 있으면 Shelf가 비활성이거나 `alwaysShowTabs`가 꺼져 있어도 탭이 보인다. 의도된 동작이지만 기존 사용자 경험과 다르다.
5. **키보드 접근**: 노치 창(`BoringNotchSkyLightWindow`)이 key window가 될 수 있는지 확인하지 않았다. 버튼은 표준 `Button`이라 VoiceOver로는 접근할 수 있다.
6. **현지화**: 새 문자열은 `Localizable.xcstrings`에 추가하지 않았다 (Xcode 빌드 시 자동 추출 대상).
7. **배포/라이선스**: GPL-3.0 파생물이다. 배포하려면 소스 제공 의무와 코드 서명을 따로 검토해야 한다.

## 7. 다음 단계 (Phase 2, 검토 통과 후)

- `CodexBarClient: QuotaProvider`: 비동기 `Process`, 인자 배열, 절대 경로 설정, 30초 타임아웃, 취소 시 terminate, stdout/stderr 크기 제한(예: 1 MiB), 종료 코드 매핑, 제한된 backoff, 인증 프롬프트를 반복 띄우지 않는 정책.
- 설정: 실행 파일 경로(사용자 지정 + 검증된 기본 후보 표시만), 데이터 소스 = CodexBar.
- sleep/wake 시 일시 중지·재개, identity 변경 감지 (식별자는 저장하지 않고 해시만 비교).
- 실제 출력을 비식별화해서 fixture에 추가하고, 동일 시점의 CodexBar 텍스트 출력과 비교.
