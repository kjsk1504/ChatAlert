# ChatAlert

Slack·카카오톡·Discord·채팅+ 알림과 새 메일을 여러 모니터에 눈에 띄게 다시 보여 주는 앱.
macOS 메뉴 막대 앱(이 저장소 맨 위, `ChatAlert.swift`)과 Windows 작업 표시줄 트레이 앱(`windows/`, [아래 절](#windows-판-windows))이 있다.

- 나를 @태그하거나 1:1 로 온 메시지 → 그 앱 창까지 모니터를 가로지르는 빛줄기와 도착 카드
- 새 메일(주요) → 양쪽 끝 모니터에서 빛이 와 가운데에서 만남
- 그 밖의 활동 → 모든 모니터 오른쪽 위에 버블
- 앱마다 색이 달라 어느 앱 알림인지 바로 알 수 있다. 빛줄기는 앱 창이 있는 자리의 반대편 끝 모니터에서 출발한다(모니터를 위아래로 쌓아 두었으면 세로로). 방향은 앱마다 [바꿀 수 있다](#빛줄기-방향)
- 카카오톡·Discord·채팅+ 는 기본으로 보낸 사람·본문을 숨긴다

## 실제 모습

시험 명령(`--demo`)으로 띄운 예시 알림이고, 배경은 녹화용 빈 화면(모니터마다 다른 색)이다.
그 앱 창이 열려 있으면 빛줄기가 창 자리로 가서 창 테두리를 두른다. 방향은 앱마다 [고른다](#빛줄기-방향).

**모니터 한 대** (Windows) — ← 왼쪽으로(Slack) → ↓ 아래로(카카오톡) → 위아래 → 가운데(Discord) → 양옆 → 가운데(메일) → 네 꼭짓점 → 한 점(문자)

![모니터 한 대 데모](docs/demo-one-monitor.webp)

**위아래로 두 대** (Windows, 위 보조·아래 주 모니터) — 자동 방향이 세로로 간다. Slack·카카오톡(창이 위 모니터) → 문자(창 없음, 주 모니터로) → 메일(위아래 → 가운데)

<img src="docs/demo-stacked.webp" alt="위아래 두 대 데모" width="400">

**옆으로 두 대** (Windows, 왼쪽 보조·오른쪽 주 모니터) — Slack 태그 → 카카오톡 태그 → 문자 → 메일(양옆 → 가운데) → Slack 활동 버블.
위 칸은 모니터 전체(흰 네모가 확대한 자리), 아래 칸은 카드가 뜨는 자리를 크게 보인 것이다.

![옆으로 두 대 데모](docs/demo-windows.webp)

**옆으로 세 대** (macOS, 왼쪽부터 주 모니터·보조 1·보조 2) — Slack 태그 → 카카오톡 태그 → 문자 → 메일(양옆 → 가운데) → Discord(네 꼭짓점 → 한 점, 보조 1 에서)

![옆으로 세 대 데모](docs/demo-macos.webp)

## 요구 사항

Windows 판의 요구 사항·설치는 [Windows 판](#windows-판-windows) 절에 있다. 여기부터 '시험' 절까지는 맥 판 이야기다.

- macOS 14 이상 (Apple 실리콘·Intel). 소스에서 빌드할 때만 Xcode 명령줄 도구(`swiftc`)
- **전체 디스크 접근 권한**: macOS 알림 기록과 Apple Mail 메일 색인을 읽는다
- **손쉬운 사용 권한**: 카카오톡 Dock 배지 읽기, 채팅방 창 앞으로 가져오기

## 설치 — 소스에서 (개발하는 맥)

```bash
./build.sh            # 빌드 → ~/Applications/ChatAlert.app 설치 → 로그인 시 자동 실행 등록 → 시작
./build.sh --no-start # 빌드·설치만
./build.sh --uninstall
```

Apple Development 인증서가 있으면 그것으로 서명한다(재빌드해도 권한이 유지된다). 없으면 ad-hoc 서명.

## 배포판 — 다른 맥에서 쓰기

### 만들기 (개발하는 맥에서)

```bash
./release.sh          # Info.plist 의 버전으로
./release.sh 1.1.0    # 버전을 정해서
```

`dist/` 에 `ChatAlert-<버전>.dmg`·`.zip`·`.sha256` 이 생긴다. Apple 실리콘·Intel 겸용(유니버설), macOS 14 이상.

서명은 있는 것 중 앞의 것으로 한다.

1. `Developer ID Application` 인증서 — `NOTARY_PROFILE=<notarytool 프로필>` 을 주면 공증까지. Gatekeeper 경고가 없다.
2. 자체 서명 인증서 `ChatAlert Self-Signed` — **처음 한 번 `./make-signing-cert.sh` 로 만든다.**
   판마다 서명이 같아 업데이트해도 전체 디스크 접근·손쉬운 사용 권한이 유지된다.
   인증서는 전용 키체인(`~/Library/Keychains/chatalert-signing.keychain-db`)에 있고 개인 정보는 들어가지 않는다.
3. ad-hoc — 업데이트할 때마다 권한을 다시 줘야 한다.

2·3 은 공증이 없어 받은 맥에서 처음 한 번 Gatekeeper 를 풀어야 한다(아래).

### 설치 (받은 맥에서)

1. dmg 를 열고 `ChatAlert` 를 `Applications` 로 끌어다 놓는다 (zip 이면 풀어서 응용 프로그램 폴더로 옮긴다).
   다운로드 폴더에서 바로 열면 권한이 유지되지 않아 앱이 안내하고 끝난다.
2. 응용 프로그램 폴더에서 연다. '확인되지 않은 개발자' 로 막히면
   **시스템 설정 → 개인정보 보호 및 보안 → 아래쪽 '그래도 열기'** 를 누른다.
   또는 터미널에서 `xattr -dr com.apple.quarantine /Applications/ChatAlert.app`
3. 처음 실행 안내에서 **전체 디스크 접근 권한**(필수)·**손쉬운 사용**(선택)을 준다.
   목록에 ChatAlert 가 없으면 `+` 로 `/Applications/ChatAlert.app` 을 추가한다.
   같은 안내에서 '로그인할 때 자동으로 실행' 을 켤 수 있다(메뉴의 '로그인 시 자동 실행' 으로도 바꾼다).
4. 메뉴 막대 종 아이콘 → **설정…**(⌘,) 에서 내 표시 이름·Slack 사용자 ID 를 넣는다.

### 업데이트

앱이 GitHub Release 에서 새 판을 저절로 확인해(시작 15초 뒤, 그 뒤 6시간마다) 받아서 바꿔 끼우고 다시 켠다.
받은 판은 체크섬(`.sha256`)과 서명(지금 앱과 같은 인증서인지)을 통과해야 설치한다. 메뉴 **업데이트 확인…** 으로
바로 확인할 수 있고, 설정 창에서 자동 확인을 끄거나 '묻고 설치' 로 바꿀 수 있다. build.sh 로 설치한 개발판은 저절로 확인하지 않는다.

손으로 바꿀 때는 앱을 종료하고 응용 프로그램 폴더의 것을 덮어쓴다. 같은 인증서로 서명한 판끼리는 권한이 유지된다.
서명이 바뀐 판(1.0.0 → 1.1.0 처럼)으로 넘어가면 권한이 풀린다 — 메뉴 아이콘이 ⚠️ 이면 권한 목록에서
ChatAlert 를 `-` 로 지우고 다시 추가한다.

## 설정

메뉴 막대 종 아이콘 → **설정…**(⌘,) 창에서 바꾼다. 내 이름·Slack ID·메일 주소, 앱별 색·빛줄기 방향·내용 숨김,
효과 시간, 분류 규칙, 메일 알림을 고를 수 있고 [저장] 하면 바로 적용된다. Windows 판 설정 창과 같은 모양이다.
설정 창이 떠 있는 동안은 Dock·⌘Tab 에 ChatAlert 가 보여 다른 창 뒤로 가도 다시 찾을 수 있고, 닫으면 메뉴 막대로 돌아간다.

설정은 `~/.config/chat-alert/config.json` 에 저장된다(없으면 처음 실행할 때 `config.example.json` 으로 만든다).
설정 창 '고급' 의 **JSON 파일 직접 편집** 은 텍스트 편집기로 연다. 파일이 바뀌면 자동으로 다시 읽는다.

로그: `~/Library/Logs/ChatAlert.log`

### 빛줄기 방향

설정 창 '앱별 색·빛줄기 방향'에서 앱마다 고른다(설정 파일 `sweepDirections`). 맥·Windows 판이 같다.

| 고르는 것 | 설정 값 | 움직임 |
|---|---|---|
| 자동 — 반대편 모니터부터 | `auto` | 앱 창이 있는 자리의 반대편 끝 모니터에서 출발해 창까지 온다. 모니터를 위아래로 쌓아 두었으면 세로로 간다 |
| ← 왼쪽으로 / 오른쪽으로 → | `left` / `right` | 오른쪽 끝(왼쪽 끝) 모니터에서 출발해 창까지 가로로 온다 |
| ↑ 위로 / ↓ 아래로 | `up` / `down` | 아래 끝(위 끝) 모니터에서 출발해 창까지 세로로 온다. 노트북을 아래, 큰 모니터를 위에 둔 배치용 |
| 양옆 → 가운데 | `both` | 왼쪽·오른쪽 끝에서 동시에 와 가운데 모니터 한가운데서 만난다(메일 기본) |
| 위아래 → 가운데 | `updown` | 위·아래 끝에서 동시에 와 가운데 모니터 한가운데서 만난다 |
| 네 꼭짓점 → 한 점 | `corners` | 고른 모니터 한 대의 네 모서리에서 빛이 나와 앱 창 가운데(창이 다른 모니터에 있거나 안 보이면 화면 가운데)로 모인다 |

모니터가 한 대여도 모두 그 화면 안에서 같은 모양으로 움직인다. 빛줄기는 모든 모니터에서 앱 창과 같은 높이(세로면 같은 가로 자리) 비율로 그려
모니터 경계에서 어긋나지 않는다. 네 꼭짓점은 옆 칸에서 모니터를 고른다(설정 파일 `cornerScreens`):
`auto`(앱 창이 있는 모니터, 창이 안 보이면 맥은 노트북 화면·Windows 는 주 모니터), `primary`(주 모니터), 또는 모니터 이름
(맥은 시스템 설정의 디스플레이 이름, Windows 는 `\\.\DISPLAY2` 같은 장치 이름 — 설정 창에서 고르면 알아서 들어간다).

## 시험

```bash
~/Applications/ChatAlert.app/Contents/MacOS/ChatAlert --demo kakao-dm
```

`--demo [slack|kakao|discord|chatplus|mail-]mention|dm|activity`

## Windows 판 (`windows/`)

같은 효과(빛줄기·도착 카드·버블)를 Windows 에서 보여 주는 C#·WPF 판. 맥 판과 같은 설정 파일
(`%USERPROFILE%\.config\chat-alert\config.json`)을 읽는다. 작업 표시줄 오른쪽 아래(숨겨진 아이콘)의 종 아이콘이 메뉴다.

### 요구 사항

- Windows 10(1903 이상)·11, 모니터 여러 대·배율(DPI)이 서로 달라도 된다
- 빌드: [.NET 9 SDK](https://dotnet.microsoft.com/download/dotnet/9.0) · 실행: .NET 9 데스크톱 런타임(SDK 에 들어 있다)
- 따로 줄 권한은 없다(관리자 권한도 필요 없다). 대신 **Windows 설정 > 시스템 > 알림** 에서 지켜볼 앱의 알림이 켜져 있어야 한다
- 휴대폰 알림을 받으려면 **휴대폰 연결(Phone Link)** 앱에서 휴대폰을 연결하고, 앱 설정의 알림 항목에서 보여 줄 앱(Slack·카카오톡·Discord·메시지)을 켠다

### 설치

```bash
powershell -ExecutionPolicy Bypass -File windows/build.ps1             # 빌드 → %LOCALAPPDATA%\Programs\ChatAlert 설치 → 로그인 시 자동 실행 → 시작
powershell -ExecutionPolicy Bypass -File windows/build.ps1 -NoStart    # 빌드·설치만
powershell -ExecutionPolicy Bypass -File windows/build.ps1 -Uninstall  # 지우기(설정·로그는 남김)
```

설치 위치는 `%LOCALAPPDATA%\Programs\ChatAlert`, 로그는 `%LOCALAPPDATA%\ChatAlert\ChatAlert.log`.
시작 메뉴에 'ChatAlert' 바로 가기가 생긴다. 처음 켤 때 설정 파일이 없으면 `config.example.json` 을 복사해 만들고 풍선 알림으로 알려 준다 —
알림이나 종 아이콘을 눌러 **설정 창**에서 내 이름·Slack 사용자 ID 부터 넣는다.

### 설정 창

종 아이콘을 두 번 누르거나 메뉴의 **설정…** 으로 연다. 맥 판 설정 창과 같은 항목·같은 설정 파일 키를 쓴다 —
나(이름·Slack ID·메일 주소), 앱별 색·빛줄기 방향·내용 숨김, 효과 시간, 분류, 메일, 고급(읽는 주기·로그 글자 수·JSON 직접 편집).
Windows 에서 뜻이 없는 맥 전용 항목(Apple Mail 분류·카카오톡 Dock 배지·자동 업데이트·Slack 팀 ID)은 창에 없지만,
저장할 때 파일의 그 값은 그대로 남긴다. 그래서 같은 설정 파일을 맥으로 옮겨도 잃는 값이 없다.
Windows 에만 있는 항목은 카카오톡 PC 알림 창 감시, 같은 알림 거르는 시간이다. 저장하면 바로 적용된다(Ctrl+S).

### 트레이 메뉴

작업 표시줄 오른쪽 아래의 종 아이콘(처음엔 `^` 숨겨진 아이콘 안에 있다 — 끌어서 작업 표시줄에 꺼내 두면 편하다)을 누르면:

- **시험: Slack / 카카오톡 / Discord / 문자 / Mail** — 태그·DM·활동 효과를 한 번씩 띄워 본다
- **일시정지** — 끄고 켠다(멈춘 동안 종에 사선이 그어진다)
- **설정…**(설정 창) · **로그 열기** · **Windows 알림 설정 열기**
- **로그인 시 자동 실행** · 버전 · 종료

도착 카드의 **확인** 은 그 앱 창을 앞으로 가져온다(카카오톡은 제목이 맞는 채팅방 창, `mailOpenWith: "gmail"` 이면 Gmail).

### 알림을 어디서 읽나

- **Windows 알림 기록**(`%LOCALAPPDATA%\Microsoft\Windows\Notifications\wpndatabase.db`)에서 지켜보는 앱의 토스트 알림을 읽는다.
  앱은 보낸 쪽 AUMID 로 가른다 — Slack·Discord 데스크톱, 새 Outlook·Windows 메일, Chrome 의 Gmail 웹 알림,
  그리고 **휴대폰 연결(Phone Link)** 이 휴대폰에서 옮겨 온 Slack·카카오톡·Discord 알림과 문자(`chatplus` 자리).
  규칙은 설정 `windowsSources` 로 바꿀 수 있다(`{"slack": ["com.squirrel.slack.slack", …]}`, `"aumid조각|내용조각"` 꼴은 내용 조건).
  Windows 알림 설정에서 그 앱의 알림이 꺼져 있으면 기록에 남지 않아 잡지 못한다.
- **카카오톡 PC** 는 Windows 알림 대신 자체 알림 창을 띄운다 — 화면 가장자리에 제목 없는 작은 카카오톡 창이 새로 뜨면 새 메시지로 본다
  (`kakaoPopupWatch`). 내용은 읽지 못해 '새 메시지가 왔습니다'로만 띄운다. 새로 뜨는 카카오톡 창은 모두 로그에 남는다.
- 같은 메시지가 PC 앱과 휴대폰 연결로 두 번 들어오면 `duplicateWindowSeconds`(기본 8초) 안의 두 번째는 띄우지 않는다.

### 맥 판과 다른 점

- 메일은 Apple Mail 분류(주요·프로모션…)가 없어 모두 양쪽 빛줄기. 카카오톡 '알림 꺼진 채팅방' 버블(맥의 Dock 배지)은 없다.
- 자동 업데이트는 아직 없다. 설정 파일을 손으로 고쳐도 저장하면 바로 다시 읽는다.

### 아직 확인하지 못한 것

- 카카오톡 PC 알림 창 판정 — 카카오톡이 로그아웃된 PC 에서 만들어서 실제 알림 창으로 시험하지 못했다.
  안 잡히면 메시지를 받은 뒤 로그의 '카카오톡 창' 줄(클래스·크기·위치)을 보고 `LooksLikePopup`(`windows/src/Watchers.cs`)을 맞춘다
- Slack·Discord 데스크톱 앱과 휴대폰 연결이 보내는 실제 알림 내용 형식 — 같은 방식으로 꾸민 시험 알림으로만 확인했다

### 소스 구성

| 파일 | 내용 |
|---|---|
| `windows/src/Program.cs` | 진입점, 점검용 명령(`--demo`·`--sources`…) |
| `windows/src/App.cs` | 트레이 메뉴·알림 처리 흐름·자동 실행 등록 |
| `windows/src/Core.cs` | 설정 읽기·로그·앱 정보 |
| `windows/src/Watchers.cs` | Windows 알림 기록 읽기·카카오톡 알림 창 감시 |
| `windows/src/Classify.cs` | 태그·DM·활동 분류(맥 판 규칙), 앱 창 찾기·앞으로 가져오기 |
| `windows/src/Overlay.cs` | 빛줄기·창 테두리·섬광(투명 최상위 창 위 WPF 애니메이션) |
| `windows/src/Ui.cs` | 도착 카드·버블 |
| `windows/src/Settings.cs` | 설정 창(맥 판 설정 창과 같은 키) |
| `windows/src/Native.cs` | Win32·DWM·SQLite(`winsqlite3.dll`) 호출 |
| `windows/build.ps1` · `windows/make-icon.py` | 빌드·설치 · 아이콘(`ChatAlert.ico`) 만들기 |

### 점검

```bash
ChatAlert.exe --demo kakao-dm          # 효과만 한 번 ([slack|kakao|discord|chatplus|mail-]mention|dm|activity)
ChatAlert.exe --sources                # 알림 기록의 발신자와 지켜보는 앱 대응
ChatAlert.exe --recent 20              # 최근 알림 20개를 읽어 분류해 보임(띄우지 않음)
ChatAlert.exe --kakao-windows          # 지금 보이는 카카오톡 창과 알림 창 판정
ChatAlert.exe --classify slack "제목" "부제" "본문"
ChatAlert.exe --set-color kakao "#FEE500"   # 앱 색 저장(default 면 기본 색)
ChatAlert.exe --settings                    # 트레이 앱 없이 설정 창만
ChatAlert.exe --settings-shot 그림.png [y] [save]   # 화면 밖에 띄운 설정 창을 PNG 로(y: 내려 볼 위치, save: 그대로 저장해 봄)
```

시험용 설정 파일은 환경 변수 `CHATALERT_CONFIG` 로 줄 수 있다.
