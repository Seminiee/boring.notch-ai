> [!IMPORTANT]
> **This is an unofficial fork of [TheBoredTeam/boring.notch](https://github.com/TheBoredTeam/boring.notch).**
> It is not affiliated with or endorsed by TheBoredTeam. All credit for boring.notch goes to its original authors.
>
> **Changes in this fork (since 2026-12-05):** adds an *AI Control Center* tab to the open notch that shows the
> real remaining Codex / Claude / Antigravity usage limits, read directly from each service's own sign-in on this Mac
> (approach adapted from [CodexBar](https://github.com/steipete/CodexBar), MIT; the CodexBar CLI remains selectable as a
> fallback). New code lives in `boringNotch/AIControlCenter/`; design notes in `docs/`. In-app updates are disabled so the
> original app's update feed cannot replace this build. Licensed under GPL-3.0 like the original.
> Please report bugs in this fork here, not upstream. **Install instructions (Korean): [이 fork 설치하기](#이-fork-설치하기-macos).**

## 이 fork 설치하기 (macOS)

이 fork는 미리 빌드된 앱을 배포하지 않습니다. 아래처럼 직접 빌드해서 설치합니다 (약 2분).

### 준비물

| 항목 | 설명 |
|---|---|
| macOS 14 이상 | 노치가 있는 MacBook 권장 (노치가 없는 화면에서도 동작) |
| Xcode | App Store에서 설치 후 한 번 실행하거나 터미널에서 `sudo xcodebuild -runFirstLaunch` |
| 각 서비스 로그인 | 사용량을 보고 싶은 서비스에 이 Mac에서 로그인: **Codex CLI**(`codex login`), **Claude Code**, **Antigravity CLI**(`agy`, v1.5.22 이상). 앱은 그 로그인을 읽기만 하고 토큰을 저장·직접 갱신하지 않습니다 (만료된 Claude 로그인은 Claude Code를 실행해 갱신시킴) |
| (선택) [CodexBar](https://github.com/steipete/CodexBar/releases) | 예비 수단. 설정 → AI → Read usage with → CodexBar를 고를 때만 필요 |

### 설치

```bash
git clone https://github.com/Seminiee/boring.notch-ai.git
cd boring.notch-ai
scripts/setup-signing.sh   # 처음 한 번만. macOS 암호를 한 번 묻습니다
scripts/install.sh
```

`scripts/setup-signing.sh`는 이 Mac 전용 자체 서명 인증서를 로그인 키체인에 만듭니다 (Apple ID·개발자 계정 불필요, 외부 전송 없음). 매번 같은 인증서로 서명하므로 다시 빌드·설치해도 macOS가 캘린더·손쉬운 사용 권한을 다시 묻지 않습니다. 건너뛰면 임시(ad hoc) 서명으로 설치되며, 재설치할 때마다 권한을 다시 묻습니다.

`scripts/install.sh`는 다음을 합니다.

1. Release 빌드 (위 인증서가 있으면 그것으로, 없으면 임시 서명)
2. 실행 중인 Boring Notch 종료
3. 새 빌드의 서명을 먼저 확인한 뒤 `/Applications/Boring Notch AI.app`에 설치 (원본 boring.notch 앱과 그 프로세스는 건드리지 않음)
4. 실행 확인. 바로 종료되면 이전 버전으로 되돌림

### 처음 실행한 뒤

- 온보딩에서 손쉬운 사용(HUD용)과 캘린더 권한을 허용합니다.
- 노치를 열고 게이지 아이콘(AI) 탭에서 **Allow**를 한 번 누릅니다. 이 동의 전에는 사용량을 조회하지 않습니다 (이 Mac의 로그인 정보를 읽기 때문). 설정 → AI에서 언제든 끌 수 있습니다.
- 기본 방식(**Built-in**)은 앱의 helper가 직접 읽습니다:
  - Codex: `~/.codex/auth.json` → OpenAI 사용량 조회
  - Claude: 키체인의 "Claude Code-credentials" 항목 (Claude Code가 저장할 때 쓰는 macOS 기본 `security` 도구로 읽어서 보통 허용 창이 뜨지 않음) → Anthropic 사용량 조회
  - Antigravity: `agy usage --json` 실행 (Google 서명 확인 후, 빈 임시 폴더에서 실행)
  - 앱은 토큰을 직접 갱신하지 않습니다 (갱신하면 그 도구의 로그인이 풀릴 수 있어서). Claude 로그인이 만료되면 앱이 Claude Code의 `claude -p /usage`(모델 호출 없음)를 실행해 Claude Code가 스스로 갱신하게 합니다. Codex·Antigravity는 그 도구를 한 번 실행하면 갱신됩니다.
- **CodexBar** 방식을 고르면 macOS가 CodexBar용 권한을 물을 수 있습니다. 특히 **"문서 폴더의 파일에 접근하려고 합니다"**는 허용해야 CodexBar의 Antigravity 조회가 동작합니다. Built-in 방식에는 필요 없습니다.
- 설정 → **General → Launch at login**을 켜면 로그인할 때 자동으로 실행됩니다.
- 노치를 열고 게이지 아이콘 탭에서 서비스별 남은 한도와 초기화까지 남은 시간을 봅니다.
- 사용량은 15분마다 자동으로 갱신되고(설정에서 5/10/15/30분), ↻ 버튼으로 바로 갱신할 수 있습니다.

### 업데이트

```bash
cd boring.notch-ai
git pull
scripts/install.sh
```

앱 안의 "업데이트 확인"은 꺼져 있습니다. 원본 앱의 업데이트로 이 빌드가 덮어써지는 것을 막기 위해서입니다. `scripts/setup-signing.sh`를 실행해 두었다면 재설치해도 권한을 다시 묻지 않습니다.

### 원본 boring.notch 업데이트 반영

원본 저장소(TheBoredTeam/boring.notch)의 새 커밋은 별도 브랜치에서 merge로 합쳐 확인한 뒤 `main`에 반영합니다. 한 달에 한 번 정도 실행하면 됩니다.

```bash
scripts/sync-upstream.sh            # 새 커밋이 없으면 그냥 끝남
```

1. 새 커밋이 있으면 `sync/upstream-<날짜>` 브랜치를 만들고 `upstream/main`을 merge합니다.
2. 이 포크의 설정(번들 ID, 앱 내 업데이트 끔, AI 탭)이 살아 있는지 확인하고, AI 테스트와 Release 빌드를 돌립니다. `main`은 바뀌지 않고 push도 하지 않습니다.
3. 통과하면 `scripts/install.sh`로 설치해 써 봅니다.
4. 괜찮으면 `scripts/sync-upstream.sh --finish` → `main`(과 `feature/ai-control-center`)을 그 merge로 옮기고 push합니다.

충돌이 나면 그 브랜치에서 merge가 진행 중인 상태로 멈추고 충돌 파일을 보여 줍니다. 해결해서 커밋한 뒤 `scripts/sync-upstream.sh --check`로 확인을 다시 돌리거나, 안내되는 명령으로 포기하면 됩니다.

#### 자동 실행 (매주)

```bash
scripts/upstream-sync-agent.sh install    # 한 번만. 매주 월요일 10:00 (잠자기 중이었다면 깨어날 때)
scripts/upstream-sync-agent.sh run        # 지금 한 번 실행
scripts/upstream-sync-agent.sh status     # 상태와 최근 로그
scripts/upstream-sync-agent.sh uninstall  # 끄기
```

- 작업 중인 checkout은 건드리지 않고, `~/Library/Application Support/BoringNotchAI/upstream-sync`의 전용 복사본에서 실행합니다.
- 새 커밋이 있으면 새 브랜치에서 merge → 설정 확인·AI 테스트·Release 빌드까지 통과할 때만 GitHub `main`(과 `feature/ai-control-center`)에 반영합니다.
- 충돌이 나면 아무것도 push하지 않고, 확인에 실패하면 `sync/upstream-<날짜>` 브랜치로만 올립니다.
- 결과는 macOS 알림과 `~/Library/Logs/BoringNotchAI/upstream-sync.log`로 알려 줍니다. 앱 설치는 자동으로 하지 않으니, 반영 알림을 받으면 `git pull && scripts/install.sh`를 실행하세요.

### 문제 해결

| 증상 | 확인할 것 |
|---|---|
| 카드에 `Sign-in expired…` | 안내된 도구(`codex`, `agy`, Claude Code)를 한 번 실행해 로그인을 갱신한 뒤 ↻ |
| 카드에 `The Claude login has expired` | 갱신으로는 해결되지 않음. Claude Code에서 `/login`으로 다시 로그인 |
| Antigravity에 `agy is not installed` | Antigravity CLI 설치 후 `agy`로 로그인 (`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`에서 찾음) |
| 카드에 `CodexBar not found` | (CodexBar 방식일 때) CodexBar가 `/Applications`에 있는지, 설정 → AI → Check. 다른 위치면 경로 입력 (CodexBar 개발자 서명이 있는 파일만 실행됨) |
| `Sign-in needed` / `Sign-in required` | 그 서비스에 이 Mac에서 로그인했는지. 로그인 후 ↻ (자동 갱신은 로그인 필요 상태인 서비스를 1시간 쉬어 로그인 창이 반복되지 않게 함) |
| `Timed out` | 서비스나 도구가 제때 응답하지 않음. 잠시 후 ↻ |
| (CodexBar 방식) Antigravity만 `Couldn't read usage` | 문서 폴더 접근을 거부했을 수 있음: 시스템 설정 → 개인정보 보호 및 보안 → 파일 및 폴더 → Boring Notch AI → 문서 폴더 켜기 |
| 실행하자마자 앱이 꺼짐 | `scripts/install.sh`로 다시 설치 (Xcode에서 Release로 직접 빌드하면 임시 서명 + Hardened Runtime 때문에 내장 프레임워크 로드가 거부됨) |
| 자세한 진단 | `~/Library/Logs/BoringNotchAI/helper-runs.log`: 서비스별 조회 결과·걸린 시간만 기록 (출력 내용·계정 정보는 기록하지 않음) |

### 삭제

앱을 종료하고 `/Applications/Boring Notch AI.app`을 휴지통으로 옮깁니다. 설정까지 지우려면 `~/Library/Containers/com.seminiee.boringnotch.ai`도 삭제합니다.

### 개발자용

- AI 코어 테스트: `cd AIControlCenterTests && swift test`
- 로그를 파일로 남기며 개발 빌드 실행: `scripts/dev-run.sh` (`--show`로 가린 로그 보기)
- 원본 저장소 변경 가져오기: `git fetch upstream && git merge upstream/main`

> **아래부터는 원본 boring.notch의 README입니다.** 아래의 설치 방법(dmg·Homebrew)을 따르면 이 fork가 아니라 원본 앱이 설치됩니다. 이 fork는 위의 [이 fork 설치하기](#이-fork-설치하기-macos) 섹션대로 설치하세요.

<h1 align="center">
  <br>
  <a href="http://theboring.name"><img src="https://framerusercontent.com/images/RFK4vs0kn8pRMuOO58JeyoemXA.png?scale-down-to=256" alt="Boring Notch" width="150"></a>
  <br>
  Boring Notch
  <br>
</h1>


<p align="center">
  <a title="Crowdin" target="_blank" href="https://crowdin.com/project/boring-notch"><img src="https://badges.crowdin.net/boring-notch/localized.svg"></a>
  <img src="https://github.com/TheBoredTeam/boring.notch/actions/workflows/cicd.yml/badge.svg" alt="TheBoringNotch Build & Test" style="margin-right: 10px;" />
  <a href="https://discord.gg/c8JXA7qrPm">
    <img src="https://dcbadge.limes.pink/api/server/https://discord.gg/c8JXA7qrPm?style=flat" alt="Discord Badge" />
  </a>
  <a href="https://www.ko-fi.com/alexander5015">
    <img src="https://srv-cdn.himpfen.io/badges/kofi/kofi-flat.svg" alt="Ko-Fi" />
  </a>
</p>

<p align="center">
  <a href="https://trendshift.io/repositories/14815?utm_source=repository-badge&amp;utm_medium=badge&amp;utm_campaign=badge-repository-14815" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/repositories/14815" alt="TheBoredTeam%2Fboring.notch |    Trendshift" width="250" height="55"/></a>
</p>
<!--Welcome to **Boring.Notch**, the coolest way to make your MacBook's notch the star of the show! Forget about those boring status bars—our notch turns into a dynamic music control center, complete with a snazzy visualizer and all the music controls you need. It's like having a mini concert right at the top of your screen! -->

Say hello to **Boring Notch**, the coolest way to make your MacBook’s notch the star of the show! Say goodbye to boring status bars: with Boring Notch, your notch transforms into a dynamic music control center, complete with a vibrant visualizer and all the essential music controls you need. But that’s just the start! Boring Notch also offers calendar integration, a handy file shelf with AirDrop support, a complete MacOS HUD replacement and more!

<p align="center">
  <img src="https://github.com/user-attachments/assets/2d5f69c1-6e7b-4bc2-a6f1-bb9e27cf88a8" alt="Demo GIF" />
</p>

<!--https://github.com/user-attachments/assets/19b87973-4b3a-4853-b532-7e82d1d6b040-->
---
<!--## Table of Contents
- [Installation](#installation)
- [Usage](#usage)
- [Roadmap](#-roadmap)
- [Building from Source](#building-from-source)
- [Contributing](#-contributing)
- [Join our Discord Server](#join-our-discord-server)
- [Star History](#star-history)
- [Buy us a coffee!](#buy-us-a-coffee)
- [Acknowledgments](#-acknowledgments)-->

## Installation

**System Requirements:**
- macOS **14 Sonoma** or later
- Apple Silicon or Intel Mac

---

### Option 1: Download and Install Manually

<a href="https://github.com/TheBoredTeam/boring.notch/releases/latest/download/boringNotch.dmg" target="_self"><img width="200" src="https://github.com/user-attachments/assets/e3179be1-8416-4b8a-b417-743e1ecc67d6" alt="Download for macOS" /></a>

Once downloaded, open the `.dmg` and move **Boring Notch** to your `/Applications` folder.

> [!IMPORTANT]
> We don't have an Apple Developer account (yet 👀), so macOS will warn you that Boring Notch is from an unidentified developer on first launch. This is expected behavior.
>
> You'll need to bypass this before the app will open. You only need to do this once. Use one of the methods below.

---

#### Recommended: Terminal (Always Works)

This is the quickest and easiest method. It only requires a single command and works consistently for all users. System Settings can sometimes fail and won't work for non-admin users.

After moving Boring Notch to your Applications folder, run:

```bash
xattr -dr com.apple.quarantine "/Applications/Boring Notch.app"
```

Then open the app normally.

---

#### Alternative: System Settings

> [!NOTE]
> This method doesn't work for all users. If this doesn't work, use the Terminal method above.

1. Try to open the app — you'll see a security warning.
2. Click **OK** to dismiss it.
3. Open **System Settings** > **Privacy & Security**.
4. Scroll to the bottom and click **Open Anyway** next to the Boring Notch warning.
5. Confirm if prompted.

---

### Option 2: Install via Homebrew

You can also install using [Homebrew](https://brew.sh). The Homebrew installation automatically bypasses the macOS security warning described above.

```bash
brew install --cask TheBoredTeam/boring-notch/boring-notch
```

## Usage

- Launch the app, and voilà—your notch is now the coolest part of your screen.
- Hover over the notch to see it expand and reveal all its secrets.
- Use the controls to manage your music like a rockstar.
- Click the star in your menu bar to customize your notch to your heart's content.

## 📋 Roadmap
- [x] Playback live activity 🎧
- [x] Calendar integration 📆
- [x] Reminders integration ☑️
- [x] Mirror 📷
- [x] Charging indicator and current percentage 🔋
- [x] Customizable gesture control 👆🏻
- [x] Shelf functionality with AirDrop 📚
- [x] Notch sizing customization, finetuning on different display sizes 🖥️
- [x] System HUD replacements (volume, brightness, backlight) 🎚️💡⌨️
- [ ] Bluetooth Live Activity (connect/disconnect for bluetooth devices) 
- [ ] Weather integration ⛅️
- [ ] Customizable Layout options 🛠️
- [ ] Lock Screen Widgets 🔒
- [ ] Extension system 🧩
- [ ] Notifications (under consideration) 🔔
<!-- - [ ] Clipboard history manager 📌 `Extension` -->
<!-- - [ ] Download indicator of different browsers (Safari, Chromium browsers, Firefox) 🌍 `Extension`-->
<!-- - [ ] Customizable function buttons 🎛️ -->
<!-- - [ ] App switcher 🪄 -->

<!-- ## 🧩 Extensions
> [!NOTE]
> We’re hard at work on some awesome extensions! Stay tuned, and we’ll keep you updated as soon as they’re released. -->

## Building from Source

### Prerequisites

- **macOS 15.6 or later**
- **Xcode 26 or later**

### Installation

1. **Clone the Repository**:
   ```bash
   git clone https://github.com/TheBoredTeam/boring.notch.git
   cd boring.notch
   ```

2. **Open the Project in Xcode**:
   ```bash
   open boringNotch.xcodeproj
   ```

3. **Build and Run**:
    - Click the "Run" button or press `Cmd + R`. Watch the magic unfold!

## 🤝 Contributing

We’re all about good vibes and awesome contributions! Read [CONTRIBUTING.md](CONTRIBUTING.md) to learn how you can join the fun!

## Join our Discord Server

<a href="https://discord.gg/GvYcYpAKTu" target="_blank"><img src="https://iili.io/28m3GHv.png" alt="Join The Boring Server!" style="height: 60px !important;width: 217px !important;" ></a>

## Star History
<!-- BROKEN: GitHub now restricts the stargazer API for privacy reasons
<a href="https://www.star-history.com/#TheBoredTeam/boring.notch&Timeline">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=TheBoredTeam/boring.notch&type=Timeline&theme=dark" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=TheBoredTeam/boring.notch&type=Timeline" />
   <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=TheBoredTeam/boring.notch&type=Timeline" />
 </picture>
</a>
-->
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/TheBoredTeam/org-star-chart-updater/main/projects/boring.notch/chart-dark.svg">
   <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/TheBoredTeam/org-star-chart-updater/main/projects/boring.notch/chart-light.svg">
   <img src="https://raw.githubusercontent.com/TheBoredTeam/org-star-chart-updater/main/projects/boring.notch/chart-light.svg" alt="TheBoredTeam/boring.notch GitHub star history">
 </picture>

## Support us on Ko-fi!
<!-- <a href="https://www.buymeacoffee.com/jfxh67wvfxq" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-red.png" alt="Buy Me A Coffee" style="height: 60px !important;width: 217px !important;" ></a> -->
<a href="https://www.ko-fi.com/alexander5015" target="_blank"><img src="https://github.com/user-attachments/assets//a76175ef-7e93-475a-8b67-4922ba5964c2" alt="Support us on Ko-fi" style="height: 70px !important;width: 346px !important;" ></a>

## 🎉 Acknowledgments

We would like to express our gratitude to the authors and maintainers of the open-source projects that made this possible. 

## Notable Projects
- **[MediaRemoteAdapter](https://github.com/ungive/mediaremote-adapter)** –  An open-source project that allowed us to use the Now Playing source in macOS 15.4+
- **[NotchDrop](https://github.com/Lakr233/NotchDrop)** – An open-source project that has been instrumental in developing the first version of the "Shelf" feature in Boring Notch.

For a full list of licenses and attributions, please see the [Third-Party Licenses](./THIRD_PARTY_LICENSES.md) file.

### Icon credits: [@maxtron95](https://github.com/maxtron95)
### Website credits: [@himanshhhhuv](https://github.com/himanshhhhuv)

- **SwiftUI**: For making us look like coding wizards.
- **You**: For being awesome and checking out **boring.notch**!

