# Yardlet

[![CI](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/zzunkie/yardlet?label=release)](https://github.com/zzunkie/yardlet/releases/latest)
[![License: MIT](https://img.shields.io/github/license/zzunkie/yardlet)](../../LICENSE)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)](#요구-사항)

[English](../../README.md) | 한국어 | [日本語](README.ja.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [Español](README.es.md) | [Deutsch](README.de.md) | [Français](README.fr.md) | [Português](README.pt-BR.md)

> 이 문서는 [영문 README](../../README.md)의 한국어 번역입니다. 최신 변경이 아직 반영되지 않았다면 영문 README를 기준으로 확인하세요.

**가장 가벼운 코딩 에이전트 데스크톱 앱.**
Yardlet은 Codex, Claude Code, OpenCode, Antigravity CLI처럼 이미 쓰고 있는 실제 에이전트 CLI를 프로젝트와 작업이 모인 창 하나에서 나란히 실행하는 네이티브 macOS 에이전트 개발 환경(ADE, Agentic Development Environment)이자 코딩 에이전트 멀티플렉서입니다. 에이전트마다 원래의 루프, 로그인, 세션 기록을 그대로 유지하며, 기본적으로 훅이나 명령 래퍼를 쓰지 않고 에이전트 설정 파일에도 아무것도 쓰지 않습니다([기본값으로 꺼진 기능](#기본값으로-꺼진-기능) 참고).

```sh
brew install --cask zzunkie/tap/yardlet
```

[Mac용 다운로드 (Apple Silicon)](https://dl.yardlet.app/readme/arm64) · [Intel (.dmg)](https://dl.yardlet.app/readme/x86_64) · [웹사이트 (yardlet.app)](https://yardlet.app/ko/) · [릴리스](https://github.com/zzunkie/yardlet/releases/latest)

[![Yardlet 36초 데모 보기 (사운드 포함)](../images/demo-cover.jpg)](https://yardlet.app/ko/?demo=1)

Yardlet은 Swift와 SwiftUI로 만든 네이티브 앱이며 웹 뷰를 쓰지 않습니다. 에이전트 CLI를 빼고, 첫 실행 뒤 대기 상태에서 53 MiB, 작업 열 개가 동시에 스트리밍할 때 214 MiB의 메모리를 씁니다(2026년 11월, macOS 15.6을 설치한 M1 Pro MacBook Pro에서 Yardlet 0.11.10으로 측정). 에이전트를 대신하거나 계정을 프록시하지 않고, 지금 쓰는 CLI를 로그인된 계정 그대로 실행합니다.

결국 누구나 자기만의 에이전트 작업대를 갖추게 됩니다. Yardlet도 여러 에이전트와 계정을 매일 함께 쓰려고 만든 작업대에서 출발했고, 아직 자기 작업대가 없는 분들과 나누려고 공개했습니다.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/main-dark.png">
  <img alt="Yardlet의 Codex 작업 화면: 대화창 옆에 변경 사항, 풀 리퀘스트 검사 결과, 진행 상태, 설정이 함께 표시됩니다" src="../images/main-light.png">
</picture>

## 주요 기능

- **모든 에이전트를 창 하나에서.** Codex, Claude Code, OpenCode, Cursor Agent, Antigravity CLI, Kimi Code, Grok Build, Kiro CLI, Pi 등 어느 에이전트든 사이드바, 대화 화면, 입력창, 승인 카드는 같습니다. 조작하는 자리는 그대로 두고, 선택지와 설정값은 각 에이전트에서 가져옵니다.
- **세션은 각 에이전트의 원래 저장소에.** Codex는 기존 `CODEX_HOME`을, Claude Code는 자체 저장소를 그대로 씁니다. 그래서 Yardlet에서 시작한 세션을 원래 앱이나 CLI에서 이어 열 수 있고, 반대도 마찬가지입니다. Yardlet은 자체 인덱스, 초안, 읽음 상태만 따로 둡니다.
- **언제든 그만둘 수 있음.** 기본적으로 Yardlet은 에이전트 설정에 아무것도 쓰지 않고, 실행할 때만 자체 도구를 넘겨줍니다. 앱을 종료하거나 지워도 각 에이전트, 로그인, 세션은 원래대로 남아 원래 앱이나 CLI에서 바로 쓸 수 있습니다([제거](#제거) 참고).
- **여러 계정 지원.** 제공자마다 계정을 여러 개 등록해 두고 한도가 남은 계정으로 작업을 시작할 수 있습니다. 계정마다 세션 한도와 주간 한도를 보여 주고, Mac에 저장된 에이전트 기록에서 읽은 토큰 사용량도 일별, 모델별, 프로젝트별, 작업별로 집계합니다([토큰 사용량](../TOKEN_USAGE.md) 참고).
- **작업 결과 리뷰.** 직전 턴의 diff, 파일 복원과 포크(fork), 사용자가 설치한 `gh`를 쓰는 풀 리퀘스트 탭과 체크 상태, 터미널, 파일 패널이 대화창 바로 옆에 있습니다. 로컬 파일 미리보기는 애니메이션을 포함한 이미지, PDF, macOS가 지원하는 동영상과 오디오를 엽니다. 동영상과 오디오는 일시 정지 상태로 열려 미리보기를 벗어나면 멈추고, 동영상은 확대 없이 패널 크기에 맞춰 보입니다.
- **모든 에이전트를 위한 커넥터.** Mac에서 도는 Yardlet 내장 MCP 서버가 Gmail, Google Calendar, Google Drive를 맡고, GitHub, Slack을 비롯한 원격 MCP 서비스 수십 개는 로그인 한 번으로 연결합니다. 한 번 설정한 커넥터는 실행하는 에이전트들이 함께 쓰며, 작업마다 골라 끌 수도 있습니다.
- **내장 브라우저.** 지켜보는 가운데 에이전트가 브라우저 도구로 직접 조작하는 Chromium 패널이 대화 옆에 열립니다.
- **iOS 시뮬레이터, Android 에뮬레이터, Android 기기.** 사이드 패널의 시뮬레이터 탭에서 사용자의 Xcode 시뮬레이터, Android SDK 에뮬레이터, `adb`로 연결된 실제 기기 화면을 실시간으로 보고 클릭, 트랙패드, 키보드 입력을 보냅니다. Simulator.app이나 별도 에뮬레이터 창을 열지 않아도 됩니다([시뮬레이터](../SIMULATOR.md) 참고).
- **개인 에이전트.** 저장된 초안과 네이티브 파일 미리보기를 쓰면서, 코딩 작업 옆에서 쓰던 ChatGPT 개인 에이전트(dots)와 대화할 수 있습니다. 계정은 Codex 런타임에 그대로 남고 브라우저를 열어 둘 필요도 없습니다(현재 제한 사항은 [개인 에이전트](../PERSONAL_AGENTS.md) 참고).
- **예약 작업.** Yardlet이 열려 있는 동안 돌아가는 예약 작업을 설정할 수 있고, 한 작업이 다른 작업을 읽거나 메시지를 보내거나 새로 시작하는 세션 도구도 함께 씁니다.
- **다른 Mac의 작업 제어.** 설정 > 원격(`Settings › Remote`)에서 발급한 링크로 다른 Mac의 Yardlet과 한 번 페어링해 두면, 같은 네트워크나 Tailscale, 또는 종단간 암호화 릴레이를 거쳐 별도 창(`File › Connect to Mac…`)에서 그 Mac의 작업을 보고 제어합니다. 로그인 정보와 세션은 작업이 돌아가는 해당 Mac에만 남습니다.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/review-dark.png">
  <img alt="작업의 변경 사항을 검토하는 화면: 대화창 옆 패널에 파일의 diff가 열려 있습니다" src="../images/review-light.png">
</picture>

## 기본값으로 꺼진 기능

아래 옵션은 Yardlet이 평소 건드리지 않는 영역까지 다루므로 직접 켤 때까지 꺼져 있고, 끄면 원래 상태로 되돌립니다.

- **Antigravity 작업에서 즉시 전송(실험적)**(`Settings > General`의 Send now in Antigravity tasks (experimental)): Antigravity 작업이 돌아가는 중에 보낸 메시지가 다음 단계에 바로 들어갑니다. 이 옵션이 켜진 동안 Yardlet은 `~/.gemini/config/plugins/` 아래에 플러그인 폴더를 두고, `agy`는 Yardlet 밖의 대화를 포함한 모든 대화에서 이 폴더를 읽습니다. 옵션을 끄면 폴더가 지워지지만, Yardlet 앱만 지워서는 남습니다.
- **덮개를 닫아도 작업 계속하기**(`Settings > General`의 Keep tasks working with the lid closed): 루트 권한으로 도는 헬퍼를 등록해, 작업이 진행 중일 때 Mac 덮개를 닫아도 잠자기 상태로 들어가지 않게 합니다([권한](#권한) 참고). 앱을 지운 뒤에도 macOS가 백그라운드 항목을 남겨 두므로 Yardlet을 제거하기 전에 먼저 꺼 주세요.

## 요구 사항

- Apple Silicon 또는 Intel Mac의 macOS 15 이상. Intel 버전은 최근에 추가되어 별도 제한 사항이 있습니다([알려진 제한 사항](#알려진-제한-사항) 참고).
- `codex`나 `claude` 같은 에이전트 CLI가 하나 이상 설치되어 로그인된 상태여야 합니다. Yardlet은 CLI 자체 로그인을 그대로 쓰며 다른 앱의 인증 정보를 복사하지 않습니다.
- Windows(Preview): x64 PC의 Windows 11.
- Linux 호스트(Preview): glibc 2.35 이상과 libcurl, SQLite가 있는 x86_64 또는 aarch64 Linux. 아직 데스크톱 앱이 없으며, 작업은 Mac 앱이나 Windows 앱, 휴대폰 앱에서 다룹니다.

## 설치

[Apple Silicon(M1 이상)](https://dl.yardlet.app/readme/arm64) 또는 [Intel Mac](https://dl.yardlet.app/readme/x86_64)용 공증된 디스크 이미지를 내려받으세요(이전 버전과 체크섬은 [릴리스 페이지](https://github.com/zzunkie/yardlet/releases)에 있습니다). 이미지를 열고 Yardlet을 응용 프로그램 폴더로 끌어다 놓으면 됩니다. 사용 중인 Mac에 맞는 빌드를 알아서 골라 주는 [Homebrew](https://github.com/zzunkie/homebrew-tap)로 설치해도 됩니다.

```sh
brew install --cask zzunkie/tap/yardlet
```

어느 쪽으로 설치하든 이후에는 Yardlet이 스스로 업데이트합니다([업데이트](#업데이트) 참고).

`main` 브랜치는 최신 릴리스보다 앞서 있을 수 있어, 이 저장소에 적힌 기능이 아직 설치한 앱에는 없을 수 있습니다. **Yardlet > Yardlet에 관하여**(`Yardlet > About Yardlet`)에서 설치된 버전을 확인하고, 버전별 변경 내용은 [릴리스 페이지](https://github.com/zzunkie/yardlet/releases)에서 볼 수 있습니다.

소스에서 직접 빌드하려면 [개발](#개발)을 참고하세요.

### Windows(Preview)

[릴리스 페이지](https://github.com/zzunkie/yardlet/releases/latest)에서 `YardletApp-win-Setup.exe`를 내려받으세요. 관리자 권한 없이 현재 Windows 사용자에게 Yardlet을 설치하고, 이후에는 스스로 업데이트합니다. 같은 페이지의 `YardletApp-win-Portable.zip`은 설치가 필요 없습니다. 내 폴더에 압축을 모두 풀고 그 안의 `Yardlet.exe`를 여세요. 역시 스스로 업데이트합니다. Windows 앱이 하는 일과 Mac과 다른 점은 [docs/WINDOWS_APP.md](../WINDOWS_APP.md)에 있습니다.

### Linux 호스트(Preview)

Linux에서 Yardlet은 화면 없이 실행되며, 아직 데스크톱 앱은 없습니다. `yardlet host`가 서버나 가상 머신, 늘 켜 두는 컴퓨터에 설치된 에이전트 CLI를 실행하고, 그 작업은 Mac 앱이나 Windows 앱, 휴대폰 앱에서 다룹니다. root 권한 없이 내 계정에 설치됩니다.

```sh
curl -fsSL https://github.com/zzunkie/yardlet/releases/latest/download/yardlet-host-install.sh | sh
yardlet host service install
yardlet host pair
```

`yardlet host service install`은 호스트를 systemd 사용자 서비스로 계속 실행해 두고, `yardlet host pair`는 기기를 짝지을 QR 코드와 링크를 보여 줍니다. 업데이트와 제거, 다른 명령은 [docs/LINUX_HOST.md](../LINUX_HOST.md)에 있습니다.

### 업데이트

Yardlet은 [Sparkle](https://sparkle-project.org)로 자동 업데이트합니다. 하루 한 번 `https://yardlet.app/appcast.xml`(Intel 버전은 `appcast-x86_64.xml`이며 Intel 빌드로 업데이트)을 확인해 새 버전이 있으면 백그라운드에서 내려받고, Yardlet을 종료할 때 설치합니다. **Yardlet > 업데이트 확인…**(`Yardlet > Check for Updates…`)을 누르면 바로 확인하고 **설치 후 재실행**(`Install and Relaunch`)을 띄웁니다. 작업이 돌아가고 있으면 끝난 뒤 다시 시작할지(`Restart When Tasks Finish`), 지금 설치하고 다시 시작할지(`Install and Restart`, 이어갈 수 있는 작업은 다시 시작한 뒤 이어집니다), 취소할지 묻습니다. 기다리는 동안 Yardlet 메뉴에 **업데이트 대기 중**(`Waiting to Update`)이 뜨며, **업데이트 취소**(`Cancel Update`)를 누르면 다음 종료 시점으로 미룹니다. **설정 > 일반 > 자동으로 업데이트 확인**(`Settings > General > Automatically check for updates`)을 끄면 직접 확인할 때까지 아무 요청도 보내지 않습니다.

업데이트는 Yardlet에 내장된 릴리스 키와 같은 Developer ID로 서명된 것만 설치하고, 내려받은 파일은 열기 전에 릴리스 키로 검증합니다. Sparkle은 설정을 Yardlet 환경설정(`SU`로 시작하는 키)에 저장하고, 내려받은 파일은 `~/Library/Caches/com.zzunkie.yardlet/org.sparkle-project.Sparkle/`에 둡니다. 로그인 항목, launch agent, 시스템 헬퍼는 설치하지 않으며, 설치 프로그램은 업데이트를 적용할 때만 실행됩니다.

### 제거

Yardlet을 종료하고 휴지통으로 옮기거나 `brew uninstall --cask zzunkie/tap/yardlet`을 실행하세요. 에이전트, 로그인 상태, 세션은 그대로 남습니다. **설정 > 일반 > 덮개를 닫아도 작업 계속하기**(`Settings > General > Keep tasks working with the lid closed`)를 켜 두었다면 앱을 지우기 전에 먼저 끄세요. 앱을 삭제해도 macOS가 백그라운드 항목을 남겨 두기 때문입니다. 옵션을 끄면 실행될 항목이 남지 않고, **시스템 설정 > 일반 > 로그인 항목 및 확장 프로그램**에서 Yardlet을 끌 수도 있습니다. **Antigravity 작업에서 즉시 전송(실험적)**도 켜 두었다면 함께 꺼야 `~/.gemini/config/plugins/`의 플러그인 폴더가 지워집니다.

Yardlet에 저장한 비밀번호를 남겨 두려면 **설정 > 비밀번호**(`Settings > Passwords`)의 **내보내기**(`Export`)를 먼저 쓰세요. Yardlet으로 다시 가져올 수 있는 암호화 백업이나 다른 비밀번호 관리자용 CSV 파일로 내보낼 수 있으며, 패스키는 내보내지 않습니다. Yardlet 자체 데이터까지 모두 지우려면 아래 항목을 정리하세요.

- `~/.yardlet`(작업 목록, 초안, 읽음 상태)과 `~/Library/Application Support/Yardlet`(브라우저 프로필, 스테이징된 업데이트). `brew uninstall --zap --cask zzunkie/tap/yardlet`을 실행하면 이 두 폴더와 Yardlet 캐시, 환경설정이 함께 지워집니다.
- `~/Library/Logs/Yardlet`(개인정보 보호 항목에 설명된 응답 없음(hang) 로그 저장 위치).
- 사용자 캐시 폴더(`open "$(getconf DARWIN_USER_CACHE_DIR)"`) 안의 `Yardlet Agents`(에이전트가 실행되는 헬퍼 사본).
- 키체인 접근에서 이름이 `Yardlet`으로 시작하는 항목(커넥터 로그인, 스마트폰 원격 제어, 비밀번호 보관함)과, Chromium을 따로 쓰지 않는 경우 `Chromium Safe Storage`.
- **시스템 설정 > 개인정보 보호 및 보안**의 Yardlet 항목.

## 개인정보 보호

Yardlet에는 분석 도구가 없습니다. 사용 데이터를 수집하거나 보내지 않으며, 작업 내용을 받는 서버도 없습니다. 작업 메타데이터, 초안, 읽기 캐시는 `~/.yardlet`에 두고, 에이전트 세션은 각 에이전트 자체 저장소에 남습니다.

휴대폰이나 다른 Mac을 원격으로 페어링한 상태에서 같은 네트워크 밖에 있으면, 종단간 암호화된 메시지가 Yardlet 릴레이(`relay.yardlet.app`)를 거칩니다. 릴레이는 내용을 읽지 못하고 저장하지도 않습니다([relay/README.md](../../relay/README.md)). Mac은 더 가까운 경우가 많은 `yardlet-relay-pages.pages.dev`로도 같은 릴레이에 접속해 먼저 응답하는 쪽을 유지합니다. 커넥터 로그인 정보는 macOS Keychain에 보관하고, 커넥터 요청은 Mac에서 해당 서비스로 바로 나갑니다. 에이전트가 커넥터로 읽은 내용은 로그인된 사용자 계정으로 해당 AI 제공자에게 전달됩니다.

하루 한 번의 업데이트 확인은 User-Agent에 Yardlet과 Sparkle 버전만 담아 `yardlet.app`에 앱캐스트를 요청하고 시스템 프로필은 보내지 않습니다. 업데이트 파일은 GitHub Releases에서 받습니다. 서버 쪽에서는 어차피 들어오는 요청에 한해 릴레이 연결과 푸시, 원격 로그인과 등록된 Mac 수, Yardlet 버전·아키텍처별 업데이트 확인, 링크·아키텍처별 `dl.yardlet.app` 다운로드 횟수만 익명으로 셉니다. 여기에는 IP 주소, 기기, 계정, 룸, 메시지 정보가 들어가지 않습니다([relay/README.md](../../relay/README.md#what-is-counted)). 앱 안에서 적어 보낸 피드백은 창에 안내된 항목(앱 버전과 화면, 문제 보고일 때는 macOS 버전, 에이전트, 오류 코드)과 회신 이메일 주소를 적어 둔 경우 그 주소까지 담아 Yardlet 팀에 비공개 이메일로 전달합니다. 릴레이는 전달만 하고 사본이나 IP 주소를 남기지 않습니다([relay/README.md](../../relay/README.md#feedback)).

Yardlet의 메인 스레드가 250 ms 넘게 응답하지 않으면 시각과 스택(함수 이름만)을 `~/Library/Logs/Yardlet/hangs.log`에 적고, 이전 기록은 `hangs.1.log`부터 `hangs.4.log`에 둡니다. 전체 용량은 약 20 MB 안쪽으로 유지되며 어디로도 보내지 않습니다. `defaults write com.zzunkie.yardlet Yardlet.debug.hangLog -bool NO`를 실행하면 다음 실행부터 기록을 끕니다. 자세한 내용은 [개인정보 처리방침](https://yardlet.app/privacy.html)을 참고하세요.

## 권한

Yardlet은 샌드박스 앱이 아닙니다. Yardlet이 실행하는 에이전트는 터미널에서 직접 실행할 때와 마찬가지로 사용자 계정 권한과 각 에이전트 자체의 승인·샌드박스 설정 아래에서 동작합니다. Yardlet은 아래 권한을 해당 기능에만 쓰며, 처음 필요할 때 macOS가 허용 여부를 묻습니다.

- **카메라 및 마이크**는 내장 브라우저에서 허용한 사이트나 터미널에서 실행한 프로그램이 씁니다.
- **Bluetooth 및 USB**는 내장 브라우저에서 스마트폰·태블릿의 패스키나 보안 키를 쓸 때 필요합니다.
- **자동화(Apple Events)**는 터미널에서 실행한 프로그램이 다른 앱을 제어할 때 요청합니다.
- **캘린더, 미리 알림, 연락처**는 Apple Calendar, Reminders, Contacts 커넥터를 켰을 때 씁니다.
- **로컬 네트워크**는 스마트폰 원격 제어가 켜져 있을 때 같은 Wi-Fi에서 스마트폰이 이 Mac을 찾는 데 씁니다.

에이전트는 **Yardlet Agents** 이름으로 권한을 요청합니다. Claude Code를 포함해 Yardlet이 실행하는 에이전트와 그 에이전트용 로컬 MCP 서버는 Yardlet에 허용한 권한을 공유하지 않고 Yardlet Agents 이름으로 따로 요청합니다. Yardlet Agents는 명령 실행을 위해 위와 같은 종류의 접근 권한을 갖습니다. 데스크톱의 프로젝트 폴더에 처음 접근할 때처럼 권한이 필요해지면 macOS가 확인 창을 띄우고, **시스템 설정 > 개인정보 보호 및 보안**에서 Yardlet과 별도 항목으로 관리합니다. 덕분에 에이전트 CLI가 자체 업데이트되어도 허용해 둔 권한이 그대로 남습니다. 터미널에서 직접 실행한 프로그램은 macOS 터미널 앱과 마찬가지로 Yardlet 이름으로 권한을 요청합니다.

앱 번들 안의 헬퍼 네 개가 메인 프로세스 바깥에서 일을 맡습니다.

- **브라우저 호스트**는 내장 Chromium(CEF) 브라우저를 별도 프로세스로 실행하고, 프로필은 `~/Library/Application Support/Yardlet`에 둡니다.
- **`yardlet-mcp`**는 에이전트 세션을 시작할 때 설정 파일을 건드리지 않고 해당 에이전트의 세션별 옵션으로 붙는 소형 stdio MCP 서버입니다. 에이전트가 호출하는 브라우저 도구, 커넥터, 세션 도구를 로컬 소켓으로 실행 중인 Yardlet에 넘깁니다.
- **Yardlet Agents**는 위에서 설명한 대로 에이전트를 실행합니다. 사용자 캐시 폴더에 둔 사본에서 실행되며, 자체 서명을 검증한 뒤 자신을 띄운 Yardlet이 요청한 작업만 수행합니다.
- **덮개 헬퍼(lid helper)**는 **설정 > 일반 > 덮개를 닫아도 작업 계속하기**를 켰을 때만 돌며 기본값은 꺼짐입니다. Mac 덮개를 닫은 채 잠자기를 막는 시스템 설정에 루트 권한이 필요해 루트 권한 launch daemon으로 실행됩니다. 작업이 돌아가는 동안에만 해당 설정을 켜고, 작업이 끝나거나 Yardlet이 종료·비정상 종료될 때, 그리고 Mac이 시동될 때마다 원래대로 돌려놓습니다. 옵션을 끄면 헬퍼 등록도 해제됩니다.

## 알려진 제한 사항

- Intel 버전은 최근에 추가했습니다. 지금까지 macOS 15.8의 Intel UHD Graphics 630을 단 2018년형 Mac mini 한 대에서 실행, 작업 스트리밍, 내장 브라우저 렌더링을 확인했고, 다른 Intel 그래픽(Iris, AMD Radeon)이나 Intel 환경의 macOS 26에서는 아직 확인하지 못했습니다. CI가 매일 밤 그리고 번들 빌드 방식이 바뀔 때마다 Intel macOS 15와 26에서 실행을 시험하지만, 해당 머신에는 가상 GPU만 있어 내장 브라우저가 화면을 그리기 전에 멈추는 경우가 많습니다. Intel Mac에서 Yardlet을 써 보셨다면, 특히 내장 브라우저가 닫히거나 빈 화면으로 남을 때 `"Intel"`을 고른 [버그 리포트](https://github.com/zzunkie/yardlet/issues/new?template=bug_report.yml)나 [Discussions](https://github.com/zzunkie/yardlet/discussions)로 알려 주세요.
- Intel Mac의 내장 브라우저에서는 많은 사이트의 MP4 영상에 쓰이는 H.264 비디오와 AAC 오디오가 재생되지 않습니다(VP9, AV1을 쓰는 WebM 영상은 재생됩니다). Intel 버전이 해당 코덱이 빠진 CEF 기본 Chromium 빌드를 쓰기 때문이며, Apple Silicon 버전에는 포함되어 있습니다.
- 커넥터, 브라우저 도구, 세션 도구는 Codex, Claude Code와 ACP를 쓰는 에이전트(OpenCode, Antigravity CLI, Kimi Code, Grok Build, Hermes, Kiro CLI)에서 쓸 수 있습니다. Cursor Agent, Pi, Muse Code는 단일 세션에 MCP 서버를 붙이는 수단이 없어 이 도구들 없이 실행됩니다.
- 예약 작업은 Yardlet이 열려 있는 동안에만 돌아갑니다. 앱이 닫혀 있어 놓친 실행은 7일 안에 앱을 다시 열면 한 번 실행됩니다. 일회성 이어하기(continuation)는 대상 작업이 바쁠 때 예정 시각 이후 최대 24시간까지 빈 시점을 기다립니다. 반복 실행과 수동 실행은 바쁜 작업을 건너뜁니다.
- 내장 브라우저에서는 iCloud Keychain에 저장된 패스키를 쓸 수 없습니다([docs/BROWSER_HOST.md](../BROWSER_HOST.md)).
- 개인 에이전트에는 별도 제한 사항이 있습니다([docs/PERSONAL_AGENTS.md](../PERSONAL_AGENTS.md)).
- Yardlet은 1인이 유지 관리하며, 최신 릴리스에만 수정 사항을 반영합니다([SECURITY.md](../../SECURITY.md)).

## 로드맵과 피드백

진행 중인 작업과 앞으로의 계획은 [로드맵](https://github.com/users/zzunkie/projects/1)에 있고, 각 릴리스의 작업은 [마일스톤](https://github.com/zzunkie/yardlet/milestones)에 모여 있습니다. 버그와 아이디어는 [이슈](https://github.com/zzunkie/yardlet/issues/new/choose)에 올리고, 질문은 [Discussions](https://github.com/zzunkie/yardlet/discussions)에 남겨 주세요. 풀 리퀘스트를 보내려면 [CONTRIBUTING.md](../../CONTRIBUTING.md)를 참고하세요. **도움말 > 문제 보고…**(`Help > Report a Problem…`)나 오류 상세 창의 같은 항목을 누르면 Yardlet, macOS, 에이전트 CLI 버전과 함께 홈 폴더 경로, 사용자 이름, 이메일 주소를 뺀 오류 메시지가 미리 채워진 버그 리포트 양식이 브라우저에서 열립니다. GitHub에서 양식을 직접 제출하기 전에는 아무것도 전송되지 않습니다. **도움말 > 진단 로그 보기**(`Help > Show Diagnostic Logs`)는 첨부할 파일을 직접 고를 수 있도록 Yardlet 로그 폴더를 엽니다.

## 라이선스

[MIT](../../LICENSE). 함께 포함된 서드파티 소프트웨어와 상표는 [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md)에 정리되어 있습니다. 지원 에이전트의 제품명과 로고의 권리는 각 소유자에게 있으며, Yardlet은 이들과 제휴 관계가 없고 보증을 받지도 않았습니다.

## 개발

빌드하려면 Xcode 27.1 이상(Swift 6.4)이 필요합니다. Xcode 26에서는 Yardlet을 컴파일할 수 없습니다.

```bash
swift build --build-system native
./scripts/test-fast.sh
swift run --build-system native NativeHarnessClient
```

기본 빌드 시스템은 SwiftTerm의 Metal 셰이더도 함께 컴파일해 Metal 툴체인이 없으면 멈추므로, `--build-system native`로 Metal 툴체인 없이 빌드합니다. `scripts/test-fast.sh`는 문서 외 변경이 있는 풀 리퀘스트마다 CI가 돌리는 것과 똑같이 렌더링, QA 픽스처, 성능 테스트를 제외한 모든 테스트를 실행합니다. `scripts/test-fast.sh --excluded`는 매일 밤 `main`에서 CI가 돌리는 것처럼 제외된 테스트만 실행하고, `swift test --build-system native`는 전체 테스트를 실행합니다. 제외된 테스트 가운데 드롭 테스트는 Yardlet의 작업 타입을 읽는데, 해당 Mac에서 Yardlet 앱을 한 번 이상 열어 Launch Services에 등록된 뒤에야 인식됩니다.

개발 중 일반 macOS 앱 번들을 만들려면 다음 명령을 실행하세요.

```bash
./scripts/build-app.sh
open .build/Yardlet.app
```

Yardlet 안에서 설치된 앱을 업데이트하려면(예를 들어 Yardlet 자체를 개발하는 Yardlet 작업에서), 릴리스 번들을 빌드해 스테이징한 뒤 **Yardlet > 업데이트 설치…**(`Yardlet > Install Update…`)를 고르세요. Sparkle 피드와 키 없이 빌드한 번들([릴리스](#릴리스) 참고)에는 업데이트 확인… 대신 이 메뉴가 뜨며 외부로 업데이트 요청을 보내지 않습니다.

```bash
./scripts/build-app.sh release && ./scripts/stage-update.sh
```

스테이징은 번들을 검증한 뒤 `~/Library/Application Support/Yardlet/Updates/Pending`에 복사하며, 설치된 앱을 직접 건드리지 않습니다. 업데이트 설치…를 누르면 확인을 거친 뒤 일반 종료 경로로 Yardlet을 종료하고(실행 중인 작업이 있으면 경고 표시), 분리된 설치 프로그램이 앱 종료를 확인한 뒤 번들을 교체합니다. 이전 번들은 `Updates/Previous`에 남겨 두고 Yardlet을 다시 엽니다. 작업, 초안, 기록은 번들 밖에 저장되어 그대로 남으며, 설치 프로그램 로그는 `Updates/install.log`에 적힙니다.

업데이트 설치…는 더 높은 빌드 번호(`CFBundleVersion`)나 같은 빌드 번호의 다른 빌드로만 넘어갑니다. 설치된 앱보다 빌드 번호가 낮은 스테이징 빌드는 스테이징 시점, 제안 시점, 설치 프로그램 단계에서 모두 거부됩니다. 이전 빌드로 돌아가려면 `Updates/Previous`에 있는 이전 번들로 앱을 직접 교체하세요. 실행 중인 작업이 있을 때 업데이트 설치…를 열면 **작업이 끝나면 다시 시작**(`Restart When Tasks Finish`)도 고를 수 있습니다. 몇 초 동안 실행 중인 작업이나 서브에이전트가 없을 때까지 기다렸다가 스테이징된 빌드가 선택한 것과 같은지 확인하고 같은 종료 절차로 설치합니다. 기다리는 동안 Yardlet 메뉴에 상태가 뜨며 **업데이트 취소**(`Cancel Update`)로 취소할 수 있습니다.

Yardlet은 Claude 앱이 내려받은 업데이트를 알리는 것처럼, 따로 묻지 않아도 스테이징된 빌드를 알려 줍니다. 사이드바 아래쪽 계정 버튼 위와 메뉴 막대 메뉴의 종료(Quit) 위에 **업데이트하려면 다시 시작**(`Restart to update`)이 뜨며, 둘 다 업데이트 설치…를 엽니다. 창이 열릴 때, Yardlet이 앞으로 나올 때, 그리고 1분마다 한 번씩 확인하는데, 이때는 스테이징된 빌드가 Yardlet 번들인지, 현재 설치된 버전과 다른지, 이전 빌드인지까지만 봅니다. 서명은 실제 설치 시점에 검증합니다. Sparkle로 업데이트하는 빌드는 이 확인을 하지 않습니다.

번들 스크립트는 기존 리소스 배치를 유지하려고 SwiftPM의 네이티브 빌드 엔진을 씁니다. 기본값이 Swift Build인 툴체인에서도 같은 파이프라인을 쓰려면 `swift test --build-system native`를 실행하세요. 번들 스크립트가 쓰는 엔진을 바꾸려면 `YARDLET_BUILD_SYSTEM`을 지정하면 됩니다.

작은 변경 사항에는 `./scripts/test-fast.sh`로 창 없는 렌더링, QA 픽스처, 성능 테스트를 뺀 모든 테스트를 돌릴 수 있습니다(빌드 후 약 3분 소요, 전체 스위트 직렬 실행은 약 15분 소요). 테스트마다 프로세스를 띄우는 `swift test --parallel`과 달리, XCTest 테스트를 최대 64개씩 묶어 배치당 xctest 프로세스 하나로, 동시에 4개 프로세스씩 실행합니다(`scripts/xctest-batches.py`). 프로세스가 비정상 종료된 테스트는 실패로 처리하고, 같은 배치의 나머지 테스트는 새 프로세스에서 다시 돌립니다. 릴리스 전에는 전체 스위트를 실행하세요.

`scripts/test-fast.sh`, `scripts/build-app.sh`, `scripts/build-cef.sh`와 성능 벤치마크는 먼저 해당 Mac의 모든 체크아웃이 공유하는 잠금 파일 `~/Library/Caches/yardlet-heavy-build.lock`을 기다립니다. 덕분에 동시에 시작한 빌드와 테스트가 겹치지 않고 차례대로 실행되며, 벤치마크를 뺀 작업은 잠금을 잡은 동안 낮은 우선순위로 돕니다(`scripts/heavy-lock.sh`). CI에서는 기다리지 않습니다. 직접 돌리는 빌드도 같은 순서에 맞추려면 다음처럼 실행하세요.
`nice -n 10 /usr/bin/lockf -t 21600 ~/Library/Caches/yardlet-heavy-build.lock swift build --build-system native`

`./scripts/perf-bench/run.sh --build`는 성능 벤치마크를 실행합니다. 화면 밖의 QA 사본에서 앱 전체의 고정 장면(실행, 대기, 스트리밍, 긴 Codex 기록, 긴 사이드바, 브라우저 탭)과 테스트 스위트 벤치마크를 돌려 같은 Mac의 이전 실행 결과와 비교합니다. 자세한 내용은 [docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md)를 참고하세요.

`./scripts/simulator-qa/run-check.sh`는 실행 시점에 전용 시뮬레이터를 만들어 창 없이 부팅한 뒤 시뮬레이터 호스트(iOS 시뮬레이터를 표시하고 제어하는 헬퍼)를 검증하고, 실패하더라도 테스트 뒤 시뮬레이터를 지웁니다. iOS 시뮬레이터 런타임이 포함된 Xcode가 필요하며 다른 시뮬레이터는 건드리지 않습니다. `./scripts/simulator-qa/run-panel-check.sh`는 백그라운드로 띄운 QA 사본 앱에서 같은 방식으로 시뮬레이터 탭을 검증하고, 해당 사본의 `yardlet-mcp`로 에이전트의 시뮬레이터 도구를 호출합니다([docs/SIMULATOR.md](../SIMULATOR.md), "Checking it" 절).

`./scripts/simulator-qa/run-android-check.sh`와 `./scripts/simulator-qa/run-android-panel-check.sh`는 전용 폴더에 AVD를 만들어 Android 에뮬레이터로 Android 화면과 시뮬레이터 탭을 검증한 뒤 지웁니다(패널 검증은 네트워크 기기처럼 `adb connect`로도 연결합니다). 시스템 이미지가 설치된 Android SDK가 필요하며 다른 에뮬레이터, 기기, adb 서버는 건드리지 않습니다. `./scripts/simulator-qa/run-android-install-check.sh`는 임시 홈 디렉터리에 탭을 통해 Android SDK를 실제로 설치한 뒤 다시 지우고(약 2.3 GB), `./scripts/simulator-qa/run-android-device-check.sh <serial>`은 USB로 연결되어 화면이 켜지고 잠금이 풀린 실제 스마트폰에서 설정 앱만 열어 탭을 검증합니다.

번들에는 창 내 브라우저(별도 브라우저 호스트 프로세스에서 도는 Chromium Embedded Framework)가 들어갑니다. 빌드 스크립트는 `~/Library/Caches/Yardlet/CEF/`에서 해당 아키텍처용으로 고정된 CEF 배포판의 해시를 검증해 쓰며, 파일이 없으면 다운로드 명령을 안내하고 멈춥니다. `YARDLET_DOWNLOAD_CEF=1`을 설정하면 알아서 내려받습니다. 디버그 번들은 `YARDLET_WITHOUT_CEF=1`로 CEF 없이 빌드할 수 있고, `swift build`, `swift run`, `swift test`는 CEF 없이도 동작하며 WebKit 미리보기로 대체됩니다. 자세한 내용은 [docs/BROWSER_HOST.md](../BROWSER_HOST.md)를 참고하세요.

번들에는 Android 에뮬레이터 화면을 보여 주는 scrcpy 서버도 들어갑니다. 스크립트가 첫 빌드 때 고정된 릴리스를 `~/Library/Caches/Yardlet/scrcpy/`에 내려받고 매 빌드마다 SHA-256을 검증합니다([docs/SIMULATOR.md](../SIMULATOR.md), "The screen" 절).

번들은 빌드하는 Mac의 아키텍처에 맞춰 만들어집니다. `YARDLET_ARCHS=x86_64`는 Intel CEF 빌드를 포함해 Intel Mac용으로 빌드합니다. `YARDLET_ARCHS="arm64 x86_64"`는 각 실행 파일을 `lipo`로 합친 유니버설 번들을 만들며, 각 CEF 빌드가 단일 아키텍처 전용이므로 `YARDLET_WITHOUT_CEF=1`이 적용된 디버그 번들로 생성됩니다. CI는 두 아키텍처 각각의 릴리스 번들을 디스크 이미지로 빌드한 뒤 Apple Silicon과 Intel의 macOS 15, 그리고 Intel의 macOS 26에서 실행하고, 같은 아키텍처의 디버그 번들로 브라우저 패널을 엽니다(`.github/workflows/launch.yml`). 이 워크플로는 `main`에서 매일 밤, 수동 실행 시, 그리고 번들 빌드 방식을 바꾸는 푸시와 풀 리퀘스트에서 돕니다. Intel 환경에서는 GitHub의 Intel Mac이 가상 GPU를 써서 Chromium이 렌더링을 시작하지 못하는 경우가 많으므로 브라우저 검증 결과는 보고만 합니다.

새 SDK가 macOS 15 이후 추가된 API로 표시하지 않은 채 들여온 심볼은 강하게 링크되어, 해당 API가 없는 macOS 15 버전에서는 `main`에 들어가기 전에 앱이 멈춥니다. `./scripts/check-macos-symbols.sh <app> <SDK>`는 이전 SDK 기준으로 번들의 macOS 임포트를 검사합니다. CI의 macOS 15 이미지가 최신 15.x를 돌리므로 CI는 Xcode 16.0의 macOS 15.0 SDK를 기준으로 검사합니다.

### iPhone 앱

iPhone 앱은 `Apps/iOS`에 있으며, Mac의 원격 기능과 같은 `YardletRemote` 패키지 타깃을 빌드하는 Xcode 프로젝트입니다. Mac과 함께 또는 단독으로 빌드하고 실행하는 방법은 [Apps/iOS/README.md](../../Apps/iOS/README.md)에 정리되어 있습니다.

### 스크린샷과 데모 영상

디버그 빌드에는 공개용 스크린샷과 영상을 찍기 위한 쇼케이스 장면(`--ui-fixture=showcase`)이 들어 있습니다. 가상의 영문 프로젝트, 인물, 계정으로 구성되어 있으며 Codex, Claude Code, OpenCode 작업과 체크를 통과한 풀 리퀘스트를 보여 줍니다. `--ui-fixture-playback`을 함께 주면 녹화용 시나리오를 반복 재생해, 실행 중인 Claude Code 작업 옆에서 한도가 남은 계정으로 Codex 작업을 시작하는 흐름을 보여 줍니다. `scripts/showcase/capture.sh <folder>`는 별도 번들 식별자와 임시 홈을 쓰는 `.build/Yardlet.app`의 QA 사본에서 라이트 모드와 다크 모드의 정지 이미지와 반복 영상을 캡처한 뒤 해당 사본을 휴지통으로 옮깁니다. 화면 잠금이 풀려 있어야 하며 화면 기록 권한이 필요합니다. 장면 목록과 파일 이름은 스크립트 상단 주석을 참고하세요.

### 서명과 공증

macOS 빌드는 SDK에서 SQLite를 찾아 `/usr/lib/libsqlite3.dylib`에 링크하므로, Developer ID 라이브러리 검증이 로컬 Homebrew 패키지에 의존하지 않습니다.

`build-app.sh`는 기본적으로 ad-hoc 서명을 합니다. 키체인 인증서로 서명(hardened runtime, `Packaging/Entitlements`의 구성 요소별 entitlement, `scripts/sign-app.sh`로 안쪽부터 바깥쪽 순서 서명)하고 공증까지 하려면 다음 명령을 실행하세요.

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/build-app.sh release
./scripts/notarize.sh --dry-run   # local checks only; nothing is sent
./scripts/notarize.sh             # submit, wait, staple: the app, then .build/Yardlet-<version>.dmg
```

- Mac당 한 번 터미널에서 공증 자격 증명을 저장해 두세요. `notarytool`이 앱 암호(appleid.apple.com > 로그인 및 보안)를 물어 로그인 키체인에 저장하며, 스크립트는 비밀번호를 직접 다루지 않습니다.
  `xcrun notarytool store-credentials yardlet-notary --apple-id <Apple ID email> --team-id <team>`
  다른 프로파일 이름을 쓰려면 `--keychain-profile <name>`이나 `YARDLET_NOTARY_PROFILE`로 지정합니다.
- `notarize.sh`는 먼저 모든 Mach-O 파일에 Developer ID, 보안 타임스탬프, hardened runtime이 적용되어 있고 `get-task-allow`가 없는지, 그리고 프로파일이 있는지 확인합니다. 이어서 앱을 zip으로 묶어 제출하고 스테이플한 뒤, 스테이플된 앱을 `/Applications` 링크와 함께 디스크 이미지(`--output <file.dmg>`)에 담아 앱 인증서로 서명·제출·스테이플하고 둘 다 `spctl`로 검증합니다.
- Entitlement 구성: Renderer와 GPU 헬퍼는 Chrome과 마찬가지로 `cs.allow-jit`를, 브라우저 호스트는 패스키용 Bluetooth와 USB를 갖습니다. 앱 본체는 실행하는 브라우저 호스트용 Bluetooth와 더불어 macOS가 Yardlet에 귀속시키는 터미널 프로그램용 Apple Events, 마이크, 카메라, 캘린더, 연락처 권한을 갖고, Yardlet Agents는 실행하는 에이전트용으로 같은 개인정보 entitlement를 갖습니다. 각 항목의 사용 목적 문구는 해당 `Info.plist`에 들어 있습니다.
- Yardlet Agents(`Contents/Helpers/Yardlet Agents.app`)는 `<app identifier>.agents` 식별자로 서명됩니다. 자신을 띄운 Yardlet으로부터 로컬 소켓을 통해 각 프로그램과 인자, 환경 변수, 작업 폴더를 넘겨받습니다. Yardlet은 designated requirement로 헬퍼 자체 코드가 도는 프로세스에만 이 정보를 넘기고, 팀 인증서로 서명된 경우 헬퍼 역시 같은 팀이 서명한 해당 식별자의 앱에서만 요청을 받습니다. 모든 에이전트는 자체 서명 여부와 관계없이 이 경로로 시작되며, 헬퍼는 자신의 명령줄에 적힌 프로그램을 직접 실행하지 않습니다. 헬퍼가 없는 빌드에서는 에이전트가 Yardlet의 직접 자식 프로세스로 실행됩니다.
- 설정 > 일반 > "덮개를 닫아도 작업 계속하기" 뒤에서 도는 덮개 헬퍼(`Contents/Helpers/yardlet-lid-helper`, launchd property list 위치는 `Contents/Library/LaunchDaemons`)는 레이블과 같은 `<app identifier>.lid-helper` 식별자로 서명됩니다. 앱과 헬퍼는 같은 팀이 서명한 경우에만 서로를 받아들이고, `sign-app.sh`가 팀 정보를 채워 넣는 property list의 실행 제약(`SpawnConstraint`) 덕분에 launchd는 다른 실행 파일을 루트 권한으로 띄우지 않습니다. ad-hoc 서명 빌드에는 팀 정보가 없으므로 property list를 넣지 않고 이 헬퍼를 뺍니다.
- 시뮬레이터 호스트(`Contents/Helpers/Yardlet Simulator Host.app`)에는 별도 entitlement가 없고 앱에도 `disable-library-validation`이 없습니다. 실행 시점에 Apple이 서명한 Xcode의 SimulatorKit과 CoreSimulator를 엽니다. Yardlet은 macOS 개인정보 보호 체계에서 이 헬퍼가 스스로 책임을 지도록 띄우므로 사용자가 Yardlet에 허용한 권한을 물려받지 않습니다. Desktop, Documents, Downloads 안에 있는 개발 빌드의 헬퍼는 macOS가 폴더 접근 권한을 묻지 않도록 임시 폴더 사본에서 실행합니다. 이 헬퍼는 개인정보 보호 및 보안의 손쉬운 사용(Accessibility) 목록에 올라가게 만드는 `AXIsProcessTrusted`를 호출하지 않습니다. 시작 시 `sandbox-exec`가 적용하는 샌드박스(`SimulatorHostSandbox`) 안에서 돌며, 자기 번들과 Xcode, CoreSimulator, 시뮬레이터 런타임만 읽고, Metal 셰이더 캐시만 쓰며, Apple 기본 프로파일 외에는 Yardlet의 서피스 포트에만 연결하고 네트워크 접근은 막힙니다.
- Developer ID 인증서는 Apple 타임스탬프 서버를 통해 보안 타임스탬프로 서명합니다. 로컬 확인용 Apple Development 같은 다른 인증서는 `YARDLET_SIGNING_TIMESTAMP=1`을 주지 않으면 타임스탬프 없이 서명합니다. 공증할 수 있는 것은 Developer ID 빌드뿐입니다.
- `YARDLET_PROVISIONING_PROFILE=<path>`를 지정하면 Developer ID 프로파일이 부여하는 entitlement와 함께 브라우저 호스트(`Yardlet Browser Host.app/Contents/embedded.provisionprofile`)에 들어갑니다. 프로파일은 App ID `<team>.com.zzunkie.yardlet.browser-host`용이어야 하며 앱 본체에는 필요하지 않습니다. 기본 CEF 빌드의 키체인 그룹에는 팀 ID가 없어 Touch ID 패스키가 꺼져 있으며, `YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1`을 켜면 서명 팀의 키체인 그룹을 적용합니다(docs/BROWSER_HOST.md §7). 릴리스 빌드에는 둘 다 들어가며 `release.sh`는 프로파일을 필수로 요구합니다.
- Developer ID 빌드는 브라우저 쿠키 키를 모의 키체인 대신 로그인 키체인에 보관하므로, 전환한 뒤 한 번은 내장 브라우저의 사이트에 다시 로그인해야 합니다.
- 설치된 앱이 Developer ID로 서명된 상태라면 `stage-update.sh`와 업데이트 설치…는 같은 designated requirement(같은 식별자, 같은 팀)를 충족하는 빌드만 받습니다. 업데이트도 같은 인증서로 빌드하세요.
- `sign-app.sh`는 Developer ID용 Sparkle 문서에 따라 같은 인증서, hardened runtime, 타임스탬프로 Sparkle 프레임워크를 안쪽부터 바깥쪽 순서(XPC 서비스, `Autoupdate`, `Updater.app`, 그다음 프레임워크)로 서명합니다. 공증 검사도 다른 모든 Mach-O 파일과 똑같이 이들을 검증합니다.

### 릴리스

`scripts/release.sh`는 릴리스 산출물을 준비하며 직접 게시하지는 않습니다.

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/release.sh \
  --appcast <yardlet-site checkout>/appcast.xml \
  --appcast-x86_64 <yardlet-site checkout>/appcast-x86_64.xml --notes notes.md
```

Apple Silicon과 Intel Mac용으로 릴리스 과정을 두 번 돌립니다. 각 회차마다 해당 단일 아키텍처의 릴리스 번들을 해당 CEF 빌드, Sparkle 피드(`YARDLET_SPARKLE_FEED_URL`, 기본값 `https://yardlet.app/appcast.xml`, Intel은 `.xml` 앞에 `-x86_64` 추가), 공개 키와 함께 빌드하고, `notarize.sh`로 앱과 디스크 이미지(`Yardlet-<version>.dmg`, Intel은 `Yardlet-<version>-x86_64.dmg`)를 공증합니다. 이어서 Sparkle의 `generate_appcast`를 실행해 EdDSA 키로 이미지에 서명하고 GitHub 릴리스 `v<version>` 아래의 다운로드 경로를 담아 해당 아키텍처용 앱캐스트를 기록합니다.

그다음 각 이미지 안의 모든 실행 파일이 올바른 아키텍처인지, 브라우저 호스트에 프로파일과 Touch ID 키체인 그룹이 들어 있는지, 앱에 내장된 키가 서명을 수락하는지 검증하고 게시 절차를 출력합니다. 게시 절차는 두 이미지를 포함한 GitHub 드래프트 릴리스 생성, macOS 15와 26에서 드래프트 이미지를 열어 앱과 브라우저 호스트를 실행해 보는 `"Check a release's disk images"` 워크플로(`.github/workflows/release-check.yml`) 실행, 통과 후 드래프트 공개, 사이트에 두 앱캐스트 반영, Homebrew cask의 두 해시 갱신 순입니다. 모든 산출물은 `.build/release-<version>/arm64/`와 `.build/release-<version>/x86_64/`에 저장됩니다.

- 먼저 `Packaging/Info.plist`의 `CFBundleShortVersionString`과 `CFBundleVersion`을 올리고 커밋하세요. Sparkle은 `CFBundleVersion`으로 업데이트 순서를 판단합니다.
- 해당 커밋에서 성능 벤치마크를 먼저 돌리세요. 어떤 예산(budget)도 실패하면 안 됩니다([docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md), "Before a release" 절).
- EdDSA 키는 유지 관리자당 한 번만 만듭니다. `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account yardlet`을 실행하면 로그인 키체인에 개인 키가 생성되고 공개 키가 출력됩니다. `release.sh`는 `generate_keys --account yardlet -p`로 공개 키를 읽어 오며(`YARDLET_SPARKLE_PUBLIC_KEY`로 직접 지정하거나 `YARDLET_SPARKLE_ACCOUNT`로 다른 계정 이름 사용 가능), `generate_keys --account yardlet -x <file>`로 사본 하나를 내보내 오프라인에 보관하고 저장소에는 절대 넣지 마세요. 이 키가 없으면 이미 설치된 앱은 같은 Developer ID로 서명한 새 키를 쓰는 Sparkle 키 순환(key rotation)을 통해서만 업데이트할 수 있습니다.
- `build-app.sh`는 `YARDLET_SPARKLE_FEED_URL`과 `YARDLET_SPARKLE_PUBLIC_KEY`가 모두 설정된 경우에만 `SUFeedURL`과 `SUPublicEDKey`를 기록합니다. `prepare-qa.sh`가 만드는 QA 사본에서는 이 항목들을 뺍니다.
- `--skip-notarize`는 게시해서는 안 되는 이미지로 절차를 로컬에서 시험할 때 쓰고, `--ed-key-file <file>`은 키체인 대신 키 파일로 서명합니다.

Touch ID QA를 하려면 서명 팀 아래에 명시적 App ID `com.zzunkie.yardlet.browser-host`를 등록하고, 기존 Developer ID Application 인증서로 **Developer ID** 프로비저닝 프로파일을 만드세요. 내려받은 프로파일은 `~/Library/Developer/Yardlet/`처럼 체크아웃 바깥에 두고 절대 커밋하지 마세요. 프로파일의 팀과 `com.apple.application-identifier`가 서명 인증서 및 호스트와 일치해야 하며, 만료일이 미래여야 하고 `ProvisionsAllDevices`가 true여야 합니다. 패치된 CEF 빌드가 쓰는 키체인 그룹(`<team>.com.zzunkie.webauthn` 및 `…webauthn-uvk`, 보통 `<team>.*`로 포함)도 허용해야 합니다. 현재 Apple Developer 포털에는 별도 Keychain Sharing 체크박스가 없으므로, 관련 없는 기능을 켜는 대신 생성된 프로파일을 직접 확인하세요. 자세한 내용은 Apple의 [키체인 공유 문서](https://developer.apple.com/documentation/xcode/configuring-keychain-sharing)를 참고하세요.

별도 워크트리에서 빌드한 뒤 같은 서명 환경 변수로 QA 사본을 준비하세요.

```bash
export YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)"
export YARDLET_PROVISIONING_PROFILE="$HOME/Library/Developer/Yardlet/Yardlet_Browser_Host_Developer_ID.provisionprofile"
export YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1
nice -n 10 ./scripts/build-app.sh debug
nice -n 10 ./scripts/browser-host-qa/prepare-qa.sh .build/Yardlet.app \
  .build/browser-host-qa/YardletPasskeyQA.app com.zzunkie.yardletqa.passkey
./scripts/browser-host-qa/qa-launch.sh .build/browser-host-qa/YardletPasskeyQA.app \
  "$PWD/.build/browser-host-qa/qa-home" "$PWD/.build/browser-host-qa/app.log" -- \
  --ui-fixture=conversation --ui-fixture-surface=browser --ui-fixture-browser-ignore-occlusion
```

프로파일을 넘기면 `prepare-qa.sh`는 프로파일이 유효하게 유지되도록 브라우저 호스트의 원래 App ID를 보존하고, 바깥쪽 앱과 다른 헬퍼에는 QA 식별자를 적용합니다. 별도 QA 홈과 대화 픽스처를 지정해 `qa-launch.sh`로 실행하세요. 쿠키 키체인은 모의 상태로 유지되지만 Touch ID QA는 실제 키체인 접근 그룹을 쓰므로 사용자가 직접 인증해야 합니다. `webauthn.io` 같은 공개 테스트 사이트에서 플랫폼 인증기로 등록과 인증이 모두 성공하는지 확인하세요. 서명이 유효하거나 인증기를 쓸 수 있다고 해서 두 절차가 성공한 것은 아닙니다.
이 설정으로 iCloud Keychain 패스키가 켜지지는 않습니다(docs/BROWSER_HOST.md §7).

런타임 경로는 세션마다 선택되며, 로컬 인덱스는 어느 하네스도 미리 실행하지 않고 복원합니다.

Yardlet이 관리하는 작업 메타데이터, 초안, 읽기 캐시는 `~/.yardlet`에 저장됩니다. 새 작업은 각 하네스의 원래 세션 저장소를 씁니다. Codex는 네이티브 `CODEX_HOME`(보통 `~/.codex`)에서 실행되므로 같은 제공자 세션 ID를 Yardlet이나 원래 Codex 클라이언트 양쪽에서 이어 열 수 있습니다. Account Center도 같은 홈을 쓰며, Yardlet은 자격 증명, 설정, 세션 기록을 다른 홈으로 복사하지 않습니다.

이전에 만든 격리형 Codex 작업은 저장된 범위를 그대로 유지하며 `~/.yardlet/harnesses/codex/home` 아래에서 계속 이어 실행하거나 포크합니다. 다른 위치로 옮기거나 몰래 다른 세션에 다시 연결하지 않습니다. 가져온 네이티브 기록은 원래 ID를 유지하고, Yardlet의 사이드바 인덱스와 로컬 UI 상태는 제공자 저장소와 분리되어 관리됩니다. 각 작업이 무엇을 저장하고 Yardlet이 무엇을 읽는지는 [네이티브 세션 저장소](../NATIVE_SESSION_STORAGE.md)를 참고하세요.

추가 제공자 계정은 설정 > 하네스 계정(`Settings › Harness Accounts`)에서 등록할 수 있습니다. 새 작업을 만들 때 남은 한도에 따라 계정을 고를 수 있으며, 저장된 작업은 선택한 CLI 환경을 유지합니다.
지원 범위와 경계는 [프로바이더 연결](../PROVIDER_CONNECTIONS.md)을 참고하세요.

Claude는 선택한 공식 CLI의 자체 인증을 씁니다. `claude auth status`가 `loggedIn: false`를 보고하면 `claude auth login`을 실행하세요. 클라이언트는 Claude Desktop의 자격 증명이나 제공자 토큰을 가져오지 않습니다. 명시적인 Claude 런타임이 저장되어 있지 않으면 클라이언트는 더 오래된 PATH 바이너리보다 Claude Desktop에 번들된 최신 실행 가능 CLI를 먼저 고르며, 정확한 경로는 새 세션 시트에서 확인하고 바꿀 수 있습니다.
