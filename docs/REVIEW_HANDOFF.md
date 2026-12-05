# Review Handoff — Phase 0–1

> 상태: **검토 대기 (NOT PASSED)**. Xcode 빌드는 성공했지만 독립 리뷰와 수동 회귀 테스트가 아직이다. Phase 2 진행 금지.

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
- 데이터는 `FixtureQuotaProvider`만 사용 (시나리오: normal / partial failure / edge values). 항상 "SAMPLE DATA" 배지 표시.
- CodexBar JSON 파서는 문서 예시 기준으로 작성하고 테스트했지만, 앱에는 아직 연결하지 않았다 (Phase 2).
- 설정: AI 활성화, provider별 on/off, 갱신 주기 5/10/15/30분 (기본 15), 지금 새로고침, 데이터 소스, fixture 시나리오.

## 4. 테스트 증거

```
$ cd AIControlCenterTests && swift test
Test Suite 'AIUsageManagerTests'      Executed 10 tests, with 0 failures
Test Suite 'CodexBarUsageParserTests' Executed 10 tests, with 0 failures
Test Suite 'UsageFormattingTests'     Executed 5 tests, with 0 failures
Test Suite 'All tests'                Executed 25 tests, with 0 failures (0 unexpected)

$ swift build -Xswiftc -strict-concurrency=complete   # Core
(경고/오류 0)

$ xcodebuild -project boringNotch.xcodeproj -scheme boringNotch -configuration Debug -destination 'platform=macOS' build
** BUILD SUCCEEDED **   # 원본 b7611bb도 성공. 고유 경고 23종이 원본과 동일
```

- 앱 레이어(`boringNotch/AIControlCenter/**` 전체)는 임시 SwiftPM 패키지(Defaults rev `8192b09`, Swift 5 모드, `-strict-concurrency=targeted`, `SettingsWindowController` 스텁)에서 컴파일했다. 경고 0.
- 같은 패키지에서 `ImageRenderer`로 렌더링해 레이아웃을 확인했다 (592×132pt, normal / mixed / edge). 첫 렌더에서 창 3개짜리 카드가 높이를 넘쳐서 간격을 줄인 뒤 다시 확인했다.

### 실행하지 못한 것 (PASS 아님)

| 항목 | 이유 |
|---|---|
| 기존 기능 회귀 (음악, 캘린더, Shelf 드래그앤드롭, HUD, 설정, 노치 열기/닫기) | 실제 화면에서 수동 확인 필요 — 사용자 테스트 |
| 실제 노치 geometry, 클릭 영역, VoiceOver, Reduce Motion, 다중 디스플레이 | 실제 화면에서 수동 확인 필요 — 사용자 테스트 |
| 실제 CodexBar 출력 비교 | CodexBar 미설치 |

## 5. 리뷰어에게 요청하는 중점 사항

1. **정확성**: `CodexBarUsageParser`의 `usedPercent` → 잔여 비율 변환, 범위 검증, 창 라벨 규칙. `ProviderUsageState.status` 우선순위 (특히 `.cancelled` 처리).
2. **회귀**: `TabSelectionView.visibleTabs`와 `BoringHeader`의 조건 변경이 Shelf 비활성 / `alwaysShowTabs` 꺼짐 / 드래그 시 Shelf 자동 전환 / `close()`에서 Home 복귀와 충돌하지 않는지. `ContentView`의 `case .ai` 대체 경로.
3. **동시성**: `AIUsageManager.refresh()`의 `withTaskGroup` + `[weak self]` + 세대 토큰. `startAutoRefresh` 루프가 sleep 동안 `self`를 강하게 붙잡는 점 (싱글턴이라 수용했음). `applicationWillTerminate`의 `MainActor.assumeIsolated`.
4. **보안·개인정보**: fixture와 모델에 식별자가 들어가지 않는지. 설정 문구가 사실과 맞는지.
5. **UX**: 0%와 N/A 구분, 20% 경고, "due" 표시, 긴 라벨 잘림, "SAMPLE DATA" 배지가 충분히 눈에 띄는지.

리뷰 결과는 P0(치명) / P1(중대) / P2(개선)로 분류하고 파일·라인과 재현 방법을 적어 달라. P0/P1이 남아 있으면 Phase 2로 넘어가지 않는다.

## 6. Codex 검토 실행 방법 (사용자 실행)

`codex-cli 0.169.0`이 설치되어 있고 `review`, `exec` 하위 명령을 지원한다. 로그인 상태는 확인하지 않았다 (계정 관리는 사용자 몫).

```bash
cd /path/to/boring.notch
codex review   # 또는: codex exec "Read REQUIREMENTS.md and docs/REVIEW_HANDOFF.md, then review the uncommitted diff vs b7611bb ..."
```

`codex review`의 base는 `b7611bb`(또는 `upstream/main`)로 지정한다.

## 7. 미해결 문제

- [해결] Xcode 빌드 기준선 확보. 신규 폴더가 타깃에 빠져 있던 문제(pbxproj)를 수정함.
- [Phase 2 차단] CodexBar 미설치 → 실제 스키마 미검증.
- [해결] Sparkle 앱 내 업데이트 비활성화 + Bundle ID `com.seminiee.boringnotch.ai`로 변경 (사용자 승인). Xcode 빌드로는 아직 검증하지 못함.
- [결정 필요] AI 기능 기본 활성화(`true`)와 그로 인한 탭 바 표시 변경을 유지할지.

## 8. 리뷰 기록

| 회차 | 리뷰어 | 결과 | 비고 |
|---|---|---|---|
| — | (미실행) | — | 승인 아님 |
