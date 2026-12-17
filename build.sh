#!/bin/bash
# ChatAlert 빌드·설치
#   ./build.sh            빌드 → ~/Applications/ChatAlert.app 설치 → 로그인 시 자동 실행 등록 → 다시 시작
#   ./build.sh --no-start 빌드·설치만
#   ./build.sh --uninstall 자동 실행 해제·앱 삭제 (설정·로그는 남김)
set -euo pipefail
cd "$(dirname "$0")"

APP="$HOME/Applications/ChatAlert.app"
LABEL="local.chatalert"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
CONF_DIR="$HOME/.config/chat-alert"

if [[ "${1:-}" == "--uninstall" ]]; then
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  rm -f "$AGENT"
  rm -rf "$APP"
  echo "제거함 (설정 $CONF_DIR, 로그 ~/Library/Logs/ChatAlert.log 는 남김)"
  exit 0
fi

# 옛 이름(SlackAlert)으로 설치된 것 정리 — 자동 실행 해제·앱 삭제, 설정은 새 폴더로 옮긴다.
OLD_LABEL="local.slackalert"
launchctl bootout "gui/$(id -u)/$OLD_LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$OLD_LABEL.plist"
pkill -x SlackAlert 2>/dev/null || true
rm -rf "$HOME/Applications/SlackAlert.app"
if [[ -f "$HOME/.config/slack-alert/config.json" && ! -f "$CONF_DIR/config.json" ]]; then
  mkdir -p "$CONF_DIR"
  mv "$HOME/.config/slack-alert/config.json" "$CONF_DIR/config.json"
  rmdir "$HOME/.config/slack-alert" 2>/dev/null || true
  echo "설정 옮김: ~/.config/slack-alert → $CONF_DIR"
fi

BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT
mkdir -p "$BUILD/ChatAlert.app/Contents/MacOS"
swiftc -O -swift-version 5 -o "$BUILD/ChatAlert.app/Contents/MacOS/ChatAlert" ChatAlert.swift
cp Info.plist "$BUILD/ChatAlert.app/Contents/Info.plist"
# 설정 파일이 없을 때 앱이 이 예시로 만든다
mkdir -p "$BUILD/ChatAlert.app/Contents/Resources"
cp config.example.json "$BUILD/ChatAlert.app/Contents/Resources/config.example.json"
# 서명 식별자를 고정해 두어야 전체 디스크 접근 권한이 앱에 붙는다
# 인증서로 서명해야 재빌드해도 '전체 디스크 접근 권한'이 유지된다(ad-hoc 서명은 빌드마다
# 서명 해시가 바뀌어 권한이 풀린다). Apple Development 인증서가 없으면 ad-hoc 으로 되돌아간다.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development/ {print $2; exit}')}"
codesign --force --sign "${IDENTITY:--}" --identifier "$LABEL" "$BUILD/ChatAlert.app"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
pkill -x ChatAlert 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$APP"
cp -R "$BUILD/ChatAlert.app" "$APP"
echo "설치: $APP"

mkdir -p "$CONF_DIR"
if [[ ! -f "$CONF_DIR/config.json" ]]; then
  cp config.example.json "$CONF_DIR/config.json"
  echo "설정 파일 만듦: $CONF_DIR/config.json"
fi

mkdir -p "$(dirname "$AGENT")"
cat > "$AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <!-- 시스템 설정 '백그라운드 앱 활동' 에 서명 인증서 주인 이름(예: 재석 김) 대신 이 앱의 이름·아이콘이 보이게 한다 -->
  <key>AssociatedBundleIdentifiers</key>
  <array><string>$LABEL</string></array>
  <key>ProgramArguments</key>
  <array><string>$APP/Contents/MacOS/ChatAlert</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
EOF

if [[ "${1:-}" != "--no-start" ]]; then
  launchctl bootstrap "gui/$(id -u)" "$AGENT"
  echo "시작함 (로그인할 때마다 자동 실행)"
fi
