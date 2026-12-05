# AI Control Center for boring.notch

- 문서 버전: v0.1 / 2026-12-05
- 대상: 개인 MacBook, 로컬 네이티브 macOS 앱
- 기반: boring.notch + CodexBar CLI
- 상태: 개발 명세 초안. 실제 Xcode 빌드 및 개인 계정 검증은 아직 수행하지 않음.
- 변경 (2026-12-05): Gemini → **Antigravity**. Google이 개인 사용자용 Gemini CLI를 2026년 6월에 종료하고 Antigravity로 옮겼다. 사용자는 Antigravity에 로그인했고, CodexBar 0.85.0은 이를 별도 provider(`antigravity`)로 조회한다. 아래 본문의 Gemini 항목은 Antigravity로 대체했다.

## 1. 목적과 범위

기존 boring.notch에 AI 사용량 기능을 추가해 여러 서비스의 한도 확인을 위한 앱/웹 전환을 줄인다. 기존 노치의 기능, 동작, 애니메이션을 보존한다. AI는 신규 페이지 또는 기존 페이지 구조에 맞는 모듈로 구현한다. 별도 상주 노치 앱, 서버, 클라우드 DB, 신규 인증 서버는 MVP 범위 밖이다.

| 우선순위 | 기능 | 범위 |
|---|---|---|
| P0 | AI 페이지 | Codex, Claude, Antigravity 카드 및 수동 갱신 |
| P0 | 실제 사용량 | 잔여 비율, 한도 종류, 초기화 시각/남은 시간, 조회 출처 |
| P0 | 안정성 | 독립적인 오류 처리, 캐시, 자동 갱신, 기존 기능 보존 |
| P1 | 축소 노치 | 서비스별 잔여 비율, 표시 방식 선택 |
| P1 | 알림 | 잔여 한도 임계치, 초기화 확인 |
| P2 | 에이전트 | Claude Code/Codex 실행·승인 대기·완료 상태 |
| P2 | 분석 | 이력, 다중 계정, 비용, 독립 상세 대시보드 |

## 2. 확인된 사실과 구현 전 검증

공개 문서에서 boring.notch의 Swift 기반 구현, 음악/캘린더/Shelf/HUD 기능 및 GPL-3.0 라이선스를 확인했다. CodexBar 공식 CLI 도움말은 `usage --provider ... --format json`을 지원한다. Gemini CLI OAuth 한도와 옵트인 웹 세션 조회는 서로 다른 수집 범위다. 개인 계정에서 반환되는 값, CLI 버전별 JSON 스키마, macOS 배포 대상, 정확한 기존 UI 진입점은 개발 환경에서 검증해야 한다.

| 서비스 | MVP 조회 대상 | 금지되는 해석 |
|---|---|---|
| Codex | 실제 반환된 세션/주간 등 한도 | 일반 ChatGPT 모델별 메시지 한도로 간주 |
| Claude | 실제 반환된 세션/주간/모델별 한도 | 모든 요금제에서 동일한 한도 가정 |
| Antigravity | 실제 반환된 Antigravity 한도 (CodexBar `antigravity`, 0.85.0 기준 "Gemini Models" 주간 창 등) | Antigravity 한도를 Gemini 앱(gemini.google.com)이나 Gemini API 한도로 표기 |

API 비용, 토큰 사용량, 구독 잔여 한도는 서로 다른 지표다. 합산하거나 서로 대체하지 않는다.

## 3. UI/UX 명세

### 3.1 확장 노치 (P0)

다음은 기존 UI에 AI 탭을 추가한 개념도다. 기존 페이지 명칭/배치가 다르면 실제 구현에 맞춰 통합한다. 음악·캘린더·Shelf를 임의로 독립 탭으로 재구성하지 않는다.

```text
                   [ Camera / Notch ]
        ┌───────────────────────────────────┐
        │ Existing navigation          AI ● │
        │ AI Control Center           ↻  ⚙ │
        │ ┌───────────────────────────────┐ │
        │ │ Codex      Plus   Reset 2h14m │ │
        │ │ Session  ━━━━━━━━━━━───  72% │ │
        │ │ Weekly   ━━━━━━────────  43% │ │
        │ └───────────────────────────────┘ │
        │ ┌───────────────────────────────┐ │
        │ │ Claude            Reset  48m │ │
        │ │ Session  ━━━───────────  18% │ │
        │ │ Weekly   ━━━━━━━━━─────  61% │ │
        │ └───────────────────────────────┘ │
        │ ┌───────────────────────────────┐ │
        │ │ Antigravity     Reset 3h22m  │ │
        │ │ Model A  ━━━━━━━━━━━━━─  86% │ │
        │ │ Model B  ━━━━━━━━━━━───  74% │ │
        │ └───────────────────────────────┘ │
        │ ✓ Last synced 08:18     Remaining │
        └───────────────────────────────────┘
```

모든 값은 디자인 예시다. 실제 한도 이름과 초기화 시각은 각 window별 응답에 맞춘다. 카드 헤더의 Reset은 대표 한도를 명시하거나 생략하고 각 행의 상세 초기화 시간을 제공한다.

- 배경 #080809, 카드 #1C1C20, 트랙 #38383E, 보조 텍스트 #A1A1AA, 본문 밝은 중립색. 기존 앱 테마와 충돌하면 기존 테마를 우선한다.
- 포인트: Codex #34D399, Claude #D97757, Antigravity #818CF8. 위험 #F87171. 브랜드 공식 색상이라고 주장하지 않는다.
- 진행 막대는 잔여 비율을 채운다. 0%와 미조회는 구분한다. 20% 미만은 색과 텍스트로 경고한다.
- 카드 모서리 12pt 전후, 내부 여백 12pt 전후, 막대 높이 5–6pt를 출발점으로 삼는다. SF 시스템 글꼴, 숫자 monospaced digits 사용. 고정 화면 크기 대신 실제 노치 geometry 및 내용에 적응한다.
- refresh 버튼은 비동기 갱신, 설정 버튼은 AI 설정으로 연결한다. 마지막 성공 시각, 오류/캐시 상태를 표시한다.
- VoiceOver 레이블, 키보드 접근, Reduce Motion, 긴 모델명 및 시간 표현, 작은 화면과 다중 디스플레이를 고려한다.

### 3.2 축소 노치 (P1)

```text
 [● 72%  ● 18%] [Physical camera] [● 86%]
```

항상 표시/기존 콘텐츠 우선/숨김 옵션을 제공한다. 카메라 영역에 텍스트를 배치하지 않는다. 기존 음악/HUD/알림 우선순위를 조사하고 충돌 시 기존 동작을 우선한다. 대표 한도는 사용자가 선택하거나 명확한 기본 정책을 설명한다. 실패한 값은 `—` 또는 stale 표시를 사용한다.

### 3.3 상태 및 설정

| 상태 | 표시 |
|---|---|
| 초기 로딩 | 로딩 표시, 숫자 없음 |
| 정상 | 실제 잔여량 및 갱신 시각 |
| 부분 실패 | 해당 카드만 오류, 다른 카드 정상 |
| 캐시 사용 | 마지막 성공 값 + 오래된 데이터 표기 |
| 로그인 필요 | 설정/로그인 안내, 임의 로그인 금지 |
| CLI 미설치 | 설치 안내, 기존 앱 기능 정상 |
| 미지원 지표 | N/A, 추정 금지 |

설정: AI 기능 활성화, provider 활성화, 갱신 주기(기본 15분, 5/10/15/30분 선택안), 수동 갱신, 표시 방식, 알림 임계치(P1). 기본값은 설계 제안이며 사용자가 변경할 수 있다.

## 4. 아키텍처

```mermaid
flowchart TD
  A[Existing boring.notch state and views] --> B[AI Control Center View]
  B --> C[AI Usage Manager]
  C --> D[Quota Provider protocol]
  D --> E[CodexBar CLI Adapter]
  E --> F[CodexBar executable]
  F --> G[Codex / Claude / Antigravity]
  C --> H[Last successful snapshot cache]
  C --> I[Settings and notifications]
```

신규 모듈은 기존 프로젝트 규칙에 맞게 배치한다. 아래 파일명은 제안이며 실존 파일을 뜻하지 않는다.

```text
AIControlCenter/
  Views/AIUsageView.swift
  Views/CompactUsageView.swift
  Models/AIProvider.swift
  Models/UsageSnapshot.swift
  Services/QuotaProvider.swift
  Services/CodexBarClient.swift
  Services/AIUsageManager.swift
  Settings/AISettingsView.swift
```

- SwiftUI/AppKit, Swift Concurrency, 기존 상태 관리 패턴을 활용한다. UI 상태 변경은 MainActor에서 수행한다.
- Provider adapter는 mock과 실제 구현을 교체할 수 있도록 설계한다. UI는 raw JSON에 의존하지 않는다.
- 기존 노치 window와 coordinator를 재사용한다. 별도의 전역 window 관리자를 무분별하게 추가하지 않는다.
- 설정은 기존 설정 저장 방식 또는 UserDefaults 사용. 캐시는 메모리 우선, 디스크가 필요하면 비민감 데이터만 앱 로컬 저장. MVP DB 불필요.

## 5. CLI 연동 및 데이터 계약

공식 도움말을 기반으로 다음 명령을 후보로 사용한다. 설치된 버전의 실제 지원 옵션을 확인한 뒤 구현한다.

```bash
codexbar --help
codexbar usage --help
codexbar usage --provider codex --format json
codexbar usage --provider claude --format json
codexbar usage --provider antigravity --format json
```

GUI 앱의 PATH는 터미널과 다를 수 있다. 사용자가 지정한 실행 파일 경로와 설치 환경에서 검증한 절대 경로를 사용한다. 임의의 경로에서 실행 파일을 검색해 실행하지 않는다. shell interpolation 금지. stdout과 stderr를 비동기로 소비하며 종료 코드, 시간 제한(초기 제안 30초, 조정 가능), 취소 및 출력 크기 제한을 처리한다. 중복 갱신은 합치거나 거부하고 실패 시 제한된 backoff를 적용한다. sleep/wake, 앱 종료, 설정 변경 시 작업을 정리한다. 자동 재시도는 인증 프롬프트를 반복 유발하지 않도록 한다.

### 5.1 정규화된 내부 모델 (제안)

```text
UsageSnapshot
  provider: codex | claude | antigravity
  accountLabel: Optional<String> (비식별 표시명)
  source: String?
  fetchedAt: Date
  windows: [QuotaWindow]
QuotaWindow
  id: String
  label: String
  remainingFraction: Double? (0...1)
  resetAt: Date?
  durationSeconds: Int?
  modelLabel: String?
ProviderState
  loading | fresh | stale | unavailable | authRequired | error
```

실제 JSON schema가 아니다. 사용 비율만 제공될 경우 의미와 단위를 검증한 뒤 `1-usedFraction`을 계산한다. 범위 밖 값, NaN, 잘못된 타임스탬프는 오류 또는 미지원으로 처리한다. reset 시각은 절대 시각으로 저장하고 로컬 시간대에서 표시한다. 초기화 시각이 지났다고 자동으로 100%로 설정하지 않고 재조회한다. provider/account/source가 바뀌면 이전 계정 캐시를 표시하지 않는다.

## 6. 보안 및 운영

- 기존 CodexBar의 인증 처리에 위임한다. 토큰, 쿠키, API Key, 인증 파일을 직접 수집·복제·로그·저장·외부 전송하지 않는다.
- 브라우저 세션/Keychain 접근은 사용자 명시적 동의 및 정상 권한 흐름에 따른다. 권한 우회 금지.
- CLI 호출은 읽기 전용 사용량 조회로 제한한다. 외부 텔레메트리 추가 금지. provider 조회 자체에는 외부 통신이 필요할 수 있다.
- fixture와 로그에서 계정 식별자, 경로, 토큰을 제거한다. 사용자 원본 JSON을 공개 커밋하지 않는다.
- 원본 GPL-3.0 및 의존성 라이선스를 확인하고 고지문을 보존한다. 개인 사용을 우선하며 배포 시 라이선스, 소스 제공 의무 및 코드 서명을 별도 검토한다.
- 기존 앱의 업데이트 기능이 커스텀 앱을 원본으로 덮어쓰지 않도록 검토한다. bundle ID/서명/업데이트 설정 변경은 사용자 승인 후 진행한다.

## 7. 단계별 구현 및 통과 기준

| Phase | 구현 | 통과 기준 |
|---|---|---|
| 0 | 원본 조사·빌드 | HEAD, 실제 파일/심볼, 기존 기능 기준선, 도구 버전 기록 |
| 1 | AI 페이지·fixture UI | 기존 페이지 정상, 카드 3종, 상태별 UI, fixture 명시, 테스트 통과 |
| 2 | CLI 연동 | 실제 계정 조회 가능한 범위 확인, 비동기/오류/캐시/수동·자동 갱신 테스트 |
| 3 | 축소 노치 | 물리 노치 영역 회피, 기존 미디어/HUD 및 화면 전환 회귀 없음 |
| 4 | 알림 | 임계치 교차 시 1회, 재활성 조건 명시, 중복 및 초기화 오탐 없음 |
| 5 | 에이전트 상태 | 공식/검증된 이벤트 소스 사용, 실행/승인/완료/실패 구분 |
| 6 | 상세 분석 | 이력/다중 계정/비용을 구독 한도와 분리, 데이터 삭제 옵션 |

Phase 0–2가 v0.1 목표다. 3–6은 후속이며 사용자가 우선순위를 변경할 수 있다. 최초 Claude Code 작업은 Phase 0–1까지만 진행한다.

## 8. 테스트 및 인수 기준

- [ ] 원본과 동일한 조건에서 빌드 성공; 실행 환경, scheme, 명령 기록.
- [ ] 음악 제어, 캘린더, Shelf 드래그앤드롭, HUD, 설정, 노치 열기/닫기 등 기존 제공 기능 회귀 검사.
- [ ] 0/18/20/72/100%, nil, 비정상 값, 복수 window, 서로 다른 reset 시각 파서 테스트.
- [ ] CLI 미설치/종료 실패/타임아웃/잘못된 JSON/인증 만료/부분 응답 fixture 테스트.
- [ ] 한 provider 오류가 다른 provider 및 기존 UI를 차단하지 않음.
- [ ] 반복 refresh, 앱 종료, sleep/wake, 계정 변경 중 stale 응답 경쟁 방지.
- [ ] 실제 조회값을 동일 시점의 CodexBar 출력과 비교(가용 지표만, 시간차 명시).
- [ ] 가상 데이터가 실제 상태로 표시되지 않음; 미조회 값은 N/A.
- [ ] macOS 실제 화면에서 노치 잘림, 클릭 영역, 애니메이션, 접근성, 다중 화면 검토.
- [ ] 로그/커밋/fixture에 비밀 및 개인정보 없음.

테스트 미실행은 PASS가 아니다. 개인 계정이나 물리 Mac 환경이 필요한 검증은 사용자 테스트 항목으로 명시한다.

## 9. 협업 및 검토 프로토콜

Claude Code는 구현 및 테스트를 담당하고 Codex는 독립 검토를 수행한다. 별도 로그인 계정은 허용하되 인증은 각 도구가 관리한다. 자동 연동은 MVP 필수 조건이 아니다.

각 Phase에서 `docs/REVIEW_HANDOFF.md`에 기준 SHA, 검토 대상 diff, 요구사항 ID/Phase, 설계 근거, 실제 테스트 증거, 제한 사항을 작성한다. 리뷰어는 P0(치명)/P1(중대)/P2(개선)로 발견사항을 분류하고 파일·라인 및 재현 방법을 제공한다. P0/P1 미해결 시 다음 Phase 금지. 수정 후 재검토한다. 리뷰어가 실제 실행되지 않았으면 승인으로 기록하지 않는다. 작업 트리 변경·commit·push는 사용자 정책을 준수한다.

## 10. 공식 참고 자료

- boring.notch 저장소: https://github.com/TheBoredTeam/boring.notch
- boring.notch README: https://github.com/TheBoredTeam/boring.notch/blob/main/README.md
- CodexBar 저장소: https://github.com/steipete/CodexBar
- CLI 문서: https://github.com/steipete/CodexBar/blob/main/docs/cli.md
- CLI 도움말 소스: https://github.com/steipete/CodexBar/blob/main/Sources/CodexBarCLI/CLIHelp.swift
- Provider 문서: https://github.com/steipete/CodexBar/blob/main/docs/providers.md

공개 문서 확인일: 2026-12-05. 위 링크의 main 브랜치는 변할 수 있으므로 구현 시 실제 commit 및 설치 버전을 기록한다.
