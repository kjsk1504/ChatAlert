# ChatAlert

Slack·카카오톡·Discord·문자 알림과 새 메일을 **여러 모니터에 크게 다시 보여 주는** 앱입니다.
다른 모니터를 보고 있어도 나를 부른 메시지를 놓치지 않게, 빛줄기가 모니터를 가로질러 그 앱 창까지 날아갑니다.
macOS(메뉴 막대 앱)와 Windows(작업 표시줄 트레이 앱) 판이 있습니다.

![옆으로 두 대에서 본 모습](docs/demo-windows.webp)

## 한눈에 보기

| 알림 | 화면에 보이는 것 |
|---|---|
| 나를 **@태그**하거나 **1:1** 로 온 메시지 | 빛줄기가 그 앱 창까지 날아가 창 테두리가 깜빡이고, 그 자리에 카드가 뜬다. 카드의 **[확인]** 을 누르면 그 앱(채팅방)이 열린다 |
| **새 메일** | 양쪽 끝에서 빛이 와 가운데 모니터에서 만나고 카드가 뜬다 |
| 그 밖의 활동(채널 새 글 등) | 모니터마다 오른쪽 위에 작은 버블이 잠깐 떴다 사라진다 |

- 앱마다 색이 달라 어느 앱인지 바로 압니다 — Slack 흰색 · 카카오톡 노랑 · Discord 보라 · 문자 파랑 · 메일 주황(바꿀 수 있음)
- 카카오톡·Discord·문자는 기본으로 보낸 사람·내용을 숨기고 '새 메시지가 왔습니다'만 띄웁니다(앱마다 끄고 켬)
- 빛줄기가 오는 방향은 모니터 배치에 맞춰 앱마다 고릅니다 → [빛줄기 방향](#빛줄기-방향)

## 실제 모습

아래는 시험 명령으로 띄운 예시 알림입니다(배경은 녹화용 빈 화면).

**모니터 한 대** — 한 화면 안에서도 방향을 고를 수 있습니다: ← 왼쪽으로 · ↓ 아래로 · 위아래 → 가운데 · 양옆 → 가운데 · 네 꼭짓점 → 한 점

![모니터 한 대](docs/demo-one-monitor.webp)

**위아래로 두 대** (노트북 위에 큰 모니터를 둔 배치) — 자동 방향이 세로로 갑니다

<img src="docs/demo-stacked.webp" alt="위아래로 두 대" width="400">

**옆으로 세 대** (macOS) — 마지막 장면은 가운데 모니터의 네 꼭짓점에서 빛이 모이는 방식입니다

![옆으로 세 대](docs/demo-macos.webp)

맨 위 영상은 옆으로 두 대(Windows)입니다. 여러 대일 때 위 칸은 모니터 전체, 아래 칸은 카드가 뜨는 자리를 확대한 것입니다.

## 지원 환경

| | macOS | Windows |
|---|---|---|
| 운영체제 | macOS 14 이상(Apple 실리콘·Intel) | Windows 10(1903 이상)·11 |
| 지켜보는 알림 | Slack · 카카오톡 · Discord · 채팅+(문자) · Apple Mail | Slack · Discord · 카카오톡 PC · Outlook/Windows 메일 · Chrome 의 Gmail<br>**휴대폰 연결(Phone Link)** 로 들어오는 휴대폰의 Slack·카카오톡·Discord·문자 |
| 필요한 권한 | 전체 디스크 접근(필수) · 손쉬운 사용(선택) | 없음 — 지켜볼 앱의 Windows 알림만 켜 두면 됨 |
| 설치 | [배포판](https://github.com/kjsk1504/ChatAlert/releases/latest)(dmg) 또는 직접 빌드 | 직접 빌드(.NET 9 SDK) |
| 자동 업데이트 | 있음 | 없음 |

맥에서는 Apple Mail 의 분류(프로모션·업데이트 등)를 버블로 내리고, 알림을 꺼 둔 카카오톡 채팅방도 버블로 알려 줍니다(Dock 배지).
Windows 의 카카오톡 PC 는 내용을 읽을 수 없어 '새 메시지가 왔습니다'로만 띄웁니다.

## 설치

### macOS

1. [최신 배포판](https://github.com/kjsk1504/ChatAlert/releases/latest)에서 `ChatAlert-<버전>.dmg` 를 받아 열고, `ChatAlert` 를 **응용 프로그램** 폴더로 끌어다 놓습니다.
2. 응용 프로그램 폴더에서 엽니다. '확인되지 않은 개발자'로 막히면 **시스템 설정 → 개인정보 보호 및 보안 → 아래쪽 '그래도 열기'** 를 누릅니다.
3. 처음 실행 안내를 따라 **전체 디스크 접근 권한**(필수)과 **손쉬운 사용**(선택)을 줍니다. 목록에 없으면 `+` 로 `/Applications/ChatAlert.app` 을 추가합니다.
4. 메뉴 막대의 종 아이콘이 ChatAlert 입니다. [처음 설정](#처음-설정)으로 갑니다.

새 판은 앱이 알아서 받아 바꿔 끼웁니다(6시간마다 확인, 메뉴 **업데이트 확인…** 으로 바로 확인).

### Windows

1. [.NET 9 SDK](https://dotnet.microsoft.com/download/dotnet/9.0) 를 설치합니다.
2. 이 저장소를 받아 PowerShell 에서 실행합니다(관리자 권한 필요 없음).
   ```powershell
   powershell -ExecutionPolicy Bypass -File windows\build.ps1
   ```
   빌드 → `%LOCALAPPDATA%\Programs\ChatAlert` 에 설치 → 로그인 시 자동 실행 등록 → 시작까지 합니다.
3. 작업 표시줄 오른쪽 아래(`^` 숨겨진 아이콘 안)의 종 아이콘이 ChatAlert 입니다. 끌어서 작업 표시줄에 꺼내 두면 편합니다.
4. 지켜볼 앱의 알림이 **Windows 설정 → 시스템 → 알림** 에서 켜져 있어야 합니다.
   휴대폰 알림도 받으려면 **휴대폰 연결** 앱에서 휴대폰을 연결하고, 그 앱 설정의 알림에서 Slack·카카오톡·Discord·메시지를 켭니다.

지우기: `windows\build.ps1 -Uninstall` (설정·로그는 남깁니다)

## 처음 설정

설정 창을 엽니다 — 맥은 종 아이콘 → **설정…**(⌘,), Windows 는 종 아이콘을 두 번 누릅니다.

1. **내 표시 이름**, **Slack 사용자 ID**, **내 메일 주소** 를 넣습니다. 메시지에 이 이름·ID 가 들어 있으면 나를 태그한 것으로 봅니다.
2. **[저장]** 하면 바로 적용됩니다.
3. 종 아이콘 메뉴의 **시험: Slack / 카카오톡 / …** 으로 효과를 미리 봅니다.

설정 창에서는 이 밖에 앱별 색·빛줄기 방향·내용 숨김, 효과가 남는 시간, 버블 수, 메일 알림을 고릅니다.

## 빛줄기 방향

설정 창 '앱별 색·빛줄기 방향'에서 앱마다 고릅니다. 맥·Windows 가 같습니다.

| 고르는 것 | 움직임 | 이럴 때 |
|---|---|---|
| **자동**(기본) | 앱 창이 있는 자리의 반대편 끝 모니터에서 출발해 창까지 온다 | 대부분. 모니터를 위아래로 쌓아 두었으면 저절로 세로로 간다 |
| ← 왼쪽으로 / 오른쪽으로 → | 오른쪽 끝(왼쪽 끝)에서 출발해 가로로 온다 | 앱마다 방향을 정해 두고 싶을 때 |
| ↑ 위로 / ↓ 아래로 | 아래 끝(위 끝)에서 출발해 세로로 온다 | 노트북을 아래, 큰 모니터를 위에 둔 배치 |
| 양옆 → 가운데 | 왼쪽·오른쪽 끝에서 동시에 와 가운데 모니터에서 만난다 | 메일 기본값 |
| 위아래 → 가운데 | 위·아래 끝에서 동시에 와 가운데 모니터에서 만난다 | 위아래 배치의 메일 |
| 네 꼭짓점 → 한 점 | 고른 모니터 한 대의 네 모서리에서 빛이 나와 앱 창(없으면 화면 가운데)으로 모인다 | 한 모니터만 보고 있을 때. 고르면 옆에 모니터 선택 칸이 나온다 |

모니터가 한 대여도 모두 그 화면 안에서 같은 모양으로 움직입니다.

## 문제 해결

| 증상 | 해결 |
|---|---|
| 맥 메뉴 아이콘이 ⚠️ | 권한이 풀린 것입니다(서명이 바뀐 판으로 업데이트한 경우 등). 시스템 설정의 전체 디스크 접근·손쉬운 사용 목록에서 ChatAlert 를 `-` 로 지우고 다시 추가합니다 |
| 맥에서 '확인되지 않은 개발자' | 시스템 설정 → 개인정보 보호 및 보안 → '그래도 열기', 또는 `xattr -dr com.apple.quarantine /Applications/ChatAlert.app` |
| Windows 에서 어떤 앱 알림이 안 뜸 | Windows 설정 → 시스템 → 알림에서 그 앱의 알림을 켭니다. 알림이 꺼진 앱은 기록에 남지 않아 잡을 수 없습니다 |
| Windows 에서 같은 알림이 두 번 올 때 | PC 앱과 휴대폰 연결로 같은 메시지가 오면 8초 안의 두 번째는 띄우지 않습니다(설정 창 '분류'에서 시간을 바꿈) |
| 무엇이 잡혔는지 보고 싶음 | 종 아이콘 메뉴의 **로그 열기**. 맥 `~/Library/Logs/ChatAlert.log`, Windows `%LOCALAPPDATA%\ChatAlert\ChatAlert.log` |

설정은 `~/.config/chat-alert/config.json`(Windows 는 `%USERPROFILE%\.config\chat-alert\config.json`)에 저장되고, 두 판이 같은 형식을 씁니다.
설정 창의 '고급 → JSON 파일 직접 편집'으로 고쳐도 저장하는 즉시 다시 읽습니다. 예시는 [`config.example.json`](config.example.json).

## 개발

### 빌드

```bash
./build.sh                 # macOS: 빌드 → ~/Applications 에 설치 → 시작
./build.sh --no-start      #        빌드·설치만 (--uninstall 은 지우기)
```

```powershell
powershell -ExecutionPolicy Bypass -File windows\build.ps1     # Windows (-NoStart, -Uninstall)
```

맥 빌드에는 Xcode 명령줄 도구(`swiftc`)가 필요합니다. Apple Development 인증서가 있으면 그것으로 서명해 다시 빌드해도 권한이 유지됩니다.

### 맥 배포판 만들기

```bash
./release.sh 1.3.0         # dist/ 에 ChatAlert-1.3.0.dmg·.zip·.sha256 (유니버설, macOS 14 이상)
```

서명은 있는 것 중 앞의 것을 씁니다: `Developer ID Application`(`NOTARY_PROFILE` 을 주면 공증까지) →
자체 서명 `ChatAlert Self-Signed`(처음 한 번 `./make-signing-cert.sh`, 판이 바뀌어도 권한 유지) → ad-hoc(업데이트마다 권한 다시).
앱은 GitHub Release 의 새 판을 체크섬과 서명(같은 인증서인지)을 확인한 뒤에만 설치합니다.

### 시험 명령

```bash
ChatAlert --demo kakao-dm      # 효과만 한 번: [slack|kakao|discord|chatplus|mail-]mention|dm|activity
```

맥은 `~/Applications/ChatAlert.app/Contents/MacOS/ChatAlert`(또는 `/Applications/…`), Windows 는 `ChatAlert.exe`.
Windows 판에는 점검 명령이 더 있습니다 — `--sources`(알림 발신자 대응), `--recent 20`(최근 알림 분류),
`--kakao-windows`(카카오톡 알림 창 판정), `--classify <앱> <제목> <부제> <본문>`, `--settings`(설정 창만).
시험용 설정 파일은 환경 변수 `CHATALERT_CONFIG` 로 줍니다(Windows).

### 소스 구성

| 파일 | 내용 |
|---|---|
| `ChatAlert.swift` | macOS 판 전체(한 파일) |
| `build.sh` · `release.sh` · `make-signing-cert.sh` · `Info.plist` | 맥 빌드·배포·서명 |
| `windows/src/Program.cs` · `App.cs` | 진입점·점검 명령, 트레이 메뉴·알림 처리 흐름 |
| `windows/src/Watchers.cs` · `Classify.cs` | Windows 알림 기록 읽기·카카오톡 알림 창 감시, 태그·DM·활동 분류 |
| `windows/src/Overlay.cs` · `Ui.cs` | 빛줄기·창 테두리·섬광, 도착 카드·버블 |
| `windows/src/Settings.cs` · `Core.cs` · `Native.cs` | 설정 창, 설정 읽기·로그, Win32·SQLite 호출 |
| `windows/build.ps1` | Windows 빌드·설치 |

Windows 판은 알림 기록(`wpndatabase.db`)에서 보낸 앱의 ID(AUMID)로 앱을 가릅니다. 규칙은 설정의 `windowsSources` 로 바꿀 수 있습니다.
