# ChatAlert

Slack·카카오톡·Discord·채팅+ 알림과 새 메일을 여러 모니터에 눈에 띄게 다시 보여 주는 macOS 메뉴 막대 앱.

- 나를 @태그하거나 1:1 로 온 메시지 → 그 앱 창까지 모니터를 가로지르는 빛줄기와 도착 카드
- 새 메일(주요) → 양쪽 끝 모니터에서 빛이 와 가운데에서 만남
- 그 밖의 활동 → 모든 모니터 오른쪽 위에 버블
- 앱마다 색과 빛줄기 방향이 달라 어느 앱 알림인지 바로 알 수 있다
- 카카오톡·Discord·채팅+ 는 기본으로 보낸 사람·본문을 숨긴다

## 요구 사항

- macOS 14 이상, Xcode 명령줄 도구(`swiftc`)
- **전체 디스크 접근 권한**: macOS 알림 기록과 Apple Mail 메일 색인을 읽는다
- **손쉬운 사용 권한**: 카카오톡 Dock 배지 읽기, 채팅방 창 앞으로 가져오기

## 설치

```bash
./build.sh            # 빌드 → ~/Applications/ChatAlert.app 설치 → 로그인 시 자동 실행 등록 → 시작
./build.sh --no-start # 빌드·설치만
./build.sh --uninstall
```

Apple Development 인증서가 있으면 그것으로 서명한다(재빌드해도 권한이 유지된다). 없으면 ad-hoc 서명.

## 설정

처음 설치하면 `config.example.json` 이 `~/.config/chat-alert/config.json` 으로 복사된다.
`myNames`(내 이름)·`myUserIDs`(Slack 사용자 ID)를 내 것으로 바꾼다. 파일이 바뀌면 자동으로 다시 읽는다.

로그: `~/Library/Logs/ChatAlert.log`

## 시험

```bash
~/Applications/ChatAlert.app/Contents/MacOS/ChatAlert --demo kakao-dm
```

`--demo [slack|kakao|discord|chatplus|mail-]mention|dm|activity`
